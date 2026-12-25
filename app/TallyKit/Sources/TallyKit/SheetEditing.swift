// SheetEditing.swift — inserting, deleting and moving rows and columns.
//
// The rule the design sets (canvas, "A row's menu"): formulas follow their
// cells. After an insert or a delete, B3 + C3 still adds the same two numbers;
// a range grows or shrinks with the rows inside it; and a formula that pointed
// at something deleted says so (`Sheet.goneMark`, which reads as "No such
// cell") rather than quietly giving a different answer.
//
// The header is not a row in this sense: it cannot be deleted or moved, and
// nothing is inserted above it.
import Foundation

extension Sheet {

  private enum Axis { case row, column }

  /// Body rows that can go: every one but the last left.
  public var canDeleteRow: Bool { rowCount > 2 }
  public var canDeleteColumn: Bool { columnCount > 1 }

  // MARK: - Rows

  /// A new empty row at `r` (1 is the first row under the header; `rowCount`
  /// puts it at the end). Rows from `r` on move down.
  public mutating func insertRow(at r: Int) {
    guard canAddRow, r >= 1, r <= rowCount else { return }
    remap(.row, point: { $0 >= r ? $0 + 1 : $0 }, span: { lo, hi in (lo >= r ? lo + 1 : lo, hi >= r ? hi + 1 : hi) })
    cells.insert(Array(repeating: "", count: columnCount), at: r)
  }

  public mutating func deleteRow(_ r: Int) {
    guard canDeleteRow, r >= 1, r < rowCount else { return }
    remap(.row, point: Sheet.afterDelete(r), span: Sheet.spanAfterDelete(r))
    cells.remove(at: r)
  }

  /// Take row `from` out and put it back so that it ends up at `to`.
  public mutating func moveRow(from: Int, to: Int) {
    guard from != to, from >= 1, from < rowCount, to >= 1, to < rowCount else { return }
    remap(.row, point: Sheet.afterMove(from, to), span: Sheet.spanAfterMove(from, to))
    let row = cells.remove(at: from)
    cells.insert(row, at: to)
  }

  // MARK: - Columns

  public mutating func insertColumn(at c: Int) {
    guard canAddColumn, c >= 0, c <= columnCount else { return }
    remap(.column, point: { $0 >= c ? $0 + 1 : $0 }, span: { lo, hi in (lo >= c ? lo + 1 : lo, hi >= c ? hi + 1 : hi) })
    cells = cells.map { row in
      var row = row
      row.insert("", at: c)
      return row
    }
    columns.insert(Column(), at: c)
  }

  public mutating func deleteColumn(_ c: Int) {
    guard canDeleteColumn, c >= 0, c < columnCount else { return }
    remap(.column, point: Sheet.afterDelete(c), span: Sheet.spanAfterDelete(c))
    cells = cells.map { row in
      var row = row
      row.remove(at: c)
      return row
    }
    columns.remove(at: c)
  }

  public mutating func moveColumn(from: Int, to: Int) {
    guard from != to, from >= 0, from < columnCount, to >= 0, to < columnCount else { return }
    remap(.column, point: Sheet.afterMove(from, to), span: Sheet.spanAfterMove(from, to))
    cells = cells.map { row in
      var row = row
      let v = row.remove(at: from)
      row.insert(v, at: to)
      return row
    }
    let col = columns.remove(at: from)
    columns.insert(col, at: to)
  }

  // MARK: - Where an index goes

  private static func afterDelete(_ gone: Int) -> (Int) -> Int? {
    { $0 == gone ? nil : ($0 > gone ? $0 - 1 : $0) }
  }

  /// A range loses the deleted line and closes up; only a range that was
  /// nothing but that line is gone.
  private static func spanAfterDelete(_ gone: Int) -> (Int, Int) -> (Int, Int)? {
    { lo, hi in
      if gone < lo { return (lo - 1, hi - 1) }
      if gone > hi { return (lo, hi) }
      return lo == hi ? nil : (lo, hi - 1)
    }
  }

  private static func afterMove(_ from: Int, _ to: Int) -> (Int) -> Int {
    { x in
      if x == from { return to }
      if from < to, x > from, x <= to { return x - 1 }
      if from > to, x >= to, x < from { return x + 1 }
      return x
    }
  }

  /**
   A range under a move. Reordering inside a range changes nothing: it still
   covers the same lines, so its sum is the same. Otherwise the line is taken
   out (the range closes up, or follows it if it was the whole range) and put
   back, and a range it lands inside grows to take it — the same two rules a
   delete and an insert follow.
   */
  private static func spanAfterMove(_ from: Int, _ to: Int) -> (Int, Int) -> (Int, Int)? {
    { lo, hi in
      if lo <= from, from <= hi, lo <= to, to <= hi { return (lo, hi) }
      guard let (a, b) = spanAfterDelete(from)(lo, hi) else { return (to, to) }
      return (a >= to ? a + 1 : a, b >= to ? b + 1 : b)
    }
  }

  // MARK: - Rewriting references

  /// Rewrite every reference in every formula along one axis. `point` moves a
  /// lone cell and `span` a range's two ends; nil means it no longer exists.
  private mutating func remap(
    _ axis: Axis, point: (Int) -> Int?, span: (Int, Int) -> (Int, Int)?
  ) {
    for r in 0..<rowCount {
      for c in 0..<columnCount where cells[r][c].hasPrefix("=") {
        let text = cells[r][c]
        let refs = Sheet.references(in: text)
        guard !refs.isEmpty else { continue }
        let chars = Array(text)
        var out = ""
        var last = 0
        for ref in refs {
          out += String(chars[last..<ref.range.lowerBound])
          out += Sheet.rewritten(ref, axis, point: point, span: span)
          last = ref.range.upperBound
        }
        out += String(chars[last...])
        cells[r][c] = out
      }
    }
  }

  private static func rewritten(
    _ ref: Reference, _ axis: Axis, point: (Int) -> Int?, span: (Int, Int) -> (Int, Int)?
  ) -> String {
    let q = ref.rect
    if !ref.isRange {
      switch axis {
      case .row: return point(q.r0).map { name(Pos(r: $0, c: q.c0)) } ?? goneMark
      case .column: return point(q.c0).map { name(Pos(r: q.r0, c: $0)) } ?? goneMark
      }
    }
    switch axis {
    case .row:
      guard let (lo, hi) = span(q.r0, q.r1) else { return goneMark }
      return name(Pos(r: lo, c: q.c0)) + ":" + name(Pos(r: hi, c: q.c1))
    case .column:
      guard let (lo, hi) = span(q.c0, q.c1) else { return goneMark }
      return name(Pos(r: q.r0, c: lo)) + ":" + name(Pos(r: q.r1, c: hi))
    }
  }
}
