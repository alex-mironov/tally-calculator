// SheetTests.swift — Tally Sheets: values, formulas, totals, number writing
// and the edits that move rows and columns.
//
// The expectations here are the ones the design prototype was checked against
// (the "Relocation" sheet on the canvas), carried over so the Swift engine and
// the boards agree on every number they show.
import Foundation
import Testing

@testable import TallyKit

@MainActor
struct SheetTests {

  /// The canvas's sheet: Item / Jan / Feb, four rows.
  private func relocation() -> Sheet {
    Sheet(
      id: "s1",
      cells: [
        ["Item", "Jan", "Feb"],
        ["Rent", "1200", "1200"],
        ["Food", "420", "465"],
        ["Transport", "85", "110"],
        ["Phone", "30", "30"],
      ])
  }

  private func p(_ name: String) -> Sheet.Pos {
    let chars = Array(name)
    return Sheet.Pos(r: Int(String(chars[1...]))! - 1, c: Int(chars[0].asciiValue! - 65))
  }

  private func with(_ text: String, at name: String, in sheet: Sheet? = nil) -> Sheet {
    var s = sheet ?? relocation()
    s.set(text, at: p(name))
    return s
  }

  // MARK: - Values

  @Test("a cell is a number, text or nothing")
  func plainValues() {
    let s = relocation()
    #expect(s.value(p("B2")) == .number(1200))
    #expect(s.value(p("A2")) == .text("Rent"))
    #expect(s.value(p("B1")) == .text("Jan"), "the header is names")
    #expect(with("", at: "B2").value(p("B2")) == .empty)
    #expect(with("1,234.5", at: "B2").value(p("B2")) == .number(1234.5))
    #expect(with("−30", at: "B2").value(p("B2")) == .number(-30))
    #expect(with("12 apples", at: "B2").value(p("B2")) == .text("12 apples"))
    #expect(with("1e3", at: "B2").value(p("B2")) == .text("1e3"))
    #expect(with("2024", at: "B1").value(p("B1")) == .text("2024"), "a year in the header is a name")
  }

  // MARK: - Formulas

  @Test("arithmetic, cells, ranges and the three functions")
  func formulas() {
    let cases: [(String, Double)] = [
      ("=1+2×3", 7), ("=(1+2)*3", 9), ("=10÷4", 2.5), ("=−5+2", -3),
      ("=B2", 1200), ("=C3−B3", 45), ("=B2×10%", 120), ("=B2×110%", 1320),
      ("=SUM(B2:B5)", 1735), ("=sum(b2:c2)", 2400), ("=AVG(B2:B5)", 433.75),
      ("=AVERAGE(B2:B5)", 433.75), ("=COUNT(B2:C5)", 8), ("=SUM(B2,C2,5)", 2405),
      ("=B2:B5", 1735), ("=SUM(B2:B5", 1735), ("=SUM(A2:B3)", 1620), ("=COUNT(A2:A5)", 0),
      ("=SUM()", 0), ("=A2+1", 1),
    ]
    for (formula, want) in cases {
      let got = with(formula, at: "D2", in: wide()).value(p("D2"))
      #expect(got == .number(want), "\(formula)")
    }
  }

  private func wide() -> Sheet {
    var s = relocation()
    s.addColumn()
    return s
  }

  @Test("a formula that cannot be worked out says why")
  func failures() {
    let cases: [(String, Sheet.Failure)] = [
      ("=B9", .noSuchCell), ("=Z1", .noSuchCell), ("=#REF+1", .noSuchCell),
      ("=D2", .refersToItself), ("=SUM(B2:D2)", .refersToItself),
      ("=1÷0", .dividesByZero), ("=AVG(A2:A5)", .nothingToAverage),
      ("=MAX(B2:B5)", .unknownFunction), ("=B2+", .unfinished), ("=", .unfinished),
      ("=1 2", .unfinished), ("=SUM(B2:", .unfinished),
    ]
    for (formula, want) in cases {
      let s = with(formula, at: "D2", in: wide())
      #expect(s.value(p("D2")) == .failed, "\(formula)")
      #expect(s.failure(p("D2")) == want, "\(formula)")
    }
    // One failed cell fails what reads it, and says so.
    var s = with("=1÷0", at: "D2", in: wide())
    s.set("=D2+1", at: p("D3"))
    #expect(s.failure(p("D3")) == .usesFailedCell)
    // A loop of two.
    s.set("=D3", at: p("D2"))
    #expect(s.value(p("D2")) == .failed)
    #expect(s.value(p("D3")) == .failed)
    #expect(Sheet.Failure.unfinished.isSoft)
    #expect(!Sheet.Failure.dividesByZero.isSoft)
    #expect(relocation().failure(p("B2")) == nil)
  }

  @Test("where a formula stands decides what the chips offer")
  func standing() {
    #expect(Sheet.standing("=") == .init(afterTerm: false, inFunction: false, isWaiting: false))
    #expect(Sheet.standing("=SUM(") == .init(afterTerm: false, inFunction: true, isWaiting: true))
    #expect(Sheet.standing("=SUM(B2") == .init(afterTerm: true, inFunction: true, isWaiting: false))
    #expect(Sheet.standing("=SUM(B2,") == .init(afterTerm: false, inFunction: true, isWaiting: true))
    #expect(Sheet.standing("=B2:").isWaiting)
    #expect(Sheet.standing("=B2+") == .init(afterTerm: false, inFunction: false, isWaiting: false))
    #expect(Sheet.standing("=(B2+") == .init(afterTerm: false, inFunction: false, isWaiting: false))
    #expect(Sheet.standing("=SUM(B2)").afterTerm)
    #expect(!Sheet.standing("=SUM(B2)").inFunction)
    #expect(Sheet.standing("=10%").afterTerm)
  }

  @Test("Left and Above take the run of numbers beside a cell")
  func runs() {
    let s = wide()
    #expect(s.run(from: p("D2"), dr: 0, dc: -1) == Sheet.Rect(p("B2"), p("C2")))
    #expect(s.run(from: p("D2"), dr: -1, dc: 0) == nil, "never the header")
    var t = s
    t.set("5", at: p("D2"))
    t.set("7", at: p("D3"))
    #expect(t.run(from: p("D4"), dr: -1, dc: 0) == Sheet.Rect(p("D2"), p("D3")))
    #expect(s.run(from: p("B2"), dr: 0, dc: -1) == nil, "Rent is not a number")
  }

  @Test("references are found where they are written")
  func references() {
    let refs = Sheet.references(in: "=SUM(B2:C3)+d4−SUM1")
    #expect(refs.count == 2)
    #expect(refs[0].isRange && refs[0].rect == Sheet.Rect(p("B2"), p("C3")))
    #expect(refs[0].range == 5..<10)
    #expect(!refs[1].isRange && refs[1].a == p("D4"))
  }

  // MARK: - Totals

  @Test("every column with numbers totals itself")
  func totals() {
    let s = relocation()
    #expect(s.total(of: 0) == .none)
    #expect(s.total(of: 1) == .sum)
    #expect(s.totalText(of: 1, as: .sum) == "1,735")
    #expect(s.totalText(of: 2, as: .sum) == "1,805")
    #expect(s.totalText(of: 1, as: .avg) == "433.75")
    #expect(s.totalText(of: 1, as: .count) == "4")
    #expect(s.totalText(of: 0, as: .count) == "4", "text can be counted")
    #expect(s.totalText(of: 0, as: .sum) == "")
    #expect(s.totalText(of: 1, as: .none) == "")
  }

  @Test("a column keeps its own choice, and text can only be counted")
  func totalChoice() {
    var s = relocation()
    s.columns[1].total = .avg
    s.columns[0].total = .sum
    #expect(s.total(of: 1) == .avg)
    #expect(s.total(of: 0) == .none, "a sum of names is nothing")
    s.columns[0].total = .count
    #expect(s.total(of: 0) == .count)
    s.columns[1].total = Sheet.Total.none
    #expect(s.total(of: 1) == .none)
  }

  @Test("a total leaves out a cell that totals its own column, a failed cell and a waiting one")
  func totalSkips() {
    var s = relocation()
    s.addRow()
    s.set("=SUM(B2:B5)", at: p("B6"))
    #expect(s.totalText(of: 1, as: .sum) == "1,735", "not counted twice")

    var t = wide()
    t.set("5", at: p("D2"))
    t.set("=SUM(", at: p("D3"))
    #expect(t.totalText(of: 3, as: .sum) == "5")
    #expect(t.totalText(of: 3, as: .sum, skipping: p("D3")) == "5")
    t.set("", at: p("D2"))
    #expect(t.total(of: 3, skipping: p("D3")) == .none, "an empty column while waiting shows a dash, not 0")

    var u = wide()
    u.set("=1÷0", at: p("D2"))
    u.set("3", at: p("D3"))
    #expect(u.totalText(of: 3, as: .sum) == "3")
    #expect(u.failedCells(3) == 1)
    #expect(u.failedCells(3, skipping: p("D2")) == 0)
  }

  // MARK: - A selection

  @Test("a selection gives its sum, average and count")
  func stats() {
    let s = relocation()
    let st = s.stats(Sheet.Rect(p("B2"), p("C3")))
    #expect(st.count == 4)
    #expect(st.sum == 3285)
    #expect(st.avg == 821.25)
    #expect(s.stats(Sheet.Rect(p("A2"), p("A5"))).count == 0)
  }

  @Test("a kept result lands at the end of the row or under the column")
  func keeping() {
    var s = relocation()
    let across = Sheet.Rect(p("B3"), p("C3"))
    #expect(s.landing(for: across) == .init(pos: p("D3"), place: .newColumn))
    #expect(s.keep(.sum, of: across) == p("D3"))
    #expect(s.raw(p("D3")) == "=SUM(B3:C3)")
    #expect(s.value(p("D3")) == .number(885))
    #expect(s.landing(for: Sheet.Rect(p("B2"), p("C2"))) == .init(pos: p("D2"), place: .rowEnd))

    var t = relocation()
    let down = Sheet.Rect(p("B2"), p("B5"))
    #expect(t.landing(for: down) == .init(pos: p("B6"), place: .newRow))
    #expect(t.keep(.avg, of: down) == p("B6"))
    #expect(t.value(p("B6")) == .number(433.75))
    #expect(t.landing(for: Sheet.Rect(p("B2"), p("B3"))).place == .newRow, "B4 and B5 are taken")
    t.set("", at: p("B5"))
    #expect(t.landing(for: Sheet.Rect(p("B2"), p("B3"))) == .init(pos: p("B5"), place: .below))
  }

  // MARK: - Writing numbers

  @Test("numbers show at most two decimals, with commas and a real minus")
  func formatting() {
    #expect(Sheet.fmt(1200) == "1,200")
    #expect(Sheet.fmt(465.5) == "465.5")
    #expect(Sheet.fmt(465.5, twoPlaces: true) == "465.50")
    #expect(Sheet.fmt(1200, twoPlaces: true) == "1,200.00")
    #expect(Sheet.fmt(433.754) == "433.75")
    #expect(Sheet.fmt(0.05) == "0.05")
    #expect(Sheet.fmt(0.125) == "0.13")
    #expect(Sheet.fmt(-30) == "−30")
    #expect(Sheet.fmt(-0.001) == "0", "no minus on a zero")
    #expect(Sheet.fmt(1234567.89) == "1,234,567.89")
    #expect(Sheet.short(1234567.89) == "1.2M")
    #expect(Sheet.short(123456.78) == "123.5K")
    #expect(Sheet.short(-2_000_000) == "−2M")
    #expect(Sheet.short(999.44) == "999.4")
  }

  @Test("a column with any decimals shows two on all of them")
  func decimals() {
    let s = with("465.5", at: "C3")
    #expect(s.hasDecimals(2))
    #expect(!s.hasDecimals(1))
    #expect(s.totalText(of: 2, as: .sum) == "1,805.50")
    #expect(s.totalText(of: 2, as: .count) == "4")
    #expect(relocation().totalText(of: 1, as: .avg) == "433.75", "an average may have decimals of its own")
  }

  // MARK: - Editing

  /// The canvas's sheet with a Total column: B + C on every row, and a range.
  private func summed() -> Sheet {
    var s = wide()
    s.set("Total", at: p("D1"))
    for r in 2...5 { s.set("=B\(r)+C\(r)", at: p("D\(r)")) }
    s.addRow()
    s.set("=SUM(B2:B5)", at: p("B6"))
    return s
  }

  @Test("formulas follow their cells when a row is inserted")
  func insertRow() {
    var s = summed()
    s.insertRow(at: 2)  // above Food
    #expect(s.rowCount == 7)
    #expect(s.raw(p("A4")) == "Food")
    #expect(s.raw(p("D4")) == "=B4+C4")
    #expect(s.raw(p("D2")) == "=B2+C2")
    #expect(s.raw(p("B7")) == "=SUM(B2:B6)", "the range grew with the row inside it")
    #expect(s.value(p("B7")) == .number(1735))
  }

  @Test("deleting a row closes ranges up and marks what pointed at it")
  func deleteRow() {
    var s = summed()
    s.set("=B4×2", at: p("C6"))
    s.deleteRow(3)  // Transport, row 4
    #expect(s.raw(p("A4")) == "Phone")
    #expect(s.raw(p("D4")) == "=B4+C4")
    #expect(s.raw(p("B5")) == "=SUM(B2:B4)")
    #expect(s.value(p("B5")) == .number(1650))
    #expect(s.raw(p("C5")) == "=#REF×2")
    #expect(s.failure(p("C5")) == .noSuchCell)

    var one = relocation()
    one.addColumn()
    one.set("=SUM(B3:B3)", at: p("D2"))
    one.deleteRow(2)
    #expect(one.raw(p("D2")) == "=SUM(#REF)")
    #expect(one.failure(p("D2")) == .noSuchCell)
  }

  @Test("the header stays, and so does the last row")
  func rowLimits() {
    var s = Sheet.blank(id: "s")
    #expect(s.rowCount == 3 && s.columnCount == 2)
    s.deleteRow(0)
    #expect(s.rowCount == 3, "the header is not a row to delete")
    s.deleteRow(1)
    #expect(s.rowCount == 2)
    s.deleteRow(1)
    #expect(s.rowCount == 2, "one row always stays")
    s.deleteColumn(0)
    s.deleteColumn(0)
    #expect(s.columnCount == 1)
  }

  @Test("moving a row carries its references with it")
  func moveRow() {
    var s = summed()
    s.moveRow(from: 2, to: 4)  // Food from row 3 to row 5
    #expect((1...4).map { s.raw($0, 0) } == ["Rent", "Transport", "Phone", "Food"])
    #expect(s.raw(p("D5")) == "=B5+C5")
    #expect(s.raw(p("D3")) == "=B3+C3")
    #expect(s.value(p("D5")) == .number(885))
    #expect(s.raw(p("B6")) == "=SUM(B2:B5)", "reordering inside a range leaves it alone")
    #expect(s.value(p("B6")) == .number(1735), "the same numbers are still in the column")

    // Out of a range: it closes up. Into one: it grows.
    var t = summed()
    t.set("=SUM(B2:B3)", at: p("C6"))
    t.moveRow(from: 1, to: 4)  // Rent to the end of the list
    #expect(t.raw(p("C6")) == "=SUM(B2:B2)")
    t.moveRow(from: 4, to: 1)  // and back
    #expect(t.raw(p("C6")) == "=SUM(B3:B3)", "put above the range, not into it")
  }

  @Test("columns insert, delete and move the same way")
  func columns() {
    var s = summed()
    s.columns[1].total = .avg
    s.insertColumn(at: 1)
    #expect(s.columnCount == 5)
    #expect(s.raw(p("C1")) == "Jan")
    #expect(s.raw(p("E2")) == "=C2+D2")
    #expect(s.columns[2].total == .avg, "a column's choice goes with it")
    #expect(s.raw(p("C6")) == "=SUM(C2:C5)")

    s.deleteColumn(1)
    #expect(s.raw(p("D2")) == "=B2+C2")

    s.deleteColumn(2)  // Feb
    #expect(s.raw(p("C2")) == "=B2+#REF")
    #expect(s.failure(p("C2")) == .noSuchCell)

    var m = summed()
    m.moveColumn(from: 1, to: 2)  // Jan after Feb
    #expect(m.cells[0] == ["Item", "Feb", "Jan", "Total"])
    #expect(m.raw(p("D2")) == "=C2+B2")
    #expect(m.value(p("D2")) == .number(2400))
    #expect(m.raw(p("C6")) == "=SUM(C2:C5)")
  }

  // MARK: - The document

  @Test("a sheet round-trips, and a ragged one is squared up")
  func coding() throws {
    var s = summed()
    s.name = "Relocation"
    s.tags = ["Trip"]
    s.columns[2].letters = true
    let data = try JSONEncoder().encode(s)
    #expect(try JSONDecoder().decode(Sheet.self, from: data) == s)

    let ragged = #"{"id":"s9","cells":[["A","B","C"],["1"]]}"#
    let got = try JSONDecoder().decode(Sheet.self, from: Data(ragged.utf8))
    #expect(got.cells == [["A", "B", "C"], ["1", "", ""]])
    #expect(got.columns.count == 3)
    #expect(got.showTotals)
  }

  @Test("the sheet as text")
  func plainText() {
    var s = relocation()
    s.set("=B2+C2", at: p("C5"))
    #expect(s.plainText.hasPrefix("Item\tJan\tFeb\nRent\t1200\t1200\n"))
    #expect(s.plainText.hasSuffix("Phone\t30\t2400"))
  }

  // MARK: - The store

  @Test("sheets are filed, saved as they change, and thrown away when blank")
  func store() {
    let backing = MemoryStore()
    let store = TallyStore(storage: Storage(local: backing), seeded: false)
    store.load()

    let id = store.newSheet()
    #expect(store.sheets.count == 1)
    #expect(backing.values[StorageKey.sheets.rawValue] != nil)

    store.discardSheetIfBlank(id: id)
    #expect(store.sheets.isEmpty, "nothing typed, nothing filed")

    let kept = store.newSheet()
    var sh = store.sheet(id: kept)!
    sh.set("Rent", at: Sheet.Pos(r: 1, c: 0))
    store.saveSheet(sh)
    store.renameSheet(id: kept, to: "  Relocation ")
    store.setTags(["Trip"], forSheet: kept)

    // The screen's copy is older than the rename; saving it must not undo it.
    sh.set("1200", at: Sheet.Pos(r: 1, c: 1))
    store.saveSheet(sh)
    #expect(store.sheet(id: kept)?.name == "Relocation")
    #expect(store.sheet(id: kept)?.tags == ["Trip"])
    #expect(store.sheet(id: kept)?.raw(1, 1) == "1200")

    store.discardSheetIfBlank(id: kept)
    #expect(store.sheets.count == 1)

    store.renameCatalogTag("Trip", to: "Travel")
    #expect(store.sheet(id: kept)?.tags == ["Travel"])
    store.removeCatalogTag("Travel")
    #expect(store.sheet(id: kept)?.tags == [])

    // A second store reads it all back.
    let again = TallyStore(storage: Storage(local: backing), seeded: false)
    again.load()
    #expect(again.sheets == store.sheets)

    store.deleteSheet(id: kept)
    #expect(store.sheets.isEmpty)
  }

  @Test("a sheet left blank by a killed app is dropped at launch, and one saved after it vanished is filed again")
  func strays() {
    let backing = MemoryStore()
    let store = TallyStore(storage: Storage(local: backing), seeded: false)
    store.load()

    let typed = store.newSheet()
    var sh = store.sheet(id: typed)!
    sh.set("Rent", at: Sheet.Pos(r: 1, c: 0))
    store.saveSheet(sh)
    // Started, never typed in, and the app was killed with it still open.
    let blank = store.newSheet()
    #expect(store.sheets.count == 2)

    let next = TallyStore(storage: Storage(local: backing), seeded: false)
    next.load()
    #expect(next.sheets.map(\.id) == [typed])
    #expect(next.sheet(id: blank) == nil)
    #expect(next.openSheetID == nil, "home is the calculation again")

    // Deleted elsewhere while it is open here: the next edit files it again.
    next.deleteSheet(id: typed)
    sh.set("1200", at: Sheet.Pos(r: 1, c: 1))
    next.saveSheet(sh)
    #expect(next.sheet(id: typed)?.raw(1, 1) == "1200")
  }
  // MARK: - The open sheet
  //
  // Home shows one document, a calculation or a sheet, and which one is this
  // device's own business.

  private func makeStore(_ local: MemoryStore = MemoryStore(), cloud: MemoryStore? = nil)
    -> TallyStore
  {
    let store = TallyStore(storage: Storage(local: local, cloud: cloud), seeded: false)
    store.load()
    return store
  }

  /// A sheet with something in it, open.
  private func typedSheet(_ store: TallyStore, _ text: String = "Rent") -> String {
    let id = store.newSheet()
    var sh = store.sheet(id: id)!
    sh.set(text, at: Sheet.Pos(r: 1, c: 0))
    store.saveSheet(sh)
    return id
  }

  @Test("starting a sheet files the calculation, as starting a calculation does")
  func startingFiles() {
    let store = makeStore()
    store.setEntries([Entry(id: "e1", value: 4), Entry(id: "e2", value: 5)])
    let epoch = store.tabEpoch

    let id = store.newSheet()
    #expect(store.openSheetID == id)
    #expect(store.tabs.count == 1)
    #expect(store.tabs[0].entries.map(\.value) == [4, 5])
    #expect(store.activeID == nil && store.entries.isEmpty)
    #expect(store.tabEpoch != epoch)
  }

  @Test("opening a sheet over a saved calculation keeps the calculation's edits")
  func openingKeepsEdits() {
    let backing = MemoryStore()
    let store = makeStore(backing)
    let id = typedSheet(store)
    store.newTab()
    store.setEntries([Entry(id: "e1", value: 4)])
    store.saveDraft(name: "One")
    store.append(Entry(id: "e2", value: 5))

    store.openSheet(id: id)
    #expect(store.openSheetID == id)
    #expect(store.activeID == nil && store.entries.isEmpty)

    let again = makeStore(backing)
    #expect(again.tabs.map(\.name) == ["One"])
    #expect(again.tabs[0].entries.map(\.value) == [4, 5])
  }

  @Test("a calculation or another sheet takes an open sheet's place")
  func leaving() throws {
    let store = makeStore()
    store.setEntries([Entry(id: "e1", value: 4)])
    store.saveDraft(name: "One")
    let tab = try #require(store.activeID)

    let a = typedSheet(store)
    store.newTab()
    #expect(store.openSheetID == nil)
    #expect(store.sheet(id: a) != nil, "it has something in it")

    store.openSheet(id: a)
    store.openTab(id: tab)
    #expect(store.openSheetID == nil)
    #expect(store.activeID == tab)

    store.openSheet(id: a)
    let b = typedSheet(store, "Food")
    #expect(store.openSheetID == b)
    store.openSheet(id: a)
    #expect(store.openSheetID == a)
    #expect(Set(store.sheets.map(\.id)) == [a, b])

    store.importTab(name: "Shared", tags: [], entries: [Entry(id: "e1", value: 1)])
    #expect(store.openSheetID == nil, "a share link opens its calculation")
    #expect(store.entries.map(\.value) == [1])

    store.openSheet(id: "gone")
    #expect(store.openSheetID == nil)
    #expect(store.entries.count == 1, "nothing to open, so nothing is filed")
  }

  @Test("a sheet left blank is discarded; a named one is not")
  func leavingBlank() {
    let store = makeStore()
    store.newSheet()
    store.newTab()
    #expect(store.sheets.isEmpty)

    let named = store.newSheet()
    store.renameSheet(id: named, to: "Budget")
    let second = store.newSheet()
    #expect(store.sheets.map(\.id) == [second, named])
    store.openSheet(id: named)
    #expect(store.sheets.map(\.id) == [named])
  }

  @Test("what the screen still holds is saved before the sheet is left, and not after it is deleted")
  func flushing() {
    let store = makeStore()
    // Stands in for the screen: a cell being typed in, not saved yet.
    func hold(_ id: String) {
      store.flushOpenSheet = {
        #expect(store.openSheetID == id)
        var sh = store.sheet(id: id)!
        sh.set("Rent", at: Sheet.Pos(r: 1, c: 0))
        store.saveSheet(sh)
      }
    }

    let kept = store.newSheet()
    hold(kept)
    store.newTab()
    #expect(store.sheet(id: kept)?.raw(1, 0) == "Rent", "blank in the store until the flush")
    #expect(store.flushOpenSheet == nil)

    let deleted = store.newSheet()
    hold(deleted)
    store.deleteSheet(id: deleted)
    #expect(store.openSheetID == nil)
    store.newTab()
    #expect(store.sheets.map(\.id) == [kept])
  }

  @Test("deleting the open sheet leaves a new calculation; deleting another leaves it open")
  func deleting() {
    let store = makeStore()
    let a = typedSheet(store)
    let b = typedSheet(store, "Food")
    store.deleteSheet(id: a)
    #expect(store.openSheetID == b)

    store.deleteSheet(id: b)
    #expect(store.openSheetID == nil)
    #expect(store.activeID == nil && store.entries.isEmpty)
    #expect(store.tabs.isEmpty)
  }

  @Test("the open sheet survives a relaunch, and leaving it does too")
  func relaunch() {
    let backing = MemoryStore()
    let store = makeStore(backing)
    store.setEntries([Entry(id: "e1", value: 4)])
    let id = typedSheet(store)

    let second = makeStore(backing)
    second.startFresh()
    #expect(second.openSheetID == id)
    #expect(second.tabs.count == 1, "filed once")

    second.newTab()
    let third = makeStore(backing)
    third.startFresh()
    #expect(third.openSheetID == nil)
  }

  @Test("a sheet that is gone at launch falls back to the calculation")
  func staleAtLaunch() {
    let backing = MemoryStore([
      StorageKey.live.rawValue: #"{"tabName":"","tags":[],"sheetId":"s-gone"}"#
    ])
    let store = makeStore(backing)
    #expect(store.openSheetID == nil)
    #expect(makeStore(backing).openSheetID == nil)

    // What the build before this one wrote: no `sheetId` at all.
    let before = makeStore(
      MemoryStore([
        StorageKey.live.rawValue: #"{"tabName":"Trip","tags":["Food"]}"#
      ]))
    #expect(before.openSheetID == nil)
    #expect(before.tabName == "Trip")
    #expect(before.tags == ["Food"])
  }

  @Test("which sheet is open never reaches iCloud, or another device")
  func openSheetStaysOnDevice() {
    let cloud = MemoryStore()
    let local = MemoryStore()
    let a = makeStore(local, cloud: cloud)
    let b = makeStore(cloud: cloud)
    let id = typedSheet(a)

    #expect(local.values[StorageKey.live.rawValue]?.contains(id) == true)
    #expect(cloud.values[StorageKey.live.rawValue] == nil)
    // The sheet itself is shared, and that is the only place its id appears.
    let mentioning = cloud.values.filter { $0.value.contains(id) }.map(\.key)
    #expect(mentioning == [StorageKey.sheets.rawValue])

    b.apply(.sheets, cloud.values[StorageKey.sheets.rawValue])
    #expect(b.sheet(id: id) != nil)
    #expect(b.openSheetID == nil)
  }
}
