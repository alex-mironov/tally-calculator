// SheetModel.swift — what is selected on a sheet, what is being typed, and
// every action the grid and its bars can take.
//
// The sheet itself is the only data (`sheet`, a TallyKit value). Everything
// else here is where the user is in it: the selection's two corners, whether
// the single selected cell has the keyboard, and — while a formula is open —
// where its last tapped reference sits, so the next tap can replace it.
//
// Ported from the design prototype's component (the canvas's "Try it" board),
// action for action. What differs is what a phone needs that a mouse does not:
// a drag on the grid scrolls it, so a selection grows from its handles, and a
// formula takes a range by tap, ":" and tap.
import SwiftUI
import TallyKit

@MainActor
@Observable
final class SheetModel {
  typealias Pos = Sheet.Pos

  private(set) var sheet: Sheet
  /// The grid as the store last had it from here, or gave it. What differs from
  /// this was done here and is not filed yet; nothing else is ever written.
  private var agreed: Sheet

  // MARK: - Where the user is

  /// The selection's two corners. Nil is nothing selected.
  private(set) var anchor: Pos?
  private(set) var focus: Pos?
  /// The single selected cell has the keyboard.
  private(set) var editing = false
  /// The column selected by tapping its total.
  private(set) var column: Int?
  /// Where in the formula the last tapped reference sits, as character offsets.
  private var span: Range<Int>?
  /// What the cell held when the keyboard came up, for Cancel to put back.
  private(set) var original: String?
  /// The sheet as it was when the keyboard came up: one step of undo per cell.
  private var editBase: Sheet?

  // MARK: - Undo

  private var undoStack: [Sheet] = []
  private var redoStack: [Sheet] = []
  var canUndo: Bool { !undoStack.isEmpty || editBase.map { $0 != sheet } == true }
  var canRedo: Bool { !redoStack.isEmpty }

  /// What the bar at the foot offers to take back, for a few seconds.
  struct Notice: Equatable {
    var id = UUID()
    var text: String
  }
  private(set) var notice: Notice?

  /// Files the sheet, given what it was when last agreed and where the caret
  /// is, and answers with what it is now: another device may have changed it
  /// under the caret. Nil if it is no longer the open one.
  var onSave: (_ sheet: Sheet, _ agreed: Sheet, _ caret: Pos?) -> Sheet.Merge? = { _, _, _ in nil }

  init(sheet: Sheet) {
    self.sheet = sheet
    agreed = sheet
  }

  // MARK: - Derived

  var rect: Sheet.Rect? {
    guard let anchor, let focus else { return nil }
    return Sheet.Rect(anchor, focus)
  }

  /// The cell with the keyboard.
  var editingPos: Pos? {
    guard editing, let rect, rect.isSingle else { return nil }
    return rect.lo
  }

  var draft: String { editingPos.map(sheet.raw) ?? "" }
  var isFormula: Bool { editingPos != nil && draft.hasPrefix("=") }
  var standing: Sheet.Standing { Sheet.standing(draft) }

  /// The cell being typed in while its function still waits for cells: it has
  /// no value yet, so nothing may show it as a 0.
  var pending: Pos? {
    guard let p = editingPos, isFormula, standing.isWaiting else { return nil }
    return p
  }

  var isRange: Bool { rect.map { !$0.isSingle } ?? false }
  var isColumnMode: Bool { column != nil && rect != nil }

  /// Which keyboard a cell brings up.
  func wantsLetters(_ p: Pos) -> Bool {
    // A title is a name whatever is under it, even when the name is a year.
    if p.r == 0 { return true }
    if p.c < sheet.columns.count, let pick = sheet.columns[p.c].letters { return pick }
    return p.c == 0
  }

  // MARK: - Selecting

  /// A tap on a cell. While a formula is open it writes the cell's name;
  /// otherwise the cell is selected and takes the keyboard.
  func tap(_ p: Pos) {
    if let at = editingPos, isFormula {
      guard p != at else { return }
      insertReference(p)
      return
    }
    guard p != editingPos else { return }
    let shown = sheet
    endEdit()
    // Leaving the cell can bring in another device's rows and columns; the
    // caret goes to the cell that was tapped, wherever it is now.
    if let p = sheet.place(of: p, from: shown) { beginEdit(p) } else { done() }
  }

  /// A drag on one of the selection's handles: the opposite corner stays.
  func stretch(from fixed: Pos, to p: Pos) {
    guard !isFormula else { return }
    guard endEdit() else { return done() }
    // Both corners: the grid can be replaced by a smaller one mid-drag.
    let onGrid = { [sheet] (p: Pos) in
      Pos(r: min(max(0, p.r), sheet.rowCount - 1), c: min(max(0, p.c), sheet.columnCount - 1))
    }
    let fixed = onGrid(fixed)
    let p = onGrid(p)
    guard anchor != fixed || focus != p else { return }
    anchor = fixed
    focus = p
    column = nil
  }

  /// A tap on a column's total selects the numbers it adds up.
  func pickColumn(_ c: Int) {
    guard sheet.rowCount > 1, sheet.filled(c) > 0 else { return }
    guard endEdit() else { return done() }
    anchor = Pos(r: 1, c: c)
    focus = Pos(r: sheet.rowCount - 1, c: c)
    column = c
  }

  /// Done: nothing selected, keyboard down.
  func done() {
    endEdit()
    anchor = nil
    focus = nil
    column = nil
  }

  // MARK: - Typing

  private func beginEdit(_ p: Pos) {
    anchor = p
    focus = p
    column = nil
    span = nil
    editing = true
    original = sheet.raw(p)
    editBase = sheet
  }

  /**
   Leave the cell: what was typed is saved, and becomes one step of undo.

   False if the grid is no longer the one that was on screen, a push having
   waited for the caret to leave. A row or column picked on the old one must
   not be looked up on the new.
   */
  @discardableResult
  private func endEdit() -> Bool {
    guard editing else { return true }
    let shown = sheet
    save()  // before the caret goes: it may have to move (`replace`)
    if let base = editBase, base != sheet { push(base) }
    editing = false
    span = nil
    original = nil
    editBase = nil
    return sheet.hasSameGrid(as: shown)
  }

  /// The field's text changed under the user's fingers.
  func input(_ text: String) {
    guard let p = editingPos, sheet.raw(p) != text else { return }
    sheet.set(text, at: p)
    span = nil
  }

  /// A key on the strip or a chip: "=" opens a formula, anything else joins it.
  func type(_ text: String) {
    guard let p = editingPos else { return }
    let cur = sheet.raw(p)
    let next = cur.hasPrefix("=") ? cur + text : (text == "=" ? "=" + cur : "=" + cur + text)
    sheet.set(next, at: p)
    span = nil
  }

  /// ↵, → and the keyboard's own Return: on to the next cell.
  func step(dr: Int, dc: Int) {
    endEdit()
    // Read after, not before: the cell may have moved as it was left.
    guard let a = rect?.lo else { return }
    let n = sheet.columnCount
    var p = Pos(r: a.r + dr, c: a.c + dc)
    if p.c >= n { p = Pos(r: a.r + 1, c: 0) }  // past the last column: the next row
    if p.c < 0 { p = Pos(r: a.r - 1, c: n - 1) }
    guard p.r >= 0 else { return }
    if p.r >= sheet.rowCount {
      // Past the last row a new one opens, unless that row is still empty.
      let lastIsEmpty = sheet.cells[sheet.rowCount - 1].allSatisfy(\.isEmpty)
      guard !lastIsEmpty, sheet.canAddRow else { return }
      let before = sheet
      sheet.addRow()
      push(before)
    }
    beginEdit(p)
  }

  /// The keyboard's Return: along the row for words, down the column for numbers.
  func submit() {
    guard let p = editingPos else { return }
    if isFormula || !wantsLetters(p) { step(dr: 1, dc: 0) } else { step(dr: 0, dc: 1) }
  }

  /// ABC / 123: the column remembers. Its title has no say in it.
  func toggleKeyboard() {
    guard let p = editingPos, p.r > 0, p.c < sheet.columns.count else { return }
    sheet.columns[p.c].letters = !wantsLetters(p)
  }

  /// ✓ on the formula bar: keep it, keyboard down, cell still selected.
  func commit() { endEdit() }

  /// ✕ puts the cell back as it was when the keyboard came up.
  func cancel() {
    guard let p = editingPos else { return }
    sheet.set(original ?? "", at: p)
    endEdit()
  }

  // MARK: - References

  /**
   Write a tapped cell's name into the open formula.

   A tap straight after another replaces that reference; a tap after a finished
   piece joins on with "+" (a comma inside a function); and after ":" it
   completes the range.
   */
  private func insertReference(_ p: Pos) {
    guard let at = editingPos else { return }
    var cur = sheet.raw(at)
    let count = cur.count
    let live = span.flatMap { $0.upperBound == count ? $0 : nil }
    if live == nil {
      let k = Sheet.standing(cur)
      if k.afterTerm { cur += k.inFunction ? "," : "+" }
    }
    let start = live?.lowerBound ?? cur.count
    let next = String(cur.prefix(start)) + Sheet.name(p)
    sheet.set(next, at: at)
    span = start..<next.count
  }

  /// "← Left" and "↑ Above": hand a waiting function a whole run in one tap.
  func take(_ run: Sheet.Rect) {
    guard let at = editingPos else { return }
    let cur = sheet.raw(at)
    let text = Sheet.name(run)
    sheet.set(cur + text, at: at)
    span = cur.count..<(cur.count + text.count)
  }

  // MARK: - Totals

  func setTotal(_ fn: Sheet.Total, for c: Int) {
    guard c < sheet.columns.count, sheet.columns[c].total != fn else { return }
    change { $0.columns[c].total = fn }
  }

  func setShowTotals(_ on: Bool) {
    guard sheet.showTotals != on else { return }
    change { $0.showTotals = on }
  }

  /// Keep a selection's sum, average or count as a formula beside it.
  func keep(_ fn: Sheet.Total) {
    guard let q = rect, !q.isSingle else { return }
    var at: Pos?
    change { at = $0.keep(fn, of: q) }
    if let at, sheet.isFormula(at) {
      anchor = at
      focus = at
      column = nil
    }
  }

  // MARK: - Rows and columns

  /// The bottom rail: a row, with the caret in its first cell.
  func addRow() {
    guard sheet.canAddRow else { return }
    endEdit()
    change { $0.addRow() }
    beginEdit(Pos(r: sheet.rowCount - 1, c: 0))
  }

  /// The right rail: a column, with the caret in its first cell.
  func addColumn() {
    guard sheet.canAddColumn else { return }
    endEdit()
    change { $0.addColumn() }
    beginEdit(Pos(r: 0, c: sheet.columnCount - 1))
  }

  func insertRow(at r: Int) { structural { $0.insertRow(at: r) } }
  func moveRow(from: Int, to: Int) { structural { $0.moveRow(from: from, to: to) } }
  func insertColumn(at c: Int) { structural { $0.insertColumn(at: c) } }
  func moveColumn(from: Int, to: Int) { structural { $0.moveColumn(from: from, to: to) } }

  /// Deleting does not ask first: it happens, and a bar offers Undo.
  func deleteRow(_ r: Int) {
    let name = sheet.raw(r, 0)
    guard structural({ $0.deleteRow(r) }) else { return }
    notice = Notice(text: name.isEmpty ? "Deleted row \(r + 1)" : "Deleted “\(name)”")
  }

  func deleteColumn(_ c: Int) {
    let name = sheet.raw(0, c)
    guard structural({ $0.deleteColumn(c) }) else { return }
    notice = Notice(text: name.isEmpty ? "Deleted column \(Sheet.letter(c))" : "Deleted “\(name)”")
  }

  func dismissNotice(_ id: UUID? = nil) {
    if id == nil || notice?.id == id { notice = nil }
  }

  /// A change to the sheet's shape: the selection would point somewhere else
  /// afterwards, so it is dropped. Not made, and false, if the grid was
  /// replaced as the cell was left: row 3 may be a different row by then, and
  /// the user can see that and choose again.
  @discardableResult
  private func structural(_ edit: (inout Sheet) -> Void) -> Bool {
    let same = endEdit()
    anchor = nil
    focus = nil
    column = nil
    guard same else { return false }
    change(edit)
    return true
  }

  // MARK: - History

  /// One undoable change, saved.
  private func change(_ edit: (inout Sheet) -> Void) {
    let before = sheet
    edit(&sheet)
    guard sheet != before else { return }
    // Mid-edit, the change joins the cell's own step.
    if editBase == nil { push(before) }
    save()
  }

  private func push(_ before: Sheet) {
    undoStack.append(before)
    if undoStack.count > 100 { undoStack.removeFirst() }
    redoStack.removeAll()
  }

  func undo() {
    endEdit()
    guard let before = undoStack.popLast() else { return }
    redoStack.append(sheet)
    restore(before)
  }

  func redo() {
    endEdit()
    guard let next = redoStack.popLast() else { return }
    undoStack.append(sheet)
    restore(next)
  }

  private func restore(_ s: Sheet) {
    sheet = s
    anchor = nil
    focus = nil
    column = nil
    notice = nil
    save()
  }

  /// File what has changed. Also called when the app goes to the background,
  /// with a cell still open.
  func save() {
    guard let now = onSave(sheet, agreed, editingPos) else { return }
    if now.sheet.hasSameGrid(as: sheet) {
      agreed = sheet
    } else {
      replace(with: now.sheet, caret: now.caret)
    }
  }

  // MARK: - Another device

  /// The stored sheet changed. While a cell is open it waits: leaving the cell
  /// saves, and that brings it in.
  func follow(_ stored: Sheet) {
    guard !editing, !stored.hasSameGrid(as: sheet) else { return }
    replace(with: stored, caret: nil)
  }

  /// Take a grid that came from elsewhere. The undo history goes, being a
  /// history of the other one; the cell being typed in keeps its own step.
  private func replace(with grid: Sheet, caret: Pos?) {
    sheet = grid
    agreed = grid
    undoStack.removeAll()
    redoStack.removeAll()
    notice = nil
    anchor = caret
    focus = caret
    column = nil
    guard editing else { return }
    if let caret {
      var base = grid
      base.set(original ?? "", at: caret)
      editBase = base
    } else {
      // Its cell is gone, and nothing typed was in it.
      editing = false
      span = nil
      original = nil
      editBase = nil
    }
  }
}
