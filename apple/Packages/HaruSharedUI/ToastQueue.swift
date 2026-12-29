import Foundation

/// Pure state machine governing Haru's visible toast stack (up to 3 cards),
/// bounded pending queue, deferred insertion during user interaction,
/// time-windowed aggregation, duplicate error consolidation, and priority preservation.
@MainActor struct ToastQueue {
  nonisolated static let defaultMaxVisible = 3
  nonisolated static let defaultMaxPending = 12
  nonisolated static let defaultAggregationWindow: Duration = .milliseconds(800)
  nonisolated static let defaultStaleRoutineAge: Duration = .seconds(15)

  let maxVisible: Int
  let maxPending: Int
  let aggregationWindow: Duration
  let staleRoutineAge: Duration

  /// Cards currently presented in the stack. Index 0 is the front (newest) card.
  private(set) var visible: [ToastModel] = []
  /// Bounded queue of waiting messages not yet visible.
  private(set) var pending: [ToastModel] = []
  /// Messages that arrived while the user was actively interacting with the stack
  /// so inserting them won't shift the user's current action target.
  private(set) var deferred: [ToastModel] = []

  init(
    maxVisible: Int = defaultMaxVisible,
    maxPending: Int = defaultMaxPending,
    aggregationWindow: Duration = defaultAggregationWindow,
    staleRoutineAge: Duration = defaultStaleRoutineAge
  ) {
    self.maxVisible = max(1, maxVisible)
    self.maxPending = max(1, maxPending)
    self.aggregationWindow = aggregationWindow
    self.staleRoutineAge = staleRoutineAge
  }

  var pendingCount: Int {
    pending.count + deferred.count
  }

  var isEmpty: Bool {
    visible.isEmpty && pending.isEmpty && deferred.isEmpty
  }

  /// Result of enqueuing a toast, telling the coordinator which timers/announcements to trigger.
  struct EnqueueResult {
    /// Toasts that became newly visible (start their expiration timer now).
    var becameVisible: [ToastModel] = []
    /// Toasts that were demoted from visible back to pending (pause/cancel their timer).
    var demotedFromVisible: [UUID] = []
    /// Toast updated in place (e.g. via aggregation or duplicate consolidation).
    var updatedInPlace: ToastModel?
    /// Whether the coordinator should announce this change to VoiceOver.
    var shouldAnnounce: ToastModel?
  }

  // MARK: - Enqueue

  mutating func enqueue(
    _ incoming: ToastModel,
    now: ContinuousClock.Instant,
    isInteracting: Bool
  ) -> EnqueueResult {
    pruneStalePending(now: now)

    // 1. Consolidate duplicate errors (or explicitly deduplicated toasts) in place.
    if incoming.consolidateDuplicates {
      if let updated = consolidateDuplicate(incoming, now: now) {
        return EnqueueResult(updatedInPlace: updated, shouldAnnounce: nil)
      }
    }

    // 2. Aggregate compatible rapid operations within the aggregation window (600–1000 ms).
    if incoming.aggregation != nil {
      if let updated = aggregateCompatible(incoming, now: now) {
        return EnqueueResult(updatedInPlace: updated, shouldAnnounce: updated)
      }
    }

    // 3. If user is currently interacting with the stack, defer insertion so action targets stay stationary.
    if isInteracting && !visible.isEmpty {
      insertIntoDeferred(incoming)
      return EnqueueResult(shouldAnnounce: incoming.priority >= .important ? incoming : nil)
    }

    // 4. Insert into visible stack or pending queue while preserving priority.
    var result = EnqueueResult()
    if visible.count < maxVisible {
      visible.insert(incoming, at: 0)
      result.becameVisible.append(incoming)
      result.shouldAnnounce = incoming
      return result
    }

    // Stack is full (3 cards). Never let a routine/normal toast evict a critical error,
    // and never let an important failure stay hidden behind routine successes.
    if incoming.priority >= .important {
      if let evictIndex = visible.lastIndex(where: { $0.priority < incoming.priority }) {
        let demoted = visible.remove(at: evictIndex)
        result.demotedFromVisible.append(demoted.id)
        insertIntoPending(demoted, now: now)
        visible.insert(incoming, at: 0)
        result.becameVisible.append(incoming)
        result.shouldAnnounce = incoming
        return result
      }
    }

    // Otherwise, place in the bounded pending queue.
    insertIntoPending(incoming, now: now)
    if incoming.priority >= .important {
      result.shouldAnnounce = incoming
    }
    return result
  }

  // MARK: - In-Place Update (Morphing)

  @discardableResult
  mutating func update(
    id: UUID,
    now: ContinuousClock.Instant,
    _ mutate: (inout ToastModel) -> Void
  ) -> (toast: ToastModel, isVisible: Bool)? {
    if let index = visible.firstIndex(where: { $0.id == id }) {
      mutate(&visible[index])
      visible[index].lastUpdatedAt = now
      return (visible[index], true)
    }
    if let index = deferred.firstIndex(where: { $0.id == id }) {
      mutate(&deferred[index])
      deferred[index].lastUpdatedAt = now
      return (deferred[index], false)
    }
    if let index = pending.firstIndex(where: { $0.id == id }) {
      mutate(&pending[index])
      pending[index].lastUpdatedAt = now
      return (pending[index], false)
    }
    return nil
  }

  // MARK: - Dismiss & Promotion

  struct DismissResult {
    var removed: ToastModel?
    var promoted: [ToastModel] = []
  }

  mutating func dismiss(
    id: UUID,
    now: ContinuousClock.Instant,
    isInteracting: Bool
  ) -> DismissResult {
    var result = DismissResult()

    if let index = visible.firstIndex(where: { $0.id == id }) {
      result.removed = visible.remove(at: index)
      if !isInteracting {
        result.promoted = promotePending(now: now)
      }
      return result
    }
    if let index = deferred.firstIndex(where: { $0.id == id }) {
      result.removed = deferred.remove(at: index)
      return result
    }
    if let index = pending.firstIndex(where: { $0.id == id }) {
      result.removed = pending.remove(at: index)
      return result
    }
    return result
  }

  /// Removes all error toasts matching a predicate (e.g. when the underlying error clears).
  mutating func removeErrors(
    now: ContinuousClock.Instant,
    isInteracting: Bool,
    where predicate: (ToastModel) -> Bool = { $0.isError }
  ) -> (removedIDs: [UUID], promoted: [ToastModel]) {
    var removedIDs: [UUID] = []
    visible.removeAll { toast in
      if predicate(toast) {
        removedIDs.append(toast.id)
        return true
      }
      return false
    }
    deferred.removeAll { toast in
      if predicate(toast) {
        removedIDs.append(toast.id)
        return true
      }
      return false
    }
    pending.removeAll { toast in
      if predicate(toast) {
        removedIDs.append(toast.id)
        return true
      }
      return false
    }
    let promoted = isInteracting ? [] : promotePending(now: now)
    return (removedIDs, promoted)
  }

  /// Flushes deferred insertions and fills available visible slots once user interaction ends.
  mutating func flushDeferred(now: ContinuousClock.Instant) -> (
    becameVisible: [ToastModel], demoted: [UUID]
  ) {
    pruneStalePending(now: now)
    var becameVisible: [ToastModel] = []
    var demoted: [UUID] = []

    let toProcess = deferred
    deferred.removeAll()

    for toast in toProcess {
      let res = enqueue(toast, now: now, isInteracting: false)
      becameVisible.append(contentsOf: res.becameVisible)
      demoted.append(contentsOf: res.demotedFromVisible)
    }

    let promoted = promotePending(now: now)
    becameVisible.append(contentsOf: promoted)
    return (becameVisible, demoted)
  }

  mutating func dismissAll() -> [UUID] {
    let ids = visible.map(\.id) + deferred.map(\.id) + pending.map(\.id)
    visible.removeAll()
    deferred.removeAll()
    pending.removeAll()
    return ids
  }

  func toast(id: UUID) -> ToastModel? {
    visible.first(where: { $0.id == id })
      ?? deferred.first(where: { $0.id == id })
      ?? pending.first(where: { $0.id == id })
  }

  // MARK: - Private Helpers

  private mutating func consolidateDuplicate(
    _ incoming: ToastModel,
    now: ContinuousClock.Instant
  ) -> ToastModel? {
    func matches(_ existing: ToastModel) -> Bool {
      existing.dedupeKey == incoming.dedupeKey && existing.title == incoming.title
        && existing.description == incoming.description
    }

    if let idx = visible.firstIndex(where: matches) {
      visible[idx].duplicateCount += 1
      visible[idx].lastUpdatedAt = now
      if let newAction = incoming.action {
        visible[idx].action = newAction
      }
      return visible[idx]
    }
    if let idx = deferred.firstIndex(where: matches) {
      deferred[idx].duplicateCount += 1
      deferred[idx].lastUpdatedAt = now
      if let newAction = incoming.action {
        deferred[idx].action = newAction
      }
      return deferred[idx]
    }
    if let idx = pending.firstIndex(where: matches) {
      pending[idx].duplicateCount += 1
      pending[idx].lastUpdatedAt = now
      if let newAction = incoming.action {
        pending[idx].action = newAction
      }
      return pending[idx]
    }
    return nil
  }

  private mutating func aggregateCompatible(
    _ incoming: ToastModel,
    now: ContinuousClock.Instant
  ) -> ToastModel? {
    guard let incomingAgg = incoming.aggregation else { return nil }

    func canMerge(_ existing: ToastModel) -> Bool {
      guard let existingAgg = existing.aggregation, existingAgg.key == incomingAgg.key else {
        return false
      }
      let elapsed = existing.lastUpdatedAt.duration(to: now)
      return elapsed <= aggregationWindow
    }

    func applyMerge(into existing: inout ToastModel) {
      existing.aggregatedCount += incomingAgg.itemCount
      existing.title = incomingAgg.formatTitle(existing.aggregatedCount)
      // Once aggregated across multiple items, drop single-item subtitle so the summary stays crisp.
      if existing.aggregatedCount > 1 {
        existing.description = nil
      }
      existing.lastUpdatedAt = now
      existing.announcement = existing.title
      if incomingAgg.combineActions, let newAction = incoming.action {
        if let prevAction = existing.action {
          // Execute newest undo first (LIFO) so sequential storage undo tokens unwind cleanly.
          existing.action = FeedbackAction(
            id: newAction.id,
            title: newAction.title,
            role: newAction.role
          ) {
            newAction.handler()
            prevAction.handler()
          }
        } else {
          existing.action = newAction
        }
      }
    }

    if let idx = visible.firstIndex(where: canMerge) {
      applyMerge(into: &visible[idx])
      return visible[idx]
    }
    if let idx = deferred.firstIndex(where: canMerge) {
      applyMerge(into: &deferred[idx])
      return deferred[idx]
    }
    if let idx = pending.firstIndex(where: canMerge) {
      applyMerge(into: &pending[idx])
      return pending[idx]
    }
    return nil
  }

  private mutating func insertIntoDeferred(_ toast: ToastModel) {
    if deferred.count >= maxPending {
      // Drop the oldest lowest-priority routine item if deferred queue is full.
      if let dropIndex = deferred.firstIndex(where: { $0.priority <= .normal }) {
        deferred.remove(at: dropIndex)
      } else if toast.priority <= .normal {
        return
      } else {
        deferred.removeFirst()
      }
    }
    deferred.append(toast)
  }

  private mutating func insertIntoPending(_ toast: ToastModel, now: ContinuousClock.Instant) {
    pruneStalePending(now: now)
    if pending.count >= maxPending {
      // Never drop a critical/important error to make room for a routine message.
      if toast.priority <= .normal {
        if let dropIndex = pending.firstIndex(where: { $0.priority <= toast.priority }) {
          pending.remove(at: dropIndex)
        } else {
          return
        }
      } else {
        if let dropIndex = pending.firstIndex(where: { $0.priority < toast.priority }) {
          pending.remove(at: dropIndex)
        } else {
          pending.removeFirst()
        }
      }
    }
    // Insert maintaining descending priority, FIFO within the same priority.
    if let insertAt = pending.firstIndex(where: { $0.priority < toast.priority }) {
      pending.insert(toast, at: insertAt)
    } else {
      pending.append(toast)
    }
  }

  private mutating func pruneStalePending(now: ContinuousClock.Instant) {
    pending.removeAll { toast in
      toast.priority <= .normal && toast.createdAt.duration(to: now) > staleRoutineAge
    }
  }

  private mutating func promotePending(now: ContinuousClock.Instant) -> [ToastModel] {
    pruneStalePending(now: now)
    var promoted: [ToastModel] = []
    while visible.count < maxVisible && !pending.isEmpty {
      let next = pending.removeFirst()
      visible.insert(next, at: 0)
      promoted.append(next)
    }
    return promoted
  }
}
