// SheetGrid.swift — the grid: cells, the totals under them, the rails that add
// a row or a column, and everything drawn over the cells.
//
// ── How it scrolls ──────────────────────────────────────────────────────────
// One vertical scroll view holds the whole sheet. Inside it the first column
// stands beside a horizontal scroll view holding the rest, so the first column
// is pinned sideways by construction: it simply is not in the thing that
// scrolls. Up and down, the header and the totals are pinned by a visual
// effect that reads the scroll view's bounds as it draws (`pinnedTop`,
// `pinnedBottom`), which keeps them exactly in step with the rows — a pin
// driven from state trails the finger by a frame.
//
// That leaves four regions — corner, header, first column, body — each a
// `GridRegion` drawing its own cells and its own share of the marks. A
// selection that crosses from one region into the next is drawn in both, each
// piece running off the shared edge, so the two read as one ring.
//
// ── What is not in the scroll views ─────────────────────────────────────────
// The field over the cell being typed in, and the selection's handles, sit in
// one overlay on the card (`GridOverlay`). They have to: the field must be one
// view for as long as the screen lives, or the keyboard would drop each time
// the caret moved to a cell in another region. The overlay follows the
// sideways scroll through `GridScroll`, which only it observes.
import SwiftUI
import TallyKit

/// What the grid's own pieces need to know about its scroll views.
@MainActor
@Observable
final class GridScroll {
  /// How far the columns after the first have scrolled.
  var x: CGFloat = 0
  /// More columns out of sight on either side.
  var moreLeft = false
  var moreRight = false
  /// How many whole columns that is; nil while it is between two. Set only
  /// when it changes, so what draws from it is not redrawn as a finger drags.
  var columnsPast: Int? = 0
  /// The stretch of the sheet between the bars, in the sheet's own space, and
  /// how tall the whole sheet is. Read only when a cell has to be brought into
  /// view — no view draws from these, so a scroll redraws nothing.
  var visible: CGRect = .zero
  var contentHeight: CGFloat = 0
}

struct SheetGrid: View {
  let model: SheetModel
  /// The width between the screen's margins.
  let available: CGFloat

  @Environment(\.theme) private var t
  @Environment(\.layoutMode) private var mode
  @State private var scroll = GridScroll()
  @State private var sideways = ScrollPosition(edge: .leading)
  @State private var vertical = ScrollPosition(edge: .top)

  private static let railWidth: CGFloat = 32
  /// Above the card, inside the scroll view.
  fileprivate static let topPadding: CGFloat = Space.s1
  private static let space = "sheet"

  var body: some View {
    let sheet = model.sheet
    let layout = SheetLayout(
      columns: sheet.columnCount,
      available: available - (sheet.canAddColumn ? Self.railWidth + Space.s2 : 0),
      fills: mode.isPad)
    let face = SheetFace(
      sheet: sheet, layout: layout, editing: model.editingPos, pending: model.pending)
    let gridHeight = SheetLayout.rowHeight * CGFloat(sheet.rowCount + (face.showsFooter ? 1 : 0))

    ScrollView(.vertical) {
      VStack(alignment: .leading, spacing: Space.s2) {
        HStack(alignment: .top, spacing: Space.s2) {
          card(layout: layout, face: face, gridHeight: gridHeight)
            .zIndex(1)
          if sheet.canAddColumn {
            rail("Add a column") { model.addColumn() }
              .frame(width: Self.railWidth, height: gridHeight)
              .padding(.top, SheetLayout.lettersHeight)
          }
        }
        // Over the rails: a handle on the card's right or bottom edge hangs
        // past it, and the part of its 44pt target that lies on a rail would
        // otherwise go to the rail, which is laid out after the card.
        .zIndex(1)
        if sheet.canAddRow {
          rail("Add a row") { model.addRow() }
            .frame(width: layout.viewport, height: Self.railWidth)
        }
      }
      .padding(.horizontal, Space.s4)
      .padding(.top, Self.topPadding)
      .padding(.bottom, Space.s4)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .scrollPosition($vertical)
    // The fields keep the keyboard until the model says otherwise; a scroll
    // must not take it from them behind the model's back.
    .scrollDismissesKeyboard(.never)
    // Fixed type, at the default size: the rows are 44pt and the numbers are
    // fitted to their columns by measuring them (SheetFace), which a text
    // size setting would undo. The bars under the grid do scale.
    .dynamicTypeSize(.large)
    .onScrollGeometryChange(for: [CGFloat].self) { geo in
      // The offset counts from under the navigation bar; the container is the
      // space left between the bars, keyboard included.
      [
        geo.contentOffset.y + geo.contentInsets.top, geo.containerSize.height,
        geo.contentSize.height,
      ]
    } action: { old, new in
      scroll.visible = CGRect(x: 0, y: new[0], width: 0, height: new[1])
      scroll.contentHeight = new[2]
      // The space changed — the keyboard came up, or the formula bar took the
      // strip's place — so the cell being typed in may no longer be in it.
      if abs(old[1] - new[1]) > 0.5, let p = model.editingPos {
        reveal(p, layout: layout, showsFooter: face.showsFooter)
      }
    }
    .onChange(of: model.editingPos) { _, p in
      guard let p else { return }
      reveal(p, layout: layout, showsFooter: face.showsFooter)
    }
  }

  // MARK: - The card

  private func card(layout: SheetLayout, face: SheetFace, gridHeight: CGFloat) -> some View {
    let sheet = model.sheet
    let height = SheetLayout.lettersHeight + gridHeight
    let marks = Marks(model: model, dark: t.isDark)

    return HStack(alignment: .top, spacing: 0) {
      GridRegionStack(
        model: model, layout: layout, face: face, marks: marks, columns: 0..<1, scroll: scroll
      )
      .frame(width: layout.first, height: height, alignment: .topLeading)
      .clipped()
      // The rule between the pinned column and what scrolls under it darkens
      // once something has.
      .overlay(alignment: .trailing) {
        if scroll.moreLeft { EdgeShade(leading: true).offset(x: 12) }
      }
      .zIndex(1)

      ScrollView(.horizontal) {
        GridRegionStack(
          model: model, layout: layout, face: face, marks: marks,
          columns: 1..<max(1, sheet.columnCount), scroll: scroll
        )
        .frame(width: layout.restWidth, height: height, alignment: .topLeading)
      }
      .scrollPosition($sideways)
      .scrollTargetBehavior(ColumnSnap(step: layout.other))
      .scrollBounceBehavior(.basedOnSize)
      .scrollIndicators(.hidden)
      .frame(width: max(0, layout.viewport - layout.first), height: height)
      .onScrollGeometryChange(for: [CGFloat].self) { geo in
        [geo.contentOffset.x, geo.contentSize.width - geo.containerSize.width]
      } action: { _, v in
        scroll.x = v[0]
        scroll.moreLeft = v[0] > 0.5
        scroll.moreRight = v[0] < v[1] - 0.5
        let past = (v[0] / max(1, layout.other)).rounded()
        let settled = abs(v[0] - past * layout.other) < 0.5 ? Int(past) : nil
        if scroll.columnsPast != settled { scroll.columnsPast = settled }
      }
      .overlay(alignment: .trailing) {
        if scroll.moreRight { EdgeShade(leading: false) }
      }
    }
    .clipShape(CardShape())
    .overlay { CardShape.outline(t.dockLine) }
    .overlay(alignment: .topLeading) {
      GridOverlay(
        model: model, layout: layout, scroll: scroll, space: Self.space,
        showsFooter: face.showsFooter)
    }
    .coordinateSpace(.named(Self.space))
  }

  /// A "+" rail, on the edge where its cells will appear.
  private func rail(_ label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: "plus")
        .font(.system(size: 16, weight: .semibold))
        .foregroundStyle(t.ink2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(t.card, in: .rect(cornerRadius: Radius.md))
        .contentShape(.rect(cornerRadius: Radius.md))
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
  }

  /// Bring the cell that just took the keyboard into view, both ways.
  private func reveal(_ p: Sheet.Pos, layout: SheetLayout, showsFooter: Bool) {
    let h = SheetLayout.rowHeight
    let seen = scroll.visible
    // Up and down: clear of the pinned header above and the pinned totals
    // below. The header's own cells are pinned, and always in view.
    if p.r > 0, seen.height > 0 {
      let rowTop = Self.topPadding + SheetLayout.lettersHeight + h * CGFloat(p.r)
      let head = h + (model.isFormula ? SheetLayout.lettersHeight : 0)
      let room = seen.height - (showsFooter ? h : 0) - Space.s2
      var top = seen.minY
      if rowTop < top + head {
        top = rowTop - head
      } else if rowTop + h > top + room {
        top = rowTop + h - room
      }
      top = max(0, min(top, max(0, scroll.contentHeight - seen.height)))
      if abs(top - seen.minY) > 0.5 {
        withAnimation(.easeOut(duration: 0.2)) { vertical.scrollTo(y: top) }
      }
    }
    // Sideways: a whole column, the way the scroll itself settles.
    guard layout.scrolls, p.c > 0 else { return }
    let left = CGFloat(p.c - 1) * layout.other
    let window = layout.viewport - layout.first
    if left < scroll.x - 0.5 {
      sideways.scrollTo(x: left)
    } else if left + layout.other > scroll.x + window + 0.5 {
      sideways.scrollTo(x: left + layout.other - window)
    }
  }
}

/// The scrolling columns settle a whole column at a time, so the first one in
/// view always starts at the pinned column's edge.
private struct ColumnSnap: ScrollTargetBehavior {
  let step: CGFloat

  func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
    guard step > 0 else { return }
    let end = max(0, context.contentSize.width - context.containerSize.width)
    target.rect.origin.x = min(end, max(0, (target.rect.origin.x / step).rounded() * step))
  }
}

/// The card's outline.
private let cardLine: CGFloat = 1

/// The grid's outline: a rounded card that starts under the strip of letters.
private struct CardShape: Shape {
  func path(in rect: CGRect) -> Path {
    let top = SheetLayout.lettersHeight
    var path = Path()
    // The strip itself is kept by the clip, unrounded, so the letters show.
    path.addRect(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: top))
    path.addRoundedRect(
      in: CGRect(x: rect.minX, y: rect.minY + top, width: rect.width, height: rect.height - top),
      cornerSize: CGSize(width: Radius.lg, height: Radius.lg))
    return path
  }

  /// Only the card is outlined; the strip above it has no edge.
  static func outline(_ color: Color) -> some View {
    GeometryReader { geo in
      RoundedRectangle(cornerRadius: Radius.lg)
        .strokeBorder(color, lineWidth: cardLine)
        .frame(height: max(0, geo.size.height - SheetLayout.lettersHeight))
        .offset(y: SheetLayout.lettersHeight)
    }
    .allowsHitTesting(false)
  }
}

/// A soft shadow on an edge with more columns past it.
private struct EdgeShade: View {
  let leading: Bool
  @Environment(\.theme) private var t

  var body: some View {
    LinearGradient(
      colors: [.black.opacity(t.isDark ? 0.5 : 0.1), .clear],
      startPoint: leading ? .leading : .trailing, endPoint: leading ? .trailing : .leading
    )
    .frame(width: 12)
    .padding(.top, SheetLayout.lettersHeight)
    .allowsHitTesting(false)
  }
}

// MARK: - Pinning

/// Where the pinned header ends and the pinned totals begin, for a given
/// stretch of the vertical scroll view — the same sums the pins themselves do.
private struct Pins: Sendable {
  let rows: Int
  let showsFooter: Bool
  /// The letters are riding above the header (a formula is open).
  let letters: Bool

  private var top: CGFloat { SheetLayout.lettersHeight }
  private var h: CGFloat { SheetLayout.rowHeight }

  func headerShift(_ visible: CGRect?) -> CGFloat {
    max(0, (visible?.minY ?? 0) + (letters ? 0 : -top))
  }

  func headerBottom(_ visible: CGRect?) -> CGFloat { top + h + headerShift(visible) }

  func footerTop(_ visible: CGRect?) -> CGFloat {
    guard let visible else { return .infinity }
    guard showsFooter else { return visible.maxY }
    let natural = top + h * CGFloat(rows)
    let limit = h * CGFloat(max(0, rows - 2))
    return natural + max(-limit, min(0, visible.maxY - (natural + h)))
  }
}

extension View {
  /// Something drawn over the card at `y0...y1` (the card's own space): moved
  /// with the header if it belongs to it, and otherwise hidden while any of
  /// it is under the pinned header or the pinned totals.
  fileprivate func overCard(y0: CGFloat, y1: CGFloat, pins: Pins, withHeader: Bool) -> some View {
    visualEffect { content, proxy in
      let visible = proxy.bounds(of: .scrollView(axis: .vertical))
      if withHeader { return content.offset(y: pins.headerShift(visible)).opacity(1) }
      let clear = y0 >= pins.headerBottom(visible) - 1 && y1 <= pins.footerTop(visible) + 1
      return content.offset(y: 0).opacity(clear ? 1 : 0)
    }
  }
}

/// How far past a pinned edge the rows are hidden: more than a screen.
private let pinCover: CGFloat = 1200

extension View {
  /// Stay at the top of what is visible in the vertical scroll view once the
  /// view's own place has scrolled above it. The scroll view's bounds are the
  /// space between the bars — under the navigation bar, above the keyboard —
  /// so the insets are already accounted for.
  func pinnedTop(inset: CGFloat, onlyWhilePinned: Bool = false) -> some View {
    visualEffect { content, proxy in
      let visible = proxy.bounds(of: .scrollView(axis: .vertical))
      let shift = (visible?.minY ?? 0) + inset
      return content.offset(y: max(0, shift)).opacity(onlyWhilePinned && shift <= 0 ? 0 : 1)
    }
  }

  /// Stay at the bottom of what is visible — above the keyboard — while the
  /// view's own place (`natural`, its top edge as offset) is still below it;
  /// never higher than `limit` allows. `height` is the pinned view's, when
  /// this is something else riding along with it.
  func pinnedBottom(
    inset: CGFloat, natural: CGFloat, limit: CGFloat, height: CGFloat? = nil,
    onlyWhilePinned: Bool = false
  ) -> some View {
    visualEffect { content, proxy in
      guard let visible = proxy.bounds(of: .scrollView(axis: .vertical)) else {
        return content.offset(y: 0).opacity(onlyWhilePinned ? 0 : 1)
      }
      let room = visible.maxY - inset - (natural + (height ?? proxy.size.height))
      return content.offset(y: max(-limit, min(0, room)))
        .opacity(onlyWhilePinned && room >= 0 ? 0 : 1)
    }
  }
}

// MARK: - A stack of regions

/**
 One side of the card: the first column, or every column after it. Three
 layers, bottom to top — the rows, the header pinned over them, the totals
 pinned under them — each a region with its own marks.
 */
private struct GridRegionStack: View {
  let model: SheetModel
  let layout: SheetLayout
  let face: SheetFace
  let marks: Marks
  let columns: Range<Int>
  let scroll: GridScroll

  @Environment(\.theme) private var t


  var body: some View {
    let sheet = model.sheet
    let rows = sheet.rowCount
    let h = SheetLayout.rowHeight
    let top = SheetLayout.lettersHeight
    let showLetters = model.isFormula

    // While a formula is open the letters ride along with the header, so a
    // reference can still be read off a long sheet: the letters on the top
    // edge, the header under them. Otherwise the header takes the edge itself.
    let headerInset: CGFloat = showLetters ? 0 : -top
    let width = columns.reduce(CGFloat(0)) { $0 + layout.width($1) }
    let footTop = top + h * CGFloat(rows)
    // The totals never climb past the first row under the header.
    let footLimit = h * CGFloat(max(0, rows - 2))
    let edgeColumn = layout.edgeColumn(past: scroll.columnsPast)

    ZStack(alignment: .topLeading) {
      // The rows.
      GridRegion(
        model: model, layout: layout, face: face, marks: marks, rows: 1..<rows, columns: columns,
        edgeColumn: edgeColumn
      )
      .offset(y: top + h)

      // Nothing shows past a pinned edge: without these, the rows that have
      // gone under the header come out again above it, under the navigation
      // bar, and the ones under the totals show through the keyboard's glass.
      Rectangle().fill(t.screen)
        .frame(width: width, height: pinCover)
        .offset(y: (showLetters ? 0 : top) - pinCover)
        .pinnedTop(inset: headerInset, onlyWhilePinned: true)
        .allowsHitTesting(false)
      if face.showsFooter {
        Rectangle().fill(t.screen)
          .frame(width: width, height: pinCover)
          .offset(y: footTop + h)
          .pinnedBottom(inset: 0, natural: footTop, limit: footLimit, height: h, onlyWhilePinned: true)
          .allowsHitTesting(false)
      }

      // A–D, in the gap above the grid, while a formula is open.
      if showLetters {
        HStack(spacing: 0) {
          ForEach(columns, id: \.self) { c in
            Text(Sheet.letter(c))
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(t.ink2)
              .frame(width: layout.width(c), height: top)
          }
        }
        .background(t.screen)
        .pinnedTop(inset: 0)
        .accessibilityHidden(true)
      }

      // The header, over the rows.
      GridRegion(
        model: model, layout: layout, face: face, marks: marks, rows: 0..<1, columns: columns,
        edgeColumn: edgeColumn
      )
      .offset(y: top)
      .pinnedTop(inset: headerInset)

      // The totals, under the last row until the sheet is taller than the
      // space above the keyboard, then on the bottom edge of that space.
      if face.showsFooter {
        HStack(spacing: 0) {
          ForEach(columns, id: \.self) { c in
            FootCell(
              foot: face.feet[c], size: face.numberSize, width: layout.width(c),
              trailing: c > 0, isLast: c == sheet.columnCount - 1
            ) { model.pickColumn(c) }
          }
        }
        .background(t.card)
        .overlay(alignment: .top) { Rectangle().fill(t.dockLine).frame(height: 1) }
        .offset(y: footTop)
        .pinnedBottom(inset: 0, natural: footTop, limit: footLimit)
      }
    }
  }
}

// MARK: - A region

/// A block of cells with the marks that fall on it.
private struct GridRegion: View {
  let model: SheetModel
  let layout: SheetLayout
  let face: SheetFace
  let marks: Marks
  let rows: Range<Int>
  let columns: Range<Int>
  /// The column whose right side is the card's own right edge just now.
  let edgeColumn: Int?

  @Environment(\.theme) private var t

  var body: some View {
    let sheet = model.sheet
    let width = columns.reduce(CGFloat(0)) { $0 + layout.width($1) }
    let height = SheetLayout.rowHeight * CGFloat(rows.count)

    VStack(spacing: 0) {
      ForEach(rows, id: \.self) { r in
        HStack(spacing: 0) {
          ForEach(columns, id: \.self) { c in
            let p = Sheet.Pos(r: r, c: c)
            CellView(
              cell: face.cells[r][c], isHeader: r == 0, trailing: c > 0,
              numberSize: face.numberSize, width: layout.width(c),
              lineRight: c < sheet.columnCount - 1,
              lineBottom: r < sheet.rowCount - 1 || face.showsFooter
            )
            .onTapGesture { model.tap(p) }
            .modifier(NameMenu(model: model, pos: p))
            .accessibilityElement()
            .accessibilityLabel(Sheet.name(p) + (face.cells[r][c].text.isEmpty ? ", empty" : ", " + face.cells[r][c].text))
            .accessibilityAddTraits(.isButton)
          }
        }
      }
    }
    // Opaque, so the pinned header hides the rows passing under it. The header
    // takes the totals' fill: the two frame the data alike, and neither reads
    // as a row of it.
    .background(rows.lowerBound == 0 ? t.card : t.screen)
    .overlay(alignment: .topLeading) {
      ZStack(alignment: .topLeading) {
        ForEach(marks.all) { mark in
          if let piece = piece(of: mark.rect) {
            MarkView(mark: mark, corners: corners(of: mark.rect))
              .frame(width: piece.width, height: piece.height)
              .offset(x: piece.minX, y: piece.minY)
          }
        }
      }
      .frame(width: width, height: height, alignment: .topLeading)
      .clipped()
      .allowsHitTesting(false)
    }
    .frame(width: width, height: height, alignment: .topLeading)
  }

  /// The last row of cells is the foot of the card, which it is not while the
  /// totals sit under it.
  private var edgeRow: Int? { face.showsFooter ? nil : model.sheet.rowCount - 1 }

  /**
   A mark's corners: small, except where one is also a corner of the card.
   There it follows the card's own, from just inside the outline, so the card's
   rounding has nothing of it to cut off.
   */
  private func corners(of q: Sheet.Rect) -> RectangleCornerRadii {
    // Off the grid: the card's 16 less the 1pt outline, so the curves share a
    // centre.
    let card = Radius.lg - cardLine
    let top = q.r0 == 0
    let bottom = q.r1 == edgeRow
    let left = q.c0 == 0
    let right = q.c1 == edgeColumn
    return RectangleCornerRadii(
      topLeading: top && left ? card : Radius.sm,
      bottomLeading: bottom && left ? card : Radius.sm,
      bottomTrailing: bottom && right ? card : Radius.sm,
      topTrailing: top && right ? card : Radius.sm)
  }

  /**
   The part of a mark that falls in this region, in the region's own space.

   Where the mark carries on into the next region the piece runs far past the
   shared edge and is clipped there, so its rounded end and its border stay out
   of sight and the two pieces meet as one ring.
   */
  private func piece(of q: Sheet.Rect) -> CGRect? {
    let r0 = max(q.r0, rows.lowerBound)
    let r1 = min(q.r1, rows.upperBound - 1)
    let c0 = max(q.c0, columns.lowerBound)
    let c1 = min(q.c1, columns.upperBound - 1)
    guard r0 <= r1, c0 <= c1 else { return nil }
    let far: CGFloat = 4000
    let x0 = layout.x(columns.lowerBound)
    let y0 = layout.y(rows.lowerBound)
    // One point out on the left and top, so a ring covers the grid lines on
    // all four sides — except on the region's own edge, where it would be cut.
    // On the card's edge it goes the other way, inside the card's outline,
    // which is drawn over the marks and would leave only half the ring showing.
    var left = layout.x(c0) - x0 - (c0 == columns.lowerBound ? 0 : 1)
    var top = layout.y(r0) - y0 - (r0 == rows.lowerBound ? 0 : 1)
    var right = layout.x(c1 + 1) - x0
    var bottom = layout.y(r1 + 1) - y0
    if q.c0 == 0 { left += cardLine }
    if q.r0 == 0 { top += cardLine }
    if q.c1 == edgeColumn { right -= cardLine }
    if q.r1 == edgeRow { bottom -= cardLine }
    if q.c0 < columns.lowerBound { left -= far }
    if q.c1 >= columns.upperBound { right += far }
    if q.r0 < rows.lowerBound { top -= far }
    if q.r1 >= rows.upperBound { bottom += far }
    return CGRect(x: left, y: top, width: right - left, height: bottom - top)
  }
}

// MARK: - Marks

/// Everything drawn over the cells: a formula's references, where a kept
/// result would land, and the selection.
private struct Marks {
  struct Mark: Identifiable {
    enum Style {
      case reference(line: Color, wash: Color)
      case landing(String)
      case selection(wash: Bool)
    }
    let id: String
    let rect: Sheet.Rect
    let style: Style
  }

  let all: [Mark]

  @MainActor
  init(model: SheetModel, dark: Bool) {
    var out: [Mark] = []
    let sheet = model.sheet

    if model.isFormula {
      let refs = Sheet.references(in: model.draft)
      for (i, ref) in refs.enumerated() {
        let q = ref.rect
        guard q.r0 >= 0, q.r1 < sheet.rowCount, q.c0 >= 0, q.c1 < sheet.columnCount else { continue }
        let tone = RefPalette.tone(i, dark: dark)
        out.append(Mark(id: "ref-\(i)", rect: q, style: .reference(line: tone.line, wash: tone.wash)))
      }
    }

    if let q = model.rect {
      if !q.isSingle, model.column == nil, !model.editing {
        let to = sheet.landing(for: q)
        if to.place == .rowEnd || to.place == .below {
          let st = sheet.stats(q)
          out.append(
            Mark(
              id: "landing", rect: Sheet.Rect(to.pos, to.pos),
              style: .landing(st.count > 0 ? Sheet.fmt(st.sum) : "")))
        }
      }
      out.append(Mark(id: "selection", rect: q, style: .selection(wash: !q.isSingle)))
    }
    all = out
  }
}

private struct MarkView: View {
  let mark: Marks.Mark
  let corners: RectangleCornerRadii
  @Environment(\.theme) private var t

  var body: some View {
    let shape = UnevenRoundedRectangle(cornerRadii: corners)
    switch mark.style {
    case .reference(let line, let wash):
      shape.fill(wash).overlay { shape.strokeBorder(line, lineWidth: 2) }
    case .landing(let text):
      shape.strokeBorder(t.ink2, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
        .overlay(alignment: .trailing) {
          Text(text)
            .font(.system(size: 16).monospacedDigit())
            .foregroundStyle(t.ink2)
            .lineLimit(1)
            .padding(.horizontal, Space.s2)
        }
    case .selection(let wash):
      shape.fill(wash ? t.cta.opacity(t.isDark ? 0.12 : 0.05) : .clear)
        .overlay { shape.strokeBorder(t.cta, lineWidth: 2) }
    }
  }
}

// MARK: - Cells

extension Theme {
  /// Fainter than the secondary ink, for what stands in where there is nothing
  /// yet: a column with no title, a column with no total.
  fileprivate var faint: Color { ink2.opacity(0.55) }
}

private struct CellView: View {
  let cell: SheetFace.Cell
  let isHeader: Bool
  let trailing: Bool
  let numberSize: CGFloat
  let width: CGFloat
  let lineRight: Bool
  let lineBottom: Bool

  @Environment(\.theme) private var t

  var body: some View {
    content
      .lineLimit(1)
      .frame(width: width, height: SheetLayout.rowHeight, alignment: trailing ? .trailing : .leading)
      .overlay(alignment: .trailing) {
        if lineRight { Rectangle().fill(t.dockLine).frame(width: 1) }
      }
      .overlay(alignment: .bottom) {
        if lineBottom { Rectangle().fill(t.dockLine).frame(height: 1) }
      }
      .contentShape(.rect)
  }

  @ViewBuilder
  private var content: some View {
    switch cell.kind {
    case .untitled(let caret):
      // Says what the row is for while it is still empty.
      Text("Title")
        .font(.system(size: 13))
        .foregroundStyle(t.faint)
        .padding(.horizontal, caret ? Space.s3 : Space.s2)
    case .plain:
      Text(cell.text)
        .font(
          isHeader
            ? .system(size: 13, weight: .semibold)
            : .system(size: cell.isNumber ? numberSize : 16).monospacedDigit()
        )
        .foregroundStyle(cell.isQuiet ? t.ink2 : t.ink)
        .truncationMode(.tail)
        .padding(.horizontal, Space.s2)
    case .chip:
      // A formula's value sits in a chip, so a worked-out number can be told
      // from a typed one at a glance.
      Text(cell.text)
        .font(.system(size: numberSize, weight: .medium).monospacedDigit())
        .foregroundStyle(t.ink)
        .padding(.horizontal, Space.s2)
        .padding(.vertical, Space.s1)
        .background(t.ink.opacity(0.08), in: .rect(cornerRadius: Radius.sm))
        .padding(.leading, Space.s1)
        .padding(.trailing, Space.s1)
    case .error:
      Text(cell.text)
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(t.danger)
        .padding(.horizontal, Space.s2)
        .padding(.vertical, Space.s1)
        .background(t.danger.opacity(0.14), in: .rect(cornerRadius: Radius.sm))
        .padding(.horizontal, Space.s1)
    }
  }
}

/// One column's total: what it is, over what it comes to.
private struct FootCell: View {
  let foot: SheetFace.Foot
  let size: CGFloat
  let width: CGFloat
  let trailing: Bool
  let isLast: Bool
  let pick: () -> Void

  @Environment(\.theme) private var t

  var body: some View {
    Button(action: pick) {
      VStack(alignment: trailing ? .trailing : .leading, spacing: 0) {
        if !foot.value.isEmpty {
          HStack(spacing: Space.s1) {
            if foot.hasFailure {
              Circle().fill(t.danger).frame(width: 8, height: 8)
            }
            Text(foot.fn.rawValue)
              .font(.system(size: 11, weight: .semibold))
              .tracking(0.66)
              .foregroundStyle(t.ink2)
          }
          Text(foot.value)
            .font(.system(size: size, weight: .semibold).monospacedDigit())
            .foregroundStyle(t.ink)
        } else if foot.canPick {
          // A column with something in it and no total keeps a faint dash, so
          // the place to tap stays visible.
          Text("–")
            .font(.system(size: 16))
            .foregroundStyle(t.faint)
        }
      }
      .lineLimit(1)
      .padding(.horizontal, Space.s2)
      .frame(width: width, height: SheetLayout.rowHeight, alignment: trailing ? .trailing : .leading)
      .overlay(alignment: .trailing) {
        if !isLast { Rectangle().fill(t.dockLine).frame(width: 1) }
      }
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .disabled(!foot.canPick)
    .accessibilityLabel(foot.label)
  }
}

// MARK: - Row and column menus

/**
 Hold a row's name or a column's name for its menu: insert, move, delete.

 Names only — the first column's cells and the header's — so the grid carries
 nothing new for this, and a number can still be held to do what the system
 does with text. The corner cell names the first column.
 */
private struct NameMenu: ViewModifier {
  let model: SheetModel
  let pos: Sheet.Pos

  func body(content: Content) -> some View {
    if pos.r == 0 {
      content.contextMenu { columnItems }
    } else if pos.c == 0 {
      content.contextMenu { rowItems }
    } else {
      content
    }
  }

  @ViewBuilder
  private var rowItems: some View {
    let r = pos.r
    let sheet = model.sheet
    Button("Insert above", systemImage: "arrow.up.to.line") { model.insertRow(at: r) }
      .disabled(!sheet.canAddRow)
    Button("Insert below", systemImage: "arrow.down.to.line") { model.insertRow(at: r + 1) }
      .disabled(!sheet.canAddRow)
    Divider()
    Button("Move up", systemImage: "arrow.up") { model.moveRow(from: r, to: r - 1) }
      .disabled(r <= 1)
    Button("Move down", systemImage: "arrow.down") { model.moveRow(from: r, to: r + 1) }
      .disabled(r >= sheet.rowCount - 1)
    Divider()
    Button("Delete row", systemImage: "trash", role: .destructive) { model.deleteRow(r) }
      .disabled(!sheet.canDeleteRow)
  }

  @ViewBuilder
  private var columnItems: some View {
    let c = pos.c
    let sheet = model.sheet
    Button("Insert left", systemImage: "arrow.left.to.line") { model.insertColumn(at: c) }
      .disabled(!sheet.canAddColumn)
    Button("Insert right", systemImage: "arrow.right.to.line") { model.insertColumn(at: c + 1) }
      .disabled(!sheet.canAddColumn)
    Divider()
    Button("Move left", systemImage: "arrow.left") { model.moveColumn(from: c, to: c - 1) }
      .disabled(c <= 0)
    Button("Move right", systemImage: "arrow.right") { model.moveColumn(from: c, to: c + 1) }
      .disabled(c >= sheet.columnCount - 1)
    Divider()
    Button("Delete column", systemImage: "trash", role: .destructive) { model.deleteColumn(c) }
      .disabled(!sheet.canDeleteColumn)
  }
}

// MARK: - Over the card

/**
 The field over the cell being typed in, the selection's two handles, and the
 row numbers a formula shows.

 One view for the screen's whole life. It follows the sideways scroll through
 `GridScroll`; up and down it is inside the vertical scroll view like the card
 it lies on, and needs nothing.
 */
private struct GridOverlay: View {
  let model: SheetModel
  let layout: SheetLayout
  let scroll: GridScroll
  let space: String
  let showsFooter: Bool

  @Environment(\.theme) private var t
  /// The corner a handle drag holds still.
  @State private var fixed: Sheet.Pos?

  var body: some View {
    let top = SheetLayout.lettersHeight
    let h = SheetLayout.rowHeight
    let at = model.editingPos
    let inCell = at != nil && !model.isFormula
    let p = at ?? Sheet.Pos(r: 0, c: 0)
    let x = screenX(p.c)
    let visible = inCell && isInView(p.c)
    let pins = Pins(rows: model.sheet.rowCount, showsFooter: showsFooter, letters: model.isFormula)

    ZStack(alignment: .topLeading) {
      if model.isFormula {
        VStack(spacing: 0) {
          ForEach(0..<model.sheet.rowCount, id: \.self) { r in
            Text("\(r + 1)")
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(t.ink2)
              .frame(width: Space.s4, height: h)
          }
        }
        .offset(x: -Space.s4, y: top)
        .accessibilityHidden(true)

        // The header keeps its number beside it where it is pinned, and the
        // numbers that have passed either pinned edge are hidden, as the
        // rows are.
        Rectangle().fill(t.screen)
          .frame(width: Space.s4, height: pinCover)
          .offset(x: -Space.s4, y: top - pinCover)
          .pinnedTop(inset: 0, onlyWhilePinned: true)
          .allowsHitTesting(false)
        Text("1")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(t.ink2)
          .frame(width: Space.s4, height: h)
          .background(t.screen)
          .offset(x: -Space.s4, y: top)
          .pinnedTop(inset: 0)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
        if showsFooter {
          let rows = model.sheet.rowCount
          Rectangle().fill(t.screen)
            .frame(width: Space.s4, height: pinCover)
            .offset(x: -Space.s4, y: top + h * CGFloat(rows))
            .pinnedBottom(
              inset: 0, natural: top + h * CGFloat(rows), limit: h * CGFloat(max(0, rows - 2)),
              height: h, onlyWhilePinned: true
            )
            .allowsHitTesting(false)
        }
      }

      CellField(
        text: inCell ? model.draft : "",
        isActive: inCell,
        isIdle: !model.editing,
        letters: inCell ? model.wantsLetters(p) : true,
        font: p.r == 0
          ? .systemFont(ofSize: 13, weight: .semibold)
          : .monospacedDigitSystemFont(ofSize: 16, weight: .regular),
        color: UIColor(t.ink),
        caret: UIColor(t.accentInk),
        alignment: p.c > 0 ? .right : .left,
        onInput: { model.input($0) },
        onSubmit: { model.submit() },
        onTab: { model.step(dr: 0, dc: $0 ? -1 : 1) },
        onEscape: { model.done() },
        current: { model.editingPos != nil && !model.isFormula ? model.draft : "" }
      )
      .frame(width: max(1, layout.width(p.c) - Space.s4), height: h)
      .offset(x: x + Space.s2, y: top + layout.y(p.r))
      // A header cell is typed in where the header is pinned, not where it
      // would be had it scrolled away; any other is hidden while its cell is
      // under the header or the totals.
      .overCard(
        y0: top + layout.y(p.r), y1: top + layout.y(p.r + 1), pins: pins, withHeader: p.r == 0
      )
      .opacity(visible ? 1 : 0)
      .allowsHitTesting(visible)
      .accessibilityLabel(inCell ? "Cell \(Sheet.name(p))" : "")
      .accessibilityHidden(!inCell)

      if let q = model.rect, !model.isFormula {
        // Centred on the ring's corners, so on the card's edges they come in
        // by the outline as the ring does (`GridRegion.piece`).
        let atRight = q.c1 == layout.edgeColumn(past: scroll.columnsPast)
        let atFoot = !showsFooter && q.r1 == model.sheet.rowCount - 1
        handle(
          opposite: q.hi, x: screenX(q.c0) + (q.c0 == 0 ? cardLine : 0),
          y: top + layout.y(q.r0) + (q.r0 == 0 ? cardLine : 0), column: q.c0, pins: pins,
          withHeader: q.r0 == 0)
        handle(
          opposite: q.lo, x: screenX(q.c1) + layout.width(q.c1) - (atRight ? cardLine : 0),
          y: top + layout.y(q.r1 + 1) - (atFoot ? cardLine : 0),
          column: q.c1, pins: pins, withHeader: q.r1 == 0)
      }
    }
  }

  /// A column's left edge as it is on screen now.
  private func screenX(_ c: Int) -> CGFloat {
    c == 0 ? 0 : layout.x(c) - scroll.x
  }

  /// Not under the pinned column and not past the card's edge.
  private func isInView(_ c: Int) -> Bool {
    guard c > 0 else { return true }
    let x = screenX(c)
    return x >= layout.first - 0.5 && x + layout.other <= layout.viewport + 0.5
  }

  /**
   One of the selection's two handles. Dragging it stretches the selection from
   the opposite corner; a tap that lands on its 44pt target goes to the cell
   under it, or to the title, total or rail it hangs over, so the handle never
   makes a neighbour harder to hit.
   */
  @ViewBuilder
  private func handle(
    opposite: Sheet.Pos, x: CGFloat, y: CGFloat, column: Int, pins: Pins, withHeader: Bool
  ) -> some View {
    if isInView(column) {
      Circle()
        .fill(t.screen)
        .overlay { Circle().strokeBorder(t.cta, lineWidth: 2) }
        .frame(width: 12, height: 12)
        .frame(width: 44, height: 44)
        .contentShape(.rect)
        .gesture(
          DragGesture(minimumDistance: 4, coordinateSpace: .named(space))
            .onChanged { drag in
              let hold = fixed ?? opposite
              fixed = hold
              model.stretch(from: hold, to: cell(at: drag.location))
            }
            .onEnded { _ in fixed = nil }
        )
        .onTapGesture(coordinateSpace: .named(space)) { tap(at: $0, pins: pins) }
        .offset(x: x - 22, y: y - 22)
        .overCard(y0: y, y1: y, pins: pins, withHeader: withHeader)
        .accessibilityHidden(true)
    }
  }

  /// A tap on a handle's target, past the dot itself.
  private func tap(at point: CGPoint, pins: Pins) {
    let rows = CGFloat(model.sheet.rowCount + (showsFooter ? 1 : 0))
    let bottom = SheetLayout.lettersHeight + SheetLayout.rowHeight * rows
    // Where the header and the totals are now, which on a scrolled sheet is
    // over other rows. `GridScroll` measures from above the card.
    let seen = scroll.visible.height > 0
      ? scroll.visible.offsetBy(dx: 0, dy: -SheetGrid.topPadding) : nil
    let headerBottom = pins.headerBottom(seen)
    let footerTop = min(pins.footerTop(seen), bottom - SheetLayout.rowHeight)
    let column = layout.column(
      atX: min(max(0, point.x), layout.viewport - 1), scrolled: scroll.x)
    // The rails start a gap's width past the card.
    if point.x >= layout.viewport + Space.s2, model.sheet.canAddColumn {
      model.addColumn()
    } else if point.y >= bottom + Space.s2, model.sheet.canAddRow {
      model.addRow()
    } else if showsFooter, point.y >= footerTop {
      model.pickColumn(column)
    } else if point.y < headerBottom {
      model.tap(Sheet.Pos(r: 0, c: column))
    } else {
      model.tap(cell(at: point))
    }
  }

  /// The cell under a point on the card.
  private func cell(at point: CGPoint) -> Sheet.Pos {
    let r = Int(((point.y - SheetLayout.lettersHeight) / SheetLayout.rowHeight).rounded(.down))
    return Sheet.Pos(
      r: min(max(0, r), model.sheet.rowCount - 1),
      c: layout.column(atX: max(0, point.x), scrolled: scroll.x))
  }
}
