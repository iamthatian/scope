#if TASKS
  import SwiftUI
  #if os(macOS)
    import AppKit
  #endif

  // MARK: - Wrapping Flow Layout for Property Chips

  struct TaskPropertyFlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    // Reuse both the intrinsic measurements and the line breaks. Proposals
    // can change as a card is resized, and placement may use a narrower width.
    struct Cache {
      let sizes: [CGSize]
      var positions: [CGPoint]
      var size = CGSize.zero
      var width: CGFloat?
      var spacing: CGFloat = 0
      var lineSpacing: CGFloat = 0
    }

    func makeCache(subviews: Subviews) -> Cache {
      Cache(sizes: subviews.map { $0.sizeThatFits(.unspecified) },
            positions: Array(repeating: .zero, count: subviews.count))
    }

    private func arrange(width: CGFloat, cache: inout Cache) {
      guard cache.width != width || cache.spacing != spacing || cache.lineSpacing != lineSpacing else { return }
      cache.width = width
      cache.spacing = spacing
      cache.lineSpacing = lineSpacing
      var first = 0
      var y: CGFloat = 0
      var widest: CGFloat = 0
      while first < cache.sizes.count {
        var last = first
        var x: CGFloat = 0
        var height: CGFloat = 0
        while last < cache.sizes.count {
          let size = cache.sizes[last]
          let start = last == first ? 0 : x + spacing
          if last > first && start + size.width > width { break }
          cache.positions[last].x = start
          x = start + size.width
          height = max(height, size.height)
          last += 1
        }
        if first > 0 { y += lineSpacing }
        for i in first..<last { cache.positions[i].y = y + (height - cache.sizes[i].height) / 2 }
        widest = max(widest, x)
        y += height
        first = last
      }
      cache.size = CGSize(width: min(width, widest), height: y)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
      arrange(width: proposal.width ?? .infinity, cache: &cache)
      return cache.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
      arrange(width: bounds.width, cache: &cache)
      for i in subviews.indices {
        let point = cache.positions[i]
        subviews[i].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y),
                          proposal: .unspecified)
      }
    }
  }

  // MARK: - macOS IME-Safe Title Input

  #if os(macOS)
    private struct ComposerTitleField: NSViewRepresentable {
      @Binding var text: String
      @Binding var isComposingIME: Bool
      @Binding var caretOffset: Int?
      let placeholder: String
      let focusNonce: Int
      let onSubmit: () -> Void
      let onContinueSubmit: () -> Void
      let onReturn: () -> Void
      let onMoveUp: () -> Bool
      let onMoveDown: () -> Bool
      let onEscape: () -> Void

      func makeCoordinator() -> Coordinator { Coordinator(self) }

      func sizeThatFits(
        _ proposal: ProposedViewSize, nsView: NSTextField, context: Context
      ) -> CGSize? {
        CGSize(width: proposal.width ?? 480, height: 26)
      }

      func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.delegate = context.coordinator
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 17, weight: .regular)
        field.textColor = .labelColor
        field.placeholderString = placeholder
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.setAccessibilityLabel(placeholder)
        context.coordinator.lastFocusNonce = focusNonce
        DispatchQueue.main.async {
          field.window?.makeFirstResponder(field)
        }
        return field
      }

      func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        nsView.isEnabled = context.environment.isEnabled
        if nsView.placeholderString != placeholder {
          nsView.placeholderString = placeholder
        }
        let editor = nsView.currentEditor() as? NSTextView
        let composing = editor?.hasMarkedText() == true
        if !composing && nsView.stringValue != text {
          nsView.stringValue = text
        }
        if context.coordinator.lastFocusNonce != focusNonce {
          context.coordinator.lastFocusNonce = focusNonce
          DispatchQueue.main.async {
            nsView.window?.makeFirstResponder(nsView)
            nsView.currentEditor()?.selectedRange = NSRange(
              location: (nsView.stringValue as NSString).length, length: 0)
          }
        }
      }

      final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: ComposerTitleField
        var lastFocusNonce = -1

        init(_ parent: ComposerTitleField) {
          self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
          guard let field = obj.object as? NSTextField else { return }
          let editor = field.currentEditor() as? NSTextView
          let composing = editor?.hasMarkedText() == true
          if parent.isComposingIME != composing {
            parent.isComposingIME = composing
          }
          if let sel = editor?.selectedRange {
            parent.caretOffset = sel.location
          }
          if parent.text != field.stringValue {
            parent.text = field.stringValue
          }
        }

        func control(
          _ control: NSControl,
          textView: NSTextView,
          doCommandBy commandSelector: Selector
        ) -> Bool {
          // Active IME composition always takes precedence over shortcuts.
          if textView.hasMarkedText() {
            if !parent.isComposingIME { parent.isComposingIME = true }
            return false
          }
          if parent.isComposingIME { parent.isComposingIME = false }

          let flags = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []

          switch commandSelector {
          case #selector(NSResponder.moveUp(_:)):
            return parent.onMoveUp()
          case #selector(NSResponder.moveDown(_:)):
            return parent.onMoveDown()
          case #selector(NSResponder.insertNewline(_:)),
            #selector(NSResponder.insertLineBreak(_:)):
            if flags.contains(.command) && flags.contains(.shift) {
              parent.onContinueSubmit()
              return true
            }
            if flags.contains(.command) {
              parent.onSubmit()
              return true
            }
            parent.onReturn()
            return true
          case #selector(NSResponder.cancelOperation(_:)):
            parent.onEscape()
            return true
          default:
            return false
          }
        }
      }
    }
  #endif

  // MARK: - Task Composer View (Shared macOS + iOS)

  struct TaskComposerView: View {
    @ObservedObject var w: TaskList
    @ObservedObject var coordinator: TaskComposerCoordinator
    var maxHeight: CGFloat = 520
    var inline: Bool = false

    #if os(macOS)
      @StateObject private var draftEditor = DraftEditor()
    #endif
    @SwiftUI.State private var showDestinationPopover = false
    @SwiftUI.State private var showSchedulePopover = false
    @SwiftUI.State private var showStatusPopover = false
    @SwiftUI.State private var showPriorityPopover = false
    @SwiftUI.State private var showTagPopover = false
    @SwiftUI.State private var showDeadlinePopover = false
    @SwiftUI.State private var showRecurrencePopover = false
    @SwiftUI.State private var showParentPopover = false
    @SwiftUI.State private var showReminderPopover = false
    @SwiftUI.State private var showDurationPopover = false
    @SwiftUI.State private var showSubtasks = false
    @SwiftUI.State private var autocompleteCursor = 0

    @FocusState private var iosTitleFocused: Bool
    @FocusState private var descriptionFocused: Bool
    @FocusState private var subtaskFocused: Bool

    private var activeProject: CollectionRecord? {
      guard let pid = coordinator.effectiveProjectID else { return nil }
      return w.catalog.records.first { $0.kind == .project && $0.id == pid && $0.removed != true }
    }

    private var availableStages: [Stage] {
      let all = activeProject?.planning?.stages ?? Stage.standard
      return all.filter { $0.category != "done" && $0.category != "canceled" }
    }

    private var defaultStageID: String {
      availableStages.first(where: { $0.category == "ready" })?.id
        ?? availableStages.first?.id ?? "ready"
    }

    private var activeStage: Stage? {
      guard let sid = coordinator.effectiveStatusID else { return nil }
      return availableStages.first { $0.id == sid }
    }

    private var assignedTags: [CollectionRecord] {
      let byID = Dictionary(uniqueKeysWithValues: w.catalog.groups(.tag).map { ($0.id, $0) })
      return coordinator.effectiveTagIDs.compactMap { byID[$0] }
    }

    private var activeParent: Todo? {
      guard let pid = coordinator.effectiveParentID, let uuid = UUID(uuidString: pid) else {
        return nil
      }
      return w.item(uuid)
    }

    private var hasAnyPopoverOpen: Bool {
      showDestinationPopover || showSchedulePopover || showStatusPopover || showPriorityPopover
        || showTagPopover || showDeadlinePopover || showRecurrencePopover || showParentPopover
        || showReminderPopover || showDurationPopover
    }

    private func closeOpenPopovers() -> Bool {
      guard hasAnyPopoverOpen else { return false }
      showDestinationPopover = false
      showSchedulePopover = false
      showStatusPopover = false
      showPriorityPopover = false
      showTagPopover = false
      showDeadlinePopover = false
      showRecurrencePopover = false
      showParentPopover = false
      showReminderPopover = false
      showDurationPopover = false
      return true
    }

    private var autocompleteMatches: [InputOption] {
      coordinator.nlpPlan?.matches ?? []
    }

    private var recognizedSpans: [InputPlan.Span] {
      coordinator.nlpPlan?.spans ?? []
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        VStack(alignment: .leading, spacing: 6) {
          titleInputRow

          if !autocompleteMatches.isEmpty {
            autocompleteBar
          } else if !recognizedSpans.isEmpty {
            recognizedSpansBar
          }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)

        ScrollView {
          VStack(alignment: .leading, spacing: 8) {
            if coordinator.draft.habitGoal != nil {
              descriptionEditor
            } else {
            #if os(macOS)
              DraftWritingView(w: w, editor: draftEditor, text: $coordinator.draft.description,
                media: $coordinator.draft.media, files: $coordinator.draft.files,
                placeholder: String(localized: "Description…"))
                .frame(minHeight: 44, alignment: .topLeading)
            #else
              descriptionEditor.modifier(DraftFileInput(files: $coordinator.draft.files))
              DraftFileList(files: $coordinator.draft.files)
            #endif
            if showSubtasks || !coordinator.draft.subtasks.isEmpty {
              subtasksSection
            }
            }
          }
          .padding(.horizontal, 16)
        }
        .frame(maxHeight: max(120, maxHeight - 110))
        .fixedSize(horizontal: false, vertical: true)

        if let notice = coordinator.revalidationNotice {
          HStack(spacing: 6) {
            Image(systemName: "info.circle")
              .font(.system(size: 11.5))
            Text(notice)
              .font(.system(size: 12))
            Spacer()
            Button {
              coordinator.revalidationNotice = nil
            } label: {
              Image(systemName: "xmark")
                .font(.system(size: 10, weight: .medium))
            }
            .buttonStyle(.plain)
            .haruTooltip(String(localized: "Dismiss"))
          }
          .foregroundStyle(.secondary)
          .padding(.horizontal, 16)
        }

        if let error = coordinator.validationError {
          HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
              .font(.system(size: 11.5))
            Text(error)
              .font(.system(size: 12))
              .lineLimit(2)
            Spacer()
          }
          .foregroundStyle(HaruColors.validationError)
          .padding(.horizontal, 16)
        }

        // Bottom control bar: destination, schedule, assigned chips, + menu, and trailing create button
        HStack(alignment: .bottom, spacing: 8) {
          TaskPropertyFlowLayout(spacing: 6, lineSpacing: 6) {
            if let currentGoal = coordinator.draft.habitGoal {
              let goal = Binding<HabitGoal>(
                get: { coordinator.draft.habitGoal ?? currentGoal },
                set: { if coordinator.draft.habitGoal != nil { coordinator.draft.habitGoal = $0 } }
              )
              HabitGoalControl(goal: goal, creating: true)
              HabitListControl(catalog: w.catalog, selection: $coordinator.draft.projectID.value)
              HStack(spacing: 4) {
                Image(systemName: "bell").foregroundStyle(.secondary)
                HabitTimeControl(title: "Reminder", minute: $coordinator.draft.habitReminder)
              }
            } else {
            destinationChip
            #if os(macOS)
              DraftPaperclip(editor: draftEditor)
            #else
              DraftFileButton(files: $coordinator.draft.files)
            #endif
            scheduleChip
            if let stage = activeStage {
              statusChip(stage)
            }
            if let priority = coordinator.effectivePriority {
              priorityChip(priority)
            }
            if !assignedTags.isEmpty {
              tagsChip
            }
            if let deadline = coordinator.effectiveDeadline {
              deadlineChip(deadline)
            }
            if let recurrence = coordinator.effectiveRecurrence {
              recurrenceChip(recurrence)
            }
            if !inline, let parent = activeParent {
              parentChip(parent)
            }
            if let duration = coordinator.effectiveDuration {
              durationChip(duration)
            }
            if let reminder = coordinator.effectiveReminder {
              reminderChip(reminder)
            }
            additionalPropertiesButton
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)

          if inline {
            Button("Cancel") {
              coordinator.dismiss()
            }
            .buttonStyle(.plain)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4.5)
            .haruTooltip(String(localized: "Cancel"), shortcut: .escape)
            .accessibilityLabel("Cancel")
          }

          submitButton
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
        .padding(.top, 2)
      }
      .fixedSize(horizontal: false, vertical: true)
      .background(
        RoundedRectangle(cornerRadius: inline ? 12 : 14, style: .continuous)
          .fill(Paper())
      )
      .overlay(
        RoundedRectangle(cornerRadius: inline ? 12 : 14, style: .continuous)
          .stroke(HaruColors.primaryTone(opacity: inline ? 0.12 : 0.10), lineWidth: 0.75)
      )
      .shadow(
        color: HaruColors.blackOverlay(opacity: inline ? 0.05 : 0.16),
        radius: inline ? 6 : 22,
        y: inline ? 2 : 10
      )
      .shadow(
        color: HaruColors.blackOverlay(opacity: inline ? 0.03 : 0.06),
        radius: inline ? 1.5 : 3,
        y: 1
      )
      .onChange(of: coordinator.draft.title) {
        autocompleteCursor = 0
        coordinator.validationError = nil
        coordinator.scheduleNLP(in: w)
      }
      .onChange(of: coordinator.focusDescriptionNonce) {
        #if os(macOS)
          let view = draftEditor.owner.view
          view.window?.makeFirstResponder(view)
        #else
          DispatchQueue.main.async { descriptionFocused = true }
        #endif
      }
      #if os(iOS)
        .onAppear {
          DispatchQueue.main.async { iosTitleFocused = true }
        }
        .onChange(of: coordinator.focusTitleNonce) {
          DispatchQueue.main.async { iosTitleFocused = true }
        }
      #endif
      #if os(macOS)
        .onKeyPress(.escape) {
          handleEscape()
          return .handled
        }
        .onKeyPress(keys: [.return]) { press in
          if press.modifiers == .command {
            coordinator.submit(in: w, continueAdding: false)
            return .handled
          }
          if press.modifiers == [.command, .shift] {
            coordinator.submit(in: w, continueAdding: true)
            return .handled
          }
          return .ignored
        }
      #endif
      .haruContextMenu(enabled: coordinator.hasUnsavedInput) {
        HaruButton("Discard draft", role: .destructive) { coordinator.requestDiscard() }
      }
    }

    // MARK: - Title Input

    @ViewBuilder private var titleInputRow: some View {
      #if os(macOS)
        ComposerTitleField(
          text: $coordinator.draft.title,
          isComposingIME: $coordinator.isComposingIME,
          caretOffset: $coordinator.caretOffset,
          placeholder: coordinator.draft.habitGoal != nil ? "Habit name" : inline ? "Subtask title" : "What needs to be done?",
          focusNonce: coordinator.focusTitleNonce,
          onSubmit: {
            coordinator.submit(in: w, continueAdding: false)
          },
          onContinueSubmit: {
            coordinator.submit(in: w, continueAdding: true)
          },
          onReturn: {
            if !autocompleteMatches.isEmpty {
              let idx = min(autocompleteCursor, autocompleteMatches.count - 1)
              coordinator.acceptAutocompleteOption(autocompleteMatches[idx], in: w)
            } else {
              coordinator.revealDescription()
            }
          },
          onMoveUp: {
            guard !autocompleteMatches.isEmpty else { return false }
            autocompleteCursor = max(0, autocompleteCursor - 1)
            return true
          },
          onMoveDown: {
            guard !autocompleteMatches.isEmpty else { return false }
            autocompleteCursor = min(autocompleteMatches.count - 1, autocompleteCursor + 1)
            return true
          },
          onEscape: {
            handleEscape()
          }
        )
        .frame(height: 26)
      #else
        TextField(
          coordinator.draft.habitGoal != nil ? "Habit name" : inline ? "Subtask title" : "What needs to be done?", text: $coordinator.draft.title,
          axis: .vertical
        )
          .font(.system(size: 17, weight: .regular))
          .lineLimit(1...4)
          .focused($iosTitleFocused)
          .submitLabel(.done)
          .accessibilityLabel(coordinator.draft.habitGoal == nil ? "Task title" : "Habit name")
          .onSubmit {
            if !autocompleteMatches.isEmpty {
              coordinator.acceptAutocompleteOption(autocompleteMatches[0], in: w)
            } else {
              coordinator.submit(in: w, continueAdding: false)
            }
          }
      #endif
    }

    // MARK: - NLP Autocomplete & Recognized Spans

    private var autocompleteBar: some View {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 6) {
          ForEach(Array(autocompleteMatches.prefix(6).enumerated()), id: \.offset) { idx, option in
            let selected = idx == min(autocompleteCursor, autocompleteMatches.count - 1)
            Button {
              coordinator.acceptAutocompleteOption(option, in: w)
            } label: {
              HStack(spacing: 4) {
                Text(option.name)
                  .font(.system(size: 12, weight: selected ? .semibold : .medium))
                Text(option.kind)
                  .font(.system(size: 10.5))
                  .foregroundStyle(.secondary)
              }
              .padding(.horizontal, 8)
              .padding(.vertical, 3.5)
              .background(
                selected ? Kind.tasks.tint.opacity(0.16) : HaruColors.primaryTone(opacity: 0.05),
                in: RoundedRectangle(cornerRadius: 6)
              )
            }
            .buttonStyle(.plain)
            .haruTooltip(option.name)
          }
        }
      }
    }

    private var recognizedSpansBar: some View {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 6) {
          ForEach(recognizedSpans, id: \.start) { span in
            Button {
              coordinator.dismissNLPSpan(span, in: w)
            } label: {
              HStack(spacing: 4) {
                Text(span.text)
                  .font(.system(size: 11.5, weight: .medium))
                Image(systemName: "arrow.uturn.backward")
                  .font(.system(size: 9.5))
                  .foregroundStyle(.secondary)
              }
              .foregroundStyle(Kind.tasks.tint)
              .padding(.horizontal, 7)
              .padding(.vertical, 2.5)
              .background(Kind.tasks.tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .haruTooltip("Keep \"\(span.text)\" as literal title text")
            .accessibilityLabel("Keep \(span.text) as literal text")
          }
        }
      }
    }

    // MARK: - Description Editor

    private var descriptionEditor: some View {
      let lines = max(
        2, coordinator.draft.description.split(separator: "\n", omittingEmptySubsequences: false).count
      )
      let editorHeight = min(220, max(44, CGFloat(lines) * 20 + 4))
      return ZStack(alignment: .topLeading) {
        if coordinator.draft.description.isEmpty {
          Text("Description…")
            .font(.system(size: 13.5))
            .foregroundStyle(.tertiary)
            .padding(.top, 1)
            .padding(.leading, 5)
            .allowsHitTesting(false)
        }
        TextEditor(text: $coordinator.draft.description)
          .font(.system(size: 13.5))
          .scrollContentBackground(.hidden)
          .focused($descriptionFocused)
          .frame(height: editorHeight)
          .accessibilityLabel("Task description")
      }
    }

    // MARK: - Subtasks Section (Expanded from + Menu)

    private var subtasksSection: some View {
      VStack(alignment: .leading, spacing: 5) {
        ForEach(Array(coordinator.draft.subtasks.enumerated()), id: \.offset) { idx, title in
          HStack(spacing: 6) {
            Image(systemName: "circle")
              .font(.system(size: 11))
              .foregroundStyle(.tertiary)
            Text(title)
              .font(.system(size: 13))
              .lineLimit(1)
            Spacer()
            Button {
              coordinator.draft.subtasks.remove(at: idx)
            } label: {
              Image(systemName: "xmark")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .haruTooltip(String(localized: "Remove subtask \(title)"))
            .accessibilityLabel("Remove subtask \(title)")
          }
        }
        HStack(spacing: 6) {
          Image(systemName: "plus")
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
          TextField("Add subtask…", text: $coordinator.pendingSubtaskText)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .focused($subtaskFocused)
            .onSubmit {
              let trimmed = coordinator.pendingSubtaskText.trimmingCharacters(
                in: .whitespacesAndNewlines)
              guard !trimmed.isEmpty else { return }
              coordinator.draft.subtasks.append(trimmed)
              coordinator.pendingSubtaskText = ""
            }
        }
      }
      .padding(.top, 2)
    }

    // MARK: - Property Chips (Stable Order, No Permanently Visible × Buttons)

    private var destinationChip: some View {
      let label = activeProject?.name ?? "Inbox"
      let isProject = activeProject != nil
      return Button {
        showDestinationPopover.toggle()
      } label: {
        HStack(spacing: 4.5) {
          Image(systemName: activeProject?.listIconName ?? "tray")
            .font(.system(size: 11.5))
            .foregroundStyle(activeProject?.listTintColor ?? .secondary)
          Text(label)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(isProject ? Color.primary : Color.secondary)
            .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4.5)
        .background(
          isProject ? Kind.tasks.tint.opacity(0.10) : HaruColors.primaryTone(opacity: 0.045),
          in: RoundedRectangle(cornerRadius: 7)
        )
      }
      .buttonStyle(.plain)
      .haruTooltip(String(localized: "Move to project or Inbox"), description: label)
      .accessibilityLabel("Destination: \(label)")
      .haruAnchoredPopover(id: "composer-destination", isPresented: $showDestinationPopover) {
        HaruSelectionList(
          options: w.destinationOptions(recent: coordinator.recentProjectIDs),
          selectedIDs: [coordinator.effectiveProjectID ?? "__inbox__"],
          searchable: true, searchPlaceholder: "Move to…",
          onSelect: { id in
            coordinator.selectDestination(id == "__inbox__" ? nil : id, in: w)
            showDestinationPopover = false
          }, onDismiss: { showDestinationPopover = false }
        ).frame(width: 300)
      }
    }

    private var scheduleChip: some View {
      let planned = coordinator.effectivePlanned
      let label = planned.map { formatSchedule($0, hasTime: coordinator.effectiveHasTime) }
      return Button {
        showSchedulePopover.toggle()
      } label: {
        HStack(spacing: 4.5) {
          Image(systemName: "calendar")
            .font(.system(size: 12))
            .foregroundStyle(planned != nil ? Kind.tasks.tint : .secondary)
          if let label {
            Text(label)
              .font(.system(size: 12.5, weight: .medium))
              .foregroundStyle(Kind.tasks.tint)
              .lineLimit(1)
          }
        }
        .padding(.horizontal, label != nil ? 8 : 6.5)
        .padding(.vertical, 4.5)
        .background(
          planned != nil ? Kind.tasks.tint.opacity(0.10) : Color.clear,
          in: RoundedRectangle(cornerRadius: 7)
        )
      }
      .buttonStyle(.plain)
      .haruTooltip(String(localized: "Schedule date"), description: label)
      .accessibilityLabel(label.map { "Scheduled \($0)" } ?? "Schedule")
      .haruContextMenu(enabled: planned != nil) {
        HaruButton("Clear schedule", role: .destructive) { coordinator.setPlanned(nil) }
      }
      .haruAnchoredPopover(id: "composer-schedule", isPresented: $showSchedulePopover, edge: .bottom) {
        ComposerSchedulePopover(
          planned: coordinator.effectivePlanned,
          hasTime: coordinator.effectiveHasTime,
          onSelect: { date, timed in
            coordinator.setPlanned(date, hasTime: timed)
            showSchedulePopover = false
          },
          onClear: {
            coordinator.setPlanned(nil)
            showSchedulePopover = false
          }
        )
      }
    }

    private func statusChip(_ stage: Stage) -> some View {
      Button {
        showStatusPopover.toggle()
      } label: {
        HStack(spacing: 4.5) {
          Image(systemName: stage.symbol)
            .font(.system(size: 11.5))
            .foregroundStyle(stage.tint)
          Text(stage.name)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(stage.tint)
            .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4.5)
        .background(stage.tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
      }
      .buttonStyle(.plain)
      .haruTooltip(String(localized: "Status"), description: stage.name)
      .accessibilityLabel("Status: \(stage.name)")
      .haruContextMenu {
        HaruButton("Reset to default") { coordinator.setStatus(nil, defaultStageID: defaultStageID) }
      }
      .haruAnchoredPopover(id: "composer-status", isPresented: $showStatusPopover, edge: .bottom) {
        ComposerStatusPopover(
          stages: availableStages,
          selectedID: coordinator.effectiveStatusID ?? defaultStageID,
          defaultID: defaultStageID
        ) { picked in
          coordinator.setStatus(picked, defaultStageID: defaultStageID)
          showStatusPopover = false
        }
      }
    }

    private func priorityChip(_ value: Int) -> some View {
      let name = ["None", "Low", "Medium", "High"][max(0, min(3, value))]
      let color: Color = value == 3 ? HaruColors.priorityHigh
        : value == 2 ? HaruColors.priorityMedium : HaruColors.priorityLow
      return Button {
        showPriorityPopover.toggle()
      } label: {
        HStack(spacing: 4) {
          Image(systemName: "flag.fill")
            .font(.system(size: 11))
            .foregroundStyle(color)
          Text(name)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(color)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4.5)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
      }
      .buttonStyle(.plain)
      .haruTooltip(String(localized: "Priority"), description: name)
      .accessibilityLabel("Priority: \(name)")
      .haruContextMenu {
        HaruButton("Clear priority", role: .destructive) { coordinator.setPriority(nil) }
      }
      .haruAnchoredPopover(id: "composer-priority", isPresented: $showPriorityPopover, edge: .bottom) {
        ComposerPriorityPopover(selected: coordinator.effectivePriority) { picked in
          coordinator.setPriority(picked)
          showPriorityPopover = false
        }
      }
    }

    private var tagsChip: some View {
      Button {
        showTagPopover.toggle()
      } label: {
        HStack(spacing: 4) {
          ForEach(assignedTags.prefix(3)) { tag in
            TagCapsule(name: tag.name, color: tag.color)
          }
          if assignedTags.count > 3 {
            TagCapsule(name: "+\(assignedTags.count - 3)")
          }
        }
        .padding(.vertical, 2)
      }
      .buttonStyle(.plain)
      .haruTooltip(String(localized: "Edit labels"))
      .accessibilityLabel("Labels: \(assignedTags.map(\.name).joined(separator: ", "))")
      .haruAnchoredPopover(id: "composer-tags", isPresented: $showTagPopover, edge: .bottom) {
        TagPickerPopover(
          catalog: w.catalog,
          selectedIDs: Set(coordinator.effectiveTagIDs),
          tint: Kind.tasks.tint,
          onToggle: { tag in coordinator.toggleTag(tag.id) },
          onCreate: { name in
            if let created = w.createTag(named: name) {
              coordinator.toggleTag(created.id)
            }
          }
        )
      }
    }

    private func deadlineChip(_ date: Date) -> some View {
      let label = formatSchedule(date, hasTime: false)
      return Button {
        showDeadlinePopover.toggle()
      } label: {
        HStack(spacing: 4) {
          Image(systemName: "calendar.badge.exclamationmark")
            .font(.system(size: 11.5))
          Text("Due \(label)")
            .font(.system(size: 12.5, weight: .medium))
        }
        .foregroundStyle(HaruColors.statusWaiting)
        .padding(.horizontal, 8)
        .padding(.vertical, 4.5)
        .background(HaruColors.statusWaiting.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
      }
      .buttonStyle(.plain)
      .haruTooltip(String(localized: "Deadline"), description: label)
      .accessibilityLabel("Deadline: \(label)")
      .haruContextMenu {
        HaruButton("Clear deadline", role: .destructive) { coordinator.setDeadline(nil) }
      }
      .haruAnchoredPopover(id: "composer-deadline", isPresented: $showDeadlinePopover, edge: .bottom) {
        ComposerDeadlinePopover(
          deadline: coordinator.effectiveDeadline,
          onSelect: { date in
            coordinator.setDeadline(date)
            showDeadlinePopover = false
          },
          onClear: {
            coordinator.setDeadline(nil)
            showDeadlinePopover = false
          }
        )
      }
    }

    private func recurrenceChip(_ rule: RepeatRule) -> some View {
      let summary = formatRecurrence(rule)
      return Button {
        showRecurrencePopover.toggle()
      } label: {
        HStack(spacing: 4) {
          Image(systemName: "repeat")
            .font(.system(size: 11))
          Text(summary)
            .font(.system(size: 12.5, weight: .medium))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4.5)
        .background(HaruColors.primaryTone(opacity: 0.055), in: RoundedRectangle(cornerRadius: 7))
      }
      .buttonStyle(.plain)
      .haruTooltip(String(localized: "Recurrence"), description: summary)
      .accessibilityLabel("Recurrence: \(summary)")
      .haruContextMenu {
        HaruButton("Clear recurrence", role: .destructive) { coordinator.setRecurrence(nil) }
      }
      .haruAnchoredPopover(id: "composer-recurrence", isPresented: $showRecurrencePopover, edge: .bottom) {
        ComposerRecurrencePopover(
          current: coordinator.effectiveRecurrence,
          anchor: coordinator.effectivePlanned ?? Date(),
          onSelect: { rule in
            coordinator.setRecurrence(rule)
            showRecurrencePopover = false
          },
          onClear: {
            coordinator.setRecurrence(nil)
            showRecurrencePopover = false
          }
        )
      }
    }

    private func parentChip(_ parent: Todo) -> some View {
      Button {
        showParentPopover.toggle()
      } label: {
        HStack(spacing: 4) {
          Image(systemName: "arrow.turn.down.right")
            .font(.system(size: 11))
          Text(parent.name)
            .font(.system(size: 12.5, weight: .medium))
            .lineLimit(1)
            .frame(maxWidth: 130, alignment: .leading)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4.5)
        .background(HaruColors.primaryTone(opacity: 0.055), in: RoundedRectangle(cornerRadius: 7))
      }
      .buttonStyle(.plain)
      .haruTooltip(String(localized: "Parent task"), description: parent.name)
      .accessibilityLabel("Parent task: \(parent.name)")
      .haruContextMenu {
        HaruButton("Clear parent task", role: .destructive) { coordinator.setParent(nil) }
      }
      .haruAnchoredPopover(id: "composer-parent", isPresented: $showParentPopover, edge: .bottom) {
        ComposerParentPopover(
          w: w,
          projectID: coordinator.effectiveProjectID,
          selectedID: coordinator.effectiveParentID
        ) { picked in
          coordinator.setParent(picked)
          showParentPopover = false
        }
      }
    }

    private func durationChip(_ minutes: Int) -> some View {
      Button {
        showDurationPopover.toggle()
      } label: {
        HStack(spacing: 4) {
          Image(systemName: "clock")
            .font(.system(size: 11))
          Text("\(minutes)m")
            .font(.system(size: 12.5, weight: .medium))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4.5)
        .background(HaruColors.primaryTone(opacity: 0.055), in: RoundedRectangle(cornerRadius: 7))
      }
      .buttonStyle(.plain)
      .haruTooltip(String(localized: "Estimate"), description: String(localized: "\(minutes) minutes"))
      .accessibilityLabel("Estimate: \(minutes) minutes")
      .haruContextMenu {
        HaruButton("Clear estimate", role: .destructive) { coordinator.setDuration(nil) }
      }
      .haruAnchoredPopover(id: "composer-duration", isPresented: $showDurationPopover, edge: .bottom) {
        ComposerDurationPopover(selected: coordinator.effectiveDuration) { picked in
          coordinator.setDuration(picked)
          showDurationPopover = false
        }
      }
    }

    private func reminderChip(_ date: Date) -> some View {
      let label = formatSchedule(date, hasTime: true)
      return Button {
        showReminderPopover.toggle()
      } label: {
        HStack(spacing: 4) {
          Image(systemName: "bell.fill")
            .font(.system(size: 11))
          Text(label)
            .font(.system(size: 12.5, weight: .medium))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4.5)
        .background(HaruColors.primaryTone(opacity: 0.055), in: RoundedRectangle(cornerRadius: 7))
      }
      .buttonStyle(.plain)
      .haruTooltip(String(localized: "Reminder"), description: label)
      .accessibilityLabel("Reminder: \(label)")
      .haruContextMenu {
        HaruButton("Clear reminder", role: .destructive) { coordinator.setReminder(nil) }
      }
      .haruAnchoredPopover(id: "composer-reminder", isPresented: $showReminderPopover, edge: .bottom) {
        ComposerReminderPopover(
          reminder: coordinator.effectiveReminder,
          onSelect: { date in
            coordinator.setReminder(date)
            showReminderPopover = false
          },
          onClear: {
            coordinator.setReminder(nil)
            showReminderPopover = false
          }
        )
      }
    }

    // MARK: - Additional Properties (+) Menu

    private var additionalPropertiesButton: some View {
      HaruActionPopover {
        HaruButton("Status", systemImage: "circle.lefthalf.filled") {
          showStatusPopover = true
        }
        HaruButton("Priority", systemImage: "flag") {
          showPriorityPopover = true
        }
        HaruButton("Labels", systemImage: "tag") {
          showTagPopover = true
        }
        HaruButton("Deadline", systemImage: "calendar.badge.exclamationmark") {
          showDeadlinePopover = true
        }
        HaruButton("Recurrence", systemImage: "repeat") {
          showRecurrencePopover = true
        }
        HaruButton("Estimate", systemImage: "clock") {
          showDurationPopover = true
        }
        HaruButton("Reminder", systemImage: "bell") {
          showReminderPopover = true
        }
        if !inline {
          HaruButton("Parent task", systemImage: "arrow.turn.down.right") {
            showParentPopover = true
          }
        }
        if !showSubtasks {
          HaruButton("Subtasks", systemImage: "checklist") {
            showSubtasks = true
            DispatchQueue.main.async { subtaskFocused = true }
          }
        }
        if coordinator.hasUnsavedInput {
          Divider()
          HaruButton("Discard draft", systemImage: "trash", role: .destructive) {
            coordinator.requestDiscard()
          }
        }
      } label: {
        Image(systemName: "plus")
          .font(.system(size: 12.5, weight: .medium))
          .foregroundStyle(.secondary)
          .frame(width: 26, height: 24)
          .contentShape(RoundedRectangle(cornerRadius: 7))
      }
      .fixedSize()
      .haruTooltip(String(localized: "Add property"))
      .accessibilityLabel("Add property")
      // Popover anchors for properties not yet visible as chips
      .haruAnchoredPopover(
        id: "composer-status-extra",
        isPresented: Binding(
          get: { showStatusPopover && activeStage == nil },
          set: { if !$0 { showStatusPopover = false } }
        ), edge: .bottom
      ) {
        ComposerStatusPopover(
          stages: availableStages,
          selectedID: coordinator.effectiveStatusID ?? defaultStageID,
          defaultID: defaultStageID
        ) { picked in
          coordinator.setStatus(picked, defaultStageID: defaultStageID)
          showStatusPopover = false
        }
      }
      .haruAnchoredPopover(
        id: "composer-priority-extra",
        isPresented: Binding(
          get: { showPriorityPopover && coordinator.effectivePriority == nil },
          set: { if !$0 { showPriorityPopover = false } }
        ), edge: .bottom
      ) {
        ComposerPriorityPopover(selected: coordinator.effectivePriority) { picked in
          coordinator.setPriority(picked)
          showPriorityPopover = false
        }
      }
      .haruAnchoredPopover(
        id: "composer-tags-extra",
        isPresented: Binding(
          get: { showTagPopover && assignedTags.isEmpty },
          set: { if !$0 { showTagPopover = false } }
        ), edge: .bottom
      ) {
        TagPickerPopover(
          catalog: w.catalog,
          selectedIDs: Set(coordinator.effectiveTagIDs),
          tint: Kind.tasks.tint,
          onToggle: { tag in coordinator.toggleTag(tag.id) },
          onCreate: { name in
            if let created = w.createTag(named: name) {
              coordinator.toggleTag(created.id)
            }
          }
        )
      }
      .haruAnchoredPopover(
        id: "composer-deadline-extra",
        isPresented: Binding(
          get: { showDeadlinePopover && coordinator.effectiveDeadline == nil },
          set: { if !$0 { showDeadlinePopover = false } }
        ), edge: .bottom
      ) {
        ComposerDeadlinePopover(
          deadline: coordinator.effectiveDeadline,
          onSelect: { date in
            coordinator.setDeadline(date)
            showDeadlinePopover = false
          },
          onClear: {
            coordinator.setDeadline(nil)
            showDeadlinePopover = false
          }
        )
      }
      .haruAnchoredPopover(
        id: "composer-recurrence-extra",
        isPresented: Binding(
          get: { showRecurrencePopover && coordinator.effectiveRecurrence == nil },
          set: { if !$0 { showRecurrencePopover = false } }
        ), edge: .bottom
      ) {
        ComposerRecurrencePopover(
          current: coordinator.effectiveRecurrence,
          anchor: coordinator.effectivePlanned ?? Date(),
          onSelect: { rule in
            coordinator.setRecurrence(rule)
            showRecurrencePopover = false
          },
          onClear: {
            coordinator.setRecurrence(nil)
            showRecurrencePopover = false
          }
        )
      }
      .haruAnchoredPopover(
        id: "composer-parent-extra",
        isPresented: Binding(
          get: { showParentPopover && activeParent == nil },
          set: { if !$0 { showParentPopover = false } }
        ), edge: .bottom
      ) {
        ComposerParentPopover(
          w: w,
          projectID: coordinator.effectiveProjectID,
          selectedID: coordinator.effectiveParentID
        ) { picked in
          coordinator.setParent(picked)
          showParentPopover = false
        }
      }
      .haruAnchoredPopover(
        id: "composer-duration-extra",
        isPresented: Binding(
          get: { showDurationPopover && coordinator.effectiveDuration == nil },
          set: { if !$0 { showDurationPopover = false } }
        ), edge: .bottom
      ) {
        ComposerDurationPopover(selected: coordinator.effectiveDuration) { picked in
          coordinator.setDuration(picked)
          showDurationPopover = false
        }
      }
      .haruAnchoredPopover(
        id: "composer-reminder-extra",
        isPresented: Binding(
          get: { showReminderPopover && coordinator.effectiveReminder == nil },
          set: { if !$0 { showReminderPopover = false } }
        ), edge: .bottom
      ) {
        ComposerReminderPopover(
          reminder: coordinator.effectiveReminder,
          onSelect: { date in
            coordinator.setReminder(date)
            showReminderPopover = false
          },
          onClear: {
            coordinator.setReminder(nil)
            showReminderPopover = false
          }
        )
      }
    }

    // MARK: - Trailing Create Button

    private var submitButton: some View {
      Button {
        coordinator.submit(in: w, continueAdding: false)
      } label: {
        Image(systemName: "arrow.up.circle.fill")
          .font(.system(size: 22))
          .foregroundStyle(
            coordinator.canSubmit ? Kind.tasks.tint : HaruColors.secondaryTone(opacity: 0.35)
          )
      }
      .buttonStyle(.plain)
      .disabled(!coordinator.canSubmit)
      #if os(macOS)
        // Inline editors share a window with comments. Let the focused composer handle ⌘Return.
        .keyboardShortcut(inline ? nil : KeyboardShortcut(.return, modifiers: .command))
        .haruTooltip(
          coordinator.draft.habitGoal != nil ? String(localized: "Create habit") : String(localized: "Create task"),
          description: String(localized: "Press ⇧⌘Return to add another."),
          shortcut: .init(parsing: "⌘↩")
        )
      #else
        .haruTooltip(coordinator.draft.habitGoal != nil ? String(localized: "Create habit") : String(localized: "Create task"))
      #endif
      .accessibilityLabel(coordinator.draft.habitGoal != nil ? "Create habit" : "Create task")
    }

    // MARK: - Escape Precedence

    private func handleEscape() {
      if coordinator.isComposingIME { return }
      if coordinator.pendingDiscardPrompt != nil { return }
      if closeOpenPopovers() { return }
      if !autocompleteMatches.isEmpty {
        coordinator.nlpPlan = nil
        return
      }
      coordinator.requestDismiss()
    }

    // MARK: - Formatting Helpers

    private func formatSchedule(_ date: Date, hasTime: Bool) -> String {
      let cal = Calendar.current
      let dayPart: String
      if cal.isDateInToday(date) {
        dayPart = "Today"
      } else if cal.isDateInTomorrow(date) {
        dayPart = "Tomorrow"
      } else if cal.isDate(date, equalTo: Date(), toGranularity: .year) {
        dayPart = date.formatted(.dateTime.month(.abbreviated).day())
      } else {
        dayPart = date.formatted(date: .abbreviated, time: .omitted)
      }
      if hasTime {
        return "\(dayPart), \(date.formatted(date: .omitted, time: .shortened))"
      }
      return dayPart
    }

    private func formatRecurrence(_ rule: RepeatRule) -> String {
      switch rule.unit {
      case "day": return rule.interval == 1 ? "Daily" : "Every \(rule.interval)d"
      case "week": return rule.interval == 1 ? "Weekly" : "Every \(rule.interval)w"
      case "month": return rule.interval == 1 ? "Monthly" : "Every \(rule.interval)mo"
      case "year": return rule.interval == 1 ? "Yearly" : "Every \(rule.interval)y"
      case "weekdays": return "Weekdays"
      default: return "Repeating"
      }
    }
  }

  // MARK: - Schedule Popover

  private struct ComposerSchedulePopover: View {
    let planned: Date?
    let hasTime: Bool
    let onSelect: (Date, Bool) -> Void
    let onClear: () -> Void

    @SwiftUI.State private var date: Date
    @SwiftUI.State private var includeTime: Bool

    init(
      planned: Date?, hasTime: Bool,
      onSelect: @escaping (Date, Bool) -> Void, onClear: @escaping () -> Void
    ) {
      self.planned = planned
      self.hasTime = hasTime
      self.onSelect = onSelect
      self.onClear = onClear
      _date = SwiftUI.State(initialValue: planned ?? Date())
      _includeTime = SwiftUI.State(initialValue: hasTime)
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        HaruDatePickerContent(
          selectedDate: planned,
          configuration: HaruDatePickerConfiguration(
            allowsClearing: planned != nil,
            allowsTime: includeTime,
            allowsNaturalLanguage: true,
            presets: HaruDatePreset.standardTaskPresets,
            dismissOnSelect: !includeTime
          ),
          onClear: planned != nil ? onClear : nil,
          onSelect: { picked in
            date = picked
            onSelect(picked, includeTime)
          }
        )

        Divider().overlay(HaruColors.borderSubtle)

        HStack {
          Button {
            includeTime.toggle()
          } label: {
            Label(includeTime ? "Remove time" : "Add time", systemImage: "clock")
              .font(HaruTypography.supporting)
              .foregroundStyle(includeTime ? HaruColors.textSecondary : HaruColors.textTertiary)
          }
          .buttonStyle(.haru(.ghost, scale: .compact))
          .haruTooltip(includeTime ? "Remove time" : "Add time")

          Spacer()
        }
        .padding(.horizontal, HaruCalendarMetrics.horizontalPadding)
        .padding(.vertical, 8)
      }
    }
  }

  // MARK: - Deadline Popover

  private struct ComposerDeadlinePopover: View {
    let deadline: Date?
    let onSelect: (Date) -> Void
    let onClear: () -> Void

    init(deadline: Date?, onSelect: @escaping (Date) -> Void, onClear: @escaping () -> Void) {
      self.deadline = deadline
      self.onSelect = onSelect
      self.onClear = onClear
    }

    var body: some View {
      HaruDatePickerContent(
        selectedDate: deadline,
        configuration: HaruDatePickerConfiguration(
          allowsClearing: deadline != nil,
          allowsTime: false,
          allowsNaturalLanguage: true,
          presets: HaruDatePreset.standardTaskPresets,
          dismissOnSelect: true
        ),
        onClear: deadline != nil ? onClear : nil,
        onSelect: { picked in
          onSelect(picked)
        }
      )
    }
  }

  // MARK: - Status, Priority, Recurrence, Duration, Reminder, Parent Popovers

  private struct ComposerStatusPopover: View {
    let stages: [Stage]
    let selectedID: String
    let defaultID: String
    let onSelect: (Stage?) -> Void

    var body: some View {
      VStack(alignment: .leading, spacing: 2) {
        ForEach(stages) { stage in
          Button {
            onSelect(stage)
          } label: {
            HStack(spacing: 8) {
              Image(systemName: stage.symbol).foregroundStyle(stage.tint)
              Text(stage.name).font(.callout)
              Spacer()
              if stage.id == selectedID {
                Image(systemName: "checkmark").font(.caption.weight(.semibold))
                  .foregroundStyle(Kind.tasks.tint)
              }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .haruTooltip(stage.name)
        }
      }
      .padding(8)
      .frame(width: 200)
    }
  }

  struct ComposerPriorityPopover: View {
    let selected: Int?
    let onSelect: (Int?) -> Void

    var body: some View {
      VStack(alignment: .leading, spacing: 2) {
        priorityRow("High", value: 3, color: HaruColors.priorityHigh)
        priorityRow("Medium", value: 2, color: HaruColors.priorityMedium)
        priorityRow("Low", value: 1, color: HaruColors.priorityLow)
        if selected != nil {
          Divider().padding(.vertical, 3)
          HaruButton("Clear priority", role: .destructive) { onSelect(nil) }
            .buttonStyle(.plain)
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
        }
      }
      .padding(8)
      .frame(width: 170)
    }

    private func priorityRow(_ title: String, value: Int, color: Color) -> some View {
      Button {
        onSelect(value)
      } label: {
        HStack(spacing: 8) {
          Image(systemName: "flag.fill").foregroundStyle(color)
          Text(title).font(.callout)
          Spacer()
          if selected == value {
            Image(systemName: "checkmark").font(.caption.weight(.semibold))
              .foregroundStyle(Kind.tasks.tint)
          }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .haruTooltip(title)
    }
  }

  private struct ComposerRecurrencePopover: View {
    let current: RepeatRule?
    let anchor: Date
    let onSelect: (RepeatRule) -> Void
    let onClear: () -> Void

    var body: some View {
      VStack(alignment: .leading, spacing: 2) {
        preset("Every day", unit: "day", interval: 1)
        preset("Every week", unit: "week", interval: 1)
        preset("Every 2 weeks", unit: "week", interval: 2)
        preset("Every month", unit: "month", interval: 1)
        preset("Every year", unit: "year", interval: 1)
        if current != nil {
          Divider().padding(.vertical, 3)
          HaruButton("Clear recurrence", role: .destructive) { onClear() }
            .buttonStyle(.plain)
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
        }
      }
      .padding(8)
      .frame(width: 190)
    }

    private func preset(_ title: String, unit: String, interval: Int) -> some View {
      Button {
        var rule = RepeatRule(anchor: anchor, cursor: anchor)
        rule.unit = unit
        rule.interval = interval
        onSelect(rule)
      } label: {
        HStack {
          Text(title).font(.callout)
          Spacer()
          if current?.unit == unit && current?.interval == interval {
            Image(systemName: "checkmark").font(.caption.weight(.semibold))
              .foregroundStyle(Kind.tasks.tint)
          }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .haruTooltip(title)
    }
  }

  struct ComposerDurationPopover: View {
    let selected: Int?
    let onSelect: (Int?) -> Void

    var body: some View {
      VStack(alignment: .leading, spacing: 2) {
        ForEach([10, 15, 25, 30, 45, 60, 90, 120], id: \.self) { mins in
          Button {
            onSelect(mins)
          } label: {
            HStack {
              Text(mins >= 60 ? "\(mins / 60)h \(mins % 60 == 0 ? "" : "\(mins % 60)m")" : "\(mins) min")
                .font(.callout)
              Spacer()
              if selected == mins {
                Image(systemName: "checkmark").font(.caption.weight(.semibold))
                  .foregroundStyle(Kind.tasks.tint)
              }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .haruTooltip(String(localized: "\(mins) min"))
        }
        if selected != nil {
          Divider().padding(.vertical, 3)
          HaruButton("Clear estimate", role: .destructive) { onSelect(nil) }
            .buttonStyle(.plain)
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
        }
      }
      .padding(8)
      .frame(width: 160)
    }
  }

  private struct ComposerReminderPopover: View {
    let reminder: Date?
    let onSelect: (Date) -> Void
    let onClear: () -> Void
    @SwiftUI.State private var date: Date

    init(reminder: Date?, onSelect: @escaping (Date) -> Void, onClear: @escaping () -> Void) {
      self.reminder = reminder
      self.onSelect = onSelect
      self.onClear = onClear
      _date = SwiftUI.State(initialValue: reminder ?? Date().addingTimeInterval(3600))
    }

    var body: some View {
      HaruDatePickerContent(
        selectedDate: reminder ?? date,
        configuration: HaruDatePickerConfiguration(
          allowsClearing: reminder != nil,
          allowsTime: true,
          allowsNaturalLanguage: true,
          presets: HaruDatePreset.standardTaskPresets,
          dismissOnSelect: false
        ),
        onClear: reminder != nil ? onClear : nil,
        onSelect: { picked in
          date = picked
          onSelect(picked)
        }
      )
    }
  }

  private struct ComposerParentPopover: View {
    @ObservedObject var w: TaskList
    let projectID: String?
    let selectedID: String?
    let onSelect: (Todo?) -> Void
    @SwiftUI.State private var query = ""
    @FocusState private var focused: Bool

    private var candidates: [Todo] {
      let open = w.items.filter {
        !$0.trashed && $0.completed == nil && $0.canceled == nil
          && (projectID == nil || $0.collectionID == projectID)
      }
      let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return Array(open.prefix(25)) }
      return open.filter { PaletteMatcher.match(query: trimmed, candidate: $0.name) != nil }
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 6) {
          Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(.secondary)
          TextField("Parent task…", text: $query)
            .textFieldStyle(.plain)
            .font(.callout)
            .focused($focused)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(HaruColors.primaryTone(opacity: 0.05), in: RoundedRectangle(cornerRadius: 7))

        ScrollView {
          VStack(alignment: .leading, spacing: 2) {
            if selectedID != nil {
              HaruButton("Clear parent task", role: .destructive) { onSelect(nil) }
                .buttonStyle(.plain)
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
              Divider().padding(.vertical, 2)
            }
            ForEach(candidates) { task in
              Button {
                onSelect(task)
              } label: {
                HStack(spacing: 8) {
                  Text(task.name).font(.callout).lineLimit(1)
                  Spacer()
                  if task.id.uuidString == selectedID {
                    Image(systemName: "checkmark").font(.caption.weight(.semibold))
                      .foregroundStyle(Kind.tasks.tint)
                  }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .haruTooltip(task.name)
            }
          }
        }
        .frame(maxHeight: 220)
        .fixedSize(horizontal: false, vertical: true)
      }
      .padding(10)
      .frame(width: 260)
      .onAppear { DispatchQueue.main.async { focused = true } }
    }
  }

  // MARK: - Inline Subtask Composer Slot (Shared macOS + iOS)

  struct InlineSubtaskComposer: View {
    @ObservedObject var w: TaskList
    @ObservedObject var coordinator: TaskComposerCoordinator
    let parentID: UUID
    let surface: TaskComposerCoordinator.InlineSurface
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var active: Bool {
      coordinator.isActive(for: parentID, surface: surface)
    }

    var body: some View {
      Group {
        if active {
          TaskComposerView(
            w: w,
            coordinator: coordinator,
            maxHeight: 360,
            inline: true
          )
          .transition(
            reduceMotion
              ? .opacity
              : .opacity.combined(with: .scale(scale: 0.99, anchor: .top))
          )
        }
      }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: active)
    }
  }

  private struct TaskDraftConfirmation: View {
    let prompt: TaskComposerDiscardPrompt
    let w: TaskList
    let coordinator: TaskComposerCoordinator
    @FocusState private var cancelFocused: Bool

    var body: some View {
      let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
      ViewThatFits(in: .vertical) {
        card
        ScrollView { card }
      }
      .frame(maxWidth: 420)
      .background(HaruColors.surfacePopover, in: shape)
      .overlay(shape.strokeBorder(HaruColors.borderSubtle))
      .shadow(color: HaruColors.blackOverlay(opacity: 0.18), radius: 22, y: 10)
      .accessibilityElement(children: .contain)
      .accessibilityAddTraits(.isModal)
      .accessibilityAction(.escape) { coordinator.cancelDiscardPrompt() }
      .onAppear { cancelFocused = true }
    }

    private var card: some View {
      VStack(alignment: .leading, spacing: 8) {
        Text(prompt.title)
          .font(HaruTypography.inlineTitle)
          .accessibilityAddTraits(.isHeader)
        Text(prompt.message)
          .font(HaruTypography.body)
          .foregroundStyle(HaruColors.textSecondary)
          .fixedSize(horizontal: false, vertical: true)

        ViewThatFits(in: .horizontal) {
          HStack(spacing: 8) {
            discard(expand: false)
            Spacer(minLength: 0)
            cancel(expand: false)
            save(expand: false)
          }
          VStack(spacing: 8) {
            save(expand: true)
            cancel(expand: true)
            discard(expand: true)
          }
        }
        .padding(.top, 12)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(20)
    }

    @ViewBuilder private func discard(expand: Bool) -> some View {
      Group {
        if case .replaceRetainedDraft(let context, _) = prompt {
          HaruButton("Discard & Start New", role: .destructive) {
            coordinator.confirmReplaceRetainedDraft(with: context, in: w)
          }
        } else {
          HaruButton("Discard", role: .destructive) { coordinator.confirmDiscardDraft() }
        }
      }
      .buttonStyle(.haru(.destructive, expand: expand))
    }

    private func cancel(expand: Bool) -> some View {
      Button(role: .cancel) {
        coordinator.cancelDiscardPrompt()
      } label: {
        if case .replaceRetainedDraft = prompt {
          Text("Cancel")
        } else {
          Text("Keep Editing")
        }
      }
      .buttonStyle(.haru(.secondary, expand: expand))
      .haruTooltip(String(localized: "Cancel"))
      .keyboardShortcut(.cancelAction)
      .focused($cancelFocused)
    }

    @ViewBuilder private func save(expand: Bool) -> some View {
      switch prompt {
      case .dismissWithChanges:
        HaruButton("Save Draft") { coordinator.confirmSaveDraftAndDismiss() }
          .buttonStyle(.haru(.primary, expand: expand))
      case .replaceRetainedDraft:
        HaruButton("Resume Draft") { coordinator.resumeRetainedDraft(in: w) }
          .buttonStyle(.haru(.primary, expand: expand))
      case .explicitDiscard:
        EmptyView()
      }
    }
  }

  // MARK: - Window-Scoped Presentation Host (macOS Floating + iOS Keyboard-Aware Bottom)

  struct TaskComposerHost: ViewModifier {
    @ObservedObject var w: TaskList
    @ObservedObject var coordinator: TaskComposerCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(macOS)
      @SwiftUI.State private var previousResponder: NSResponder?
    #endif

    func body(content: Content) -> some View {
      hostContent(content)
        .disabled(coordinator.pendingDiscardPrompt != nil)
        .allowsHitTesting(coordinator.pendingDiscardPrompt == nil)
        .accessibilityHidden(coordinator.pendingDiscardPrompt != nil)
        .overlay {
          if let prompt = coordinator.pendingDiscardPrompt {
            ZStack {
              HaruColors.blackOverlay(opacity: 0.24)
                .ignoresSafeArea()
                .onTapGesture { coordinator.cancelDiscardPrompt() }
                .accessibilityHidden(true)

              TaskDraftConfirmation(prompt: prompt, w: w, coordinator: coordinator)
                .padding(16)
            }
          }
        }
    }

    @ViewBuilder private func hostContent(_ content: Content) -> some View {
      #if os(macOS)
        content
          .overlay {
            if coordinator.isPresented {
              GeometryReader { geo in
                ZStack(alignment: .top) {
                  HaruColors.blackOverlay(opacity: 0.05)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                      coordinator.requestDismiss()
                    }

                  TaskComposerView(
                    w: w,
                    coordinator: coordinator,
                    maxHeight: max(220, geo.size.height * 0.68)
                  )
                  .frame(width: min(520, max(360, geo.size.width - 48)))
                  .padding(.top, max(64, min(110, geo.size.height * 0.14)))
                  .transition(
                    reduceMotion
                      ? .opacity
                      : .opacity.combined(with: .scale(scale: 0.985, anchor: .top))
                        .combined(with: .offset(y: -6))
                  )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
              }
              .zIndex(950)
            }
          }
          .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: coordinator.isPresented)
          .onChange(of: coordinator.isPresented) { _, presented in
            if presented {
              previousResponder = NSApp.keyWindow?.firstResponder
            } else if let responder = previousResponder {
              previousResponder = nil
              DispatchQueue.main.async {
                NSApp.keyWindow?.makeFirstResponder(responder)
              }
            }
          }
      #else
        content
          .overlay {
            if coordinator.isPresented {
              GeometryReader { geo in
                let wide = geo.size.width >= 680
                ZStack(alignment: wide ? .top : .bottom) {
                  HaruColors.blackOverlay(opacity: 0.18)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                      coordinator.requestDismiss()
                    }

                  TaskComposerView(
                    w: w,
                    coordinator: coordinator,
                    maxHeight: max(220, geo.size.height * 0.65)
                  )
                  .frame(maxWidth: wide ? 520 : .infinity)
                  .padding(.horizontal, wide ? 24 : 10)
                  .padding(.top, wide ? 72 : 0)
                  .padding(.bottom, wide ? 0 : 8)
                  .transition(
                    reduceMotion
                      ? .opacity
                      : .opacity.combined(with: .move(edge: wide ? .top : .bottom))
                  )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
              }
              .zIndex(950)
            }
          }
          .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: coordinator.isPresented)
      #endif
    }
  }

  extension View {
    func taskComposerHost(_ w: TaskList) -> some View {
      modifier(TaskComposerHost(w: w, coordinator: w.composer))
    }
  }

  // MARK: - Post-Creation Hidden-Task Toast ("Task created in Haru · Open")

  struct TaskCreationToast: View {
    @ObservedObject var w: TaskList
    var body: some View {
      if let notice = w.creationNotice {
        HStack(spacing: 10) {
          Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(Kind.tasks.tint)
          Text("Task created in \(notice.destinationName)")
            .font(.callout)
            .foregroundStyle(.primary)
          HaruButton("Open") {
            if let task = w.item(notice.taskID) {
              w.jump(task)
            }
            w.creationNotice = nil
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          Button {
            w.creationNotice = nil
          } label: {
            Image(systemName: "xmark")
              .font(.caption)
          }
          .buttonStyle(.plain)
          .haruTooltip(String(localized: "Dismiss"))
          .foregroundStyle(.secondary)
          .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
          RoundedRectangle(cornerRadius: 10).stroke(HaruColors.primaryTone(opacity: 0.1), lineWidth: 0.75)
        )
        .shadow(color: HaruColors.blackOverlay(opacity: 0.10), radius: 8, y: 3)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
      }
    }
  }
#endif
