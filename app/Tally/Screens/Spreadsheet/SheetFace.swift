// SheetFace.swift — how a sheet is laid out and what each cell shows.
//
// Two values worked out once per pass and handed to the views, so the grid,
// its marks and the field over the cell being typed in all agree on where a
// column starts and what size the numbers are.
import SwiftUI
import TallyKit
import UIKit

/// Where the columns are.
struct SheetLayout: Equatable {
  static let rowHeight: CGFloat = 44
  /// The gap above the grid, where A B C D show while a formula is open.
  static let lettersHeight: CGFloat = 16
  /// The first column's share of the width while every column fits.
  private static let firstWeight: CGFloat = 1.35
  /// Once the sheet scrolls sideways: the pinned first column, and the least
  /// a column may be.
  private static let pinnedWidth: CGFloat = 104
  private static let minColumn: CGFloat = 72
  /// The most a column may be unless the grid is to fill the width — on a
  /// phone, where it keeps a lone column from running edge to edge.
  private static let maxColumn: CGFloat = 160

  let columns: Int
  /// The first column's width, and every other column's.
  let first: CGFloat
  let other: CGFloat
  /// The grid as it sits on screen: all of it, or a window onto it.
  let viewport: CGFloat
  /// More columns than fit: the first stays put and the rest scroll under it.
  let scrolls: Bool

  /**
   Columns share the width while each can have its 72pt beside a 104pt first
   column — four of them on a phone. Past that the first column is pinned and
   the rest scroll, at a width that puts a whole number of them in view, so no
   number is ever cut in half.

   `fills` is an iPad: the columns take all of the width however few they are,
   rather than stopping at 160pt each and leaving most of the screen empty.
   */
  init(columns n: Int, available: CGFloat, fills: Bool = false) {
    columns = n
    let rest = CGFloat(max(0, n - 1))
    if Self.pinnedWidth + Self.minColumn * rest <= available {
      let most = fills ? CGFloat.infinity : Self.maxColumn
      let unit = min(available / (Self.firstWeight + rest), most)
      first = n == 1 ? min(available, most * Self.firstWeight) : unit * Self.firstWeight
      other = unit
      viewport = first + unit * rest
      scrolls = false
    } else {
      first = Self.pinnedWidth
      let room = available - Self.pinnedWidth
      other = room / max(1, (room / Self.minColumn).rounded(.down))
      viewport = available
      scrolls = true
    }
  }

  func width(_ c: Int) -> CGFloat { c == 0 ? first : other }
  /// A column's left edge, with the first column at 0.
  func x(_ c: Int) -> CGFloat { c <= 0 ? 0 : first + CGFloat(c - 1) * other }
  /// A row's top edge, with the header at 0.
  func y(_ r: Int) -> CGFloat { CGFloat(r) * Self.rowHeight }

  /// The scrolling part: every column but the first.
  var restWidth: CGFloat { CGFloat(max(0, columns - 1)) * other }

  /// The column whose right side is the card's right edge, with `past` whole
  /// columns scrolled out of sight; nil while the scroll is between two.
  func edgeColumn(past: Int?) -> Int? {
    guard scrolls else { return columns - 1 }
    guard let past, other > 0 else { return nil }
    return Int(((viewport - first) / other).rounded()) + past
  }

  /// The column under an x measured from the grid's left edge, with the
  /// scrolling part `scrolled` along.
  func column(atX x: CGFloat, scrolled: CGFloat) -> Int {
    guard x >= first, columns > 1, other > 0 else { return 0 }
    return min(columns - 1, 1 + max(0, Int((x - first + scrolled) / other)))
  }
}

/// What every cell and every total shows.
struct SheetFace {
  enum Kind: Equatable {
    case plain, chip, error
    /// A header cell with nothing in it, which says so — also while the caret
    /// is in it, when it makes room for the caret.
    case untitled(caret: Bool)
  }

  struct Cell: Equatable {
    var text: String
    var kind: Kind
    /// A number, set in the sheet's shared number size.
    var isNumber: Bool
    /// Drawn in the secondary ink: the value under a formula being typed.
    var isQuiet: Bool
  }

  struct Foot: Equatable {
    var fn: Sheet.Total
    /// Empty where the column has no total.
    var value: String
    /// Something to tap: a faint dash stands in where there is no total.
    var canPick: Bool
    /// The total left out a formula that failed.
    var hasFailure: Bool
    var label: String
  }

  let cells: [[Cell]]
  let feet: [Foot]
  /// 16, 13 or 11: every number on the sheet drops a size together.
  let numberSize: CGFloat
  let showsFooter: Bool

  static let numberSizes: [CGFloat] = [16, 13, 11]

  init(sheet: Sheet, layout: SheetLayout, editing: Sheet.Pos?, pending: Sheet.Pos?) {
    let rows = sheet.rowCount
    let n = sheet.columnCount
    let two = (0..<n).map(sheet.hasDecimals)
    let editingFormula = editing.map(sheet.isFormula) ?? false

    // Every number on the sheet with the room it has. A formula's value sits
    // in a chip, which is narrower.
    struct Need { var text: String; var number: Double; var room: CGFloat; var weight: UIFont.Weight }
    var needs: [[Need?]] = Array(repeating: Array(repeating: nil, count: n), count: rows)
    for r in 1..<max(1, rows) {
      for c in 0..<n {
        let p = Sheet.Pos(r: r, c: c)
        guard p != editing, let v = sheet.value(p).number else { continue }
        let chip = sheet.isFormula(p)
        needs[r][c] = Need(
          text: Sheet.fmt(v, twoPlaces: two[c]), number: v,
          room: layout.width(c) - (chip ? 24 : 16), weight: chip ? .medium : .regular)
      }
    }

    var footNeeds: [Need?] = []
    var feet: [Foot] = []
    for c in 0..<n {
      let fn = sheet.total(of: c, skipping: pending)
      let text = sheet.totalText(of: c, as: fn, skipping: pending)
      let letter = Sheet.letter(c)
      let failed = !text.isEmpty && sheet.failedCells(c, skipping: editing) > 0
      feet.append(
        Foot(
          fn: fn, value: text, canPick: sheet.filled(c) > 0, hasFailure: failed,
          label: text.isEmpty
            ? "No total under column \(letter)"
            : "\(fn.title) of column \(letter): \(text)"
              + (failed ? ", leaving out a cell with an error" : "")))
      footNeeds.append(
        sheet.totalValue(of: c, as: fn, skipping: pending).map {
          Need(text: text, number: $0, room: layout.width(c) - 16, weight: .semibold)
        })
    }

    // The numbers of a sheet drop a size together, 16 to 13 to 11, until the
    // longest fits; past that, that one number is shortened.
    let all = needs.joined().compactMap { $0 } + footNeeds.compactMap { $0 }
    let size =
      Self.numberSizes.first { size in
        all.allSatisfy { Self.width($0.text, size: size, weight: $0.weight) <= $0.room }
      } ?? Self.numberSizes[Self.numberSizes.count - 1]
    numberSize = size

    func fitted(_ need: Need) -> String {
      Self.width(need.text, size: size, weight: need.weight) <= need.room
        ? need.text : Sheet.short(need.number)
    }

    cells = (0..<rows).map { r in
      (0..<n).map { c in
        let p = Sheet.Pos(r: r, c: c)
        let raw = sheet.raw(p)
        if r == 0, raw.isEmpty {
          return Cell(text: "", kind: .untitled(caret: p == editing), isNumber: false, isQuiet: false)
        }
        if p == editing {
          // The field shows what is being typed; under an open formula the
          // cell shows what it comes to so far.
          guard editingFormula, p != pending, let v = sheet.value(p).number else {
            return Cell(text: "", kind: .plain, isNumber: false, isQuiet: false)
          }
          return Cell(text: Sheet.fmt(v, twoPlaces: two[c]), kind: .plain, isNumber: true, isQuiet: true)
        }
        if let need = needs[r][c] {
          return Cell(
            text: fitted(need), kind: raw.hasPrefix("=") ? .chip : .plain, isNumber: true,
            isQuiet: false)
        }
        switch sheet.value(p) {
        case .failed: return Cell(text: "Error", kind: .error, isNumber: false, isQuiet: false)
        case .number(let v):  // only a formula in the header gets here
          return Cell(text: Sheet.fmt(v), kind: .plain, isNumber: false, isQuiet: false)
        case .text, .empty: return Cell(text: raw, kind: .plain, isNumber: false, isQuiet: false)
        }
      }
    }
    self.feet = zip(feet, footNeeds).map { foot, need in
      var foot = foot
      if let need { foot.value = fitted(need) }
      return foot
    }
    showsFooter = sheet.showTotals && (0..<n).contains { !sheet.columnNumbers($0, skipping: pending).isEmpty }
  }

  // MARK: - Measuring

  /// The width of a number as the grid sets it. Measured, not estimated: a fit
  /// has to be a fit.
  static func width(_ text: String, size: CGFloat, weight: UIFont.Weight) -> CGFloat {
    let key = "\(text)|\(size)|\(weight.rawValue)" as NSString
    if let hit = widths.object(forKey: key) { return CGFloat(hit.doubleValue) }
    let font = UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    let w = ceil((text as NSString).size(withAttributes: [.font: font]).width)
    widths.setObject(NSNumber(value: Double(w)), forKey: key)
    return w
  }

  nonisolated(unsafe) private static let widths = NSCache<NSString, NSNumber>()
}

extension Sheet.Total {
  /// As the bar and the footer write it.
  var title: String {
    switch self {
    case .sum: return "Sum"
    case .avg: return "Avg"
    case .count: return "Count"
    case .none: return "None"
    }
  }
}

/// The colours a formula's references take, in the formula and on the grid:
/// text, box line and box wash. They repeat after four.
enum RefPalette {
  struct Tone {
    let text: Color
    let line: Color
    let wash: Color
    let uiText: UIColor
  }

  static func tone(_ index: Int, dark: Bool) -> Tone {
    let set = dark ? night : day
    let (text, line, wash) = set[index % set.count]
    return Tone(
      text: Color(hex: text), line: Color(hex: line), wash: Color(hex: line).opacity(wash),
      uiText: UIColor(Color(hex: text)))
  }

  private static let day: [(String, String, Double)] = [
    ("#1a5998", "#2c71b7", 0.10), ("#9a4a00", "#d9822b", 0.12),
    ("#6b3fa0", "#8e5fd0", 0.10), ("#0f6b5c", "#1f9d8a", 0.10),
  ]
  private static let night: [(String, String, Double)] = [
    ("#add1fb", "#82b5ef", 0.16), ("#f5c08a", "#e69a4c", 0.16),
    ("#d3bdf5", "#b08ee8", 0.16), ("#9fe0d3", "#5cc4b0", 0.16),
  ]
}
