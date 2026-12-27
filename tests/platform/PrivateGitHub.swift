// No response bodies or credentials are persisted.
import Foundation

@main enum PrivateGitHub {
  static func main() async {
    do { try await run() } catch {
      let ns = error as NSError
      print("FAIL private repository test", ns.domain, ns.code)
      exit(1)
    }
  }

  static func run() async throws {
    let args = CommandLine.arguments
    guard args.count == 5,
      let issue = GitHubReference("https://github.com/\(args[1])/issues/\(args[2])"),
      let pull = GitHubReference("https://github.com/\(args[1])/pull/\(args[3])"),
      issue.repository == pull.repository else { exit(2) }

    let direct = args[4] == "direct"
    let token = direct ? readLine() : nil
    if direct && token?.isEmpty != false { exit(2) }
    for item in [issue, pull] {
      let result: GitHubReference.Result
      if direct {
        do {
          _ = try await item.check()
          print("FAIL expected private item")
          exit(1)
        } catch let error as GitHubAccess.Failure {
          guard error.localizedDescription.contains("unavailable") else { throw error }
        }
        result = try await item.check(token: token)
      } else {
        // Exercise endpoint construction and decoding using gh's authenticated transport.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["gh", "api", "--hostname", "github.com", item.endpoint.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { exit(1) }
        result = try JSONDecoder().decode(GitHubReference.Result.self, from: data)
      }
      guard !result.title.isEmpty, ["open", "closed"].contains(result.state),
        item.pull == (result.merged != nil) else { exit(1) }
      print("PASS", args[4], "private", item.pull ? "pull" : "issue", result.state, "resolved", result.resolved)
    }
    guard direct else { return }
    do {
      _ = try await issue.check(token: "haru-invalid-test")
      exit(1)
    } catch let error as GitHubAccess.Failure {
      guard error.localizedDescription.contains("invalid or expired") else { throw error }
    }
    print("PASS rejected invalid credential")
  }
}
