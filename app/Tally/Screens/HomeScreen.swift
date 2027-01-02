// HomeScreen.swift — what the app opens to: the open document, which is a
// calculation or a sheet.
//
// The calculator is home, and a sheet takes its place rather than going on top
// of it: the same column, the same bar, nothing to go back from. Which one is
// showing is the store's to say (`TallyStore.openSheetID`), so everything that
// opens something — the "+", a row in Saved, a share link — only tells the
// store, and home follows.
import SwiftUI
import TallyKit

struct HomeScreen: View {
  /// As `CalculatorScreen` takes them: decided by `RootView`, measured nowhere
  /// else.
  var layout: LayoutMode = .phone
  var width: CGFloat = 0
  var openSaved: (() -> Void)?

  @Environment(TallyStore.self) private var store

  /// A sheet deleted from its own menu, while its Undo is on offer. Held here
  /// because the sheet's screen has gone by then: the calculator that takes
  /// its place says it, in the toast above its keys.
  @State private var undo: UndoOffer?

  var body: some View {
    // A container that outlives the swap: Saved may be pushed on top as it
    // happens, and the navigation table is attached to this.
    ZStack {
      ScreenBackground()

      if let id = store.openSheetID {
        SheetScreen(id: id, layout: layout, openSaved: openSaved, onDeleted: { undo = $0 })
          .transition(Self.swap)
          .id(id)  // another sheet is another screen, with its own undo
      } else {
        CalculatorScreen(layout: layout, width: width, openSaved: openSaved, restorable: $undo)
          .transition(Self.swap)
      }
    }
    .animation(Motion.flip, value: store.openSheetID)
    // Five seconds, as every Undo in the app gets (UndoBar).
    .task(id: undo?.id) {
      guard let offer = undo else { return }
      try? await Task.sleep(for: .seconds(5))
      guard !Task.isCancelled, undo == offer else { return }
      withAnimation(Motion.toastOut) { undo = nil }
    }
  }

  /// The next document fades in, on the clock a tab swap turns its page on.
  /// The last one goes at once instead of fading under it: each brings its
  /// own bar, and two on screen together would put both sets of buttons in it.
  private static let swap = AnyTransition.asymmetric(insertion: .opacity, removal: .identity)
}
