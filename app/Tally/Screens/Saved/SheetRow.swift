// SheetRow.swift — one saved sheet (Tally Sheets), in the same list as the
// saved calculations.
//
// The same row as SavedRow, gesture for gesture: tap to open, swipe left for
// Delete, swipe right for Tags, long-press for the menu. Where a calculation
// shows its total a sheet shows a grid mark — a sheet has no one number — and
// where a calculation counts its items a sheet counts its rows.
import SwiftUI
import TallyKit

struct SheetRow: View {
  let sheet: Sheet
  /// This sheet is the one open at home.
  let isOpen: Bool
  var onOpen: () -> Void
  /// Ask to delete. The screen confirms before anything is removed.
  var onDelete: () -> Void
  var onEditTags: () -> Void

  @Environment(\.theme) private var t

  /// Rows under the header.
  private var rows: Int { max(0, sheet.rowCount - 1) }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.s1) {
      HStack(alignment: .firstTextBaseline, spacing: Space.s3) {
        Text(sheet.name.isEmpty ? "New sheet" : sheet.name)
          .tallyFont(TallyFont.textMedium, 17)
          .tracking(-0.2)
          .foregroundStyle(t.ink)
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)

        Image(systemName: "tablecells")
          .font(.system(size: 16, weight: .medium))
          .foregroundStyle(t.ink2)
          .accessibilityLabel("Sheet")
      }

      HStack(spacing: Space.s2) {
        if isOpen { OpenBadge() }
        Text("\(rows) row\(rows == 1 ? "" : "s") × \(sheet.columnCount)")
          .fixedSize()
          .accessibilityLabel("\(rows) rows, \(sheet.columnCount) columns")
        Text("·").opacity(0.5)
        Text(SavedRow.relativeDate(sheet.savedAt))
      }
      .lineLimit(1)
      .tallyFont(TallyFont.text, 14)
      .foregroundStyle(t.ink2)

      if !sheet.tags.isEmpty {
        HStack(spacing: Space.s2) {
          ForEach(sheet.tags, id: \.self) { TagChip(name: $0, size: .small) }
        }
        .padding(.top, Space.s1)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.vertical, Space.s1)
    .contentShape(.rect)
    .onTapGesture(perform: onOpen)
    .listRowBackground(isOpen ? t.rowSel : t.card)
    .listRowSeparatorTint(t.line)
    // A plain button in the system red, not `role: .destructive`: see SavedRow.
    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
      Button(action: onDelete) { Label("Delete", systemImage: "trash") }
        .tint(t.danger)
    }
    .swipeActions(edge: .leading, allowsFullSwipe: false) {
      Button(action: onEditTags) { Label("Tags", systemImage: "tag") }
        .tint(t.accentSolid)
    }
    .contextMenu {
      Button { onOpen() } label: { Label("Open", systemImage: "arrow.up.forward.app") }
      Button { onEditTags() } label: { Label("Edit tags", systemImage: "tag") }
      Divider()
      Button(role: .destructive, action: onDelete) { Label("Delete", systemImage: "trash") }
    }
  }
}
