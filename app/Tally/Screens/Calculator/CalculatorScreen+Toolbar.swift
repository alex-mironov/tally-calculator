// CalculatorScreen+Toolbar.swift — the navigation bar: the archive door and
// New on the leading edge, and the calculation's name as the menu of
// everything you can do to it — including sharing it as a link. The pieces a
// sheet's bar has too are in HomeBar.swift.
import SwiftUI
import TallyKit

extension CalculatorScreen {
  // MARK: - Navigation bar

  var navigationTitle: String {
    // The design's count reads from zero — "0 selected" is the honest answer
    // the moment the mode opens, and the footer's "0 of 6" agrees with it.
    if selectMode { return "\(picked.count) selected" }
    return store.tabName.isEmpty ? "New calculation" : store.tabName
  }

  @ToolbarContentBuilder
  var toolbar: some ToolbarContent {
    if selectMode {
      // Select mode borrows both bar slots, the way Mail and Photos do: Select
      // All on the leading edge, the confirming action on the trailing one.
      // The design's sentence case, which the rest of the app's labels share.
      ToolbarItem(placement: .topBarLeading) {
        Button(allPicked ? "Deselect all" : "Select all") {
          Haptic.select.play()
          withAnimation(Motion.flip) {
            picked = allPicked ? [] : Set(store.entries.map(\.id))
          }
        }
      }
      ToolbarItem(placement: .topBarTrailing) {
        // `prominent` is the style HIG names for key actions such as Done, and
        // the design fills it in the call to action — the one cta mark in the
        // bar. The bar draws the container, so a bare `checkmark` is all this
        // supplies — no `.circle` variant, which would draw a second ring
        // inside the bar's capsule. The glyph takes ctaInk: on Midnight's lime
        // the system's white checkmark all but disappears.
        Button(action: endSelect) {
          Image(systemName: "checkmark").foregroundStyle(t.ctaInk)
        }
        .buttonStyle(.glassProminent)
        .tint(t.cta)
        .accessibilityLabel("Done selecting")
      }
    } else {
      // The design's header (tally-app-v2.jsx, `header`): the two doors
      // together on the leading edge — the archive, and a fresh calculation —
      // and the calculation's name on the trailing edge as the menu of what
      // can be done to it. In landscape the archive is on screen as the
      // sidebar, so there is no door (and no sidebar toggle: the column is
      // the layout, not a panel to put away). The "+" stays, beside the name:
      // the sidebar has one of its own, but this bar is where it is on every
      // other screen, and the leading edge here would put the two side by
      // side across the divider.
      if layout != .padLandscape {
        ToolbarItem(placement: .topBarLeading) {
          SavedDoor(layout: layout, open: { openSaved?() })
        }
        // Two capsules, not one: the design draws them as separate circles,
        // and they are not one group — one goes somewhere, the other makes
        // something (HIG "Toolbars": a shared container is for related items).
        ToolbarSpacer(.fixed, placement: .topBarLeading)
        ToolbarItem(placement: .topBarLeading) {
          NewButton(onCalculation: newCalculation, onSheet: newSheet)
        }
      } else {
        ToolbarItem(placement: .topBarTrailing) {
          NewButton(onCalculation: newCalculation, onSheet: newSheet)
        }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
      }
      ToolbarItem(placement: .topBarTrailing) {
        TitleMenu(title: navigationTitle, kind: "calculation") { moreMenu }
      }
    }
  }

  /// A fresh calculation — the working one is filed, not lost, unless it was
  /// a single bare line (`TallyStore.isScratch`).
  private func newCalculation() {
    Haptic.tap.play()
    store.newTab()
    showPad(silent: true)  // a fresh tab is there to be typed into
  }

  /// A fresh sheet in this screen's place, the calculation filed just the same.
  func newSheet() {
    Haptic.tap.play()
    store.newSheet()
  }

  /**
   The title menu's items.

   "New calculation" is the one action frequent enough to be worth a bar slot
   of its own, so it is promoted out rather than sitting in both.
   */
  @ViewBuilder
  private var moreMenu: some View {
    // What you can do to this calculation, in the design's order
    // (tally-app-v2.jsx, menuItems). An unnamed tab is named rather than
    // renamed; either way the sheet is the name alone, and tags are their own
    // item.
    Button(store.tabName.isEmpty ? "Name…" : "Rename…", systemImage: "pencil") {
      renameOpen = true
    }
    Button("Tags…", systemImage: "tag") { tagsOpen = true }
    Button("Copy total", systemImage: "doc.on.doc") { copyTotal(store.total) }
    // An app extra v2 omits, kept (docs/v2-design.md, "Decisions").
    if !store.entries.isEmpty {
      Button("Share link…", systemImage: "square.and.arrow.up") {
        Task { await shareLink() }
      }
    }
    // Always listed, so the menu keeps its shape; with nothing to pick it is
    // dimmed rather than missing.
    Button("Select lines", systemImage: "checkmark.circle") { startSelect() }
      .disabled(store.entries.isEmpty)
    Divider()
    // …and where else to go. Starting a fresh one is the "+" beside this
    // menu, so it isn't repeated here.
    HomeDestinations(
      layout: layout, filed: store.tabs.count + store.sheets.count,
      openSaved: { openSaved?() }, openSettings: { settingsOpen = true })
  }

  // MARK: - Sharing
  //
  // Snapshot the tab to the tally-share Worker (web/ in this repo) and hand the
  // returned link to the system share sheet. The snapshot is frozen at this
  // moment — later edits here don't travel.

  private func shareLink() async {
    do {
      let url = try await ShareClient.createLink(
        name: store.tabName, tags: store.tags, entries: store.entries,
        accent: store.accentHex)
      share = SharePayload(url: url)
    } catch {
      shareFailed = true
    }
  }
}
