#if TASKS && os(iOS)
import UIKit
import SwiftUI

struct PhoneMatrixRow: UIViewRepresentable {
  let w: TaskList
  let task: Todo
  let compact: Bool
  let open: (Todo) -> Void

  final class Detail: UIControl {
    let name = UILabel(), summary = UILabel(), project = UILabel()
    var action: (() -> Void)?
    override init(frame: CGRect) {
      super.init(frame: frame)
      for label in [name, summary, project] {
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        addSubview(label)
      }
      project.textColor = .secondaryLabel
      isAccessibilityElement = true
      accessibilityTraits = .button
      addTarget(self, action: #selector(activate), for: .touchUpInside)
    }
    required init?(coder: NSCoder) { nil }
    @objc private func activate() { action?() }
    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.6 : 1 } }
    func arrange(_ width: CGFloat, place: Bool) -> CGSize {
      var y: CGFloat = 0
      for label in [name, summary, project] where !label.isHidden {
        let h = ceil(label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        if y > 0 { y += 4 }
        if place { label.frame = CGRect(x: 0, y: y, width: width, height: h) }
        y += h
      }
      return CGSize(width: width, height: y)
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      _ = arrange(bounds.width, place: true)
    }
  }

  func makeUIView(context: Context) -> Detail { Detail() }
  func updateUIView(_ view: Detail, context: Context) {
    view.isEnabled = context.environment.isEnabled
    view.action = { open(task) }
    view.name.font = .preferredFont(forTextStyle: compact ? .subheadline : .body, compatibleWith: view.traitCollection)
    view.name.text = task.name
    let dates = TaskDates(row: task, scope: w.scope)
    view.summary.font = .preferredFont(forTextStyle: .callout, compatibleWith: view.traitCollection)
    view.summary.text = compact ? nil : dates.summary
    view.summary.isHidden = view.summary.text?.isEmpty != false
    view.summary.textColor = dates.overdue ? UIColor(HaruColors.statusOverdue) : .secondaryLabel
    view.project.font = .preferredFont(forTextStyle: .caption1, compatibleWith: view.traitCollection)
    view.project.text = task.collectionID.flatMap { w.group == $0 ? nil : w.catalog.label($0) }
    view.project.isHidden = view.project.text == nil
    view.accessibilityLabel = [task.name, view.summary.text, view.project.text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    view.setNeedsLayout()
  }
  func sizeThatFits(_ proposal: ProposedViewSize, uiView: Detail, context: Context) -> CGSize? {
    guard let width = proposal.width, width.isFinite else { return nil }
    return uiView.arrange(width, place: false)
  }
}
#endif
