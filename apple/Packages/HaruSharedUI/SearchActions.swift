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
    ScrollView {
      VStack(alignment: .leading, spacing: 10) {
        filterControls
        if w.filter != SearchFilter() {
          HaruButton("Clear filters") { w.clearViewFilters() }
        }
      }
      .buttonStyle(.haru(.ghost, expand: true))
      .labelStyle(.titleAndIcon)
      .padding(12)
    }
    .frame(width: 280)
    .frame(maxHeight: 480)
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
    HaruButton(
      w.kind == .journal ? "Favorites only" : "Pinned only",
      systemImage: w.filter.starred ? "checkmark.circle.fill" : "star"
    ) { w.filter.starred.toggle() }
    HaruButton(
      "With attachments", systemImage: w.filter.filesOnly ? "checkmark.circle.fill" : "paperclip"
    ) { w.filter.filesOnly.toggle() }
    Divider()
    if w.filter.advanced || w.filter.tag != nil || w.filter.rule != nil || w.filter.grouping != nil
    {
      HaruButton("Save as view…", systemImage: "bookmark") {
        let suggestedName = w.filter.tag.map { w.catalog.label($0) } ?? "Filtered view"
        onDismiss()
        w.editingSearch = CollectionRecord(kind: .search, filter: w.filter, name: suggestedName)
      }
    }
    HaruButton("All filters…") {
      onDismiss()
      w.editingSearch = CollectionRecord(kind: .search, filter: w.filter, name: "")
    }
    let searches = w.catalog.groups(.search)
    if !searches.isEmpty {
      Section("Saved views") {
        ForEach(searches) { record in
          HaruButton(
            verbatim: record.name,
            systemImage: record.filter?.favorite == true
              ? "star.fill" : "line.3.horizontal.decrease.circle"
          ) {
            guard let f = record.filter else { return }
            w.openNamedView("search." + record.id, criteria: f)
          }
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

  struct TaskFilterPopover: View {
    @ObservedObject var w: TaskList
    var onDismiss: (() -> Void)? = nil
    @SwiftUI.State private var naming = false
    @SwiftUI.State private var category: String?
    @SwiftUI.State private var search = ""
    @SwiftUI.State private var cursor = 0
    @SwiftUI.State private var source: NavigationSource = .keyboard
    @Environment(\.dismiss) private var dismiss

    private struct Option: Identifiable {
      let id: String
      let title: String
      var rule: TaskRule?
    }

    private var categories: [Option] {
      [
        Option(id: "status", title: "Status"), Option(id: "priority", title: "Priority"),
        Option(id: "tag", title: "Label"), Option(id: "collectionID", title: "List"),
        Option(id: "planned", title: "Planned date"), Option(id: "date", title: "Due date"),
        Option(id: "recurring", title: "Recurrence"), Option(id: "dependencies", title: "Dependencies"),
        Option(id: "starred", title: "Pinned"), Option(id: "filesOnly", title: "With attachments")
      ]
    }

    private func values(_ field: String) -> [Option] {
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
      case "planned":
        return [choice("Today", "0"), choice("Tomorrow", "1"), choice("This week", "6", op: "through"),
                choice("Unscheduled", op: "empty")]
      case "date":
        return [choice("Overdue", "0", op: "before"), choice("Today", "0"),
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

    private func back() {
      if category == nil { close() }
      else { category = nil; search = ""; cursor = 0 }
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
        cursor = 0
        search = ""
      }
    }

    private func edit(_ id: String) {
      if ["blocked", "blocking", "waiting", "available"].contains(id) { category = "dependencies" }
      else if categories.contains(where: { $0.id == id }) { category = id }
      else { advanced() }
      cursor = 0
      search = ""
    }

    private func advanced() {
      close()
      w.editingSearch = CollectionRecord(kind: .search, filter: w.filter.criteriaOnly, name: "")
    }

    var body: some View {
      if naming {
        ViewNameForm(w: w) { naming = false }
      } else {
        filters
      }
    }

    private var filters: some View {
      let options = (category.map(values) ?? categories).filter {
        search.isEmpty || $0.title.localizedStandardContains(search)
      }
      let conditions = w.filterConditions
      return VStack(alignment: .leading, spacing: 6) {
        HStack {
          if category != nil {
            HaruButton("Back", systemImage: "chevron.left", action: back).labelStyle(.iconOnly)
          }
          Text(categories.first { $0.id == category }?.title ?? "Filters").font(.headline)
          Spacer()
          Button("Reset") { w.clearFilterCriteria(); category = nil; search = ""; cursor = 0 }
            .disabled(!w.hasActiveFilter)
        }.frame(height: 30)
        if category == nil && !conditions.isEmpty {
          ScrollView {
            VStack(spacing: 0) {
              ForEach(conditions) { condition in
                HStack {
                  Button { edit(condition.id) } label: {
                    Text(condition.label).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                  }.haruTooltip(condition.label)
                  Button { w.replaceCondition(condition.id) } label: {
                    Image(systemName: "xmark").font(.caption).frame(width: 24, height: 28)
                  }.accessibilityLabel("Remove \(condition.label)")
                }.frame(height: 30)
              }
            }
          }.frame(height: CGFloat(min(4, conditions.count)) * 30)
          Divider()
        }
        HaruSearchField(text: $search, placeholder: category == nil ? "Add filter" : "Search values",
          autoFocus: true, onSubmit: {
            if options.indices.contains(cursor) { select(options[cursor]) }
          }, onEscape: back)
          .onChange(of: search) { source = .keyboard; cursor = 0 }
          .onKeyPress(keys: [.upArrow, .downArrow]) { key in
            guard !options.isEmpty, !HaruIMEState.hasMarkedText else { return .ignored }
            source = .keyboard
            cursor = (cursor + (key.key == .downArrow ? 1 : -1) + options.count) % options.count
            return .handled
          }
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 0) {
              if options.isEmpty { Text("No results").foregroundStyle(.secondary).frame(height: 30) }
              ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                let checked = isSelected(option, conditions)
                Button { select(option) } label: {
                  HStack {
                    Text(option.title).lineLimit(1)
                    Spacer()
                    if checked { Image(systemName: "checkmark").foregroundStyle(Kind.tasks.tint) }
                    else if category == nil { Image(systemName: "chevron.right").foregroundStyle(.secondary) }
                  }
                  .padding(.horizontal, 6).frame(height: 30)
                  .background(cursor == index ? Kind.tasks.tint.opacity(0.10) : Color.clear, in: .rect(cornerRadius: 6))
                  .contentShape(Rectangle())
                }
                .accessibilityAddTraits(checked ? .isSelected : [])
                .haruHover(navigation: true) { inside in
                  guard inside, source != .pointer || cursor != index else { return }
                  source = .pointer
                  cursor = index
                }
                .id(option.id)
              }
            }
          }
          .onChange(of: cursor) { if source == .keyboard, options.indices.contains(cursor) { proxy.scrollTo(options[cursor].id) } }
          .onChange(of: category) { if let first = options.first { proxy.scrollTo(first.id) } }
        }.frame(height: 150)
        if category == nil {
          Divider()
          HStack {
            Button("Advanced…", action: advanced)
            Spacer()
            if w.canSaveView {
              Button(w.selectedView == nil ? "Save view…" : "Save as new view…") { naming = true }
            }
          }.frame(height: 30)
        }
      }
      .buttonStyle(.plain)
      .font(HaruTypography.compactControl)
      .padding(12)
      .frame(width: 310)
      .fixedSize(horizontal: false, vertical: true)
      #if os(macOS)
        .onExitCommand(perform: back)
      #endif
    }

    private func isSelected(_ option: Option, _ conditions: [TaskList.FilterCondition]) -> Bool {
      if let rule = option.rule {
        return conditions.contains { $0.values.contains { $0.semanticallyEquals(rule) } }
      }
      return conditions.contains { $0.id == option.id }
    }
  }

  private struct ViewNameForm: View {
    @ObservedObject var w: TaskList
    var editing: CollectionRecord? = nil
    let close: () -> Void
    @SwiftUI.State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        Text(editing == nil ? "Save view" : "Rename view").font(.headline)
        if editing == nil {
          Text("Save the current configuration in \(w.viewDestination).")
            .foregroundStyle(.secondary)
        }
        TextField("View name", text: $name)
          .focused($focused)
          .onSubmit(commit)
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
      .onAppear { name = editing?.name ?? ""; focused = true }
    }

    private func commit() {
      let success = editing.map { w.renameView($0, to: name) } ?? w.saveView(named: name)
      if success { close() }
    }
  }

  struct TaskViewSelector: View {
    @ObservedObject var w: TaskList
    @SwiftUI.State private var showing = false
    @SwiftUI.State private var naming = false
    @SwiftUI.State private var editing: CollectionRecord?

    var body: some View {
      if !w.savedViews.isEmpty {
        Button { showing.toggle() } label: {
          HStack(spacing: 5) {
            Text(verbatim: w.selectedView?.name ?? String(localized: "Default")).lineLimit(1)
            if w.viewModified {
              Circle().fill(Kind.tasks.tint).frame(width: 6, height: 6)
                .accessibilityLabel("Unsaved changes")
            }
            Image(systemName: "chevron.down").font(.caption2)
          }
          .font(HaruTypography.compactControl)
          .foregroundStyle(.secondary)
          .padding(.horizontal, 5)
          .frame(maxWidth: 160, alignment: .leading)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Switch or manage saved views")
        .haruAnchoredPopover(id: "tasks-saved-views", isPresented: $showing) {
          if naming {
            ViewNameForm(w: w, editing: editing) { naming = false; editing = nil }
          } else {
            choices
          }
        }
        .onChange(of: showing) { if !showing { naming = false; editing = nil } }
        .onChange(of: w.viewKey) { showing = false }
      }
    }

    private var choices: some View {
      VStack(alignment: .leading, spacing: 8) {
        Text("Views in \(w.viewDestination)").font(.headline).lineLimit(1)
        if let selected = w.selectedView, w.viewModified {
          Text("Unsaved changes").foregroundStyle(.secondary)
          Button("Update \(selected.name)") {
            if w.saveView(named: selected.name, updating: selected) { showing = false }
          }
          Button("Revert changes") { w.selectView(selected); showing = false }
          Divider()
        }
        choice(nil)
        ScrollView {
          VStack(spacing: 2) {
            ForEach(w.savedViews) { record in
              HStack {
                choice(record)
                HaruActionPopover {
                  Button("Rename…") { editing = record; naming = true }
                  Button("Duplicate") { w.duplicateView(record) }
                  Button("Delete view", role: .destructive) {
                    if w.deleteView(record) && w.savedViews.isEmpty { showing = false }
                  }
                } label: {
                  Label("View actions", systemImage: "ellipsis").labelStyle(.iconOnly)
                    .frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .fixedSize()
              }
              .draggable(record.id)
              .dropDestination(for: String.self) { ids, _ in
                guard let id = ids.first else { return false }
                return w.moveView(id, to: record.id)
              }
            }
          }
        }
        .frame(height: min(260, CGFloat(w.savedViews.count) * 34))
        Divider()
        Button(w.selectedView == nil ? "New view…" : "Save as new view…") { naming = true }
        if let error = w.error { Text(error).foregroundStyle(HaruColors.validationError) }
      }
      .font(HaruTypography.compactControl)
      .buttonStyle(.plain)
      .padding(14)
      .frame(width: 280)
    }

    private func choice(_ record: CollectionRecord?) -> some View {
      Button { w.selectView(record); showing = false } label: {
        HStack {
          Image(systemName: "checkmark").foregroundStyle(Kind.tasks.tint)
            .opacity(w.selectedViewID == record?.id ? 1 : 0)
          Text(verbatim: record?.name ?? String(localized: "Default")).lineLimit(1)
          Spacer()
          if let record { Text(record.viewPresentation?.layout ?? record.filter?.layout ?? "List").foregroundStyle(.secondary) }
        }
        .frame(height: 30)
        .contentShape(Rectangle())
      }
      .accessibilityAddTraits(w.selectedViewID == record?.id ? .isSelected : [])
    }
  }
#endif

struct ActiveFilters<Record: Entity>: View {
  @ObservedObject var w: Library<Record>
  private var names: [String] {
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
  var body: some View {
    let labels = names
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
