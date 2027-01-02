// SheetScreen.swift — Tally Sheets: one small spreadsheet.
//
// An experiment (Dec 2026), on the canvas first and built here from it: type
// text or numbers into cells, let every column total itself, select a few
// cells for their sum, average and count, and write a formula by tapping the
// cells it reads. The functionality of a spreadsheet with as little of its
// furniture as possible.
//
// It opens at home, in the calculation's place and under the calculation's bar
// (HomeScreen, HomeBar), so there is nothing here to close: it is left by
// opening or starting something else.
//
// The screen is thin: `SheetModel` holds where the user is and every action,
// `SheetGrid` draws the cells, `SheetBars` is whatever floats at the foot.
// What is here is the navigation bar, the sheet's menu, and keeping the model
// and the store in step — it saves as it changes, so there is no Save step.
import SwiftUI
import TallyKit
import UIKit

struct SheetScreen: View {
  let id: String
  var layout: LayoutMode = .phone
  /// Opens the archive as an overlay — the portrait iPad's, as on the
  /// calculator.
  var openSaved: (() -> Void)?
  /// The sheet has just been deleted from its own menu. This screen is gone
  /// with it, so the Undo is handed to home, which shows it.
  var onDeleted: ((UndoOffer) -> Void)?

  @Environment(TallyStore.self) private var store
  @Environment(\.theme) private var t
  @Environment(\.scenePhase) private var scenePhase

  @State private var model: SheetModel?
  /// The screen has been in the window once, so a blank sheet has had its caret.
  @State private var greeted = false
  @State private var renameOpen = false
  @State private var tagsOpen = false
  /// Settings as a form sheet — iPad only; a phone pushes it.
  @State private var settingsOpen = false
  /// The sheet as text, while the share sheet is up.
  @State private var shared: SharedText?

  /// The name comes from the store, not the model's copy: Rename writes there.
  private var name: String {
    let stored = store.sheet(id: id)?.name ?? ""
    return stored.isEmpty ? "New sheet" : stored
  }

  var body: some View {
    GeometryReader { geo in
      if let model {
        SheetGrid(model: model, available: geo.size.width - Space.s4 * 2)
          .safeAreaInset(edge: .bottom, spacing: 0) { SheetBars(model: model) }
      }
    }
    .background { ScreenBackground() }
    .background { WindowProbe(onJoin: greet) }
    .navigationTitle(name)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar { toolbar }
    // The name lives in the trailing title menu, as the calculation's does.
    .toolbar(removing: .title)
    .sheet(isPresented: $renameOpen) {
      RenameSheet(name: store.sheet(id: id)?.name ?? "", title: "Rename sheet", subject: id) {
        store.renameSheet(id: id, to: $0)
      }
    }
    .sheet(isPresented: $tagsOpen) { TagsSheet(target: .sheet(id)) }
    .sheet(isPresented: $settingsOpen) { SettingsSheet() }
    .sheet(item: $shared) { ActivityView(items: [$0.text]) }
    .onAppear(perform: load)
    // Saved or Settings pushed on top: the cell is finished with, but the
    // sheet is still the open one.
    .onDisappear { model?.done() }
    // A cell still open when the app goes away is saved as it stands.
    .onChange(of: scenePhase) { _, phase in
      if phase != .active, model?.editingPos != nil { model?.save() }
    }
    .onChange(of: store.sheet(id: id)) { _, stored in
      // Edited on another device. The sheet can stay open here for days.
      if let stored { model?.follow(stored) }
    }
    // Another field has taken the keyboard — the sidebar's search, on an iPad
    // — so the cell lets go of it. Left open, it would take the keyboard back
    // the next time the grid was drawn.
    .onReceive(
      NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)
    ) { note in
      if !(note.object is KeyField) { model?.done() }
    }
  }

  // MARK: - The model and the store

  private func load() {
    guard model == nil, let sheet = store.sheet(id: id) else { return }
    let m = SheetModel(sheet: sheet)
    // Only while it is the open one. The screen outlives the sheet by a
    // moment, and a save from it then would file a sheet just deleted.
    m.onSave = { [store, id] in
      store.openSheetID == id ? store.fileSheet($0, since: $1, caret: $2) : nil
    }
    store.flushOpenSheet = { m.done() }
    model = m
  }

  /**
   A new sheet opens with the caret in its first cell and the keyboard up, so
   it can be typed into at once.

   Once the screen is in the window rather than as it appears: started from
   Saved on a phone, the sheet is put in place underneath the archive before
   the archive goes, and a field that is not in a window cannot take the
   keyboard — nor does it ask twice.
   */
  private func greet() {
    load()
    guard !greeted, let model else { return }
    greeted = true
    if model.sheet.isBlank { model.tap(Sheet.Pos(r: 0, c: 0)) }
  }

  // MARK: - The bar

  @ToolbarContentBuilder
  private var toolbar: some ToolbarContent {
    // The calculator's leading side, landscape's exception included: there the
    // sidebar is on screen, so there is no door, and the "+" sits beside the
    // name (CalculatorScreen+Toolbar, on why).
    if layout != .padLandscape {
      ToolbarItem(placement: .topBarLeading) {
        SavedDoor(layout: layout, open: showSaved)
      }
      ToolbarSpacer(.fixed, placement: .topBarLeading)
      ToolbarItem(placement: .topBarLeading) { newButton }
    } else {
      ToolbarItem(placement: .topBarTrailing) { newButton }
      ToolbarSpacer(.fixed, placement: .topBarTrailing)
    }
    ToolbarItem(placement: .topBarTrailing) {
      TitleMenu(title: name, kind: "sheet", maxWidth: titleWidth) {
        if let model { menu(model) }
      }
    }
    if let model, model.rect != nil {
      ToolbarSpacer(.fixed, placement: .topBarTrailing)
      // The bar's one filled mark, as select mode's Done is on the
      // calculator: the glyph in ctaInk, since white on Midnight's lime
      // all but disappears.
      ToolbarItem(placement: .topBarTrailing) {
        Button { model.done() } label: {
          Image(systemName: "checkmark").foregroundStyle(t.ctaInk)
        }
        .buttonStyle(.glassProminent)
        .tint(t.cta)
        .accessibilityLabel("Done")
      }
    }
  }

  private var newButton: some View {
    NewButton(
      onCalculation: {
        Haptic.tap.play()
        store.newTab()
      },
      onSheet: {
        Haptic.tap.play()
        store.newSheet()
      })
  }

  /// On a phone the name gives way to Done: at its full width the four would
  /// not fit a 375pt bar, and the system would fold some into a "…".
  private var titleWidth: CGFloat {
    layout == .phone && model?.rect != nil ? 144 : 236
  }

  /// Anything that comes up over the sheet finishes the cell first, so the
  /// keyboard is not left up beneath it.
  private func present(_ flag: Binding<Bool>) {
    model?.done()
    flag.wrappedValue = true
  }

  private func showSaved() {
    model?.done()
    openSaved?()
  }

  @ViewBuilder
  private func menu(_ model: SheetModel) -> some View {
    ControlGroup {
      Button("Undo", systemImage: "arrow.uturn.backward") { model.undo() }
        .disabled(!model.canUndo)
      Button("Redo", systemImage: "arrow.uturn.forward") { model.redo() }
        .disabled(!model.canRedo)
    }
    Button("Name…", systemImage: "pencil") { present($renameOpen) }
    Button("Tags…", systemImage: "tag") { present($tagsOpen) }
    // The link a calculation shares is a page the share API draws, and that
    // API knows nothing of sheets; a sheet goes out as text any spreadsheet
    // can take.
    //
    // Presented as the calculation's share sheet is, not with a `ShareLink`:
    // on an iPad that opens a popover anchored to this menu item, which has
    // gone by the time the popover arrives, and it comes up empty.
    Button("Share…", systemImage: "square.and.arrow.up") {
      model.done()
      shared = SharedText(text: model.sheet.plainText)
    }
    Toggle(
      "Column totals", systemImage: "sum",
      isOn: Binding(get: { model.sheet.showTotals }, set: { model.setShowTotals($0) }))
    Divider()
    HomeDestinations(
      layout: layout, filed: store.tabs.count + store.sheets.count,
      openSaved: showSaved, openSettings: { present($settingsOpen) })
    Divider()
    Button("Delete", systemImage: "trash", role: .destructive, action: delete)
  }

  /// Nothing asks first, as nowhere else does: the sheet goes, home is a new
  /// calculation, and the toast above its keys puts the sheet back.
  private func delete() {
    Haptic.impact.play()
    let name = name
    guard let receipt = store.deleteSheet(id: id) else { return }
    onDeleted?(UndoOffer(text: "Deleted “\(name)”") { [store] in store.restore(receipt) })
  }
}

/// Says when the screen is in a window — which `onAppear` does not promise for
/// a view put in place underneath a pushed one.
private struct WindowProbe: UIViewRepresentable {
  var onJoin: () -> Void

  func makeUIView(context: Context) -> ProbeView { ProbeView() }

  func updateUIView(_ view: ProbeView, context: Context) { view.onJoin = onJoin }

  final class ProbeView: UIView {
    var onJoin: () -> Void = {}

    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      guard window != nil else { return }
      // After this pass: it changes state, and UIKit is mid-layout.
      DispatchQueue.main.async { [weak self] in self?.onJoin() }
    }
  }
}

/// Text that can drive `.sheet(item:)`.
private struct SharedText: Identifiable {
  let id = UUID()
  let text: String
}
