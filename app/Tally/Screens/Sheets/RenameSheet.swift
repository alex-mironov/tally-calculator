// RenameSheet.swift — naming the calculation, and nothing else.
//
// Calculator v2 splits what used to be one "name + tags" form in two: this
// sheet is the name alone, and "Tags…" opens the tag catalog as a picker (see
// TagsSheet). A sheet that did both had two primary jobs and so neither — and
// the catalog is a far better tag picker than a list of rows in a form.
//
// The form it replaces (SaveSheet) was itself lifted from the SwiftUI inside
// modules/tally-sheet, an Expo module that presented a `UIHostingController`
// by hand with `overrideUserInterfaceStyle` and an opaque backdrop forced
// behind it. All of that is `.sheet` and the environment here.
//
// The shape is the design's (tally-app-v2.jsx, the save sheet): ✕ / title / ✓
// across the top, one field with today's date as its placeholder, and a line
// saying what leaving it blank does.
import SwiftUI
import TallyKit

struct RenameSheet: View {
  @Environment(TallyStore.self) private var store
  @Environment(\.theme) private var t
  @Environment(\.dismiss) private var dismiss
  @Environment(\.layoutMode) private var layout

  /// On a phone the sheet floats in the system's Liquid Glass (`RenameSizing`).
  private var onGlass: Bool { !layout.isPad }

  /// Prefilled from the tab, then owned by the sheet until it is committed.
  @State private var name: String
  @FocusState private var focused: Bool

  private let initialName: String
  /// Naming something other than the calculation on the tab — a sheet. Given
  /// the name as typed; what a blank one becomes is its to decide.
  private let rename: ((String) -> Void)?
  private let customTitle: String?
  /// The id of what `rename` names, so today's date is not counted as taken
  /// by the very thing being renamed. Nil is the open calculation.
  private let subject: String?

  init(
    name: String, title: String? = nil, subject: String? = nil,
    rename: ((String) -> Void)? = nil
  ) {
    _name = State(initialValue: name)
    initialName = name
    customTitle = title
    self.subject = subject
    self.rename = rename
  }

  /// A saved tab is renamed; an unsaved one is named, which also files it.
  private var isSaved: Bool { rename != nil || store.activeID != nil }

  /// Naming an unsaved tab files it, and an empty one has nothing to file —
  /// the store refuses to save a tab with no lines.
  private var canCommit: Bool { isSaved || !store.entries.isEmpty }

  var body: some View {
    // The sheet surface: on Midnight a step up from the black screen behind
    // it, so the sheet has an edge (Theme.sheet); the light schemes' sheet is
    // their screen.
    let s = t.sheet

    NavigationStack {
      VStack(alignment: .leading, spacing: Space.s2) {
        field(s)
        Text("Leave blank to use today’s date.")
          .tallyFont(TallyFont.text, 13)
          .foregroundStyle(s.ink2)
          .padding(.horizontal, Space.s1)
      }
      .padding(.horizontal, Space.s4)
      .padding(.top, Space.s2)
      .frame(maxHeight: .infinity, alignment: .top)
      .navigationTitle(customTitle ?? (isSaved ? "Rename" : "Name calculation"))
      .navigationBarTitleDisplayMode(.inline)
      // HIG "Sheets": dismiss on the leading edge, confirm on the trailing one.
      // The iOS 26 roles draw the ✕ and ✓ the design asks for, in the bar's
      // own glass — no hand-drawn circles.
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(role: .close) { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(role: .confirm, action: commit)
            .disabled(!canCommit)
            .accessibilityLabel(isSaved ? "Done" : "Save")
        }
      }
    }
    .environment(\.theme, s)
    .modifier(RenameSizing(surface: s.screen))
    // A typed name should not vanish to a stray swipe; ✕ is the way out.
    .interactiveDismissDisabled(name != initialName)
    .task {
      // The field is the point of the sheet, so it takes the keyboard — after
      // the presentation animation, which otherwise swallows the focus.
      // (Asking sooner, and again every 50ms until it took, was tried on
      // iOS 26.5: SwiftUI grants it no earlier, so the keyboard still follows
      // the sheet rather than rising with it. A UIKit field that becomes
      // first responder as it joins the window is the way to get that.)
      try? await Task.sleep(for: .milliseconds(400))
      focused = true
    }
  }

  private func field(_ s: Theme) -> some View {
    HStack(spacing: Space.s2) {
      TextField(blankName, text: $name)
        .tallyFont(TallyFont.text, 17)
        .foregroundStyle(s.ink)
        .focused($focused)
        .submitLabel(.done)
        .onSubmit(commit)
      if !name.isEmpty {
        // The clear button HIG "Text fields" asks for; SwiftUI's TextField
        // has no built-in one.
        Button {
          name = ""
        } label: {
          Image(systemName: "xmark.circle.fill")
            .font(.system(size: 16))
            .foregroundStyle(s.ink2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Clear name")
      }
    }
    .padding(.leading, Space.s4)
    .padding(.trailing, Space.s3)
    .frame(height: 52)
    .background {
      // On the glass sheet the field is a wash of the ink rather than the
      // scheme's card: an opaque card would be a hole punched in the glass,
      // and a second pane of glass on top of the first is the one thing HIG
      // "Materials" asks not to stack. On the iPad's opaque form sheet it is
      // the card and its hairline, as before.
      let shape = RoundedRectangle(cornerRadius: Radius.lg)
      if onGlass {
        shape.fill(s.ink.opacity(0.08))
      } else {
        shape.fill(s.card).overlay { shape.strokeBorder(s.line, lineWidth: 1) }
      }
    }
  }

  private func commit() {
    guard canCommit else { return }
    Haptic.success.play()
    if let rename {
      rename(name)
    } else if store.entries.isEmpty {
      // A saved tab whose lines have all been deleted: the store will not
      // re-save it, but it can still be renamed.
      let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
      store.setTabName(trimmed.isEmpty ? blankName : trimmed)
    } else {
      // The store owns the blank-means-today rule; the placeholder only shows
      // it.
      store.saveDraft(name: name)
    }
    dismiss()
  }

  /**
   What a blank name becomes: today's date, with the time once the date alone
   is taken (`TallyStore.defaultTabName`). The placeholder shows it, so the
   field never promises a name the store then changes.
   */
  private var blankName: String { store.defaultTabName(for: subject ?? store.activeID) }
}

/**
 How big the rename sheet is.

 On a phone, just tall enough for the bar, the field and its footnote: a quick
 edit over the calculator, not a screen of its own. On an iPad that same detent
 made a small card stuck to the bottom of the window, over the dock — so there
 it is a form sheet like Settings and the tag pickers (tally-app-v2.jsx,
 `FormSheet`), centred, at the form's width but fitted to the content's height
 rather than the form's ~620pt of empty sheet.

 And what it is made of. At a partial height iOS 26 floats a sheet clear of the
 screen's edges in Liquid Glass — unless it is handed a `presentationBackground`,
 which this sheet used to be: the scheme's screen colour, an opaque slab where
 every system sheet of this size is glass. So on a phone it is handed none. The
 iPad's centred form sheet is not a floating one and stays the scheme's opaque
 surface.
 */
private struct RenameSizing: ViewModifier {
  /// The opaque surface, where the sheet is not glass.
  let surface: Color

  @Environment(\.layoutMode) private var layout

  /// The bar, the field and its footnote. The phone's detent also holds the
  /// home indicator's inset, which a centred form sheet has none of.
  private static let phoneHeight: CGFloat = 200
  private static let padHeight: CGFloat = 180

  func body(content: Content) -> some View {
    if layout.isPad {
      // Fitted to a fixed height rather than to the content's ideal one: a
      // NavigationStack's ideal height leaves its own bar out, and the
      // footnote was cut off under it.
      content
        .frame(height: Self.padHeight)
        .presentationSizing(.form.fitted(horizontal: false, vertical: true))
        .presentationBackground(surface)
    } else {
      content.presentationDetents([.height(Self.phoneHeight)])
    }
  }
}
