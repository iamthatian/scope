import Foundation

/// Monotonic-clock expiration controller for visible toasts.
/// - Timers start only when a toast becomes readable (enters the visible stack).
/// - Supports whole-stack pause/resume (hover, expand, keyboard focus, drag, window inactive).
/// - Enforces a minimum grace duration on resume so a toast never vanishes abruptly.
typealias ToastLifetimeController = ToastTimer<ContinuousClock>

@MainActor final class ToastTimer<C: Clock> where C.Duration == Duration {
  private struct Entry {
    var remaining: Duration
    var deadline: C.Instant?
    var task: Task<Void, Never>?
  }

  private let clock: C
  private let minimumResumeGrace: Duration
  private var entries: [UUID: Entry] = [:]
  private(set) var isPaused = false
  var onExpire: (@MainActor (UUID) -> Void)?

  init(clock: C = ContinuousClock(), minimumResumeGrace: Duration = .milliseconds(600)) {
    self.clock = clock
    self.minimumResumeGrace = minimumResumeGrace
  }

  /// Starts or restarts a monotonic expiration timer for a visible toast.
  /// Persistent toasts (`lifetime.duration == nil`) do not schedule a timer.
  func start(id: UUID, lifetime: FeedbackLifetime, now: C.Instant? = nil) {
    cancel(id: id)
    guard let duration = lifetime.duration else { return }
    let current = now ?? clock.now
    if isPaused {
      entries[id] = Entry(remaining: duration, deadline: nil, task: nil)
    } else {
      scheduleTask(id: id, duration: duration, now: current)
    }
  }

  /// Cancels and removes the timer for a toast (dismissed, demoted, or morphed to persistent).
  func cancel(id: UUID) {
    entries[id]?.task?.cancel()
    entries.removeValue(forKey: id)
  }

  /// Cancels all active timers.
  func cancelAll() {
    for entry in entries.values {
      entry.task?.cancel()
    }
    entries.removeAll()
  }

  /// Pauses or resumes all visible toast timers atomically.
  func setPaused(_ paused: Bool, now: C.Instant? = nil) {
    guard isPaused != paused else { return }
    isPaused = paused
    let current = now ?? clock.now

    if paused {
      for id in Array(entries.keys) {
        guard var entry = entries[id] else { continue }
        entry.task?.cancel()
        entry.task = nil
        if let deadline = entry.deadline {
          let left = current.duration(to: deadline)
          entry.remaining = left > minimumResumeGrace ? left : minimumResumeGrace
        }
        entry.deadline = nil
        entries[id] = entry
      }
    } else {
      for id in Array(entries.keys) {
        guard let entry = entries[id] else { continue }
        let delay = entry.remaining > minimumResumeGrace ? entry.remaining : minimumResumeGrace
        scheduleTask(id: id, duration: delay, now: current)
      }
    }
  }

  /// Returns whether a toast currently has an active or paused expiration timer.
  func hasTimer(for id: UUID) -> Bool {
    entries[id] != nil
  }

  /// Remaining duration for testing and diagnostics.
  func remainingDuration(for id: UUID, now: C.Instant? = nil) -> Duration? {
    guard let entry = entries[id] else { return nil }
    if let deadline = entry.deadline {
      let current = now ?? clock.now
      let left = current.duration(to: deadline)
      return left > .zero ? left : .zero
    }
    return entry.remaining
  }

  private func scheduleTask(id: UUID, duration: Duration, now: C.Instant) {
    let deadline = now.advanced(by: duration)
    let task = Task { [weak self, clock] in
      do { try await clock.sleep(until: deadline, tolerance: nil) } catch { return }
      guard !Task.isCancelled, let self else { return }
      guard !self.isPaused, self.entries[id] != nil else { return }
      self.entries.removeValue(forKey: id)
      self.onExpire?(id)
    }
    entries[id] = Entry(remaining: duration, deadline: deadline, task: task)
  }
}
