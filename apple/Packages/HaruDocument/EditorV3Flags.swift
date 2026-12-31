import Foundation

/// Feature flags gating incremental Haru Editor V3 rollout (V3 Part XI).
///
/// - `storageV3Enabled` defaults to `false` so existing V2 libraries and mixed-version
///   sync peers remain 100% compatible until explicitly opted in via `UserDefaults`
///   (`haru.editor.v3.storage`) or `HARU_EDITOR_V3_STORAGE=1`.
/// - `outlineV3Enabled` defaults to `true` so the V3 Outline Navigator sidebar (with
///   Org-mode visibility cycling, narrowing, and section commands) is immediately live.
enum HaruEditorV3Flags {
    static let storageDefaultsKey = "haru.editor.v3.storage"
    static let outlineDefaultsKey = "haru.editor.v3.outline"

    private static var storageOverride: Bool?

    static var storageV3Enabled: Bool {
        if let storageOverride { return storageOverride }
        if let env = ProcessInfo.processInfo.environment["HARU_EDITOR_V3_STORAGE"] {
            return env == "1" || env.lowercased() == "true"
        }
        return UserDefaults.standard.bool(forKey: storageDefaultsKey)
    }

    static var outlineV3Enabled: Bool {
        if let env = ProcessInfo.processInfo.environment["HARU_EDITOR_V3_OUTLINE"] {
            return env != "0" && env.lowercased() != "false"
        }
        if UserDefaults.standard.object(forKey: outlineDefaultsKey) != nil {
            return UserDefaults.standard.bool(forKey: outlineDefaultsKey)
        }
        return true
    }

    static func setStorageV3EnabledForTesting(_ enabled: Bool?) {
        storageOverride = enabled
    }
}
