import SwiftUI

struct SearchActions<Record: Entity>: View {
  @ObservedObject var w: Library<Record>
  let onDismiss: () -> Void

  var body: some View {
    #if TASKS
      if let tasks = w as? TaskList {
        TaskFilterPopover(w: tasks, onDismiss: onDismiss)
      } else {
        genericFilters
      }
    #else
      genericFilters
    #endif
  }

  private var genericFilters: some View {
    TaskViewport {
      VStack(alignment: .leading, spacing: 10) {
        filterControls
        if w.filter != SearchFilter() {
          NativePanel("Clear filters") { w.clearViewFilters() }
        }
      }
      .buttonStyle(.haru(.ghost, expand: true))
      .labelStyle(.titleAndIcon)
      .padding(12)
    }
    .environment(\.nativeInspectorControls, true)
    .frame(width: 280, height: min(480, 190 + CGFloat(w.catalog.groups(.search).count) * 48))
  }

  @ViewBuilder private var filterControls: some View {
    let tags = w.catalog.groups(.tag)
    if !tags.isEmpty {
      HaruSelect<String?>(
        label: w.kind.tagTitle, selection: w.filter.tag,
        options: [.init(id: nil, title: "Any \(w.kind.tagSingular)")]
          + tags.map { .init(id: $0.id, title: w.catalog.label($0.id)) },
        searchable: tags.count > 10, expand: true, allowNesting: true
      ) { w.filter.tag = $0 }
      Divider()
    }
    NativePanel([
      .flag(w.kind == .journal ? "Favorites only" : "Pinned only", $w.filter.starred),
      .flag("With attachments", $w.filter.filesOnly)
    ])
    Divider()
    if w.filter.advanced || w.filter.tag != nil || w.filter.rule != nil || w.filter.grouping != nil
    {
      NativePanel("Save as view…") {
        let suggestedName = w.filter.tag.map { w.catalog.label($0) } ?? "Filtered view"
        onDismiss()
        w.editingSearch = CollectionRecord(kind: .search, filter: w.filter, name: suggestedName)
      }
    }
    NativePanel("All filters…") {
      onDismiss()
      w.editingSearch = CollectionRecord(kind: .search, filter: w.filter, name: "")
    }
    let searches = w.catalog.groups(.search)
    if !searches.isEmpty {
      Section("Saved views") {
        ForEach(searches) { record in
          NativeChoice(label: record.name, title: record.name,
            symbol: record.filter?.favorite == true ? "star.fill" : "line.3.horizontal.decrease.circle",
            expand: true, action: {
              guard let filter = record.filter else { return }
              w.openNamedView("search." + record.id, criteria: filter)
            })
        }
        HaruSelect<String>(
          label: "Edit saved views", selection: nil,
          options: searches.map { .init(id: $0.id, title: $0.name) },
          placeholder: "Edit saved views", expand: true, allowNesting: true
        ) { id in
          onDismiss()
          w.editingSearch = searches.first { $0.id == id }
        }
      }
    }
  }
}

#if TASKS
  struct TaskFilterButton: View {
    @ObservedObject var w: TaskList
    @Binding var showFilterPopover: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
      let conditions = w.filterConditions
      let summary = conditions.map(\.label).joined(separator: " · ")
      let active = !conditions.isEmpty || showFilterPopover
      Button {
        showFilterPopover.toggle()
      } label: {
        HStack(spacing: 4) {
          Image(systemName: "line.3.horizontal.decrease.circle")
            .font(.system(size: 15))
          if !conditions.isEmpty {
            Text(verbatim: String(conditions.count))
              .font(.system(size: 11, weight: .medium).monospacedDigit())
              .transition(.opacity)
          }
        }
        .foregroundStyle(active ? Kind.tasks.tint : Color.secondary)
        .frame(width: 46, height: 28)
        .background(Kind.tasks.tint.opacity(active ? 0.10 : 0), in: .rect(cornerRadius: 7))
        .contentShape(Rectangle())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: active)
      }
      .accessibilityLabel("Filters")
      .accessibilityValue(Text(verbatim: summary))
      .haruTooltip("Filters", description: summary.isEmpty ? nil : summary)
      .buttonStyle(.plain)
      .fixedSize()
      .haruAnchoredPopover(
        id: "tasks-filter-popover",
        isPresented: $showFilterPopover
      ) {
        TaskFilterPopover(w: w) { showFilterPopover = false }
      }
    }
  }

  @MainActor struct TaskFilterOptions {
    let w: TaskList
    struct Option: Identifiable {
      let id: String
      let title: String
      var rule: TaskRule?
    }

    var categories: [Option] {
      [
        Option(id: "status", title: "Status"), Option(id: "priority", title: "Priority"),
        Option(id: "tag", title: "Label"), Option(id: "collectionID", title: "List"),
        Option(id: "date", title: "Due date"),
        Option(id: "recurring", title: "Recurrence"), Option(id: "dependencies", title: "Dependencies"),
        Option(id: "starred", title: "Pinned"), Option(id: "filesOnly", title: "With attachments")
      ]
    }

    func values(_ field: String) -> [Option] {
      func choice(_ title: String, _ value: String = "", op: String = "is", exclude: Bool = false) -> Option {
        Option(id: "\(op):\(value):\(exclude)", title: title,
               rule: TaskRule(field: field, op: op, value: value, exclude: exclude))
      }
      switch field {
      case "status":
        var seen = Set<String>()
        return (Stage.standard + w.catalog.groups(.project).flatMap { $0.planning?.stages ?? [] })
          .filter { seen.insert($0.id).inserted }.map { choice($0.name, $0.id) }
      case "priority":
        return [choice("High", "3"), choice("Medium", "2"), choice("Low", "1"), choice("None", op: "empty")]
      case "date":
        return [choice("Overdue", "0", op: "before"), choice("Today", "0"), choice("Tomorrow", "1"),
                choice("This week", "6", op: "through"), choice("No due date", op: "empty")]
      case "recurring":
        return [choice("Recurring"), choice("Non-recurring", exclude: true)]
      case "dependencies":
        return ["blocked", "blocking", "waiting", "available"].map {
          let rule = TaskRule(field: $0)
          return Option(id: $0, title: w.ruleConditionLabel(rule), rule: rule)
        }
      default:
        return w.catalog.groups(field == "tag" ? .tag : .project).map { choice(w.catalog.label($0.id), $0.id) }
      }
    }

    func isSelected(_ option: Option, _ conditions: [TaskList.FilterCondition]) -> Bool {
      if let rule = option.rule {
        return conditions.contains { $0.values.contains { $0.semanticallyEquals(rule) } }
      }
      return conditions.contains { $0.id == option.id }
    }
  }

  struct TaskFilterPopover: View {
    @ObservedObject var w: TaskList
    var onDismiss: (() -> Void)? = nil
    @SwiftUI.State private var category: String?
    @SwiftUI.State private var search = ""
    @Environment(\.dismiss) private var dismiss

    private typealias Option = TaskFilterOptions.Option
    private var choices: TaskFilterOptions { TaskFilterOptions(w: w) }
    private var categories: [Option] { choices.categories }

    private func back() {
      if category == nil { close() }
      else { category = nil; search = "" }
    }

    private func close() {
      if let onDismiss { onDismiss() } else { dismiss() }
    }

    private func select(_ option: Option) {
      if let rule = option.rule {
        w.toggleFilterValue(rule)
      } else if ["starred", "filesOnly"].contains(option.id) {
        w.replaceCondition(option.id)
      } else {
        category = option.id
        search = ""
      }
    }

    private func edit(_ id: String) {
      if ["blocked", "blocking", "waiting", "available"].contains(id) { category = "dependencies" }
      else if categories.contains(where: { $0.id == id }) { category = id }
      else { advanced() }
      search = ""
    }

    private func advanced() {
      close()
      w.editingSearch = CollectionRecord(kind: .search, filter: w.filter.criteriaOnly, name: "")
    }

    var body: some View {
      let options = (category.map(choices.values) ?? categories).filter {
        search.isEmpty || $0.title.localizedStandardContains(search)
      }
      let conditions = w.filterConditions
      let conditionRows = category == nil ? min(3, conditions.count) : 0
      let fixedRows = category == nil ? 2 + conditionRows : 1
      let separators = category == nil ? (conditionRows > 0 ? 2 : 1) : 0
      let available = HaruMetrics.Menu.listHeight - CGFloat(fixedRows) * HaruMetrics.Menu.rowHeight
        - CGFloat(separators) * HaruMetrics.borderWidth - CGFloat(1 + 2 * separators) * HaruMetrics.Menu.searchGap
      return VStack(alignment: .leading, spacing: HaruMetrics.Menu.searchGap) {
        HStack {
          if category != nil {
            HaruButton("Back", systemImage: "chevron.left", action: back).labelStyle(.iconOnly)
          }
          Text(categories.first { $0.id == category }?.title ?? "Filters").font(.headline)
          Spacer()
          Button("Clear all") { w.clearFilterCriteria(); category = nil; search = "" }
            .disabled(!w.hasActiveFilter)
        }.padding(.horizontal, HaruMetrics.Menu.rowInset).frame(height: HaruMetrics.Menu.rowHeight)
        if category == nil && !conditions.isEmpty {
          ScrollView {
            VStack(spacing: 0) {
              ForEach(conditions) { condition in
                HStack {
                  NativeChoice(label: condition.label, title: condition.label, expand: true,
                    action: { edit(condition.id) }).haruTooltip(condition.label)
                  NativeChoice(label: "Remove \(condition.label)", title: "", symbol: "xmark",
                    action: { w.replaceCondition(condition.id) }).frame(width: 28)
                }.padding(.horizontal, HaruMetrics.Menu.rowInset).frame(height: HaruMetrics.Menu.rowHeight)
              }
            }
          }.frame(height: CGFloat(conditionRows) * HaruMetrics.Menu.rowHeight)
          Divider()
        }
        let results = options.map { option in
          PickerResults.Result(id: option.id, title: option.title, detail: nil,
            icon: choices.isSelected(option, conditions) ? "checkmark" : category == nil ? "chevron.right" : nil,
            taskPriorityGlyph: category == "priority" ? TaskPriorityGlyph(priority: Int(option.rule?.value ?? "")) : nil)
        }
        PickerResults(results: results, placeholder: category == nil ? "Add filter" : "Search values",
          empty: "No results", query: $search, escape: back, compact: true,
          listHeight: min(max(HaruMetrics.Menu.rowHeight, available),
            CGFloat(results.count) * HaruMetrics.Menu.rowHeight)) { id in
            if let option = options.first(where: { $0.id == id }) { select(option) }
          }.id(category)
        if category == nil {
          Divider()
          HStack {
            Button("Advanced…", action: advanced)
            Spacer()
            if conditions.count > 1 {
              Text("\(conditions.count) conditions · Match all").foregroundStyle(.secondary)
            }
          }.padding(.horizontal, HaruMetrics.Menu.rowInset).frame(height: HaruMetrics.Menu.rowHeight)
        }
      }
      .buttonStyle(.plain)
      .font(HaruTypography.compactControl)
      .padding(HaruMetrics.Menu.padding)
      .frame(width: HaruMetrics.Menu.width)
      .fixedSize(horizontal: false, vertical: true)
      #if os(macOS)
        .onExitCommand(perform: back)
      #endif
    }
  }

  private struct ViewNameForm: View {
    @ObservedObject var w: TaskList
    var editing: CollectionRecord? = nil
    let close: () -> Void
    @SwiftUI.State private var name = ""

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        Text(editing == nil ? "Save view" : "Rename view").font(.headline)
        if editing == nil {
          Text("Save the current configuration in \(w.viewDestination).")
            .foregroundStyle(.secondary)
        }
        PopoverField(text: $name, placeholder: "View name", submit: commit)
        if let error = w.error { Text(error).foregroundStyle(HaruColors.validationError) }
        HStack {
          Spacer()
          Button("Cancel", action: close).keyboardShortcut(.cancelAction)
          Button(editing == nil ? "Save view" : "Rename", action: commit)
            .keyboardShortcut(.defaultAction)
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
      .padding(14)
      .frame(width: 300)
      .onAppear { name = editing?.name ?? "" }
    }

    private func commit() {
      let success = editing.map { w.renameView($0, to: name) } ?? w.saveView(named: name)
      if success { close() }
    }
  }

  private struct SavedViewSurface<Rows: View>: View {
    let order: [String]
    @ViewBuilder let rows: (SavedMove) -> Rows
    @SwiftUI.State private var session = SavedMove()

    var body: some View {
      Group {
        if order.isEmpty { rows(session) }
        else { CalendarDragSurface { rows(session) } }
      }
        .onChange(of: order) { session.end() }
        .onDisappear { session.end() }
    }
  }

  enum TaskHeaderMetrics {
    static let navigation: CGFloat = 44
    static let strip: CGFloat = 32
  }

  struct TaskViewStrip: View {
    private enum Tab: Hashable {
      case overview
      case tasks(TaskList.ViewIdentity)
    }

    private var selectedTab: Tab { w.showingOverview ? .overview : .tasks(w.activeView) }

    @ObservedObject var w: TaskList
    @SwiftUI.State private var naming = false
    @SwiftUI.State private var editing: CollectionRecord?
    @SwiftUI.State private var conflict: CollectionRecord?
    @SwiftUI.State private var deleting: CollectionRecord?

    var body: some View {
      let records = w.savedViews
      let order = records.map(\.id)
      HStack(spacing: 6) {
        SavedViewSurface(order: order) { reorder in
          ScrollViewReader { proxy in
            ScrollView(.horizontal) {
              HStack(spacing: 4) {
                if w.hasProjectOverview {
                  pill(.overview, String(localized: "Overview"))
                    .haruContextMenu { beside(.overview) }
                }
                pill(.tasks(.defaultView), w.hasProjectOverview ? String(localized: "Tasks") : String(localized: "Default"))
                  .contextMenu {
                    beside(.view(.defaultView))
                    if selectedTab == .tasks(.defaultView) {
                      Button("Save as new view…") { naming = true }
                      Button("Use as default for similar views") { w.useViewAsDefault() }
                      Button("Reset to default") { w.resetView() }
                    }
                  }
                ForEach(records) { record in
                  pill(.tasks(.saved(record.id)), record.name)
                    .haruContextMenu { beside(.view(.saved(record.id))); actions(record) }
                    .savedViewReorder(record.id, name: record.name, session: reorder, order: order) {
                      w.moveView($0, to: record.id)
                    }
                }
                ForEach(w.temporaryViews, id: \.self) { identity in
                  pill(.tasks(identity), String(localized: "Untitled"), temporary: true)
                    .haruContextMenu { beside(.view(identity)) }
                }
                Button(action: w.createTemporaryView) {
                  Image(systemName: "plus").frame(width: 26, height: 26).contentShape(Rectangle())
                }.accessibilityLabel("New view").haruTooltip("New view")
              }
            }
            .scrollIndicators(.hidden)
            .buttonStyle(.plain)
            .font(HaruTypography.compactControl)
            .lineLimit(1)
            .onChange(of: selectedTab, initial: true) { _, id in proxy.scrollTo(id) }
            .onChange(of: w.canSaveView) { proxy.scrollTo(selectedTab) }
            .onChange(of: order) { proxy.scrollTo(selectedTab) }
          }
        }
        if !w.showingOverview { configurationActions }
      }
      .font(HaruTypography.compactControl)
      .buttonStyle(.plain)
      .lineLimit(1)
      .frame(height: TaskHeaderMetrics.strip)
      .onChange(of: selectedTab) { naming = false; conflict = nil }
      .haruAnchoredPopover(id: "tasks-view-name", isPresented: $naming) {
        ViewNameForm(w: w, editing: editing) { naming = false }
      }
      .onChange(of: naming) { if !naming { editing = nil } }
      .onChange(of: w.viewKey) { naming = false }
      .confirmationDialog("This view changed on another device", isPresented: present($conflict),
        titleVisibility: .visible, presenting: conflict) { record in
          Button("Save as new view…") { naming = true }
          Button("Use incoming version") { w.revertView() }
          Button("Replace incoming version", role: .destructive) {
            w.saveView(named: record.name, updating: record, overwrite: true)
          }
        }
      .confirmationDialog("Delete view and discard its changes?", isPresented: present($deleting),
        titleVisibility: .visible, presenting: deleting) { record in
          Button("Delete view", role: .destructive) { w.deleteView(record) }
        }
    }

    @ViewBuilder private var configurationActions: some View {
      if case .temporary = w.activeView {
        Button("Discard", action: w.discardTemporaryView)
        Button("Save view…") { naming = true }
      } else if w.viewModified || w.viewConflict {
        Button("Revert", action: w.revertView)
        Button(w.activeView == .defaultView && w.hasActiveFilter ? "Save as…" : "Save") {
          if let record = w.selectedView {
            if w.viewConflict { conflict = record }
            else { w.saveView(named: record.name, updating: record) }
          } else if w.hasActiveFilter { naming = true }
          else { w.saveDefaultView() }
        }
      }
    }

    private func present(_ record: Binding<CollectionRecord?>) -> Binding<Bool> {
      Binding(get: { record.wrappedValue != nil }, set: { if !$0 { record.wrappedValue = nil } })
    }

    private func pill(_ tab: Tab, _ name: String, temporary: Bool = false) -> some View {
      let selected = tab == selectedTab
      let modified: Bool
      switch tab {
      case .overview: modified = false
      case .tasks(let identity): modified = w.modified(identity)
      }
      return Button {
        switch tab {
        case .overview: w.openProjectOverview()
        case .tasks(let identity): w.activateView(identity)
        }
      } label: {
        HStack(spacing: 5) {
          Text(verbatim: name).italic(temporary)
          if modified { Circle().frame(width: 5, height: 5) }
        }
        .padding(.horizontal, 10).frame(height: 27)
        .background(HaruColors.primaryTone(opacity: selected ? 0.1 : 0), in: Capsule())
        .contentShape(Capsule())
      }
      .accessibilityAddTraits(selected ? .isSelected : [])
      .accessibilityValue(modified ? Text("Unsaved changes") : Text(""))
      .id(tab)
    }

    @ViewBuilder private func beside(_ destination: TaskList.Beside) -> some View {
      #if os(macOS)
      if w.canOpenBeside { Button("Open beside") { w.openBeside(destination) } }
      #endif
    }

    @ViewBuilder private func actions(_ record: CollectionRecord) -> some View {
      Button("Rename…") { editing = record; naming = true }
      Button("Duplicate") { w.duplicateView(record) }
      if selectedTab == .tasks(.saved(record.id)) {
        Button("Save as new view…") { naming = true }
        if w.viewModified { Button("Revert changes", action: w.revertView) }
      }
      Button("Delete view", role: .destructive) { deleting = record }
    }
  }
#endif

extension Library {
  var activeFilterLabels: [String] {
    let w = self
    let f = w.filter
    var result: [String] = []
    if !f.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      result.append("Search: “\(f.text)”")
    }
    if let id = f.collection { result.append(w.catalog.label(id)) }
    if let id = f.tag { result.append("\(w.kind.tagTitle): " + w.catalog.label(id)) }
    if f.filesOnly { result.append("Attachments") }
    if f.starred { result.append(w.kind == .journal ? "Favorites" : "Pinned") }
    if f.titleOnly { result.append("Title only") }
    if let start = f.start {
      result.append("From " + start.formatted(date: .abbreviated, time: .omitted))
    }
    if let end = f.end {
      result.append("Before " + end.formatted(date: .abbreviated, time: .omitted))
    }
    if f.rule != nil { result.append("Conditions") }
    if let sort = f.sort { result.append("By " + sort) }
    if let grouping = f.grouping { result.append(w.kind.groupingDisplayName(grouping)) }
    return result
  }
}

struct ActiveFilters<Record: Entity>: View {
  @ObservedObject var w: Library<Record>
  var body: some View {
    let labels = w.activeFilterLabels
    if !labels.isEmpty {
      HStack {
        Button {
          w.editingSearch = CollectionRecord(kind: .search, filter: w.filter, name: "")
        } label: {
          Label(labels.joined(separator: " · "), systemImage: "line.3.horizontal.decrease")
            .lineLimit(2).multilineTextAlignment(.leading)
        }
        .haruTooltip(String(localized: "Edit filters"), description: labels.joined(separator: " · ")).accessibilityHint("Edit filters")
        Spacer(minLength: 2)
        HaruButton("Clear filters", systemImage: "xmark.circle.fill") {
          w.clearViewFilters()
        }.labelStyle(.iconOnly)
      }.buttonStyle(.plain).font(.callout).foregroundStyle(w.kind.tint)
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(w.kind.tint.opacity(0.08), in: .rect(cornerRadius: 9))
    }
  }
}

#if TASKS
  struct TaskFilterEmptyState: View {
    @ObservedObject var w: TaskList

    var body: some View {
      VStack(spacing: 8) {
        Text("No matching tasks").font(.title3.weight(.medium))
        Text("No tasks match the current filters.").foregroundStyle(.secondary)
        HaruButton("Clear filters") { w.clearFilterCriteria() }
          .buttonStyle(.haru(.secondary, scale: .compact))
      }
    }
  }
#endif
