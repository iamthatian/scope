#if TASKS
  import SwiftUI

  private typealias ListSheetState<T> = SwiftUI.State<T>

  enum ListRenameTarget: Equatable {
    case title(String), sidebar(String)
  }

  struct ListRenameField: View {
    let w: TaskList
    let list: CollectionRecord
    let target: ListRenameTarget
    @Binding var selection: ListRenameTarget?
    @SwiftUI.State private var draft: String
    @SwiftUI.State private var finished = false
    @FocusState private var focused: Bool

    init(w: TaskList, list: CollectionRecord, target: ListRenameTarget, selection: Binding<ListRenameTarget?>) {
      self.w = w
      self.list = list
      self.target = target
      _selection = selection
      _draft = SwiftUI.State(initialValue: list.name)
    }

    var body: some View {
      HStack(spacing: 2) {
        TextField("List name", text: $draft)
          .textFieldStyle(.plain)
          .lineLimit(1)
          .focused($focused)
          .task { focused = true }
          .onSubmit {
            confirm()
          }
          .onKeyPress(.escape) {
            guard !HaruIMEState.hasMarkedText else { return .ignored }
            endEditing(cancel: true)
            return .handled
          }
          .onChange(of: focused) { if !focused { endEditing() } }
          .onDisappear { endEditing() }

        Button(action: confirm) {
          Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(Kind.tasks.tint)
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Confirm rename")
        .haruTooltip("Confirm rename")
      }
      .padding(.leading, 4)
      .background(Kind.tasks.tint.opacity(0.08), in: .rect(cornerRadius: 6))
      .overlay {
        RoundedRectangle(cornerRadius: 6)
          .strokeBorder(Kind.tasks.tint.opacity(0.8), lineWidth: 1)
          .allowsHitTesting(false)
      }
    }

    private func confirm() {
      guard !HaruIMEState.hasMarkedText else { return }
      endEditing()
    }

    private func endEditing(cancel: Bool = false) {
      guard !finished else { return }
      finished = true
      if selection == target { selection = nil }
      guard !cancel, draft != list.name, let current = w.catalog.activeGroup(list.id) else { return }
      w.renameProject(current, to: draft)
    }
  }

  enum ListAppearancePalette {
    static let defaultIcon = "list.bullet"

    /// Explicit outline-to-filled symbol mapping for preserving legacy stored collection icon names.
    private static let filledSymbolMap: [String: String] = [
      "folder": "folder.fill",
      "house": "house.fill",
      "cart": "cart.fill",
      "heart": "heart.fill",
      "book.closed": "book.closed.fill",
      "briefcase": "briefcase.fill",
      "hammer": "hammer.fill",
      "wrench.and.screwdriver": "wrench.and.screwdriver.fill",
      "star": "star.fill",
      "flag": "flag.fill",
      "tray": "tray.fill",
      "creditcard": "creditcard.fill",
      "leaf": "leaf.fill",
      "graduationcap": "graduationcap.fill",
    ]

    static let icons: [(symbol: String, name: String)] = [
      ("list.bullet", String(localized: "List")),
      ("checklist", String(localized: "Checklist")),
      ("folder.fill", String(localized: "Folder")),
      ("house.fill", String(localized: "Home")),
      ("cart.fill", String(localized: "Shopping")),
      ("heart.fill", String(localized: "Heart")),
      ("book.closed.fill", String(localized: "Book")),
      ("briefcase.fill", String(localized: "Briefcase")),
      ("hammer.fill", String(localized: "Hammer")),
      ("wrench.and.screwdriver.fill", String(localized: "Tools")),
      ("laptopcomputer", String(localized: "Laptop")),
      ("sparkles", String(localized: "Sparkles")),
      ("star.fill", String(localized: "Star")),
      ("flag.fill", String(localized: "Flag")),
      ("calendar", String(localized: "Calendar")),
      ("tray.fill", String(localized: "Inbox")),
      ("creditcard.fill", String(localized: "Credit card")),
      ("leaf.fill", String(localized: "Leaf")),
      ("figure.run", String(localized: "Running")),
      ("music.note", String(localized: "Music")),
      ("airplane", String(localized: "Travel")),
      ("graduationcap.fill", String(localized: "Education")),
    ]

    static let colors: [(id: String, name: String, color: Color)] =
      [("default", String(localized: "Default"), .secondary)]
      + HaruPaletteColor.allCases.map { ($0.rawValue, $0.localizedName, $0.color) }

    static func resolvedSymbol(for stored: String?) -> String {
      guard let stored, !stored.isEmpty else { return defaultIcon }
      return filledSymbolMap[stored] ?? stored
    }

    static func color(for key: String?) -> Color {
      guard let key, !key.isEmpty, key != "default" else { return .secondary }
      return HaruPaletteColor(rawValue: key.lowercased())?.color ?? .secondary
    }

    static func colorName(for key: String?) -> String {
      guard let key, !key.isEmpty, key != "default" else { return String(localized: "Default") }
      return HaruPaletteColor(rawValue: key.lowercased())?.localizedName ?? String(localized: "Default")
    }
  }

  extension CollectionRecord {
    var listIconName: String {
      ListAppearancePalette.resolvedSymbol(for: icon)
    }
    var listTintColor: Color {
      ListAppearancePalette.color(for: color)
    }
  }

  /// Shared 3-row × 8-column color palette grid with Default reset, reused across New list and Edit appearance sheets.
  struct ListColorPickerGrid: View {
    @Binding var selectedColor: String?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 8)

    private var isDefault: Bool {
      selectedColor == nil || selectedColor == "default"
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 6) {
          Text("Color")
            .font(HaruTypography.sectionCaption)
            .foregroundStyle(HaruColors.textSecondary)
          Text(ListAppearancePalette.colorName(for: selectedColor))
            .font(.caption.weight(.medium))
            .foregroundStyle(.primary)
          Spacer()
          Button {
            selectedColor = nil
          } label: {
            HStack(spacing: 4) {
              Circle()
                .fill(Color.secondary)
                .frame(width: 8, height: 8)
              Text("Default color")
                .font(.caption)
            }
            .foregroundStyle(isDefault ? .primary : .secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
              isDefault ? HaruColors.surfaceSelected : HaruColors.primaryTone(opacity: 0.04),
              in: Capsule()
            )
          }
          .buttonStyle(.plain)
          .haruTooltip(String(localized: "Use default color"))
          .accessibilityLabel(String(localized: "Default color"))
          .accessibilityAddTraits(isDefault ? .isSelected : [])
        }

        LazyVGrid(columns: columns, spacing: 8) {
          ForEach(HaruPaletteColor.allCases) { swatch in
            let selected = selectedColor?.lowercased() == swatch.rawValue
            Button {
              selectedColor = swatch.rawValue
            } label: {
              ZStack {
                Circle()
                  .fill(swatch.color)
                  .frame(width: 22, height: 22)
                if selected {
                  Circle()
                    .strokeBorder(HaruColors.primaryTone(opacity: 0.85), lineWidth: 2)
                    .frame(width: 28, height: 28)
                }
              }
              .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .haruTooltip(swatch.localizedName)
            .accessibilityLabel(swatch.localizedName)
            .accessibilityAddTraits(selected ? .isSelected : [])
          }
        }
      }
    }
  }

  /// Shared filled collection icon grid reused across New list and Edit appearance sheets.
  struct ListIconPickerGrid: View {
    @Binding var selectedIcon: String?
    let selectedColor: String?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 8)

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        Text("Icon")
          .font(HaruTypography.sectionCaption)
          .foregroundStyle(HaruColors.textSecondary)
        LazyVGrid(columns: columns, spacing: 6) {
          ForEach(ListAppearancePalette.icons, id: \.symbol) { iconOption in
            let symbol = iconOption.symbol
            let active = ListAppearancePalette.resolvedSymbol(for: selectedIcon) == symbol
            Button {
              selectedIcon = symbol == ListAppearancePalette.defaultIcon ? nil : symbol
            } label: {
              Image(systemName: symbol)
                .font(.system(size: 13.5))
                .foregroundStyle(
                  active ? ListAppearancePalette.color(for: selectedColor) : .secondary
                )
                .frame(width: 30, height: 30)
                .background(
                  active ? HaruColors.surfaceSelected : HaruColors.primaryTone(opacity: 0.04),
                  in: RoundedRectangle(cornerRadius: 6)
                )
            }
            .buttonStyle(.plain)
            .haruTooltip(iconOption.name)
            .accessibilityLabel(iconOption.name)
            .accessibilityAddTraits(active ? .isSelected : [])
          }
        }
      }
    }
  }

  /// Flattened hierarchical list entry for pickers (New list parent picker, Move to… picker).
  struct FlattenedListOption: Identifiable {
    let list: CollectionRecord
    let depth: Int
    var id: String { list.id }
  }

  extension Catalog {
    func flattenedLists() -> [FlattenedListOption] {
      var out = [FlattenedListOption]()
      func walk(parentID: String?, depth: Int) {
        for child in listChildren(of: parentID) {
          out.append(FlattenedListOption(list: child, depth: depth))
          walk(parentID: child.id, depth: depth + 1)
        }
      }
      walk(parentID: nil, depth: 0)
      return out
    }
  }

  /// Effortless list creation sheet: requires only a name; icon, color, and parent are optional.
  struct NewListSheet: View {
    @ObservedObject var w: TaskList
    let initialParentID: String?
    let onCreated: (CollectionRecord) -> Void
    @Environment(\.dismiss) private var dismiss

    @ListSheetState private var name = ""
    @ListSheetState private var parentID: String?
    @ListSheetState private var icon: String?
    @ListSheetState private var color: String?
    @FocusState private var nameFocused: Bool

    init(
      w: TaskList,
      initialParentID: String? = nil,
      onCreated: @escaping (CollectionRecord) -> Void
    ) {
      self.w = w
      self.initialParentID = initialParentID
      self.onCreated = onCreated
      _parentID = SwiftUI.State(initialValue: initialParentID)
    }

    private var eligibleParents: [FlattenedListOption] {
      w.catalog.flattenedLists().filter { w.catalog.canCreateChildList(under: $0.list.id) }
    }

    private var canSubmit: Bool {
      !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        && w.catalog.canCreateChildList(under: parentID)
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 16) {
        Text("New list")
          .font(.title3.weight(.semibold))

        VStack(alignment: .leading, spacing: 6) {
          Text("Name")
            .font(HaruTypography.sectionCaption)
            .foregroundStyle(HaruColors.textSecondary)
          HaruTextField(
            title: "Name",
            text: $name,
            placeholder: "List name",
            variant: .form,
            scale: .regular,
            onSubmit: { submit() }
          )
        }

        VStack(alignment: .leading, spacing: 6) {
          Text("Inside")
            .font(HaruTypography.sectionCaption)
            .foregroundStyle(HaruColors.textSecondary)
          let parentOptions: [HaruSelectionOption<String>] =
            [HaruSelectionOption(id: "__root__", title: "No parent (Root)", systemImage: "tray", color: HaruColors.textSecondary)]
            + eligibleParents.map { option in
              HaruSelectionOption(
                id: option.list.id,
                title: String(repeating: "  ", count: option.depth) + option.list.name,
                systemImage: option.list.listIconName,
                color: option.list.listTintColor
              )
            }
          HaruReferencePicker(
            label: "Inside",
            selection: parentID ?? "__root__",
            options: parentOptions,
            placeholder: "No parent (Root)",
            searchPlaceholder: "Search lists…",
            variant: .form,
            scale: .regular,
            popoverID: "new-list-parent",
            expand: true
          ) { chosen in
            parentID = chosen == "__root__" ? nil : chosen
          }
        }

        ListColorPickerGrid(selectedColor: $color)

        ListIconPickerGrid(selectedIcon: $icon, selectedColor: color)

        HStack(spacing: 8) {
          Image(systemName: ListAppearancePalette.resolvedSymbol(for: icon))
            .font(.system(size: 13.5))
            .foregroundStyle(ListAppearancePalette.color(for: color))
            .frame(width: 18)
          Text(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? String(localized: "New list") : name)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .secondary : .primary)
            .lineLimit(1)
          Spacer()
          Text("Preview")
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(HaruColors.primaryTone(opacity: 0.04), in: RoundedRectangle(cornerRadius: 8))

        HStack {
          Spacer()
          HaruButton("Cancel") { dismiss() }
            .keyboardShortcut(.cancelAction)
          HaruButton("Create list") { submit() }
            .buttonStyle(.borderedProminent)
            .tint(Kind.tasks.tint)
            .disabled(!canSubmit)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.top, 4)
      }
      .padding(20)
      #if os(macOS)
        .frame(width: 340)
      #endif
      .onAppear { nameFocused = true }
    }

    private func submit() {
      guard canSubmit else { return }
      if let created = w.createList(named: name, parentID: parentID, icon: icon, color: color) {
        dismiss()
        onCreated(created)
      }
    }
  }

  /// Hierarchical destination picker for moving a list and its entire subtree.
  struct MoveListSheet: View {
    @ObservedObject var w: TaskList
    let list: CollectionRecord
    @Environment(\.dismiss) private var dismiss

    @ListSheetState private var destination: String?

    init(w: TaskList, list: CollectionRecord) {
      self.w = w
      self.list = list
      _destination = SwiftUI.State(initialValue: list.parentID)
    }

    private var options: [FlattenedListOption] {
      w.catalog.flattenedLists()
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 14) {
        Text("Move “\(list.name)”")
          .font(.title3.weight(.semibold))

        ScrollView {
          VStack(alignment: .leading, spacing: 2) {
            destinationRow(id: nil, title: "Top level (Root)", icon: "tray", color: .secondary, depth: 0, enabled: true)
            ForEach(options) { option in
              let enabled = w.catalog.canMoveList(list.id, to: option.list.id)
              destinationRow(
                id: option.list.id,
                title: option.list.name,
                icon: option.list.listIconName,
                color: option.list.listTintColor,
                depth: option.depth + 1,
                enabled: enabled
              )
            }
          }
        }
        .frame(maxHeight: 280)

        HStack {
          Spacer()
          HaruButton("Cancel") { dismiss() }
            .buttonStyle(.haru(.secondary, scale: .compact))
            .keyboardShortcut(.cancelAction)
          HaruButton("Move") {
            if w.moveList(list, to: destination) {
              dismiss()
            }
          }
          .buttonStyle(.haru(.primary, scale: .compact))
          .disabled(destination == list.parentID || !w.catalog.canMoveList(list.id, to: destination))
          .keyboardShortcut(.defaultAction)
        }
      }
      .padding(20)
      #if os(macOS)
        .frame(width: 340)
      #endif
    }

    @ViewBuilder
    private func destinationRow(
      id: String?, title: String, icon: String, color: Color, depth: Int, enabled: Bool
    ) -> some View {
      let selected = destination == id
      Button {
        if enabled { destination = id }
      } label: {
        HStack(spacing: 8) {
          Image(systemName: icon)
            .font(.system(size: 13))
            .foregroundStyle(enabled ? color : HaruColors.secondaryTone(opacity: 0.4))
            .frame(width: 16)
          Text(title)
            .font(.system(size: 13))
            .foregroundStyle(enabled ? Color.primary : HaruColors.secondaryTone(opacity: 0.45))
            .lineLimit(1)
          Spacer()
          if selected {
            Image(systemName: "checkmark")
              .font(.caption.weight(.semibold))
              .foregroundStyle(Kind.tasks.tint)
          }
        }
        .padding(.leading, CGFloat(depth) * 14 + 8)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .background(
          selected ? Kind.tasks.tint.opacity(0.12) : Color.clear,
          in: RoundedRectangle(cornerRadius: 6)
        )
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .haruTooltip(title)
      .disabled(!enabled)
    }
  }

  /// Sheet for picking a list's icon and color.
  struct ListAppearanceSheet: View {
    @ObservedObject var w: TaskList
    let list: CollectionRecord
    @Environment(\.dismiss) private var dismiss

    @ListSheetState private var icon: String?
    @ListSheetState private var color: String?

    init(w: TaskList, list: CollectionRecord) {
      self.w = w
      self.list = list
      _icon = SwiftUI.State(initialValue: list.icon)
      _color = SwiftUI.State(initialValue: list.color)
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 16) {
        HStack(spacing: 10) {
          Image(systemName: ListAppearancePalette.resolvedSymbol(for: icon))
            .font(.title3)
            .foregroundStyle(ListAppearancePalette.color(for: color))
          Text(list.name)
            .font(.title3.weight(.semibold))
            .lineLimit(1)
        }

        ListColorPickerGrid(selectedColor: $color)

        ListIconPickerGrid(selectedIcon: $icon, selectedColor: color)

        HStack {
          Spacer()
          HaruButton("Cancel") { dismiss() }
            .keyboardShortcut(.cancelAction)
          HaruButton("Save") {
            if w.updateListAppearance(list, icon: icon, color: color) {
              dismiss()
            }
          }
          .buttonStyle(.borderedProminent)
          .tint(Kind.tasks.tint)
          .keyboardShortcut(.defaultAction)
        }
      }
      .padding(20)
      #if os(macOS)
        .frame(width: 340)
      #endif
    }
  }

  /// Confirmation sheet for archiving or deleting a parent list that contains active sublists.
  struct ListSubtreeDispositionSheet: View {
    @ObservedObject var w: TaskList
    let list: CollectionRecord
    @Environment(\.dismiss) private var dismiss

    @ListSheetState private var disposition = "subtree"

    private var descendantCount: Int {
      w.catalog.listDescendantIDs(of: list.id).count
    }

    private var taskCount: Int {
      let ids = w.catalog.listSubtreeIDs(of: list.id)
      return w.items.filter { !$0.trashed && $0.collectionID.map(ids.contains) == true }.count
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 14) {
        Text("Move \(list.name) to Trash?")
          .font(.title3.weight(.semibold))

        Text(
          "This list contains \(descendantCount) \(descendantCount == 1 ? "sublist" : "sublists") and \(taskCount) \(taskCount == 1 ? "task" : "tasks")."
        )
        .font(.callout)
        .foregroundStyle(.secondary)

        VStack(alignment: .leading, spacing: 8) {
          optionRow(
            value: "subtree",
            title: "Move list and all its contents to Trash"
          )
          optionRow(
            value: "promoteChildren",
            title: "Move list and its direct tasks to Trash, keeping sublists"
          )
        }

        HStack {
          Spacer()
          HaruButton("Cancel") { dismiss() }
            .keyboardShortcut(.cancelAction)
          HaruButton("Move to Trash", role: .destructive) {
            _ = w.deleteProject(list, disposition: disposition)
            dismiss()
          }
          .buttonStyle(.borderedProminent)
          .tint(HaruColors.destructive)
          .keyboardShortcut(.defaultAction)
        }
        .padding(.top, 4)
      }
      .padding(20)
      #if os(macOS)
        .frame(width: 380)
      #endif
    }

    @ViewBuilder
    private func optionRow(value: String, title: String) -> some View {
      let selected = disposition == value
      Button {
        disposition = value
      } label: {
        HStack(spacing: 10) {
          Image(systemName: selected ? "largecircle.fill.circle" : "circle")
            .foregroundStyle(selected ? Kind.tasks.tint : .secondary)
          Text(title)
            .font(.callout)
            .foregroundStyle(.primary)
            .multilineTextAlignment(.leading)
          Spacer()
        }
        .padding(10)
        .background(
          selected ? Kind.tasks.tint.opacity(0.08) : HaruColors.primaryTone(opacity: 0.03),
          in: RoundedRectangle(cornerRadius: 8)
        )
      }
      .buttonStyle(.plain)
      .haruTooltip(title)
    }
  }

  /// Dedicated List Settings sheet holding behavioral configuration (Workflow, Task ordering, Recurrence, Rules).
  struct ListSettingsSheet: View {
    @ObservedObject var w: TaskList
    let list: CollectionRecord
    @Environment(\.dismiss) private var dismiss

    @ListSheetState private var plan: ProjectPlan
    @ListSheetState private var sequential: Bool
    @ListSheetState private var showingWorkflowEditor = false
    @ListSheetState private var pendingWorkflowToggle: Bool?
    @ListSheetState private var identifiersEnabled: Bool
    @ListSheetState private var prefix: String
    @ListSheetState private var showIdentifiers: Bool
    @ListSheetState private var identifierError: String?
    @ListSheetState private var inheritIdentifiers: Bool
    @ListSheetState private var inheritWorkflow: Bool
    @ListSheetState private var inheritSequential: Bool
    @ListSheetState private var inheritRules: Bool

    init(w: TaskList, list: CollectionRecord) {
      self.w = w
      self.list = list
      var initialPlan = list.planning ?? ProjectPlan()
      if list.planning == nil {
        initialPlan.workflowEnabled = false
        initialPlan.workflowScheme = nil
      }
      _plan = SwiftUI.State(initialValue: initialPlan)
      _sequential = SwiftUI.State(initialValue: list.sequential == true)
      let words = list.name.uppercased().split { !$0.isASCII || !$0.isLetter }
      let suggestion = words.count > 1 ? String(words.compactMap(\.first).prefix(5))
        : String(words.first?.prefix(3) ?? "")
      _prefix = SwiftUI.State(initialValue: list.identifierPrefixes?.first
        ?? (suggestion.isEmpty ? "TASK" : suggestion))
      _identifiersEnabled = SwiftUI.State(initialValue: list.identifierPrefixes != nil
        && list.identifiersDisabled != true)
      _showIdentifiers = SwiftUI.State(initialValue: list.showIdentifiers ?? (list.identifierPrefixes == nil))
      let inherit = list.inheritSettings
      _inheritIdentifiers = SwiftUI.State(initialValue: inherit?.identifiers == true)
      _inheritWorkflow = SwiftUI.State(initialValue: inherit?.workflow == true)
      _inheritSequential = SwiftUI.State(initialValue: inherit?.sequential == true)
      _inheritRules = SwiftUI.State(initialValue: inherit?.rules == true)
    }

    private var parentList: CollectionRecord? {
      list.parentID.flatMap { w.catalog.activeGroup($0) }
    }

    private func inheritedSource(for setting: Catalog.InheritableListSetting) -> CollectionRecord? {
      list.parentID.flatMap { w.catalog.effectiveProject(for: $0, setting: setting) } ?? parentList
    }

    private func currentInheritance() -> ListInheritance? {
      guard parentList != nil else { return nil }
      let value = ListInheritance(
        identifiers: inheritIdentifiers ? true : nil,
        workflow: inheritWorkflow ? true : nil,
        sequential: inheritSequential ? true : nil,
        rules: inheritRules ? true : nil
      )
      return value.isEmpty ? nil : value
    }

    private func saveIdentifiers() -> Bool {
      guard var latest = w.catalog.activeGroup(list.id) else { return false }
      latest.inheritSettings = currentInheritance()
      if !(parentList != nil && inheritIdentifiers) {
        if identifiersEnabled {
          guard prefix.range(of: #"^[A-Z][A-Z0-9]{0,9}$"#, options: .regularExpression) != nil else {
            identifierError = "Use 1–10 letters or digits, starting with a letter."
            return false
          }
          latest.identifierPrefixes = [prefix] + (latest.identifierPrefixes ?? []).filter { $0 != prefix }
          latest.identifiersDisabled = nil
          latest.showIdentifiers = showIdentifiers
        } else if latest.identifierPrefixes != nil {
          latest.identifiersDisabled = true
        }
      }
      if latest == w.catalog.activeGroup(list.id) { return true }
      guard w.saveGroup(latest) else {
        identifierError = w.error ?? "Could not save task identifiers."
        return false
      }
      return true
    }

    private func persist() {
      guard var latest = w.catalog.activeGroup(list.id) else { return }
      latest.planning = plan
      latest.sequential = sequential ? true : nil
      latest.inheritSettings = currentInheritance()
      _ = w.saveGroup(latest)
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        HStack {
          VStack(alignment: .leading, spacing: 2) {
            Text("List settings")
              .font(.title3.weight(.semibold))
            Text(list.name)
              .font(.caption)
              .foregroundStyle(.secondary)
            TaskCreatedDate(date: list.created)
          }
          Spacer()
          HaruButton("Done") { if saveIdentifiers() { dismiss() } }
            .buttonStyle(.borderedProminent)
            .tint(Kind.tasks.tint)
            .controlSize(.small)
        }
        .padding(18)
        Divider().opacity(0.5)

        ScrollView {
          VStack(alignment: .leading, spacing: 18) {
            settingsSection("Task naming", subtitle: "Give tasks a prefix and number, like ABC-123.") {
              VStack(alignment: .leading, spacing: 8) {
                if let parent = parentList {
                  Toggle("Inherit from \(parent.name)", isOn: $inheritIdentifiers)
                }
                if let parent = parentList, inheritIdentifiers {
                  let source = inheritedSource(for: .identifiers) ?? parent
                  if source.identifiersDisabled != true, let p = source.identifierPrefixes?.first {
                    Text(verbatim: "Using \(p)-1, \(p)-2, \(p)-3 from \(source.name)\(source.showIdentifiers == true ? "" : " (hidden in lists)")")
                      .font(.caption.monospacedDigit())
                      .foregroundStyle(.secondary)
                  } else {
                    Text("Task identifiers are off in \(source.name).")
                      .font(.caption)
                      .foregroundStyle(.secondary)
                  }
                } else {
                  Toggle("Enable task identifiers", isOn: $identifiersEnabled)
                  if identifiersEnabled {
                    HStack {
                      Text("Prefix")
                      TextField("Prefix", text: $prefix)
                        .textFieldStyle(.roundedBorder).frame(width: 104)
                        .onChange(of: prefix) { prefix = prefix.uppercased() }
                      if !prefix.isEmpty {
                        Text(verbatim: "\(prefix)-1, \(prefix)-2, \(prefix)-3")
                          .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                      }
                    }
                  }
                  Toggle("Show task IDs in lists and boards", isOn: Binding(
                    get: { identifiersEnabled && showIdentifiers },
                    set: { showIdentifiers = $0 }
                  ))
                  .disabled(!identifiersEnabled)
                }
                if let identifierError {
                  Text(identifierError).font(.caption).foregroundStyle(HaruColors.validationError)
                }
              }
              .font(.callout)
            }
            // Workflow scheme
            settingsSection("Workflow scheme", subtitle: "Controls the lifecycle of tasks in this list.") {
              VStack(alignment: .leading, spacing: 8) {
                if let parent = parentList {
                  Toggle("Inherit from \(parent.name)", isOn: $inheritWorkflow)
                    .font(.callout)
                    .onChange(of: inheritWorkflow) { persist() }
                }
                if let parent = parentList, inheritWorkflow {
                  let source = inheritedSource(for: .workflow) ?? parent
                  if let stages = w.catalog.effectiveWorkflowStages(for: source.id) {
                    Text("\(stages.filter { !$0.hidden }.count) visible stages from \(source.name)")
                      .font(.caption)
                      .foregroundStyle(.secondary)
                  } else {
                    Text("None (from \(source.name)) — Clicking a task circle toggles completion.")
                      .font(.caption)
                      .foregroundStyle(.secondary)
                  }
                } else {
                  HaruSegmentedControl(
                    segments: [
                      .init(false, title: String(localized: "None")),
                      .init(true, title: String(localized: "Workflow")),
                    ],
                    selection: Binding(
                      get: { plan.hasWorkflow },
                      set: { next in
                        guard next != plan.hasWorkflow else { return }
                        let affected = affectedTasksForWorkflowChange()
                        if affected.total > 0 {
                          pendingWorkflowToggle = next
                        } else {
                          applyWorkflowToggle(enabled: next)
                        }
                      }
                    ),
                    expand: true
                  )
                  .accessibilityElement(children: .contain)
                  .accessibilityLabel("Workflow scheme")
                  if plan.hasWorkflow {
                    HStack {
                      Text("\(plan.stages.filter { !$0.hidden }.count) visible stages — Clicking a task circle opens the status picker.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                      Spacer()
                      HaruButton("Configure stages…") {
                        showingWorkflowEditor = true
                      }
                      .controlSize(.small)
                    }
                  } else {
                    Text("Incomplete · Complete — Clicking a task circle toggles completion.")
                      .font(.caption)
                      .foregroundStyle(.secondary)
                  }
                }
              }
            }

            // Execution order (Parallel vs Sequential)
            settingsSection("Execution order", subtitle: "Sequential mode makes only the first incomplete task available at a time.") {
              VStack(alignment: .leading, spacing: 8) {
                if let parent = parentList {
                  Toggle("Inherit from \(parent.name)", isOn: $inheritSequential)
                    .font(.callout)
                    .onChange(of: inheritSequential) { persist() }
                }
                if let parent = parentList, inheritSequential {
                  let source = inheritedSource(for: .sequential) ?? parent
                  Text("\(source.sequential == true ? "Sequential" : "Parallel") (from \(source.name))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else {
                  HaruSegmentedControl(
                    segments: [.init(false, title: "Parallel"), .init(true, title: "Sequential")],
                    selection: $sequential,
                    expand: true
                  )
                  .accessibilityElement(children: .contain)
                  .accessibilityLabel("Execution order")
                  .onChange(of: sequential) { persist() }
                }
              }
            }

            // Recurrence
            settingsSection("Recurrence", subtitle: "Repeat this list and reset its tasks on a schedule.") {
              HStack {
                Text(list.recurrence != nil ? "Repeating" : "Off")
                  .font(.callout)
                  .foregroundStyle(list.recurrence != nil ? .primary : .secondary)
                Spacer()
                HaruButton(list.recurrence != nil ? "Edit recurrence…" : "Set up recurrence…") {
                  guard saveIdentifiers() else { return }
                  dismiss()
                  w.repeatProject = w.catalog.activeGroup(list.id) ?? list
                }
                .controlSize(.small)
              }
            }

            // Rules & behavior
            settingsSection("Rules", subtitle: "List-specific automation and planning behavior.") {
              VStack(alignment: .leading, spacing: 10) {
                if let parent = parentList {
                  Toggle("Inherit from \(parent.name)", isOn: $inheritRules)
                    .onChange(of: inheritRules) { persist() }
                }
                if let parent = parentList, inheritRules {
                  let source = inheritedSource(for: .rules) ?? parent
                  let inheritedPlan = source.planning ?? ProjectPlan()
                  let scaleLabel = inheritedPlan.scale == "Fibonacci" ? "Fibonacci (1–13)" : "Linear (1–5)"
                  let leadLabel = (inheritedPlan.deadlineLead ?? 0) == 0 ? "Off" : "\(inheritedPlan.deadlineLead ?? 0)d"
                  VStack(alignment: .leading, spacing: 4) {
                    Text("Using rules from \(source.name):")
                    Text("• Focus timer on In progress: \(inheritedPlan.startFocus ? "On" : "Off")")
                    Text("• Move to Todo when unblocked: \(inheritedPlan.readyOnUnblock ? "On" : "Off")")
                    Text("• Estimate scale: \(scaleLabel) · Deadline lead: \(leadLabel)")
                  }
                  .font(.caption)
                  .foregroundStyle(.secondary)
                } else {
                  Toggle("Start focus timer when entering In progress", isOn: $plan.startFocus)
                    .onChange(of: plan.startFocus) { persist() }
                  Toggle("Move task to Todo when blockers finish", isOn: $plan.readyOnUnblock)
                    .onChange(of: plan.readyOnUnblock) { persist() }
                  HStack {
                    Text("Estimate scale")
                    Spacer()
                    HaruSelect(
                      label: "Estimate scale",
                      selection: plan.scale ?? "Linear",
                      options: [
                        HaruSelectionOption(id: "Linear", title: "Linear (1–5)"),
                        HaruSelectionOption(id: "Fibonacci", title: "Fibonacci (1–13)"),
                      ],
                      variant: .subtle,
                      scale: .compact,
                      popoverID: "project-estimate-scale"
                    ) { next in
                      plan.scale = next == "Linear" ? nil : next
                      persist()
                    }
                  }
                  HStack {
                    Text("Deadline lead in Today")
                    Spacer()
                    HaruSelect(
                      label: "Deadline lead in Today", selection: plan.deadlineLead ?? 0,
                      options: (0...7).map { .init(id: $0, title: $0 == 0 ? "Off" : "\($0)d") }
                    ) { days in
                      plan.deadlineLead = days == 0 ? nil : days
                      persist()
                    }
                  }
                }
              }
              .font(.callout)
            }
          }
          .padding(18)
        }
      }
      #if os(macOS)
        .frame(width: 440, height: 480)
      #endif
      .sheet(isPresented: $showingWorkflowEditor) {
        WorkflowEditorSheet(w: w, list: list, plan: $plan, onSave: persist).haruTooltipHost()
      }
      .alert(
        pendingWorkflowToggle == true
          ? String(localized: "Enable workflow scheme?")
          : String(localized: "Disable workflow scheme?"),
        isPresented: Binding(
          get: { pendingWorkflowToggle != nil },
          set: { if !$0 { pendingWorkflowToggle = nil } }
        )
      ) {
        Button("Cancel", role: .cancel) { pendingWorkflowToggle = nil }
        Button(pendingWorkflowToggle == true ? String(localized: "Enable workflow") : String(localized: "Disable workflow")) {
          if let next = pendingWorkflowToggle {
            applyWorkflowToggle(enabled: next)
          }
          pendingWorkflowToggle = nil
        }
      } message: {
        let counts = affectedTasksForWorkflowChange()
        if pendingWorkflowToggle == true {
          let defaultOpen = (plan.stages.first { $0.category == "ready" } ?? Stage.standard[1]).name
          let defaultDone = (plan.stages.first { $0.category == "done" } ?? Stage.standard[5]).name
          Text(String(localized: "\(counts.incomplete) incomplete tasks → \(defaultOpen)\n\(counts.completed) completed tasks → \(defaultDone)\n\nTask IDs, deadlines, subtasks, and completion history are preserved."))
        } else {
          let canceledNote = counts.canceled > 0
            ? String(localized: "\n\(counts.canceled) canceled tasks remain canceled without workflow status.")
            : ""
          Text(String(localized: "\(counts.incomplete) open tasks → Incomplete\n\(counts.completed) completed tasks → Complete\(canceledNote)\n\nTask IDs, deadlines, subtasks, and completion history are preserved."))
        }
      }
    }

    private func affectedTasksForWorkflowChange() -> (incomplete: Int, completed: Int, canceled: Int, total: Int) {
      let tasks = w.items.filter { !$0.trashed && $0.collectionID == list.id }
      var incomplete = 0
      var completed = 0
      var canceled = 0
      for task in tasks {
        if task.completed != nil { completed += 1 }
        else if task.canceled != nil { canceled += 1 }
        else { incomplete += 1 }
      }
      return (incomplete, completed, canceled, tasks.count)
    }

    private func applyWorkflowToggle(enabled: Bool) {
      plan.workflowEnabled = enabled
      plan.workflowScheme = enabled ? (plan.workflowScheme ?? "development") : nil
      if enabled && plan.stages.isEmpty {
        plan.stages = Stage.standard
      }
      persist()
    }

    @ViewBuilder
    private func settingsSection<Content: View>(
      _ title: String, subtitle: String, @ViewBuilder content: () -> Content
    ) -> some View {
      VStack(alignment: .leading, spacing: 8) {
        Text(title)
          .font(.callout.weight(.semibold))
        Text(subtitle)
          .font(.caption)
          .foregroundStyle(.secondary)
        content()
          .padding(.top, 2)
      }
    }
  }

  /// Compact workflow stage editor used inside List Settings.
  private struct WorkflowEditorSheet: View {
    @ObservedObject var w: TaskList
    let list: CollectionRecord
    @Binding var plan: ProjectPlan
    let onSave: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
      VStack(alignment: .leading, spacing: 14) {
        HStack {
          Text("Workflow stages")
            .font(.headline)
          Spacer()
          HaruButton("Done") {
            onSave()
            dismiss()
          }
          .buttonStyle(.borderedProminent)
          .tint(Kind.tasks.tint)
          .controlSize(.small)
        }
        ScrollView {
          VStack(alignment: .leading, spacing: 8) {
            ForEach($plan.stages) { $stage in
              HStack(spacing: 8) {
                TextField("Stage name", text: $stage.name)
                  .textFieldStyle(.roundedBorder)
                Text(stage.category.capitalized)
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .frame(width: 68, alignment: .leading)
                Toggle("Hide", isOn: $stage.hidden)
                  .labelsHidden()
                  .haruTooltip(String(localized: "Hide stage from board"))
              }
            }
          }
        }
        .frame(maxHeight: 280)
        Button {
          plan.stages.insert(
            Stage(name: "New stage", category: "started", color: "blue"),
            at: max(0, plan.stages.count - 2)
          )
        } label: {
          Label("Add stage", systemImage: "plus")
            .font(.callout)
        }
        .buttonStyle(.plain)
        .haruTooltip(String(localized: "Add stage"))
        .foregroundStyle(Kind.tasks.tint)
      }
      .padding(18)
      #if os(macOS)
        .frame(width: 380)
      #endif
    }
  }
#endif
