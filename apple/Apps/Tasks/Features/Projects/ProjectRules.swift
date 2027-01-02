#if TASKS
  import Foundation
  #if os(macOS)
    import AppKit
  #else
    import UIKit
  #endif

  /// Shared rule metadata, compatibility checks, and labels for the native
  /// project automation editor. Evaluation order and persistence remain owned
  /// by the Rust domain model.
  enum ProjectRuleSupport {
    struct Choice: Hashable {
      let id: String
      let title: String
    }

    static let triggers: [Choice] = [
      Choice(id: "entered", title: String(localized: "Stage changes")),
      Choice(id: "priority", title: String(localized: "Priority changes")),
      Choice(id: "deadline", title: String(localized: "Due date is set")),
      Choice(id: "unblocked", title: String(localized: "Last blocker clears")),
      Choice(id: "completed", title: String(localized: "Task is completed")),
      Choice(id: "githubMerged", title: String(localized: "Pull request merges")),
      Choice(id: "githubCompleted", title: String(localized: "Issue is completed")),
      Choice(id: "githubReopened", title: String(localized: "GitHub item reopens")),
    ]

    static let effects: [Choice] = [
      Choice(id: "move", title: String(localized: "Move to stage")),
      Choice(id: "priority", title: String(localized: "Set priority")),
      Choice(id: "complete", title: String(localized: "Complete task")),
      Choice(id: "pin", title: String(localized: "Pin")),
      Choice(id: "unpin", title: String(localized: "Unpin")),
      Choice(id: "focus", title: String(localized: "Start focus")),
      Choice(id: "stop", title: String(localized: "Stop focus")),
      Choice(id: "remindAfter", title: String(localized: "Remind after")),
      Choice(id: "duration", title: String(localized: "Set estimate")),
      Choice(id: "wait", title: String(localized: "Mark waiting")),
      Choice(id: "resume", title: String(localized: "Clear waiting")),
      Choice(id: "clearDeadline", title: String(localized: "Clear due date")),
    ]

    static let maximumRules = 64
    static let maximumActions = 8
    static let anyStageID = "__any__"

    private static let completedIncompatibleKinds: Set<String> = [
      "move", "complete", "wait", "focus",
    ]

    /// Actions that write the same underlying property cannot coexist in one rule.
    static func property(for kind: String) -> String {
      switch kind {
      case "move", "complete": "stage"
      case "focus", "stop": "timer"
      case "wait", "resume": "waiting"
      case "pin", "unpin": "pinned"
      default: kind
      }
    }

    static func triggerTitle(_ kind: String) -> String {
      if let match = triggers.first(where: { $0.id == kind }) { return match.title }
      return kind.isEmpty ? String(localized: "Rule") : kind
    }

    static func effectTitle(_ kind: String) -> String {
      effects.first(where: { $0.id == kind })?.title ?? kind
    }

    static func availableEffects(for rule: ProjectRule, except current: UUID? = nil) -> [Choice] {
      let used = Set(
        rule.actions.filter { $0.id != current }.map { property(for: $0.kind) }
      )
      return effects.filter { effect in
        !used.contains(property(for: effect.id))
          && (rule.trigger != "completed"
            || !completedIncompatibleKinds.contains(effect.id))
      }
    }

    static func triggerSelectionOptions(for rule: ProjectRule) -> [HaruSelectionOption<String>] {
      var options = triggers.map { choice in
        let ineligible = choice.id == "completed"
          && rule.actions.contains { completedIncompatibleKinds.contains($0.kind) }
        return HaruSelectionOption(
          id: choice.id,
          title: choice.title,
          isEnabled: !ineligible,
          disabledReason: ineligible
            ? String(localized: "Incompatible with stage/focus actions")
            : nil
        )
      }
      if !options.contains(where: { $0.id == rule.trigger }) {
        options.append(
          HaruSelectionOption(id: rule.trigger, title: triggerTitle(rule.trigger))
        )
      }
      return options
    }

    static func effectSelectionOptions(
      for rule: ProjectRule,
      action: TaskRuleAction
    ) -> [HaruSelectionOption<String>] {
      var options = availableEffects(for: rule, except: action.id).map {
        HaruSelectionOption(id: $0.id, title: $0.title)
      }
      if !options.contains(where: { $0.id == action.kind }) {
        options.append(
          HaruSelectionOption(id: action.kind, title: effectTitle(action.kind))
        )
      }
      return options
    }

    static func stageSelectionOptions(
      stages: [Stage],
      includeAny: Bool
    ) -> [HaruSelectionOption<String>] {
      var options = [HaruSelectionOption<String>]()
      if includeAny {
        options.append(
          HaruSelectionOption(id: anyStageID, title: String(localized: "Any"))
        )
      }
      options.append(contentsOf: stages.map {
        HaruSelectionOption(id: $0.id, title: $0.name)
      })
      return options
    }

    static func minimumPriorityOptions() -> [HaruSelectionOption<Int>] {
      var options: [HaruSelectionOption<Int>] = [
        HaruSelectionOption(id: 0, title: String(localized: "Any"))
      ]
      for value in 1...3 {
        let glyph = TaskPriorityGlyph(priority: value)
        options.append(
          HaruSelectionOption(
            id: value,
            title: glyph.title,
            taskPriorityGlyph: glyph
          )
        )
      }
      return options
    }

    static func actionPriorityOptions() -> [HaruSelectionOption<Int>] {
      (0...3).map { value in
        let glyph = TaskPriorityGlyph(priority: value)
        return HaruSelectionOption(
          id: value,
          title: glyph.title,
          taskPriorityGlyph: glyph
        )
      }
    }

    static func minimumPriorityTitle(_ value: Int?) -> String {
      guard let value else { return String(localized: "Any") }
      return TaskPriorityGlyph(priority: value).title
    }

    static func actionTitle(_ action: TaskRuleAction, stages: [Stage]) -> String {
      switch action.kind {
      case "move":
        if let stage = stages.first(where: { $0.id == action.destination }) {
          return String(localized: "Move to \(stage.name)")
        }
        return effectTitle("move")
      case "remindAfter":
        return String(localized: "Remind after \(action.minutes ?? 30) min")
      case "duration":
        return String(localized: "Estimate \(action.minutes ?? 30) min")
      case "priority":
        let titles = [
          String(localized: "Clear priority"),
          String(localized: "Low priority"),
          String(localized: "Medium priority"),
          String(localized: "High priority"),
        ]
        if let priority = action.priority, titles.indices.contains(priority) {
          return titles[priority]
        }
        return String(localized: "Set priority")
      default:
        return effectTitle(action.kind)
      }
    }

    static func ruleSummary(_ rule: ProjectRule, stages: [Stage]) -> String {
      guard rule.enabled else { return String(localized: "Paused") }
      return rule.actions.map { actionTitle($0, stages: stages) }
        .joined(separator: ", ")
    }

    static func newAction(_ kind: String, stages: [Stage]) -> TaskRuleAction {
      TaskRuleAction(
        kind: kind,
        destination: kind == "move" ? stages.first?.id : nil,
        priority: kind == "priority" ? 2 : nil,
        minutes: ["duration", "remindAfter"].contains(kind) ? 30 : nil
      )
    }

    static func newRule(trigger: String, stages: [Stage]) -> ProjectRule {
      let initial = ["githubMerged", "githubCompleted"].contains(trigger)
        ? "complete" : "pin"
      return ProjectRule(
        trigger: trigger,
        actions: [newAction(initial, stages: stages)]
      )
    }
  }

  #if os(macOS)

    private final class ProjectRuleHeaderView: NSView {
      private let chevron = NSImageView()
      private let titleLabel = NSTextField(labelWithString: "")
      private let subtitleLabel = NSTextField(labelWithString: "")
      private let button = NSButton()
      private let onToggle: () -> Void

      init(
        title: String,
        subtitle: String,
        expanded: Bool,
        onToggle: @escaping () -> Void
      ) {
        self.onToggle = onToggle
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        chevron.image = NSImage(
          systemSymbolName: expanded ? "chevron.down" : "chevron.right",
          accessibilityDescription: nil
        )
        chevron.symbolConfiguration = .init(
          pointSize: HaruMetrics.smallIconSize,
          weight: .semibold
        )
        chevron.contentTintColor = HaruColors.textTertiary
        chevron.translatesAutoresizingMaskIntoConstraints = false
        chevron.widthAnchor.constraint(equalToConstant: 12).isActive = true
        chevron.setAccessibilityElement(false)

        titleLabel.stringValue = title
        titleLabel.font = HaruTypography.compactControlMedium
        titleLabel.textColor = HaruColors.textPrimary
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setAccessibilityElement(false)
        subtitleLabel.stringValue = subtitle
        subtitleLabel.font = HaruTypography.supporting
        subtitleLabel.textColor = HaruColors.textSecondary
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.setAccessibilityElement(false)

        let labels = NSStackView()
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 2
        labels.translatesAutoresizingMaskIntoConstraints = false
        labels.addArrangedSubview(titleLabel)
        labels.addArrangedSubview(subtitleLabel)

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        row.addArrangedSubview(chevron)
        row.addArrangedSubview(labels)

        addSubview(row)
        NSLayoutConstraint.activate([
          row.leadingAnchor.constraint(equalTo: leadingAnchor),
          row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
          row.topAnchor.constraint(equalTo: topAnchor, constant: 2),
          row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
          heightAnchor.constraint(greaterThanOrEqualToConstant: 30),
        ])

        button.title = ""
        button.isBordered = false
        button.setButtonType(.momentaryChange)
        button.target = self
        button.action = #selector(toggle)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setAccessibilityRole(.button)
        button.setAccessibilityLabel("\(title), \(subtitle)")
        button.setAccessibilityExpanded(expanded)
        addSubview(button)
        NSLayoutConstraint.activate([
          button.leadingAnchor.constraint(equalTo: leadingAnchor),
          button.trailingAnchor.constraint(equalTo: trailingAnchor),
          button.topAnchor.constraint(equalTo: topAnchor),
          button.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
      }

      required init?(coder: NSCoder) {
        fatalError("Programmatic project rule header")
      }

      func updateSubtitle(_ subtitle: String) {
        subtitleLabel.stringValue = subtitle
        button.setAccessibilityLabel("\(titleLabel.stringValue), \(subtitle)")
      }

      @objc private func toggle() { onToggle() }
    }

    private final class ProjectRuleCardView: NSView {
      let content = NSStackView()

      init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 0.5

        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 8
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
          content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
          content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
          content.topAnchor.constraint(equalTo: topAnchor, constant: 10),
          content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
        updateAppearance()
      }

      required init?(coder: NSCoder) {
        fatalError("Programmatic project rule card")
      }

      override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
      }

      private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
          layer?.backgroundColor = HaruColors.primaryTone(opacity: 0.03).cgColor
          layer?.borderColor = HaruColors.borderSubtle.cgColor
        }
      }

      func addFullWidth(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        content.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
      }
    }

    private final class ProjectRuleMinutesField: NSView, NSTextFieldDelegate {
      private let field = NSTextField()
      private let stepper = NSStepper()
      private let message = HaruFieldMessage()
      private let range: ClosedRange<Int>
      private var value: Int
      private let onCommit: (Int) -> Void

      init(
        title: String,
        value: Int,
        range: ClosedRange<Int>,
        step: Int,
        unit: String,
        onCommit: @escaping (Int) -> Void
      ) {
        self.range = range
        self.value = min(max(value, range.lowerBound), range.upperBound)
        self.onCommit = onCommit
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        field.stringValue = "\(self.value)"
        field.font = HaruTypography.input
        field.bezelStyle = .roundedBezel
        field.alignment = .right
        field.delegate = self
        field.target = self
        field.action = #selector(fieldSubmitted)
        field.setAccessibilityLabel(title)
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: 62).isActive = true

        stepper.minValue = Double(range.lowerBound)
        stepper.maxValue = Double(range.upperBound)
        stepper.increment = Double(step)
        stepper.integerValue = self.value
        stepper.valueWraps = false
        stepper.target = self
        stepper.action = #selector(stepperChanged)
        stepper.setAccessibilityLabel(title)

        let unitLabel = NSTextField(labelWithString: unit)
        unitLabel.font = HaruTypography.supporting
        unitLabel.textColor = HaruColors.textSecondary

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 5
        row.translatesAutoresizingMaskIntoConstraints = false
        row.addArrangedSubview(field)
        row.addArrangedSubview(stepper)
        row.addArrangedSubview(unitLabel)

        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 3
        root.translatesAutoresizingMaskIntoConstraints = false
        root.addArrangedSubview(row)
        root.addArrangedSubview(message)
        message.translatesAutoresizingMaskIntoConstraints = false
        message.isHidden = true

        addSubview(root)
        NSLayoutConstraint.activate([
          root.leadingAnchor.constraint(equalTo: leadingAnchor),
          root.trailingAnchor.constraint(equalTo: trailingAnchor),
          root.topAnchor.constraint(equalTo: topAnchor),
          root.bottomAnchor.constraint(equalTo: bottomAnchor),
          heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.compactControlHeight),
        ])
      }

      required init?(coder: NSCoder) {
        fatalError("Programmatic project rule minutes field")
      }

      func controlTextDidChange(_ obj: Notification) {
        if (field.currentEditor() as? NSTextView)?.hasMarkedText() == true { return }
        validate(commit: true, normalize: false)
      }

      func controlTextDidEndEditing(_ obj: Notification) {
        validate(commit: true, normalize: true)
      }

      @objc private func fieldSubmitted() {
        validate(commit: true, normalize: true)
      }

      @objc private func stepperChanged() {
        let next = min(max(stepper.integerValue, range.lowerBound), range.upperBound)
        stepper.integerValue = next
        field.stringValue = "\(next)"
        message.validation = .valid
        if next != value {
          value = next
          onCommit(next)
        }
      }

      private func validate(commit: Bool, normalize: Bool) {
        let raw = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty {
          message.validation = .error(String(localized: "Enter a value."))
          return
        }
        guard let parsed = Int(raw) else {
          message.validation = .error(String(localized: "Enter a whole number."))
          return
        }
        guard range.contains(parsed) else {
          message.validation = .error(
            String(localized: "Must be between \(range.lowerBound) and \(range.upperBound).")
          )
          return
        }
        message.validation = .valid
        if normalize { field.stringValue = "\(parsed)" }
        if commit {
          stepper.integerValue = parsed
          if parsed != value {
            value = parsed
            onCommit(parsed)
          }
        }
      }
    }

    /// Native AppKit editor for project automation rules. Rule order and the
    /// actions array are persisted exactly as edited; the Rust model performs
    /// the ordered evaluation and enforcement.
    final class ProjectRulesEditor: NSStackView {
      private var stages: [Stage]
      private var rules: [ProjectRule]
      private let isEditable: Bool
      private let sourceName: String?
      private let onChange: ([ProjectRule]) -> Void
      private var expandedRuleID: String?
      private var headers = [String: ProjectRuleHeaderView]()
      private var actionAnchors = [String: NSView]()
      private var addRuleAnchor: NSView?
      private var panel: BoardPanel?

      init(
        stages: [Stage],
        rules: [ProjectRule],
        isEditable: Bool = true,
        sourceName: String? = nil,
        onChange: @escaping ([ProjectRule]) -> Void = { _ in }
      ) {
        self.stages = stages
        self.rules = rules
        self.isEditable = isEditable
        self.sourceName = sourceName
        self.onChange = onChange
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 10
        translatesAutoresizingMaskIntoConstraints = false
        reload()
      }

      required init?(coder: NSCoder) {
        fatalError("Programmatic project rules editor")
      }

      override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { closePanel() }
        super.viewWillMove(toWindow: newWindow)
      }

      func update(stages: [Stage], rules: [ProjectRule]) {
        self.stages = stages
        self.rules = rules
        if let id = expandedRuleID, !rules.contains(where: { $0.id == id }) {
          expandedRuleID = nil
        }
        reload()
      }

      private func closePanel() {
        panel?.close()
        panel = nil
      }

      private func addFullWidth(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
      }

      private func reload() {
        closePanel()
        headers.removeAll()
        actionAnchors.removeAll()
        addRuleAnchor = nil
        arrangedSubviews.forEach {
          removeArrangedSubview($0)
          $0.removeFromSuperview()
        }

        let heading = NSTextField(labelWithString: String(localized: "Project rules"))
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.textColor = HaruColors.textPrimary
        addArrangedSubview(heading)

        if let sourceName, !sourceName.isEmpty {
          let note = NSTextField(
            wrappingLabelWithString: String(localized: "Using rules from \(sourceName):")
          )
          note.font = HaruTypography.supporting
          note.textColor = HaruColors.textSecondary
          addFullWidth(note)
        }

        for rule in rules {
          let card = makeRuleCard(rule)
          addFullWidth(card)
        }

        if isEditable {
          let addButton = HaruButton(
            String(localized: "Add rule"),
            systemImage: "plus",
            variant: .ghost,
            scale: .compact
          ) { [weak self] in
            guard let self, let anchor = self.addRuleAnchor else { return }
            self.showAddRuleMenu(from: anchor)
          }
          addButton.isEnabled = rules.count < ProjectRuleSupport.maximumRules
          addButton.toolTip = nil
          addButton.setAccessibilityLabel(String(localized: "Add rule"))
          addRuleAnchor = addButton
          addArrangedSubview(addButton)
        }

        if !rules.isEmpty {
          let footer = NSTextField(
            wrappingLabelWithString: String(
              localized:
                "Rules run from top to bottom. Later rules can override earlier actions. GitHub events require a watched link."
            )
          )
          footer.font = HaruTypography.supporting
          footer.textColor = HaruColors.textSecondary
          addFullWidth(footer)
        }
      }

      private func triggerTitle(for rule: ProjectRule) -> String {
        ProjectRuleSupport.triggerTitle(rule.trigger)
      }

      private func makeRuleCard(_ rule: ProjectRule) -> NSView {
        let card = ProjectRuleCardView()
        let header = ProjectRuleHeaderView(
          title: triggerTitle(for: rule),
          subtitle: ProjectRuleSupport.ruleSummary(rule, stages: stages),
          expanded: expandedRuleID == rule.id
        ) { [weak self] in
          guard let self else { return }
          self.closePanel()
          self.expandedRuleID = self.expandedRuleID == rule.id ? nil : rule.id
          self.reload()
        }
        headers[rule.id] = header
        card.addFullWidth(header)

        guard expandedRuleID == rule.id else { return card }
        if isEditable {
          addEditableControls(for: rule, to: card)
        } else {
          addReadOnlyRows(for: rule, to: card)
        }
        return card
      }

      private func addEditableControls(for rule: ProjectRule, to card: ProjectRuleCardView) {
        let enabled = HaruSwitch(
          title: String(localized: "Enabled"),
          isOn: rule.enabled,
          scale: .compact,
          accent: Kind.tasks.tint
        ) { [weak self] isOn in
          self?.mutateRule(rule.id) { $0.enabled = isOn }
        }
        card.addFullWidth(enabled)

        let triggerSelect = HaruSelect<String>(
          label: String(localized: "When"),
          selection: rule.trigger,
          options: ProjectRuleSupport.triggerSelectionOptions(for: rule),
          variant: .subtle,
          scale: .compact
        ) { [weak self] next in
          self?.mutateRule(rule.id) { $0.trigger = next }
        }
        triggerSelect.translatesAutoresizingMaskIntoConstraints = false
        triggerSelect.widthAnchor.constraint(equalToConstant: 180).isActive = true
        card.addFullWidth(
          HaruPropertyRow(
            label: String(localized: "When"),
            labelWidth: 112,
            content: triggerSelect
          )
        )

        let stageSelect = HaruSelect<String>(
          label: String(localized: "If stage is"),
          selection: rule.stage ?? ProjectRuleSupport.anyStageID,
          options: ProjectRuleSupport.stageSelectionOptions(
            stages: stages,
            includeAny: true
          ),
          variant: .subtle,
          scale: .compact
        ) { [weak self] next in
          self?.mutateRule(rule.id) {
            $0.stage = next == ProjectRuleSupport.anyStageID ? nil : next
          }
        }
        stageSelect.translatesAutoresizingMaskIntoConstraints = false
        stageSelect.widthAnchor.constraint(equalToConstant: 180).isActive = true
        card.addFullWidth(
          HaruPropertyRow(
            label: String(localized: "If stage is"),
            labelWidth: 112,
            content: stageSelect
          )
        )

        let prioritySelect = HaruSelect<Int>(
          label: String(localized: "Minimum priority"),
          selection: rule.minimumPriority ?? 0,
          options: ProjectRuleSupport.minimumPriorityOptions(),
          variant: .subtle,
          scale: .compact
        ) { [weak self] next in
          self?.mutateRule(rule.id) { $0.minimumPriority = next == 0 ? nil : next }
        }
        prioritySelect.translatesAutoresizingMaskIntoConstraints = false
        prioritySelect.widthAnchor.constraint(equalToConstant: 140).isActive = true
        card.addFullWidth(
          HaruPropertyRow(
            label: String(localized: "Minimum priority"),
            labelWidth: 112,
            content: prioritySelect
          )
        )

        for action in rule.actions {
          let actionSelect = HaruSelect<String>(
            label: String(localized: "Then"),
            selection: action.kind,
            options: ProjectRuleSupport.effectSelectionOptions(for: rule, action: action),
            variant: .subtle,
            scale: .compact
          ) { [weak self] next in
            guard let self else { return }
            let destination = next == "move" ? self.stages.first?.id : nil
            self.mutateRule(rule.id) { rule in
              guard let index = rule.actions.firstIndex(where: { $0.id == action.id })
              else { return }
              rule.actions[index].kind = next
              rule.actions[index].destination = destination
              rule.actions[index].priority = next == "priority" ? 2 : nil
              rule.actions[index].minutes = ["duration", "remindAfter"].contains(next)
                ? 30 : nil
            }
          }
          actionSelect.translatesAutoresizingMaskIntoConstraints = false
          actionSelect.widthAnchor.constraint(equalToConstant: 170).isActive = true
          let actionRow = NSStackView()
          actionRow.orientation = .horizontal
          actionRow.alignment = .centerY
          actionRow.spacing = 6
          actionRow.translatesAutoresizingMaskIntoConstraints = false
          let propertyRow = HaruPropertyRow(
            label: String(localized: "Then"),
            labelWidth: 112,
            content: actionSelect
          )
          actionRow.addArrangedSubview(propertyRow)
          if rule.actions.count > 1 {
            let remove = HaruButton(
              "",
              systemImage: "minus.circle",
              variant: .ghost,
              scale: .compact
            ) { [weak self] in
              self?.mutateRule(rule.id) { rule in
                guard rule.actions.count > 1 else { return }
                rule.actions.removeAll { $0.id == action.id }
              }
            }
            remove.toolTip = nil
            remove.setAccessibilityLabel(String(localized: "Remove action"))
            actionRow.addArrangedSubview(remove)
          }
          card.addFullWidth(actionRow)

          if ["duration", "remindAfter"].contains(action.kind) {
            let minutes = ProjectRuleMinutesField(
              title: String(localized: "Minutes"),
              value: action.minutes ?? 30,
              range: 1...1440,
              step: 5,
              unit: String(localized: "min")
            ) { [weak self] next in
              self?.mutateRule(rule.id, rebuild: false) { rule in
                guard let index = rule.actions.firstIndex(where: { $0.id == action.id })
                else { return }
                rule.actions[index].minutes = next
              }
            }
            minutes.widthAnchor.constraint(equalToConstant: 190).isActive = true
            card.addFullWidth(
              HaruPropertyRow(
                label: String(localized: "Minutes"),
                labelWidth: 112,
                content: minutes
              )
            )
          }
          if action.kind == "move" {
            let destination = HaruSelect<String>(
              label: String(localized: "Stage"),
              selection: action.destination,
              options: ProjectRuleSupport.stageSelectionOptions(
                stages: stages,
                includeAny: false
              ),
              variant: .subtle,
              scale: .compact
            ) { [weak self] next in
              self?.mutateRule(rule.id) { rule in
                guard let index = rule.actions.firstIndex(where: { $0.id == action.id })
                else { return }
                rule.actions[index].destination = next
              }
            }
            destination.translatesAutoresizingMaskIntoConstraints = false
            destination.widthAnchor.constraint(equalToConstant: 180).isActive = true
            card.addFullWidth(
              HaruPropertyRow(
                label: String(localized: "Stage"),
                labelWidth: 112,
                content: destination
              )
            )
          }
          if action.kind == "priority" {
            let priority = HaruSelect<Int>(
              label: String(localized: "Priority"),
              selection: action.priority ?? 0,
              options: ProjectRuleSupport.actionPriorityOptions(),
              variant: .subtle,
              scale: .compact
            ) { [weak self] next in
              self?.mutateRule(rule.id) { rule in
                guard let index = rule.actions.firstIndex(where: { $0.id == action.id })
                else { return }
                rule.actions[index].priority = next
              }
            }
            priority.translatesAutoresizingMaskIntoConstraints = false
            priority.widthAnchor.constraint(equalToConstant: 140).isActive = true
            card.addFullWidth(
              HaruPropertyRow(
                label: String(localized: "Priority"),
                labelWidth: 112,
                content: priority
              )
            )
          }
        }

        let available = ProjectRuleSupport.availableEffects(for: rule)
        let addAction = HaruButton(
          String(localized: "Add action"),
          systemImage: "plus",
          variant: .ghost,
          scale: .compact
        ) { [weak self] in
          guard let self, let anchor = self.actionAnchors[rule.id] else { return }
          self.showAddActionMenu(ruleID: rule.id, from: anchor)
        }
        addAction.isEnabled =
          rule.actions.count < ProjectRuleSupport.maximumActions && !available.isEmpty
        addAction.toolTip = nil
        addAction.setAccessibilityLabel(String(localized: "Add action"))
        actionAnchors[rule.id] = addAction
        card.content.addArrangedSubview(addAction)

        if rules.count > 1 {
          let index = rules.firstIndex(where: { $0.id == rule.id }) ?? 0
          let earlier = HaruButton(
            String(localized: "Earlier"),
            systemImage: "arrow.up",
            variant: .ghost,
            scale: .compact
          ) { [weak self] in self?.moveRule(rule.id, by: -1) }
          earlier.isEnabled = index > 0
          earlier.toolTip = nil
          earlier.setAccessibilityLabel(String(localized: "Earlier"))

          let later = HaruButton(
            String(localized: "Later"),
            systemImage: "arrow.down",
            variant: .ghost,
            scale: .compact
          ) { [weak self] in self?.moveRule(rule.id, by: 1) }
          later.isEnabled = index + 1 < rules.count
          later.toolTip = nil
          later.setAccessibilityLabel(String(localized: "Later"))

          let orderRow = NSStackView()
          orderRow.orientation = .horizontal
          orderRow.alignment = .centerY
          orderRow.spacing = 6
          orderRow.translatesAutoresizingMaskIntoConstraints = false
          orderRow.addArrangedSubview(earlier)
          orderRow.addArrangedSubview(later)
          card.addFullWidth(orderRow)
        }

        let delete = HaruButton(
          String(localized: "Delete rule"),
          variant: .destructive,
          scale: .compact
        ) { [weak self] in self?.deleteRule(rule.id) }
        delete.toolTip = nil
        delete.setAccessibilityLabel(String(localized: "Delete rule"))
        card.content.addArrangedSubview(delete)
      }

      private func addReadOnlyRows(for rule: ProjectRule, to card: ProjectRuleCardView) {
        addReadOnlyRow(
          to: card,
          label: String(localized: "When"),
          value: triggerTitle(for: rule)
        )
        let stageName = rule.stage.flatMap { id in
          stages.first(where: { $0.id == id })?.name
        } ?? String(localized: "Any")
        addReadOnlyRow(
          to: card,
          label: String(localized: "If stage is"),
          value: stageName
        )
        addReadOnlyRow(
          to: card,
          label: String(localized: "Minimum priority"),
          value: ProjectRuleSupport.minimumPriorityTitle(rule.minimumPriority)
        )
        for action in rule.actions {
          addReadOnlyRow(
            to: card,
            label: String(localized: "Then"),
            value: ProjectRuleSupport.actionTitle(action, stages: stages)
          )
          if ["duration", "remindAfter"].contains(action.kind) {
            addReadOnlyRow(
              to: card,
              label: String(localized: "Minutes"),
              value: String(localized: "\(action.minutes ?? 30) min")
            )
          }
          if action.kind == "move" {
            let stageName = action.destination.flatMap { id in
              stages.first(where: { $0.id == id })?.name
            } ?? String(localized: "None")
            addReadOnlyRow(
              to: card,
              label: String(localized: "Stage"),
              value: stageName
            )
          }
          if action.kind == "priority" {
            addReadOnlyRow(
              to: card,
              label: String(localized: "Priority"),
              value: TaskPriorityGlyph(priority: action.priority).title
            )
          }
        }
      }

      private func addReadOnlyRow(
        to card: ProjectRuleCardView,
        label: String,
        value: String
      ) {
        let valueLabel = NSTextField(wrappingLabelWithString: value)
        valueLabel.font = HaruTypography.compactControl
        valueLabel.textColor = HaruColors.textPrimary
        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
        card.addFullWidth(
          HaruPropertyRow(label: label, labelWidth: 112, content: valueLabel)
        )
      }

      private func mutateRule(
        _ id: String,
        rebuild: Bool = true,
        _ body: (inout ProjectRule) -> Void
      ) {
        guard let index = rules.firstIndex(where: { $0.id == id }) else { return }
        body(&rules[index])
        let updated = rules[index]
        headers[id]?.updateSubtitle(
          ProjectRuleSupport.ruleSummary(updated, stages: stages)
        )
        onChange(rules)
        if rebuild {
          DispatchQueue.main.async { [weak self] in self?.reload() }
        }
      }

      private func appendRule(trigger: String) {
        guard isEditable, rules.count < ProjectRuleSupport.maximumRules else { return }
        let rule = ProjectRuleSupport.newRule(trigger: trigger, stages: stages)
        rules.append(rule)
        expandedRuleID = rule.id
        onChange(rules)
        reload()
      }

      private func appendAction(ruleID: String, kind: String) {
        guard isEditable,
          let index = rules.firstIndex(where: { $0.id == ruleID }),
          rules[index].actions.count < ProjectRuleSupport.maximumActions,
          ProjectRuleSupport.availableEffects(for: rules[index]).contains(where: { $0.id == kind })
        else { return }
        rules[index].actions.append(
          ProjectRuleSupport.newAction(kind, stages: stages)
        )
        onChange(rules)
        reload()
      }

      private func moveRule(_ id: String, by offset: Int) {
        guard isEditable,
          let index = rules.firstIndex(where: { $0.id == id })
        else { return }
        let destination = index + offset
        guard rules.indices.contains(destination) else { return }
        rules.swapAt(index, destination)
        onChange(rules)
        reload()
      }

      private func deleteRule(_ id: String) {
        guard isEditable else { return }
        rules.removeAll { $0.id == id }
        if expandedRuleID == id { expandedRuleID = nil }
        onChange(rules)
        reload()
      }

      private func showAddRuleMenu(from anchor: NSView) {
        guard isEditable,
          rules.count < ProjectRuleSupport.maximumRules,
          anchor.window != nil
        else { return }
        closePanel()
        let actions = ProjectRuleSupport.triggers.map { trigger in
          BoardAction(trigger.title) { [weak self] in
            self?.appendRule(trigger: trigger.id)
          }
        }
        let host = BoardPanel(actions: actions, width: 240)
        panel = host
        host.closed = { [weak self, weak host] in
          if self?.panel === host { self?.panel = nil }
        }
        host.show(from: anchor, rect: anchor.bounds)
      }

      private func showAddActionMenu(ruleID: String, from anchor: NSView) {
        guard isEditable,
          let index = rules.firstIndex(where: { $0.id == ruleID }),
          rules[index].actions.count < ProjectRuleSupport.maximumActions,
          anchor.window != nil
        else { return }
        let available = ProjectRuleSupport.availableEffects(for: rules[index])
        guard !available.isEmpty else { return }
        closePanel()
        let actions = available.map { effect in
          BoardAction(effect.title) { [weak self] in
            self?.appendAction(ruleID: ruleID, kind: effect.id)
          }
        }
        let host = BoardPanel(actions: actions, width: 240)
        panel = host
        host.closed = { [weak self, weak host] in
          if self?.panel === host { self?.panel = nil }
        }
        host.show(from: anchor, rect: anchor.bounds)
      }
    }

  #else

    private final class ProjectRuleHeaderControl: UIControl {
      private let chevron = UIImageView()
      private let titleLabel = UILabel()
      private let subtitleLabel = UILabel()
      private let onToggle: () -> Void

      init(
        title: String,
        subtitle: String,
        expanded: Bool,
        onToggle: @escaping () -> Void
      ) {
        self.onToggle = onToggle
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = "\(title), \(subtitle)"
        accessibilityValue = expanded
          ? String(localized: "Expanded")
          : String(localized: "Collapsed")

        chevron.image = UIImage(
          systemName: expanded ? "chevron.down" : "chevron.right",
          withConfiguration: UIImage.SymbolConfiguration(
            pointSize: HaruMetrics.smallIconSize,
            weight: .semibold
          )
        )
        chevron.tintColor = HaruColors.textTertiary
        chevron.contentMode = .scaleAspectFit
        chevron.translatesAutoresizingMaskIntoConstraints = false
        chevron.widthAnchor.constraint(equalToConstant: 12).isActive = true
        chevron.isAccessibilityElement = false

        titleLabel.text = title
        titleLabel.font = HaruTypography.compactControlMedium
        titleLabel.textColor = HaruColors.textPrimary
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.isAccessibilityElement = false

        subtitleLabel.text = subtitle
        subtitleLabel.font = HaruTypography.supporting
        subtitleLabel.textColor = HaruColors.textSecondary
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.isAccessibilityElement = false

        let labels = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        labels.axis = .vertical
        labels.alignment = .leading
        labels.spacing = 2
        labels.translatesAutoresizingMaskIntoConstraints = false
        labels.isUserInteractionEnabled = false

        let row = UIStackView(arrangedSubviews: [chevron, labels])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        row.isUserInteractionEnabled = false
        addSubview(row)
        NSLayoutConstraint.activate([
          row.leadingAnchor.constraint(equalTo: leadingAnchor),
          row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
          row.topAnchor.constraint(equalTo: topAnchor, constant: 2),
          row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
          heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.compactControlHeight),
        ])
        addAction(
          UIAction { [weak self] _ in self?.onToggle() },
          for: .touchUpInside
        )
      }

      required init?(coder: NSCoder) {
        fatalError("Programmatic project rule header")
      }

      func updateSubtitle(_ subtitle: String) {
        subtitleLabel.text = subtitle
        accessibilityLabel = "\(titleLabel.text ?? ""), \(subtitle)"
      }
    }

    private final class ProjectRuleCardView: UIView {
      let content = UIStackView()

      init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = HaruColors.primaryTone(opacity: 0.03)
        layer.cornerRadius = 8
        layer.borderWidth = 0.5
        layer.borderColor = HaruColors.borderSubtle.resolvedColor(with: traitCollection).cgColor

        content.axis = .vertical
        content.alignment = .fill
        content.spacing = 8
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
          content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
          content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
          content.topAnchor.constraint(equalTo: topAnchor, constant: 10),
          content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
      }

      required init?(coder: NSCoder) {
        fatalError("Programmatic project rule card")
      }

      override func layoutSubviews() {
        super.layoutSubviews()
        layer.borderColor = HaruColors.borderSubtle.resolvedColor(with: traitCollection).cgColor
      }
    }

    private final class ProjectRuleMinutesField: UIView, UITextFieldDelegate {
      private let field = UITextField()
      private let stepper = UIStepper()
      private let message = HaruFieldMessage()
      private let range: ClosedRange<Int>
      private var value: Int
      private let onCommit: (Int) -> Void

      init(
        title: String,
        value: Int,
        range: ClosedRange<Int>,
        step: Int,
        unit: String,
        onCommit: @escaping (Int) -> Void
      ) {
        self.range = range
        self.value = min(max(value, range.lowerBound), range.upperBound)
        self.onCommit = onCommit
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        field.text = "\(self.value)"
        field.font = HaruTypography.input
        field.borderStyle = .roundedRect
        field.textAlignment = .right
        field.keyboardType = .numberPad
        field.delegate = self
        field.accessibilityLabel = title
        field.addTarget(self, action: #selector(editingChanged), for: .editingChanged)
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: 64).isActive = true

        stepper.minimumValue = Double(range.lowerBound)
        stepper.maximumValue = Double(range.upperBound)
        stepper.stepValue = Double(step)
        stepper.value = Double(self.value)
        stepper.accessibilityLabel = title
        stepper.addTarget(self, action: #selector(stepperChanged), for: .valueChanged)

        let unitLabel = UILabel()
        unitLabel.text = unit
        unitLabel.font = HaruTypography.supporting
        unitLabel.textColor = HaruColors.textSecondary
        unitLabel.adjustsFontForContentSizeCategory = true

        let row = UIStackView(arrangedSubviews: [field, stepper, unitLabel])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false

        let root = UIStackView(arrangedSubviews: [row, message])
        root.axis = .vertical
        root.alignment = .leading
        root.spacing = 3
        root.translatesAutoresizingMaskIntoConstraints = false
        message.translatesAutoresizingMaskIntoConstraints = false
        message.isHidden = true

        addSubview(root)
        NSLayoutConstraint.activate([
          root.leadingAnchor.constraint(equalTo: leadingAnchor),
          root.trailingAnchor.constraint(equalTo: trailingAnchor),
          root.topAnchor.constraint(equalTo: topAnchor),
          root.bottomAnchor.constraint(equalTo: bottomAnchor),
          heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.compactControlHeight),
        ])

        let toolbar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        toolbar.items = [
          UIBarButtonItem(systemItem: .flexibleSpace),
          UIBarButtonItem(
            title: String(localized: "Done"),
            style: .done,
            target: self,
            action: #selector(dismissKeyboard)
          ),
        ]
        field.inputAccessoryView = toolbar
      }

      required init?(coder: NSCoder) {
        fatalError("Programmatic project rule minutes field")
      }

      @objc private func dismissKeyboard() {
        field.resignFirstResponder()
      }

      @objc private func editingChanged() {
        guard field.markedTextRange == nil else { return }
        validate(commit: true, normalize: false)
      }

      func textFieldDidEndEditing(_ textField: UITextField) {
        validate(commit: true, normalize: true)
      }

      @objc private func stepperChanged() {
        let next = min(
          max(Int(stepper.value), range.lowerBound),
          range.upperBound
        )
        stepper.value = Double(next)
        field.text = "\(next)"
        message.validation = .valid
        if next != value {
          value = next
          onCommit(next)
        }
      }

      private func validate(commit: Bool, normalize: Bool) {
        let raw = (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty {
          message.validation = .error(String(localized: "Enter a value."))
          return
        }
        guard let parsed = Int(raw) else {
          message.validation = .error(String(localized: "Enter a whole number."))
          return
        }
        guard range.contains(parsed) else {
          message.validation = .error(
            String(localized: "Must be between \(range.lowerBound) and \(range.upperBound).")
          )
          return
        }
        message.validation = .valid
        if normalize { field.text = "\(parsed)" }
        if commit {
          stepper.value = Double(parsed)
          if parsed != value {
            value = parsed
            onCommit(parsed)
          }
        }
      }
    }

    /// Native UIKit editor for project automation rules. Rule order and the
    /// actions array are persisted exactly as edited; the Rust model performs
    /// the ordered evaluation and enforcement.
    final class ProjectRulesEditor: UIStackView {
      private var stages: [Stage]
      private var rules: [ProjectRule]
      private let isEditable: Bool
      private let sourceName: String?
      private let onChange: ([ProjectRule]) -> Void
      private var expandedRuleID: String?
      private var headers = [String: ProjectRuleHeaderControl]()

      init(
        stages: [Stage],
        rules: [ProjectRule],
        isEditable: Bool = true,
        sourceName: String? = nil,
        onChange: @escaping ([ProjectRule]) -> Void = { _ in }
      ) {
        self.stages = stages
        self.rules = rules
        self.isEditable = isEditable
        self.sourceName = sourceName
        self.onChange = onChange
        super.init(frame: .zero)
        axis = .vertical
        alignment = .fill
        spacing = 10
        translatesAutoresizingMaskIntoConstraints = false
        reload()
      }

      required init(coder: NSCoder) {
        fatalError("Programmatic project rules editor")
      }

      func update(stages: [Stage], rules: [ProjectRule]) {
        self.stages = stages
        self.rules = rules
        if let id = expandedRuleID, !rules.contains(where: { $0.id == id }) {
          expandedRuleID = nil
        }
        reload()
      }

      private func reload() {
        headers.removeAll()
        arrangedSubviews.forEach {
          removeArrangedSubview($0)
          $0.removeFromSuperview()
        }

        let heading = UILabel()
        heading.text = String(localized: "Project rules")
        heading.font = HaruTypography.sectionCaption
        heading.textColor = HaruColors.textPrimary
        heading.adjustsFontForContentSizeCategory = true
        addArrangedSubview(heading)

        if let sourceName, !sourceName.isEmpty {
          let note = UILabel()
          note.text = String(localized: "Using rules from \(sourceName):")
          note.font = HaruTypography.supporting
          note.textColor = HaruColors.textSecondary
          note.numberOfLines = 0
          note.adjustsFontForContentSizeCategory = true
          addArrangedSubview(note)
        }

        for rule in rules {
          addArrangedSubview(makeRuleCard(rule))
        }

        if isEditable {
          let addButton = HaruButton(
            String(localized: "Add rule"),
            systemImage: "plus",
            variant: .ghost,
            scale: .compact
          ) {}
          addButton.isEnabled = rules.count < ProjectRuleSupport.maximumRules
          addButton.accessibilityLabel = String(localized: "Add rule")
          addButton.menu = UIMenu(
            children: ProjectRuleSupport.triggers.map { trigger in
              UIAction(title: trigger.title) { [weak self] _ in
                self?.appendRule(trigger: trigger.id)
              }
            }
          )
          addButton.showsMenuAsPrimaryAction = true
          addArrangedSubview(addButton)
        }

        if !rules.isEmpty {
          let footer = UILabel()
          footer.text = String(
            localized:
              "Rules run from top to bottom. Later rules can override earlier actions. GitHub events require a watched link."
          )
          footer.font = HaruTypography.supporting
          footer.textColor = HaruColors.textSecondary
          footer.numberOfLines = 0
          footer.adjustsFontForContentSizeCategory = true
          addArrangedSubview(footer)
        }
      }

      private func triggerTitle(for rule: ProjectRule) -> String {
        ProjectRuleSupport.triggerTitle(rule.trigger)
      }

      private func makeRuleCard(_ rule: ProjectRule) -> UIView {
        let card = ProjectRuleCardView()
        let header = ProjectRuleHeaderControl(
          title: triggerTitle(for: rule),
          subtitle: ProjectRuleSupport.ruleSummary(rule, stages: stages),
          expanded: expandedRuleID == rule.id
        ) { [weak self] in
          guard let self else { return }
          self.expandedRuleID = self.expandedRuleID == rule.id ? nil : rule.id
          self.reload()
        }
        headers[rule.id] = header
        card.content.addArrangedSubview(header)

        guard expandedRuleID == rule.id else { return card }
        if isEditable {
          addEditableControls(for: rule, to: card)
        } else {
          addReadOnlyRows(for: rule, to: card)
        }
        return card
      }

      private func selectControl<ID: Hashable>(
        label: String,
        selection: ID?,
        options: [HaruSelectionOption<ID>],
        onSelect: @escaping (ID) -> Void
      ) -> HaruSelect<ID> {
        let control = HaruSelect<ID>(
          label: label,
          selection: selection,
          options: options,
          variant: .subtle,
          scale: .compact,
          onSelect: onSelect
        )
        control.translatesAutoresizingMaskIntoConstraints = false
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.widthAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        return control
      }

      private func addEditableControls(for rule: ProjectRule, to card: ProjectRuleCardView) {
        let enabled = HaruSwitch(
          title: String(localized: "Enabled"),
          isOn: rule.enabled,
          scale: .compact,
          accent: Kind.tasks.tint
        ) { [weak self] isOn in
          self?.mutateRule(rule.id) { $0.enabled = isOn }
        }
        card.content.addArrangedSubview(enabled)

        let triggerSelect = selectControl(
          label: String(localized: "When"),
          selection: rule.trigger,
          options: ProjectRuleSupport.triggerSelectionOptions(for: rule)
        ) { [weak self] next in
          self?.mutateRule(rule.id) { $0.trigger = next }
        }
        card.content.addArrangedSubview(
          HaruPropertyRow(
            label: String(localized: "When"),
            labelWidth: 112,
            content: triggerSelect
          )
        )

        let stageSelect = selectControl(
          label: String(localized: "If stage is"),
          selection: rule.stage ?? ProjectRuleSupport.anyStageID,
          options: ProjectRuleSupport.stageSelectionOptions(
            stages: stages,
            includeAny: true
          )
        ) { [weak self] next in
          self?.mutateRule(rule.id) {
            $0.stage = next == ProjectRuleSupport.anyStageID ? nil : next
          }
        }
        card.content.addArrangedSubview(
          HaruPropertyRow(
            label: String(localized: "If stage is"),
            labelWidth: 112,
            content: stageSelect
          )
        )

        let prioritySelect = selectControl(
          label: String(localized: "Minimum priority"),
          selection: rule.minimumPriority ?? 0,
          options: ProjectRuleSupport.minimumPriorityOptions()
        ) { [weak self] next in
          self?.mutateRule(rule.id) { $0.minimumPriority = next == 0 ? nil : next }
        }
        card.content.addArrangedSubview(
          HaruPropertyRow(
            label: String(localized: "Minimum priority"),
            labelWidth: 112,
            content: prioritySelect
          )
        )

        for action in rule.actions {
          let actionSelect = selectControl(
            label: String(localized: "Then"),
            selection: action.kind,
            options: ProjectRuleSupport.effectSelectionOptions(for: rule, action: action)
          ) { [weak self] next in
            guard let self else { return }
            let destination = next == "move" ? self.stages.first?.id : nil
            self.mutateRule(rule.id) { rule in
              guard let index = rule.actions.firstIndex(where: { $0.id == action.id })
              else { return }
              rule.actions[index].kind = next
              rule.actions[index].destination = destination
              rule.actions[index].priority = next == "priority" ? 2 : nil
              rule.actions[index].minutes = ["duration", "remindAfter"].contains(next)
                ? 30 : nil
            }
          }
          card.content.addArrangedSubview(
            HaruPropertyRow(
              label: String(localized: "Then"),
              labelWidth: 112,
              content: actionSelect
            )
          )

          if ["duration", "remindAfter"].contains(action.kind) {
            let minutes = ProjectRuleMinutesField(
              title: String(localized: "Minutes"),
              value: action.minutes ?? 30,
              range: 1...1440,
              step: 5,
              unit: String(localized: "min")
            ) { [weak self] next in
              self?.mutateRule(rule.id, rebuild: false) { rule in
                guard let index = rule.actions.firstIndex(where: { $0.id == action.id })
                else { return }
                rule.actions[index].minutes = next
              }
            }
            card.content.addArrangedSubview(
              HaruPropertyRow(
                label: String(localized: "Minutes"),
                labelWidth: 112,
                content: minutes
              )
            )
          }
          if action.kind == "move" {
            let destination = selectControl(
              label: String(localized: "Stage"),
              selection: action.destination,
              options: ProjectRuleSupport.stageSelectionOptions(
                stages: stages,
                includeAny: false
              )
            ) { [weak self] next in
              self?.mutateRule(rule.id) { rule in
                guard let index = rule.actions.firstIndex(where: { $0.id == action.id })
                else { return }
                rule.actions[index].destination = next
              }
            }
            card.content.addArrangedSubview(
              HaruPropertyRow(
                label: String(localized: "Stage"),
                labelWidth: 112,
                content: destination
              )
            )
          }
          if action.kind == "priority" {
            let priority = selectControl(
              label: String(localized: "Priority"),
              selection: action.priority ?? 0,
              options: ProjectRuleSupport.actionPriorityOptions()
            ) { [weak self] next in
              self?.mutateRule(rule.id) { rule in
                guard let index = rule.actions.firstIndex(where: { $0.id == action.id })
                else { return }
                rule.actions[index].priority = next
              }
            }
            card.content.addArrangedSubview(
              HaruPropertyRow(
                label: String(localized: "Priority"),
                labelWidth: 112,
                content: priority
              )
            )
          }
          if rule.actions.count > 1 {
            let remove = HaruButton(
              String(localized: "Remove action"),
              systemImage: "minus.circle",
              variant: .ghost,
              scale: .compact
            ) { [weak self] in
              self?.mutateRule(rule.id) { rule in
                guard rule.actions.count > 1 else { return }
                rule.actions.removeAll { $0.id == action.id }
              }
            }
            remove.accessibilityLabel = String(localized: "Remove action")
            remove.contentHorizontalAlignment = .leading
            card.content.addArrangedSubview(remove)
          }
        }

        let available = ProjectRuleSupport.availableEffects(for: rule)
        let addAction = HaruButton(
          String(localized: "Add action"),
          systemImage: "plus",
          variant: .ghost,
          scale: .compact
        ) {}
        addAction.isEnabled =
          rule.actions.count < ProjectRuleSupport.maximumActions && !available.isEmpty
        addAction.accessibilityLabel = String(localized: "Add action")
        addAction.menu = UIMenu(
          children: available.map { effect in
            UIAction(title: effect.title) { [weak self] _ in
              self?.appendAction(ruleID: rule.id, kind: effect.id)
            }
          }
        )
        addAction.showsMenuAsPrimaryAction = true
        addAction.contentHorizontalAlignment = .leading
        card.content.addArrangedSubview(addAction)

        if rules.count > 1 {
          let index = rules.firstIndex(where: { $0.id == rule.id }) ?? 0
          let earlier = HaruButton(
            String(localized: "Earlier"),
            systemImage: "arrow.up",
            variant: .ghost,
            scale: .compact
          ) { [weak self] in self?.moveRule(rule.id, by: -1) }
          earlier.isEnabled = index > 0
          earlier.accessibilityLabel = String(localized: "Earlier")

          let later = HaruButton(
            String(localized: "Later"),
            systemImage: "arrow.down",
            variant: .ghost,
            scale: .compact
          ) { [weak self] in self?.moveRule(rule.id, by: 1) }
          later.isEnabled = index + 1 < rules.count
          later.accessibilityLabel = String(localized: "Later")

          let orderRow = UIStackView(arrangedSubviews: [earlier, later])
          orderRow.axis = .horizontal
          orderRow.alignment = .fill
          orderRow.distribution = .fillEqually
          orderRow.spacing = 8
          orderRow.translatesAutoresizingMaskIntoConstraints = false
          card.content.addArrangedSubview(orderRow)
        }

        let delete = HaruButton(
          String(localized: "Delete rule"),
          variant: .destructive,
          scale: .compact
        ) { [weak self] in self?.deleteRule(rule.id) }
        delete.accessibilityLabel = String(localized: "Delete rule")
        delete.contentHorizontalAlignment = .leading
        card.content.addArrangedSubview(delete)
      }

      private func addReadOnlyRows(for rule: ProjectRule, to card: ProjectRuleCardView) {
        addReadOnlyRow(
          to: card,
          label: String(localized: "When"),
          value: triggerTitle(for: rule)
        )
        let stageName = rule.stage.flatMap { id in
          stages.first(where: { $0.id == id })?.name
        } ?? String(localized: "Any")
        addReadOnlyRow(
          to: card,
          label: String(localized: "If stage is"),
          value: stageName
        )
        addReadOnlyRow(
          to: card,
          label: String(localized: "Minimum priority"),
          value: ProjectRuleSupport.minimumPriorityTitle(rule.minimumPriority)
        )
        for action in rule.actions {
          addReadOnlyRow(
            to: card,
            label: String(localized: "Then"),
            value: ProjectRuleSupport.actionTitle(action, stages: stages)
          )
          if ["duration", "remindAfter"].contains(action.kind) {
            addReadOnlyRow(
              to: card,
              label: String(localized: "Minutes"),
              value: String(localized: "\(action.minutes ?? 30) min")
            )
          }
          if action.kind == "move" {
            let stageName = action.destination.flatMap { id in
              stages.first(where: { $0.id == id })?.name
            } ?? String(localized: "None")
            addReadOnlyRow(
              to: card,
              label: String(localized: "Stage"),
              value: stageName
            )
          }
          if action.kind == "priority" {
            addReadOnlyRow(
              to: card,
              label: String(localized: "Priority"),
              value: TaskPriorityGlyph(priority: action.priority).title
            )
          }
        }
      }

      private func addReadOnlyRow(
        to card: ProjectRuleCardView,
        label: String,
        value: String
      ) {
        let valueLabel = UILabel()
        valueLabel.text = value
        valueLabel.font = HaruTypography.compactControl
        valueLabel.textColor = HaruColors.textPrimary
        valueLabel.numberOfLines = 0
        valueLabel.adjustsFontForContentSizeCategory = true
        card.content.addArrangedSubview(
          HaruPropertyRow(label: label, labelWidth: 112, content: valueLabel)
        )
      }

      private func mutateRule(
        _ id: String,
        rebuild: Bool = true,
        _ body: (inout ProjectRule) -> Void
      ) {
        guard let index = rules.firstIndex(where: { $0.id == id }) else { return }
        body(&rules[index])
        let updated = rules[index]
        headers[id]?.updateSubtitle(
          ProjectRuleSupport.ruleSummary(updated, stages: stages)
        )
        onChange(rules)
        if rebuild {
          DispatchQueue.main.async { [weak self] in self?.reload() }
        }
      }

      private func appendRule(trigger: String) {
        guard isEditable, rules.count < ProjectRuleSupport.maximumRules else { return }
        let rule = ProjectRuleSupport.newRule(trigger: trigger, stages: stages)
        rules.append(rule)
        expandedRuleID = rule.id
        onChange(rules)
        reload()
      }

      private func appendAction(ruleID: String, kind: String) {
        guard isEditable,
          let index = rules.firstIndex(where: { $0.id == ruleID }),
          rules[index].actions.count < ProjectRuleSupport.maximumActions,
          ProjectRuleSupport.availableEffects(for: rules[index]).contains(where: { $0.id == kind })
        else { return }
        rules[index].actions.append(
          ProjectRuleSupport.newAction(kind, stages: stages)
        )
        onChange(rules)
        reload()
      }

      private func moveRule(_ id: String, by offset: Int) {
        guard isEditable,
          let index = rules.firstIndex(where: { $0.id == id })
        else { return }
        let destination = index + offset
        guard rules.indices.contains(destination) else { return }
        rules.swapAt(index, destination)
        onChange(rules)
        reload()
      }

      private func deleteRule(_ id: String) {
        guard isEditable else { return }
        rules.removeAll { $0.id == id }
        if expandedRuleID == id { expandedRuleID = nil }
        onChange(rules)
        reload()
      }
    }
  #endif
#endif
