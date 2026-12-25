// Sheet.swift — Tally Sheets: a small spreadsheet, as data.
//
// An experiment (Dec 2026). A sheet is a rectangle of raw cell text, header row
// first, and everything shown is worked out from that text on read: a cell's
// value, a column's total, why a formula fails. Nothing derived is stored, so
// there is nothing to keep in step and nothing to migrate when a rule changes.
//
// References are A1-style, and the header is row 1: the first body row is row
// 2, as in every spreadsheet the user has met. Columns are a single letter, so
// a sheet is at most 26 wide (`Sheet.maxColumns`).
//
// The formula engine is SheetFormula.swift; inserting, deleting and moving rows
// and columns, with the references that have to follow, is SheetEditing.swift.
import Foundation

public struct Sheet: Identifiable, Equatable, Codable, Sendable {
  public var id: String
  public var name: String
  public var tags: [String]
  /// Raw cell text, row by row, header first. Always rectangular, and never
  /// smaller than one column by a header and one row.
  public var cells: [[String]]
  /// One per column: what sits under it and which keyboard it brings up.
  public var columns: [Column]
  /// The footer of column totals. The sheet's menu can hide it.
  public var showTotals: Bool
  /// Milliseconds since the epoch, as `Tab.savedAt`.
  public var savedAt: Int

  public static let maxColumns = 26
  public static let maxRows = 500

  /// What sits under a column.
  public enum Total: String, Codable, Sendable, CaseIterable {
    case sum = "SUM"
    case avg = "AVG"
    case count = "COUNT"
    case none = "NONE"
  }

  public struct Column: Equatable, Codable, Sendable {
    /// The user's choice. Nil is the default: the sum for a column with
    /// numbers, nothing for one without.
    public var total: Total?
    /// The keyboard the column was last switched to. Nil is the default:
    /// numbers under the header of every column but the first.
    public var letters: Bool?

    public init(total: Total? = nil, letters: Bool? = nil) {
      self.total = total
      self.letters = letters
    }
  }

  /// A cell's place. `r` 0 is the header.
  public struct Pos: Hashable, Sendable {
    public var r: Int
    public var c: Int
    public init(r: Int, c: Int) {
      self.r = r
      self.c = c
    }
  }

  /// A block of cells, corners included.
  public struct Rect: Hashable, Sendable {
    public var r0: Int
    public var r1: Int
    public var c0: Int
    public var c1: Int

    public init(_ a: Pos, _ b: Pos) {
      r0 = min(a.r, b.r)
      r1 = max(a.r, b.r)
      c0 = min(a.c, b.c)
      c1 = max(a.c, b.c)
    }

    public init(r0: Int, r1: Int, c0: Int, c1: Int) {
      self.r0 = r0
      self.r1 = r1
      self.c0 = c0
      self.c1 = c1
    }

    public var isSingle: Bool { r0 == r1 && c0 == c1 }
    public var lo: Pos { Pos(r: r0, c: c0) }
    public var hi: Pos { Pos(r: r1, c: c1) }
    public func contains(_ p: Pos) -> Bool { p.r >= r0 && p.r <= r1 && p.c >= c0 && p.c <= c1 }
  }

  public init(
    id: String, name: String = "", tags: [String] = [], cells: [[String]],
    columns: [Column]? = nil, showTotals: Bool = true, savedAt: Int = 0
  ) {
    self.id = id
    self.name = name
    self.tags = tags
    self.cells = cells
    self.columns = columns ?? []
    self.showTotals = showTotals
    self.savedAt = savedAt
    normalise()
  }

  /// The grid a new sheet opens on: two columns, a header and two rows.
  public static func blank(id: String, savedAt: Int = 0) -> Sheet {
    Sheet(id: id, cells: Array(repeating: ["", ""], count: 3), savedAt: savedAt)
  }

  enum CodingKeys: String, CodingKey { case id, name, tags, cells, columns, showTotals, savedAt }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
    tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
    cells = try c.decodeIfPresent([[String]].self, forKey: .cells) ?? []
    columns = try c.decodeIfPresent([Column].self, forKey: .columns) ?? []
    showTotals = try c.decodeIfPresent(Bool.self, forKey: .showTotals) ?? true
    savedAt = try c.decodeIfPresent(Int.self, forKey: .savedAt) ?? 0
    normalise()
  }

  /// Make the grid rectangular and `columns` as long as it is wide. A document
  /// that was hand-edited or half-synced should still open.
  mutating func normalise() {
    let width = min(Sheet.maxColumns, max(1, cells.map(\.count).max() ?? 0))
    if cells.count > Sheet.maxRows { cells = Array(cells.prefix(Sheet.maxRows)) }
    while cells.count < 2 { cells.append([]) }
    cells = cells.map { row in
      row.count >= width ? Array(row.prefix(width)) : row + Array(repeating: "", count: width - row.count)
    }
    if columns.count > width { columns = Array(columns.prefix(width)) }
    while columns.count < width { columns.append(Column()) }
  }

  // MARK: - Reading

  public var rowCount: Int { cells.count }
  public var columnCount: Int { cells.first?.count ?? 0 }

  /// A cell's raw text; empty outside the grid.
  public func raw(_ p: Pos) -> String {
    guard p.r >= 0, p.r < cells.count, p.c >= 0, p.c < cells[p.r].count else { return "" }
    return cells[p.r][p.c]
  }

  public func raw(_ r: Int, _ c: Int) -> String { raw(Pos(r: r, c: c)) }

  public func isFormula(_ p: Pos) -> Bool { raw(p).hasPrefix("=") }

  /// Nothing typed anywhere, which is what lets a new sheet be thrown away.
  public var isBlank: Bool {
    cells.allSatisfy { $0.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } }
  }

  /// Started and left: nothing typed, no name, no tags. Not worth keeping.
  public var isAbandoned: Bool { isBlank && name.isEmpty && tags.isEmpty }

  /// "A1" for the top-left cell.
  public static func name(_ p: Pos) -> String { "\(letter(p.c))\(p.r + 1)" }

  public static func letter(_ c: Int) -> String {
    guard c >= 0, c < maxColumns else { return "?" }
    return String(UnicodeScalar(UInt8(65 + c)))
  }

  /// "B2" for one cell, "B2:C4" for a block.
  public static func name(_ q: Rect) -> String {
    q.isSingle ? name(q.lo) : name(q.lo) + ":" + name(q.hi)
  }

  // MARK: - Writing

  public mutating func set(_ text: String, at p: Pos) {
    guard p.r >= 0, p.r < cells.count, p.c >= 0, p.c < cells[p.r].count else { return }
    cells[p.r][p.c] = text
  }

  public var canAddRow: Bool { rowCount < Sheet.maxRows }
  public var canAddColumn: Bool { columnCount < Sheet.maxColumns }

  public mutating func addRow() {
    guard canAddRow else { return }
    cells.append(Array(repeating: "", count: columnCount))
  }

  public mutating func addColumn() {
    guard canAddColumn else { return }
    cells = cells.map { $0 + [""] }
    columns.append(Column())
  }

  /// The sheet as tab-separated text, with every formula worked out: what a
  /// paste into another spreadsheet, or a message, wants.
  public var plainText: String {
    (0..<rowCount).map { r in
      (0..<columnCount).map { c -> String in
        switch value(Pos(r: r, c: c)) {
        case .empty: return ""
        case .text(let s): return s
        case .number(let n): return Sheet.fmt(n).replacingOccurrences(of: ",", with: "")
        case .failed: return "Error"
        }
      }.joined(separator: "\t")
    }.joined(separator: "\n")
  }
}
