// TallyStore.swift — shared state for the running tab: the live list of
// entries, the saved-tabs archive, the tag catalog and the user's preferences.
//
// Ported from mobile/src/lib/tally-store.tsx, where it was a React context. The
// React version is full of notes about keeping the React Compiler happy — no
// lint suppressions, no `try/finally`, no hoisted functions reached from an
// effect — none of which apply here; what survives is the behaviour those
// contortions were protecting.
//
// The one rule worth restating: **every write to the live list goes through
// `pipeline(from:to:)`** (see Pipeline.swift), so the reference invariants hold
// no matter which screen made the change. Nothing assigns to `entries` directly.
import Foundation
import Observation

@MainActor
@Observable
public final class TallyStore {

  // MARK: - The live tab

  public private(set) var entries: [Entry] = []

  /// The total of the live tab: every counted line.
  public var total: Double { totalOf(entries) }

  // MARK: - Saved tabs

  /// The archive as stored. `tabs` folds the live edits into the active one.
  private var rawTabs: [Tab] = []
  public private(set) var activeID: String?

  /**
   Bumped every time the working tab is swapped out from under the editor —
   opened, replaced by a new one, or deleted.

   `activeID` cannot stand in for this: starting a new tab while already on an
   unsaved one leaves it nil on both sides, so a watcher keyed on it would miss
   the swap entirely. Anything holding uncommitted state about the tab (the
   calculator's draft line) resets when this changes.
   */
  public private(set) var tabEpoch = 0

  public private(set) var tabName = ""
  /// Tags on the live (in-progress or active) tab.
  public private(set) var tags: [String] = []

  /**
   The archive, with the live edits folded into whichever tab is active.

   The active tab's authoritative state is `entries` / `tabName` / `tags`; that
   is folded in on read rather than mirrored back into `rawTabs`, which keeps
   the Saved list and the on-disk copy in step without duplicating state.
   Deliberately does *not* touch `savedAt` — reading a tab is not saving it.
   */
  public var tabs: [Tab] {
    guard let activeID else { return rawTabs }
    return rawTabs.map { tb in
      guard tb.id == activeID else { return tb }
      var out = tb.migrated(to: tags)
      out.name = tabName
      out.entries = entries
      return out
    }
  }

  // MARK: - Sheets

  /// Tally Sheets (an experiment): the saved spreadsheets, filed in Saved
  /// beside the tabs and sharing their tags. See Sheet.swift.
  public private(set) var sheets: [Sheet] = []

  /**
   The sheet open at home, in the calculation's place. Nil is the calculation.

   The two are never both in play: opening a sheet files the calculation, so
   while this is set the live tab is empty and unsaved, and leaving the sheet
   for a new calculation has nothing to restore. Which sheet it is belongs to
   this device, like the open tab, and is kept in the same document
   (`tally:live`).
   */
  public private(set) var openSheetID: String?

  /**
   Writes whatever the sheet's screen still holds — a cell with the caret in
   it is only saved as it is left. The screen sets this for the sheet it
   shows; the store calls it before that sheet stops being the open one,
   because the change can come from anywhere (the sidebar, a share link) and
   the screen would otherwise hear of it too late to be sure of saving.
   */
  @ObservationIgnored public var flushOpenSheet: (@MainActor () -> Void)?

  /**
   The open sheet as it was last stored, while it is missing from `sheets`: a
   push from another device left it out, but it is still on screen here. It is
   not put back on its own account — it was most likely deleted — but if it is
   edited, named or tagged here it is filed again, and from this, so it comes
   back with the name and tags it had.
   */
  private var missingSheet: Sheet?

  // MARK: - Tag catalog

  /// Seed catalog of known tag names, shared across every tab.
  static let defaultCatalog = ["Trip", "Bills", "Food", "Work", "Personal"]
  public private(set) var catalog: [String] = TallyStore.defaultCatalog

  // MARK: - Preferences

  /**
   The colour scheme the app draws in.

   Derived rather than stored, so the order the documents hydrate in cannot
   matter: a scheme the user picked (`tally:scheme`) wins outright, and without
   one the scheme is migrated from whatever accent and theme `tally:config`
   carries — on every read, so a device that has never picked a scheme keeps
   following an older build on the user's other device. With nothing stored at
   all, that migration lands on Midnight.
   */
  public var scheme: Scheme {
    chosenScheme.map(Scheme.named) ?? Scheme.migrating(accent: configAccent, mode: configMode)
  }

  /// The accent hex the frozen share API is sent. See `Scheme.legacyAccent`.
  public var accentHex: String { scheme.legacyAccent.accent }

  /// What `tally:scheme` holds. Nil until the user picks a scheme, here or on
  /// another device running this build.
  private var chosenScheme: Scheme.ID?
  /// What `tally:config` last said about the accent era — always a resolved
  /// accent hex. Read for the migration, and passed back through untouched
  /// until a scheme is chosen, so merely opening this build does not repaint
  /// an older one.
  private var configAccent: String?
  private var configMode: ThemeMode?

  public private(set) var showExpr = true
  public private(set) var showTotal = true
  /// The brackets key in AC's place on the pad. Off unless asked for.
  public private(set) var bracketsKey = false

  // MARK: - Identity

  /**
   Entry ids are `e`-prefixed and minted in sequence, starting past anything
   already on disk (see `syncIDCounter`). In the React version this counter was
   module-global; here it belongs to the store, which is the only minter.
   */
  private var lastID = 100

  public func mintID() -> String {
    lastID += 1
    return "e\(lastID)"
  }

  /// Keep the id counter ahead of any persisted ids so new rows never collide.
  private func syncIDCounter(_ entries: [Entry]) {
    for e in entries {
      guard e.id.hasPrefix("e"), let n = Int(e.id.dropFirst()) else { continue }
      lastID = max(lastID, n)
    }
  }

  // MARK: - Lifecycle

  private let storage: Storage
  /// Nothing is persisted until the first load has finished, or the seed and
  /// the defaults would clobber what is already on disk before hydration ends.
  private var hydrated = false

  public init(storage: Storage, seeded: Bool = true) {
    self.storage = storage
    if seeded { entries = pipeline(from: [], to: TallyStore.seed()) }
  }

  /// The sample tab a fresh install opens on.
  static func seed() -> [Entry] {
    [
      Entry(id: "e1", note: "Coffee", value: 4.5),
      Entry(id: "e2", note: "Groceries", value: 42.2),
      Entry(id: "e3", note: "Taxi home", value: 18),
      Entry(id: "e4", note: "Dinner · split 4", expr: "60÷4", value: 15),
      Entry(id: "e5", note: "Gig tickets ×2", expr: "45×2", value: 90),
    ]
  }

  /// Read everything off disk, then start listening for pushes from the user's
  /// other devices. Call once, at launch.
  public func load() {
    let stored = storage.all()
    for key in StorageKey.allCases { apply(key, stored[key]) }
    hydrated = true
    reconcileActive()
    // The sheet left open is gone — deleted on another device, or a blank
    // dropped as it was read. Home is the calculation again.
    if let id = openSheetID, sheet(id: id) == nil {
      openSheetID = nil
      saveLive()
    }

    storage.observeExternalChanges { [weak self] changed in
      guard let self else { return }
      for key in changed { self.apply(key, self.storage.string(for: key)) }
    }
  }

  // MARK: - Hydration

  /**
   Fold one persisted document into state. Shared by the initial load and by
   live iCloud pushes, so both paths stay identical.

   A missing, corrupt or wrongly shaped value leaves the current state alone
   rather than resetting it — a half-synced or hand-edited document should cost
   the user nothing.
   */
  // Not private: the tests drive this directly to stand in for an iCloud push,
  // which is otherwise only reachable through a real ubiquitous store.
  func apply(_ key: StorageKey, _ raw: String?) {
    guard let data = raw?.data(using: .utf8) else { return }
    let decoder = JSONDecoder()

    switch key {
    case .entries:
      guard let list = try? decoder.decode([Entry].self, from: data) else { return }
      syncIDCounter(list)
      setEntries(list)

    case .tabs:
      guard let list = try? decoder.decode([Tab].self, from: data) else { return }
      list.forEach { syncIDCounter($0.entries) }
      rawTabs = list
      // A push: the open tab may have been edited or deleted elsewhere. (The
      // load reconciles once everything is in.)
      if hydrated { reconcileActive() }

    case .catalog:
      guard let names = try? decoder.decode(CatalogDocument.self, from: data).names,
        !names.isEmpty
      else { return }
      catalog = dedupeTags(names)

    case .config:
      guard let c = try? decoder.decode(ConfigDocument.self, from: data) else { return }
      // Kept only for the migration and the write-back; neither can change a
      // scheme the user has chosen. Through `resolve`, so a hex from a retired
      // palette lands on its replacement instead of on the default.
      if let mode = c.themeMode { configMode = mode }
      if let hex = c.accent { configAccent = Accent.resolve(hex).accent }
      if let v = c.showExpr { showExpr = v }
      if let v = c.showTotal { showTotal = v }
      // Absent is not "off": an older build writing the document back without
      // the key must not switch it off here.
      if let v = c.bracketsKey { bracketsKey = v }
      // Which tab is open used to live here, synced, so a launch on one
      // device cleared the tab open on another. It is `tally:live` now, on the
      // device; this is read only at load, to carry it over the first time,
      // and `tally:live` (hydrated after) overrides it once it exists. A push
      // — an older build switching tabs on another device — never touches it.
      guard !hydrated else { return }
      if c.hasActiveIDKey { activeID = c.activeId }
      if let name = c.tabName { tabName = name }
      if let t = c.tags { tags = t }
      else if let legacy = c.tag, !legacy.isEmpty { tags = [legacy] }

    case .live:
      guard let l = try? decoder.decode(LiveDocument.self, from: data) else { return }
      activeID = l.activeId
      tabName = l.tabName
      tags = l.tags
      openSheetID = l.sheetId

    case .sheets:
      guard let list = try? decoder.decode([Sheet].self, from: data) else { return }
      // At launch, drop a sheet that was started and never typed in: leaving
      // it throws it away, and the app was killed before anyone did. Not on a
      // push — there it may be open on the other device.
      let next = hydrated ? list : list.filter { !$0.isAbandoned }
      if hydrated, let id = openSheetID, !next.contains(where: { $0.id == id }) {
        missingSheet = sheet(id: id)
      } else {
        missingSheet = nil
      }
      sheets = next

    case .scheme:
      // An id this build does not know (a scheme added later) is left alone,
      // like any other unreadable document. A retired one maps onto its
      // replacement.
      guard let raw = try? decoder.decode(String.self, from: data),
        let id = Scheme.ID(stored: raw)
      else { return }
      chosenScheme = id
    }
  }

  // MARK: - Persistence

  private func write<T: Encodable>(_ value: T, to key: StorageKey) {
    guard hydrated, let data = try? JSONEncoder().encode(value),
      let json = String(data: data, encoding: .utf8)
    else { return }
    storage.set(json, for: key)
  }

  private func saveEntries() { write(entries, to: .entries) }
  private func saveTabs() { write(tabs, to: .tabs) }
  private func saveCatalog() { write(catalog.map(CatalogDocument.Item.init(name:)), to: .catalog) }
  private func saveSheets() { write(sheets, to: .sheets) }

  /**
   `accent` and `themeMode` are written for older builds only — this one reads
   the scheme. Best effort, by definition: the schemes do not map one-to-one
   onto the accents (Sand goes out as Paper's Blue). Until a scheme is chosen the
   values that came in go back out unchanged.
   */
  private func saveConfig() {
    let chosen = chosenScheme != nil
    write(
      ConfigDocument(
        themeMode: chosen ? scheme.legacyMode : (configMode ?? scheme.legacyMode),
        accent: chosen ? scheme.legacyAccent.accent : (configAccent ?? scheme.legacyAccent.accent),
        showExpr: showExpr, showTotal: showTotal, bracketsKey: bracketsKey,
        activeId: nil, tabName: nil, tags: nil),
      to: .config)
  }

  /// What is open on this device. Never synced; see `Storage`.
  private func saveLive() {
    write(
      LiveDocument(activeId: activeID, tabName: tabName, tags: tags, sheetId: openSheetID),
      to: .live)
  }

  /**
   Square the open tab with the archive: after a load, and after another
   device's push to `tally:tabs`.

   Each device has its own open tab, but a *saved* tab can be open on two at
   once. Its live copy here then takes the archive's, which is never older:
   every edit made here was folded into the archive as it was made. Without
   this, the next edit here wrote the stale copy back over the other device's.

   If the tab was deleted elsewhere its lines stay, as an unsaved tab, so
   nothing half-typed here is lost; the next launch files them under the day.
   */
  private func reconcileActive() {
    guard let id = activeID else { return }
    guard let tb = rawTabs.first(where: { $0.id == id }) else {
      activeID = nil
      saveLive()
      return
    }
    guard tb.entries != entries || tb.name != tabName || tb.resolvedTags != tags else { return }
    tabName = tb.name
    tags = tb.resolvedTags
    // Not `setEntries`: that would write the archive straight back to iCloud.
    entries = pipeline(from: entries, to: tb.entries)
    saveEntries()
    saveLive()
  }

  /**
   The live list is part of the active tab's stored snapshot, so a change to
   it is a change to two documents — while there *is* an active tab.

   An unsaved tab is in no snapshot: `tabs` is then the archive as it was, and
   re-encoding the whole of it on every commit wrote back what was already on
   disk. That was most of a commit's store time — with twenty saved tabs of
   fifty lines, 2.5ms to encode 69KB and 0.6ms to write it, against 0.01ms for
   the pipeline itself — and it grows with the archive, not with the tab.
   Every other change to the archive saves it itself; the one that leans on
   this (`commitActive`, folding the tab being left) runs while `activeID`
   still names that tab.
   */
  private func saveLiveTab() {
    saveEntries()
    if activeID != nil { saveTabs() }
  }

  // MARK: - Writing the live list

  /// Replace the live list. Always through the reference pipeline.
  public func setEntries(_ next: [Entry]) {
    entries = pipeline(from: entries, to: next)
    saveLiveTab()
  }

  /// Transform the live list. Always through the reference pipeline.
  public func updateEntries(_ transform: ([Entry]) -> [Entry]) {
    setEntries(transform(entries))
  }

  public func append(_ entry: Entry) {
    setEntries(entries + [entry])
  }

  public func replace(_ entry: Entry) {
    setEntries(entries.map { $0.id == entry.id ? entry : $0 })
  }

  /**
   Remove a line. Lines that referenced it freeze into its last value, as
   ever; the returned receipt is what `restore` needs to undo all of that.
   */
  @discardableResult
  public func delete(id: String) -> DeletedLine? {
    guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
    let before = entries
    setEntries(entries.filter { $0.id != id })
    // Whatever the pipeline froze: the expression each line had, and the one
    // it was left with — so a restore can tell an untouched frozen line from
    // one the user has since edited.
    var thawed: [String: DeletedLine.Thaw] = [:]
    for old in before where old.id != id {
      guard let now = entries.first(where: { $0.id == old.id }), now.expr != old.expr else {
        continue
      }
      thawed[old.id] = DeletedLine.Thaw(live: old.expr, frozen: now.expr)
    }
    return DeletedLine(entry: before[index], index: index, epoch: tabEpoch, thawed: thawed)
  }

  /**
   Undo a `delete`: the line goes back where it was, and the lines whose
   references to it froze are live again.

   A thaw only applies to a line still carrying exactly the expression the
   freeze left it with — one edited since keeps the edit. A no-op once the tab
   has been swapped (the receipt belongs to the tab it was cut from) or if the
   line is somehow back already.
   */
  public func restore(_ deleted: DeletedLine) {
    guard deleted.epoch == tabEpoch, !entries.contains(where: { $0.id == deleted.entry.id })
    else { return }

    var next = entries.map { e -> Entry in
      guard let thaw = deleted.thawed[e.id], e.expr == thaw.frozen else { return e }
      var out = e
      out.expr = thaw.live
      return out
    }
    // Back at its old index — but never below a line that references it, or
    // the forward pass would read the reference before the line resolves.
    // (Lines are only ever appended, so in practice the old index already is.)
    let firstDependent = next.firstIndex { e in
      deleted.thawed[e.id] != nil && Calc.refs(in: e.expr).contains(deleted.entry.id)
    }
    let at = min(deleted.index, firstDependent ?? next.count, next.count)

    var line = deleted.entry
    // A line added since the delete may have been minted the restored line's
    // sticky number (it was the highest). Two "Line 4"s would be worse than the
    // restored one renumbering, so it takes the next free number instead.
    if let num = line.num, next.contains(where: { $0.num == num }) { line.num = nil }
    next.insert(line, at: at)
    setEntries(next)
  }

  /**
   The receipt for a deleted line — everything `restore` needs to put it back
   as if it had never gone: the line, where it stood, and the references the
   delete froze.
   */
  /// The lines that link `id` — what deleting it would freeze into numbers.
  public func dependents(of id: String) -> [Entry] {
    entries.filter { $0.id != id && Calc.refs(in: $0.expr).contains(id) }
  }

  public struct DeletedLine: Equatable, Sendable {
    /// A line whose reference to the deleted one froze into a number.
    struct Thaw: Equatable, Sendable {
      /// The expression before the delete, reference and all.
      let live: String
      /// What the freeze left it as.
      let frozen: String
    }

    public let entry: Entry
    public let index: Int
    /// The tab it was cut from, as `tabEpoch` numbered it.
    let epoch: Int
    let thawed: [String: Thaw]
  }

  /**
   "Don't count in total" — the line stays, stays referenceable, and drops out
   of the total and of `{sum}`. That is what makes an input line ("People 4"), a
   subtotal mirror, or a number that is really a note possible without it adding
   itself to the bill.
   */
  public func toggleExcluded(id: String) {
    setEntries(
      entries.map { e in
        guard e.id == id else { return e }
        var out = e
        out.excluded = e.excluded == true ? nil : true
        return out
      })
  }

  // MARK: - Preferences

  /// Pick a colour scheme. There is no light/dark setting beside it: the
  /// scheme decides that.
  public func setScheme(_ id: Scheme.ID) {
    chosenScheme = id
    write(id.rawValue, to: .scheme)
    // So an older build on the user's other device follows as best it can.
    saveConfig()
  }

  public func setShowExpr(_ v: Bool) {
    showExpr = v
    saveConfig()
  }

  public func setShowTotal(_ v: Bool) {
    showTotal = v
    saveConfig()
  }

  public func setBracketsKey(_ v: Bool) {
    bracketsKey = v
    saveConfig()
  }

  // MARK: - The live tab's name and tags

  public func setTabName(_ name: String) {
    tabName = name
    saveLive()
    saveTabs()
  }

  public func setTags(_ next: [String]) {
    tags = next
    saveLive()
    saveTabs()
  }

  public func toggleTag(_ name: String) {
    setTags(tags.contains(name) ? tags.filter { $0 != name } : tags + [name])
  }

  /// Set the tags on any saved tab — or on the live tab when that tab is active.
  public func setTags(_ next: [String], forTab id: String) {
    if id == activeID {
      setTags(next)
      return
    }
    rawTabs = rawTabs.map { $0.id == id ? $0.migrated(to: next) : $0 }
    saveTabs()
  }

  // MARK: - The tag catalog
  //
  // The catalog is the source of truth for the chooser, the filter bar and
  // Settings. A tab may only reference catalog names, so creating a tag adds it
  // to the catalog first and then assigns it.

  /// Add a name to the catalog, or return the existing spelling of it.
  @discardableResult
  public func addCatalogTag(_ raw: String) -> String? {
    let name = normalizeTagName(raw)
    guard !name.isEmpty else { return nil }
    if let existing = catalog.first(where: { $0.lowercased() == name.lowercased() }) {
      return existing
    }
    catalog.append(name)
    saveCatalog()
    return name
  }

  /**
   Delete a catalog tag and cascade the removal to every tab and sheet that
   used it. Nothing asks first, so the receipt is what makes it safe: `restore`
   puts the tag back in the catalog and on everything it was taken off.
   */
  @discardableResult
  public func removeCatalogTag(_ name: String) -> DeletedTag? {
    // Where it sat, before it goes. Through `tabs`, so the open tab is read
    // with its live tags, which the archive's copy may be behind.
    let index = catalog.firstIndex(of: name)
    var onTabs: [String: Int] = [:]
    for tb in tabs {
      if let at = tb.resolvedTags.firstIndex(of: name) { onTabs[tb.id] = at }
    }
    var onSheets: [String: Int] = [:]
    for sh in sheets + (missingSheet.map { [$0] } ?? []) {
      if let at = sh.tags.firstIndex(of: name) { onSheets[sh.id] = at }
    }
    let unsaved = activeID == nil ? tags.firstIndex(of: name) : nil

    catalog.removeAll { $0 == name }
    rawTabs = rawTabs.map { tb in
      let next = tb.resolvedTags.filter { $0 != name }
      return next.count == tb.resolvedTags.count && tb.legacyTag == nil ? tb : tb.migrated(to: next)
    }
    tags.removeAll { $0 == name }
    if sheets.contains(where: { $0.tags.contains(name) }) {
      sheets = sheets.map { sh in
        var sh = sh
        sh.tags.removeAll { $0 == name }
        return sh
      }
      saveSheets()
    }
    missingSheet?.tags.removeAll { $0 == name }
    saveCatalog()
    saveLive()
    saveTabs()

    guard index != nil || !onTabs.isEmpty || !onSheets.isEmpty || unsaved != nil else {
      return nil
    }
    return DeletedTag(
      name: name, index: index, tabs: onTabs, sheets: onSheets, unsaved: unsaved, epoch: tabEpoch)
  }

  /**
   Undo a `removeCatalogTag`: the tag is back in the catalog where it stood,
   and back on every tab and sheet that carried it, in its old place among
   their tags.

   Whatever has gone since stays gone — a tab deleted meanwhile is not brought
   back to be tagged. And if the name has been made again in the meantime,
   perhaps in another case, that spelling is the tag now and is what goes back
   on, rather than a second tag beside it.
   */
  public func restore(_ deleted: DeletedTag) {
    let name: String
    if let existing = catalog.first(where: { $0.lowercased() == deleted.name.lowercased() }) {
      name = existing
    } else {
      name = deleted.name
      catalog.insert(name, at: min(deleted.index ?? catalog.count, catalog.count))
    }
    let put = { (tags: [String], at: Int) -> [String] in
      guard !tags.contains(name) else { return tags }
      var out = tags
      out.insert(name, at: min(at, out.count))
      return out
    }

    // The open tab's tags are the live ones; the archive's copy of it is
    // folded from them on read, and is left alone here.
    rawTabs = rawTabs.map { tb in
      guard tb.id != activeID, let at = deleted.tabs[tb.id] else { return tb }
      return tb.migrated(to: put(tb.resolvedTags, at))
    }
    if let id = activeID, let at = deleted.tabs[id] {
      tags = put(tags, at)
    } else if let at = deleted.unsaved, deleted.epoch == tabEpoch {
      // Still the tab it was taken off, saved since or not.
      tags = put(tags, at)
    }

    if !deleted.sheets.isEmpty {
      let next = sheets.map { sh -> Sheet in
        guard let at = deleted.sheets[sh.id] else { return sh }
        var sh = sh
        sh.tags = put(sh.tags, at)
        return sh
      }
      if next != sheets {
        sheets = next
        saveSheets()
      }
      if let missing = missingSheet, let at = deleted.sheets[missing.id] {
        missingSheet?.tags = put(missing.tags, at)
      }
    }
    saveCatalog()
    saveLive()
    saveTabs()
  }

  /// The receipt for a deleted tag: its name, its place in the catalog, and
  /// where it sat on everything that carried it.
  public struct DeletedTag: Equatable, Sendable {
    public let name: String
    /// Its place in the catalog. Nil if it was on tabs without being in it.
    let index: Int?
    /// By tab id: where it stood among that tab's tags.
    let tabs: [String: Int]
    /// The same, by sheet id.
    let sheets: [String: Int]
    /// Where it stood on the open tab, if that tab had not been saved.
    let unsaved: Int?
    /// The tab open at the time, as `tabEpoch` numbered it.
    let epoch: Int

    /// How many calculations it was taken off, the unsaved one included.
    public var calculations: Int { tabs.count + (unsaved == nil ? 0 : 1) }
    /// How many sheets.
    public var sheetCount: Int { sheets.count }
  }

  /// Rename a catalog tag and cascade the new name through every tab.
  public func renameCatalogTag(_ name: String, to rawNext: String) {
    let next = normalizeTagName(rawNext)
    guard !next.isEmpty, next != name else { return }
    let rename = { (arr: [String]) in dedupeTags(arr.map { $0 == name ? next : $0 }) }
    catalog = dedupeTags(catalog.map { $0 == name ? next : $0 })
    rawTabs = rawTabs.map { tb in
      tb.resolvedTags.contains(name) || tb.legacyTag == name
        ? tb.migrated(to: rename(tb.resolvedTags)) : tb
    }
    tags = rename(tags)
    if sheets.contains(where: { $0.tags.contains(name) }) {
      sheets = sheets.map { sh in
        var sh = sh
        sh.tags = rename(sh.tags)
        return sh
      }
      saveSheets()
    }
    if let missing = missingSheet { missingSheet?.tags = rename(missing.tags) }
    saveCatalog()
    saveLive()
    saveTabs()
  }

  // MARK: - Saving, opening and starting tabs

  /**
   The name a tab or a sheet takes when the user never gave it one: today's
   date — "Sat 26 Dec".

   Only the first of a day gets the date alone. Every launch and every "+"
   files the calculation being left, so a day of quick sums filled Saved with
   rows all called the same thing, told apart only by their totals. Once
   something filed already has the date, the next takes the time as well
   ("Sat 26 Dec, 14:32"), and a second within that minute is counted
   ("… (2)").

   `id` is the tab or sheet being named. It may hold today's name already —
   renamed to blank — and is not a clash with itself.
   */
  public func defaultTabName(_ date: Date = Date(), for id: String? = nil) -> String {
    let taken = Set(rawTabs.filter { $0.id != id }.map(\.name))
      .union(sheets.filter { $0.id != id }.map(\.name))
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_GB")
    f.setLocalizedDateFormatFromTemplate("EEEdMMM")
    let day = f.string(from: date)
    guard taken.contains(day) else { return day }

    // Joined by hand: what a locale puts between a date and a time is its own
    // affair ("at", a comma), and this is a name, compared again tomorrow.
    f.dateFormat = "HH:mm"
    let timed = "\(day), \(f.string(from: date))"
    var name = timed
    var count = 2
    while taken.contains(name) {
      name = "\(timed) (\(count))"
      count += 1
    }
    return name
  }

  /**
   Commit the live tab as a saved snapshot.

   `name` and `tags` may be passed to apply a fresh name or tag set atomically —
   the save sheet hands back both at once, and reading them from state would
   read what has not been set yet.
   */
  public func saveDraft(name overrideName: String? = nil, tags overrideTags: [String]? = nil) {
    guard !entries.isEmpty else { return }
    let id = activeID ?? mintID()
    let nextTags = overrideTags ?? tags
    let trimmed = (overrideName ?? tabName).trimmingCharacters(in: .whitespacesAndNewlines)
    let name = trimmed.isEmpty ? defaultTabName(for: id) : trimmed

    let snap = Tab(
      id: id, name: name, tags: nextTags, entries: entries, savedAt: Self.now())
    if rawTabs.contains(where: { $0.id == id }) {
      rawTabs = rawTabs.map { $0.id == id ? snap : $0 }
    } else {
      rawTabs.insert(snap, at: 0)
    }
    activeID = id
    tabName = name
    tags = nextTags
    saveLive()
    saveTabs()
  }

  /// Fold the current live edits back into whichever tab is being left.
  private func commitActive() {
    guard let activeID else {
      if !entries.isEmpty { saveDraft() }
      return
    }
    rawTabs = rawTabs.map { tb in
      guard tb.id == activeID else { return tb }
      var out = tb.migrated(to: tags)
      out.name = tabName
      out.entries = entries
      out.savedAt = Self.now()
      return out
    }
  }

  /**
   Open a saved tab, folding the one being left back into the archive.

   The tab being opened becomes the active one *before* its lines go live.
   The live save folds the live list into whichever tab `activeID` names, and
   while it still named the tab being left, opening X from Y wrote X's lines
   over Y on disk. Nothing saved which tab was open either, so after a relaunch the
   app came back on Y — holding X's lines, with Y's own gone. In memory all was
   well, which is why it only showed after the app had been killed.
   */
  public func openTab(id: String) {
    guard id != activeID, let tb = rawTabs.first(where: { $0.id == id }) else { return }
    leaveSheet()
    commitActive()  // never lose the tab being left
    activeID = id
    tabName = tb.name
    tags = tb.resolvedTags
    setEntries(tb.entries)  // saves the archive, the tab left behind included
    saveLive()
    swapTab()
  }

  /// Start a fresh, unsaved tab, in place of whatever is open: a sheet is
  /// left, a calculation is filed, scratch (`isScratch`) is dropped.
  public func newTab() {
    leaveSheet()
    fileCalculation()
    saveLive()
    swapTab()
  }

  /**
   File the open calculation and leave an empty, unsaved one: what starting a
   calculation and opening a sheet both do first. The caller saves
   `tally:live`, which it may have more to say in.

   As with `openTab`, the tab being left stops being the active one before the
   live list empties: otherwise the live save wrote the empty list over it, and
   — with `tally:live` unsaved, still naming it — the first line typed on the
   new tab came back after a relaunch as that saved tab's only line.
   */
  private func fileCalculation() {
    // Scratch is in no snapshot, so there is nothing to fold and nothing to
    // save: it goes when the live list empties.
    let scratch = isScratch
    if !scratch { commitActive() }  // never lose the tab being left
    activeID = nil
    tabName = ""
    tags = []
    setEntries([])
    // An unsaved tab's live saves leave the archive alone (`saveLiveTab`), so
    // the fold of the tab just left is saved here.
    if !scratch { saveTabs() }
  }

  /**
   A quick sum nobody kept: one line with no note, on a tab that was never
   saved, named or tagged. Starting afresh drops it instead of filing it —
   filed, every "what is 15% of 80" became a row in Saved named for the day,
   and the calculations worth coming back to were lost among them.

   Anything more is kept as ever: a second line, a note, a name or a tag each
   say the calculation was more than a number read off the screen. So is
   opening another tab or a shared one, which still file whatever is left
   (`openTab`, `importTab`): going to look something up is not starting again.
   */
  private var isScratch: Bool {
    guard activeID == nil, entries.count == 1, tags.isEmpty else { return false }
    return tabName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && entries[0].note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  /**
   Open on a clean tab: what a launch does, once the store has loaded.

   A launch is the only time this runs. Coming back from the background is the
   same process picking up where it left off — a hop to Messages to copy a
   number must find the sum as it was — so nothing here is tied to the scene
   going active. Whatever was on screen is filed as `newTab` files it (named
   for the day if it had no name), so it is one tap away in Saved — unless it
   was scratch (`isScratch`), which is dropped.

   Left alone:
   - an open sheet, which is still open: there is no calculation behind it to
     file, and a sheet is a document to come back to;
   - a tab that is already clean, so a launch writes nothing for it;
   - the sample a fresh install opens on, until it has been touched. It is
     never written until then, so a live list with nothing on disk behind it
     is the seed — and filing it would put a tab the user never made in Saved.
   */
  public func startFresh() {
    guard hydrated, !startedFresh else { return }
    startedFresh = true
    guard activeID != nil || !entries.isEmpty,
      storage.string(for: .entries) != nil
    else { return }
    // `newTab`, but for leaving an open sheet.
    fileCalculation()
    saveLive()
    swapTab()
  }

  /// Once per process: a second load (another window's) must not clear a tab
  /// the user has started since.
  private var startedFresh = false

  /**
   Delete a saved tab. Deleting the open one leaves the editor on a new,
   empty calculation. Nothing asks first: the receipt is what `restore` needs
   to put the tab back.
   */
  @discardableResult
  public func deleteTab(id: String) -> DeletedTab? {
    // Through `tabs`, so the open tab goes into the receipt with its live
    // edits rather than as the archive last had it.
    let folded = tabs
    let index = folded.firstIndex { $0.id == id }
    let wasOpen = id == activeID
    rawTabs.removeAll { $0.id == id }
    if wasOpen {
      activeID = nil
      setEntries([])
      tabName = ""
      tags = []
      swapTab()
    }
    saveLive()
    saveTabs()
    guard let index else { return nil }
    return DeletedTab(tab: folded[index], index: index, wasOpen: wasOpen, epoch: tabEpoch)
  }

  /**
   Undo a `deleteTab`: the tab is back in the archive as it was, date and all,
   so it returns to its own place in Saved.

   If it was the one on screen, and nothing has been started in the empty
   calculation the delete left, it is opened again. Once something has, it is
   only filed — the undo must not take what is being typed off the screen.
   A tag deleted meanwhile does not come back with it: a tab may only carry
   catalog names.
   */
  public func restore(_ deleted: DeletedTab) {
    guard !rawTabs.contains(where: { $0.id == deleted.tab.id }) else { return }
    var tab = deleted.tab
    let kept = tab.resolvedTags.filter(catalog.contains)
    if kept != tab.resolvedTags { tab = tab.migrated(to: kept) }
    rawTabs.insert(tab, at: min(deleted.index, rawTabs.count))

    if deleted.wasOpen, deleted.epoch == tabEpoch, homeIsUntouched {
      // Active before the lines go live, as in `openTab`.
      activeID = tab.id
      tabName = tab.name
      tags = tab.resolvedTags
      setEntries(tab.entries)
      saveLive()
      swapTab()
    } else {
      saveTabs()
    }
  }

  /// The receipt for a deleted tab: the tab, and where it stood.
  public struct DeletedTab: Equatable, Sendable {
    public let tab: Tab
    let index: Int
    /// It was the tab on screen.
    let wasOpen: Bool
    /// The empty tab the delete left, as `tabEpoch` numbered it.
    let epoch: Int
  }

  /// Home is the new calculation a delete left, with nothing done to it: no
  /// line, no name, no tag, and no sheet open in its place.
  private var homeIsUntouched: Bool {
    openSheetID == nil && activeID == nil && entries.isEmpty && tabName.isEmpty && tags.isEmpty
  }

  /**
   File an externally sourced snapshot (a share link) as a new saved tab and
   open it. Unknown tags join the catalog, since a tab may only reference
   catalog names.
   */
  @discardableResult
  public func importTab(name: String, tags importedTags: [String], entries imported: [Entry])
    -> String
  {
    let id = mintID()
    let cleanTags = dedupeTags(importedTags.map(normalizeTagName).filter { !$0.isEmpty })
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)

    // Fresh local ids, so an imported line cannot collide with one already
    // minted here, with reference tokens rewritten to match.
    let localised = remapIDs(imported)

    leaveSheet()
    commitActive()  // never lose the tab being left — same as openTab
    // Named after the tab being left is filed: that one may have just taken
    // today's date, and an unnamed import must not take it again.
    let snap = Tab(
      id: id, name: trimmed.isEmpty ? defaultTabName(for: id) : trimmed, tags: cleanTags,
      entries: localised, savedAt: Self.now())
    if !cleanTags.isEmpty { catalog = dedupeTags(catalog + cleanTags) }
    rawTabs.insert(snap, at: 0)
    // Active before the lines go live, as in `openTab`, so the live save
    // folds them into the imported tab and not into the one being left.
    tabName = snap.name
    tags = cleanTags
    activeID = id
    setEntries(localised)
    swapTab()
    saveCatalog()
    saveLive()
    saveTabs()
    return id
  }

  /**
   Give imported entries fresh local ids, rewriting `{e123}` reference tokens to
   match. `{sum}` tokens pass through untouched.
   */
  public func remapIDs(_ imported: [Entry]) -> [Entry] {
    var map: [String: String] = [:]
    for e in imported { map[e.id] = mintID() }
    return imported.map { e in
      var out = e
      out.id = map[e.id] ?? e.id
      if !e.expr.isEmpty {
        var rebuilt = ""
        var last = e.expr.startIndex
        for m in e.expr.matches(of: Calc.refPattern) {
          rebuilt += e.expr[last..<m.range.lowerBound]
          let id = String(m.1)
          rebuilt += map[id].map { "{\($0)}" } ?? String(m.0)
          last = m.range.upperBound
        }
        rebuilt += e.expr[last...]
        out.expr = rebuilt
      }
      return out
    }
  }

  // MARK: - Sheets
  //
  // A sheet has no live copy the way a tab has: the screen works on its own
  // copy and hands it back here as it changes (`fileSheet`), and is told what
  // the sheet came to if another device has changed it meanwhile.
  // There is no Save step for the user either — a sheet is filed from the
  // moment it has something in it.

  /// A filed sheet — or the open one, though a push has just left it out.
  public func sheet(id: String) -> Sheet? {
    sheets.first { $0.id == id } ?? (missingSheet?.id == id ? missingSheet : nil)
  }

  /// Start a sheet and open it in the calculation's place, filing the
  /// calculation as `newTab` does. Left with nothing typed and no name, it is
  /// thrown away again (`leaveSheet`).
  @discardableResult
  public func newSheet() -> String {
    leaveSheet()
    fileCalculation()
    let sheet = Sheet.blank(id: "s" + UUID().uuidString.lowercased(), savedAt: Self.now())
    sheets.insert(sheet, at: 0)
    saveSheets()
    openSheetID = sheet.id
    saveLive()
    swapTab()
    return sheet.id
  }

  /// Open a filed sheet in place of whatever is open.
  public func openSheet(id: String) {
    guard id != openSheetID, sheet(id: id) != nil else { return }
    leaveSheet()
    fileCalculation()
    openSheetID = id
    saveLive()
    swapTab()
  }

  /// Stop showing the open sheet, with everything typed in it saved, and drop
  /// it if nothing was. The caller says what opens instead, and saves that.
  private func leaveSheet() {
    guard let id = openSheetID else { return }
    flushOpenSheet?()  // while the sheet is still the open one
    flushOpenSheet = nil
    openSheetID = nil
    missingSheet = nil
    discardSheetIfBlank(id: id)
  }

  /**
   File what the screen has done to a sheet since `base`, the grid it last
   agreed with the store on, and say what the sheet is now.

   Nothing done is nothing written. A caret can sit in a cell for days, and
   writing its grid back as it left would put an old copy over another
   device's edits, or bring back a sheet deleted there. What was done goes on
   top of whatever has arrived since (`Sheet.merged`).
   */
  public func fileSheet(_ sheet: Sheet, since base: Sheet, caret: Sheet.Pos? = nil) -> Sheet.Merge {
    let stored = self.sheet(id: sheet.id) ?? base
    let out = sheet.merged(since: base, onto: stored, caret: caret)
    if !out.sheet.hasSameGrid(as: stored) { saveSheet(out.sheet) }
    return out
  }

  /**
   Write a sheet's grid back: its cells, its columns' settings and whether the
   totals show. The name and the tags are not taken from `sheet` — they are
   changed here, by `renameSheet` and `setTags(_:forSheet:)`, and the screen's
   working copy may be older than either.

   The date moves only when something actually changed: opening a sheet to
   look must not send it to the top of Saved.
   */
  public func saveSheet(_ sheet: Sheet) {
    // Gone from under the screen — deleted or dropped on another device while
    // it was open here. What was typed since wins, so it is filed again.
    if self.sheet(id: sheet.id) == nil {
      refile(sheet)
      return
    }
    updateSheet(id: sheet.id) {
      $0.cells = sheet.cells
      $0.columns = sheet.columns
      $0.showTotals = sheet.showTotals
    }
  }

  /// Put a sheet back that is no longer among the filed ones.
  private func refile(_ sheet: Sheet) {
    var filed = sheet
    filed.savedAt = Self.now()
    sheets.insert(filed, at: 0)
    missingSheet = nil
    saveSheets()
  }

  private func updateSheet(id: String, _ change: (inout Sheet) -> Void) {
    guard let i = sheets.firstIndex(where: { $0.id == id }) else {
      // The open sheet, dropped by a push: changing it files it again.
      guard let missing = missingSheet, missing.id == id else { return }
      var next = missing
      change(&next)
      if next != missing { refile(next) }
      return
    }
    var next = sheets[i]
    change(&next)
    guard next != sheets[i] else { return }
    next.savedAt = Self.now()
    sheets[i] = next
    saveSheets()
  }

  /**
   Delete a sheet. Deleting the open one leaves home on a new calculation.
   Nothing asks first: the receipt is what `restore` needs to put it back.

   No receipt for a sheet that was not filed — the open one, already dropped
   by another device's push. There is nothing here to put back.
   */
  @discardableResult
  public func deleteSheet(id: String) -> DeletedSheet? {
    let wasOpen = id == openSheetID
    if wasOpen {
      // A cell with the caret in it is written first, while the sheet is
      // still the open one, so the receipt holds everything that was typed.
      // Not `leaveSheet` after that: nothing the screen does as it goes may
      // file the sheet again.
      flushOpenSheet?()
      flushOpenSheet = nil
      openSheetID = nil
      missingSheet = nil
      saveLive()
      swapTab()
    }
    guard let index = sheets.firstIndex(where: { $0.id == id }) else { return nil }
    let sheet = sheets.remove(at: index)
    saveSheets()
    return DeletedSheet(sheet: sheet, index: index, wasOpen: wasOpen, epoch: tabEpoch)
  }

  /**
   Undo a `deleteSheet`: the sheet is filed again as it was, date and all, and
   opened again if it was the one on screen and nothing has been started in
   the calculation the delete left (as `restore` does for a tab).
   */
  public func restore(_ deleted: DeletedSheet) {
    guard sheet(id: deleted.sheet.id) == nil else { return }
    var sh = deleted.sheet
    sh.tags = sh.tags.filter(catalog.contains)
    sheets.insert(sh, at: min(deleted.index, sheets.count))
    saveSheets()
    guard deleted.wasOpen, deleted.epoch == tabEpoch, homeIsUntouched else { return }
    openSheetID = sh.id
    saveLive()
    swapTab()
  }

  /// The receipt for a deleted sheet: the sheet, and where it stood.
  public struct DeletedSheet: Equatable, Sendable {
    public let sheet: Sheet
    let index: Int
    /// It was the sheet on screen.
    let wasOpen: Bool
    /// The calculation the delete left, as `tabEpoch` numbered it.
    let epoch: Int
  }

  /// A new sheet nobody typed in is not worth a row in Saved.
  public func discardSheetIfBlank(id: String) {
    guard let sh = sheet(id: id), sh.isAbandoned else { return }
    deleteSheet(id: id)
  }

  /// A blank name falls back to today's date, as a tab's does.
  public func renameSheet(id: String, to raw: String) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let name = trimmed.isEmpty ? defaultTabName(for: id) : trimmed
    updateSheet(id: id) { $0.name = name }
  }

  public func setTags(_ next: [String], forSheet id: String) {
    updateSheet(id: id) { $0.tags = next }
  }

  private func swapTab() { tabEpoch += 1 }

  /// Milliseconds since the epoch, matching what `Date.now()` wrote.
  static func now() -> Int { Int(Date().timeIntervalSince1970 * 1000) }
}

// MARK: - Persisted documents
//
// These mirror what the React Native build writes, exactly. See Models.swift on
// why that matters. `tally:live` is the exception: this build's own, and it
// never leaves the device.

/// `tally:live` — what is open on this device: which tab, with its name and
/// tags, or which sheet.
struct LiveDocument: Codable, Equatable {
  var activeId: String?
  var tabName: String
  var tags: [String]
  /// Absent when no sheet is open, and in anything written before sheets
  /// opened at home.
  var sheetId: String?
}

/// `tally:tagcatalog` — stored as `[{ name }]`, tolerating a bare string array.
struct CatalogDocument: Decodable {
  struct Item: Codable {
    let name: String
  }
  let names: [String]

  init(from decoder: Decoder) throws {
    var c = try decoder.unkeyedContainer()
    var out: [String] = []
    while !c.isAtEnd {
      if let s = try? c.decode(String.self) {
        out.append(s)
      } else if let item = try? c.decode(Item.self) {
        out.append(item.name)
      } else {
        _ = try? c.decode(AnyCodable.self)  // skip something unrecognised
      }
    }
    names = out
  }

  private struct AnyCodable: Decodable {}
}

/// `tally:config` — preferences, plus (from builds before `tally:live`) which
/// tab is open. This build reads that part once, at load, and never writes it.
struct ConfigDocument: Codable {
  var themeMode: ThemeMode?
  var accent: String?
  var showExpr: Bool?
  var showTotal: Bool?
  var bracketsKey: Bool?
  /// Written as `null` when no tab is active, so its presence and its value are
  /// different things — hence `hasActiveIDKey`.
  var activeId: String?
  var tabName: String?
  var tags: [String]?
  /// Legacy singular tag from older builds.
  var tag: String?

  /// True when the document actually carried the key, null or not. A document
  /// that never mentions `activeId` must not close the open tab.
  var hasActiveIDKey = false

  enum CodingKeys: String, CodingKey {
    case themeMode, accent, showExpr, showTotal, bracketsKey, activeId, tabName, tags, tag
  }

  init(
    themeMode: ThemeMode?, accent: String?, showExpr: Bool?, showTotal: Bool?,
    bracketsKey: Bool? = nil, activeId: String?, tabName: String?, tags: [String]?,
    tag: String? = nil
  ) {
    self.themeMode = themeMode
    self.accent = accent
    self.showExpr = showExpr
    self.showTotal = showTotal
    self.bracketsKey = bracketsKey
    self.activeId = activeId
    self.tabName = tabName
    self.tags = tags
    self.tag = tag
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    themeMode = try c.decodeIfPresent(ThemeMode.self, forKey: .themeMode)
    accent = try c.decodeIfPresent(String.self, forKey: .accent)
    showExpr = try c.decodeIfPresent(Bool.self, forKey: .showExpr)
    showTotal = try c.decodeIfPresent(Bool.self, forKey: .showTotal)
    bracketsKey = try c.decodeIfPresent(Bool.self, forKey: .bracketsKey)
    activeId = try c.decodeIfPresent(String.self, forKey: .activeId)
    hasActiveIDKey = c.contains(.activeId)
    tabName = try c.decodeIfPresent(String.self, forKey: .tabName)
    tags = try c.decodeIfPresent([String].self, forKey: .tags)
    tag = try c.decodeIfPresent(String.self, forKey: .tag)
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encodeIfPresent(themeMode, forKey: .themeMode)
    try c.encodeIfPresent(accent, forKey: .accent)
    try c.encodeIfPresent(showExpr, forKey: .showExpr)
    try c.encodeIfPresent(showTotal, forKey: .showTotal)
    try c.encodeIfPresent(bracketsKey, forKey: .bracketsKey)
    // Absent, never null, when no tab is given: an older build reads a null as
    // "close the open tab", and this build never writes one (see `saveConfig`).
    try c.encodeIfPresent(activeId, forKey: .activeId)
    try c.encodeIfPresent(tabName, forKey: .tabName)
    try c.encodeIfPresent(tags, forKey: .tags)
    // `tag` is never written; it only ever arrives from an older build.
  }
}
