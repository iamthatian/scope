import SwiftUI

extension HaruSelectionOption {
  var tooltip: HaruTooltipContent {
    let detail = isEnabled ? subtitle : (disabledReason ?? String(localized: "Unavailable"))
    return HaruTooltipContent(title: detail == nil ? "" : title, description: detail)
  }
}

// MARK: - HaruSelectionTrigger

/// Trigger label for single-select, multi-select, date, and reference pickers.
/// Transparent at rest in `.inline` mode; semantic icon provides context while value text remains neutral.
struct HaruSelectionTrigger: View {
  let accessibilityTitle: String
  let valueTitle: String
  var isPlaceholder: Bool = false
  var systemImage: String? = nil
  var taskPriorityGlyph: TaskPriorityGlyph? = nil
  var iconColor: Color? = nil
  var dotColor: Color? = nil
  var variant: HaruInputVariant = .inline
  var scale: HaruControlScale = .compact
  var isActive: Bool = false
  var showChevron: Bool = true
  var expand: Bool = false

  @SwiftUI.State private var isHovered = false
  @Environment(\.haruAccent) private var accent

  var body: some View {
    HStack(spacing: HaruMetrics.iconTextSpacing) {
      if let taskPriorityGlyph {
        TaskPriorityGlyphView(glyph: taskPriorityGlyph, size: 12)
      } else if let dotColor {
        Circle()
          .fill(dotColor)
          .frame(width: 7, height: 7)
          .accessibilityHidden(true)
      } else if let systemImage {
        Image(systemName: systemImage)
          .font(.system(size: HaruMetrics.iconSize, weight: .medium))
          .foregroundStyle(iconColor ?? (isPlaceholder ? HaruColors.textTertiary : accent))
          .accessibilityHidden(true)
      }

      Text(valueTitle)
        .font(scale.font)
        .foregroundStyle(isPlaceholder ? HaruColors.textTertiary : HaruColors.textPrimary)
        .lineLimit(1)
        .truncationMode(.tail)

      if expand {
        Spacer(minLength: 4)
      }

      if showChevron {
        Image(systemName: "chevron.up.chevron.down")
          .font(.system(size: HaruMetrics.smallIconSize - 1, weight: .medium))
          .foregroundStyle(HaruColors.textTertiary)
          .opacity(variant == .inline && !isHovered && !isActive ? 0.55 : 1.0)
          .accessibilityHidden(true)
      }
    }
    .frame(maxWidth: expand ? .infinity : nil, alignment: .leading)
    .haruInputChrome(
      variant: variant,
      scale: scale,
      isFocused: false,
      isHovered: isHovered,
      isSelected: isActive,
      horizontalPadding: variant == .inline ? 7 : HaruMetrics.inputHorizontalPadding
    )
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilityTitle)
    .accessibilityValue(valueTitle)
    .accessibilityAddTraits(.isButton)
    #if os(macOS)
      .onHover { isHovered = $0 }
    #endif
  }
}

// MARK: - HaruSelectionRow

/// Consistent option row with a single trailing checkmark for selected state.
struct HaruSelectionRow<ID: Hashable>: View {
  let option: HaruSelectionOption<ID>
  let isSelected: Bool
  let isHighlighted: Bool
  var multiSelect: Bool = false
  var hierarchyDepth: Int = 0
  var hasChildren: Bool = false
  var isExpanded: Bool = true
  var reservesDisclosure = false
  var onDisclosure: (() -> Void)? = nil
  let onSelect: () -> Void
  let onHoverChanged: (Bool) -> Void

  @Environment(\.haruAccent) private var accent
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let detail = option.isEnabled ? option.subtitle : (option.disabledReason ?? option.subtitle)
    HStack(spacing: 0) {
      if hasChildren, let onDisclosure {
        Button(action: onDisclosure) {
          Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(HaruColors.textTertiary)
            .frame(width: HaruMetrics.Menu.iconSize, height: HaruMetrics.Menu.rowHeight)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isExpanded ? "Collapse \(option.title)" : "Expand \(option.title)")
      } else {
        Color.clear.frame(width: reservesDisclosure ? HaruMetrics.Menu.iconSize : 0)
      }
      Button {
        if option.isEnabled { onSelect() }
      } label: {
        HStack(spacing: HaruMetrics.Menu.iconTextSpacing) {
          if option.taskPriorityGlyph != nil || option.systemImage != nil || option.color != nil {
            rowIcon.frame(width: HaruMetrics.Menu.iconSize, height: HaruMetrics.Menu.iconSize)
          }
          Text(option.title)
            .font(.system(size: HaruMetrics.Menu.textSize, weight: isSelected ? .medium : .regular))
            .foregroundStyle(option.isEnabled ? HaruColors.textPrimary : HaruColors.textTertiary)
            .lineLimit(1)
            .truncationMode(.tail)
          if let detail, !detail.isEmpty {
            Text(detail)
              .font(.system(size: HaruMetrics.Menu.textSize))
              .foregroundStyle(HaruColors.textTertiary)
              .lineLimit(1)
              .truncationMode(.tail)
          }
          Spacer(minLength: 0)
          if isSelected {
            Image(systemName: "checkmark")
              .font(.system(size: HaruMetrics.Menu.accessorySize, weight: .semibold))
              .foregroundStyle(accent)
              .frame(width: HaruMetrics.Menu.iconSize)
              .accessibilityHidden(true)
          } else {
            Color.clear.frame(width: HaruMetrics.Menu.iconSize, height: 1)
          }
        }
        .padding(.horizontal, HaruMetrics.Menu.rowInset)
        .frame(maxWidth: .infinity, minHeight: HaruMetrics.Menu.rowHeight, maxHeight: HaruMetrics.Menu.rowHeight, alignment: .leading)
        .contentShape(RoundedRectangle(cornerRadius: HaruMetrics.Menu.rowRadius, style: .continuous))
      }
      .buttonStyle(.plain)
      .accessibilityLabel(option.title)
      .accessibilityValue(isSelected ? "Selected" : (detail ?? ""))
      .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
    .padding(.leading, CGFloat(hierarchyDepth) * HaruMetrics.Menu.hierarchyIndent)
    .frame(height: HaruMetrics.Menu.rowHeight)
      .background {
        if isHighlighted && option.isEnabled {
          RoundedRectangle(cornerRadius: HaruMetrics.Menu.rowRadius, style: .continuous)
            .fill(HaruColors.surfaceHover)
        }
      }
      .overlay {
        if isHighlighted && option.isEnabled && contrast == .increased {
          RoundedRectangle(cornerRadius: HaruMetrics.Menu.rowRadius, style: .continuous)
            .strokeBorder(HaruColors.borderStrong, lineWidth: 1)
        }
      }
    .disabled(!option.isEnabled)
    .haruTooltip(option.tooltip)
    .accessibilityHint(option.isEnabled ? "" : (option.disabledReason ?? "Unavailable"))
    #if os(macOS)
      .haruHover(navigation: true) { hovering in
        onHoverChanged(hovering)
      }
    #endif
  }

  @ViewBuilder private var rowIcon: some View {
    if let priority = option.taskPriorityGlyph {
      TaskPriorityGlyphView(glyph: priority, size: HaruMetrics.Menu.iconSize)
    } else if let symbol = option.systemImage {
      Image(systemName: symbol)
        .resizable().scaledToFit().fontWeight(.medium)
        .foregroundStyle(option.color ?? HaruColors.textSecondary)
        .accessibilityHidden(true)
    } else if let color = option.color {
      Circle().fill(color).frame(width: 9, height: 9).accessibilityHidden(true)
    }
  }
}

// MARK: - HaruSelectionList

/// Shared keyboard-navigable option list used by `HaruSelect`, `HaruMultiSelect`,
/// reference pickers, and autocomplete surfaces.
struct HaruSelectionList<ID: Hashable, Footer: View>: View {
  let options: [HaruSelectionOption<ID>]
  let selectedIDs: Set<ID>
  var multiSelect: Bool = false
  var searchable: Bool = false
  var searchPlaceholder: String = "Search…"
  var emptyMessage: String = "No options available"
  var noResultsMessage: String = "No matching options"
  var maxHeight: CGFloat = HaruMetrics.Menu.listHeight
  let onSelect: (ID) -> Void
  var onDismiss: (() -> Void)? = nil
  @ViewBuilder let footer: () -> Footer

  @SwiftUI.State private var state: HaruSelectionState<ID>

  init(
    options: [HaruSelectionOption<ID>],
    selectedIDs: Set<ID>,
    multiSelect: Bool = false,
    searchable: Bool = false,
    searchPlaceholder: String = "Search…",
    emptyMessage: String = "No options available",
    noResultsMessage: String = "No matching options",
    maxHeight: CGFloat = HaruMetrics.Menu.listHeight,
    onSelect: @escaping (ID) -> Void,
    onDismiss: (() -> Void)? = nil,
    @ViewBuilder footer: @escaping () -> Footer = { EmptyView() }
  ) {
    self.options = options
    self.selectedIDs = selectedIDs
    self.multiSelect = multiSelect
    self.searchable = searchable
    self.searchPlaceholder = searchPlaceholder
    self.emptyMessage = emptyMessage
    self.noResultsMessage = noResultsMessage
    self.maxHeight = maxHeight
    self.onSelect = onSelect
    self.onDismiss = onDismiss
    self.footer = footer
    var initial = HaruSelectionState<ID>(committedIDs: selectedIDs, isPresented: true)
    initial.reconcileHighlight(in: options)
    _state = SwiftUI.State(initialValue: initial)
  }

  private var visibleOptions: [HaruSelectionOption<ID>] {
    state.filteredOptions(from: options)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: HaruMetrics.Menu.searchGap) {
      if searchable {
        PopoverField(text: $state.query, placeholder: searchPlaceholder, search: true, inline: true,
          move: { state.moveHighlight(by: $0, in: visibleOptions) }, escape: onDismiss) { commitHighlighted() }
          .padding(.horizontal, HaruMetrics.Menu.rowInset)
          .frame(height: HaruMetrics.Menu.searchHeight)
      }

      if visibleOptions.isEmpty {
        Text(options.isEmpty ? emptyMessage : noResultsMessage)
          .font(HaruTypography.supporting)
          .foregroundStyle(HaruColors.textTertiary)
          .frame(maxWidth: .infinity, alignment: .center)
          .padding(.vertical, 16)
      } else {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(alignment: .leading, spacing: HaruMetrics.Menu.rowSpacing) {
              ForEach(visibleOptions) { option in
                HaruSelectionRow(
                  option: option,
                  isSelected: selectedIDs.contains(option.id),
                  isHighlighted: state.highlightedID == option.id,
                  multiSelect: multiSelect,
                  onSelect: { onSelect(option.id) },
                  onHoverChanged: { hovering in
                    if hovering && option.isEnabled && (state.source != .pointer || state.highlightedID != option.id) {
                      state.source = .pointer
                      state.highlightedID = option.id
                    }
                  }
                )
                .id(option.id)
              }
            }
          }
          .frame(maxHeight: maxHeight)
          .fixedSize(horizontal: false, vertical: true)
          .onChange(of: state.highlightedID) { _, newID in
            if state.source == .keyboard, let newID {
              proxy.scrollTo(newID, anchor: .center)
            }
          }
        }
      }

      footer()
    }
    .padding(HaruMetrics.Menu.padding)
    .focusable(!searchable)
    .focusEffectDisabled(true)
    .onKeyPress(.downArrow) {
      guard !HaruIMEState.hasMarkedText else { return .ignored }
      state.moveHighlight(by: 1, in: visibleOptions)
      return .handled
    }
    .onKeyPress(.upArrow) {
      guard !HaruIMEState.hasMarkedText else { return .ignored }
      state.moveHighlight(by: -1, in: visibleOptions)
      return .handled
    }
    .onKeyPress(.return) {
      guard !HaruIMEState.hasMarkedText else { return .ignored }
      commitHighlighted()
      return .handled
    }
    .onKeyPress(.escape) {
      guard !HaruIMEState.hasMarkedText else { return .ignored }
      onDismiss?()
      return .handled
    }
    .onChange(of: state.query) { _, _ in
      state.reconcileHighlight(in: visibleOptions)
    }
    .onChange(of: selectedIDs) { _, newSelected in
      state.committedIDs = newSelected
    }
  }

  private func commitHighlighted() {
    guard let id = state.highlightedID,
      visibleOptions.contains(where: { $0.id == id && $0.isEnabled })
    else { return }
    onSelect(id)
  }
}

// MARK: - HaruSelect (Single-Value Selector)

/// Single-value property selector presenting a consistent option list in an anchored popover.
struct HaruSelect<ID: Hashable>: View {
  let label: String
  let selection: ID?
  let options: [HaruSelectionOption<ID>]
  var placeholder: String = "Select…"
  var variant: HaruInputVariant = .inline
  var scale: HaruControlScale = .compact
  var searchable: Bool = false
  var popoverID: String? = nil
  var popoverWidth: CGFloat? = nil
  var expand: Bool = false
  var allowNesting: Bool = false
  let onSelect: (ID) -> Void

  @SwiftUI.State private var isPresented = false
  @SwiftUI.State private var fallbackID = UUID().uuidString

  private var selectedOption: HaruSelectionOption<ID>? {
    guard let selection else { return nil }
    return options.first { $0.id == selection }
  }

  @Environment(\.nativeInspectorControls) private var native

  var body: some View {
    if native && !searchable {
      let selected = selectedOption
      NativeChoice(label: label, title: selected?.title ?? placeholder,
        symbol: selected?.systemImage ?? (selected?.color == nil || selected?.taskPriorityGlyph != nil ? nil : "circle.fill"),
        priority: selected?.taskPriorityGlyph, tint: selected?.color, placeholder: selected == nil, expand: expand,
        items: options.map { option in
          NativeChoice.Item(title: option.title, symbol: option.systemImage, priority: option.taskPriorityGlyph,
            tint: option.color, checked: option.id == selection, enabled: option.isEnabled,
            help: option.disabledReason ?? option.subtitle, group: option.section) { onSelect(option.id) }
        })
        .haruTooltip(label, description: selected?.title)
    } else {
      picker
    }
  }

  private var picker: some View {
    PropertyTrigger {
      isPresented.toggle()
    } label: {
      HaruSelectionTrigger(
        accessibilityTitle: label,
        valueTitle: selectedOption?.title ?? placeholder,
        isPlaceholder: selectedOption == nil,
        systemImage: selectedOption?.systemImage,
        taskPriorityGlyph: selectedOption?.taskPriorityGlyph,
        iconColor: selectedOption?.color,
        dotColor: selectedOption?.systemImage == nil ? selectedOption?.color : nil,
        variant: variant,
        scale: scale,
        isActive: isPresented,
        expand: expand
      )
    }
    .buttonStyle(.plain)
    .haruTooltip(label, description: selectedOption?.title)
    .haruAnchoredPopover(
      id: popoverID ?? fallbackID,
      isPresented: $isPresented,
      allowNesting: allowNesting
    ) {
      HaruSelectionList(
        options: options,
        selectedIDs: selection.map { [$0] } ?? [],
        multiSelect: false,
        searchable: searchable,
        onSelect: { id in
          onSelect(id)
          isPresented = false
        },
        onDismiss: { isPresented = false }
      )
      .frame(width: popoverWidth ?? (searchable ? HaruMetrics.Menu.width : HaruMetrics.Menu.compactWidth))
    }
  }
}

// MARK: - HaruMultiSelect (Multiple-Value Selector)

/// Multi-value selector for labels, filters, and categories.
/// Stays open while toggling options and summarizes selected items with bounded chips + overflow count.
struct HaruMultiSelect<ID: Hashable>: View {
  let label: String
  let selectedIDs: Set<ID>
  let options: [HaruSelectionOption<ID>]
  var placeholder: String = "None"
  var variant: HaruInputVariant = .inline
  var scale: HaruControlScale = .compact
  var searchable: Bool = true
  var maxVisibleChips: Int = 2
  var popoverID: String? = nil
  var popoverWidth: CGFloat = HaruMetrics.Menu.width
  var allowNesting: Bool = false
  let onToggle: (ID) -> Void
  var onClear: (() -> Void)? = nil

  @SwiftUI.State private var isPresented = false
  @SwiftUI.State private var isHovered = false
  @SwiftUI.State private var fallbackID = UUID().uuidString

  private var selectedOptions: [HaruSelectionOption<ID>] {
    options.filter { selectedIDs.contains($0.id) }
  }

  private var accessibilitySummary: String {
    if selectedOptions.isEmpty { return placeholder }
    return selectedOptions.map(\.title).joined(separator: ", ")
  }

  var body: some View {
    Button {
      isPresented.toggle()
    } label: {
      HStack(spacing: 5) {
        if selectedOptions.isEmpty {
          Text(placeholder)
            .font(scale.font)
            .foregroundStyle(HaruColors.textTertiary)
        } else {
          ForEach(selectedOptions.prefix(maxVisibleChips)) { option in
            HStack(spacing: 4) {
              if let color = option.color {
                Circle()
                  .fill(color)
                  .frame(width: 6, height: 6)
              }
              Text(option.title)
                .font(HaruTypography.supporting)
                .foregroundStyle(HaruColors.textPrimary)
                .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(HaruColors.surfaceSelected, in: Capsule())
          }
          if selectedOptions.count > maxVisibleChips {
            Text("+\(selectedOptions.count - maxVisibleChips)")
              .font(HaruTypography.supporting)
              .foregroundStyle(HaruColors.textSecondary)
          }
        }
      }
      .haruInputChrome(
        variant: variant,
        scale: scale,
        isFocused: false,
        isHovered: isHovered,
        isSelected: isPresented,
        horizontalPadding: variant == .inline ? 7 : HaruMetrics.inputHorizontalPadding
      )
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(label)
      .accessibilityValue(accessibilitySummary)
      .accessibilityAddTraits(.isButton)
      #if os(macOS)
        .onHover { isHovered = $0 }
      #endif
    }
    .buttonStyle(.plain)
    .haruTooltip(label, description: selectedIDs.isEmpty ? nil : accessibilitySummary)
    .haruAnchoredPopover(
      id: popoverID ?? fallbackID,
      isPresented: $isPresented,
      allowNesting: allowNesting
    ) {
      HaruSelectionList(
        options: options,
        selectedIDs: selectedIDs,
        multiSelect: true,
        searchable: searchable,
        onSelect: { id in
          onToggle(id)
        },
        onDismiss: { isPresented = false }
      ) {
        if let onClear, !selectedIDs.isEmpty {
          Divider().overlay(HaruColors.borderSubtle)
          HStack {
            HaruButton("Clear all") {
              onClear()
            }
            .buttonStyle(.haru(.ghost, scale: .compact))
            Spacer()
            HaruButton("Done") {
              isPresented = false
            }
            .buttonStyle(.haru(.secondary, scale: .compact))
          }
          .padding(.top, 2)
        }
      }
      .frame(width: popoverWidth)
    }
  }
}

// MARK: - HaruOptionGrid

/// Grid-based option selector (e.g., Journal mood, icons, colors) sharing Haru's
/// `HaruSelectionOption` model and `haruAnchoredPopover` infrastructure.
struct HaruOptionGrid<ID: Hashable>: View {
  let label: String
  let selectedIDs: Set<ID>
  let options: [HaruSelectionOption<ID>]
  var placeholder: String = "Select…"
  var multiSelect: Bool = false
  var columns: Int = 3
  var variant: HaruInputVariant = .inline
  var scale: HaruControlScale = .compact
  var popoverID: String? = nil
  var popoverWidth: CGFloat = HaruMetrics.Menu.width
  var allowNesting: Bool = false
  let onSelect: (ID) -> Void
  var onClear: (() -> Void)? = nil

  @SwiftUI.State private var isPresented = false
  @SwiftUI.State private var fallbackID = UUID().uuidString
  @Environment(\.haruAccent) private var accent

  private var selectedSummary: (title: String, icon: String?, color: Color?, glyph: TaskPriorityGlyph?) {
    let chosen = options.filter { selectedIDs.contains($0.id) }
    guard let first = chosen.first else { return (placeholder, nil, nil, nil) }
    if chosen.count == 1 {
      return (first.title, first.systemImage, first.color, first.taskPriorityGlyph)
    }
    return ("\(first.title) +\(chosen.count - 1)", first.systemImage, first.color, first.taskPriorityGlyph)
  }

  var body: some View {
    Button {
      isPresented.toggle()
    } label: {
      let summary = selectedSummary
      HaruSelectionTrigger(
        accessibilityTitle: label,
        valueTitle: summary.title,
        isPlaceholder: selectedIDs.isEmpty,
        systemImage: summary.icon,
        taskPriorityGlyph: summary.glyph,
        iconColor: summary.color,
        variant: variant,
        scale: scale,
        isActive: isPresented
      )
    }
    .buttonStyle(.plain)
    .haruTooltip(label, description: selectedIDs.isEmpty ? nil : selectedSummary.title)
    .haruAnchoredPopover(
      id: popoverID ?? fallbackID,
      isPresented: $isPresented,
      allowNesting: allowNesting
    ) {
      VStack(alignment: .leading, spacing: 8) {
        let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 6), count: max(1, columns))
        LazyVGrid(columns: gridColumns, spacing: 6) {
          ForEach(options) { option in
            let selected = selectedIDs.contains(option.id)
            Button {
              guard option.isEnabled else { return }
              onSelect(option.id)
              if !multiSelect {
                isPresented = false
              }
            } label: {
              VStack(spacing: 4) {
                if let glyph = option.taskPriorityGlyph {
                  TaskPriorityGlyphView(glyph: glyph, size: 14)
                    .accessibilityHidden(true)
                } else if let icon = option.systemImage {
                  Image(systemName: icon)
                    .font(.system(size: HaruMetrics.iconSize + 2, weight: .medium))
                    .foregroundStyle(selected ? accent : (option.color ?? HaruColors.textSecondary))
                    .accessibilityHidden(true)
                }
                Text(option.title)
                  .font(HaruTypography.supporting)
                  .foregroundStyle(selected ? HaruColors.textPrimary : HaruColors.textSecondary)
                  .lineLimit(1)
              }
              .frame(maxWidth: .infinity)
              .frame(minHeight: HaruMetrics.controlHeight + 12)
              .padding(.horizontal, 6)
              .background(
                selected ? accent.opacity(0.14) : HaruColors.surfaceInput,
                in: RoundedRectangle(cornerRadius: HaruMetrics.cornerRadius, style: .continuous)
              )
            }
            .buttonStyle(.plain)
            .haruTooltip(option.tooltip)
            .disabled(!option.isEnabled)
            .accessibilityLabel(option.title)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
          }
        }

        if let onClear, !selectedIDs.isEmpty {
          Divider().overlay(HaruColors.borderSubtle)
          HaruButton("Clear \(label.lowercased())") {
            onClear()
            isPresented = false
          }
          .buttonStyle(.haru(.ghost, scale: .compact))
        }
      }
      .padding(HaruMetrics.popoverPadding + 2)
      .frame(width: popoverWidth)
    }
  }
}

/// A list of commands anchored to a custom trigger. Embedded selectors and
/// switches stay open while ordinary command buttons dismiss the list.
struct HaruActionPopover<Content: View, Trigger: View>: View {
  @ViewBuilder let content: () -> Content
  @ViewBuilder let label: () -> Trigger
  @SwiftUI.State private var presented = false
  @SwiftUI.State private var id = UUID().uuidString

  var body: some View {
    Button { presented.toggle() } label: { label() }
      .buttonStyle(.plain)
      .haruAnchoredPopover(id: id, isPresented: $presented, allowNesting: true) {
        HaruActionList(close: { presented = false }, content: content)
      }
  }
}

private enum HaruActionLayout {
  #if os(macOS)
    static let spacing = HaruMetrics.Menu.rowSpacing
    static let groupSpacing = spacing
    static let inset = HaruMetrics.Menu.padding
    static let minimumWidth: CGFloat = 176
  #else
    static let spacing: CGFloat = 6
    static let groupSpacing: CGFloat = 4
    static let inset: CGFloat = 10
    static let minimumWidth: CGFloat = 280
  #endif
}

#if os(macOS)
  // The popover may flip to either side. Test in screen coordinates so
  // the two menu windows can have different origins and backing scales.
  enum MenuCorridor {
    static func contains(_ point: CGPoint, from origin: CGPoint, toward rect: CGRect) -> Bool {
      guard !rect.isEmpty else { return false }
      let edge = origin.x < rect.minX ? rect.minX : rect.maxX
      guard origin.x < rect.minX || origin.x > rect.maxX else { return false }
      let progress = (point.x - origin.x) / (edge - origin.x)
      guard progress > 0, progress <= 1 else { return false }
      let y = point.y - origin.y
      return y >= (rect.minY - origin.y) * progress - 4
        && y <= (rect.maxY - origin.y) * progress + 4
    }
  }

  @MainActor private final class MenuAim {
    weak var panel: NSView?
    var owner: UUID?
    var origin: CGPoint?
    var last: CGPoint?

    func track(_ point: CGPoint) {
      origin = point
      last = point
    }

    func approaching(_ point: CGPoint, child: UUID) -> Bool {
      guard owner == child, let panel, let window = panel.window, window.isVisible,
        let origin, let last else { return false }
      let bounds = window.convertToScreen(panel.convert(panel.bounds, to: nil))
      self.last = point
      return abs(point.x - bounds.midX) <= abs(last.x - bounds.midX)
        && MenuCorridor.contains(point, from: origin, toward: bounds)
    }
  }

  private struct SubmenuBounds: NSViewRepresentable {
    let aim: MenuAim
    let id: UUID
    func makeNSView(context: Context) -> NSView {
      let view = NSView()
      aim.panel = view
      aim.owner = id
      return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
  }

  private struct HaruMenuContext {
    let aim: MenuAim
    let close: () -> Void
    @Binding var child: UUID?
  }

  private extension EnvironmentValues {
    @Entry var haruMenuContext: HaruMenuContext? = nil
  }
#endif

struct CloseHaruActionList {
  let perform: () -> Void
  func callAsFunction() { perform() }
}

extension EnvironmentValues {
  @Entry var closeHaruActionList = CloseHaruActionList(perform: {})
}

struct HaruActionList<Content: View>: View {
  #if os(macOS)
    @SwiftUI.State private var openSubmenu: UUID?
    @SwiftUI.State private var aim = MenuAim()
  #endif
  let close: () -> Void
  @ViewBuilder let content: () -> Content

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: HaruActionLayout.spacing) {
        content()
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(HaruActionLayout.inset)
      #if os(macOS)
        .environment(\.haruMenuContext, HaruMenuContext(aim: aim, close: close, child: $openSubmenu))
        .labelStyle(HaruActionLabelStyle())
      #else
        .labelStyle(.titleAndIcon)
      #endif
      .toggleStyle(.switch)
      .environment(\.closeHaruActionList, CloseHaruActionList(perform: close))
      .buttonStyle(HaruCommandRowStyle(close: close))
    }
    .scrollBounceBehavior(.basedOnSize)
    .frame(minWidth: HaruActionLayout.minimumWidth, maxWidth: max(HaruActionLayout.minimumWidth, HaruMetrics.Menu.width), maxHeight: HaruMetrics.Menu.maxHeight)
    .fixedSize(horizontal: true, vertical: true)
    #if os(iOS)
      .presentationDetents([.medium, .large])
    #endif
  }
}

private struct HaruCommandRowStyle: PrimitiveButtonStyle {
  #if os(macOS)
    @Environment(\.haruMenuContext) private var menu
  #endif
  let close: () -> Void

  func makeBody(configuration: Configuration) -> some View {
    Button(role: configuration.role) {
      close()
      configuration.trigger()
    } label: {
      configuration.label
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .buttonStyle(HaruActionRowStyle { inside in
      #if os(macOS)
        if inside { menu?.child = nil }
      #endif
    })
  }
}

#if os(macOS)
  private struct HaruActionLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
      HStack(spacing: HaruMetrics.iconTextSpacing) {
        configuration.icon
          .frame(width: 16)
          .opacity(0.8)
        configuration.title
      }
    }
  }
#endif

private struct HaruActionRowStyle: ButtonStyle {
  var group: UUID? = nil
  var changed: ((Bool) -> Void)? = nil
  func makeBody(configuration: Configuration) -> some View {
    #if os(macOS)
      Row(configuration: configuration, group: group, changed: changed)
    #else
      HaruButtonStyle(variant: .ghost, expand: true).makeBody(configuration: configuration)
    #endif
  }

  #if os(macOS)
    private struct Row: View {
      let configuration: ButtonStyleConfiguration
      let group: UUID?
      @Environment(\.haruMenuContext) private var menu
      @SwiftUI.State private var deferred = false
      let changed: ((Bool) -> Void)?
      @Environment(\.isEnabled) private var enabled
      @SwiftUI.State private var hovered = false

      var body: some View {
        configuration.label
          .font(HaruTypography.input)
          .foregroundStyle(configuration.role == .destructive ? HaruColors.destructive : HaruColors.textPrimary)
          .padding(.horizontal, HaruMetrics.Menu.rowInset)
          .frame(maxWidth: .infinity, minHeight: HaruMetrics.Menu.rowHeight, alignment: .leading)
          .contentShape(Rectangle())
          .background(
            configuration.isPressed ? HaruColors.surfacePressed :
              (hovered && enabled ? HaruColors.surfaceHover : .clear),
            in: RoundedRectangle(cornerRadius: HaruMetrics.cornerRadius)
          )
          .opacity(enabled ? 1 : 0.45)
          .haruHover(navigation: menu?.child != nil) { inside in
            if inside, let menu, let child = menu.child {
              if child == group {
                menu.aim.track(NSEvent.mouseLocation)
              } else if !hovered, menu.aim.approaching(NSEvent.mouseLocation, child: child) {
                if !deferred { deferred = true }
                return
              }
            }
            if deferred { deferred = false }
            guard hovered != inside else { return }
            hovered = inside
            changed?(inside)
          }
          .task(id: deferred) {
            guard deferred else { return }
            do { try await Task.sleep(for: .milliseconds(260)) } catch { return }
            guard deferred, !Task.isCancelled else { return }
            deferred = false
            hovered = true
            changed?(true)
          }
      }
    }
  #endif
}

/// Menu commands cascade on macOS. Standalone settings and touch controls disclose inline.
struct HaruActionGroup<Content: View>: View {
  let title: String
  let systemImage: String?
  @ViewBuilder let content: () -> Content
  @SwiftUI.State private var expanded = false

  init(_ title: String, systemImage: String? = nil, @ViewBuilder content: @escaping () -> Content) {
    self.title = title
    self.systemImage = systemImage
    self.content = content
  }

  #if os(macOS)
    @Environment(\.haruMenuContext) private var menu
    @Environment(\.isEnabled) private var enabled
    @SwiftUI.State private var id = UUID()
    @SwiftUI.State private var hovering = false
  #endif

  var body: some View {
    #if os(macOS)
      if let menu {
        let presented = Binding(
          get: { menu.child == id },
          set: { show in
            if show { menu.aim.track(NSEvent.mouseLocation); menu.child = id }
            else if menu.child == id { menu.child = nil }
          }
        )
        Button { presented.wrappedValue = true } label: { label }
          .buttonStyle(HaruActionRowStyle(group: id) { hovering = $0 })
          .background(
            presented.wrappedValue ? HaruColors.surfaceHover : .clear,
            in: RoundedRectangle(cornerRadius: HaruMetrics.cornerRadius)
          )
          .task(id: hovering) {
            guard hovering, enabled else { return }
            #if TASKS
              // Keep a short dwell so crossing a row doesn't open it.
              try? await Task.sleep(for: .milliseconds(80))
            #else
              try? await Task.sleep(for: .milliseconds(180))
            #endif
            guard !Task.isCancelled else { return }
            presented.wrappedValue = true
          }
          .onKeyPress(.rightArrow) {
            presented.wrappedValue = true
            return .handled
          }
          .haruAnchoredPopover(id: id.uuidString, isPresented: presented, edge: .trailing, allowNesting: true) {
            HaruActionList(close: {
              presented.wrappedValue = false
              menu.close()
            }, content: content)
            .background(SubmenuBounds(aim: menu.aim, id: id).allowsHitTesting(false))
            .onKeyPress(.leftArrow) {
              presented.wrappedValue = false
              return .handled
            }
          }
      } else {
        disclosure
      }
    #else
      disclosure
    #endif
  }

  private var label: some View {
    HStack {
      if let systemImage {
        Label(title, systemImage: systemImage)
      } else {
        Text(title)
      }
      Spacer(minLength: 4)
      Image(systemName: expanded ? "chevron.down" : "chevron.forward")
        .font(.caption)
        .foregroundStyle(HaruColors.textSecondary)
        .accessibilityHidden(true)
    }
  }

  private var disclosure: some View {
    VStack(alignment: .leading, spacing: HaruActionLayout.groupSpacing) {
      Button { expanded.toggle() } label: { label }
        .buttonStyle(HaruActionRowStyle())
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")

      if expanded {
        VStack(alignment: .leading, spacing: HaruActionLayout.groupSpacing) {
          content()
        }
        .padding(.leading, 12)
        .overlay(alignment: .leading) {
          Rectangle().fill(HaruColors.borderSubtle).frame(width: 1)
        }
      }
    }
  }
}

/// Text tabs with a neutral capsule behind the current selection.
struct HaruSegmentedTabs<Option: Hashable>: View {
  struct Item: Identifiable {
    let value: Option
    let title: String
    let help: String?
    var id: Option { value }
    init(_ value: Option, title: String, help: String? = nil) {
      self.value = value
      self.title = title
      self.help = help
    }
  }

  let items: [Item]
  @Binding var selection: Option
  var expand = false
  @SwiftUI.State private var hovered: Option?

  var body: some View {
    HStack(spacing: 4) {
      ForEach(items) { item in
        let active = selection == item.value
        let isHovered = hovered == item.value
        Button {
          selection = item.value
        } label: {
          Text(item.title)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(active ? Color.primary : Color.secondary)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(maxWidth: expand ? .infinity : nil, minHeight: 24)
            .background {
              if active {
                Capsule().fill(HaruColors.primaryTone(opacity: 0.09))
              } else if isHovered {
                Capsule().strokeBorder(HaruColors.primaryTone(opacity: 0.2), lineWidth: 1)
              }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .haruTooltip(item.help ?? "")
        .accessibilityAddTraits(active ? .isSelected : [])
        #if os(macOS)
          .onHover { hovering in
            hovered = hovering ? item.value : (hovered == item.value ? nil : hovered)
          }
        #endif
      }
    }
  }
}
