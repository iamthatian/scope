#if TASKS && os(iOS)
import SwiftUI
import UIKit

/// The column owns drop previews and card decorations. UIKit measures and
/// lays out the controls with the same widths in both passes.
struct PhoneBoardCard: UIViewRepresentable {
  let source: TaskInlineProperties
  let open: () -> Void
  @SwiftUI.State private var expanded = false

  func makeUIView(context: Context) -> Card { Card() }
  func updateUIView(_ card: Card, context: Context) {
    card.update(source, context.environment, $expanded, open)
  }
  func sizeThatFits(_ proposal: ProposedViewSize, uiView: Card, context: Context) -> CGSize? {
    guard let width = proposal.width, width.isFinite else { return nil }
    return CGSize(width: width, height: uiView.arrange(width, place: false))
  }
  static func dismantleUIView(_ card: Card, coordinator: ()) { card.presenter.dismiss() }

  final class Card: UIView {
    fileprivate let presenter = PhoneRowPresenter()
    private let completion = UIButton(type: .system)
    private let detail = UIControl()
    private let identifier = UILabel(), title = UILabel(), parentName = UILabel()
    private let status = UILabel(), created = UILabel()
    private let strip = PhonePropertyStrip.Strip()
    private var source: TaskInlineProperties?
    private var environment = EnvironmentValues()
    private var expand: Binding<Bool> = .constant(false)
    private var active: TaskLinePriority?
    private var controls = [PropertyControl]()
    private var open: (() -> Void)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      for view in [completion, detail, strip, created] as [UIView] { addSubview(view) }
      for label in [identifier, title, parentName, status] { detail.addSubview(label) }
      for label in [identifier, parentName, status, created] { label.textColor = .secondaryLabel }
      title.numberOfLines = 2
      title.lineBreakMode = .byTruncatingTail
      detail.isAccessibilityElement = true
      detail.accessibilityTraits = .button
      detail.addTarget(self, action: #selector(activate), for: .touchUpInside)
      completion.setPreferredSymbolConfiguration(.init(pointSize: 16), forImageIn: .normal)
      completion.imageView?.contentMode = .scaleAspectFit
      completion.addTarget(self, action: #selector(toggle), for: .touchUpInside)
      for view in [completion, detail, created] as [UIView] {
        view.isUserInteractionEnabled = true
        view.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
      }
    }
    required init?(coder: NSCoder) { nil }

    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
      guard let view = gesture.view, let source else { return }
      let id = ObjectIdentifier(view)
      let tips = environment.haruTooltipCoordinator
      if gesture.state == .began {
        let text = view === created ? source.row.created?.formatted(date: .long, time: .shortened)
          : view === detail ? source.row.name : completion.accessibilityHint
        if let text {
          tips?.request(id: id, content: .init(title: text, description: nil),
            anchorRect: view.convert(view.bounds, to: window))
        }
      } else if gesture.state == .ended || gesture.state == .cancelled {
        tips?.pointerExited(id: id)
      }
    }
    override func willMove(toWindow window: UIWindow?) {
      if window == nil {
        for view in [completion, detail, created] as [UIView] {
          environment.haruTooltipCoordinator?.invalidateTrigger(id: ObjectIdentifier(view))
        }
      }
      super.willMove(toWindow: window)
    }
    @objc private func activate() { open?() }
    @objc private func toggle() {
      guard let source, !Privacy.shared.locked, !source.row.trashed else { return }
      let presentation = source.w.statePresentation(for: source.row)
      switch presentation.interaction {
      case .toggleCompletion:
        withAnimation(HaruMotion.taskChange(reduceMotion: environment.accessibilityReduceMotion)) {
          source.w.toggle(source.row)
        }
      case .selectWorkflowStatus:
        let w = source.w
        let row = source.row
        presenter.dismiss()
        presenter.show(from: completion, rect: completion.bounds, environment: environment) { shown in
          TaskStatusPickerPopover(
            stages: w.availableStages(for: row),
            currentStageID: presentation.stage?.id,
            onSelect: { stage in
              shown.wrappedValue = false
              if presentation.stage?.id != stage.id {
                w.change([row], "stage", .stage(stage))
              }
            },
            onDismiss: { shown.wrappedValue = false }
          )
        }
      }
    }

    func update(_ value: TaskInlineProperties, _ env: EnvironmentValues,
                _ expanded: Binding<Bool>, _ open: @escaping () -> Void) {
      let row = value.row, w = value.w, properties = value.properties
      if source?.row.id != row.id { presenter.dismiss(); active = nil }
      source = value
      environment = env
      expand = expanded
      self.open = open
      semanticContentAttribute = env.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      let closed = row.completed != nil || row.canceled != nil
      let statePresentation = w.statePresentation(for: row)
      completion.isHidden = row.trashed
      completion.isEnabled = env.isEnabled && !Privacy.shared.locked
      completion.setImage(UIImage(systemName: statePresentation.symbol), for: .normal)
      completion.tintColor = statePresentation.tint == .secondary ? .secondaryLabel : UIColor(statePresentation.tint)
      completion.accessibilityHint = statePresentation.tooltip
      completion.accessibilityLabel = statePresentation.accessibilityLabel
      let caption = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
      identifier.font = .monospacedDigitSystemFont(ofSize: caption.pointSize, weight: .regular)
      identifier.text = properties.contains(.identifier) ? w.catalog.identifier(for: row, inList: true) : nil
      title.font = .systemFont(ofSize: 14, weight: .medium)
      title.textColor = closed || row.title.isEmpty ? .secondaryLabel : .label
      title.attributedText = NSAttributedString(string: row.name, attributes: closed
        ? [.strikethroughStyle: NSUnderlineStyle.single.rawValue, .strikethroughColor: UIColor.secondaryLabel] : [:])
      func labeled(_ symbol: String, _ text: String, _ color: UIColor = .secondaryLabel) -> NSAttributedString {
        let attachment = NSTextAttachment()
        attachment.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: caption))?
          .withTintColor(color, renderingMode: .alwaysOriginal)
        let line = NSMutableAttributedString(attachment: attachment)
        line.append(NSAttributedString(string: "  " + text, attributes: [.font: caption, .foregroundColor: color]))
        return line
      }
      let parent = properties.contains(.parent) ? row.parentID.flatMap { w.item(UUID(uuidString: $0))?.name } : nil
      parentName.attributedText = parent.map { labeled("arrow.turn.down.right", $0) }
      let condition = properties.contains(.blocked) ? w.availability(for: row) : nil
      let progress = properties.contains(.subtasks) ? w.plan.children?[row.id.uuidString].map { "\($0[0])/\($0[1])" } : nil
      let line = NSMutableAttributedString()
      let waiting = condition?.title
      if let condition, condition != .blocked {
        line.append(labeled(condition.symbol, condition.title))
      } else if let waiting {
        let color = UIColor(HaruColors.statusBlocked)
        let attachment = NSTextAttachment()
        let barrier = TaskBlockedGlyph.uiImage(size: 11, color: color)
        attachment.image = barrier
        attachment.bounds = CGRect(x: 0, y: -1.5, width: barrier.size.width, height: barrier.size.height)
        line.append(NSAttributedString(attachment: attachment))
        line.append(NSAttributedString(string: " " + waiting, attributes: [.font: caption, .foregroundColor: color]))
      }
      if let progress {
        if condition != nil { line.append(NSAttributedString(string: "  ", attributes: [.font: caption])) }
        line.append(labeled("checklist", progress))
      }
      status.attributedText = line
      detail.accessibilityIdentifier = "haru.board.\(row.id)"
      completion.accessibilityIdentifier = "haru.board.complete.\(row.id)"
      detail.accessibilityLabel = [identifier.text, row.name, parent, waiting, progress].compactMap { $0 }.joined(separator: ", ")
      created.font = caption
      created.text = nil
      if let date = row.created, properties.contains(.created) {
        let day = Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
          ? date.formatted(.dateTime.month().day()) : date.formatted(date: .abbreviated, time: .omitted)
        created.text = String(localized: "Created \(day)")
      }
      strip.isHidden = row.trashed
      configureStrip()
      if let active, !controls.contains(where: { $0.id == active }) { presenter.dismiss() }
      setNeedsLayout()
    }

    private func configureStrip() {
      guard let source, !strip.isHidden else { controls = []; return }
      var env = environment
      env.isEnabled = env.isEnabled && !Privacy.shared.locked
      controls = PhonePropertyStrip.configure(strip, source: source, expanded: expand.wrappedValue,
        active: active, environment: env) { [weak self] key, rect in
          guard let self, !Privacy.shared.locked else { return }
          if key == .add { self.expand.wrappedValue.toggle(); return }
          guard let chip = self.controls.first(where: { $0.id == key }) else { return }
          self.presenter.dismiss()
          self.active = key
          self.configureStrip()
          var anchor = rect
          if self.effectiveUserInterfaceLayoutDirection == .rightToLeft {
            anchor.origin.x += self.strip.bounds.width - rect.width
          }
          self.presenter.show(from: self.strip, rect: anchor, environment: self.environment,
            onDismiss: { [weak self] in self?.active = nil; self?.configureStrip() }, content: chip.content)
        }
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      _ = arrange(bounds.width, place: true)
    }
    func arrange(_ width: CGFloat, place: Bool) -> CGFloat {
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      let available = max(0, width - 22)
      let leading: CGFloat = completion.isHidden ? 0 : 28
      let textWidth = max(0, available - leading)
      var height: CGFloat = 0
      for label in [identifier, title, parentName, status] {
        let visible = label === title || !(label.text ?? "").isEmpty
        if place { label.isHidden = !visible }
        guard visible else { continue }
        if height > 0 { height += 6 }
        let h = ceil(label.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height)
        if place { label.frame = CGRect(x: 0, y: height, width: textWidth, height: h) }
        height += h
      }
      if place {
        completion.frame = CGRect(x: rtl ? width - 31 : 11, y: 11, width: 20, height: 44)
        detail.frame = CGRect(x: rtl ? 11 : leading + 11, y: 11, width: textWidth, height: height)
      }
      var y = 11 + max(height, completion.isHidden ? 0 : 44)
      if !strip.isHidden {
        let size = strip.arrange(available, place: false)
        y += 8
        if place { strip.frame = CGRect(x: 11, y: y, width: available, height: size.height) }
        y += size.height
      }
      if created.text != nil {
        y += 8
        let h = ceil(created.font.lineHeight)
        if place { created.frame = CGRect(x: 11, y: y, width: available, height: h) }
        y += h
      } else if place { created.frame = .zero }
      return y + 11
    }
  }
}
#endif
