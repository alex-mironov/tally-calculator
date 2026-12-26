// SheetBars.swift — what floats at the foot of a sheet: one bar at a time,
// chosen by what the user is doing.
//
//   · typing in a cell  → the strip: what the system keyboard lacks
//   · typing a formula  → the formula bar, with chips that follow the formula
//   · cells selected    → their sum, average and count, to keep or to swap
//   · just deleted      → what went, and Undo
//
// The keyboards themselves are the system's. The strip is the only custom
// keys, and only because the number pad has no operators and no Return.
//
// Floating chrome, so system glass — like the toasts and the search field,
// and unlike the calculator's opaque dock. What sits on the glass is a wash of
// the ink rather than an opaque card (HIG "Materials": no glass on glass, and
// no holes punched in it); the one filled thing is the call to action.
import SwiftUI
import TallyKit

struct SheetBars: View {
  let model: SheetModel

  var body: some View {
    Group {
      if model.isFormula {
        FormulaBar(model: model)
      } else if model.editingPos != nil {
        KeyStrip(model: model)
      } else if model.isRange {
        StatsBar(model: model)
      } else if let notice = model.notice {
        NoticeBar(model: model, notice: notice)
      }
    }
    .padding(.horizontal, Space.s2)
    .padding(.bottom, Space.s2)
    .dynamicTypeSize(...TypeCap.chrome)
  }
}

// MARK: - The strip

/// Above the keyboard while a cell is typed in: start a formula, swap
/// keyboards, the operators the number pad lacks, and on to the next cell.
private struct KeyStrip: View {
  let model: SheetModel
  @Environment(\.theme) private var t

  var body: some View {
    let letters = model.editingPos.map(model.wantsLetters) ?? true
    let isTitle = model.editingPos?.r == 0

    HStack(spacing: Space.s2) {
      washKey("Start a formula") { model.type("=") } label: {
        Text("ƒx").font(.system(size: 17).italic())
      }
      // A title always has letters, so there is nothing to switch.
      if !isTitle {
        washKey(letters ? "Switch to the number pad" : "Switch to letters") {
          model.toggleKeyboard()
        } label: {
          Text(letters ? "123" : "ABC").font(.system(size: 15, weight: .semibold))
        }
      }
      if !letters {
        ForEach(Operator.four) { op in
          Button { model.type(op.glyph) } label: {
            Text(op.glyph)
              .font(.system(size: 22))
              .foregroundStyle(t.ink)
              .frame(minWidth: 36, minHeight: 44)
              .contentShape(.rect)
          }
          .buttonStyle(.plain)
          .accessibilityLabel(op.name)
        }
      }
      Spacer(minLength: 0)
      Button {
        if letters { model.step(dr: 0, dc: 1) } else { model.step(dr: 1, dc: 0) }
      } label: {
        Image(systemName: letters ? "arrow.right" : "return")
          .font(.system(size: 16, weight: .bold))
          .foregroundStyle(t.ctaInk)
          .frame(width: 44, height: 44)
          .background(t.cta, in: .circle)
          .contentShape(.circle)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(letters ? "Next cell" : "Next row")
    }
    .padding(Space.s1)
    .frame(height: 52)
    .glassEffect(.regular, in: .capsule)
  }

  private func washKey<L: View>(
    _ name: String, action: @escaping () -> Void, @ViewBuilder label: () -> L
  ) -> some View {
    Button(action: action) {
      label()
        .foregroundStyle(t.ink)
        .padding(.horizontal, Space.s3)
        .frame(minWidth: 44, minHeight: 44)
        .background(t.ink.opacity(0.08), in: .capsule)
        .contentShape(.capsule)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(name)
  }
}

private struct Operator: Identifiable {
  let glyph: String
  let name: String
  var id: String { glyph }

  static let four = [
    Operator(glyph: "+", name: "Plus"), Operator(glyph: "−", name: "Minus"),
    Operator(glyph: "×", name: "Times"), Operator(glyph: "÷", name: "Divided by"),
  ]
}

// MARK: - The formula bar

/**
 The formula, typed where it can be read whole: ✕ to put the cell back, the
 formula with each reference in its colour and what it comes to so far, and ✓
 to keep it. Under it, chips that follow the formula — what can start a piece,
 what can follow one, or the runs a waiting function can take in one tap.
 */
private struct FormulaBar: View {
  let model: SheetModel
  @Environment(\.theme) private var t

  var body: some View {
    let draft = model.draft
    let result = self.result

    VStack(spacing: Space.s1) {
      HStack(spacing: Space.s2) {
        Button { model.cancel() } label: {
          Image(systemName: "xmark")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(t.ink)
            .frame(width: 44, height: 44)
            .background(t.ink.opacity(0.08), in: .circle)
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Cancel")

        HStack(spacing: Space.s2) {
          CellField(
            text: draft,
            isActive: true,
            isIdle: false,
            letters: false,
            font: .monospacedDigitSystemFont(ofSize: 17, weight: .regular),
            color: UIColor(t.ink),
            caret: UIColor(t.accentInk),
            tints: tints(draft),
            onInput: { model.input($0) },
            onSubmit: { model.submit() },
            onTab: { model.step(dr: 0, dc: $0 ? -1 : 1) },
            onEscape: { model.cancel() },
            current: { model.isFormula ? model.draft : "" }
          )
          .frame(height: 44)
          .accessibilityLabel("Formula")

          if let result {
            Text(result.text)
              .font(
                result.isReason
                  ? .system(size: 13, weight: .semibold) : .system(size: 15).monospacedDigit()
              )
              .foregroundStyle(result.isKept ? t.danger : t.ink2)
              .lineLimit(1)
              .fixedSize()
              .accessibilityLabel((result.isReason ? "Why it fails: " : "Result so far: ") + result.text)
          }
        }
        .padding(.horizontal, Space.s4)
        .background(t.ink.opacity(0.08), in: .capsule)

        Button { model.commit() } label: {
          Image(systemName: "checkmark")
            .font(.system(size: 16, weight: .bold))
            .foregroundStyle(t.ctaInk)
            .frame(width: 44, height: 44)
            .background(t.cta, in: .circle)
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Keep the formula")
      }

      chipRow
    }
    .padding(Space.s2)
    .glassEffect(.regular, in: .rect(cornerRadius: 28))
  }

  // MARK: The chips

  private enum Chip: Identifiable {
    case function(String)
    case symbol(String, String)
    case run(String, String, Sheet.Rect)

    var id: String {
      switch self {
      case .function(let f): return f
      case .symbol(let g, _): return g
      case .run(let g, _, _): return g
      }
    }
  }

  private var chips: [Chip] {
    guard let at = model.editingPos else { return [] }
    let draft = model.draft
    let standing = model.standing
    let body = draft.dropFirst().trimmingCharacters(in: .whitespaces)

    if standing.isWaiting {
      // A range half written wants its last cell, not a run.
      guard !body.hasSuffix(":") else { return [] }
      var out: [Chip] = []
      if let left = model.sheet.run(from: at, dr: 0, dc: -1) {
        out.append(.run("← Left", "The numbers to the left", left))
      }
      if let above = model.sheet.run(from: at, dr: -1, dc: 0) {
        out.append(.run("↑ Above", "The numbers above", above))
      }
      return out
    }
    if standing.afterTerm {
      var out: [Chip] = [
        .symbol("+", "Plus"), .symbol("−", "Minus"), .symbol("×", "Times"),
        .symbol("÷", "Divided by"), .symbol("%", "Percent"),
      ]
      // A single cell, which ":" can stretch to a range.
      if let last = Sheet.references(in: draft).last, !last.isRange,
        last.range.upperBound == draft.trimmingCharacters(in: .whitespaces).count
      {
        out.append(.symbol(":", "To, for a range"))
      }
      out.append(.symbol(")", "Close bracket"))
      return out
    }
    return [.function("SUM"), .function("AVG"), .function("COUNT"), .symbol("(", "Open bracket")]
  }

  private var chipRow: some View {
    let chips = self.chips
    let standing = model.standing
    let wantsLast = model.draft.trimmingCharacters(in: .whitespaces).hasSuffix(":")
    let hint =
      wantsLast
      ? "Tap the last cell of the range"
      : chips.isEmpty ? "Tap a cell" : "or tap cells"
    let spread = standing.afterTerm

    return HStack(spacing: Space.s1) {
      ForEach(chips) { chip in
        switch chip {
        case .function(let f):
          chipButton(f, name: f, wide: false) { model.type(f + "(") }
        case .symbol(let g, let name):
          chipButton(g, name: name, wide: spread, glyph: true) { model.type(g) }
        case .run(let g, let name, let run):
          chipButton(g, name: name, wide: false) { model.take(run) }
        }
      }
      if standing.isWaiting {
        Text(hint)
          .tallyFont(TallyFont.text, 13)
          .foregroundStyle(t.ink2)
          .lineLimit(1)
          .frame(maxWidth: .infinity, minHeight: 44)
      } else if !spread {
        Spacer(minLength: 0)
      }
    }
    .frame(height: 44)
  }

  private func chipButton(
    _ label: String, name: String, wide: Bool, glyph: Bool = false, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Text(label)
        .font(glyph ? .system(size: 20) : .system(size: 13, weight: .semibold))
        .foregroundStyle(t.ink)
        .padding(.horizontal, glyph ? 0 : Space.s3)
        .frame(minWidth: 44, maxWidth: wide ? .infinity : nil, minHeight: 44)
        .background(t.ink.opacity(0.08), in: .rect(cornerRadius: Radius.md))
        .contentShape(.rect(cornerRadius: Radius.md))
    }
    .buttonStyle(.plain)
    .accessibilityLabel(name)
  }

  // MARK: The formula's colours and its result

  /// Each reference in its own colour, the same one its box takes on the grid.
  private func tints(_ draft: String) -> [CellField.Tint] {
    var out = [CellField.Tint(range: 0..<min(1, draft.count), color: UIColor(t.ink2))]
    for (i, ref) in Sheet.references(in: draft).enumerated() {
      out.append(CellField.Tint(range: ref.range, color: RefPalette.tone(i, dark: t.isDark).uiText))
    }
    return out
  }

  private struct Result {
    var text: String
    /// Why it fails, rather than what it comes to.
    var isReason: Bool
    /// The failure was kept, not just passed through while typing: red.
    var isKept: Bool
  }

  /// The end of the bar: what the formula comes to so far, or why it cannot
  /// be worked out. Red only for a failure that was kept.
  private var result: Result? {
    guard let at = model.editingPos else { return nil }
    let waiting = model.standing.isWaiting
    if let n = model.sheet.value(at).number {
      // SUM( alone comes to 0, which is no result yet.
      return waiting
        ? nil
        : Result(
          text: Sheet.fmt(n, twoPlaces: model.sheet.hasDecimals(at.c)), isReason: false,
          isKept: false)
    }
    guard let why = model.sheet.failure(at) else { return nil }
    if model.original == model.draft { return Result(text: why.text, isReason: true, isKept: true) }
    if !why.isSoft, !waiting { return Result(text: why.text, isReason: true, isKept: false) }
    return nil
  }
}

// MARK: - A selection's answers

/**
 Sum, average and count of whatever is selected. For a column picked by its
 total, the marked one is what sits under the column and a tap swaps it; for
 any other cells, a tap keeps that result as a formula beside them.
 */
private struct StatsBar: View {
  let model: SheetModel
  @Environment(\.theme) private var t

  private struct Item: Identifiable {
    let fn: Sheet.Total
    let value: String
    let isOn: Bool
    var id: String { fn.rawValue }
  }

  var body: some View {
    let sheet = model.sheet
    let column = model.column
    let items = self.items

    VStack(spacing: Space.s3) {
      Text(hint)
        .tallyFont(TallyFont.text, 13)
        .foregroundStyle(t.ink2)
        .multilineTextAlignment(.center)
        .lineLimit(2)

      HStack(spacing: Space.s1) {
        ForEach(items) { item in
          Button {
            if let column {
              Haptic.select.play()
              model.setTotal(item.fn, for: column)
            } else {
              Haptic.tap.play()
              model.keep(item.fn)
            }
          } label: {
            VStack(spacing: 0) {
              Text(item.fn.title.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.88)
                .foregroundStyle(t.ink2)
              Text(item.value)
                .font(.system(size: 18, weight: .semibold).monospacedDigit())
                .foregroundStyle(t.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            }
            .padding(.horizontal, Space.s2)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(item.isOn ? t.ink.opacity(0.12) : .clear, in: .capsule)
            .contentShape(.capsule)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("\(item.fn.title): \(item.value)")
          .accessibilityAddTraits(item.isOn ? [.isSelected] : [])
          // Nothing to keep where there are no numbers.
          .disabled(column == nil && sheet.stats(model.rect ?? .init(r0: 0, r1: 0, c0: 0, c1: 0)).count == 0)
        }
      }
      .padding(Space.s1)
      .frame(height: 64)
      .glassEffect(.regular, in: .capsule)
    }
    .padding(.horizontal, Space.s2)
    .padding(.bottom, Space.s2)
  }

  private var items: [Item] {
    let sheet = model.sheet
    if let c = model.column {
      let numeric = !sheet.columnNumbers(c).isEmpty
      let shown = sheet.total(of: c)
      let offered: [Sheet.Total] = numeric ? [.sum, .avg, .count, .none] : [.count, .none]
      return offered.map { fn in
        let text = sheet.totalText(of: c, as: fn)
        return Item(fn: fn, value: text.isEmpty ? "–" : text, isOn: shown == fn)
      }
    }
    guard let q = model.rect else { return [] }
    let st = sheet.stats(q)
    let none = st.count == 0
    // Padded as the grid pads them: two places if any column selected has any.
    let two = (q.c0...q.c1).contains(where: sheet.hasDecimals)
    // A third of the bar each: past a dozen characters a number is shortened
    // (1.2M) rather than cut off.
    func fit(_ n: Double) -> String {
      let full = Sheet.fmt(n, twoPlaces: two)
      return full.count > 12 ? Sheet.short(n) : full
    }
    return [
      Item(fn: .sum, value: none ? "–" : fit(st.sum), isOn: false),
      Item(fn: .avg, value: none ? "–" : fit(st.avg), isOn: false),
      Item(fn: .count, value: none ? "–" : Sheet.fmt(Double(st.count)), isOn: false),
    ]
  }

  private var hint: String {
    let sheet = model.sheet
    guard let c = model.column else {
      guard let q = model.rect, sheet.stats(q).count > 0 else { return "No numbers selected" }
      return "Tap a result to keep it \(sheet.landing(for: q).phrase)"
    }
    let header = sheet.raw(0, c)
    let under = header.isEmpty ? "the column" : header
    let shown = sheet.total(of: c)
    guard shown != .none else { return "Nothing is shown under \(under). Tap one to show it." }
    let out = sheet.failedCells(c)
    if out > 0 {
      return "\(shown.title) under \(under) leaves out \(out) cell\(out == 1 ? "" : "s") with an error."
    }
    return "\(shown.title) is shown under \(under). Tap another to show it instead."
  }
}

// MARK: - Undo

/// What was just deleted, and a few seconds to take it back.
private struct NoticeBar: View {
  let model: SheetModel
  let notice: SheetModel.Notice
  @Environment(\.theme) private var t

  var body: some View {
    HStack(spacing: Space.s3) {
      Text(notice.text)
        .tallyFont(TallyFont.text, 15)
        .foregroundStyle(t.ink)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button {
        Haptic.tap.play()
        model.undo()
      } label: {
        Text("Undo")
          .tallyFont(TallyFont.textSemi, 15)
          .foregroundStyle(t.ink)
          .padding(.horizontal, Space.s4)
          .frame(minHeight: 44)
          .background(t.ink.opacity(0.08), in: .capsule)
          .contentShape(.capsule)
      }
      .buttonStyle(.plain)
    }
    .padding(.leading, Space.s5)
    .padding(.trailing, Space.s1)
    .frame(height: 52)
    .glassEffect(.regular, in: .capsule)
    .task(id: notice.id) {
      try? await Task.sleep(for: .seconds(5))
      model.dismissNotice(notice.id)
    }
  }
}
