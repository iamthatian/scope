import SwiftUI

// MARK: - HaruReferencePicker

/// Searchable domain-object reference picker for projects, parent tasks, dependencies,
/// notes, notebooks, and cross-app references.
/// Supports local filtering or cancellable debounced async search, recently used items,
/// graceful missing-reference fallback, and optional create-new action.
struct HaruReferencePicker<ID: Hashable>: View {
  let label: String
  let selection: ID?
  let options: [HaruSelectionOption<ID>]
  var recentIDs: [ID] = []
  var placeholder: String = "Select…"
  var missingLabel: String = "Missing reference"
  var searchPlaceholder: String = "Search…"
  var variant: HaruInputVariant = .inline
  var scale: HaruControlScale = .compact
  var popoverID: String? = nil
  var popoverWidth: CGFloat = 260
  var expand: Bool = false
  var onQueryChanged: ((String) async throws -> [HaruSelectionOption<ID>])? = nil
  var onClear: (() -> Void)? = nil
  var onCreateNew: ((String) -> Void)? = nil
  let onSelect: (ID) -> Void

  @SwiftUI.State private var isPresented = false
  @SwiftUI.State private var query = ""
  @SwiftUI.State private var asyncResults: [HaruSelectionOption<ID>]? = nil
  @SwiftUI.State private var isLoading = false
  @SwiftUI.State private var searchError: String? = nil
  @SwiftUI.State private var highlightedID: ID? = nil
  @SwiftUI.State private var source: NavigationSource = .keyboard
  @SwiftUI.State private var searchTask: Task<Void, Never>? = nil
  @SwiftUI.State private var fallbackID = UUID().uuidString

  private var selectedOption: HaruSelectionOption<ID>? {
    guard let selection else { return nil }
    return options.first(where: { $0.id == selection })
      ?? asyncResults?.first(where: { $0.id == selection })
  }

  private var triggerTitle: String {
    if let selectedOption { return selectedOption.title }
    if selection != nil { return missingLabel }
    return placeholder
  }

  private var isMissingReference: Bool {
    selection != nil && selectedOption == nil
  }

  private var displayedOptions: [HaruSelectionOption<ID>] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if let asyncResults, !trimmed.isEmpty {
      return asyncResults
    }
    if trimmed.isEmpty {
      if recentIDs.isEmpty { return options }
      let recentSet = Set(recentIDs)
      let recents = recentIDs.compactMap { id in options.first(where: { $0.id == id }) }
      let rest = options.filter { !recentSet.contains($0.id) }
      return recents + rest
    }
    let state = HaruSelectionState<ID>(query: query)
    return state.filteredOptions(from: options)
  }

  var body: some View {
    Button {
      isPresented.toggle()
    } label: {
      HaruSelectionTrigger(
        accessibilityTitle: label,
        valueTitle: triggerTitle,
        isPlaceholder: selection == nil,
        systemImage: isMissingReference ? "exclamationmark.triangle" : selectedOption?.systemImage,
        iconColor: isMissingReference ? HaruColors.validationWarning : selectedOption?.color,
        dotColor: selectedOption?.systemImage == nil && !isMissingReference ? selectedOption?.color : nil,
        variant: variant,
        scale: scale,
        isActive: isPresented,
        expand: expand
      )
    }
    .buttonStyle(.plain)
    .haruTooltip(label, description: selection == nil ? nil : triggerTitle)
    .haruAnchoredPopover(
      id: popoverID ?? fallbackID,
      isPresented: $isPresented,
      onDismiss: {
        searchTask?.cancel()
        query = ""
        asyncResults = nil
        searchError = nil
      }
    ) {
      popoverBody
        .frame(width: popoverWidth)
    }
  }

  private var popoverBody: some View {
    let visible = displayedOptions
    return VStack(alignment: .leading, spacing: 6) {
      HaruSearchField(
        text: $query,
        placeholder: searchPlaceholder,
        variant: .subtle,
        scale: .compact,
        autoFocus: true,
        onSubmit: { commitHighlighted(in: visible) },
        onEscape: { isPresented = false }
      )

      if isLoading {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("Searching…")
            .font(HaruTypography.supporting)
            .foregroundStyle(HaruColors.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, 14)
      } else if let searchError {
        HaruFieldMessage(validation: .error(searchError))
          .padding(.horizontal, 6)
          .padding(.vertical, 8)
      } else if visible.isEmpty {
        Text(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "No items available" : "No matching items")
          .font(HaruTypography.supporting)
          .foregroundStyle(HaruColors.textTertiary)
          .frame(maxWidth: .infinity, alignment: .center)
          .padding(.vertical, 14)
      } else {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
              ForEach(visible) { option in
                HaruSelectionRow(
                  option: option,
                  isSelected: selection == option.id,
                  isHighlighted: highlightedID == option.id,
                  onSelect: {
                    onSelect(option.id)
                    isPresented = false
                  },
                  onHoverChanged: { hovering in
                    guard hovering, option.isEnabled, source != .pointer || highlightedID != option.id else { return }
                    source = .pointer
                    highlightedID = option.id
                  }
                )
                .id(option.id)
              }
            }
          }
          .frame(maxHeight: 280)
          .fixedSize(horizontal: false, vertical: true)
          .onChange(of: highlightedID) { _, newID in
            if source == .keyboard, let newID { proxy.scrollTo(newID, anchor: .center) }
          }
        }
      }

      footerBar
    }
    .padding(HaruMetrics.popoverPadding)
    .onKeyPress(.downArrow) {
      guard !HaruIMEState.hasMarkedText else { return .ignored }
      moveHighlight(by: 1, in: visible)
      return .handled
    }
    .onKeyPress(.upArrow) {
      guard !HaruIMEState.hasMarkedText else { return .ignored }
      moveHighlight(by: -1, in: visible)
      return .handled
    }
    .onKeyPress(.escape) {
      guard !HaruIMEState.hasMarkedText else { return .ignored }
      isPresented = false
      return .handled
    }
    .onChange(of: query) { _, newQuery in
      handleQueryChange(newQuery)
    }
    .onAppear {
      reconcileHighlight(in: visible)
    }
  }

  @ViewBuilder
  private var footerBar: some View {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let canCreate = onCreateNew != nil && !trimmed.isEmpty
      && !displayedOptions.contains(where: { $0.title.localizedCaseInsensitiveCompare(trimmed) == .orderedSame })

    if canCreate || (onClear != nil && selection != nil) {
      Divider().overlay(HaruColors.borderSubtle)
      HStack {
        if canCreate, let onCreateNew {
          Button {
            onCreateNew(trimmed)
            isPresented = false
          } label: {
            Label("Create \"\(trimmed)\"", systemImage: "plus")
          }
          .buttonStyle(.haru(.ghost, scale: .compact))
          .haruTooltip("Create \"\(trimmed)\"")
        }
        Spacer(minLength: 0)
        if let onClear, selection != nil {
          HaruButton("Clear") {
            onClear()
            isPresented = false
          }
          .buttonStyle(.haru(.ghost, scale: .compact))
        }
      }
    }
  }

  private func handleQueryChange(_ newQuery: String) {
    searchTask?.cancel()
    searchError = nil
    let trimmed = newQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let onQueryChanged else {
      reconcileHighlight(in: displayedOptions)
      return
    }
    if trimmed.isEmpty {
      asyncResults = nil
      isLoading = false
      reconcileHighlight(in: displayedOptions)
      return
    }
    isLoading = true
    searchTask = Task {
      try? await Task.sleep(for: .milliseconds(120))
      guard !Task.isCancelled else { return }
      do {
        let fetched = try await onQueryChanged(trimmed)
        guard !Task.isCancelled else { return }
        asyncResults = fetched
        isLoading = false
        reconcileHighlight(in: fetched)
      } catch {
        guard !Task.isCancelled else { return }
        isLoading = false
        searchError = error.localizedDescription
      }
    }
  }

  private func reconcileHighlight(in visible: [HaruSelectionOption<ID>]) {
    var session = HaruSelectionState<ID>(
      committedIDs: selection.map { [$0] } ?? [],
      highlightedID: highlightedID
    )
    source = .keyboard
    session.reconcileHighlight(in: visible)
    highlightedID = session.highlightedID
  }

  private func moveHighlight(by delta: Int, in visible: [HaruSelectionOption<ID>]) {
    var session = HaruSelectionState<ID>(highlightedID: highlightedID)
    source = .keyboard
    session.moveHighlight(by: delta, in: visible)
    highlightedID = session.highlightedID
  }

  private func commitHighlighted(in visible: [HaruSelectionOption<ID>]) {
    guard let id = highlightedID,
      visible.contains(where: { $0.id == id && $0.isEnabled })
    else { return }
    onSelect(id)
    isPresented = false
  }
}

// MARK: - HaruAutocomplete

/// Inline autocomplete composed from `HaruSearchField` + anchored `HaruSelectionList`.
/// Keeps keyboard focus inside the input while navigating suggestions.
struct HaruAutocomplete<ID: Hashable>: View {
  @Binding var query: String
  let options: [HaruSelectionOption<ID>]
  var placeholder: String = "Type to search…"
  var variant: HaruInputVariant = .subtle
  var scale: HaruControlScale = .regular
  var popoverID: String? = nil
  let onSelect: (HaruSelectionOption<ID>) -> Void

  @SwiftUI.State private var isPresented = false
  @SwiftUI.State private var highlightedID: ID? = nil
  @SwiftUI.State private var source: NavigationSource = .keyboard
  @SwiftUI.State private var fallbackID = UUID().uuidString

  private var matches: [HaruSelectionOption<ID>] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return [] }
    return HaruSelectionState<ID>(query: trimmed).filteredOptions(from: options)
  }

  var body: some View {
    HaruSearchField(
      text: $query,
      placeholder: placeholder,
      variant: variant,
      scale: scale,
      onSubmit: {
        if let id = highlightedID,
          let match = matches.first(where: { $0.id == id && $0.isEnabled })
        {
          onSelect(match)
          isPresented = false
        }
      },
      onEscape: { isPresented = false }
    )
    .onKeyPress(.downArrow) {
      guard isPresented, !HaruIMEState.hasMarkedText else { return .ignored }
      var session = HaruSelectionState<ID>(highlightedID: highlightedID)
      source = .keyboard
      session.moveHighlight(by: 1, in: matches)
      highlightedID = session.highlightedID
      return .handled
    }
    .onKeyPress(.upArrow) {
      guard isPresented, !HaruIMEState.hasMarkedText else { return .ignored }
      var session = HaruSelectionState<ID>(highlightedID: highlightedID)
      source = .keyboard
      session.moveHighlight(by: -1, in: matches)
      highlightedID = session.highlightedID
      return .handled
    }
    .onChange(of: query) { _, newValue in
      let hasText = !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      isPresented = hasText && !matches.isEmpty
      var session = HaruSelectionState<ID>(highlightedID: highlightedID)
      source = .keyboard
      session.reconcileHighlight(in: matches)
      highlightedID = session.highlightedID
    }
    .haruAnchoredPopover(
      id: popoverID ?? fallbackID,
      isPresented: $isPresented
    ) {
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(matches) { option in
              HaruSelectionRow(
                option: option,
                isSelected: false,
                isHighlighted: highlightedID == option.id,
                onSelect: {
                  onSelect(option)
                  isPresented = false
                },
                onHoverChanged: { hovering in
                  guard hovering, option.isEnabled, source != .pointer || highlightedID != option.id else { return }
                  source = .pointer
                  highlightedID = option.id
                }
              )
            }
          }
        }
        .onChange(of: highlightedID) { _, id in
          if source == .keyboard, let id { proxy.scrollTo(id) }
        }
      }
      .padding(HaruMetrics.popoverPadding)
      .frame(width: 240)
      .frame(maxHeight: 240)
      .fixedSize(horizontal: false, vertical: true)
    }
  }
}
