#if TASKS || JOURNAL || NOTES
import SwiftUI
#if os(macOS)
import AppKit
typealias TitleCompletionHostView = NSView
#else
import UIKit
typealias TitleCompletionHostView = UIView
#endif

enum TitleCompletionKey {
  case up, down, enter, tab, escape
}

/// Lightweight native completion hook shared by `TaskTitleField` and composer title inputs
/// without coupling `TaskTitleField` to task-domain types.
@MainActor protocol TaskTitleCompletionDelegate: AnyObject {
  func titleFieldDidChange(
    text: String,
    selection: NSRange,
    isComposing: Bool,
    anchorRect: CGRect,
    in hostView: TitleCompletionHostView,
    replace: @escaping (NSRange, String) -> Void
  )
  func titleFieldSelectionDidChange(text: String, selection: NSRange, isComposing: Bool)
  func titleFieldHandleKey(_ key: TitleCompletionKey) -> Bool
  func titleFieldDidEndEditing()
}

#if os(macOS)
struct TaskTitleField: NSViewRepresentable {
  @Binding var text: String
  @Binding var editing: Bool
  let size: CGFloat
  let completed: Bool
  var placeholder = String(localized: "Task title")
  var accessibilityTitle = String(localized: "Task title")
  var bold = false
  var multiline = false
  var completion: (any TaskTitleCompletionDelegate)? = nil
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

  static func caretAnchorRect(in textView: NSTextView) -> NSRect {
    let selection = textView.selectedRange()
    let caret = NSRange(location: selection.location, length: 0)
    if let layoutManager = textView.layoutManager, let container = textView.textContainer {
      let glyphRange = layoutManager.glyphRange(forCharacterRange: caret, actualCharacterRange: nil)
      var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: container)
      rect.origin.x += textView.textContainerOrigin.x
      rect.origin.y += textView.textContainerOrigin.y
      if rect.height <= 0 { rect.size.height = textView.font?.pointSize ?? 16 }
      if rect.width <= 0 { rect.size.width = 1 }
      return rect
    }
    if let window = textView.window {
      let screenRect = textView.firstRect(forCharacterRange: caret, actualRange: nil)
      if screenRect != .zero {
        let winRect = window.convertFromScreen(screenRect)
        return textView.convert(winRect, from: nil)
      }
    }
    return NSRect(x: 0, y: 0, width: 1, height: max(16, textView.bounds.height))
  }

  final class Coordinator: NSObject, NSTextFieldDelegate {
    var parent: TaskTitleField
    init(_ parent: TaskTitleField) { self.parent = parent }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
      guard !textView.hasMarkedText() else { return false }
      switch selector {
      case #selector(NSResponder.moveUp(_:)):
        return parent.completion?.titleFieldHandleKey(.up) == true
      case #selector(NSResponder.moveDown(_:)):
        return parent.completion?.titleFieldHandleKey(.down) == true
      case #selector(NSResponder.insertTab(_:)):
        return parent.completion?.titleFieldHandleKey(.tab) == true
      case #selector(NSResponder.cancelOperation(_:)):
        return parent.completion?.titleFieldHandleKey(.escape) == true
      case #selector(NSResponder.insertNewline(_:)):
        if parent.completion?.titleFieldHandleKey(.enter) == true { return true }
        if parent.multiline {
          textView.insertNewlineIgnoringFieldEditor(nil)
          return true
        }
        guard let submit = parent.submit else { return false }
        parent.text = textView.string
        submit()
        return true
      default:
        return false
      }
    }

    func controlTextDidBeginEditing(_ note: Notification) { parent.editing = true }

    func controlTextDidChange(_ note: Notification) {
      guard let field = note.object as? NSTextField else { return }
      let editor = field.currentEditor() as? NSTextView
      let composing = editor?.hasMarkedText() == true
      if !composing {
        parent.text = field.stringValue
      }
      if let editor, let completion = parent.completion {
        let selection = editor.selectedRange()
        let anchor = TaskTitleField.caretAnchorRect(in: editor)
        completion.titleFieldDidChange(
          text: editor.string,
          selection: selection,
          isComposing: composing,
          anchorRect: anchor,
          in: editor
        ) { [weak field, weak editor, weak self] range, replacement in
          guard let editor, let storage = editor.textStorage,
            range.location != NSNotFound, NSMaxRange(range) <= storage.length else { return }
          if editor.shouldChangeText(in: range, replacementString: replacement) {
            storage.replaceCharacters(in: range, with: replacement)
            editor.didChangeText()
            let newCaret = NSRange(location: range.location + (replacement as NSString).length, length: 0)
            editor.setSelectedRange(newCaret)
            if let field { self?.parent.text = field.stringValue }
          }
        }
      }
    }

    func controlTextDidEndEditing(_ note: Notification) {
      parent.completion?.titleFieldDidEndEditing()
      parent.editing = false
    }
  }
}
#else
struct TaskTitleField: UIViewRepresentable {
  @Binding var text: String
  @Binding var editing: Bool

  func makeCoordinator() -> Coordinator { Coordinator(self) }
  var placeholder = String(localized: "Task")
  var accessibilityTitle = String(localized: "Task")
  var style: UIFont.TextStyle = .title2
  var bold = true
  var maxLines: Int?
  var completion: (any TaskTitleCompletionDelegate)? = nil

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

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
      guard textView.markedTextRange == nil else { return true }
      if text == "\n", parent.completion?.titleFieldHandleKey(.enter) == true { return false }
      if text == "\t", parent.completion?.titleFieldHandleKey(.tab) == true { return false }
      return true
    }

    func textViewDidChange(_ field: UITextView) {
      hint.isHidden = !field.text.isEmpty
      let composing = field.markedTextRange != nil
      if !composing { parent.text = field.text }
      if let completion = parent.completion {
        let caret = field.selectedTextRange.map { field.caretRect(for: $0.start) } ?? CGRect(x: 0, y: 0, width: 1, height: 24)
        completion.titleFieldDidChange(
          text: field.text ?? "",
          selection: field.selectedRange,
          isComposing: composing,
          anchorRect: caret,
          in: field
        ) { [weak field, weak self] range, replacement in
          guard let field, let current = field.text as NSString?,
            range.location != NSNotFound, NSMaxRange(range) <= current.length else { return }
          field.text = current.replacingCharacters(in: range, with: replacement)
          let newCaret = NSRange(location: range.location + (replacement as NSString).length, length: 0)
          field.selectedRange = newCaret
          self?.hint.isHidden = !field.text.isEmpty
          self?.parent.text = field.text
        }
      }
    }

    func textViewDidChangeSelection(_ field: UITextView) {
      parent.completion?.titleFieldSelectionDidChange(
        text: field.text ?? "",
        selection: field.selectedRange,
        isComposing: field.markedTextRange != nil
      )
    }

    func textViewDidEndEditing(_ field: UITextView) {
      parent.completion?.titleFieldDidEndEditing()
      parent.editing = false
    }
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
