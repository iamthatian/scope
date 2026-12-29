import Foundation

/// Only presentation waits. Each incoming packet is already durable before
/// changed() runs. The deadline starts at the first batch and never slides.
@MainActor final class SyncRefresh {
  private let notify: @MainActor @Sendable () -> Void
  private let deliver: @MainActor @Sendable (String?) -> Void
  // The macOS Tasks list prepares changes off-main. Bound the wait for
  // another packet to about two frames even when a fetch stays open.
  #if TASKS && os(macOS)
  private static let deadline: Duration = .milliseconds(32)
  #else
  private static let deadline: Duration = .milliseconds(150)
  #endif
  private var pending: Task<Void, Never>?

  nonisolated init(
    notify: @escaping @MainActor @Sendable () -> Void,
    report: @escaping @MainActor @Sendable (String?) -> Void
  ) {
    self.notify = notify
    self.deliver = report
  }

  func changed() {
    guard pending == nil else { return }
    pending = Task { [weak self] in
      do { try await Task.sleep(for: Self.deadline) } catch { return }
      guard !Task.isCancelled else { return }
      self?.finishFetch()
    }
  }

  func finishFetch() {
    guard pending != nil else { return }
    report(nil)
  }

  func report(_ problem: String?) {
    if let pending {
      pending.cancel()
      self.pending = nil
      notify()
      // Surface committed batches even if a subsequent batch failed. Never
      // let the pending success callback clear a later failure.
      if problem != nil { deliver(nil) }
    }
    deliver(problem)
  }
}
