#if os(macOS)
import Combine
import Foundation

final class DesktopSyncStatus: ObservableObject {
  @Published var busy = false
  @Published var lastSync: Date?
  @Published var problem: String?
}
#endif
