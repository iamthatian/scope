#if TASKS
  import Foundation
  import SwiftUI

  // MARK: - Domain Bridge Models (Rust haru-model::composer)

  enum CreationOrigin: String, Codable, Equatable, Sendable {
    case inbox
    case today
    case upcoming
    case project
    case boardGroup
    case listGroup
    case calendar
    case taskDetail
    case subtask
    case search
    case graph
    case focus
    case review
    case quickCapture
    case completed
    case trash
    case archivedProject
  }

  enum PropertySource: String, Codable, Equatable, Sendable {
    case `default`
    case inherited
    case naturalLanguage
    case explicit
    case explicitlyCleared
  }

  struct DraftProperty<Value: Codable & Equatable>: Codable, Equatable {
    var value: Value?
    var source: PropertySource

    static var empty: Self { Self(value: nil, source: .default) }
    static func inherited(_ value: Value) -> Self { Self(value: value, source: .inherited) }
    static func explicit(_ value: Value) -> Self { Self(value: value, source: .explicit) }
    static var cleared: Self { Self(value: nil, source: .explicitlyCleared) }
  }

  struct TaskCreationContext: Codable, Equatable, Sendable {
    var origin: CreationOrigin?
    var initialTitle: String?
    var projectId: String?
    var statusId: String?
    var parentId: String?
    var planned: Double?
    var hasTime: Bool = false
    var duration: Int?
    var priority: Int?
    var labelIds: [String] = []
    var section: String?
    var milestoneId: String?
  }

  struct ComposerStageSnapshot: Codable, Sendable {
    let id: String
    let name: String
    let category: String
    let hidden: Bool
  }

  struct ComposerProjectSnapshot: Codable, Sendable {
    let id: String
    let name: String
    let retired: Bool
    let removed: Bool
    let stages: [ComposerStageSnapshot]
    let milestoneIds: [String]
  }

  struct ComposerParentSnapshot: Codable, Sendable {
    let id: String
    let projectId: String?
    let trashed: Bool
  }

  struct ComposerCatalogSnapshot: Codable, Sendable {
    let projects: [ComposerProjectSnapshot]
    let tagIds: [String]
    let parents: [ComposerParentSnapshot]
  }

  struct ResolvedCreationContext: Codable, Equatable, Sendable {
    let origin: CreationOrigin
    let projectId: String?
    let statusId: String?
    let defaultStatusId: String
    let parentId: String?
    let planned: Double?
    let hasTime: Bool
    let duration: Int?
    let priority: Int?
    let labelIds: [String]
    let section: String?
    let milestoneId: String?
  }

  struct ComposerDraftValidationInput: Codable {
    let title: String
    let projectId: String?
    let statusId: String?
    let parentId: String?
    let milestoneId: String?
    let labelIds: [String]
    let priority: Int?
    let planned: Double?
    let deadline: Double?
    let duration: Int?
    let recurrence: RepeatRule?
  }

  struct DestinationRevalidation: Codable, Equatable, Sendable {
    let projectId: String?
    let statusId: String?
    let statusResetToName: String?
    let parentId: String?
    let parentCleared: Bool
    let milestoneId: String?
    let milestoneCleared: Bool
    let labelIds: [String]
    let notice: String?
  }

  struct DraftValidationResult: Codable, Equatable, Sendable {
    let valid: Bool
    let errors: [String]
  }

  // MARK: - Task Draft (Persisted Locally when Dismissed with Content)

  struct TaskComposerDraft: Codable, Equatable {
    var habitGoal: HabitGoal?
    var habitReminder: Int?
    var operationID: UUID = UUID()
    var files: [String: Data]?
    var media: DraftMedia?
    var origin: CreationOrigin = .inbox
    var originalContext: TaskCreationContext = TaskCreationContext()
    var title: String = ""
    var description: String = ""
    var showDescription: Bool = true

    var projectID: DraftProperty<String> = .empty
    var statusID: DraftProperty<String> = .empty
    var planned: DraftProperty<Date> = .empty
    var hasTime: Bool = false
    var deadline: DraftProperty<Date> = .empty
    var priority: DraftProperty<Int> = .empty
    var tagIDs: DraftProperty<[String]> = .empty
    var recurrence: DraftProperty<RepeatRule> = .empty
    var duration: DraftProperty<Int> = .empty
    var reminder: DraftProperty<Date> = .empty
    var alertMinutes: [Int]? = nil
    var parentID: DraftProperty<String> = .empty
    var section: DraftProperty<String> = .empty
    var milestoneID: DraftProperty<String> = .empty
    var dependencies: [String] = []
    var subtasks: [String] = []
    var dismissedSpans: [Int] = []

    /// Merely inheriting a project or Today's date does not constitute a meaningful draft.
    var hasMeaningfulContent: Bool {
      if files?.isEmpty == false { return true }
      if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
      if !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
      if !subtasks.filter({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }).isEmpty {
        return true
      }
      let explicitSources: [PropertySource] = [
        projectID.source, statusID.source, planned.source, deadline.source,
        priority.source, tagIDs.source, recurrence.source, duration.source,
        reminder.source, parentID.source, section.source, milestoneID.source,
      ]
      if explicitSources.contains(.explicit) || explicitSources.contains(.explicitlyCleared) {
        return true
      }
      if !dependencies.isEmpty { return true }
      return false
    }
  }

  struct TaskCreationNotice: Identifiable, Equatable {
    let id = UUID()
    let taskID: UUID
    let destinationName: String
  }

  enum TaskComposerDiscardPrompt: Equatable {
    case dismissWithChanges
    case explicitDiscard
    case replaceRetainedDraft(context: TaskCreationContext, draftTitle: String?)

    var title: String {
      switch self {
      case .dismissWithChanges:
        return "Discard unsaved task?"
      case .explicitDiscard:
        return "Discard this draft?"
      case .replaceRetainedDraft:
        return "Replace unfinished task draft?"
      }
    }

    var message: String {
      switch self {
      case .dismissWithChanges:
        return "You have unsaved changes in this task. You can save it as a draft to finish later or discard it."
      case .explicitDiscard:
        return "Your changes to this new task will be permanently discarded."
      case .replaceRetainedDraft(_, let draftTitle):
        if let draftTitle, !draftTitle.isEmpty {
          return "You have an unfinished task draft (“\(draftTitle)”). Starting a new task here will discard it."
        }
        return "You have an unfinished task draft. Starting a new task here will discard it."
      }
    }
  }

  // MARK: - Composer Coordinator

  @MainActor final class TaskComposerCoordinator: ObservableObject {
    enum InlineSurface: Equatable {
      case detail
    }

    let persistDrafts: Bool

    @Published var isPresented = false
    @Published var inlineParentID: UUID? = nil
    @Published var inlineSurface: InlineSurface? = nil
    @Published var draft = TaskComposerDraft()
    @Published var nlpPlan: InputPlan? = nil
    @Published var caretOffset: Int? = nil
    @Published var isComposingIME = false
    @Published var validationError: String? = nil
    @Published var revalidationNotice: String? = nil
    @Published var focusTitleNonce = 0
    @Published var focusDescriptionNonce = 0
    @Published var submitting = false
    @Published var pendingDiscardPrompt: TaskComposerDiscardPrompt? = nil
    @Published var pendingSubtaskText = ""

    init(persistDrafts: Bool = true) {
      self.persistDrafts = persistDrafts
    }

    func isActive(for parentID: UUID, surface: InlineSurface) -> Bool {
      isPresented && inlineParentID == parentID && inlineSurface == surface
    }

    var hasUnsavedInput: Bool {
      draft.hasMeaningfulContent
        || !pendingSubtaskText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var retainedDraftRow: CaptureRow? = nil
    private var nlpTask: Task<Void, Never>? = nil
    private static let recentProjectsKey = "HaruComposerRecentProjects"

    private var composingHabit = false
    private var draftQueue: CaptureQueue {
      CaptureQueue(kind: .tasks, name: composingHabit ? "habitComposer" : "composer")
    }

    var recentProjectIDs: [String] {
      UserDefaults.standard.stringArray(forKey: Self.recentProjectsKey) ?? []
    }

    func recordRecentProject(_ id: String) {
      var list = recentProjectIDs.filter { $0 != id }
      list.insert(id, at: 0)
      UserDefaults.standard.set(Array(list.prefix(5)), forKey: Self.recentProjectsKey)
    }

    // MARK: - Effective Properties (Provenance Precedence: Explicit > NLP > Inherited > Default)

    var effectiveProjectID: String? {
      switch draft.projectID.source {
      case .explicit: return draft.projectID.value
      case .explicitlyCleared: return nil
      default:
        if let nlp = nlpPlan?.fields.collectionID, !nlp.isEmpty { return nlp }
        return draft.projectID.value
      }
    }

    var effectiveStatusID: String? {
      switch draft.statusID.source {
      case .explicit: return draft.statusID.value
      case .explicitlyCleared: return nil
      default: return draft.statusID.value
      }
    }

    var effectivePlanned: Date? {
      switch draft.planned.source {
      case .explicit: return draft.planned.value
      case .explicitlyCleared: return nil
      default:
        if let nlp = nlpPlan?.fields.planned { return nlp }
        return draft.planned.value
      }
    }

    var effectiveHasTime: Bool {
      if draft.planned.source == .explicit { return draft.hasTime }
      if let nlp = nlpPlan?.fields.planned {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: nlp)
        return (comps.hour ?? 0) != 0 || (comps.minute ?? 0) != 0
      }
      return draft.hasTime
    }

    var effectiveDeadline: Date? {
      switch draft.deadline.source {
      case .explicit: return draft.deadline.value
      case .explicitlyCleared: return nil
      default:
        if let nlp = nlpPlan?.fields.date { return nlp }
        return draft.deadline.value
      }
    }

    var effectivePriority: Int? {
      switch draft.priority.source {
      case .explicit: return draft.priority.value
      case .explicitlyCleared: return nil
      default:
        if let nlp = nlpPlan?.fields.priority, (1...3).contains(nlp) { return nlp }
        return draft.priority.value
      }
    }

    var effectiveTagIDs: [String] {
      let base: [String]
      switch draft.tagIDs.source {
      case .explicit: base = draft.tagIDs.value ?? []
      case .explicitlyCleared: base = []
      default: base = draft.tagIDs.value ?? []
      }
      if draft.tagIDs.source == .explicitlyCleared { return [] }
      let nlpTags = nlpPlan?.fields.tagIDs ?? []
      return Array(Set(base + nlpTags)).sorted()
    }

    var effectiveRecurrence: RepeatRule? {
      switch draft.recurrence.source {
      case .explicit: return draft.recurrence.value
      case .explicitlyCleared: return nil
      default:
        if let nlp = nlpPlan?.fields.recurrence { return nlp }
        return draft.recurrence.value
      }
    }

    var effectiveDuration: Int? {
      switch draft.duration.source {
      case .explicit: return draft.duration.value
      case .explicitlyCleared: return nil
      default:
        if let nlp = nlpPlan?.fields.duration, nlp > 0 { return nlp }
        return draft.duration.value
      }
    }

    var effectiveReminder: Date? {
      switch draft.reminder.source {
      case .explicit: return draft.reminder.value
      case .explicitlyCleared: return nil
      default:
        if let nlp = nlpPlan?.fields.reminder { return nlp }
        return draft.reminder.value
      }
    }

    var effectiveParentID: String? {
      switch draft.parentID.source {
      case .explicit: return draft.parentID.value
      case .explicitlyCleared: return nil
      default: return draft.parentID.value
      }
    }

    var effectiveSection: String? {
      switch draft.section.source {
      case .explicit: return draft.section.value
      case .explicitlyCleared: return nil
      default: return draft.section.value
      }
    }

    var effectiveMilestoneID: String? {
      switch draft.milestoneID.source {
      case .explicit: return draft.milestoneID.value
      case .explicitlyCleared: return nil
      default: return draft.milestoneID.value
      }
    }

    var effectiveDependencies: [String] {
      Array(Set(draft.dependencies + (nlpPlan?.fields.dependencies ?? []))).sorted()
    }

    var normalizedTitle: String {
      let raw = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !raw.isEmpty else { return "" }
      if let plan = nlpPlan, !plan.spans.isEmpty {
        let stripped = plan.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !stripped.isEmpty { return stripped }
      }
      return raw
    }

    var canSubmit: Bool {
      !submitting && !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Open / Restore / Dismiss / Discard

    func open(in w: TaskList, context explicitContext: TaskCreationContext? = nil, habit: Bool = false) {
      guard pendingDiscardPrompt == nil else { return }
      if isPresented {
        // ⌘N while open focuses existing composer title without mutating open draft's context
        focusTitleNonce += 1
        return
      }

      validationError = nil
      revalidationNotice = nil
      pendingDiscardPrompt = nil

      composingHabit = habit
      retainedDraftRow = nil
      // If an unfinished retained local draft exists:
      // - Without an explicit contextual override, restore it with its original context.
      // - With an explicit contextual override (e.g. subtask / board column / calendar slot),
      //   warn before discarding the retained draft.
      if let restored = loadRetainedDraft() {
        if let explicitContext {
          let previewTitle = restored.title.trimmingCharacters(in: .whitespacesAndNewlines)
          pendingDiscardPrompt = .replaceRetainedDraft(
            context: explicitContext,
            draftTitle: previewTitle.isEmpty ? nil : previewTitle
          )
          return
        }
        draft = restored
        pendingSubtaskText = ""
        isPresented = true
        focusTitleNonce += 1
        scheduleNLP(in: w)
        return
      }

      if habit {
        draft = TaskComposerDraft(habitGoal: HabitGoal())
        nlpPlan = nil
        pendingSubtaskText = ""
        isPresented = true
        focusTitleNonce += 1
        return
      }
      let context = explicitContext ?? w.currentCreationContext()
      applyFreshContext(context, in: w)
      isPresented = true
      focusTitleNonce += 1
    }

    func applyFreshContext(_ context: TaskCreationContext, in w: TaskList) {
      let resolved = Self.resolveContext(context, catalog: w.buildCatalogSnapshot(), now: Date())
      var next = TaskComposerDraft()
      next.origin = resolved.origin
      next.originalContext = context
      next.originalContext.initialTitle = nil
      next.title = context.initialTitle ?? ""
      if let pid = resolved.projectId {
        next.projectID = .inherited(pid)
      }
      if let sid = resolved.statusId {
        next.statusID = .inherited(sid)
      }
      if let parent = resolved.parentId {
        next.parentID = .inherited(parent)
      }
      if let planned = resolved.planned {
        next.planned = .inherited(Date(timeIntervalSinceReferenceDate: planned))
        next.hasTime = resolved.hasTime
      }
      if let duration = resolved.duration {
        next.duration = .inherited(duration)
      }
      if let priority = resolved.priority {
        next.priority = .inherited(priority)
      }
      if !resolved.labelIds.isEmpty {
        next.tagIDs = .inherited(resolved.labelIds)
      }
      if let section = resolved.section {
        next.section = .inherited(section)
      }
      if let milestone = resolved.milestoneId {
        next.milestoneID = .inherited(milestone)
      }
      draft = next
      pendingSubtaskText = ""
      nlpPlan = nil
      validationError = nil
      revalidationNotice = nil
    }

    func openInlineSubtask(
      for parent: Todo, surface: InlineSurface = .detail, initialTitle: String? = nil, in w: TaskList
    ) {
      if isPresented && inlineParentID == parent.id && inlineSurface == surface {
        if let initialTitle, !initialTitle.isEmpty, draft.title.isEmpty {
          draft.title = initialTitle
        }
        focusTitleNonce += 1
        return
      }
      validationError = nil
      revalidationNotice = nil
      pendingDiscardPrompt = nil
      let ctx = TaskCreationContext(
        origin: .subtask,
        initialTitle: initialTitle,
        projectId: parent.collectionID,
        parentId: parent.id.uuidString
      )
      applyFreshContext(ctx, in: w)
      if let initialTitle, !initialTitle.isEmpty {
        draft.title = initialTitle
      }
      inlineParentID = parent.id
      inlineSurface = surface
      isPresented = true
      focusTitleNonce += 1
    }

    func requestDismiss() {
      guard isPresented, pendingDiscardPrompt == nil else { return }
      if persistDrafts && hasUnsavedInput {
        pendingDiscardPrompt = .dismissWithChanges
      } else {
        dismiss()
      }
    }

    func requestDiscard() {
      guard isPresented, pendingDiscardPrompt == nil else { return }
      if persistDrafts && hasUnsavedInput {
        pendingDiscardPrompt = .explicitDiscard
      } else {
        discardDraft()
      }
    }

    func confirmDiscardDraft() {
      pendingDiscardPrompt = nil
      discardDraft()
    }

    func confirmSaveDraftAndDismiss() {
      pendingDiscardPrompt = nil
      commitPendingSubtaskIfNeeded()
      dismiss()
    }

    func cancelDiscardPrompt() {
      let wasPresented = isPresented
      pendingDiscardPrompt = nil
      if wasPresented {
        focusTitleNonce += 1
      }
    }

    func confirmReplaceRetainedDraft(with context: TaskCreationContext, in w: TaskList) {
      pendingDiscardPrompt = nil
      clearRetainedDraft()
      applyFreshContext(context, in: w)
      isPresented = true
      focusTitleNonce += 1
    }

    func resumeRetainedDraft(in w: TaskList) {
      pendingDiscardPrompt = nil
      if let restored = loadRetainedDraft() {
        draft = restored
        pendingSubtaskText = ""
        isPresented = true
        focusTitleNonce += 1
        scheduleNLP(in: w)
      }
    }

    private func commitPendingSubtaskIfNeeded() {
      let trimmed = pendingSubtaskText.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty {
        draft.subtasks.append(trimmed)
        pendingSubtaskText = ""
      }
    }

    func dismiss() {
      guard isPresented else { return }
      nlpTask?.cancel()
      pendingDiscardPrompt = nil
      if persistDrafts {
        commitPendingSubtaskIfNeeded()
        if draft.hasMeaningfulContent {
          persistRetainedDraft()
        } else {
          clearRetainedDraft()
        }
      } else {
        draft = TaskComposerDraft()
        nlpPlan = nil
        validationError = nil
        revalidationNotice = nil
      }
      pendingSubtaskText = ""
      isPresented = false
      inlineParentID = nil
      inlineSurface = nil
    }

    func discardDraft() {
      nlpTask?.cancel()
      pendingDiscardPrompt = nil
      clearRetainedDraft()
      draft = TaskComposerDraft()
      pendingSubtaskText = ""
      nlpPlan = nil
      validationError = nil
      revalidationNotice = nil
      isPresented = false
      inlineParentID = nil
      inlineSurface = nil
    }

    // MARK: - Explicit Property Mutations

    func selectDestination(_ projectID: String?, in w: TaskList) {
      let input = buildValidationInput()
      let reval = Self.revalidateDestination(
        draft: input, newProjectID: projectID, catalog: w.buildCatalogSnapshot())

      if let pid = reval.projectId {
        draft.projectID = .explicit(pid)
        recordRecentProject(pid)
      } else {
        draft.projectID = .cleared
      }

      if reval.statusResetToName != nil {
        draft.statusID = .empty
      } else if let sid = reval.statusId {
        if draft.statusID.source == .explicit {
          draft.statusID = .explicit(sid)
        } else {
          draft.statusID = .inherited(sid)
        }
      } else {
        draft.statusID = .empty
      }

      if reval.parentCleared {
        draft.parentID = .empty
      }
      if reval.milestoneCleared {
        draft.milestoneID = .empty
      }
      if reval.labelIds != effectiveTagIDs {
        draft.tagIDs = reval.labelIds.isEmpty ? .empty : .explicit(reval.labelIds)
      }

      revalidationNotice = reval.notice
      validationError = nil
    }

    func setStatus(_ stage: Stage?, defaultStageID: String) {
      guard let stage else {
        draft.statusID = .cleared
        return
      }
      if stage.id == defaultStageID {
        draft.statusID = .cleared
      } else {
        draft.statusID = .explicit(stage.id)
      }
      revalidationNotice = nil
      validationError = nil
    }

    func setPlanned(_ date: Date?, hasTime: Bool = false) {
      if let date {
        draft.planned = .explicit(date)
        draft.hasTime = hasTime
      } else {
        draft.planned = .cleared
        draft.hasTime = false
      }
      validationError = nil
    }

    func setDeadline(_ date: Date?) {
      if let date {
        draft.deadline = .explicit(date)
      } else {
        draft.deadline = .cleared
      }
      validationError = nil
    }

    func setPriority(_ value: Int?) {
      if let value, (1...3).contains(value) {
        draft.priority = .explicit(value)
      } else {
        draft.priority = .cleared
      }
      validationError = nil
    }

    func toggleTag(_ tagID: String) {
      var current = Set(effectiveTagIDs)
      if current.contains(tagID) {
        current.remove(tagID)
      } else {
        current.insert(tagID)
      }
      let sorted = current.sorted()
      draft.tagIDs = sorted.isEmpty ? .cleared : .explicit(sorted)
      validationError = nil
    }

    func setRecurrence(_ rule: RepeatRule?) {
      if let rule {
        draft.recurrence = .explicit(rule)
      } else {
        draft.recurrence = .cleared
      }
      validationError = nil
    }

    func setDuration(_ minutes: Int?) {
      if let minutes, minutes > 0 {
        draft.duration = .explicit(minutes)
      } else {
        draft.duration = .cleared
      }
      validationError = nil
    }

    func setReminder(_ date: Date?) {
      if let date {
        draft.reminder = .explicit(date)
        let defaultAlert = UserDefaults.standard.integer(forKey: "taskDefaultEarlyAlert")
        if draft.alertMinutes == nil && defaultAlert > 0 {
          draft.alertMinutes = [defaultAlert]
        }
      } else {
        draft.reminder = .cleared
        draft.alertMinutes = nil
      }
      validationError = nil
    }

    func setParent(_ parent: Todo?) {
      if let parent {
        draft.parentID = .explicit(parent.id.uuidString)
        // Align destination project with parent if needed
        if parent.collectionID != effectiveProjectID {
          if let pid = parent.collectionID {
            draft.projectID = .explicit(pid)
          } else {
            draft.projectID = .cleared
          }
        }
      } else {
        draft.parentID = .cleared
      }
      validationError = nil
    }

    func revealDescription() {
      draft.showDescription = true
      focusDescriptionNonce += 1
    }

    // MARK: - NLP Analysis

    func scheduleNLP(in w: TaskList) {
      nlpTask?.cancel()
      guard !isComposingIME, draft.habitGoal == nil else { return }
      let text = draft.title
      guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        nlpPlan = nil
        return
      }
      let caret = caretOffset
      let dismissed = draft.dismissedSpans
      let options = w.inputOptions(
        references: text.contains("@") || text.contains("[[") || text.contains("/blocked:"))

      nlpTask = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(35))
        guard !Task.isCancelled else { return }
        let plan = await Task.detached(priority: .userInitiated) {
          InputPlan.read(text, .tasks, "capture", options, caret: caret, dismissed: dismissed)
        }.value
        guard !Task.isCancelled, let self, self.draft.title == text, !self.isComposingIME else {
          return
        }
        self.nlpPlan = plan
      }
    }

    func dismissNLPSpan(_ span: InputPlan.Span, in w: TaskList) {
      if !draft.dismissedSpans.contains(span.start) {
        draft.dismissedSpans.append(span.start)
      }
      scheduleNLP(in: w)
    }

    func acceptAutocompleteOption(_ option: InputOption, in w: TaskList) {
      guard let plan = nlpPlan, let start = plan.start, let length = plan.length,
        let insert = option.insert
      else { return }
      let range = NSRange(location: start, length: length)
      guard let slice = Range(range, in: draft.title) else { return }
      draft.title.replaceSubrange(slice, with: insert + (option.kind == "command" ? "" : " "))
      scheduleNLP(in: w)
    }

    // MARK: - Authoritative Submission

    @discardableResult
    func submit(in w: TaskList, continueAdding: Bool = false) -> Bool {
      guard pendingDiscardPrompt == nil, !submitting, !isComposingIME else { return false }
      if let goal = draft.habitGoal {
        guard canSubmit else { return false }
        var definition = HabitDefinition(goals: [goal], details: draft.description, listID: draft.projectID.value)
        definition.reminderMinute = draft.habitReminder
        let record = CollectionRecord(habit: definition, id: "group:" + draft.operationID.uuidString,
          kind: .habit, name: draft.title.trimmingCharacters(in: .whitespacesAndNewlines))
        guard w.saveGroup(record) else {
          validationError = w.error ?? String(localized: "Could not save habit.")
          return false
        }
        discardDraft()
        if continueAdding { open(in: w, habit: true) }
        return true
      }
      let finalTitle = normalizedTitle
      guard !finalTitle.isEmpty else {
        validationError = "Enter a task title."
        return false
      }

      let catalog = w.buildCatalogSnapshot()
      let validation = Self.validateDraft(draft: buildValidationInput(titleOverride: finalTitle), catalog: catalog)
      guard validation.valid else {
        validationError = validation.errors.first ?? "Check task properties before creating."
        return false
      }

      submitting = true
      defer { submitting = false }

      let targetProject = effectiveProjectID
      let tags = effectiveTagIDs
      let deps = effectiveDependencies

      var task = Todo(
        title: finalTitle,
        body: draft.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          ? "" : draft.description,
        date: effectiveDeadline,
        planned: effectivePlanned,
        duration: effectiveDuration,
        priority: effectivePriority,
        parentID: effectiveParentID,
        recurrence: effectiveRecurrence,
        reminder: effectiveReminder,
        alertMinutes: effectiveReminder != nil ? draft.alertMinutes : nil,
        dependencies: deps.isEmpty ? nil : deps,
        section: effectiveSection,
        status: effectiveStatusID,
        milestoneID: effectiveMilestoneID,
        revision: 1,
        collectionID: targetProject,
        tagIDs: tags.isEmpty ? nil : tags
      )
      task.created = Date()
      task.modified = Date()

      var rowsToCreate = [task]
      for subTitle in draft.subtasks {
        let trimmed = subTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { continue }
        let child = Todo(
          title: trimmed,
          parentID: task.id.uuidString,
          revision: 1,
          collectionID: targetProject,
          tagIDs: tags.isEmpty ? nil : tags
        )
        rowsToCreate.append(child)
      }

      do {
        var media = [String: Data]()
        defer { w.discardStagedMedia(for: task.id) }
        if let rich = draft.media {
          task.attachments = rich.records.isEmpty ? nil : rich.records
          task.embeds = rich.placements.isEmpty ? nil : rich.placements
          if let runs = rich.runs {
            task.richRuns = runs
            task.richVersion = 1
          }
          for file in rich.records.values {
            guard let bytes = draft.files?[file.id] else { throw CocoaError(.fileReadCorruptFile) }
            media[file.key] = bytes
          }
        }
        for (name, bytes) in (draft.files ?? [:]).filter({ draft.media?.records[$0.key] == nil }).sorted(by: { $0.key < $1.key }) {
          let file = try w.stageAttachment(bytes, named: name, for: task.id)
          media[file.key] = bytes
          var attachments = task.attachments ?? [:]
          attachments[file.id] = file
          task.attachments = attachments
          if !task.body.isEmpty && !task.body.hasSuffix("\n") { task.body += "\n" }
          let embed = DocumentEmbed(offset: task.body.utf16.count, id: file.id)
          task.embeds = (task.embeds ?? []) + [embed]
          task.body += "\u{fffc}\n"
        }
        task.importLegacyBody()
        rowsToCreate[0] = task
        let token = try TaskAccess.create(rowsToCreate, requestID: draft.operationID.uuidString, media: media)
        w.remember(token, action: "capture")
        if let pid = targetProject { recordRecentProject(pid) }
        if let parentID = effectiveParentID, let uuid = UUID(uuidString: parentID) {
          w.folded.remove(uuid)
        }
        w.reload()
        for section in w.sections where section.rows.contains(where: { $0.id == task.id }) {
          w.foldedSections.remove(section.id)
        }

        // If current view/filters hide the newly created task, show minimal confirmation with Open action.
        // Skip for inline subtask creation where the new subtask appears directly in the open task detail.
        let isVisiblyInserted = w.visible.contains { $0.id == task.id }
        if !isVisiblyInserted && inlineParentID == nil {
          let destName = targetProject.map { w.catalog.label($0) } ?? "Inbox"
          w.showCreationNotice(taskID: task.id, destinationName: destName)
        }

        clearRetainedDraft()

        if continueAdding {
          // Retain original creation context, clear title/description/per-task overrides & operationID
          let preservedContext = draft.originalContext
          applyFreshContext(preservedContext, in: w)
          focusTitleNonce += 1
        } else {
          draft = TaskComposerDraft()
          pendingSubtaskText = ""
          nlpPlan = nil
          validationError = nil
          revalidationNotice = nil
          isPresented = false
          inlineParentID = nil
          inlineSurface = nil
        }
        return true
      } catch {
        validationError = error.localizedDescription
        return false
      }
    }

    // MARK: - Validation & Rust Bridge Helpers

    private func buildValidationInput(titleOverride: String? = nil) -> ComposerDraftValidationInput {
      ComposerDraftValidationInput(
        title: titleOverride ?? normalizedTitle,
        projectId: effectiveProjectID,
        statusId: effectiveStatusID,
        parentId: effectiveParentID,
        milestoneId: effectiveMilestoneID,
        labelIds: effectiveTagIDs,
        priority: effectivePriority,
        planned: effectivePlanned?.timeIntervalSinceReferenceDate,
        deadline: effectiveDeadline?.timeIntervalSinceReferenceDate,
        duration: effectiveDuration,
        recurrence: effectiveRecurrence
      )
    }

    static func resolveContext(
      _ context: TaskCreationContext,
      catalog: ComposerCatalogSnapshot,
      now: Date
    ) -> ResolvedCreationContext {
      let encoder = JSONEncoder()
      let ctxJSON = (try? String(decoding: encoder.encode(context), as: UTF8.self)) ?? "{}"
      let catJSON = (try? String(decoding: encoder.encode(catalog), as: UTF8.self)) ?? "{}"
      let raw = haruResolveTaskContext(
        contextJson: ctxJSON, catalogJson: catJSON, now: now.timeIntervalSinceReferenceDate)
      if let decoded = try? JSONDecoder().decode(ResolvedCreationContext.self, from: Data(raw.utf8))
      {
        return decoded
      }
      return ResolvedCreationContext(
        origin: context.origin ?? .inbox, projectId: nil, statusId: nil, defaultStatusId: "ready",
        parentId: nil, planned: nil, hasTime: false, duration: nil, priority: nil, labelIds: [],
        section: nil, milestoneId: nil)
    }

    static func revalidateDestination(
      draft: ComposerDraftValidationInput,
      newProjectID: String?,
      catalog: ComposerCatalogSnapshot
    ) -> DestinationRevalidation {
      let encoder = JSONEncoder()
      let draftJSON = (try? String(decoding: encoder.encode(draft), as: UTF8.self)) ?? "{}"
      let catJSON = (try? String(decoding: encoder.encode(catalog), as: UTF8.self)) ?? "{}"
      let raw = haruRevalidateTaskDestination(
        draftJson: draftJSON, projectId: newProjectID, catalogJson: catJSON)
      if let decoded = try? JSONDecoder().decode(DestinationRevalidation.self, from: Data(raw.utf8))
      {
        return decoded
      }
      return DestinationRevalidation(
        projectId: newProjectID, statusId: draft.statusId, statusResetToName: nil,
        parentId: draft.parentId, parentCleared: false, milestoneId: draft.milestoneId,
        milestoneCleared: false, labelIds: draft.labelIds, notice: nil)
    }

    static func validateDraft(
      draft: ComposerDraftValidationInput,
      catalog: ComposerCatalogSnapshot
    ) -> DraftValidationResult {
      let encoder = JSONEncoder()
      let draftJSON = (try? String(decoding: encoder.encode(draft), as: UTF8.self)) ?? "{}"
      let catJSON = (try? String(decoding: encoder.encode(catalog), as: UTF8.self)) ?? "{}"
      let raw = haruValidateTaskDraft(draftJson: draftJSON, catalogJson: catJSON)
      if let decoded = try? JSONDecoder().decode(DraftValidationResult.self, from: Data(raw.utf8)) {
        return decoded
      }
      return DraftValidationResult(valid: false, errors: ["Unable to validate task draft."])
    }

    // MARK: - Local Encrypted Draft Storage (CaptureQueue)

    private func persistRetainedDraft() {
      guard persistDrafts else { return }
      var metadata = draft
      metadata.files = nil
      guard let payload = try? JSONEncoder().encode(metadata) else { return }
      let text = String(decoding: payload, as: UTF8.self)
      var capture = CaptureDraft(body: text, files: draft.files ?? [:], destination: .tasks)
      if let existing = retainedDraftRow {
        capture.id = existing.id
      }
      if let saved = try? draftQueue.save(capture, replacing: retainedDraftRow) {
        retainedDraftRow = saved
      }
    }

    private func loadRetainedDraft() -> TaskComposerDraft? {
      guard persistDrafts else { return nil }
      guard let rows = try? draftQueue.list(), let latest = rows.first else { return nil }
      guard let capture = try? draftQueue.read(latest),
        var decoded = try? JSONDecoder().decode(TaskComposerDraft.self, from: Data(capture.body.utf8)),
        decoded.hasMeaningfulContent || !capture.files.isEmpty
      else {
        try? draftQueue.remove(latest)
        return nil
      }
      if !capture.files.isEmpty { decoded.files = capture.files }
      retainedDraftRow = latest
      return decoded
    }

    private func clearRetainedDraft() {
      guard persistDrafts else { return }
      if let rows = try? draftQueue.list() {
        for row in rows {
          try? draftQueue.remove(row)
        }
      }
      retainedDraftRow = nil
    }
  }

  // MARK: - TaskList Context Resolution Extensions

  extension TaskList {
    func buildCatalogSnapshot() -> ComposerCatalogSnapshot {
      let projects = catalog.records
        .filter { $0.kind == .project }
        .map { record in
          let stages = (record.planning?.stages ?? Stage.standard).map {
            ComposerStageSnapshot(id: $0.id, name: $0.name, category: $0.category, hidden: $0.hidden)
          }
          let milestones = (record.planning?.milestones ?? []).map(\.id)
          return ComposerProjectSnapshot(
            id: record.id,
            name: record.name,
            retired: record.retired == true,
            removed: record.removed == true,
            stages: stages,
            milestoneIds: milestones
          )
        }
      let tagIds = catalog.groups(.tag).map(\.id)
      let parents = items.map {
        ComposerParentSnapshot(id: $0.id.uuidString, projectId: $0.collectionID, trashed: $0.trashed)
      }
      return ComposerCatalogSnapshot(projects: projects, tagIds: tagIds, parents: parents)
    }

    func currentCreationContext(calendarDate: Date? = nil, calendarVisible: Bool = false)
      -> TaskCreationContext
    {
      // Search results -> Inbox, no properties
      if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return TaskCreationContext(origin: .search)
      }
      // Trash -> Inbox, no properties
      if scope == .trash && group.isEmpty {
        return TaskCreationContext(origin: .trash)
      }
      // Completed / History -> Current project or Inbox, normal initial status
      if isHistory {
        return TaskCreationContext(origin: .completed, projectId: group.isEmpty ? nil : group)
      }
      // Active task detail -> Task's project or Inbox, no other properties
      if !selecting, let active = item(selected), !active.trashed {
        return TaskCreationContext(origin: .taskDetail, projectId: active.collectionID)
      }
      // Archived project check
      if !group.isEmpty, let record = catalog.records.first(where: { $0.id == group }),
        record.retired == true || record.removed == true
      {
        return TaskCreationContext(origin: .archivedProject)
      }
      // Focus / Review / Graph
      if review == .focus {
        return TaskCreationContext(origin: .focus, projectId: group.isEmpty ? nil : group)
      }
      if review == .review {
        return TaskCreationContext(origin: .review, projectId: group.isEmpty ? nil : group)
      }
      if graphFocus != nil || layout == .graph {
        return TaskCreationContext(origin: .graph, projectId: group.isEmpty ? nil : group)
      }
      // Project context (composable with calendar if calendar is explicitly selected)
      if !group.isEmpty {
        return TaskCreationContext(origin: .project, projectId: group)
      }
      // Standard scopes
      switch scope {
      case .inbox, .all, .habits, .habitHistory, .sessionHistory:
        return TaskCreationContext(origin: .inbox)
      case .today:
        return TaskCreationContext(origin: .today, planned: Date().timeIntervalSinceReferenceDate)
      case .upcoming:
        return TaskCreationContext(origin: .upcoming)
      case .done, .canceled:
        return TaskCreationContext(origin: .completed)
      case .trash:
        return TaskCreationContext(origin: .trash)
      }
    }

    func openComposer(_ context: TaskCreationContext? = nil, habit: Bool? = nil) {
      endSelection()
      composer.open(in: self, context: context, habit: habit ?? (scope == .habits && context == nil))
    }

    func openInlineSubtaskComposer(
      for parent: Todo, surface: TaskComposerCoordinator.InlineSurface = .detail,
      initialTitle: String? = nil
    ) {
      endSelection()
      if composer.isPresented { composer.dismiss() }
      inlineSubtaskComposer.openInlineSubtask(
        for: parent, surface: surface, initialTitle: initialTitle, in: self)
    }

    @discardableResult
    func createQuickSubtasks(titles rawTitles: [String], parent: Todo) -> Bool {
      let titles = rawTitles
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
      guard !titles.isEmpty, !parent.trashed else { return false }
      guard !hasDrafts else {
        error = "Save your drafts before changing tasks."
        return false
      }
      let existingChildren = items.filter { !$0.trashed && $0.parentID == parent.id.uuidString }
      let nextStart = (existingChildren.compactMap(\.position).max() ?? existingChildren.count) + 1
      let newTasks = titles.enumerated().map { offset, title in
        Todo(
          title: title,
          parentID: parent.id.uuidString,
          position: nextStart + offset,
          revision: 1,
          collectionID: parent.collectionID
        )
      }
      do {
        remember(try TaskAccess.create(newTasks), action: "capture")
        reload()
        folded.remove(parent.id)
        return true
      } catch {
        self.error = error.localizedDescription
        return false
      }
    }

    @discardableResult
    func reorderSubtask(_ dragged: Todo, relativeTo target: Todo, reparent: Bool = false) -> Bool {
      guard dragged.id != target.id, !dragged.trashed, !target.trashed else { return false }
      if reparent {
        guard !isDescendant(target.id, ofAny: [dragged.id]) else {
          error = "This parent relationship would create a cycle."
          return false
        }
        return change([dragged], "parent", .project(target.id.uuidString))
      }
      let targetParentID = target.parentID
      if let targetParentUUID = targetParentID.flatMap(UUID.init(uuidString:)),
        isDescendant(targetParentUUID, ofAny: [dragged.id])
      {
        error = "This parent relationship would create a cycle."
        return false
      }
      if dragged.parentID != targetParentID {
        let value: TaskValue? = targetParentID.map { .project($0) }
        guard change([dragged], "parent", value) else { return false }
      }
      let siblings = items
        .filter { !$0.trashed && $0.parentID == targetParentID }
        .sorted { ($0.position ?? Int.max, $0.name) < ($1.position ?? Int.max, $1.name) }
      guard let freshDragged = siblings.first(where: { $0.id == dragged.id }) else { return false }
      var reordered = siblings.filter { $0.id != dragged.id }
      guard let targetIndex = reordered.firstIndex(where: { $0.id == target.id }) else { return false }
      reordered.insert(freshDragged, at: targetIndex)
      if reordered.map(\.id) == siblings.map(\.id) { return false }
      return change(reordered, "position")
    }

    func openSubtaskComposer(for parent: Todo) {
      if selected == parent.id {
        openInlineSubtaskComposer(for: parent, surface: .detail)
        return
      }
      endSelection()
      let ctx = TaskCreationContext(
        origin: .subtask,
        projectId: parent.collectionID,
        parentId: parent.id.uuidString
      )
      composer.open(in: self, context: ctx)
    }

    func openCalendarComposer(date: Date, hasTime: Bool = false, duration: Int? = nil) {
      endSelection()
      let ctx = TaskCreationContext(
        origin: .calendar,
        projectId: group.isEmpty ? nil : group,
        planned: date.timeIntervalSinceReferenceDate,
        hasTime: hasTime,
        duration: duration
      )
      composer.open(in: self, context: ctx)
    }
  }
#endif
