import Foundation

// Run once per language in a real bundle so Foundation chooses the plural rules.
let counts = [0, 1, 2, 3, 5, 11, 21, 100]
let results = [
  [Bundle.main.preferredLocalizations.first!, String(localized: "Today")],
  counts.map { String(localized: "\($0) tasks") },
  counts.map { String(localized: "\($0) notes") },
  counts.map { String(localized: "\($0) entries") },
]
FileHandle.standardOutput.write(try JSONEncoder().encode(results))
