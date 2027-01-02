import Foundation
import os

enum WorkspaceTiming {
  static let log = OSSignposter(subsystem: "Haru.Tasks", category: "Workspace")

  static func interval<T>(_ name: StaticString, _ work: () -> T) -> T {
    let state = log.beginInterval(name)
    defer { log.endInterval(name, state) }
    return work()
  }
}

#if HARU_BENCH
@MainActor enum WorkspaceTransitionMetrics {
  static var preparationTimes: [Double] = []
  static var staleCommitsRejected = 0
  static var rendererActivations = 0
  static var rendererPreparations = 0
  static var paneLayouts = 0
  static var listUpdates = 0

  static func reset() {
    preparationTimes.removeAll()
    staleCommitsRejected = 0
    rendererActivations = 0
    rendererPreparations = 0
    paneLayouts = 0
    listUpdates = 0
  }

  static func now() -> Double {
    Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000
  }

  static func percentile(_ values: [Double], _ fraction: Double) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let index = min(sorted.count - 1, max(0, Int(ceil(fraction * Double(sorted.count))) - 1))
    return sorted[index]
  }
}
#endif

/// Owns when the Tasks workspace changes. Feature views continue to own how
/// their content renders; every model-driven update funnels through one
/// main-queue commit with a monotonically increasing revision so stale
/// asynchronous work can be rejected.
@MainActor final class WorkspaceCoordinator {
  private var pendingInvalidation: WorkspaceInvalidation = []
  private var pendingModelCheck = false
  private var scheduled = false
  private var publication: UInt64 = 0
  private let commit: (WorkspaceInvalidation, Bool, UInt64) -> Void
  private(set) var revision: UInt64 = 0

  init(commit: @escaping (WorkspaceInvalidation, Bool, UInt64) -> Void) {
    self.commit = commit
  }

  func schedule(_ invalidation: WorkspaceInvalidation = [], checkModel: Bool = false) {
    if !invalidation.isEmpty { pendingInvalidation.formUnion(invalidation) }
    if checkModel { pendingModelCheck = true }
    guard !scheduled else { return }
    scheduled = true
    let token = publication
    DispatchQueue.main.async { [weak self] in
      guard let self, self.scheduled, self.publication == token else { return }
      self.scheduled = false
      let requested = self.pendingInvalidation
      self.pendingInvalidation = []
      let check = self.pendingModelCheck
      self.pendingModelCheck = false
      self.revision &+= 1
      WorkspaceTiming.interval("Workspace commit") {
        self.commit(requested, check, self.revision)
      }
    }
  }

  /// Cancels any queued publication and performs the commit immediately.
  @discardableResult
  func commitNow(_ invalidation: WorkspaceInvalidation = [], checkModel: Bool = false) -> UInt64 {
    publication &+= 1
    scheduled = false
    if !invalidation.isEmpty { pendingInvalidation.formUnion(invalidation) }
    if checkModel { pendingModelCheck = true }
    let requested = pendingInvalidation
    pendingInvalidation = []
    let check = pendingModelCheck
    pendingModelCheck = false
    revision &+= 1
    WorkspaceTiming.interval("Workspace commit") {
      commit(requested, check, revision)
    }
    return revision
  }
}
