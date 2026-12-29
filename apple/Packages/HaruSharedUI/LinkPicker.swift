import SwiftUI

extension Kind {
  var linkPlaceholder: String {
    switch self {
    case .notes: "Search notes or paste URL…"
    case .tasks: "Search tasks or paste URL…"
    case .journal: "Search entries or paste URL…"
    }
  }
}

extension Library {
  func linkTargets(excluding id: UUID? = nil) -> [LinkTarget] {
    var result: [LinkTarget] = []
    var seen = Set<String>()
    for item in items where !item.trashed && item.id != id {
      let url = kind.entityURL(item.id, canonical: true).absoluteString
      if seen.insert(url).inserted {
        result.append(
          LinkTarget(
            id: url,
            name: item.name,
            subtitle: kind.singular.capitalized,
            symbol: kind.symbol
          ))
      }
      if kind != .journal {
        for link in item.links where link.target.domain != .journal && link.target.domain != kind {
          let target = link.target
          let canonical = target.domain.entityURL(target.id, canonical: true).absoluteString
          if seen.insert(canonical).inserted {
            result.append(
              LinkTarget(
                id: canonical,
                name: target.domain.singular.capitalized + " " + target.id.uuidString.prefix(8),
                subtitle: target.domain.singular.capitalized,
                symbol: target.domain.symbol
              ))
          }
        }
      }
    }
    return result
  }
}

struct LinkPickerView: View {
  let targets: [LinkTarget]
  var placeholder: String = "Search or paste URL…"
  let onInsert: (_ target: String, _ label: String?) -> Void
  let onCancel: () -> Void

  @State private var query = ""
  @State private var selectedIndex = 0
  @FocusState private var focused: Bool

  private enum Choice: Identifiable {
    case url(String)
    case item(LinkTarget)

    var id: String {
      switch self {
      case .url(let address): return "url:" + address
      case .item(let target): return "item:" + target.id
      }
    }
  }

  private var trimmed: String {
    query.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var looksLikeURL: Bool {
    guard !trimmed.isEmpty,
      !trimmed.contains(where: { $0.isWhitespace || $0.isNewline })
    else { return false }
    let lower = trimmed.lowercased()
    return lower.hasPrefix("https://")
      || lower.hasPrefix("http://")
      || lower.hasPrefix("mailto:")
      || lower.hasPrefix("haru-notes://")
      || lower.hasPrefix("haru-tasks://")
      || lower.hasPrefix("haru-journal://")
      || lower.hasPrefix("haru-file:")
  }

  private var filteredTargets: [LinkTarget] {
    guard !trimmed.isEmpty else { return Array(targets.prefix(50)) }
    let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
    var prefixMatches: [LinkTarget] = []
    var otherMatches: [LinkTarget] = []
    for target in targets {
      let matchesAll = tokens.allSatisfy { token in
        target.name.localizedCaseInsensitiveContains(token)
          || target.subtitle.localizedCaseInsensitiveContains(token)
      }
      guard matchesAll else { continue }
      if target.name.localizedCaseInsensitiveHasPrefix(trimmed) {
        prefixMatches.append(target)
      } else {
        otherMatches.append(target)
      }
    }
    return Array((prefixMatches + otherMatches).prefix(50))
  }

  private var choices: [Choice] {
    var list: [Choice] = []
    if looksLikeURL { list.append(.url(trimmed)) }
    list.append(contentsOf: filteredTargets.map(Choice.item))
    return list
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: looksLikeURL ? "globe" : "magnifyingglass")
          .foregroundStyle(.secondary)
        TextField(placeholder, text: $query)
          .textFieldStyle(.plain)
          .focused($focused)
          #if os(iOS)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
          #endif
          .onSubmit { commit(selectedIndex) }
        if !query.isEmpty {
          Button {
            query = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.secondary)
          }
          .buttonStyle(.plain)
          .haruTooltip(String(localized: "Clear"))
          .accessibilityLabel("Clear")
        }
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 10)

      Divider()

      let currentChoices = choices
      if currentChoices.isEmpty {
        VStack(spacing: 6) {
          Text(trimmed.isEmpty ? "No linkable items yet." : "No matching items.")
            .font(.callout.weight(.medium))
          Text("Enter a full URL (https://…) to insert a web link.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 100)
        .padding(16)
      } else {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 2) {
              ForEach(currentChoices.indices, id: \.self) { index in
                let choice = currentChoices[index]
                let isSelected = index == selectedIndex
                Button {
                  commitChoice(choice)
                } label: {
                  row(for: choice, selected: isSelected)
                }
                .buttonStyle(.plain)
                .haruTooltip(String(localized: "Insert link"))
                .id(index)
              }
            }
            .padding(6)
          }
          .onChange(of: selectedIndex) {
            proxy.scrollTo(selectedIndex)
          }
        }
      }
    }
    #if os(macOS)
      .frame(width: 320, height: 280)
      .onKeyPress(.downArrow) {
        move(1)
        return .handled
      }
      .onKeyPress(.upArrow) {
        move(-1)
        return .handled
      }
      .onKeyPress(.escape) {
        onCancel()
        return .handled
      }
    #endif
    .onChange(of: query) { selectedIndex = 0 }
    .onAppear { focused = true }
  }

  @ViewBuilder
  private func row(for choice: Choice, selected: Bool) -> some View {
    HStack(spacing: 10) {
      switch choice {
      case .url(let address):
        Image(systemName: "link")
          .frame(width: 20)
          .foregroundStyle(.tint)
        VStack(alignment: .leading, spacing: 1) {
          Text("Insert URL").font(.callout.weight(.medium))
          Text(address).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
      case .item(let target):
        Image(systemName: target.symbol)
          .frame(width: 20)
          .foregroundStyle(.tint)
        Text(target.name)
          .font(.callout)
          .lineLimit(1)
        Spacer(minLength: 6)
        Text(target.subtitle)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 7)
    .contentShape(Rectangle())
    .background(.tint.opacity(selected ? 0.16 : 0), in: .rect(cornerRadius: 7))
  }

  private func move(_ delta: Int) {
    let count = choices.count
    guard count > 0 else { return }
    selectedIndex = (selectedIndex + delta + count) % count
  }

  private func commit(_ index: Int) {
    let current = choices
    if current.indices.contains(index) {
      commitChoice(current[index])
    } else if !trimmed.isEmpty {
      onInsert(trimmed, nil)
    }
  }

  private func commitChoice(_ choice: Choice) {
    switch choice {
    case .url(let address):
      onInsert(address, nil)
    case .item(let target):
      onInsert(target.id, target.name)
    }
  }
}

extension String {
  func localizedCaseInsensitiveHasPrefix(_ prefix: String) -> Bool {
    guard !prefix.isEmpty else { return true }
    return range(of: prefix, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
  }
}
