import SwiftUI

struct TagActions<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  let rows: [Record]
  var body: some View {
    let tags = library.catalog.groups(.tag)
    if !tags.isEmpty {
      Text("Add \(library.kind.tagSingular)").font(.caption)
      ForEach(tags) { tag in
        HaruButton(verbatim: library.catalog.label(tag.id)) { library.organize(rows, "tag", name: tag.id) }
      }
      Text("Remove \(library.kind.tagSingular)").font(.caption)
      ForEach(tags) { tag in
        HaruButton(verbatim: library.catalog.label(tag.id)) { library.organize(rows, "untag", name: tag.id) }
      }
    }
  }
}
struct FloatingActionButtonLabel: View {
  let title: String
  let systemImage: String
  var tint: Color = .primary
  @SwiftUI.State private var hovering = false

  var body: some View {
    #if os(macOS)
      Label(title, systemImage: systemImage)
        .font(.callout.weight(.medium))
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .frame(minHeight: 32)
        .background(hovering ? HaruColors.primaryTone(opacity: 0.08) : Color.clear, in: .rect(cornerRadius: 8))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    #else
      VStack(spacing: 3) {
        Image(systemName: systemImage)
          .font(.system(size: 16, weight: .medium))
        Text(title)
          .font(.caption2.weight(.medium))
          .lineLimit(1)
      }
      .foregroundStyle(tint)
      .frame(minWidth: 44, minHeight: 44)
      .frame(maxWidth: .infinity)
      .contentShape(Rectangle())
    #endif
  }
}

struct FloatingSelectionBar<PrimaryActions: View, OverflowActions: View>: View {
  let count: Int
  var hiddenCount: Int = 0
  let totalCount: Int
  let tint: Color
  var embeddedInDock: Bool = false
  let onSelectAll: () -> Void
  let onClear: () -> Void
  @ViewBuilder let primaryActions: () -> PrimaryActions
  @ViewBuilder let overflowActions: () -> OverflowActions

  private var allSelected: Bool { totalCount > 0 && count >= totalCount }
  private var countLabel: String {
    hiddenCount > 0 ? "\(count) selected · \(hiddenCount) hidden" : "\(count) selected"
  }

  var body: some View {
    #if os(macOS)
      HStack(spacing: 4) {
        Text(countLabel)
          .font(.callout.weight(.semibold).monospacedDigit())
          .foregroundStyle(tint)
          .padding(.leading, 10)
          .padding(.trailing, 6)

        Divider().frame(height: 18).opacity(0.5)

        HStack(spacing: 2) {
          primaryActions()
          HaruActionPopover {
            overflowActions()
          } label: {
            FloatingActionButtonLabel(title: "More", systemImage: "ellipsis")
          }
          .haruTooltip(String(localized: "More actions"))
          .fixedSize()
        }
        .disabled(count == 0)

        Divider().frame(height: 18).opacity(0.5)

        Button(action: onClear) {
          Image(systemName: "xmark")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .haruTooltip(String(localized: "Clear selection"), shortcut: .escape)
        .accessibilityLabel("Clear selection")
        .padding(.trailing, 4)
      }
      .buttonStyle(.plain)
      .padding(.vertical, 5)
      .padding(.horizontal, 4)
      #if TASKS
      .modifier(FloatingControlSurface(cornerRadius: 14, liveMaterial: false))
      #else
      .floatingControlSurface(cornerRadius: 14)
      #endif
      .padding(.bottom, embeddedInDock ? 0 : 18)
      .transition(.move(edge: .bottom).combined(with: .opacity))
    #else
      VStack(spacing: 6) {
        HStack(spacing: 12) {
          Text(countLabel)
            .font(.subheadline.weight(.semibold).monospacedDigit())
            .foregroundStyle(tint)
          Spacer(minLength: 0)
          HaruButton(allSelected ? "Deselect all" : "Select all", action: onSelectAll)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(tint)
            .frame(minHeight: 32)
          Button(action: onClear) {
            Image(systemName: "xmark.circle.fill")
              .font(.title3)
              .foregroundStyle(.secondary)
              .frame(width: 32, height: 32)
          }
          .haruTooltip(String(localized: "Clear selection"))
          .accessibilityLabel("Clear selection")
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)

        Divider().opacity(0.4)

        HStack(spacing: 4) {
          primaryActions()
          HaruActionPopover {
            overflowActions()
          } label: {
            FloatingActionButtonLabel(title: "More", systemImage: "ellipsis")
          }
          .haruTooltip(String(localized: "More actions"))
        }
        .disabled(count == 0)
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
      }
      .buttonStyle(.plain)
      .floatingControlSurface(cornerRadius: 20)
      .padding(.horizontal, embeddedInDock ? 0 : 14)
      .padding(.bottom, embeddedInDock ? 0 : 12)
      .transition(.move(edge: .bottom).combined(with: .opacity))
    #endif
  }
}

struct FloatingSelectionBarInset: ViewModifier {
  let active: Bool
  func body(content: Content) -> some View {
    #if os(macOS)
      content.safeAreaInset(edge: .bottom, spacing: 0) {
        Color.clear.frame(height: active ? 76 : 0)
      }
    #else
      content.safeAreaInset(edge: .bottom, spacing: 0) {
        Color.clear.frame(height: active ? 124 : 0)
      }
    #endif
  }
}

extension View {
  func floatingSelectionBarInset(_ active: Bool) -> some View {
    modifier(FloatingSelectionBarInset(active: active))
  }
}

struct SuiteFloatingSelectionBar<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  let rows: [Record]
  private var selected: [Record] { rows.filter { library.selection.contains($0.id) } }
  private var allSelected: Bool { !rows.isEmpty && selected.count == rows.count }

  var body: some View {
    if library.selecting && !selected.isEmpty {
      FloatingSelectionBar(
        count: selected.count,
        totalCount: rows.count,
        tint: library.kind.tint,
        onSelectAll: {
          if allSelected { library.endSelection() } else { library.selectAll(rows) }
        },
        onClear: { library.endSelection() }
      ) {
        HaruActionPopover {
          HaruButton("Unfiled") { library.organize(selected, "move") }
          ForEach(library.catalog.groups(library.kind.primary)) { group in
            HaruButton(verbatim: library.catalog.label(group.id)) {
              library.organize(selected, "move", name: group.id)
            }
          }
        } label: {
          FloatingActionButtonLabel(title: "Move", systemImage: "folder")
        }
        .haruTooltip(String(localized: "Move"))
        .fixedSize()

        if !library.catalog.groups(.tag).isEmpty {
          HaruActionPopover {
            TagActions(library: library, rows: selected)
          } label: {
            FloatingActionButtonLabel(title: library.kind.tagPluralTitle, systemImage: "number")
          }
          .haruTooltip(library.kind.tagPluralTitle)
          .fixedSize()
        }

        #if os(macOS)
          Button {
            library.export(only: selected)
          } label: {
            FloatingActionButtonLabel(title: "Export", systemImage: "square.and.arrow.up")
          }
          .haruTooltip(String(localized: "Export"))
        #endif
      } overflowActions: {
        HaruButton(allSelected ? "Deselect all" : "Select all", systemImage: "checkmark.square") {
          if allSelected { library.endSelection() } else { library.selectAll(rows) }
        }
        HaruButton("Invert selection", systemImage: "arrow.triangle.2.circlepath") {
          library.invertSelection(rows)
        }
        Divider()
        HaruButton("Move to Trash", systemImage: "trash", role: .destructive) {
          library.organize(selected, "trash")
        }
      }
    }
  }
}

struct SelectionTools<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  let rows: [Record]
  var body: some View {
    HStack(spacing: 6) {
      if library.selecting {
        Button {
          library.endSelection()
        } label: {
          Text("Done")
            .font(.callout.weight(.medium))
            .foregroundStyle(library.kind.tint)
            .haruToolPill(active: true, tint: library.kind.tint)
        }
        .buttonStyle(.plain)
        .haruTooltip(String(localized: "End selection"))
        .accessibilityLabel("End selection")
      } else {
        #if !os(macOS)
          Button {
            library.selecting = true
          } label: {
            Text("Select")
              .font(.callout)
              .haruToolPill()
          }
          .buttonStyle(.plain)
          .haruTooltip(String(localized: "Select"))
        #endif
      }
    }
  }
}

struct ChangeCommands<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  var body: some View {
    if let action = library.actionName {
      HaruButton(verbatim: "Undo " + action.capitalized) {
        library.reverseChange()
      }.keyboardShortcut("z", modifiers: [.command, .option])
        .disabled(library.hasDrafts)
    }
    if let action = library.redoName {
      HaruButton(verbatim: "Redo " + action.capitalized) { library.reverseChange(redo: true) }
        .keyboardShortcut("z", modifiers: [.command, .option, .shift])
        .disabled(library.hasDrafts)
    }
  }
}

/// Reusable searchable entity picker shared across Focus, Graph, and Task Inspector.
struct HaruEntityPicker<Item: Identifiable>: View {
  let title: String
  let placeholder: String
  let items: [Item]
  let selectedID: Item.ID?
  let label: (Item) -> String
  var subtitle: ((Item) -> String?)? = nil
  var icon: ((Item) -> String)? = nil
  let onSelect: (Item) -> Void
  @SwiftUI.State private var query = ""

  private var filtered: [Item] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return items }
    return items.filter { item in
      label(item).localizedCaseInsensitiveContains(trimmed)
        || (subtitle?(item)?.localizedCaseInsensitiveContains(trimmed) == true)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if !title.isEmpty {
        Text(title)
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.secondary)
      }
      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass")
          .font(.caption)
          .foregroundStyle(.secondary)
        TextField(placeholder, text: $query)
          .textFieldStyle(.plain)
          .font(.callout)
        if !query.isEmpty {
          Button {
            query = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          .buttonStyle(.plain)
          .haruTooltip(String(localized: "Clear search"))
        }
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
      .background(HaruColors.primaryTone(opacity: 0.05), in: .rect(cornerRadius: 7))

      if filtered.isEmpty {
        Text("No matching items")
          .font(.callout)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .center)
          .padding(.vertical, 16)
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(filtered.prefix(60)) { item in
              let isSelected = selectedID == item.id
              Button {
                onSelect(item)
              } label: {
                HStack(spacing: 8) {
                  if let iconName = icon?(item) {
                    Image(systemName: iconName)
                      .font(.caption)
                      .foregroundStyle(isSelected ? HaruColors.accent : .secondary)
                      .frame(width: 14)
                  }
                  VStack(alignment: .leading, spacing: 1) {
                    Text(label(item))
                      .font(.callout)
                      .foregroundStyle(.primary)
                      .lineLimit(1)
                    if let sub = subtitle?(item), !sub.isEmpty {
                      Text(sub)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                  }
                  Spacer(minLength: 4)
                  if isSelected {
                    Image(systemName: "checkmark")
                      .font(.caption.weight(.semibold))
                      .foregroundStyle(HaruColors.accent)
                  }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                  isSelected ? HaruColors.accent.opacity(0.1) : Color.clear,
                  in: .rect(cornerRadius: 6)
                )
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .haruTooltip(label(item))
            }
          }
        }
        .frame(maxHeight: 220)
      }
    }
  }
}

enum HaruReviewPeriod: String, CaseIterable, Hashable {
  case day = "Day"
  case week = "Week"
  case month = "Month"
  case year = "Year"

  func interval(containing date: Date, calendar: Calendar = .current) -> DateInterval {
    let component: Calendar.Component = switch self {
    case .day: .day
    case .week: .weekOfYear
    case .month: .month
    case .year: .year
    }
    return calendar.dateInterval(of: component, for: date)
      ?? DateInterval(start: date, duration: 86400)
  }

  func step(_ date: Date, by delta: Int, calendar: Calendar = .current) -> Date {
    let component: Calendar.Component = switch self {
    case .day: .day
    case .week: .weekOfYear
    case .month: .month
    case .year: .year
    }
    return calendar.date(byAdding: component, value: delta, to: date) ?? date
  }

  func label(for date: Date, calendar: Calendar = .current) -> String {
    let range = interval(containing: date, calendar: calendar)
    switch self {
    case .day:
      if calendar.isDateInToday(date) { return "Today" }
      if calendar.isDateInYesterday(date) { return "Yesterday" }
      return date.formatted(.dateTime.month(.abbreviated).day().year())
    case .week:
      let end = calendar.date(byAdding: .day, value: -1, to: range.end) ?? range.end
      let startStr = range.start.formatted(.dateTime.month(.abbreviated).day())
      let endStr = calendar.isDate(range.start, equalTo: end, toGranularity: .month)
        ? end.formatted(.dateTime.day())
        : end.formatted(.dateTime.month(.abbreviated).day())
      return "\(startStr) – \(endStr)"
    case .month:
      return date.formatted(.dateTime.month(.wide).year())
    case .year:
      return date.formatted(.dateTime.year())
    }
  }
}

/// Reusable period switcher & date range navigator shared across Review and insights.
struct HaruPeriodNavigator: View {
  @Binding var period: HaruReviewPeriod
  @Binding var anchor: Date
  var tint: Color = .accentColor

  private var isCurrentPeriod: Bool {
    period.interval(containing: anchor).contains(Date())
  }

  var body: some View {
    VStack(spacing: 8) {
      HaruSegmentedTabs(
        items: HaruReviewPeriod.allCases.map { .init($0, title: $0.rawValue) },
        selection: $period,
        tint: tint,
        expand: true
      )
      HStack(spacing: 6) {
        Button {
          anchor = period.step(anchor, by: -1)
        } label: {
          Image(systemName: "chevron.left")
            .font(.caption.weight(.semibold))
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .haruTooltip(String(localized: "Previous \(period.rawValue.lowercased())"))

        Spacer()

        Text(period.label(for: anchor))
          .font(.callout.weight(.medium))
          .foregroundStyle(.primary)

        if !isCurrentPeriod {
          HaruButton("Today") {
            anchor = Date()
          }
          .buttonStyle(.plain)
          .font(.caption.weight(.medium))
          .foregroundStyle(tint)
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background(tint.opacity(0.12), in: Capsule())
        }

        Spacer()

        Button {
          anchor = period.step(anchor, by: 1)
        } label: {
          Image(systemName: "chevron.right")
            .font(.caption.weight(.semibold))
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .disabled(isCurrentPeriod)
        .opacity(isCurrentPeriod ? 0.35 : 1)
        .haruTooltip(String(localized: "Next \(period.rawValue.lowercased())"))
      }
    }
  }
}
