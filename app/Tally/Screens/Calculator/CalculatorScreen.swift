// CalculatorScreen.swift — Tally's one screen: a nameable tab, a labelled list
// of amounts, a live total, the in-progress entry, and the keypad.
//
// Ported from mobile/src/app/index.tsx (1,022 lines). Much of that file was
// bridge tax — the frame-the-label bar-button workarounds, the responder
// sibling under the entry card, the ListScroll native module, the React
// Compiler's rules about where a function could be declared — and none of it
// appears here. What survives is the choreography, which is the actual design:
//
//   · the keypad is ~360pt, around 40% of the screen, so it can be stowed to
//     give the list that space back: drag the dock's grabber, or tap it
//     (see "keypad avoidance" in CalculatorScreen+Dock);
//   · stowing and the system keyboard share one collapse path, so they can
//     never fight over the same height;
//   · select mode is a read-only lens over the tab *in place* — the tab becomes
//     the answer rather than opening a second copy of itself.
//
// This file is the composition root: the screen's state and its body. The rest
// is split by area, as extensions on this type unless it is a view of its own:
//
//   CalculatorScreen+Layout   phone column, iPad portrait, iPad landscape
//   CalculatorList            the lines, or the empty state
//   HeroTotal                 the total at the head, copying it, the toasts
//   CalculatorScreen+Dock     the input dock: entry row, draft, keys, stow
//   CalculatorScreen+Draft    keys, commit, edit, delete and its undo, references
//   CalculatorScreen+Keyboard a hardware keyboard driving the pad
//   CalculatorScreen+Select   select mode, and its footer in the dock's place
//   CalculatorScreen+Toolbar  title, bar buttons, More menu, share link
import Combine
import SwiftUI
import TallyKit

struct CalculatorScreen: View {
  @Environment(TallyStore.self) var store
  @Environment(\.theme) var t
  @Environment(\.accessibilityReduceMotion) var reduceMotion

  /**
   Which of the three layouts to draw: the phone's column, the portrait iPad's
   wider column with a centred dock, or the landscape iPad's main column with
   the dock in a pane of its own.

   A plain parameter, decided by `RootView` from the *window's* width. This
   screen deliberately does no measuring of its own: every previous attempt to
   work it out from here — size class, GeometryReader through state,
   GeometryReader off the proxy, ViewThatFits — failed the same way, because
   this used to be the detail column of a NavigationSplitView and the width
   reaching the branch disagreed with the width reaching the container. There is
   no split view any more and no geometry here; see RootView.
   */
  var layout: LayoutMode = .phone

  /// The width this screen is laid out at — the window, less the sidebar where
  /// there is one. Worked out by `RootView` for the same reason as `layout`;
  /// only the portrait iPad's dock reads it.
  var width: CGFloat = 0

  /**
   Opens the archive as an overlay — the portrait iPad's.

   `nil` everywhere else: on a phone the archive is a push, and in landscape it
   is already on screen as the sidebar, so the toolbar has no door to it at all.
   */
  var openSaved: (() -> Void)?

  /// A sheet just deleted from its own menu, which left home here: its Undo
  /// is said in the toast above the keys. Home keeps it and its clock.
  var restorable: Binding<UndoOffer?> = .constant(nil)

  // ---- the line being typed ----
  /**
   The draft and its note, in an object of their own rather than as `@State`
   here, so that a keystroke invalidates only the views that read them.

   As plain `@State` on this screen, every key re-ran this whole body — the
   hero, the List, and all fifty rows of a fifty-line tab (List evaluated every
   row, not just the visible ones), for a change that only the dock shows.
   Measured on a 50-line tab with 20 saved: 50 row bodies, the hero and the
   screen per key, ~11ms of main thread per keystroke on the simulator, and
   ~22ms per letter of a note. An `@Observable` is tracked per property, per
   view: only a body that *reads* `line.text` is invalidated by it, and only
   the dock does. Nothing in this body may — `draft` below is a forwarder for
   the actions (press, commit, edit), which run outside any body.
   */
  @State var line = EntryDraft()
  var draft: String {
    get { line.text }
    nonmutating set { line.text = newValue }
  }
  var note: String {
    get { line.note }
    nonmutating set { line.note = newValue }
  }
  @State var noteOpen = false
  @State var editingID: String?
  /// Bumped when an invalid commit is refused; each bump shakes the draft.
  @State var shakes = 0
  /// The draft as it stood when it was refused. Typing on ends the shake.
  @State var refusedDraft: String?
  @State var copied = false
  /// Which copy the "Total copied" toast is showing, so each has its own clock.
  @State var copies = 0
  /// The latest delete, while its "Undo" is on offer (CalculatorScreen+Draft).
  @State var undo: TallyStore.DeletedLine?
  /// Freshly committed: drives the row's one-shot highlight and the scroll.
  @State var justAddedID: String?
  /// Link mode, from the keypad's link key: tapping a line above links it
  /// into the draft, or unlinks it. The keypad folds to the operators
  /// meanwhile; "123" (or a digit from a keyboard) ends it.
  @State var referencing = false
  /// Set as link mode ends: the line the list goes back to, now that the full
  /// pad covers the foot of it again. The list clears it once it has.
  @State var returnTo: String?
  /// "Updated ⑤ Taxi tip": a commit moved the lines built on it.
  @State var notice: Notice?
  /// A line other lines link, waiting on the user's word before it goes.
  @State var confirmDelete: Entry?

  // ---- keypad stow ----
  /**
   How far the keys are stowed, in an object of its own for the reason `line`
   is one: the stow drag writes it on every frame of the finger, and as
   `@State` here each of those frames re-ran this whole body — the hero, the
   List and every row, the ~11ms per pass a keystroke used to cost on a 50-line
   tab, against a 120Hz frame's 8 — and the dock jittered behind the finger.
   Only the dock reads it now; `stow` below is a forwarder for the actions,
   which run outside any body.
   */
  @State var pad = PadStow()
  var stow: CGFloat {
    get { pad.value }
    nonmutating set { pad.value = newValue }
  }
  @State var keyboardHeight: CGFloat = 0

  // ---- sheets and sharing ----
  /// Something is presented over the calculator.
  var presenting: Bool {
    renameOpen || tagsOpen || settingsOpen || confirmDelete != nil || share != nil
  }

  /// The menu's "Rename…" / "Name…": the name-only sheet.
  @State var renameOpen = false
  /// The menu's "Tags…": the tag catalog as this tab's picker.
  @State var tagsOpen = false
  /// Settings as a form sheet — iPad only; a phone pushes it.
  @State var settingsOpen = false
  @State var share: SharePayload?
  @State var shareFailed = false

  // ---- hardware keyboard ----
  /**
   Whether this screen is the one showing — pushed under Saved or Settings it
   isn't, and its pad shouldn't take the keys typed there.

   A hardware keyboard reaches the pad through a `KeyCatcher` (see it for why
   not `.focusable()` + `.onKeyPress`, which raised the software keyboard
   whenever a menu opened). It holds first responder while `takesKeys`.
   */
  @State var shown = false
  /// The note field's focus: taken as the field opens, so typing goes straight
  /// into it. The pad needs no focus of its own to hand back to — `takesKeys`
  /// turning true as the field closes reclaims the keys.
  @FocusState var noteFocused: Bool

  // ---- multi-select ----
  @State var selectMode = false
  @State var picked: Set<String> = []

  var body: some View {
    @Bindable var store = store

    ZStack {
      ScreenBackground()

      switch layout {
      case .phone: compactLayout
      case .padPortrait: portraitLayout
      case .padLandscape: wideLayout
      }
    }
    // `minHeight: 0` is load-bearing. Ignoring the keyboard's safe area moves
    // where this is *placed*, not what it is *sized* against: SwiftUI still
    // asks for a height that fits above the keyboard, and the hero plus the
    // dock lifted over it do not. Left to report that honest minimum, the
    // column was centred on the space it had overflowed — and half the excess
    // went up under the navigation bar, the total sliding over the bar's
    // buttons every time a keyboard rose (the note field's, and any sheet's).
    // A frame that will take any height keeps the column where it is, and the
    // list absorbs the difference as it was always meant to.
    .frame(minHeight: 0, maxHeight: .infinity)
    // SwiftUI's automatic keyboard avoidance would push the whole stack up
    // *and* the keypad would collapse, double-counting the same height. The
    // screen drives it by hand instead — see `shut` below.
    .ignoresSafeArea(.keyboard, edges: .bottom)
    .navigationTitle(navigationTitle)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar { toolbar }
    // The name lives in the trailing title menu (CalculatorScreen+Toolbar);
    // only select mode's "N selected" takes the centre, as the design has it.
    .toolbar(removing: selectMode ? nil : .title)
    .onReceive(keyboardPublisher) { height in
      // The one keyboard this screen raises is the note field's, and that is
      // the only one the dock gets out of the way of. The notification is
      // app-wide: left unfiltered, the keyboard under the Rename sheet folded
      // the keys and lifted the dock *behind* the sheet — which shows through
      // it, now that the sheet is glass. Going down, or changing height once
      // it is up, is always taken.
      if height == 0 || keyboardHeight > 0 || (noteOpen && !presenting) {
        keyboardHeight = height
      }
    }
    // The draft belongs to the tab it was typed on. Opening a saved
    // calculation — or starting a fresh one — swaps `entries` out from under
    // the editor, and the draft, its note and the row being edited are local to
    // this screen. Keyed on tabEpoch rather than activeID, because a new tab
    // started from an already-unsaved one leaves activeID nil on both sides.
    // An undo belongs to its tab too: the store would refuse it on another
    // tab anyway, but the toast shouldn't offer what it can't do.
    .onChange(of: store.tabEpoch) {
      clearDraft()
      returnTo = nil  // a page just opened rests where it opened
      undo = nil
    }
    // A hardware keyboard drives the pad. Nearly free, and on an iPad — where
    // one is often attached — it is the difference between a calculator you
    // poke at and one you can actually run a list of numbers through.
    .background { KeyCatcher(isActive: takesKeys, onKey: handleKey) }
    .onAppear { shown = true }
    .onDisappear { shown = false }
    .onChange(of: noteOpen) { _, open in
      if !open { line.notePool = nil }  // built afresh the next time the field opens
    }
    .sheet(isPresented: $renameOpen) { RenameSheet(name: store.tabName) }
    .sheet(isPresented: $tagsOpen) { TagsSheet(target: .current) }
    .sheet(isPresented: $settingsOpen) { SettingsSheet() }
    .sheet(item: $confirmDelete) { entry in
      ConfirmDeleteSheet(
        entry: entry,
        position: positionFor(entry.id) ?? 0,
        dependents: store.dependents(of: entry.id).map { (positionFor($0.id) ?? 0, $0) },
        onDelete: { deleteNow(entry) })
    }
    .sheet(item: $share) { ActivityView(items: [$0.url]) }
    .alert("Couldn’t create the link", isPresented: $shareFailed) {
      Button("OK", role: .cancel) {}
    } message: {
      Text("Check your connection and try again.")
    }
  }
}

/// The toast after a commit that moved linked lines.
struct Notice: Equatable {
  enum Kind: Equatable {
    case one(position: Int, note: String)
    case many(Int)
  }
  let kind: Kind
  /// So that two identical notices in a row are still two, each on its own clock.
  let id = UUID()
}

/// The line being typed: the draft and its note. An object rather than two
/// `@State` strings — see `CalculatorScreen.line` for what that saves.
@MainActor
@Observable
final class EntryDraft {
  var text = "" {
    didSet {
      // Written only when the set changes, so the list — which reads this to
      // mark the rows the draft links — is invalidated by a link going in or
      // out, never by a digit.
      guard text.contains("{") || !linked.isEmpty else { return }
      let now = Set(Calc.refs(in: text))
      if now != linked { linked = now }
    }
  }
  var note = ""
  /// The lines the draft links, by id.
  private(set) var linked: Set<String> = []

  struct NoteCandidate {
    let name: String
    let key: String
  }

  /// The note suggestions' candidates while the note field is open (see
  /// `CalculatorScreen.noteSuggestions`); nil while it is shut. A cache, not
  /// state — so ignored by observation: filling it from inside the dock's body
  /// must not invalidate that body.
  @ObservationIgnored var notePool: [NoteCandidate]?
}

/// How far the keys are stowed. An object rather than `@State` — see
/// `CalculatorScreen.pad` for what that saves.
@MainActor
@Observable
final class PadStow {
  /// 0 = keypad up, 1 = fully stowed. Intermediate values are the live drag.
  var value: CGFloat = 0
  /// Where the drag started, nil while none is in progress. Only the gesture
  /// reads it, so it is no one's to observe.
  @ObservationIgnored var atDragStart: CGFloat?

  /// The resting state, which drives the VoiceOver labels and whether tapping
  /// the draft doubles as "bring the keys back".
  var stowed: Bool { value >= 0.5 }
}
