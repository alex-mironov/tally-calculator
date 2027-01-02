// UndoBar.swift — "Deleted “Travel” · Undo": what just went, and a few
// seconds to take it back.
//
// Deleting never asks first, anywhere in the app: a tag, a saved calculation
// or a sheet goes at once, and for five seconds this says what went and puts
// it back. A question ("This can’t be undone") is a tap on every delete to
// guard against the rare slip; an undo costs nothing until it is wanted. The
// sheet's rows and columns already worked this way (SheetBars), and so did a
// line on the calculator, which says it in its own capsule above the dock
// (HeroTotal, `UndoToast`).
//
// Floating chrome, so system glass — like the toasts and the search field.
import SwiftUI

/// One delete that can still be taken back.
struct UndoOffer: Identifiable, Equatable {
  let id = UUID()
  /// "Deleted “Travel”".
  let text: String
  /// Puts it back.
  let undo: @MainActor () -> Void

  /// Another delete is another offer, with its own clock.
  static func == (a: UndoOffer, b: UndoOffer) -> Bool { a.id == b.id }
}

/// The bar itself: what went, and Undo.
struct UndoBar: View {
  let text: String
  var onUndo: () -> Void

  @Environment(\.theme) private var t

  var body: some View {
    HStack(spacing: Space.s3) {
      Text(text)
        .tallyFont(TallyFont.text, 15)
        .foregroundStyle(t.ink)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button(action: onUndo) {
        Text("Undo")
          .tallyFont(TallyFont.textSemi, 15)
          .foregroundStyle(t.ink)
          .padding(.horizontal, Space.s4)
          .frame(minHeight: 44)
          .background(t.ink.opacity(0.08), in: .capsule)
          .contentShape(.capsule)
      }
      .buttonStyle(.plain)
    }
    .padding(.leading, Space.s5)
    .padding(.trailing, Space.s1)
    .frame(height: 52)
    .glassEffect(.regular, in: .capsule)
    .dynamicTypeSize(...TypeCap.chrome)
  }
}

extension View {
  /**
   Shows `offer` at the foot of the screen while it stands: above whatever is
   already there (a search field, a bottom bar), and as an inset, so the last
   row of a list can still be reached under it.

   Five seconds, then it goes; a second delete replaces the first's bar and
   starts its own clock. ⌘Z presses Undo from a keyboard.
   */
  func undoBar(_ offer: Binding<UndoOffer?>) -> some View {
    modifier(UndoBarHost(offer: offer))
  }
}

private struct UndoBarHost: ViewModifier {
  @Binding var offer: UndoOffer?

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func body(content: Content) -> some View {
    content.safeAreaInset(edge: .bottom, spacing: 0) {
      if let offer {
        UndoBar(text: offer.text) { take(offer) }
          .keyboardShortcut("z", modifiers: .command)
          .padding(.horizontal, Space.s4)
          .padding(.bottom, Space.s2)
          .transition(reduceMotion ? .opacity : .rise)
          .task(id: offer.id) {
            // It is easy to miss at the foot of the screen, and VoiceOver
            // would not find it in five seconds unprompted.
            AccessibilityNotification.Announcement("\(offer.text). Undo available.").post()
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, self.offer == offer else { return }
            withAnimation(Motion.toastOut) { self.offer = nil }
          }
      }
    }
  }

  private func take(_ offer: UndoOffer) {
    Haptic.tap.play()
    // Back the way it went: the rows part and it is in its place.
    withAnimation(reduceMotion ? nil : Motion.surface) { offer.undo() }
    withAnimation(Motion.toastOut) { self.offer = nil }
  }
}
