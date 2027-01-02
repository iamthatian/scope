#if TASKS || JOURNAL || NOTES
import Combine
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

class TaskTitleField: TitleCompletionHostView {
  private let changed: ((String) -> Void)?
  var value: String {
    didSet {
      guard oldValue != value else { return }
      changed?(value)
      invalidateIntrinsicContentSize()
      #if TASKS
      if editing, let save = onEditingEnded {
        pendingTitle?.cancel()
        let request = DispatchWorkItem(block: save)
        pendingTitle = request
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: request)
      }
      #endif
    }
  }
  var editing = false
  let size: CGFloat
  let completed: Bool
  let placeholder: String
  let accessibilityTitle: String
  var bold = false
  var multiline = false
  var completion: (any TaskTitleCompletionDelegate)?
  var submit: (() -> Void)?
  var onEditingEnded: (() -> Void)?
  private lazy var coordinator = Coordinator(self)
  #if os(macOS)
  let field = NSTextField(wrappingLabelWithString: "")
  #else
  let field = UITextView()
  private var completionButton: UIButton?
  private var stateChange: AnyCancellable?

  #endif
  init(value: String, placeholder: String, size: CGFloat = HaruMetrics.documentTitle,
    completed: Bool = false, bold: Bool = false, multiline: Bool = false,
    label: String? = nil, changed: ((String) -> Void)? = nil) {
    self.value = value
    self.placeholder = placeholder
    self.accessibilityTitle = label ?? placeholder
    self.size = size
    self.completed = completed
    self.bold = bold
    self.multiline = multiline
    self.changed = changed
    super.init(frame: .zero)
    addSubview(field)
    field.frame = bounds
    #if os(macOS)
    field.autoresizingMask = [.width, .height]
    #else
    field.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    #endif
    configure()
  }
  required init?(coder: NSCoder) { nil }
  #if TASKS
  private var pendingTitle: DispatchWorkItem?
  convenience init(w: TaskList, row: Todo) {
    self.init(value: row.title, placeholder: String(localized: "Task title"), completed: row.completed != nil || row.canceled != nil)
    let controller = TaskCompletionController()
    controller.configureTitle(for: row.id, in: w)
    completion = controller
    controller.prepare()
    #if os(iOS)
    func install(_ row: Todo, in field: TaskTitleField) {
      let button = TaskCompletionButton(w: w, row: row, size: 21)
      field.completionButton?.removeFromSuperview()
      field.completionButton = button
      field.addSubview(button)
      field.field.isEditable = !row.trashed && !w.isReadOnly(row.id)
      if !field.editing { field.field.text = row.title; field.value = row.title }
      field.setNeedsLayout()
    }
    install(row, in: self)
    stateChange = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self, weak w] in
      guard let self, let current = w?.item(row.id) else { return }
      install(current, in: self)
    }
    #endif
    onEditingEnded = { [weak self, weak w] in
      guard let w, let self, var current = w.item(row.id), current.title != self.value,
        !current.trashed, !w.isReadOnly(row.id) else { return }
      current.title = self.value
      w.saveTitle(current)
    }
    submit = { [weak self] in self?.onEditingEnded?() }
  }
  #elseif NOTES
  convenience init(w: AppModel, row: Row) {
    self.init(value: row.title, placeholder: String(localized: "Title"), size: 28, bold: true) { [weak w] title in
      w?.update(row.id) { $0.title = title }
    }
  }
  #endif
  #if os(macOS)
  private func configure() {
    field.isEditable = true
    field.isSelectable = true
    field.focusRingType = .none
    field.maximumNumberOfLines = 0
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    field.delegate = coordinator
    field.placeholderString = placeholder
    field.setAccessibilityLabel(accessibilityTitle)
    let font = NSFont.systemFont(ofSize: size, weight: bold ? .bold : multiline ? .regular : .semibold)
    if field.currentEditor() == nil {
      let color: NSColor = completed ? .secondaryLabelColor : .labelColor
      if field.font != font { field.font = font }
      if field.textColor != color { field.textColor = color }
      var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
      if completed { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
      field.attributedStringValue = NSAttributedString(string: value, attributes: attributes)
    }
  }
  override var intrinsicContentSize: NSSize {
    let width = max(1, bounds.width)
    let height = field.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height ?? 0
    return NSSize(width: NSView.noIntrinsicMetric, height: max(ceil(size * 1.2), ceil(height)))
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
    unowned let parent: TaskTitleField
    private var observers: [NSObjectProtocol] = []
    private weak var activeEditor: NSTextView?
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
        parent.value = textView.string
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
        parent.value = field.stringValue
      }
      if let editor, let completion = parent.completion {
        if activeEditor !== editor {
          installLifecycleObservers(for: editor)
        }
        let selection = editor.selectedRange()
        let anchor = TaskTitleField.caretAnchorRect(in: editor)
        let adapter = TaskTitleField.editorAdapter(for: field, editor: editor) { [weak self] updated in
          self?.parent.value = updated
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
  #else
  private func configure() {
    field.isScrollEnabled = false
    field.backgroundColor = .clear
    field.textContainerInset = .zero
    field.textContainer.lineFragmentPadding = 0
    field.adjustsFontForContentSizeCategory = true
    field.font = UIFont.preferredFont(forTextStyle: .title2)
    field.delegate = coordinator
    let hint = coordinator.hint
    hint.textColor = .placeholderText
    hint.isAccessibilityElement = false
    hint.translatesAutoresizingMaskIntoConstraints = false
    field.addSubview(hint)
    hint.trailingAnchor.constraint(lessThanOrEqualTo: field.frameLayoutGuide.trailingAnchor).isActive = true
    hint.leadingAnchor.constraint(equalTo: field.frameLayoutGuide.leadingAnchor).isActive = true
    hint.topAnchor.constraint(equalTo: field.frameLayoutGuide.topAnchor).isActive = true
    field.accessibilityLabel = accessibilityTitle
    hint.text = placeholder
    let style: UIFont.TextStyle = size >= 28 ? .title1 : multiline ? .body : .title2
    let font = UIFont.preferredFont(forTextStyle: style)
    field.font = multiline ? font : UIFont.boldSystemFont(ofSize: font.pointSize)
    field.text = value
    hint.font = field.font
    hint.isHidden = !field.text.isEmpty
  }
  override func layoutSubviews() {
    super.layoutSubviews()
    let width: CGFloat = completionButton == nil ? 0 : 44
    completionButton?.frame = CGRect(x: 0, y: 0, width: width, height: 44)
    let fieldWidth = max(1, bounds.width - width)
    if field.bounds.width != fieldWidth { invalidateIntrinsicContentSize() }
    field.frame = CGRect(x: width, y: 0, width: fieldWidth, height: bounds.height)
  }
  override func sizeThatFits(_ size: CGSize) -> CGSize {
    let inset: CGFloat = completionButton == nil ? 0 : 44
    let text = field.sizeThatFits(CGSize(width: max(1, size.width - inset), height: .greatestFiniteMagnitude))
    return CGSize(width: size.width, height: max(text.height, inset))
  }
  override var intrinsicContentSize: CGSize {
    CGSize(width: UIView.noIntrinsicMetric, height: sizeThatFits(bounds.size).height)
  }
  final class Coordinator: NSObject, UITextViewDelegate {
    unowned let parent: TaskTitleField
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
      if !composing { parent.value = field.text }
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
            self?.parent.value = field.text ?? ""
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
  #endif
}

#if JOURNAL
final class EntryTitleField: TaskTitleField {
  init(w: Diary, row: Entry) {
    super.init(value: row.title ?? "", placeholder: row.date.formatted(date: .long, time: .omitted),
      size: 28, bold: true, label: String(localized: "Entry title")) { [weak w] value in
      guard let w, let current = w.item(row.id), !current.trashed else { return }
      let trimmed = value.trimmingCharacters(in: .newlines)
      let title = trimmed.isEmpty ? nil : trimmed
      if current.title != title { w.update(current.id) { $0.title = title } }
    }
  }
  required init?(coder: NSCoder) { nil }
}
#endif
#endif
