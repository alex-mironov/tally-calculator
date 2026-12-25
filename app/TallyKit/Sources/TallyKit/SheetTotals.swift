// SheetTotals.swift — the footer under each column, the quick answers for a
// selection, and how a number is written.
//
// The footer is not a row of cells. It takes no part in references, cannot be
// sorted out of place, and leaves out a cell that already totals its own
// column — the lesson from Craft, where a Total row is ordinary cells and
// breaks the moment the table is reordered.
import Foundation

extension Sheet {

  // MARK: - A column's total

  /**
   The numbers a column's total reads: every number under the header, except a
   cell whose formula already reads its own column (a hand-made total, which
   would otherwise be counted twice).

   `skipping` is the cell being typed in while its function still waits for
   cells: it has no value yet, and must not show up as a 0.
   */
  public func columnNumbers(_ c: Int, skipping: Pos? = nil) -> [Double] {
    var out: [Double] = []
    guard rowCount > 1 else { return out }
    for r in 1..<rowCount {
      let p = Pos(r: r, c: c)
      if p == skipping { continue }
      let text = raw(p)
      if text.hasPrefix("="), Sheet.references(in: text).contains(where: { $0.a.c == c || $0.b.c == c }) {
        continue
      }
      if let n = value(p).number { out.append(n) }
    }
    return out
  }

  /// Cells under the header with anything in them.
  public func filled(_ c: Int) -> Int {
    guard rowCount > 1 else { return 0 }
    return (1..<rowCount).filter { !raw($0, c).trimmingCharacters(in: .whitespaces).isEmpty }.count
  }

  /// Formulas in the column that cannot be worked out, which its total leaves out.
  public func failedCells(_ c: Int, skipping: Pos? = nil) -> Int {
    guard rowCount > 1 else { return 0 }
    return (1..<rowCount).filter { r in
      let p = Pos(r: r, c: c)
      return p != skipping && isFormula(p) && value(p) == .failed
    }.count
  }

  /// What sits under a column: its own choice, else the sum for numbers and
  /// nothing for text — which can only be counted.
  public func total(of c: Int, skipping: Pos? = nil) -> Total {
    let pick = c < columns.count ? columns[c].total : nil
    if !columnNumbers(c, skipping: skipping).isEmpty { return pick ?? .sum }
    return pick == .count ? .count : .none
  }

  /// A column's total as a number; nil where there is nothing to show.
  public func totalValue(of c: Int, as fn: Total, skipping: Pos? = nil) -> Double? {
    if fn == .none { return nil }
    let nums = columnNumbers(c, skipping: skipping)
    if nums.isEmpty {
      let n = filled(c)
      return fn == .count && n > 0 ? Double(n) : nil
    }
    switch fn {
    case .count: return Double(nums.count)
    case .avg: return nums.reduce(0, +) / Double(nums.count)
    case .sum, .none: return nums.reduce(0, +)
    }
  }

  /// A column's total as it is written: a count is a whole number, a sum or an
  /// average takes the column's decimals.
  public func totalText(of c: Int, as fn: Total, skipping: Pos? = nil) -> String {
    guard let n = totalValue(of: c, as: fn, skipping: skipping) else { return "" }
    return fn == .count ? Sheet.fmt(n) : Sheet.fmt(n, twoPlaces: hasDecimals(c))
  }

  // MARK: - A selection's quick answers

  public struct Stats: Equatable, Sendable {
    public var count: Int
    public var sum: Double
    public var avg: Double { count > 0 ? sum / Double(count) : 0 }
  }

  public func stats(_ q: Rect) -> Stats {
    var count = 0
    var sum = 0.0
    for r in q.r0...q.r1 {
      for c in q.c0...q.c1 {
        if let n = value(Pos(r: r, c: c)).number {
          count += 1
          sum += n
        }
      }
    }
    return Stats(count: count, sum: sum)
  }

  /// Where a kept result lands.
  public struct Landing: Equatable, Sendable {
    public enum Place: Equatable, Sendable { case rowEnd, newColumn, below, newRow }
    public var pos: Pos
    public var place: Place

    public var phrase: String {
      switch place {
      case .rowEnd: return "at the end of the row"
      case .newColumn: return "in a new column"
      case .below: return "in the cell below"
      case .newRow: return "in a new row"
      }
    }
  }

  /// Where a selection's kept result goes: the end of the row for a run
  /// across, otherwise under the column.
  public func landing(for q: Rect) -> Landing {
    let n = columnCount
    if q.r0 == q.r1, q.c0 != q.c1 {
      if q.c1 + 1 < n, let c = ((q.c1 + 1)..<n).first(where: { raw(q.r0, $0).isEmpty }) {
        return Landing(pos: Pos(r: q.r0, c: c), place: .rowEnd)
      }
      if canAddColumn { return Landing(pos: Pos(r: q.r0, c: n), place: .newColumn) }
    }
    if q.r1 + 1 < rowCount, let r = ((q.r1 + 1)..<rowCount).first(where: { raw($0, q.c1).isEmpty }) {
      return Landing(pos: Pos(r: r, c: q.c1), place: .below)
    }
    return Landing(pos: Pos(r: rowCount, c: q.c1), place: .newRow)
  }

  /// Write a selection's sum, average or count as a formula where `landing`
  /// says, growing the sheet if it has to. Returns the cell it went in.
  @discardableResult
  public mutating func keep(_ fn: Total, of q: Rect) -> Pos? {
    guard fn != .none else { return nil }
    let to = landing(for: q)
    switch to.place {
    case .newColumn: addColumn()
    case .newRow: addRow()
    case .rowEnd, .below: break
    }
    guard to.pos.r < rowCount, to.pos.c < columnCount else { return nil }
    set("=\(fn.rawValue)(\(Sheet.name(q)))", at: to.pos)
    return to.pos
  }

  // MARK: - Writing numbers

  /// Any number in the column with decimals — in which case every number in it
  /// shows two, so the points line up.
  public func hasDecimals(_ c: Int) -> Bool {
    guard rowCount > 1 else { return false }
    return (1..<rowCount).contains { r in
      guard let v = value(Pos(r: r, c: c)).number else { return false }
      // JavaScript's Math.round, as the prototype has it: halves go up.
      return (v * 100 + 0.5).rounded(.down).truncatingRemainder(dividingBy: 100) != 0
    }
  }

  /**
   A number as a cell shows it: thousands commas, at most two decimals, and a
   real minus sign. `twoPlaces` pads to two decimals, for a column that has any.

   There are no formats to choose and no currency signs: the unit belongs in
   the column's name.
   */
  public static func fmt(_ n: Double, twoPlaces: Bool = false) -> String {
    guard n.isFinite else { return "" }
    let cents = (abs(n) * 100).rounded(.toNearestOrAwayFromZero)
    // Past the point where a Double still holds whole cents, write it plainly
    // rather than make up digits.
    guard cents < 9e15 else { return short(n) }
    let whole = (cents / 100).rounded(.down)
    let frac = Int(cents - whole * 100)
    var out = grouped(String(format: "%.0f", whole))
    if twoPlaces {
      out += "." + (frac < 10 ? "0\(frac)" : "\(frac)")
    } else if frac > 0 {
      out += "." + (frac % 10 == 0 ? "\(frac / 10)" : (frac < 10 ? "0\(frac)" : "\(frac)"))
    }
    return (n < 0 && cents > 0 ? "−" : "") + out
  }

  /// A number too long for its column even at the smallest size: 1.2M.
  public static func short(_ n: Double) -> String {
    guard n.isFinite else { return "" }
    let a = abs(n)
    let steps: [(Double, String)] = [(1e12, "T"), (1e9, "B"), (1e6, "M"), (1e3, "K")]
    let sign = n < 0 ? "−" : ""
    // Far past anything a list of amounts holds; `Int` below could not take it.
    guard a < 1e15 else { return sign + String(format: "%.1e", a) }
    for (size, mark) in steps where a >= size {
      let tenths = (a / size * 10).rounded(.toNearestOrAwayFromZero)
      let whole = Int(tenths / 10)
      let rest = Int(tenths) % 10
      return sign + (rest == 0 ? "\(whole)" : "\(whole).\(rest)") + mark
    }
    let tenths = (a * 10).rounded(.toNearestOrAwayFromZero)
    let rest = Int(tenths) % 10
    return sign + (rest == 0 ? "\(Int(tenths / 10))" : "\(Int(tenths / 10)).\(rest)")
  }

  private static func grouped(_ whole: String) -> String {
    var out = ""
    for (i, ch) in whole.reversed().enumerated() {
      if i > 0, i % 3 == 0 { out.append(",") }
      out.append(ch)
    }
    return String(out.reversed())
  }
}
