import CryptoKit
import Foundation

@main enum TestSecurity {
  static func check(_ value: Bool, _ line: Int = #line) throws {
    guard value else { throw LibraryProtection.Failure("Assertion failed at line " + String(line)) }
  }
  static func main() throws {
    // Fixed synthetic CryptoKit vectors. Never regenerate them on a format change.
    let frozen = try LibraryProtection(.notes, raw: Data(repeating: 7, count: 32))
    for sample in ["SEFSVS1TRUFMRUQtMQsLCwsLCwsLCwsLC+Jsokpv0wzGdPyXSQafXTfP2Egs1LchwrYlvbXz", "SEFSVS1TRUFMRUQtMhm6ir7E2mPU+IbwN45SCQbd9BHrJyPqC9xwNrpEWIMOSEFSVS1TRUFMRUQtMQsLCwsLCwsLCwsLC+Jsokpv0wzGdPyXSQafXTfP2Egs1LchwrYlvbXz"] {
      let data = Data(base64Encoded: sample)!
      try check(try frozen.openCloud(data, name: "batch") == Data("legacy sample".utf8))
    }
    let v3 = Data(base64Encoded: "SEFSVS1TRUFMRUQtMwEBAgAAAAAAAAABBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBARLsG+OTjp3FdIB1XPQqkI3YuVdq9YaLAInj6VsxtKU4AwMDAwMDAwMDAwMDLKdmRghkYDc8DMDjyJoqOdOpwGoDx26Ae1cNsohrdTE9pgzI662gKdcV78oHXgn7Q0NDQ0NDQ0NDQ0NDeZxcfGp9zSuDPqmlS1fbZtZ2VJtT2IYZUg=")!
    let opened = try frozen.envelope(false, v3, purpose: "backup", name: "archive-v1",
      library: Data(repeating: 4, count: 32), key: Data(repeating: 7, count: 32))
    try check(opened == Data("v3 sample".utf8))
    print("PASS frozen v1/v2 and CryptoKit-to-Rust v3 vectors")
    for kind in Kind.allCases {
      let key = try LibraryProtection.current(kind)!
      let other = try LibraryProtection.generate(kind)
      let owner = try LibraryProtection(kind, recovery: key.recovery)
      let clear = Data("portable archive 한글".utf8)
      let archive = try key.envelope(true, clear, purpose: "backup", name: "archive-v1")
      try check(try owner.envelope(false, archive, purpose: "backup", name: "archive-v1") == clear)
      try check((try? other.envelope(false, archive, purpose: "backup", name: "archive-v1")) == nil)
      let account = "account-A"
      let bootstrap = try owner.bootstrap()
      func open(
        _ data: Data, _ local: LibraryProtection, _ previous: SecuritySession? = nil,
        recovery: LibraryProtection? = nil
      ) throws -> SecuritySession {
        try SecuritySession.open(
          data, local: local, account: account, previous: previous?.pin,
          recovery: recovery, bootstrapKey: bootstrap)
      }
      let first = try SecuritySession.create(owner, account: account)
      let a = try open(first, owner)
      let b = try open(first, other)
      try check(a.canManage && !b.canManage)
      try check((try? b.change(owner: other, devices: [], rotate: true)) == nil)
      var broken = first
      broken[broken.count - 1] ^= 1
      try check((try? open(broken, owner)) == nil)
      try check(
        (try? SecuritySession.open(
          first, local: owner, account: "wrong", previous: nil,
          bootstrapKey: bootstrap)) == nil)
      let packet = Storage.Packet(name: "a", payload: clear)
      let old = Storage.Packet(
        name: "a", payload: try a.keys.crypt(true, packet: packet, session: a))
      try check(try b.keys.crypt(false, packet: old, session: b) == clear)
      try check((try? b.keys.crypt(false, packet: packet, session: b)) == nil)
      if #available(macOS 26, iOS 26, *) {
        let pub = try SecuritySession.device(other).publicKey.rawRepresentation
        let rotated = try a.change(owner: owner, devices: [pub], rotate: true)
        let second = try open(rotated, other, b)
        let admin = try open(rotated, owner, a)
        try check(try second.keys.crypt(false, packet: old, session: second) == clear)
        try check((try? open(first, other, second)) == nil)
        let concurrent = try a.change(owner: owner, devices: [pub], rotate: true)
        try check((try? open(concurrent, other, second)) == nil)
        let revoked = try admin.change(owner: owner, devices: [], rotate: true)
        try check((try? open(revoked, other, second)) == nil)
        let recovered = try open(revoked, other, second, recovery: owner)
        try check(recovered.canManage && recovered.manifest.policy.epoch == 3)
        let retired = try recovered.change(
          owner: owner, devices: [], rotate: false, phase: 1, retire: true)
        let final = try open(retired, owner, recovered)
        try check((try? final.keys.crypt(false, packet: old, session: final)) == nil)
        try check(final.keys.keys.count == 1)
      }
      print(
        "PASS", kind.rawValue,
        "backup, enrollment, tamper, rotation, rollback, revocation, recovery and retirement")
    }
  }
}
