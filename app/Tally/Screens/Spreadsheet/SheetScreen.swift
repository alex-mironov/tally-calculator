// SheetScreen.swift — Tally Sheets: one small spreadsheet.
//
// An experiment (Dec 2026), on the canvas first and built here from it: type
// text or numbers into cells, let every column total itself, select a few
// cells for their sum, average and count, and write a formula by tapping the
// cells it reads. The functionality of a spreadsheet with as little of its
// furniture as possible.
//
// The screen is thin: `SheetModel` holds where the user is and every action,
// `SheetGrid` draws the cells, `SheetBars` is whatever floats at the foot.
// What is here is the navigation bar, the sheet's menu, and the sheet's
// lifetime — it saves as it changes, so there is no Save step, and a new sheet
// left with nothing typed is thrown away on the way out.
import SwiftUI
import TallyKit

struct SheetScreen: View {
  let id: String
  /// Closes the screen when it was presented rather than pushed (iPad).
  var close: (() -> Void)?

  @Environment(TallyStore.self) private var store
  @Environment(\.theme) private var t
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scenePhase

  @State private var model: SheetModel?
  @State private var renameOpen = false
  @State private var tagsOpen = false
  @State private var confirmingDelete = false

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
    .navigationTitle(name)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar { toolbar }
    .sheet(isPresented: $renameOpen) {
      RenameSheet(name: store.sheet(id: id)?.name ?? "", title: "Rename sheet") {
        store.renameSheet(id: id, to: $0)
      }
    }
    .sheet(isPresented: $tagsOpen) { TagsSheet(target: .sheet(id)) }
    .confirmationDialog(
      "Delete “\(name)”?", isPresented: $confirmingDelete, titleVisibility: .visible
    ) {
      Button("Delete", role: .destructive) {
        Haptic.impact.play()
        // Gone before the screen leaves, so leaving cannot save it back.
        model = nil
        store.deleteSheet(id: id)
        leave()
      }
    } message: {
      Text("This can’t be undone.")
    }
    .task { open() }
    .onDisappear {
      model?.done()
      store.discardSheetIfBlank(id: id)
    }
    // A cell still open when the app goes away is saved as it stands.
    .onChange(of: scenePhase) { _, phase in
      if phase != .active { model?.save() }
    }
  }

  private func open() {
    guard model == nil else { return }
    guard let sheet = store.sheet(id: id) else {
      leave()
      return
    }
    let m = SheetModel(sheet: sheet)
    m.onSave = { [store] in store.saveSheet($0) }
    model = m
    // A new sheet opens with the caret in its first cell and the keyboard up,
    // so it can be typed into at once.
    if sheet.isBlank { m.tap(Sheet.Pos(r: 0, c: 0)) }
  }

  private func leave() {
    if let close { close() } else { dismiss() }
  }

  // MARK: - The bar

  @ToolbarContentBuilder
  private var toolbar: some ToolbarContent {
    if close != nil {
      ToolbarItem(placement: .topBarLeading) {
        Button(role: .close) { leave() }
      }
    }
    // Tap the title to name the sheet.
    ToolbarItem(placement: .principal) {
      Button { renameOpen = true } label: {
        Text(name)
          .tallyFont(TallyFont.textSemi, 17)
          .foregroundStyle(t.ink)
          .lineLimit(1)
      }
      .buttonStyle(.plain)
      .accessibilityLabel("\(name), rename")
    }
    if let model {
      if model.rect != nil {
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
      } else {
        ToolbarItem(placement: .topBarTrailing) {
          Menu {
            menu(model)
          } label: {
            Label("Sheet menu", systemImage: "ellipsis")
          }
        }
      }
    }
  }

  @ViewBuilder
  private func menu(_ model: SheetModel) -> some View {
    ControlGroup {
      Button("Undo", systemImage: "arrow.uturn.backward") { model.undo() }
        .disabled(!model.canUndo)
      Button("Redo", systemImage: "arrow.uturn.forward") { model.redo() }
        .disabled(!model.canRedo)
    }
    Toggle(
      "Column totals", systemImage: "sum",
      isOn: Binding(get: { model.sheet.showTotals }, set: { model.setShowTotals($0) }))
    Divider()
    Button("Rename…", systemImage: "pencil") { renameOpen = true }
    Button("Tags…", systemImage: "tag") { tagsOpen = true }
    // The link a calculation shares is a page the share API draws, and that
    // API knows nothing of sheets; a sheet goes out as text any spreadsheet
    // can take.
    ShareLink(item: model.sheet.plainText) {
      Label("Share…", systemImage: "square.and.arrow.up")
    }
    Divider()
    Button("Delete", systemImage: "trash", role: .destructive) { confirmingDelete = true }
  }
}
