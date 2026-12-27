import Foundation

@main enum PrivateTest {
  @MainActor static func main() async throws {
    let password = "한글-strong-passphrase"
    let text = "비밀 private"
    let data = try PrivateText.seal(text, password: password)
    let twin = try PrivateText.seal(text, password: password)
    let result = try PrivateText.open(data, password: password)
    precondition(result == text && data != twin && data.range(of: Data(text.utf8)) == nil)
    var corrupt = data
    corrupt[corrupt.count - 1] ^= 1
    precondition((try? PrivateText.open(corrupt, password: password)) == nil)
    precondition((try? PrivateText.open(data, password: "wrong")) == nil)
    precondition((try? PrivateText.open(data.prefix(15), password: password)) == nil)
    let name = "haru.test." + UUID().uuidString
    let settings = UserDefaults(suiteName: name)!
    defer { settings.removePersistentDomain(forName: name) }
    settings.set(true, forKey: "RequireJournalAuthentication")
    settings.set(
      try PrivateText.seal("Haru Journal unlock", password: password),
      forKey: "JournalAlternateUnlock")
    let lock = Privacy(defaults: settings)
    precondition(lock.locked)
    await lock.check("incorrect password", create: false)
    precondition(lock.locked)
    await lock.check(password, create: false)
    precondition(!lock.locked)
    lock.lock()
    let pending = Task { @MainActor in await lock.check(password, create: false) }
    while !lock.checking { await Task.yield() }
    lock.lock()
    await pending.value
    precondition(lock.locked)
    print("PASS Journal cold start, alternate unlock and cancellation on background")
    print(
      "PASS encrypted attachments, Unicode, randomization, tampering, truncation and wrong passphrase"
    )
  }
}
