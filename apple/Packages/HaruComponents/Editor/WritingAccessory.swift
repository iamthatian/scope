#if os(iOS)
  import UIKit

  final class WritingAccessory: UIInputView {
    private var buttons: [UIButton] = []

    init(perform: @escaping (WritingAction) -> Void, done: @escaping () -> Void) {
      super.init(frame: CGRect(x: 0, y: 0, width: 0, height: 48), inputViewStyle: .default)
      autoresizingMask = [.flexibleWidth]
      backgroundColor = .secondarySystemBackground
      let separator = UIView()
      separator.backgroundColor = .separator
      separator.translatesAutoresizingMaskIntoConstraints = false
      addSubview(separator)
      let scroll = UIScrollView()
      scroll.showsHorizontalScrollIndicator = false
      scroll.alwaysBounceHorizontal = true
      let stack = UIStackView()
      for action in [WritingAction.insert] + WritingAction.bar {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: action.symbol)
        config.baseForegroundColor = .label
        config.cornerStyle = .medium
        let button: UIButton
        if let choices = action.choices {
          if action.command == "textStyles" { config.image = nil; config.title = "Aa" }
          button = UIButton(configuration: config)
          button.setPrimaryChoices(choices.map { item in
            var image = UIImage(systemName: item.symbol)
            if let shade = HighlightShade(rawValue: item.marker) {
              image = image?.withTintColor(shade.color, renderingMode: .alwaysOriginal)
            }
            return UIAction(title: item.title, image: image) { _ in perform(item) }
          })
        } else {
          button = UIButton(configuration: config, primaryAction: UIAction { _ in perform(action) })
        }
        button.accessibilityLabel = action.title
        button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        stack.addArrangedSubview(button)
        buttons.append(button)
      }
      let dismiss = UIButton(
        type: .system,
        primaryAction: UIAction(
          image: UIImage(systemName: "keyboard.chevron.compact.down")
        ) { _ in done() })
      dismiss.accessibilityLabel = "Dismiss keyboard"
      scroll.addSubview(stack)
      addSubview(scroll)
      addSubview(dismiss)
      for view in [scroll, stack, dismiss] {
        view.translatesAutoresizingMaskIntoConstraints = false
      }
      let content = scroll.contentLayoutGuide
      NSLayoutConstraint.activate([
        separator.leadingAnchor.constraint(equalTo: leadingAnchor),
        separator.trailingAnchor.constraint(equalTo: trailingAnchor),
        separator.topAnchor.constraint(equalTo: topAnchor),
        separator.heightAnchor.constraint(equalToConstant: 0.5),
        scroll.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 4),
        scroll.trailingAnchor.constraint(equalTo: dismiss.leadingAnchor),
        scroll.topAnchor.constraint(equalTo: topAnchor, constant: 2),
        scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        stack.topAnchor.constraint(equalTo: content.topAnchor),
        stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        dismiss.widthAnchor.constraint(equalToConstant: 48),
        dismiss.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
        dismiss.topAnchor.constraint(equalTo: topAnchor),
        dismiss.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
    }

    required init?(coder: NSCoder) { nil }

    func update(_ view: UITextView) {
      for (action, button) in zip([WritingAction.insert] + WritingAction.bar, buttons) {
        button.isEnabled = view.markedTextRange == nil
          && (action.command != "createTask" || view.selectedRange.length > 0)
          && (action.command != "insert" || view.selectedRange.length == 0)
        guard button.isEnabled, action.command == "wrap" else { continue }
        let state = action.state(in: view.textStorage, selection: view.selectedRange)
        button.isSelected = state == .on
        button.accessibilityValue = state.rawValue
        button.configuration?.baseForegroundColor = state == .off ? .label : .tintColor
        button.configuration?.background.backgroundColor =
          state == .on ? .tertiarySystemFill : .clear
        button.configuration?.background.strokeWidth = state == .mixed ? 1 : 0
        button.configuration?.background.strokeColor = .separator
      }
    }
  }
#endif
