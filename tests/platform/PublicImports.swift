import Foundation
import CryptoKit

@main enum PublicImports {
  @MainActor static func main() {
    guard let root = ProcessInfo.processInfo.environment["HARU_TEST_DIR"],
      root.hasPrefix("/tmp/haru-imports."), CommandLine.arguments.count == 2 else { exit(2) }
    do {
      let model = AppModel()
      guard model.ready, model.items.isEmpty else { exit(2) }
      let url = URL(fileURLWithPath: CommandLine.arguments[1])
      _ = try model.captureText(TextCapture.migration(url, kind: model.kind))
      let restored = AppModel()
      guard restored.ready, restored.items.count == model.items.count, !restored.items.isEmpty else { exit(1) }
      let rows = try restored.items.map { row -> [String: Any] in
        let files = try Writing.spans(row.body).compactMap(\.fileKey).map { key in
          SHA256.hash(data: try restored.file(key, for: row.id)).map { String(format: "%02x", $0) }.joined()
        }
        var result: [String: Any] = ["id":row.id.uuidString,"title":row.name, "body":row.body, "files":files]
        #if NOTES
        result["folder"] = restored.catalog.label(row.collectionID)
        #endif
        #if JOURNAL
        result["timestamp"] = row.date.timeIntervalSince1970
        result["starred"] = row.favorite == true
        #endif
        return result
      }
      FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: rows))
    } catch {
      fputs("Import failed: \(error.localizedDescription)\n", stderr)
      exit(1)
    }
  }
}
