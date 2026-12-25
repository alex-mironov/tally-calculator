// SheetFormula.swift — what a cell comes to.
//
// A cell holds text. Starting with "=", it is a formula: numbers, cells (B2),
// ranges (B2:C4), + − × ÷, brackets, a percent after a number, and three
// functions — SUM, AVG and COUNT. Those three are the whole list on purpose
// (the user's call, Dec 2026); AVERAGE is read as AVG because people type it.
//
// Ported from the design prototype's `value` / `formula` / `why` / `context`,
// which is where these rules were tried out. Two things are deliberately kind
// to someone mid-typing: brackets still open are closed for them, and a
// formula that is merely unfinished is "soft" — it fails, but nothing turns
// red until it is kept that way.
import Foundation

extension Sheet {

  /// What a cell comes to.
  public enum Value: Equatable, Sendable {
    case empty
    case number(Double)
    case text(String)
    /// A formula that cannot be worked out.
    case failed

    public var number: Double? {
      if case .number(let n) = self { return n }
      return nil
    }
  }

  /// Why a formula cannot be worked out.
  public enum Failure: Error, Equatable, Sendable {
    /// A cell that is not on the sheet, or one that was deleted.
    case noSuchCell
    case refersToItself
    case usesFailedCell
    case nothingToAverage
    case dividesByZero
    case unknownFunction
    case unfinished

    /// A few words, for the end of the formula bar.
    public var text: String {
      switch self {
      case .noSuchCell: return "No such cell"
      case .refersToItself: return "Refers to itself"
      case .usesFailedCell: return "Uses a failed cell"
      case .nothingToAverage: return "No numbers to average"
      case .dividesByZero: return "Divides by zero"
      case .unknownFunction: return "Unknown function"
      case .unfinished: return "Unfinished"
      }
    }

    /// Only unfinished, which is no news while typing.
    public var isSoft: Bool { self == .unknownFunction || self == .unfinished }
  }

  // MARK: - Values

  public func value(_ p: Pos) -> Value { value(p, seen: []) }

  func value(_ p: Pos, seen: Set<Pos>) -> Value {
    let v = raw(p)
    if v.isEmpty { return .empty }
    if v.hasPrefix("=") {
      if seen.contains(p) { return .failed }
      guard let out = try? evaluate(String(v.dropFirst()), seen: seen.union([p])), out.isFinite
      else { return .failed }
      return .number(out)
    }
    // The header is names, even when a name is a year.
    if p.r == 0 { return .text(v) }
    if let n = Sheet.number(v) { return .number(n) }
    return .text(v)
  }

  /**
   A typed number: digits with an optional point and sign, spaces and thousands
   commas allowed. Stricter than `Double.init`, which would also take "1e3",
   "inf" and "0x10" — none of which anyone typing a list of amounts means.

   The point is always "."; a comma is always a thousands mark. The cell field
   turns the number pad's own separator into a point as it is typed, so stored
   text reads the same in every region.
   */
  public static func number(_ text: String) -> Double? {
    var t = text.filter { !$0.isWhitespace && $0 != "," }
    guard !t.isEmpty else { return nil }
    var negative = false
    if let first = t.first, first == "-" || first == "−" || first == "+" {
      negative = first != "+"
      t.removeFirst()
    }
    var digits = 0
    var points = 0
    for ch in t {
      if ch.isASCII, ch.isNumber { digits += 1 } else if ch == "." { points += 1 } else { return nil }
    }
    guard digits > 0, points <= 1, let n = Double(t.hasSuffix(".") ? t + "0" : t), n.isFinite
    else { return nil }
    return negative ? -n : n
  }

  /// Why the formula at `p` fails; nil when it works, or is not a formula.
  public func failure(_ p: Pos) -> Failure? {
    let v = raw(p)
    guard v.hasPrefix("=") else { return nil }
    do {
      let out = try evaluate(String(v.dropFirst()), seen: [p])
      return out.isFinite ? nil : .dividesByZero
    } catch let f as Failure {
      return f
    } catch {
      return .unfinished
    }
  }

  // MARK: - Where a formula stands

  /// Where typing has got to, which decides what the chip row offers.
  public struct Standing: Equatable, Sendable {
    /// After a finished piece: a number, a cell, a closed bracket.
    public var afterTerm: Bool
    /// Inside a function's brackets.
    public var inFunction: Bool
    /// A function (or a range) still short of the cells it needs.
    public var isWaiting: Bool
  }

  public static func standing(_ formula: String) -> Standing {
    var t = Substring(formula)
    if t.hasPrefix("=") { t = t.dropFirst() }
    while let last = t.last, last.isWhitespace { t = t.dropLast() }
    var open: [Bool] = []
    var previous: Character?
    for ch in t {
      if ch == "(" { open.append(previous?.isLetter ?? false) } else if ch == ")" { _ = open.popLast() }
      previous = ch
    }
    let last = t.last
    let inFn = open.last ?? false
    let term = last.map { ($0.isASCII && $0.isNumber) || $0 == ")" || $0 == "%" } ?? false
    let wait = !term && (last == ":" || (inFn && (last == "(" || last == ",")))
    return Standing(afterTerm: term, inFunction: inFn, isWaiting: wait)
  }

  /**
   The run of numbers beside a cell (`dc` −1) or over it (`dr` −1), which one
   tap hands to a waiting function. Stops at the first cell that is not a
   number, and never takes the header.
   */
  public func run(from p: Pos, dr: Int, dc: Int) -> Rect? {
    let near = Pos(r: p.r + dr, c: p.c + dc)
    var at = near
    var far: Pos?
    while at.r >= 1, at.c >= 0, value(at).number != nil {
      far = at
      at = Pos(r: at.r + dr, c: at.c + dc)
    }
    return far.map { Rect($0, near) }
  }

  // MARK: - The parser

  private enum Token: Equatable {
    case number(Double)
    /// A letter and a row number, upper-cased: one cell.
    case cell(Pos)
    case word(String)
    case symbol(Character)
    /// What a reference to a deleted cell is rewritten to.
    case gone
  }

  /// The mark left where a formula pointed at a row or column that was deleted.
  public static let goneMark = "#REF"

  private static func tokens(_ src: String) throws -> [Token] {
    var out: [Token] = []
    let chars = Array(src)
    var i = 0
    while i < chars.count {
      let ch = chars[i]
      if ch.isWhitespace {
        i += 1
      } else if (ch.isASCII && ch.isNumber) || ch == "." {
        var j = i
        var text = ""
        var points = 0
        while j < chars.count, (chars[j].isASCII && chars[j].isNumber) || (chars[j] == "." && points == 0) {
          if chars[j] == "." { points += 1 }
          text.append(chars[j])
          j += 1
        }
        guard text != ".", let n = Double(text.hasSuffix(".") ? text + "0" : text) else {
          throw Failure.unfinished
        }
        out.append(.number(n))
        i = j
      } else if ch.isASCII, ch.isLetter {
        var j = i
        var letters = ""
        while j < chars.count, chars[j].isASCII, chars[j].isLetter {
          letters.append(chars[j])
          j += 1
        }
        var digits = ""
        while j < chars.count, chars[j].isASCII, chars[j].isNumber {
          digits.append(chars[j])
          j += 1
        }
        if digits.isEmpty {
          out.append(.word(letters.uppercased()))
        } else if letters.count == 1, let row = Int(digits), let a = letters.uppercased().unicodeScalars.first {
          out.append(.cell(Pos(r: row - 1, c: Int(a.value) - 65)))
        } else {
          // "AB12": two letters is past the 26 columns a sheet can have.
          throw Failure.noSuchCell
        }
        i = j
      } else if ch == "#" {
        guard String(chars[i...]).hasPrefix(goneMark) else { throw Failure.unfinished }
        out.append(.gone)
        i += goneMark.count
      } else if "-+*/×÷−(),:%".contains(ch) {
        out.append(.symbol(ch))
        i += 1
      } else {
        throw Failure.unfinished
      }
    }
    return out
  }

  /// Work out a formula's text (without its "="). `seen` is the cells already
  /// on the way here, so a loop is caught rather than followed.
  func evaluate(_ source: String, seen: Set<Pos>) throws -> Double {
    var src = source
    let open = src.filter { $0 == "(" }.count - src.filter { $0 == ")" }.count
    if open > 0 { src += String(repeating: ")", count: open) }

    let toks = try Sheet.tokens(src)
    var p = 0
    func peek(_ ahead: Int = 0) -> Token? { p + ahead < toks.count ? toks[p + ahead] : nil }
    func next() -> Token? {
      defer { p += 1 }
      return peek()
    }
    func isSymbol(_ t: Token?, _ chars: String) -> Bool {
      if case .symbol(let ch)? = t { return chars.contains(ch) }
      return false
    }

    func onSheet(_ q: Pos) throws -> Pos {
      guard q.r >= 0, q.r < rowCount, q.c >= 0, q.c < columnCount else { throw Failure.noSuchCell }
      return q
    }
    /// A cell's number; nil for text and for nothing, which a sum steps over.
    func number(at q: Pos) throws -> Double? {
      if seen.contains(q) { throw Failure.refersToItself }
      switch value(q, seen: seen) {
      case .failed: throw Failure.usesFailedCell
      case .number(let n): return n
      case .empty, .text: return nil
      }
    }

    func expr() throws -> Double {
      var v = try term()
      while true {
        if isSymbol(peek(), "+") {
          p += 1
          v += try term()
        } else if isSymbol(peek(), "-−") {
          p += 1
          v -= try term()
        } else {
          return v
        }
      }
    }
    func term() throws -> Double {
      var v = try factor()
      while true {
        if isSymbol(peek(), "*×") {
          p += 1
          v *= try factor()
        } else if isSymbol(peek(), "/÷") {
          p += 1
          v /= try factor()
        } else {
          return v
        }
      }
    }
    /// One argument of a function: a range, a lone cell, or anything else that
    /// comes to a number.
    func argument() throws -> [Double] {
      if case .gone? = peek() { throw Failure.noSuchCell }
      if case .cell(let a)? = peek(), isSymbol(peek(1), ":") {
        p += 2
        if case .gone? = peek() { throw Failure.noSuchCell }
        guard case .cell(let b)? = next() else { throw Failure.unfinished }
        let q = Rect(try onSheet(a), try onSheet(b))
        var out: [Double] = []
        for r in q.r0...q.r1 {
          for c in q.c0...q.c1 {
            if let n = try number(at: Pos(r: r, c: c)) { out.append(n) }
          }
        }
        return out
      }
      if case .cell(let a)? = peek(), isSymbol(peek(1), ",)") {
        p += 1
        return try number(at: onSheet(a)).map { [$0] } ?? []
      }
      return [try expr()]
    }
    func factor() throws -> Double {
      guard let t = next() else { throw Failure.unfinished }
      switch t {
      case .gone:
        throw Failure.noSuchCell
      case .symbol(let ch) where ch == "-" || ch == "−":
        return -(try factor())
      case .symbol("("):
        let v = try expr()
        guard isSymbol(next(), ")") else { throw Failure.unfinished }
        return v
      case .number(var v):
        if isSymbol(peek(), "%") {
          p += 1
          v /= 100
        }
        return v
      case .cell(let a):
        // A bare range adds up, as it does inside SUM.
        if isSymbol(peek(), ":") {
          p -= 1
          return try argument().reduce(0, +)
        }
        return try number(at: onSheet(a)) ?? 0
      case .word(let f):
        guard ["SUM", "COUNT", "AVG", "AVERAGE"].contains(f) else { throw Failure.unknownFunction }
        guard isSymbol(next(), "(") else { throw Failure.unfinished }
        var xs: [Double] = []
        if !isSymbol(peek(), ")") {
          xs += try argument()
          while isSymbol(peek(), ",") {
            p += 1
            xs += try argument()
          }
        }
        guard isSymbol(next(), ")") else { throw Failure.unfinished }
        let total = xs.reduce(0, +)
        switch f {
        case "SUM": return total
        case "COUNT": return Double(xs.count)
        default:
          guard !xs.isEmpty else { throw Failure.nothingToAverage }
          return total / Double(xs.count)
        }
      case .symbol:
        throw Failure.unfinished
      }
    }

    let out = try expr()
    guard p >= toks.count else { throw Failure.unfinished }
    return out
  }

  // MARK: - References, as written

  /// One reference in a formula's text: where it sits, and the cells it means.
  public struct Reference: Equatable, Sendable {
    public var range: Range<Int>
    public var a: Pos
    /// The far corner; the same cell as `a` for a lone reference.
    public var b: Pos
    public var isRange: Bool
    public var rect: Rect { Rect(a, b) }
  }

  /**
   Every reference in a formula, in order, with its place in the text as
   character offsets. What the formula bar colours, what the grid boxes, and
   what an insert or a delete has to rewrite.

   A letter that follows another letter is part of a word (the M of SUM), and
   is never the start of a reference.
   */
  public static func references(in text: String) -> [Reference] {
    let chars = Array(text)
    var out: [Reference] = []
    var i = 0

    func cell(at start: Int) -> (Pos, Int)? {
      guard start < chars.count, chars[start].isASCII, chars[start].isLetter else { return nil }
      if start > 0, chars[start - 1].isASCII, chars[start - 1].isLetter { return nil }
      var j = start + 1
      var digits = ""
      while j < chars.count, chars[j].isASCII, chars[j].isNumber {
        digits.append(chars[j])
        j += 1
      }
      guard let row = Int(digits), let a = String(chars[start]).uppercased().unicodeScalars.first
      else { return nil }
      return (Pos(r: row - 1, c: Int(a.value) - 65), j)
    }

    while i < chars.count {
      guard let (a, end) = cell(at: i) else {
        i += 1
        continue
      }
      if end < chars.count, chars[end] == ":", let (b, end2) = cell(at: end + 1) {
        out.append(Reference(range: i..<end2, a: a, b: b, isRange: true))
        i = end2
      } else {
        out.append(Reference(range: i..<end, a: a, b: a, isRange: false))
        i = end
      }
    }
    return out
  }
}
