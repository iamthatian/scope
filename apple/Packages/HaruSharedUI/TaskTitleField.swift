#if TASKS || JOURNAL || NOTES
import SwiftUI
#if os(macOS)
import AppKit
import QuartzCore
typealias TitleCompletionHostView = NSView
#else
import UIKit
typealias TitleCompletionHostView = UIView
#endif

enum TitleCompletionKey {
  case up, down, enter, tab, escape
}

struct TaskTitleEditorSnapshot: Equatable {
  let text: String
  let selection: NSRange
  let isComposing: Bool
}

@MainActor struct TaskTitleEditorAdapter {
  let snapshot: () -> TaskTitleEditorSnapshot?
  let replace: (NSRange, String) -> Bool
  let undoManager: () -> UndoManager?
}

#if TASKS
/// Keeps live title keystrokes out of the library's synchronous persistence and
/// SwiftUI invalidation path. One save runs after a typing pause or when editing ends.
@MainActor final class TaskTitleDraft {
  private var draft: String?
  private var pendingID: UUID?
  var hasPendingDraft: Bool { draft != nil }

  func binding(for row: Row, in library: AppModel) -> Binding<String> {
    Binding(
      get: { [weak self] in
        guard let self, self.pendingID == row.id, let draft = self.draft else {
          return library.item(row.id)?.title ?? row.title
        }
        return draft
      },
      set: { [weak self] value in
        guard let self else { return }
        if pendingID != row.id {
          draft = nil
          pendingID = row.id
        }
        draft = value
      })
  }

  func flush(for id: UUID, in library: AppModel) {
    guard pendingID == id, let value = draft else { return }
    draft = nil
    pendingID = nil
    guard var current = library.item(id), current.title != value else { return }
    current.title = value
    library.saveTitle(current)
  }
}

@MainActor final class TaskTitleEditingState {
  var isEditing = false
}

@MainActor enum TaskSearchWarmup {
  private static var started = false

  static func start() {
    guard !started else { return }
    started = true
    Task.detached(priority: .utility) { haruWarmSearch() }
  }
}
#endif

/// Lightweight native completion hook shared by `TaskTitleField` and composer title inputs
/// without coupling `TaskTitleField` to task-domain types.
@MainActor protocol TaskTitleCompletionDelegate: AnyObject {
  func titleFieldDidChange(
    text: String,
    selection: NSRange,
    isComposing: Bool,
    anchorRect: CGRect,
    in hostView: TitleCompletionHostView,
    editor: TaskTitleEditorAdapter
  )
  func titleFieldSelectionDidChange(text: String, selection: NSRange, isComposing: Bool)
  func titleFieldViewportDidChange(anchorRect: CGRect, in hostView: TitleCompletionHostView)
  func titleFieldHandleKey(_ key: TitleCompletionKey) -> Bool
  func titleFieldDidEndEditing()
}

extension TaskTitleCompletionDelegate {
  func titleFieldViewportDidChange(anchorRect: CGRect, in hostView: TitleCompletionHostView) {}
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
  var focusRequest = 0
  var onEditingEnded: (() -> Void)?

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
      let coordinator = context.coordinator
      if field.stringValue != text || coordinator.styledFont != font
        || coordinator.styledColor != color || coordinator.styledCompleted != completed
      {
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if completed { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        let title = NSAttributedString(string: text, attributes: attributes)
        if !field.attributedStringValue.isEqual(to: title) { field.attributedStringValue = title }
      }
      coordinator.styledFont = font
      coordinator.styledColor = color
      coordinator.styledCompleted = completed
      if editing, context.coordinator.lastFocusRequest != focusRequest {
        context.coordinator.lastFocusRequest = focusRequest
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

  @MainActor
  static func editorAdapter(
    for field: NSTextField,
    editor: NSTextView,
    onReplaced: ((String) -> Void)? = nil
  ) -> TaskTitleEditorAdapter {
    TaskTitleEditorAdapter(
      snapshot: { [weak editor] in
        guard let editor else { return nil }
        return TaskTitleEditorSnapshot(
          text: editor.string,
          selection: editor.selectedRange(),
          isComposing: editor.hasMarkedText()
        )
      },
      replace: { [weak field, weak editor] range, replacement in
        guard let editor, let storage = editor.textStorage,
          range.location != NSNotFound, NSMaxRange(range) <= storage.length else { return false }
        guard editor.shouldChangeText(in: range, replacementString: replacement) else { return false }
        storage.replaceCharacters(in: range, with: replacement)
        editor.didChangeText()
        let newCaret = NSRange(location: range.location + (replacement as NSString).length, length: 0)
        editor.setSelectedRange(newCaret)
        if field != nil { onReplaced?(editor.string) }
        return true
      },
      undoManager: { [weak editor] in
        editor?.undoManager
      }
    )
  }

  final class Coordinator: NSObject, NSTextFieldDelegate {
    var parent: TaskTitleField
    private var observers: [NSObjectProtocol] = []
    private weak var activeEditor: NSTextView?
    var lastFocusRequest = -1
    var styledFont: NSFont?
    var styledColor: NSColor?
    var styledCompleted: Bool?
    private var deferredEndLink: CADisplayLink?
    private var deferredEndWork: (() -> Void)?
    private var deferredEndFallback: DispatchWorkItem?

    init(_ parent: TaskTitleField) { self.parent = parent }

    deinit {
      deferredEndFallback?.cancel()
      deferredEndLink?.invalidate()
      for observer in observers {
        NotificationCenter.default.removeObserver(observer)
      }
    }

    private func installLifecycleObservers(for editor: NSTextView) {
      removeLifecycleObservers()
      activeEditor = editor
      let center = NotificationCenter.default
      observers.append(
        center.addObserver(
          forName: NSTextView.didChangeSelectionNotification,
          object: editor,
          queue: .main
        ) { [weak self, weak editor] _ in
          MainActor.assumeIsolated {
            guard let self, let editor else { return }
            self.parent.completion?.titleFieldSelectionDidChange(
              text: editor.string,
              selection: editor.selectedRange(),
              isComposing: editor.hasMarkedText()
            )
          }
        }
      )
      if let window = editor.window {
        observers.append(
          center.addObserver(
            forName: NSWindow.didResizeNotification,
            object: window,
            queue: .main
          ) { [weak self, weak editor] _ in
            MainActor.assumeIsolated {
              guard let self, let editor else { return }
              self.parent.completion?.titleFieldViewportDidChange(
                anchorRect: TaskTitleField.caretAnchorRect(in: editor),
                in: editor
              )
            }
          }
        )
        observers.append(
          center.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: window,
            queue: .main
          ) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushEditingEnd() }
          }
        )
      }
      observers.append(
        center.addObserver(
          forName: NSApplication.willTerminateNotification,
          object: nil,
          queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated { self?.flushEditingEnd() }
        }
      )
      // Anchor can scroll inside any ancestor scroll view (field editor, multiline
      // title, composer sheet), not only the text view's own scroll view.
      var seenClips = Set<ObjectIdentifier>()
      var ancestor: NSView? = editor
      while let current = ancestor {
        ancestor = current.superview
        guard let clipView = (current as? NSScrollView)?.contentView ?? (current is NSClipView ? current as? NSClipView : nil) else {
          continue
        }
        guard seenClips.insert(ObjectIdentifier(clipView)).inserted else { continue }
        clipView.postsBoundsChangedNotifications = true
        observers.append(
          center.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: clipView,
            queue: .main
          ) { [weak self, weak editor] _ in
            MainActor.assumeIsolated {
              guard let self, let editor else { return }
              self.parent.completion?.titleFieldViewportDidChange(
                anchorRect: TaskTitleField.caretAnchorRect(in: editor),
                in: editor
              )
            }
          }
        )
      }
      editor.postsFrameChangedNotifications = true
      observers.append(
        center.addObserver(
          forName: NSView.frameDidChangeNotification,
          object: editor,
          queue: .main
        ) { [weak self, weak editor] _ in
          MainActor.assumeIsolated {
            guard let self, let editor else { return }
            self.parent.completion?.titleFieldViewportDidChange(
              anchorRect: TaskTitleField.caretAnchorRect(in: editor),
              in: editor
            )
          }
        }
      )
    }

    private func removeLifecycleObservers() {
      for observer in observers {
        NotificationCenter.default.removeObserver(observer)
      }
      observers.removeAll()
      activeEditor = nil
    }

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

    func controlTextDidBeginEditing(_ note: Notification) {
      parent.editing = true
      if let field = note.object as? NSTextField,
        let editor = field.currentEditor() as? NSTextView
      {
        installLifecycleObservers(for: editor)
      }
    }

    func controlTextDidChange(_ note: Notification) {
      guard let field = note.object as? NSTextField else { return }
      let editor = field.currentEditor() as? NSTextView
      let composing = editor?.hasMarkedText() == true
      if !composing {
        parent.text = field.stringValue
      }
      if let editor, let completion = parent.completion {
        if activeEditor !== editor {
          installLifecycleObservers(for: editor)
        }
        let selection = editor.selectedRange()
        let anchor = TaskTitleField.caretAnchorRect(in: editor)
        let adapter = TaskTitleField.editorAdapter(for: field, editor: editor) { [weak self] updated in
          self?.parent.text = updated
        }
        completion.titleFieldDidChange(
          text: editor.string,
          selection: selection,
          isComposing: composing,
          anchorRect: anchor,
          in: editor,
          editor: adapter
        )
      }
    }

    private func scheduleEditingEnd(window: NSWindow?) {
      guard let work = parent.onEditingEnded else { return }
      deferredEndWork = work
      deferredEndFallback?.cancel()
      let fallback = DispatchWorkItem { [weak self] in self?.flushEditingEnd() }
      deferredEndFallback = fallback
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: fallback)
      guard deferredEndLink == nil else { return }
      guard let window else {
        flushEditingEnd()
        return
      }
      let link = window.displayLink(target: self, selector: #selector(runDeferredEditingEnd(_:)))
      let hz = Float(window.screen?.maximumFramesPerSecond ?? 60)
      link.preferredFrameRateRange = CAFrameRateRange(minimum: hz, maximum: hz, preferred: hz)
      link.add(to: .main, forMode: .common)
      deferredEndLink = link
    }

    @objc private func runDeferredEditingEnd(_ link: CADisplayLink) {
      link.invalidate()
      deferredEndLink = nil
      deferredEndFallback?.cancel()
      deferredEndFallback = nil
      let work = deferredEndWork
      deferredEndWork = nil
      work?()
    }

    private func flushEditingEnd() {
      deferredEndFallback?.cancel()
      deferredEndFallback = nil
      deferredEndLink?.invalidate()
      deferredEndLink = nil
      let work = deferredEndWork
      deferredEndWork = nil
      if let work { work() } else { parent.onEditingEnded?() }
    }

    func controlTextDidEndEditing(_ note: Notification) {
      let window = (note.object as? NSTextField)?.window
      removeLifecycleObservers()
      parent.completion?.titleFieldDidEndEditing()
      scheduleEditingEnd(window: window)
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
  var onEditingEnded: (() -> Void)?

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
    private var observers: [NSObjectProtocol] = []

    init(_ parent: TaskTitleField) { self.parent = parent }

    deinit {
      for observer in observers {
        NotificationCenter.default.removeObserver(observer)
      }
    }

    @MainActor
    private func installViewportObservers(for field: UITextView) {
      removeViewportObservers()
      let center = NotificationCenter.default
      let notify: (UITextView) -> Void = { [weak self] field in
        let caret = field.selectedTextRange.map { field.caretRect(for: $0.start) }
          ?? CGRect(x: 0, y: 0, width: 1, height: 24)
        self?.parent.completion?.titleFieldViewportDidChange(anchorRect: caret, in: field)
      }
      observers.append(
        center.addObserver(forName: UIResponder.keyboardDidChangeFrameNotification, object: nil, queue: .main) {
          [weak field] _ in
          MainActor.assumeIsolated {
            guard let field else { return }
            notify(field)
          }
        }
      )
      observers.append(
        center.addObserver(forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main) {
          [weak field] _ in
          MainActor.assumeIsolated {
            guard let field else { return }
            notify(field)
          }
        }
      )
    }

    private func removeViewportObservers() {
      for observer in observers {
        NotificationCenter.default.removeObserver(observer)
      }
      observers.removeAll()
    }

    func textViewDidBeginEditing(_ field: UITextView) {
      parent.editing = true
      installViewportObservers(for: field)
    }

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
        let adapter = TaskTitleEditorAdapter(
          snapshot: { [weak field] in
            guard let field else { return nil }
            return TaskTitleEditorSnapshot(
              text: field.text ?? "",
              selection: field.selectedRange,
              isComposing: field.markedTextRange != nil
            )
          },
          replace: { [weak field, weak self] range, replacement in
            guard let field, let current = field.text as NSString?,
              range.location != NSNotFound, NSMaxRange(range) <= current.length else { return false }
            if let start = field.position(from: field.beginningOfDocument, offset: range.location),
              let end = field.position(from: start, offset: range.length),
              let textRange = field.textRange(from: start, to: end)
            {
              field.replace(textRange, withText: replacement)
            } else {
              field.text = current.replacingCharacters(in: range, with: replacement)
            }
            let newCaret = NSRange(location: range.location + (replacement as NSString).length, length: 0)
            field.selectedRange = newCaret
            self?.hint.isHidden = !field.text.isEmpty
            self?.parent.text = field.text
            return true
          },
          undoManager: { [weak field] in
            field?.undoManager
          }
        )
        completion.titleFieldDidChange(
          text: field.text ?? "",
          selection: field.selectedRange,
          isComposing: composing,
          anchorRect: caret,
          in: field,
          editor: adapter
        )
      }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
      guard let field = scrollView as? UITextView else { return }
      let caret = field.selectedTextRange.map { field.caretRect(for: $0.start) } ?? CGRect(x: 0, y: 0, width: 1, height: 24)
      parent.completion?.titleFieldViewportDidChange(anchorRect: caret, in: field)
    }

    func textViewDidChangeSelection(_ field: UITextView) {
      parent.completion?.titleFieldSelectionDidChange(
        text: field.text ?? "",
        selection: field.selectedRange,
        isComposing: field.markedTextRange != nil
      )
    }

    func textViewDidEndEditing(_ field: UITextView) {
      removeViewportObservers()
      parent.completion?.titleFieldDidEndEditing()
      parent.onEditingEnded?()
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
