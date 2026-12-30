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

  struct TaskFilterPopover: View {
    @ObservedObject var w: TaskList
    var onDismiss: (() -> Void)? = nil
    @SwiftUI.State private var naming = false
    @SwiftUI.State private var category: String?
    @SwiftUI.State private var search = ""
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
        Option(id: "date", title: "Due date"),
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
          Button("Reset") { w.clearFilterCriteria(); category = nil; search = "" }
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
            icon: isSelected(option, conditions) ? "checkmark" : category == nil ? "chevron.right" : nil)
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
            if w.canSaveView {
              Button(w.selectedView == nil ? "Save view…" : "Save as new view…") { naming = true }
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
      rows(session)
        .onChange(of: order) { session.end() }
        .onDisappear { session.end() }
    }
  }

  struct TaskViewSelector: View {
    @ObservedObject var w: TaskList
    @SwiftUI.State private var showing = false
    @SwiftUI.State private var naming = false
    @SwiftUI.State private var editing: CollectionRecord?

    var body: some View {
      if !w.savedViews.isEmpty {
        let name = w.selectedView?.name ?? String(localized: "Default")
        NativeChoice(label: name, title: name, symbol: "chevron.down", placeholder: true,
          action: { showing.toggle() })
          .frame(maxWidth: 160, alignment: .leading)
          .overlay(alignment: .trailing) {
            if w.viewModified {
              Circle().fill(Kind.tasks.tint).frame(width: 6, height: 6)
                .accessibilityLabel("Unsaved changes").allowsHitTesting(false)
            }
          }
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
          NativePanel("Update \(selected.name)") {
            if w.saveView(named: selected.name, updating: selected) { showing = false }
          }
          NativePanel("Revert changes") { w.selectView(selected); showing = false }
          Divider()
        }
        choice(nil)
        let records = w.savedViews
        let order = records.map(\.id)
        SavedViewSurface(order: order) { reorder in
          CalendarDragSurface {
            TaskViewport {
              VStack(spacing: 2) {
                ForEach(Array(records.enumerated()), id: \.element.id) { index, record in
                  HStack {
                    choice(record)
                    NativeChoice(label: "View actions", title: "", symbol: "ellipsis",
                      items: actions(records, at: index)).fixedSize()
                  }
                  .savedViewReorder(record.id, name: record.name, session: reorder, order: order) { w.moveView($0, to: record.id) }
                }
              }
            }
          }
        }
        #if os(macOS)
        .frame(height: min(260, CGFloat(records.count) * 30))
        #else
        .frame(height: min(260, CGFloat(records.count) * 48))
        #endif
        Divider()
        NativePanel(w.selectedView == nil ? "New view…" : "Save as new view…") { naming = true }
        if let error = w.error { Text(error).foregroundStyle(HaruColors.validationError) }
      }
      .font(HaruTypography.compactControl)
      .buttonStyle(.plain)
      .padding(14)
      .frame(width: 280)
    }

    private func actions(_ records: [CollectionRecord], at index: Int) -> [NativeChoice.Item] {
      let id = records[index].id
      func current() -> CollectionRecord? { w.savedViews.first { $0.id == id } }
      var items: [NativeChoice.Item] = [
        .init(title: "Rename…", symbol: "pencil") { if let record = current() { editing = record; naming = true } },
        .init(title: "Duplicate", symbol: "plus.square.on.square") { if let record = current() { w.duplicateView(record) } }
      ]
      for neighbor in [index - 1, index + 1] where records.indices.contains(neighbor) {
        let target = records[neighbor].id
        let up = neighbor < index
        items.append(.init(title: up ? "Move up" : "Move down", symbol: up ? "arrow.up" : "arrow.down") {
          _ = w.moveView(id, to: target)
        })
      }
      items.append(.init(title: "Delete view", symbol: "trash", destructive: true) {
        if let record = current(), w.deleteView(record) && w.savedViews.isEmpty { showing = false }
      })
      return items
    }

    private func choice(_ record: CollectionRecord?) -> some View {
      let name = record?.name ?? String(localized: "Default")
      let selected = w.selectedViewID == record?.id
      return HStack {
        NativeChoice(label: name, title: name, symbol: selected ? "checkmark" : nil,
          tint: Kind.tasks.tint, expand: true, action: {
            if let record {
              guard let current = w.savedViews.first(where: { $0.id == record.id }) else { return }
              w.selectView(current)
            } else { w.selectView(nil) }
            showing = false
          })
          .accessibilityAddTraits(selected ? .isSelected : [])
        if let record {
          Text(record.viewPresentation?.layout ?? record.filter?.layout ?? "List").foregroundStyle(.secondary)
        }
      }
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
