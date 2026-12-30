#if TASKS || JOURNAL || NOTES
import SwiftUI
#if os(macOS)
import AppKit

struct TaskTitleField: NSViewRepresentable {
  @Binding var text: String
  @Binding var editing: Bool
  let size: CGFloat
  let completed: Bool
  var placeholder = String(localized: "Task title")
  var accessibilityTitle = String(localized: "Task title")
  var bold = false
  var multiline = false
  var submit: (() -> Void)?

  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeNSView(context: Context) -> NSTextField {
    let field = NSTextField(wrappingLabelWithString: "")
    field.isEditable = true
    field.isSelectable = true
    field.focusRingType = .none
    field.maximumNumberOfLines = 0
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    field.delegate = context.coordinator
    return field
  }

  func updateNSView(_ field: NSTextField, context: Context) {
    context.coordinator.parent = self
    field.isEnabled = context.environment.isEnabled
    field.placeholderString = placeholder
    field.setAccessibilityLabel(accessibilityTitle)
    let font = NSFont.systemFont(ofSize: size, weight: bold ? .bold : multiline ? .regular : .semibold)
    if field.currentEditor() == nil {
      let color: NSColor = completed ? .secondaryLabelColor : .labelColor
      if field.font != font { field.font = font }
      if field.textColor != color { field.textColor = color }
      var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
      if completed { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
      let title = NSAttributedString(string: text, attributes: attributes)
      if !field.attributedStringValue.isEqual(to: title) { field.attributedStringValue = title }
      if editing {
        DispatchQueue.main.async { [weak field] in
          if let field, field.isEnabled, context.coordinator.parent.editing { field.window?.makeFirstResponder(field) }
        }
      }
    }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView field: NSTextField, context: Context) -> CGSize? {
    guard let width = proposal.width, width > 0, let cell = field.cell else { return nil }
    let height = cell.cellSize(forBounds: CGRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height
    return CGSize(width: width, height: max(ceil(size * 1.2), ceil(height)))
  }

  final class Coordinator: NSObject, NSTextFieldDelegate {
    var parent: TaskTitleField
    init(_ parent: TaskTitleField) { self.parent = parent }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
      guard selector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() else { return false }
      if parent.multiline {
        textView.insertNewlineIgnoringFieldEditor(nil)
        return true
      }
      guard let submit = parent.submit else { return false }
      parent.text = textView.string
      submit()
      return true
    }
    func controlTextDidBeginEditing(_ note: Notification) { parent.editing = true }
    func controlTextDidChange(_ note: Notification) {
      guard let field = note.object as? NSTextField, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
      parent.text = field.stringValue
    }
    func controlTextDidEndEditing(_ note: Notification) { parent.editing = false }
  }
}
#else
import UIKit

struct TaskTitleField: UIViewRepresentable {
  @Binding var text: String
  @Binding var editing: Bool

  func makeCoordinator() -> Coordinator { Coordinator(self) }
  var placeholder = String(localized: "Task")
  var accessibilityTitle = String(localized: "Task")
  var style: UIFont.TextStyle = .title2
  var bold = true
  var maxLines: Int?

  func makeUIView(context: Context) -> UITextView {
    let field = UITextView()
    field.isScrollEnabled = maxLines != nil
    field.backgroundColor = .clear
    field.textContainerInset = .zero
    field.textContainer.lineFragmentPadding = 0
    field.adjustsFontForContentSizeCategory = true
    field.font = UIFont.preferredFont(forTextStyle: .title2)
    field.delegate = context.coordinator
    let hint = context.coordinator.hint
    hint.textColor = .placeholderText
    hint.isAccessibilityElement = false
    hint.translatesAutoresizingMaskIntoConstraints = false
    field.addSubview(hint)
    hint.trailingAnchor.constraint(lessThanOrEqualTo: field.frameLayoutGuide.trailingAnchor).isActive = true
    hint.leadingAnchor.constraint(equalTo: field.frameLayoutGuide.leadingAnchor).isActive = true
    hint.topAnchor.constraint(equalTo: field.frameLayoutGuide.topAnchor).isActive = true
    return field
  }

  func updateUIView(_ field: UITextView, context: Context) {
    context.coordinator.parent = self
    field.isEditable = context.environment.isEnabled
    field.accessibilityLabel = accessibilityTitle
    context.coordinator.hint.text = placeholder
    let font = UIFont.preferredFont(forTextStyle: style, compatibleWith: field.traitCollection)
    if field.markedTextRange == nil {
      let displayFont = bold ? UIFont.boldSystemFont(ofSize: font.pointSize) : font
      if field.font != displayFont { field.font = displayFont }
      if field.text != text { field.text = text }
    }
    context.coordinator.hint.font = field.font
    context.coordinator.hint.isHidden = !field.text.isEmpty
  }

  func sizeThatFits(_ proposal: ProposedViewSize, uiView field: UITextView, context: Context) -> CGSize? {
    guard let width = proposal.width, width > 0 else { return nil }
    let height = ceil(field.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    let limit = maxLines.map { ceil(CGFloat($0) * (field.font?.lineHeight ?? 20)) } ?? height
    return CGSize(width: width, height: min(height, limit))
  }

  final class Coordinator: NSObject, UITextViewDelegate {
    var parent: TaskTitleField
    let hint = UILabel()
    init(_ parent: TaskTitleField) { self.parent = parent }
    func textViewDidBeginEditing(_ field: UITextView) { parent.editing = true }
    func textViewDidChange(_ field: UITextView) {
      hint.isHidden = !field.text.isEmpty
      if field.markedTextRange == nil { parent.text = field.text }
    }
    func textViewDidEndEditing(_ field: UITextView) { parent.editing = false }
  }
}
#endif
#endif


#if JOURNAL
struct EntryTitleField: View {
  @ObservedObject var w: Diary
  let row: Entry
  @SwiftUI.State private var editing = false

  var body: some View {
    let label = String(localized: "Entry title")
    let placeholder = row.date.formatted(date: .long, time: .omitted)
    let text = Binding<String>(get: { w.item(row.id)?.title ?? "" }, set: { value in
      guard let current = w.item(row.id), !current.trashed else { return }
      let trimmed = value.trimmingCharacters(in: .newlines)
      let title = trimmed.isEmpty ? nil : trimmed
      if current.title != title { w.binding(current, \.title).wrappedValue = title }
    })
    #if os(macOS)
    TaskTitleField(text: text, editing: $editing, size: 28, completed: false,
      placeholder: placeholder, accessibilityTitle: label, bold: true)
    #else
    TaskTitleField(text: text, editing: $editing, placeholder: placeholder,
      accessibilityTitle: label, style: .title1)
    #endif
  }
}
#endif
