// CellField.swift — the one piece of UIKit on a sheet: the text field a cell
// is typed in, and its twin in the formula bar.
//
// SwiftUI's TextField cannot do three things a grid needs. It cannot hand the
// keyboard from one field to another that has only just appeared without the
// keyboard dropping in between; it cannot swap the number pad for letters
// while it has the keyboard; and it cannot colour part of its own text. A
// UITextField does all three, so this wraps one and nothing more.
//
// Who has the keyboard is decided by the model, not by taps: a field takes it
// when `isActive` turns true, and gives it up only when nothing on the sheet
// wants it (`isIdle`). It never resigns in favour of its twin — the twin
// taking over is what moves the keyboard, with no gap for it to fall into.
import SwiftUI
import UIKit

struct CellField: UIViewRepresentable {
  var text: String
  /// This field should have the keyboard.
  var isActive: Bool
  /// Nothing on the sheet should have the keyboard.
  var isIdle: Bool
  /// Letters rather than the number pad.
  var letters: Bool
  var font: UIFont
  var color: UIColor
  var caret: UIColor
  var alignment: NSTextAlignment = .natural
  /// Runs of the text to draw in another colour: a formula's references.
  var tints: [Tint] = []

  var onInput: (String) -> Void
  /// The keyboard's Return, or ↩ on a hardware one.
  var onSubmit: () -> Void
  /// Tab on a hardware keyboard; true with Shift held.
  var onTab: (Bool) -> Void = { _ in }
  var onEscape: () -> Void = {}
  /// What the field should hold right now, read straight after Return or Tab
  /// has moved the caret (see `Coordinator.resync`).
  var current: (() -> String)?

  struct Tint: Equatable {
    var range: Range<Int>
    var color: UIColor
  }

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeUIView(context: Context) -> KeyField {
    let tf = KeyField()
    tf.delegate = context.coordinator
    tf.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
    tf.borderStyle = .none
    tf.backgroundColor = .clear
    tf.adjustsFontSizeToFitWidth = false
    // No autocorrect and no suggestions bar: a cell is a name or a number, not
    // prose — and without the bar the letter keyboard is exactly as tall as
    // the number pad, so swapping ABC and 123 never moves the sheet.
    tf.autocorrectionType = .no
    tf.spellCheckingType = .no
    tf.inlinePredictionType = .no
    tf.smartQuotesType = .no
    tf.smartDashesType = .no
    tf.smartInsertDeleteType = .no
    tf.autocapitalizationType = .sentences
    tf.inputAssistantItem.leadingBarButtonGroups = []
    tf.inputAssistantItem.trailingBarButtonGroups = []
    // The frame SwiftUI gives it is the cell's; it must not push back.
    tf.setContentHuggingPriority(.defaultLow, for: .horizontal)
    tf.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return tf
  }

  func updateUIView(_ tf: KeyField, context: Context) {
    context.coordinator.parent = self
    tf.onTab = { [weak tf, coordinator = context.coordinator] back in
      onTab(back)
      if let tf { coordinator.resync(tf) }
    }
    tf.onEscape = onEscape
    // Only when they change: setting a text field's colour repaints all of its
    // text plain, which would undo a formula's colours on every keystroke.
    if tf.font != font { tf.font = font }
    if tf.textColor != color { tf.textColor = color }
    if tf.tintColor != caret { tf.tintColor = caret }
    if tf.textAlignment != alignment { tf.textAlignment = alignment }

    let type: UIKeyboardType = letters ? .default : .decimalPad
    if tf.keyboardType != type {
      tf.keyboardType = type
      tf.returnKeyType = .next
      // Without this a field that already has the keyboard keeps the old one.
      if tf.isFirstResponder { tf.reloadInputViews() }
    }

    // Text set from outside — a chip, a tapped cell, Cancel — goes in with the
    // caret after it. Text the user just typed is already there.
    if tf.text != text, tf.markedTextRange == nil {
      tf.attributedText = attributed()
      let end = tf.endOfDocument
      tf.selectedTextRange = tf.textRange(from: end, to: end)
    } else if !tints.isEmpty || context.coordinator.painted, tf.markedTextRange == nil {
      // Same text, but its colours may have moved on.
      let next = attributed()
      if tf.attributedText != next {
        let selection = tf.selectedTextRange
        tf.attributedText = next
        tf.selectedTextRange = selection
      }
    }
    context.coordinator.painted = !tints.isEmpty

    if isActive, !tf.isFirstResponder {
      // After this pass: a field cannot take the keyboard before it is in a
      // window, and on its first update it is not.
      DispatchQueue.main.async { [weak tf] in
        guard let tf, tf.window != nil, !tf.isFirstResponder else { return }
        tf.becomeFirstResponder()
      }
    } else if isIdle, tf.isFirstResponder {
      DispatchQueue.main.async { [weak tf] in tf?.resignFirstResponder() }
    }
  }

  private func attributed() -> NSAttributedString {
    let out = NSMutableAttributedString(
      string: text, attributes: [.font: font, .foregroundColor: color])
    let ns = text as NSString
    for tint in tints {
      // Offsets are in characters; NSAttributedString counts UTF-16.
      let chars = Array(text)
      guard tint.range.upperBound <= chars.count else { continue }
      let lo = (String(chars[..<tint.range.lowerBound]) as NSString).length
      let len = (String(chars[tint.range]) as NSString).length
      guard lo + len <= ns.length else { continue }
      out.addAttribute(.foregroundColor, value: tint.color, range: NSRange(location: lo, length: len))
    }
    return out
  }

  @MainActor
  final class Coordinator: NSObject, UITextFieldDelegate {
    var parent: CellField
    /// The field holds coloured text, which has to be repainted plain when
    /// the colours go.
    var painted = false

    init(_ parent: CellField) { self.parent = parent }

    @objc func changed(_ tf: UITextField) {
      parent.onInput(tf.text ?? "")
    }

    func textFieldShouldReturn(_ tf: UITextField) -> Bool {
      parent.onSubmit()
      resync(tf)
      return false
    }

    /**
     Return and Tab move the caret to another cell, and the field should hold
     that cell's text before the next key lands — not a frame later, when
     SwiftUI gets round to it. Otherwise keys typed quickly after Return are
     added to the text of the cell just left, and all of it goes into the new
     one.
     */
    func resync(_ tf: UITextField) {
      guard let now = parent.current?(), tf.text != now, tf.markedTextRange == nil else { return }
      tf.text = now
    }

    /**
     The number pad types the region's decimal mark, which in much of the world
     is a comma. A stored number always uses a point (Sheet.number), so a comma
     from the pad goes in as one — otherwise "1,5" would read as fifteen.
     */
    func textField(
      _ tf: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String
    ) -> Bool {
      guard !parent.letters, string == ",", Locale.current.decimalSeparator == ",",
        let start = tf.position(from: tf.beginningOfDocument, offset: range.location),
        let end = tf.position(from: start, offset: range.length),
        let target = tf.textRange(from: start, to: end)
      else { return true }
      tf.replace(target, withText: ".")
      parent.onInput(tf.text ?? "")
      return false
    }
  }
}

/// A text field that hears Tab and Escape from a hardware keyboard.
final class KeyField: UITextField {
  var onTab: (Bool) -> Void = { _ in }
  var onEscape: () -> Void = {}

  override var keyCommands: [UIKeyCommand]? {
    let tab = UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(tabKey))
    let back = UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(shiftTabKey))
    let esc = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escKey))
    // Ahead of the system's own use of Tab, which would move focus away.
    for c in [tab, back, esc] { c.wantsPriorityOverSystemBehavior = true }
    return [tab, back, esc]
  }

  @objc private func tabKey() { onTab(false) }
  @objc private func shiftTabKey() { onTab(true) }
  @objc private func escKey() { onEscape() }
}
