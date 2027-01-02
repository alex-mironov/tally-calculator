// StoreTests.swift — the store and its persistence.
//
// Unlike the engine, pipeline and JSON suites, these expectations are written
// by hand: the behaviours here are decisions the app makes rather than numbers
// it has to reproduce. What they guard is the set of rules that were only
// discoverable from the React version's comments — the ones a reimplementation
// would quietly drop:
//
//   · tabEpoch, not activeID, is what says "the tab was swapped"
//   · nothing persists until the first load has finished
//   · a corrupt or half-synced document leaves state alone
//   · the active tab's live edits are folded into `tabs` on read
//   · leaving a tab never loses it
//   · an older build's config cannot repaint a scheme the user chose
//   · the open tab is each device's own; only the archive is shared
import Foundation
import Testing

@testable import TallyKit

@MainActor
private func makeStore(
  _ seeded: [StorageKey: String] = [:], loaded: Bool = true, seedEntries: Bool = false
) -> (TallyStore, MemoryStore) {
  let backing = MemoryStore(Dictionary(uniqueKeysWithValues: seeded.map { ($0.rawValue, $1) }))
  let store = TallyStore(storage: Storage(local: backing), seeded: seedEntries)
  if loaded { store.load() }
  return (store, backing)
}

private func json(_ value: some Encodable) -> String {
  String(data: try! JSONEncoder().encode(value), encoding: .utf8)!
}

@MainActor
@Suite("TallyStore")
struct StoreTests {

  // MARK: - The live list

  @Test("every write to the live list runs the reference pipeline")
  func writesRunThePipeline() {
    let (store, _) = makeStore()
    // Ids are always `e<digits>` — that is the only shape `{…}` matches as a
    // reference, and the only shape the store mints.
    store.setEntries([Entry(id: "e1", value: 10), Entry(id: "e2", expr: "{e1}×3", value: 0)])
    // The pipeline assigned sticky numbers and recomputed the reference — none
    // of which the caller did.
    #expect(store.entries.map(\.num) == [1, 2])
    #expect(store.entries[1].value == 30)
    #expect(store.total == 40)
  }

  @Test("deleting a referenced line freezes its value rather than breaking it")
  func deleteFreezes() {
    let (store, _) = makeStore()
    store.setEntries([Entry(id: "e1", value: 10), Entry(id: "e2", expr: "{e1}×3", value: 0)])
    store.delete(id: "e1")
    #expect(store.entries.count == 1)
    #expect(store.entries[0].expr == "10×3")
    #expect(store.entries[0].error == nil)
  }

  @Test("restoring a deleted line puts it back in place, and its references back to live")
  func restoreThaws() throws {
    let (store, _) = makeStore()
    store.setEntries([
      Entry(id: "e1", value: 10), Entry(id: "e2", value: 4),
      Entry(id: "e3", expr: "{e2}×3", value: 0),
    ])
    let receipt = try #require(store.delete(id: "e2"))
    #expect(store.entries[1].expr == "4×3")  // frozen, as deleting always has

    store.restore(receipt)
    #expect(store.entries.map(\.id) == ["e1", "e2", "e3"])
    #expect(store.entries[1].num == 2)  // its sticky number, not a fresh one
    #expect(store.entries[2].expr == "{e2}×3")
    // Live again: editing the restored line ripples into its dependent.
    store.replace(Entry(id: "e2", value: 5, num: 2))
    #expect(store.entries[2].value == 15)
  }

  @Test("a restore leaves alone a frozen line the user has edited since")
  func restoreKeepsEdits() throws {
    let (store, _) = makeStore()
    store.setEntries([Entry(id: "e1", value: 10), Entry(id: "e2", expr: "{e1}+1", value: 0)])
    let receipt = try #require(store.delete(id: "e1"))
    store.replace(Entry(id: "e2", expr: "7+1", value: 8, num: 2))
    store.restore(receipt)
    #expect(store.entries.map(\.id) == ["e1", "e2"])
    #expect(store.entries[1].expr == "7+1")
    #expect(store.entries[1].value == 8)
  }

  @Test("a restore doesn't hand out a sticky number a newer line already took")
  func restoreRenumbers() throws {
    let (store, _) = makeStore()
    store.setEntries([Entry(id: "e1", value: 1), Entry(id: "e2", value: 2)])
    let receipt = try #require(store.delete(id: "e2"))
    store.append(Entry(id: "e3", value: 3))  // minted num 2, the highest left + 1
    store.restore(receipt)
    #expect(store.entries.map(\.id) == ["e1", "e2", "e3"])
    #expect(Set(store.entries.compactMap(\.num)).count == 3)
  }

  @Test("a receipt is only good on the tab it was cut from")
  func restoreAfterSwapIsANoOp() throws {
    let (store, _) = makeStore()
    store.setEntries([Entry(id: "e1", value: 1)])
    let receipt = try #require(store.delete(id: "e1"))
    store.newTab()
    store.restore(receipt)
    #expect(store.entries.isEmpty)
    #expect(store.delete(id: "nope") == nil)
  }

  @Test("excluding a line drops it from the total but keeps it referenceable")
  func excluding() {
    let (store, _) = makeStore()
    store.setEntries([
      Entry(id: "e1", value: 10), Entry(id: "e2", value: 4),
      Entry(id: "e3", expr: "{sum}÷{e2}", value: 0),
    ])
    #expect(store.entries[2].value == 3.5)  // (10 + 4) ÷ 4
    store.toggleExcluded(id: "e2")
    #expect(store.entries[2].value == 2.5)  // 10 ÷ 4 — e2 is referenced, not counted
    #expect(store.total == 12.5)
    store.toggleExcluded(id: "e2")
    #expect(store.entries[1].excluded == nil)
  }

  @Test("ids are minted past anything already on disk")
  func idCounter() {
    let stored = [Entry(id: "e900", value: 1)]
    let (store, _) = makeStore([.entries: json(stored)])
    #expect(store.mintID() == "e901")
  }

  // MARK: - Swapping tabs

  @Test("tabEpoch, not activeID, is what marks a swap")
  func epochMarksSwaps() {
    let (store, _) = makeStore()
    store.setEntries([Entry(id: "e1", value: 1)])
    store.saveDraft(name: "One")
    let firstID = store.activeID

    let before = store.tabEpoch
    store.newTab()
    // The case activeID cannot express: a new tab started from an already-saved
    // one leaves activeID nil, and starting *another* leaves it nil again.
    #expect(store.activeID == nil)
    #expect(store.tabEpoch == before + 1)

    store.setEntries([Entry(id: "e2", value: 2)])
    let second = store.tabEpoch
    store.newTab()
    #expect(store.activeID == nil)  // unchanged either side…
    #expect(store.tabEpoch == second + 1)  // …but the editor still learns of it
    #expect(firstID != nil)
  }

  @Test("leaving a tab never loses it")
  func leavingCommits() {
    let (store, _) = makeStore()
    store.setEntries([Entry(id: "e1", value: 5)])
    store.saveDraft(name: "Groceries")
    let saved = store.activeID!

    // Edit it, then walk away without saving.
    store.append(Entry(id: "e2", value: 7))
    store.newTab()
    #expect(store.entries.isEmpty)

    // The edit is in the archive, not gone.
    let archived = store.tabs.first { $0.id == saved }!
    #expect(archived.entries.count == 2)
    #expect(archived.total == 12)
  }

  @Test("an unsaved tab is filed rather than dropped when a new one starts")
  func unsavedTabIsFiled() {
    let (store, _) = makeStore()
    store.setEntries([Entry(id: "e1", value: 3), Entry(id: "e2", value: 4)])
    #expect(store.tabs.isEmpty)
    store.newTab()
    #expect(store.tabs.count == 1)
    // It took today's date as a name, having never been given one.
    #expect(!store.tabs[0].name.isEmpty)
  }

  // MARK: - Scratch

  @Test("one line nobody kept is dropped, not filed, when a new tab starts")
  func scratchIsDropped() {
    let (store, backing) = makeStore()
    store.setEntries([Entry(id: "e1", expr: "80×0.15", value: 0)])
    let epoch = store.tabEpoch
    store.newTab()
    #expect(store.entries.isEmpty)
    #expect(store.tabs.isEmpty)
    #expect(store.tabEpoch == epoch + 1)  // the screen still learns of the swap
    // Nor is an archive written for it.
    #expect(backing.values[StorageKey.tabs.rawValue] == nil)

    // Gone for good, not waiting on disk for the next launch.
    let relaunched = TallyStore(storage: Storage(local: backing), seeded: false)
    relaunched.load()
    #expect(relaunched.entries.isEmpty)
    #expect(relaunched.tabs.isEmpty)
  }

  @Test("a note, a name, a tag or a second line each make a tab worth filing")
  func scratchIsOnlyABareLine() {
    let (store, _) = makeStore()
    store.setEntries([Entry(id: "e1", note: "Deposit", value: 300)])
    store.newTab()
    #expect(store.tabs.count == 1)

    store.setEntries([Entry(id: "e2", value: 3)])
    store.setTabName("Fuel")
    store.newTab()
    #expect(store.tabs.map(\.name).contains("Fuel"))

    store.setEntries([Entry(id: "e3", value: 3)])
    store.setTags(["Trip"])
    store.newTab()
    #expect(store.tabs.count == 3)

    store.setEntries([Entry(id: "e4", value: 3), Entry(id: "e5", value: 4)])
    store.newTab()
    #expect(store.tabs.count == 4)

    // A note of nothing but spaces is no note.
    store.setEntries([Entry(id: "e6", note: "  ", value: 3)])
    store.newTab()
    #expect(store.tabs.count == 4)
  }

  @Test("a saved tab cut down to one line is still folded back, not dropped")
  func savedTabIsNeverScratch() {
    let (store, _) = makeStore()
    store.setEntries([Entry(id: "e1", value: 5), Entry(id: "e2", value: 7)])
    store.saveDraft()
    let saved = store.activeID!
    store.delete(id: "e2")
    store.newTab()
    #expect(store.tabs.first { $0.id == saved }?.entries.map(\.id) == ["e1"])
  }

  @Test("opening a saved tab still files one line left on screen")
  func openingFilesScratch() {
    let (store, _) = makeStore()
    store.setEntries([Entry(id: "e1", value: 1), Entry(id: "e2", value: 2)])
    store.saveDraft(name: "Kept")
    let kept = store.activeID!
    store.newTab()

    // Going to look something up is not starting again.
    store.setEntries([Entry(id: "e3", value: 9)])
    store.openTab(id: kept)
    #expect(store.tabs.count == 2)
    #expect(store.tabs.contains { $0.entries.map(\.id) == ["e3"] })
  }

  @Test("opening a sheet drops scratch as starting a new tab does")
  func sheetDropsScratch() {
    let (store, _) = makeStore()
    store.setEntries([Entry(id: "e1", value: 9)])
    store.newSheet()
    #expect(store.entries.isEmpty)
    #expect(store.tabs.isEmpty)
  }

  @Test("the active tab's live edits are folded into `tabs` on read")
  func activeTabFolds() {
    let (store, _) = makeStore()
    store.setEntries([Entry(id: "e1", value: 1)])
    store.saveDraft(name: "Trip", tags: ["Trip"])
    let id = store.activeID!

    store.append(Entry(id: "e2", value: 2))
    store.setTabName("Lisbon")

    let folded = store.tabs.first { $0.id == id }!
    #expect(folded.name == "Lisbon")
    #expect(folded.entries.count == 2)
    #expect(folded.tags == ["Trip"])
  }

  @Test("opening a saved tab survives a relaunch, and so does the tab left behind")
  func openingSurvivesRelaunch() {
    let (store, backing) = makeStore()
    store.setEntries([Entry(id: "e1", value: 1)])
    store.saveDraft(name: "X")
    let x = store.activeID!
    store.newTab()
    store.setEntries([Entry(id: "e2", value: 2)])
    store.saveDraft(name: "Y")
    let y = store.activeID!

    store.openTab(id: x)

    // Killed straight after, before any other write: a fresh store reads it
    // all back off disk.
    let relaunched = TallyStore(storage: Storage(local: backing), seeded: false)
    relaunched.load()
    #expect(relaunched.activeID == x)
    #expect(relaunched.tabName == "X")
    #expect(relaunched.entries.map(\.id) == ["e1"])
    #expect(relaunched.tabs.first { $0.id == x }?.entries.map(\.id) == ["e1"])
    #expect(relaunched.tabs.first { $0.id == y }?.entries.map(\.id) == ["e2"])
  }

  @Test("a new tab started from a saved one survives a relaunch, and so does the saved one")
  func newTabSurvivesRelaunch() {
    let (store, backing) = makeStore()
    store.setEntries([Entry(id: "e1", value: 1)])
    store.saveDraft(name: "X")
    let x = store.activeID!

    store.newTab()
    store.append(Entry(id: "e5", value: 5))

    let relaunched = TallyStore(storage: Storage(local: backing), seeded: false)
    relaunched.load()
    #expect(relaunched.activeID == nil)
    #expect(relaunched.entries.map(\.id) == ["e5"])
    #expect(relaunched.tabs.first { $0.id == x }?.entries.map(\.id) == ["e1"])
  }

  // MARK: - The name an unnamed tab takes

  @Test("only the first unnamed tab of a day is named for the date alone")
  func defaultNameIsNotRepeated() {
    let (store, _) = makeStore()
    let noon = Date(timeIntervalSince1970: 1_798_286_400)
    let day = store.defaultTabName(noon)

    store.setEntries([Entry(id: "e1", value: 1)])
    store.saveDraft(name: day)
    let first = store.activeID!
    store.newTab()
    // The date is taken, so the next carries the time…
    let timed = store.defaultTabName(noon)
    #expect(timed.hasPrefix(day + ", "))

    store.setEntries([Entry(id: "e2", value: 2)])
    store.saveDraft(name: timed)
    store.newTab()
    // …and one more in the same minute is counted.
    #expect(store.defaultTabName(noon) == timed + " (2)")

    // The tab that has the date keeps it when it is renamed to blank.
    #expect(store.defaultTabName(noon, for: first) == day)
    // Another day starts again from the date alone.
    let next = store.defaultTabName(noon.addingTimeInterval(86_400))
    #expect(next != day && !next.contains(","))
  }

  @Test("tabs filed unnamed on one day do not share a name")
  func filedTabsAreToldApart() {
    let (store, _) = makeStore()
    for value in 1...3 {
      store.setEntries([
        Entry(id: "e\(value)", value: Double(value)), Entry(id: "e\(value)0", value: 1),
      ])
      store.newTab()  // files it, as "+" and a launch do
    }
    // An unnamed import files the tab being left first, then names itself.
    store.setEntries([Entry(id: "e4", value: 4)])
    store.importTab(name: "", tags: [], entries: [Entry(id: "e1", value: 9)])

    let names = store.tabs.map(\.name)
    #expect(names.count == 5)
    #expect(Set(names).count == 5)
    #expect(!names.contains(""))
  }

  @Test("a sheet named for the day is not repeated either")
  func defaultNameCountsSheets() {
    let (store, _) = makeStore()
    let id = store.newSheet()
    store.renameSheet(id: id, to: "")
    let day = store.sheet(id: id)!.name
    #expect(!day.isEmpty)
    // Blank again: it is the one that has the date, and keeps it.
    store.renameSheet(id: id, to: " ")
    #expect(store.sheet(id: id)!.name == day)

    store.newTab()
    store.setEntries([Entry(id: "e1", value: 1)])
    store.saveDraft()
    #expect(store.tabName != day)
    #expect(store.tabName.hasPrefix(day))
  }

  // MARK: - Launch

  @Test("a launch opens on a clean tab, with the one left behind filed in Saved")
  func launchStartsFresh() {
    let (store, backing) = makeStore()
    store.setEntries([Entry(id: "e1", value: 3), Entry(id: "e2", value: 4)])

    let relaunched = TallyStore(storage: Storage(local: backing), seeded: false)
    relaunched.load()
    let epoch = relaunched.tabEpoch
    relaunched.startFresh()
    #expect(relaunched.entries.isEmpty)
    #expect(relaunched.activeID == nil)
    #expect(relaunched.tabEpoch != epoch)  // the draft line resets with it
    #expect(relaunched.tabs.count == 1)
    #expect(relaunched.tabs[0].entries.map(\.id) == ["e1", "e2"])

    // Only once per process: a tab started since is not cleared again.
    relaunched.append(Entry(id: "e9", value: 9))
    relaunched.startFresh()
    #expect(relaunched.entries.map(\.id) == ["e9"])
  }

  @Test("a launch drops one line nobody kept, and files nothing for it")
  func launchDropsScratch() {
    let (store, backing) = makeStore()
    store.setEntries([Entry(id: "e1", value: 3)])

    let relaunched = TallyStore(storage: Storage(local: backing), seeded: false)
    relaunched.load()
    #expect(relaunched.entries.map(\.id) == ["e1"])
    relaunched.startFresh()
    #expect(relaunched.entries.isEmpty)
    #expect(relaunched.tabs.isEmpty)

    // And it does not come back at the launch after.
    let again = TallyStore(storage: Storage(local: backing), seeded: false)
    again.load()
    #expect(again.entries.isEmpty)
  }

  @Test("a launch leaves a saved tab's edits in it, and opens on a clean one")
  func launchFromSavedTab() {
    let (store, backing) = makeStore()
    store.setEntries([Entry(id: "e1", value: 1)])
    store.saveDraft(name: "Trip")
    let trip = store.activeID!
    store.append(Entry(id: "e2", value: 2))

    let relaunched = TallyStore(storage: Storage(local: backing), seeded: false)
    relaunched.load()
    relaunched.startFresh()
    #expect(relaunched.activeID == nil)
    #expect(relaunched.entries.isEmpty)
    #expect(relaunched.tabs.map(\.id) == [trip])
    #expect(relaunched.tabs[0].entries.map(\.id) == ["e1", "e2"])
  }

  @Test("a launch on a clean tab writes nothing")
  func launchOnCleanTab() {
    let (store, backing) = makeStore()
    store.setEntries([])
    let before = backing.values

    let relaunched = TallyStore(storage: Storage(local: backing), seeded: false)
    relaunched.load()
    relaunched.startFresh()
    #expect(backing.values == before)
  }

  @Test("a fresh install keeps its sample tab rather than filing it")
  func launchKeepsTheSeed() {
    let (store, _) = makeStore(seedEntries: true)
    store.startFresh()
    #expect(store.entries.count == TallyStore.seed().count)
    #expect(store.tabs.isEmpty)
  }

  @Test("opening a tab is a no-op when it is already open")
  func openingActiveIsNoop() {
    let (store, _) = makeStore()
    store.setEntries([Entry(id: "e1", value: 1)])
    store.saveDraft(name: "One")
    let epoch = store.tabEpoch
    store.openTab(id: store.activeID!)
    #expect(store.tabEpoch == epoch)
  }

  @Test("deleting the open tab clears the editor")
  func deletingActive() {
    let (store, _) = makeStore()
    store.setEntries([Entry(id: "e1", value: 1)])
    store.saveDraft(name: "One")
    let id = store.activeID!
    store.deleteTab(id: id)
    #expect(store.activeID == nil)
    #expect(store.entries.isEmpty)
    #expect(store.tabs.isEmpty)
  }

  @Test("restoring a deleted tab files it where it was, as it was")
  func restoreDeletedTab() throws {
    let (store, _) = makeStore()
    store.setEntries([Entry(id: "e1", value: 1)])
    store.saveDraft(name: "One", tags: ["Trip"])
    store.newTab()
    store.setEntries([Entry(id: "e2", value: 2)])
    store.saveDraft(name: "Two")
    store.newTab()
    let before = store.tabs
    let one = try #require(before.first { $0.name == "One" })

    let receipt = try #require(store.deleteTab(id: one.id))
    #expect(store.tabs.map(\.name) == ["Two"])
    store.restore(receipt)
    #expect(store.tabs == before)
    // Not the one on screen, so home is left alone.
    #expect(store.activeID == nil)
    // Twice is once.
    store.restore(receipt)
    #expect(store.tabs == before)
  }

  @Test("restoring the open tab opens it again, unless something was started since")
  func restoreTheOpenTab() throws {
    let (store, backing) = makeStore()
    store.setEntries([Entry(id: "e1", value: 1)])
    store.saveDraft(name: "One")
    let id = try #require(store.activeID)
    // An edit the archive's copy has not been folded with yet.
    store.append(Entry(id: "e2", value: 2))

    var receipt = try #require(store.deleteTab(id: id))
    #expect(store.entries.isEmpty)
    let epoch = store.tabEpoch
    store.restore(receipt)
    #expect(store.activeID == id)
    #expect(store.tabName == "One")
    #expect(store.entries.map(\.id) == ["e1", "e2"])
    #expect(store.tabEpoch == epoch + 1)  // the editor is told the page turned

    // And it is what a relaunch finds.
    let next = TallyStore(storage: Storage(local: backing), seeded: false)
    next.load()
    #expect(next.activeID == id)
    #expect(next.entries.map(\.id) == ["e1", "e2"])

    // A line typed in the calculation the delete left is not taken away.
    receipt = try #require(store.deleteTab(id: id))
    store.append(Entry(id: "e3", value: 3))
    store.restore(receipt)
    #expect(store.activeID == nil)
    #expect(store.entries.map(\.id) == ["e3"])
    #expect(store.tabs.map(\.id) == [id])
  }

  @Test("a tab restored after its tag was deleted comes back without it")
  func restoreTabWithoutADeletedTag() throws {
    let (store, _) = makeStore()
    store.setEntries([Entry(id: "e1", value: 1)])
    store.saveDraft(name: "One", tags: ["Trip", "Food"])
    store.newTab()
    let receipt = try #require(store.deleteTab(id: store.tabs[0].id))
    store.removeCatalogTag("Trip")
    store.restore(receipt)
    #expect(store.tabs[0].resolvedTags == ["Food"])
  }

  @Test("restoring a deleted sheet files it as it was, and opens it if it was open")
  func restoreDeletedSheet() throws {
    let (store, _) = makeStore()
    let id = store.newSheet()
    store.renameSheet(id: id, to: "Budget")
    var flushed = 0
    store.flushOpenSheet = { flushed += 1 }
    let filed = try #require(store.sheet(id: id))

    // The open one: what the screen still holds is written before it goes.
    var receipt = try #require(store.deleteSheet(id: id))
    #expect(flushed == 1)
    #expect(store.sheets.isEmpty)
    #expect(store.openSheetID == nil)
    store.restore(receipt)
    #expect(store.sheets == [filed])
    #expect(store.openSheetID == id)

    // From Saved, with a calculation on screen: filed again, home left alone.
    store.newTab()
    store.setEntries([Entry(id: "e1", value: 1)])
    receipt = try #require(store.deleteSheet(id: id))
    store.restore(receipt)
    #expect(store.sheets == [filed])
    #expect(store.openSheetID == nil)
    #expect(store.entries.map(\.id) == ["e1"])
  }

  // MARK: - Importing a shared snapshot

  @Test("an import gets fresh local ids, with its references rewritten")
  func importRemapsIDs() {
    let (store, _) = makeStore()
    let shared = [
      Entry(id: "e1", note: "Bill", value: 80, num: 1),
      Entry(id: "e2", note: "Tip", expr: "{e1}×0.15", value: 12, num: 2),
      Entry(id: "e3", note: "Each", expr: "{sum}÷2", value: 46, num: 3),
    ]
    store.importTab(name: "Dinner", tags: ["Food"], entries: shared)

    // Nothing kept a source id…
    #expect(!store.entries.contains { ["e1", "e2", "e3"].contains($0.id) })
    // …and the reference still points at the right line, so it still computes.
    let tip = store.entries[1]
    #expect(tip.expr == "{\(store.entries[0].id)}×0.15")
    #expect(tip.value == 12)
    // `{sum}` is not an id and passes through untouched.
    #expect(store.entries[2].expr == "{sum}÷2")
    #expect(store.entries[2].value == 46)
    // An unknown tag joins the catalog, since a tab may only reference one.
    #expect(store.catalog.contains("Food"))
    #expect(store.tags == ["Food"])
  }

  // MARK: - The tag catalog

  @Test("creating a tag folds into an existing spelling rather than doubling it")
  func addCatalogTag() {
    let (store, _) = makeStore()
    #expect(store.addCatalogTag("  Trip  ") == "Trip")  // already seeded
    #expect(store.addCatalogTag("TRIP") == "Trip")  // case-insensitive
    #expect(store.addCatalogTag("   ") == nil)
    #expect(store.addCatalogTag("Fuel") == "Fuel")
    #expect(store.catalog.filter { $0.lowercased() == "trip" }.count == 1)
  }

  @Test("deleting a catalog tag cascades through every tab")
  func removeCatalogTagCascades() {
    let (store, _) = makeStore()
    store.setEntries([Entry(id: "e1", value: 1)])
    store.saveDraft(name: "One", tags: ["Trip", "Food"])
    store.newTab()
    store.setEntries([Entry(id: "e2", value: 2)])
    store.saveDraft(name: "Two", tags: ["Trip"])

    store.removeCatalogTag("Trip")
    #expect(!store.catalog.contains("Trip"))
    #expect(store.tabs.allSatisfy { !$0.resolvedTags.contains("Trip") })
    #expect(store.tabs.first { $0.name == "One" }!.resolvedTags == ["Food"])
    #expect(store.tags == [])
  }

  @Test("restoring a deleted tag puts it back everywhere it was, in its place")
  func restoreCatalogTag() throws {
    let (store, _) = makeStore()
    store.setEntries([Entry(id: "e1", value: 1)])
    store.saveDraft(name: "One", tags: ["Trip", "Food"])
    store.newTab()
    store.setEntries([Entry(id: "e2", value: 2)])
    store.saveDraft(name: "Two", tags: ["Work"])
    let sheet = store.newSheet()
    store.setTags(["Bills", "Trip"], forSheet: sheet)
    store.renameSheet(id: sheet, to: "Budget")
    let catalog = store.catalog

    let receipt = try #require(store.removeCatalogTag("Trip"))
    #expect(receipt.calculations == 1)
    #expect(receipt.sheetCount == 1)
    #expect(store.sheet(id: sheet)?.tags == ["Bills"])

    store.restore(receipt)
    #expect(store.catalog == catalog)
    #expect(store.tabs.first { $0.name == "One" }!.resolvedTags == ["Trip", "Food"])
    #expect(store.tabs.first { $0.name == "Two" }!.resolvedTags == ["Work"])
    #expect(store.sheet(id: sheet)?.tags == ["Bills", "Trip"])
  }

  @Test("a restored tag goes back on the open tab, saved or not")
  func restoreTagOnTheOpenTab() throws {
    let (store, _) = makeStore()
    // Unsaved, and tagged before it has an id to be filed under.
    store.setEntries([Entry(id: "e1", value: 1)])
    store.setTags(["Food", "Trip"])
    var receipt = try #require(store.removeCatalogTag("Trip"))
    #expect(receipt.calculations == 1)
    #expect(store.tags == ["Food"])
    store.restore(receipt)
    #expect(store.tags == ["Food", "Trip"])

    // Saved and still open: its live tags are the ones that count.
    store.saveDraft(name: "One")
    store.setTags(["Trip"])
    receipt = try #require(store.removeCatalogTag("Trip"))
    store.restore(receipt)
    #expect(store.tags == ["Trip"])
    #expect(store.tabs[0].resolvedTags == ["Trip"])

    // Left since: it goes back on the tab in the archive, not on the new one.
    receipt = try #require(store.removeCatalogTag("Trip"))
    store.newTab()
    store.restore(receipt)
    #expect(store.tags == [])
    #expect(store.tabs[0].resolvedTags == ["Trip"])
  }

  @Test("a tag made again before the undo is not doubled")
  func restoreTagMadeAgain() throws {
    let (store, _) = makeStore()
    store.setEntries([Entry(id: "e1", value: 1)])
    store.saveDraft(name: "One", tags: ["Trip"])
    store.newTab()

    let receipt = try #require(store.removeCatalogTag("Trip"))
    store.addCatalogTag("trip")
    store.restore(receipt)
    #expect(store.catalog.filter { $0.lowercased() == "trip" } == ["trip"])
    #expect(store.tabs[0].resolvedTags == ["trip"])
  }

  @Test("deleting a tag nothing knows gives no receipt")
  func removeUnknownTag() {
    let (store, _) = makeStore()
    #expect(store.removeCatalogTag("Nope") == nil)
  }

  @Test("renaming a catalog tag cascades, and cannot create a duplicate")
  func renameCatalogTagCascades() {
    let (store, _) = makeStore()
    store.setEntries([Entry(id: "e1", value: 1)])
    store.saveDraft(name: "One", tags: ["Trip", "Food"])

    store.renameCatalogTag("Trip", to: "Travel")
    #expect(store.catalog.contains("Travel") && !store.catalog.contains("Trip"))
    #expect(store.tabs[0].resolvedTags == ["Travel", "Food"])

    // Renaming onto a name the tab already has collapses rather than doubling.
    store.renameCatalogTag("Travel", to: "Food")
    #expect(store.tabs[0].resolvedTags == ["Food"])
  }

  // MARK: - Persistence

  @Test("nothing is written before the first load finishes")
  func noWritesBeforeHydration() {
    let (store, backing) = makeStore(loaded: false, seedEntries: true)
    store.setEntries([Entry(id: "e1", value: 99)])
    #expect(backing.values.isEmpty, "the seed must not clobber what is on disk")

    store.load()
    store.setEntries([Entry(id: "e2", value: 1)])
    #expect(backing.values[StorageKey.entries.rawValue] != nil)
  }

  @Test("hydration restores the live tab, the archive, the catalog and prefs")
  func hydration() {
    let entries = [Entry(id: "e7", note: "Rent", value: 900, num: 1)]
    let tabs = [Tab(id: "t1", name: "March", tags: ["Bills"], entries: entries, savedAt: 1)]
    let config = ConfigDocument(
      themeMode: .dark, accent: "#6b58d9", showExpr: false, showTotal: false,
      activeId: "t1", tabName: "March", tags: ["Bills"])

    let (store, _) = makeStore([
      .entries: json(entries),
      .tabs: json(tabs),
      .catalog: #"[{"name":"Bills"},{"name":"Rent"}]"#,
      .config: json(config),
    ])

    #expect(store.entries.count == 1 && store.entries[0].note == "Rent")
    #expect(store.tabs.count == 1 && store.activeID == "t1")
    #expect(store.catalog == ["Bills", "Rent"])
    #expect(store.scheme.id == .midnight, "Violet in dark migrates to the one dark scheme")
    #expect(store.showExpr == false && store.showTotal == false)
    #expect(store.tags == ["Bills"])
  }

  @Test("a retired accent hex lands on its replacement's scheme, not on the default")
  func legacyAccent() {
    let config = ConfigDocument(
      themeMode: nil, accent: "#b3476a", showExpr: nil, showTotal: nil,
      activeId: nil, tabName: nil, tags: nil)  // Raspberry, retired → Violet
    let (store, _) = makeStore([.config: json(config)])
    #expect(store.scheme.id == .paper)
  }

  @Test("an accent from the six-accent palette never lands on dark-only Lime")
  func sixAccentPaletteAvoidsLime() {
    for hex in ["#0a7aff", "#dd1b80", "#00c2a0", "#6b00d0", "#e6b800", "#4a5560"] {
      #expect(!Accent.resolve(hex).darkOnly, "\(hex)")
    }
  }

  @Test("a corrupt document leaves the current state alone")
  func corruptDocumentsAreIgnored() {
    let (store, _) = makeStore(
      [
        .entries: "{ not json at all",
        .tabs: "null",
        .catalog: "[]",
        .config: "\"a string, not an object\"",
      ], seedEntries: true)

    // The seed survived rather than being wiped by the unreadable document.
    #expect(store.entries.count == 5)
    #expect(store.tabs.isEmpty)
    #expect(store.catalog == TallyStore.defaultCatalog)
    #expect(store.scheme.id == .midnight)
  }

  @Test("the catalog tolerates a bare string array as well as [{name}]")
  func catalogShapes() {
    let (a, _) = makeStore([.catalog: #"["One","Two"]"#])
    #expect(a.catalog == ["One", "Two"])
    let (b, _) = makeStore([.catalog: #"[{"name":"One"},{"name":"one"}]"#])
    #expect(b.catalog == ["One"], "de-duped case-insensitively, first spelling kept")
  }

  @Test("the open tab carries over from an older build's config, once")
  func liveTabMigratesFromConfig() {
    let tabs = [Tab(id: "t1", name: "March", entries: [], savedAt: 1)]
    let (store, backing) = makeStore([
      .tabs: json(tabs),
      .config: #"{"activeId":"t1"}"#,
    ])
    #expect(store.activeID == "t1")

    // Pushes from an older build switching tabs elsewhere leave it alone…
    store.apply(.config, ##"{"themeMode":"light","accent":"#156cdd","activeId":null}"##)
    #expect(store.scheme.id == .paper)
    #expect(store.activeID == "t1")

    // …and once `tally:live` exists, it is what a launch reads.
    store.newTab()
    let (reloaded, _) = makeStore(reloading(backing))
    #expect(reloaded.activeID == nil)
  }

  @Test("the config document no longer says which tab is open")
  func configLeavesTheLiveTabOut() throws {
    let (store, backing) = makeStore()
    store.setEntries([Entry(id: "e1", value: 1)])
    store.saveDraft(name: "One")
    store.setShowTotal(false)
    let raw = try #require(backing.values[StorageKey.config.rawValue])
    let obj = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as! [String: Any]
    // Absent, not null: an older build reads null as "close the open tab".
    #expect(!obj.keys.contains("activeId"))
    #expect(!obj.keys.contains("tabName") && !obj.keys.contains("tags"))
    #expect(!obj.keys.contains("tag"), "the legacy singular is never written")
    #expect(backing.values[StorageKey.live.rawValue]?.contains(store.activeID!) == true)
  }

  // MARK: - Two devices

  /// Two devices on one iCloud account: each with its own cache, one cloud.
  private func twoDevices() -> (TallyStore, TallyStore, MemoryStore, MemoryStore) {
    let cloud = MemoryStore()
    let local = MemoryStore()
    let a = TallyStore(storage: Storage(local: MemoryStore(), cloud: cloud), seeded: false)
    let b = TallyStore(storage: Storage(local: local, cloud: cloud), seeded: false)
    a.load()
    b.load()
    return (a, b, cloud, local)
  }

  @Test("the open tab and its lines never reach iCloud")
  func liveTabStaysOnDevice() {
    let (a, _, cloud, _) = twoDevices()
    a.setEntries([Entry(id: "e1", value: 1)])
    a.saveDraft(name: "One")
    #expect(cloud.values[StorageKey.entries.rawValue] == nil)
    #expect(cloud.values[StorageKey.live.rawValue] == nil)
    #expect(cloud.values[StorageKey.tabs.rawValue] != nil, "the archive is shared")
  }

  @Test("a launch on one device leaves the tab open on another alone")
  func launchElsewhereKeepsTheTab() {
    let (a, b, cloud, local) = twoDevices()
    b.setEntries([Entry(id: "e1", value: 4), Entry(id: "e2", value: 5)])
    a.setEntries([Entry(id: "e3", value: 9), Entry(id: "e4", value: 1)])
    a.startFresh()  // files A's tab, pushing the archive

    b.apply(.tabs, cloud.values[StorageKey.tabs.rawValue])
    #expect(b.entries.map(\.id) == ["e1", "e2"])

    // And B's lines are still there after B is relaunched — before its own
    // launch files them.
    let relaunched = TallyStore(storage: Storage(local: local, cloud: cloud), seeded: false)
    relaunched.load()
    #expect(relaunched.entries.map(\.id) == ["e1", "e2"])
  }

  @Test("a saved tab open on both devices follows the other's edits")
  func sharedTabFollowsEdits() throws {
    let (a, b, cloud, _) = twoDevices()
    a.setEntries([Entry(id: "e1", value: 1)])
    a.saveDraft(name: "Trip")
    let trip = try #require(a.activeID)
    b.apply(.tabs, cloud.values[StorageKey.tabs.rawValue])
    b.openTab(id: trip)

    a.append(Entry(id: "e2", value: 2))
    a.setTabName("Lisbon")
    let epoch = b.tabEpoch
    b.apply(.tabs, cloud.values[StorageKey.tabs.rawValue])
    #expect(b.entries.map(\.id) == ["e1", "e2"])
    #expect(b.tabName == "Lisbon")
    #expect(b.tabEpoch == epoch, "same tab: the editor is not reset")

    // B's next edit builds on A's rather than writing its old copy back.
    b.append(Entry(id: "e3", value: 3))
    a.apply(.tabs, cloud.values[StorageKey.tabs.rawValue])
    #expect(a.entries.map(\.id) == ["e1", "e2", "e3"])
  }

  @Test("a tab deleted on another device keeps its lines where it is open")
  func deletedElsewhereKeepsLines() throws {
    let (a, b, cloud, _) = twoDevices()
    a.setEntries([Entry(id: "e1", value: 1)])
    a.saveDraft(name: "Trip")
    let trip = try #require(a.activeID)
    b.apply(.tabs, cloud.values[StorageKey.tabs.rawValue])
    b.openTab(id: trip)

    a.deleteTab(id: trip)
    b.apply(.tabs, cloud.values[StorageKey.tabs.rawValue])
    #expect(b.activeID == nil)
    #expect(b.entries.map(\.id) == ["e1"])
    #expect(b.tabs.isEmpty)
  }

  @Test("a change pushed from another device is folded in the same way")
  func externalChange() {
    let (store, _) = makeStore()
    // What the iCloud listener does on a push, without needing iCloud.
    store.apply(.scheme, json("sand"))
    #expect(store.scheme.id == .sand)
  }

  @Test("preferences survive a round trip through storage")
  func preferencesRoundTrip() {
    let (store, backing) = makeStore()
    store.setScheme(.sand)
    store.setShowExpr(false)

    let (reloaded, _) = makeStore(reloading(backing))
    #expect(reloaded.scheme.id == .sand)
    #expect(reloaded.showExpr == false)
  }

  // MARK: - The colour scheme

  @Test("a fresh install draws in Midnight, and says so to an older build")
  func freshInstall() {
    let (store, backing) = makeStore()
    #expect(store.scheme.id == .midnight)
    #expect(store.accentHex == "#d2fc4a", "the share API still gets an accent: Lime")

    store.setShowTotal(false)  // any config write
    let config = backing.values[StorageKey.config.rawValue].flatMap(decodeConfig)
    #expect(config?.accent == "#d2fc4a")
    #expect(config?.themeMode == .dark)
    #expect(backing.values[StorageKey.scheme.rawValue] == nil, "nothing was chosen")
  }

  @Test("every scheme survives a round trip, and is written back in accent terms")
  func everySchemeRoundTrips() {
    let expected: [Scheme.ID: (accent: String, mode: ThemeMode)] = [
      .midnight: ("#d2fc4a", .dark),  // Lime
      .sand: ("#156cdd", .light),  // Blue
      .paper: ("#156cdd", .light),  // Blue
    ]
    for id in Scheme.ID.allCases {
      let (store, backing) = makeStore()
      store.setScheme(id)
      #expect(backing.values[StorageKey.scheme.rawValue] == json(id.rawValue))

      let config = backing.values[StorageKey.config.rawValue].flatMap(decodeConfig)
      #expect(config?.accent == expected[id]?.accent, "\(id)")
      #expect(config?.themeMode == expected[id]?.mode, "\(id)")
      #expect(store.accentHex == expected[id]?.accent, "\(id)")

      let (reloaded, _) = makeStore(reloading(backing))
      #expect(reloaded.scheme.id == id)
    }
  }

  @Test("an older build's config write does not clobber a chosen scheme")
  func olderBuildCannotClobber() {
    let (store, _) = makeStore()
    store.setScheme(.paper)
    // An older build on the user's other device switches to Lime, which here
    // would migrate to Midnight — and re-encodes the whole config document.
    store.apply(.config, ##"{"themeMode":"dark","accent":"#d2fc4a","showExpr":false}"##)
    #expect(store.scheme.id == .paper)
    #expect(store.showExpr == false, "the rest of the document still applies")
  }

  @Test("a stored scheme wins over the config, whichever hydrates first")
  func storedSchemeWins() {
    let (store, _) = makeStore([
      .scheme: json("sand"),
      .config: ##"{"themeMode":"dark","accent":"#d2fc4a"}"##,
    ])
    #expect(store.scheme.id == .sand)
  }

  @Test("an unknown scheme id leaves the current scheme alone")
  func unknownScheme() {
    let (store, _) = makeStore([.scheme: json("sand")])
    store.apply(.scheme, json("aurora"))
    #expect(store.scheme.id == .sand)
    store.apply(.scheme, "not json")
    #expect(store.scheme.id == .sand)
  }

  @Test("a stored Lilac, the retired pink scheme, opens as Paper")
  func retiredLilac() {
    let (store, _) = makeStore([.scheme: json("lilac")])
    #expect(store.scheme.id == .paper)
    // Pushed from an older build on the user's other device, too.
    store.setScheme(.sand)
    store.apply(.scheme, json("lilac"))
    #expect(store.scheme.id == .paper)
  }

  @Test("until a scheme is chosen, the config's accent and theme pass through untouched")
  func unchosenPassesThrough() {
    // Blue in dark migrates to Midnight, whose write-back is Lime — but this
    // device never chose anything, so the older build keeps its Blue.
    let (store, backing) = makeStore([.config: ##"{"themeMode":"dark","accent":"#156cdd"}"##])
    #expect(store.scheme.id == .midnight)
    store.setTabName("March")
    let config = backing.values[StorageKey.config.rawValue].flatMap(decodeConfig)
    #expect(config?.accent == "#156cdd")
    #expect(config?.themeMode == .dark)
  }
}

/// A store's backing, reshaped into the seed a fresh store loads from.
private func reloading(_ backing: MemoryStore) -> [StorageKey: String] {
  Dictionary(
    uniqueKeysWithValues: backing.values.compactMap { k, v in
      StorageKey(rawValue: k).map { ($0, v) }
    })
}

private func decodeConfig(_ raw: String) -> ConfigDocument? {
  try? JSONDecoder().decode(ConfigDocument.self, from: Data(raw.utf8))
}

@MainActor
@Suite("Storage")
struct StorageTests {

  @Test("a read prefers iCloud and mirrors what it finds into the local cache")
  func readPrefersCloud() {
    let local = MemoryStore([StorageKey.config.rawValue: "local"])
    let cloud = MemoryStore([StorageKey.config.rawValue: "cloud"])
    let storage = Storage(local: local, cloud: cloud)

    #expect(storage.string(for: .config) == "cloud")
    #expect(local.values[StorageKey.config.rawValue] == "cloud", "mirrored back")
  }

  @Test("the local cache answers when iCloud has nothing for a key")
  func fallsBackToLocal() {
    let local = MemoryStore([StorageKey.entries.rawValue: "local"])
    let storage = Storage(local: local, cloud: MemoryStore())
    #expect(storage.string(for: .entries) == "local")
  }

  @Test("the app works with no iCloud at all")
  func worksWithoutCloud() {
    let local = MemoryStore()
    let storage = Storage(local: local)
    #expect(!storage.isCloudAvailable)
    storage.set("x", for: .tabs)
    #expect(storage.string(for: .tabs) == "x")
  }

  @Test("a write goes to both, local first")
  func writeThrough() {
    let local = MemoryStore()
    let cloud = MemoryStore()
    let storage = Storage(local: local, cloud: cloud)
    storage.set("v", for: .catalog)
    #expect(local.values[StorageKey.catalog.rawValue] == "v")
    #expect(cloud.values[StorageKey.catalog.rawValue] == "v")

    storage.remove(.catalog)
    #expect(local.values[StorageKey.catalog.rawValue] == nil)
    #expect(cloud.values[StorageKey.catalog.rawValue] == nil)
  }

  @Test("the device-local keys stay off iCloud, both ways")
  func deviceLocalKeys() {
    let local = MemoryStore()
    let cloud = MemoryStore([StorageKey.entries.rawValue: "another device's"])
    let storage = Storage(local: local, cloud: cloud)
    #expect(storage.string(for: .entries) == nil, "an older build's copy is not read")
    storage.set("mine", for: .live)
    #expect(local.values[StorageKey.live.rawValue] == "mine")
    #expect(cloud.values[StorageKey.live.rawValue] == nil)
    #expect(StorageKey.allCases.filter(\.isDeviceLocal) == [.entries, .live])
  }

  @Test("the keys are the ones older builds wrote, plus the scheme and the live tab")
  func keyNamesAreACompatibilitySurface() {
    #expect(StorageKey.entries.rawValue == "tally:entries")
    #expect(StorageKey.tabs.rawValue == "tally:tabs")
    #expect(StorageKey.catalog.rawValue == "tally:tagcatalog")
    #expect(StorageKey.config.rawValue == "tally:config")
    #expect(StorageKey.scheme.rawValue == "tally:scheme")
    #expect(StorageKey.live.rawValue == "tally:live")
    #expect(StorageKey.sheets.rawValue == "tally:sheets")
    #expect(StorageKey.allCases.count == 7)
  }
}
