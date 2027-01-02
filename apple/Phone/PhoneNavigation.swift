import UIKit

extension UIBarButtonItem {
  static func phone(_ name: String, _ symbol: String, action: @escaping () -> Void) -> UIBarButtonItem {
    let button = UIBarButtonItem(image: UIImage(systemName: symbol), primaryAction: UIAction { _ in action() })
    button.accessibilityLabel = name
    return button
  }
}

@MainActor
func phoneAction(_ title: String, _ symbol: String? = nil, enabled: Bool = true,
                 destructive: Bool = false, checked: Bool = false, perform: @escaping () -> Void) -> UIAction {
  var attributes: UIMenuElement.Attributes = []
  if destructive { attributes.insert(.destructive) }
  if !enabled { attributes.insert(.disabled) }
  return UIAction(title: title, image: symbol.flatMap { UIImage(systemName: $0) },
                  attributes: attributes, state: checked ? .on : .off) { _ in perform() }
}

@MainActor
func phoneNavigation(_ w: AppModel, open: @escaping (UUID) -> Void) -> [UIMenuElement] {
  func step(_ delta: Int) {
    w.step(delta, in: w.visible)
    if let id = w.selected { open(id) }
  }
  var items: [UIMenuElement] = [
    phoneAction(String(localized: "Back"), "chevron.backward", enabled: w.canGoBack) { w.travel(back: true, in: w.visible) },
    phoneAction(String(localized: "Forward"), "chevron.forward", enabled: w.canGoForward) { w.travel(back: false, in: w.visible) },
    phoneAction(String(localized: "Previous item")) { step(-1) },
    phoneAction(String(localized: "Next item")) { step(1) }
  ]
  if let action = w.actionName {
    items.append(phoneAction("Undo " + action.capitalized, enabled: !w.hasDrafts) { w.reverseChange() })
  }
  if let action = w.redoName {
    items.append(phoneAction("Redo " + action.capitalized, enabled: !w.hasDrafts) { w.reverseChange(redo: true) })
  }
  return items
}

/// The navigation item and the list outlive a change of layout. Only the
/// selected layout is mounted, so inactive boards never claim scroll state.
final class PhoneCollection: UIViewController {
  private let column = UIStackView()
  private let source = PhoneListViewport.Coordinator()
  private var list: UICollectionView?
  private var layout: UIViewController?
  private var identity: String?
  private var batch: UIView?
  private var strip: UIView?
  private var history: UIView?
  private weak var model: AppModel?
  private var segmentsConfigured = false
  var disappeared: (() -> Void)?

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.largeTitleDisplayMode = .never
    view.backgroundColor = HaruColors.surfaceBase
    column.axis = .vertical
    column.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(column)
    let safe = view.safeAreaLayoutGuide
    NSLayoutConstraint.activate([
      column.topAnchor.constraint(equalTo: safe.topAnchor),
      column.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
      column.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
      column.trailingAnchor.constraint(equalTo: safe.trailingAnchor)
    ])
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    disappeared?()
  }

  func displayList(_ content: PhoneListViewport, tooltip: TooltipCoordinator?) {
    loadViewIfNeeded()
    removeLayout()
    let collection = list ?? content.makeCollection(source: source)
    list = collection
    if collection.superview == nil { column.insertArrangedSubview(collection, at: column.arrangedSubviews.count - (batch == nil ? 0 : 1)) }
    source.update(collection, content, enabled: true, tooltip: tooltip)
  }

  private func removeLayout() {
    guard let layout else { return }
    layout.willMove(toParent: nil)
    layout.view.superview?.removeFromSuperview()
    layout.view.removeFromSuperview()
    layout.removeFromParent()
    identity = nil
    self.layout = nil
  }

  #if TASKS
    func display(_ key: String, inset: CGFloat = 0, _ build: () -> UIViewController) {
      guard identity != key else { return }
      loadViewIfNeeded()
      let showingList = list?.superview != nil
      list?.removeFromSuperview()
      removeLayout()
      if showingList { disappeared?() }
      identity = key
      let page = build()
      layout = page
      addChild(page)
      let line = UIStackView(arrangedSubviews: [page.view])
      line.directionalLayoutMargins = .init(top: 0, leading: inset, bottom: 0, trailing: inset)
      line.isLayoutMarginsRelativeArrangement = true
      column.insertArrangedSubview(line, at: column.arrangedSubviews.count - (batch == nil ? 0 : 1))
      page.didMove(toParent: self)
    }

    private let scopes: [Scope] = [.done, .canceled, .habitHistory, .sessionHistory]
    private let segments = UISegmentedControl(items: [String(localized: "Completed"), String(localized: "Canceled"),
      String(localized: "Habits"), String(localized: "Sessions")])

    func updateTop(_ w: AppModel) {
      loadViewIfNeeded()
      model = w
      if w.canUseViews && strip == nil {
        let row = UIStackView(arrangedSubviews: [TaskViewStrip(w: w)])
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = .init(top: 0, leading: 12, bottom: 0, trailing: 12)
        column.insertArrangedSubview(row, at: 0)
        strip = row
      } else if !w.canUseViews { strip?.removeFromSuperview(); strip = nil }
      if w.isHistory {
        if !segmentsConfigured {
          segmentsConfigured = true
          segments.accessibilityLabel = String(localized: "History")
          segments.addAction(UIAction { [weak self] _ in
            guard let self, let model = self.model,
              self.scopes.indices.contains(self.segments.selectedSegmentIndex)
            else { return }
            model.browse(self.scopes[self.segments.selectedSegmentIndex])
          }, for: .valueChanged)
        }
        if history == nil {
          let review = UIButton(type: .system)
          review.setImage(UIImage(systemName: "chart.bar.doc.horizontal"), for: .normal)
          review.tintColor = .secondaryLabel
          review.backgroundColor = HaruColors.primaryTone(opacity: 0.06)
          review.layer.cornerRadius = 8
          review.widthAnchor.constraint(equalToConstant: 32).isActive = true
          review.accessibilityLabel = String(localized: "Weekly review")
          review.addAction(UIAction { _ in w.show(.review) }, for: .touchUpInside)
          let row = UIStackView(arrangedSubviews: [segments, review])
          row.spacing = 8
          row.isLayoutMarginsRelativeArrangement = true
          row.directionalLayoutMargins = .init(top: 8, leading: 16, bottom: 8, trailing: 16)
          column.insertArrangedSubview(row, at: strip == nil ? 0 : 1)
          history = row
        }
        segments.selectedSegmentIndex = scopes.firstIndex(of: w.scope) ?? -1
      } else if let history {
        history.removeFromSuperview()
        self.history = nil
      }
    }
  #endif

  func updateSelection(_ w: AppModel) {
    loadViewIfNeeded()
    if w.scope == .trash || !w.selecting {
      batch?.removeFromSuperview()
      batch = nil
    } else if batch == nil {
      #if TASKS
        let bar = BatchBar(w: w)
      #else
        let bar = SuiteFloatingSelectionBar(library: w, rows: w.visible)
      #endif
      column.addArrangedSubview(bar)
      batch = bar
    }
  }
}

/// Dismissal can come from a sheet's own Done button, a swipe or a model
/// action. Every exit must clear exactly the flag that presented this page.
private final class PhoneSheet: UINavigationController {
  var closed: (() -> Void)?
  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if isBeingDismissed || presentingViewController == nil {
      let callback = closed
      closed = nil
      callback?()
    }
  }
}

@MainActor final class PhoneSheets {
  private var active: [String: PhoneSheet] = [:]
  private var requested = Set<String>()

  func begin() { requested.removeAll(keepingCapacity: true) }

  func show(_ key: String, from owner: UIViewController, clear: @escaping () -> Void,
            page: () -> UIViewController) {
    requested.insert(key)
    guard active[key] == nil else { return }
    var presenter = owner
    while let next = presenter.presentedViewController {
      guard !next.isBeingPresented, !next.isBeingDismissed, !(next is UIAlertController) else { return }
      presenter = next
    }
    let root = page()
    let sheet = PhoneSheet(rootViewController: root)
    sheet.isModalInPresentation = root.isModalInPresentation
    sheet.closed = { [weak self] in
      self?.active[key] = nil
      clear()
    }
    active[key] = sheet
    presenter.present(sheet, animated: !UIAccessibility.isReduceMotionEnabled) { [weak owner] in
      (owner as? PhoneHome)?.invalidate()
    }
  }

  func finish() {
    let dismissing = active.compactMap { key, page in
      !requested.contains(key) && !page.isBeingDismissed && !page.isBeingPresented ? key : nil
    }
    for key in dismissing {
      active[key]?.dismiss(animated: !UIAccessibility.isReduceMotionEnabled)
    }
  }
}
