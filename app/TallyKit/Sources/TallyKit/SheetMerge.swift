// SheetMerge.swift — what happens when a sheet was edited on two devices.
//
// iCloud hands over whole sheets, and the one that is open here can change
// underneath a cell that has the caret. So the screen remembers the grid it
// last agreed with the store on, and that is what tells an edit made here from
// one that arrived: only the first is carried over.
import Foundation

extension Sheet {
  /// The same cells, column settings and totals. The name, the tags and the
  /// date are the store's, and are not compared.
  public func hasSameGrid(as other: Sheet) -> Bool {
    cells == other.cells && columns == other.columns && showTotals == other.showTotals
  }

  func hasSameShape(as other: Sheet) -> Bool {
    rowCount == other.rowCount && columnCount == other.columnCount
  }

  /// A sheet with this device's edits on top of what arrived.
  public struct Merge: Equatable, Sendable {
    public var sheet: Sheet
    /// Where the cell with the caret is now. Nil if it is gone, or if there
    /// was no caret.
    public var caret: Pos?
  }

  /**
   This grid's changes since `base`, on top of `theirs`.

   While the rows and columns still line up that is cell by cell, and a cell
   changed on both sides keeps what was typed here.

   When rows or columns were added or removed elsewhere, theirs is kept whole
   and the typed text goes to wherever its cell has moved to. If that cell
   cannot be found — its row was deleted, say — the text goes in a row at the
   foot. It may not belong there, but it can be seen and moved; writing this
   grid back would undo everything done on the other device, and dropping the
   text would lose it without a word. Only a sheet already at its last row has
   nowhere to put it. A formula is kept as it was typed: its references are not
   moved, there being no telling which rows it was read against.
   */
  func merged(since base: Sheet, onto theirs: Sheet, caret: Pos? = nil) -> Merge {
    var out = theirs
    if theirs.hasSameGrid(as: base) {
      out.cells = cells
      out.columns = columns
      out.showTotals = showTotals
      return Merge(sheet: out, caret: caret)
    }
    // A row or column added or removed here, in the moment before the screen
    // took in what arrived. That is one tap to repeat; theirs may be an hour's
    // work.
    guard hasSameShape(as: base) else { return Merge(sheet: theirs, caret: nil) }

    if showTotals != base.showTotals { out.showTotals = showTotals }
    let aligned = theirs.hasSameShape(as: base)
    if aligned {
      for c in columns.indices {
        if columns[c].total != base.columns[c].total { out.columns[c].total = columns[c].total }
        if columns[c].letters != base.columns[c].letters {
          out.columns[c].letters = columns[c].letters
        }
      }
    }

    var at = aligned ? caret : caret.flatMap { theirs.place(of: $0, from: base) }
    for r in cells.indices {
      for c in cells[r].indices where cells[r][c] != base.cells[r][c] {
        let p = Pos(r: r, c: c)
        let to = aligned ? p : theirs.place(of: p, from: base) ?? out.footPlace(for: p, text: cells[r][c])
        if let to { out.set(cells[r][c], at: to) }
        if p == caret { at = to }
      }
    }
    return Merge(sheet: out, caret: at)
  }

  /**
   Where a cell of `base` is in this grid, after rows or columns have come or
   gone: where it was, or along by as many as were added or removed. Told by
   what it held, the name of its row and the title of its column. Nil if
   neither place looks like it.
   */
  public func place(of p: Pos, from base: Sheet) -> Pos? {
    if hasSameShape(as: base) { return p }
    let dr = rowCount - base.rowCount
    let dc = columnCount - base.columnCount
    // Titles stay put while no column comes or goes.
    if p.r == 0, dc == 0 { return p }
    // The header is always the first row.
    let rows = p.r == 0 || dr == 0 ? [p.r] : [p.r, p.r + dr]
    let cols = dc == 0 ? [p.c] : [p.c, p.c + dc]
    let candidates = rows.flatMap { r in cols.map { Pos(r: r, c: $0) } }.filter {
      $0.r >= (p.r == 0 ? 0 : 1) && $0.r < rowCount && $0.c >= 0 && $0.c < columnCount
        && (dc == 0 || raw(0, $0.c) == base.raw(0, p.c))
    }
    let name = base.raw(p.r, 0)
    let title = base.raw(0, p.c)

    // The surest sign first. Rows often have no name, and then only the rest
    // of the row tells one from the next.
    return candidates.first { cells[$0.r] == base.cells[p.r] }
      ?? candidates.first { raw($0) == base.raw(p) && cells[$0.r].contains(name) }
      // The cell itself was changed there too, but its row can still be known:
      // by name, or because only columns came or went.
      ?? candidates.first { p.c > 0 && p.r > 0 && !name.isEmpty && cells[$0.r].contains(name) }
      ?? candidates.first { _ in p.r > 0 && dr == 0 && !title.isEmpty }
  }

  /// A place at the foot for text whose own cell is gone: the last row if it is
  /// empty, or a new one. Nil for no text, or no room.
  private mutating func footPlace(for p: Pos, text: String) -> Pos? {
    guard !text.isEmpty else { return nil }
    if !cells[rowCount - 1].allSatisfy(\.isEmpty) {
      guard canAddRow else { return nil }
      addRow()
    }
    return Pos(r: rowCount - 1, c: min(p.c, columnCount - 1))
  }
}
