// HomeBar.swift — the parts of the navigation bar that a calculation and a
// sheet share: the door to Saved and the "+" on the leading edge, the name as
// a menu on the trailing one, and the two places that menu can go. In
// landscape on an iPad the archive is the sidebar, so there is no door, and
// the "+" moves across to sit beside the name.
//
// Each screen composes its own `.toolbar` from these. They take closures
// rather than the store, so a bar item never depends on the environment
// reaching it.
import SwiftUI

/// The archive: a push on a phone, the overlay on a portrait iPad. In
/// landscape it is on screen as the sidebar, and the bar leaves this out.
struct SavedDoor: View {
  let layout: LayoutMode
  /// Opens the overlay. A phone pushes the route instead.
  let open: () -> Void

  var body: some View {
    if layout == .padPortrait {
      Button("Saved calculations", systemImage: "tray.full", action: open)
    } else {
      NavigationLink(value: Route.saved) {
        Label("Saved calculations", systemImage: "tray.full")
      }
    }
  }
}

/**
 The "+". A tap starts a calculation, always; touch and hold offers a sheet as
 well. One rule wherever there is a "+": on home's bar in every layout, and in
 Saved, whose "+" used to be a plain menu that made a calculation cost two
 taps.

 A plain bar item, so the bar draws it in its own Liquid Glass, as it draws the
 archive door beside it and the title menu across from it. It used to be the
 design's filled circle (`.glassProminent` tinted the deep tone), which is an
 opaque disc: the one piece of the bar that was not glass, and on Paper a solid
 black dot heavier than anything else on the screen. The bar's one filled mark
 is Done — select mode's, and a sheet's — which is what `prominent` is for.
 */
struct NewButton: View {
  let onCalculation: () -> Void
  let onSheet: () -> Void

  var body: some View {
    Menu {
      Button("Calculation", systemImage: "plus.forwardslash.minus", action: onCalculation)
      Button("Sheet", systemImage: "tablecells", action: onSheet)
    } label: {
      Label("New calculation", systemImage: "plus")
    } primaryAction: {
      onCalculation()
    }
    // The hold is out of sight, and further out of reach by VoiceOver.
    .accessibilityAction(named: "New sheet", onSheet)
  }
}

/**
 The name and a chevron, opening the document's menu — v2's title pill. It
 replaces the system's centred title, which both screens hide: the design moves
 the name to the trailing corner, so the two doors can sit together on the other
 side. A native `Menu` in a bar item, so the bar draws its capsule and the
 system draws the menu.
 */
struct TitleMenu<Items: View>: View {
  let title: String
  /// What the menu belongs to, for VoiceOver: "calculation" or "sheet".
  let kind: String
  /// The design's 236pt cap, onto the grid; a longer name truncates.
  var maxWidth: CGFloat = 236
  @ViewBuilder let items: Items

  var body: some View {
    Menu {
      items
    } label: {
      HStack(spacing: Space.s2) {
        Text(title)
          .tallyFont(TallyFont.textMedium, 15)
          .lineLimit(1)
        Image(systemName: "chevron.down")
          .font(.system(size: 12, weight: .semibold))
      }
      .frame(maxWidth: maxWidth)
      .fixedSize()
    }
    .accessibilityLabel("\(title), \(kind) menu")
  }
}

/// Where else the title menu goes: Saved and Settings.
struct HomeDestinations: View {
  let layout: LayoutMode
  /// How many calculations and sheets are filed.
  let filed: Int
  let openSaved: () -> Void
  let openSettings: () -> Void

  var body: some View {
    // Not when the archive is already on screen as the sidebar.
    switch layout {
    case .phone:
      NavigationLink(value: Route.saved) { savedLabel }
    case .padPortrait:
      Button(action: openSaved) { savedLabel }
    case .padLandscape:
      EmptyView()
    }
    // A push on a phone; on an iPad a form sheet over home, with the tag
    // catalog pushing inside it (SettingsSheet).
    if layout.isPad {
      Button("Settings", systemImage: "gearshape", action: openSettings)
    } else {
      NavigationLink(value: Route.settings) {
        Label("Settings", systemImage: "gearshape")
      }
    }
  }

  private var savedLabel: some View {
    // Sheets are filed in Saved beside the calculations, and counted with them.
    Label(
      filed == 0 ? "Saved calculations" : "Saved calculations (\(filed))",
      systemImage: "tray.full")
  }
}
