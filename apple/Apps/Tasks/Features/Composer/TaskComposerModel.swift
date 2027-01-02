#if TASKS
  import Foundation
  import Combine
#if os(macOS)
import AppKit
#else
import UIKit
#endif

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
    var taskDate: TaskDate?
    var estimate: Int?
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
    let taskDate: TaskDate?
    let estimate: Int?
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
    let taskDate: TaskDate?
    let estimate: Int?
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
    var taskDate: DraftProperty<TaskDate> = .empty
    var priority: DraftProperty<Int> = .empty
    var tagIDs: DraftProperty<[String]> = .empty
    var recurrence: DraftProperty<RepeatRule> = .empty
    var estimate: DraftProperty<Int> = .empty
    var reminder: DraftProperty<Date> = .empty
    var alertMinutes: [Int]? = nil
    var parentID: DraftProperty<String> = .empty
    var section: DraftProperty<String> = .empty
    var milestoneID: DraftProperty<String> = .empty
    var dependencies: [String] = []
    var subtasks: [String] = []

    /// Merely inheriting a project or Today's date does not constitute a meaningful draft.
    var hasMeaningfulContent: Bool {
      if files?.isEmpty == false { return true }
      if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
      if !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
      if !subtasks.filter({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }).isEmpty {
        return true
      }
      let explicitSources: [PropertySource] = [
        projectID.source, statusID.source, taskDate.source,
        priority.source, tagIDs.source, recurrence.source, estimate.source,
        reminder.source, parentID.source, section.source, milestoneID.source,
      ]
      if explicitSources.contains(.explicit) || explicitSources.contains(.explicitlyCleared) {
        return true
      }
      if !dependencies.isEmpty { return true }
      return false
    }
  }

  enum TaskComposerDiscardPrompt: Equatable {
    case dismissWithChanges
    case explicitDiscard
    case replaceRetainedDraft(context: TaskCreationContext, draftTitle: String?)

    var title: String {
      switch self {
      case .dismissWithChanges:
        return String(localized: "Discard unsaved task?")
      case .explicitDiscard:
        return String(localized: "Discard this draft?")
      case .replaceRetainedDraft:
        return String(localized: "Replace unfinished task draft?")
      }
    }

    var message: String {
      switch self {
      case .dismissWithChanges:
        return String(
          localized:
            "You have unsaved changes in this task. You can save it as a draft to finish later or discard it."
        )
      case .explicitDiscard:
        return String(localized: "Your changes to this new task will be permanently discarded.")
      case .replaceRetainedDraft(_, let draftTitle):
        if let draftTitle, !draftTitle.isEmpty {
          return String(
            localized:
              "You have an unfinished task draft (“\(draftTitle)”). Starting a new task here will discard it."
          )
        }
        return String(
          localized: "You have an unfinished task draft. Starting a new task here will discard it.")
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
    @Published var caretOffset: Int? = nil
    @Published var isComposingIME = false
    @Published var validationError: String? = nil
    @Published var revalidationNotice: String? = nil
    @Published var focusTitleNonce = 0
    @Published var focusDescriptionNonce = 0
    @Published var submitting = false
    @Published var pendingDiscardPrompt: TaskComposerDiscardPrompt? = nil
    @Published var pendingSubtaskText = ""
    private var validationFeedbackDocumentID: UUID?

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

    // MARK: - Typed Validation Feedback

    /// Publishes user-facing validation through the shared feedback pipeline while
    /// retaining the draft's authoritative validationError for existing callers.
    private func failValidation(_ message: String, field: String? = nil, in w: TaskList) {
      validationError = message
      let id = draft.operationID
      validationFeedbackDocumentID = id
      w.feedback.post(
        .invalidPropertyInput(documentID: id, field: field, message: message))
    }

    /// Clears the typed inline validation item owned by this draft attempt.
    func resolveValidationFeedback(in w: TaskList) {
      guard let id = validationFeedbackDocumentID else { return }
      validationFeedbackDocumentID = nil
      w.feedback.post(.invalidPropertyResolved(documentID: id, field: nil))
    }

    private var retainedDraftRow: CaptureRow? = nil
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

    // MARK: - Effective Properties (Provenance Precedence: Explicit > Inherited > Default)
    // Recognized natural-language spans never mutate properties or strip title text until explicitly accepted.

    var effectiveProjectID: String? {
      switch draft.projectID.source {
      case .explicit: return draft.projectID.value
      case .explicitlyCleared: return nil
      default: return draft.projectID.value
      }
    }

    var effectiveStatusID: String? {
      switch draft.statusID.source {
      case .explicit: return draft.statusID.value
      case .explicitlyCleared: return nil
      default: return draft.statusID.value
      }
    }

    var effectiveTaskDate: TaskDate? {
      switch draft.taskDate.source {
      case .explicit: return draft.taskDate.value
      case .explicitlyCleared: return nil
      default: return draft.taskDate.value
      }
    }

    var effectivePriority: Int? {
      switch draft.priority.source {
      case .explicit: return draft.priority.value
      case .explicitlyCleared: return nil
      default: return draft.priority.value
      }
    }

    var effectiveTagIDs: [String] {
      switch draft.tagIDs.source {
      case .explicit: return (draft.tagIDs.value ?? []).sorted()
      case .explicitlyCleared: return []
      default: return (draft.tagIDs.value ?? []).sorted()
      }
    }

    var effectiveRecurrence: RepeatRule? {
      switch draft.recurrence.source {
      case .explicit: return draft.recurrence.value
      case .explicitlyCleared: return nil
      default: return draft.recurrence.value
      }
    }

    var effectiveDuration: Int? {
      switch draft.estimate.source {
      case .explicit: return draft.estimate.value
      case .explicitlyCleared: return nil
      default: return draft.estimate.value
      }
    }

    var effectiveReminder: Date? {
      switch draft.reminder.source {
      case .explicit: return draft.reminder.value
      case .explicitlyCleared: return nil
      default: return draft.reminder.value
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
      Array(Set(draft.dependencies)).sorted()
    }

    var normalizedTitle: String {
      draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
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
      resolveValidationFeedback(in: w)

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
        resolveValidationFeedback(in: w)
        focusTitleNonce += 1
        return
      }

      if habit {
        draft = TaskComposerDraft(habitGoal: HabitGoal())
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
      resolveValidationFeedback(in: w)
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
      if let date = resolved.taskDate {
        next.taskDate = .inherited(date)
      }
      if let estimate = resolved.estimate { next.estimate = .inherited(estimate) }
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
      validationError = nil
      revalidationNotice = nil
    }

    func openInlineSubtask(
      for parent: Todo, surface: InlineSurface = .detail, initialTitle: String? = nil, in w: TaskList
    ) {
      guard w.canAddSubtask(to: parent.id) else { return }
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
      // The modal presentation token restores the editor's responder and
      // selection. Re-focusing the title here would steal focus from a
      // description edit that was in progress before the prompt appeared.
      pendingDiscardPrompt = nil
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
      resolveValidationFeedback(in: w)
      if let restored = loadRetainedDraft() {
        draft = restored
        pendingSubtaskText = ""
        isPresented = true
        focusTitleNonce += 1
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
        validationError = nil
        revalidationNotice = nil
      }
      pendingSubtaskText = ""
      isPresented = false
      inlineParentID = nil
      inlineSurface = nil
    }

    func discardDraft() {
      pendingDiscardPrompt = nil
      clearRetainedDraft()
      draft = TaskComposerDraft()
      pendingSubtaskText = ""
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
      resolveValidationFeedback(in: w)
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

    func setTaskDate(_ date: TaskDate?) {
      draft.taskDate = date.map { .explicit($0) } ?? .cleared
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
        draft.estimate = .explicit(minutes)
      } else {
        draft.estimate = .cleared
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

    // MARK: - Completion Acceptance & NLP Analysis

    func prepareCompletionAction(_ action: TaskCompletionAction, in w: TaskList) -> TaskCompletionMutation? {
      switch action {
      case .setDestination(let id):
        guard w.catalog.records.contains(where: { $0.id == id && $0.removed != true }) else { return nil }
      case .addLabel(let id):
        guard w.catalog.records.contains(where: { $0.id == id && $0.removed != true }) else { return nil }
      case .openTask(let id):
        guard w.item(id) != nil else { return nil }
      default:
        break
      }
      let previous = draft
      let previousError = validationError
      let previousNotice = revalidationNotice
      return TaskCompletionMutation(
        apply: { [weak self] in self?.applyCompletionAction(action, in: w) ?? false },
        revert: { [weak self] in
          guard let self else { return }
          self.draft = previous
          self.validationError = previousError
          self.revalidationNotice = previousNotice
        })
    }

    func applyCompletionAction(_ action: TaskCompletionAction, in w: TaskList) -> Bool {
      switch action {
      case .setDestination(let id):
        guard w.catalog.records.contains(where: { $0.id == id && $0.removed != true }) else { return false }
        selectDestination(id, in: w)
        return true
      case .addLabel(let id):
        guard w.catalog.records.contains(where: { $0.id == id && $0.removed != true }) else { return false }
        var current = Set(effectiveTagIDs)
        current.insert(id)
        draft.tagIDs = .explicit(current.sorted())
        validationError = nil
        return true
      case .setPriority(let level):
        setPriority(level == 0 ? nil : level)
        return true
      case .setTaskDate(let date):
        setTaskDate(date)
        return true
      case .setEstimate(let minutes):
        setDuration(minutes)
        return true
      case .setRecurrence(let rule):
        setRecurrence(rule)
        return true
      case .setReminder(let reminder):
        setReminder(reminder)
        return true
      case .addDependency(let depID):
        if !draft.dependencies.contains(depID) {
          draft.dependencies.append(depID)
        }
        return true
      case .openTask(let taskID):
        dismiss()
        w.selected = taskID
        return true
      case .insertText:
        return true
      }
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
          failValidation(w.error ?? String(localized: "Could not save habit."), in: w)
          return false
        }
        discardDraft()
        if continueAdding { open(in: w, habit: true) }
        return true
      }
      let finalTitle = normalizedTitle
      guard !finalTitle.isEmpty else {
        failValidation(String(localized: "Enter a task title."), field: "title", in: w)
        return false
      }

      let catalog = w.buildCatalogSnapshot()
      let validation = Self.validateDraft(draft: buildValidationInput(titleOverride: finalTitle), catalog: catalog)
      guard validation.valid else {
        failValidation(
          validation.errors.first ?? String(localized: "Check task properties before creating."),
          field: "properties", in: w)
        return false
      }

      if let parent = effectiveParentID.flatMap(UUID.init(uuidString:)),
        !w.canAddSubtask(to: parent, additionalDepth: draft.subtasks.isEmpty ? 0 : 1) {
        failValidation(TaskList.taskDepthHint, field: "parent", in: w)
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
        taskDate: effectiveTaskDate,
        estimate: effectiveDuration,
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
        // File insertions append to the draft. Build the block index after all
        // placements are final, keeping the draft's existing mark offsets.
        if let runs = draft.media?.runs { try task.setSemanticRuns(runs) }
        else { try task.initializeRichBody() }
        rowsToCreate[0] = task
        let token = try TaskAccess.create(rowsToCreate, requestID: draft.operationID.uuidString, media: media)
        w.remember(token, action: "capture")
        if let pid = targetProject { recordRecentProject(pid) }
        if let parentID = effectiveParentID, let uuid = UUID(uuidString: parentID) {
          w.folded.remove(uuid)
        }
        w.reload()
        for section in w.sections where section.rows.contains(where: { $0.id == task.id }) {
          w.setSectionFold(section.id, collapsed: false)
        }

        // If current view/filters hide the newly created task, show minimal confirmation with Open action.
        // Skip for inline subtask creation where the new subtask appears directly in the open task detail.
        let isVisiblyInserted = w.visible.contains { $0.id == task.id }
        if !isVisiblyInserted && inlineParentID == nil {
          let destName = targetProject.map { w.catalog.label($0) } ?? "Inbox"
          w.showCreationNotice(taskID: task.id, destinationName: destName)
        }

        clearRetainedDraft()
        resolveValidationFeedback(in: w)

        if continueAdding {
          // Retain original creation context, clear title/description/per-task overrides & operationID
          let preservedContext = draft.originalContext
          applyFreshContext(preservedContext, in: w)
          focusTitleNonce += 1
        } else {
          draft = TaskComposerDraft()
          pendingSubtaskText = ""
          validationError = nil
          revalidationNotice = nil
          isPresented = false
          inlineParentID = nil
          inlineSurface = nil
        }
        return true
      } catch {
        failValidation(error.localizedDescription, in: w)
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
        taskDate: effectiveTaskDate,
        estimate: effectiveDuration,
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
        parentId: nil, taskDate: nil, estimate: nil, priority: nil, labelIds: [],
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
      return DraftValidationResult(
        valid: false, errors: [String(localized: "Unable to validate task draft.")])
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
          let stages = catalog.effectiveStages(for: record.id).map {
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
        return TaskCreationContext(origin: .today, taskDate: TaskDate(.now))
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
      guard canAddSubtask(to: parent.id) else { return }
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
      guard !titles.isEmpty, !parent.trashed, canAddSubtask(to: parent.id) else { return false }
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
      guard canAddSubtask(to: parent.id) else { return }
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
        taskDate: TaskDate(date, end: hasTime ? duration.map { date.addingTimeInterval(Double($0) * 60) } : nil,
          timed: hasTime)
      )
      composer.open(in: self, context: ctx)
    }
  }
#endif
