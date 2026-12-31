import SwiftUI

/// Keep the field editor alive as filtering or validation changes the panel.
struct PopoverField {
  @Binding var text: String
  let placeholder: String
  var label: String? = nil
  var search = false
  var autoFocus = true
  var inline = false
  var numeric = false
  var endOnSubmit = false
  var focusChanged: ((Bool) -> Void)? = nil
  var move: ((Int) -> Void)? = nil
  var escape: (() -> Void)? = nil
  let submit: () -> Void
}

#if os(macOS)
import AppKit

extension PopoverField: View {
  var body: some View {
    if search && inline {
      HStack(spacing: HaruMetrics.Menu.iconTextSpacing) {
        Image(systemName: "magnifyingglass")
          .font(.system(size: 12.5, weight: .medium))
          .foregroundStyle(HaruColors.textTertiary)
          .frame(width: HaruMetrics.Menu.iconSize, height: HaruMetrics.Menu.iconSize)
          .accessibilityHidden(true)
        PopoverFieldRepresentable(field: self, useNativeSearchField: false)
        if !text.isEmpty {
          Button {
            text = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .font(.system(size: 12))
              .foregroundStyle(HaruColors.textTertiary)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Clear search")
        }
      }
    } else {
      PopoverFieldRepresentable(field: self, useNativeSearchField: search)
    }
  }
}

private struct PopoverFieldRepresentable: NSViewRepresentable {
  let field: PopoverField
  let useNativeSearchField: Bool

  final class Coordinator: NSObject, NSTextFieldDelegate {
    var field: PopoverField
    init(_ field: PopoverField) { self.field = field }
    func controlTextDidBeginEditing(_ note: Notification) { field.focusChanged?(true) }
    func controlTextDidEndEditing(_ note: Notification) { field.focusChanged?(false) }
    func controlTextDidChange(_ note: Notification) {
      guard let input = note.object as? NSTextField,
        (input.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
      field.text = input.stringValue
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
      guard !textView.hasMarkedText() else { return false }
      switch command {
      case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
        guard let move = field.move else { return false }
        move(command == #selector(NSResponder.moveUp(_:)) ? -1 : 1)
      case #selector(NSResponder.insertNewline(_:)):
        field.text = textView.string
        field.submit()
        if field.endOnSubmit && control.currentEditor() === textView {
          control.window?.makeFirstResponder(nil)
        }
      case #selector(NSResponder.cancelOperation(_:)):
        if field.search && !textView.string.isEmpty {
          textView.string = ""
          field.text = ""
        } else if let escape = field.escape {
          escape()
          if field.endOnSubmit { control.window?.makeFirstResponder(nil) }
        } else { return false }
      default: return false
      }
      return true
    }
    @objc func changed(_ sender: NSSearchField) {
      if sender.stringValue.isEmpty { field.text = "" }
    }
  }
  func makeCoordinator() -> Coordinator { Coordinator(field) }
  func makeNSView(context: Context) -> NSTextField {
    let input: NSTextField = useNativeSearchField ? NSSearchField() : NSTextField()
    input.delegate = context.coordinator
    input.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    if useNativeSearchField {
      input.target = context.coordinator
      input.action = #selector(Coordinator.changed(_:))
    }
    if field.autoFocus {
      DispatchQueue.main.async { [weak input] in
        if let input, input.isEnabled { input.window?.makeFirstResponder(input) }
      }
    }
    return input
  }
  func updateNSView(_ input: NSTextField, context: Context) {
    context.coordinator.field = field
    input.isEnabled = context.environment.isEnabled
    input.isBezeled = !field.inline
    if field.inline {
      input.isBordered = false
      input.drawsBackground = false
      input.focusRingType = .none
      input.font = .systemFont(ofSize: HaruMetrics.Menu.textSize)
      input.textColor = NSColor(HaruColors.textPrimary)
    }
    if field.numeric { input.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular) }
    input.placeholderString = field.placeholder
    input.setAccessibilityLabel(field.label ?? field.placeholder)
    if (input.currentEditor() as? NSTextView)?.hasMarkedText() != true && input.stringValue != field.text {
      input.stringValue = field.text
    }
  }
}
#else
import UIKit
extension PopoverField: UIViewRepresentable {
  private final class Plain: UITextField {
    weak var coordinator: Coordinator?
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      if markedTextRange == nil, presses.count == 1, presses.first?.key?.keyCode == .keyboardEscape,
        let field = coordinator?.field, let escape = field.escape {
        escape()
        if field.endOnSubmit { resignFirstResponder() }
        return
      }
      super.pressesBegan(presses, with: event)
    }
  }

  private final class Search: UISearchTextField {
    weak var coordinator: Coordinator?
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      if markedTextRange == nil, presses.count == 1, let key = presses.first?.key,
        key.modifierFlags.intersection([.command, .alternate, .shift, .control]).isEmpty,
        let field = coordinator?.field {
        switch key.keyCode {
        case .keyboardDownArrow, .keyboardUpArrow:
          if let move = field.move { move(key.keyCode == .keyboardDownArrow ? 1 : -1); return }
        case .keyboardEscape:
          if !(text ?? "").isEmpty { text = ""; field.text = ""; return }
          if let escape = field.escape { escape(); return }
        default: break
        }
      }
      super.pressesBegan(presses, with: event)
    }
  }

  final class Coordinator: NSObject, UITextFieldDelegate {
    var field: PopoverField
    init(_ field: PopoverField) { self.field = field }
    func textFieldDidBeginEditing(_ input: UITextField) { field.focusChanged?(true) }
    func textFieldDidEndEditing(_ input: UITextField) { field.focusChanged?(false) }
    @objc func changed(_ input: UITextField) {
      if input.markedTextRange == nil { field.text = input.text ?? "" }
    }
    func textFieldShouldReturn(_ input: UITextField) -> Bool {
      guard input.markedTextRange == nil else { return false }
      changed(input)
      field.submit()
      if field.endOnSubmit { input.resignFirstResponder() }
      return false
    }
  }
  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeUIView(context: Context) -> UITextField {
    let input: UITextField = search ? Search() : Plain()
    (input as? Plain)?.coordinator = context.coordinator
    (input as? Search)?.coordinator = context.coordinator
    if numeric { input.keyboardType = .numbersAndPunctuation }
    input.returnKeyType = search ? .search : .done
    if !search { input.borderStyle = .roundedRect }
    if inline { input.borderStyle = .none; input.backgroundColor = .clear }
    input.clearButtonMode = .whileEditing
    input.delegate = context.coordinator
    input.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
    input.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    input.font = .preferredFont(forTextStyle: .callout)
    input.adjustsFontForContentSizeCategory = true
    if autoFocus {
      DispatchQueue.main.async { [weak input] in input?.becomeFirstResponder() }
    }
    return input
  }
  // A search field can otherwise absorb the entire spare height of a popover.
  func sizeThatFits(_ proposal: ProposedViewSize, uiView input: UITextField, context: Context) -> CGSize? {
    guard let width = proposal.width, width.isFinite else { return nil }
    return CGSize(width: width, height: max(36, input.intrinsicContentSize.height))
  }

  func updateUIView(_ input: UITextField, context: Context) {
    context.coordinator.field = self
    input.isEnabled = context.environment.isEnabled
    input.placeholder = placeholder
    input.accessibilityLabel = label ?? placeholder
    if input.markedTextRange == nil && input.text != text { input.text = text }
  }
}
#endif
