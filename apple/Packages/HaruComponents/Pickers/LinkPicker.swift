import Foundation
#if os(iOS)
  import UIKit
#endif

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

#if os(iOS)
@MainActor
final class LinkPickerView: UIViewController, UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate {
  private let targets: [LinkTarget]
  private let placeholderText: String
  private let onInsert: (_ target: String, _ label: String?) -> Void
  private let onCancel: () -> Void

  private enum Choice {
    case url(String)
    case item(LinkTarget)
  }

  private let searchIcon = UIImageView()
  private let searchField = UITextField()
  private let tableView = UITableView(frame: .zero, style: .plain)
  private let emptyStack = UIStackView()
  private let emptyTitle = UILabel()
  private let emptySubtitle = UILabel()
  private var choices: [Choice] = []

  init(
    targets: [LinkTarget],
    placeholder: String = "Search or paste URL…",
    onInsert: @escaping (_ target: String, _ label: String?) -> Void,
    onCancel: @escaping () -> Void
  ) {
    self.targets = targets
    self.placeholderText = placeholder
    self.onInsert = onInsert
    self.onCancel = onCancel
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  private var trimmed: String {
    (searchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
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

  private func recomputeChoices() {
    var list: [Choice] = []
    if looksLikeURL { list.append(.url(trimmed)) }
    let filtered: [LinkTarget]
    if trimmed.isEmpty {
      filtered = Array(targets.prefix(50))
    } else {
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
      filtered = Array((prefixMatches + otherMatches).prefix(50))
    }
    list.append(contentsOf: filtered.map(Choice.item))
    choices = list
    searchIcon.image = UIImage(systemName: looksLikeURL ? "globe" : "magnifyingglass")
    emptyTitle.text = trimmed.isEmpty
      ? String(localized: "No linkable items yet.")
      : String(localized: "No matching items.")
    emptyStack.isHidden = !choices.isEmpty
    tableView.isHidden = choices.isEmpty
    tableView.reloadData()
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = HaruColors.surfaceBase

    let searchRow = UIView()
    searchRow.translatesAutoresizingMaskIntoConstraints = false

    searchIcon.image = UIImage(systemName: "magnifyingglass")
    searchIcon.tintColor = HaruColors.textSecondary
    searchIcon.contentMode = .scaleAspectFit
    searchIcon.translatesAutoresizingMaskIntoConstraints = false

    searchField.placeholder = placeholderText
    searchField.font = .preferredFont(forTextStyle: .body)
    searchField.textColor = HaruColors.textPrimary
    searchField.autocapitalizationType = .none
    searchField.autocorrectionType = .no
    searchField.returnKeyType = .done
    searchField.clearButtonMode = .whileEditing
    searchField.delegate = self
    searchField.addTarget(self, action: #selector(queryChanged), for: .editingChanged)
    searchField.translatesAutoresizingMaskIntoConstraints = false

    searchRow.addSubview(searchIcon)
    searchRow.addSubview(searchField)

    let divider = UIView()
    divider.backgroundColor = HaruColors.divider
    divider.translatesAutoresizingMaskIntoConstraints = false

    tableView.backgroundColor = .clear
    tableView.separatorStyle = .none
    tableView.keyboardDismissMode = .onDrag
    tableView.dataSource = self
    tableView.delegate = self
    tableView.register(LinkChoiceCell.self, forCellReuseIdentifier: LinkChoiceCell.reuseID)
    tableView.translatesAutoresizingMaskIntoConstraints = false

    emptyStack.axis = .vertical
    emptyStack.alignment = .center
    emptyStack.spacing = 6
    emptyStack.translatesAutoresizingMaskIntoConstraints = false

    emptyTitle.font = .preferredFont(forTextStyle: .callout)
    emptyTitle.textColor = HaruColors.textPrimary
    emptySubtitle.text = String(localized: "Enter a full URL (https://…) to insert a web link.")
    emptySubtitle.font = .preferredFont(forTextStyle: .caption1)
    emptySubtitle.textColor = HaruColors.textSecondary
    emptySubtitle.textAlignment = .center
    emptySubtitle.numberOfLines = 0
    emptyStack.addArrangedSubview(emptyTitle)
    emptyStack.addArrangedSubview(emptySubtitle)

    view.addSubview(searchRow)
    view.addSubview(divider)
    view.addSubview(tableView)
    view.addSubview(emptyStack)

    NSLayoutConstraint.activate([
      searchRow.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      searchRow.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      searchRow.trailingAnchor.constraint(equalTo: view.trailingAnchor),

      searchIcon.leadingAnchor.constraint(equalTo: searchRow.leadingAnchor, constant: 12),
      searchIcon.centerYAnchor.constraint(equalTo: searchRow.centerYAnchor),
      searchIcon.widthAnchor.constraint(equalToConstant: 20),
      searchIcon.heightAnchor.constraint(equalToConstant: 20),

      searchField.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 8),
      searchField.trailingAnchor.constraint(equalTo: searchRow.trailingAnchor, constant: -12),
      searchField.topAnchor.constraint(equalTo: searchRow.topAnchor, constant: 10),
      searchField.bottomAnchor.constraint(equalTo: searchRow.bottomAnchor, constant: -10),
      searchField.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),

      divider.topAnchor.constraint(equalTo: searchRow.bottomAnchor),
      divider.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      divider.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      divider.heightAnchor.constraint(equalToConstant: 1.0 / max(1, traitCollection.displayScale)),

      tableView.topAnchor.constraint(equalTo: divider.bottomAnchor),
      tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

      emptyStack.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 32),
      emptyStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
      emptyStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
    ])

    recomputeChoices()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    searchField.becomeFirstResponder()
  }

  @objc private func queryChanged() {
    recomputeChoices()
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    commit(0)
    return true
  }

  private func commit(_ index: Int) {
    if choices.indices.contains(index) {
      commitChoice(choices[index])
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

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    choices.count
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: LinkChoiceCell.reuseID, for: indexPath) as! LinkChoiceCell
    let choice = choices[indexPath.row]
    let highlighted = indexPath.row == 0
    switch choice {
    case .url(let address):
      cell.configure(symbol: "link", title: String(localized: "Insert URL"), subtitle: address, trailingSubtitle: false, highlighted: highlighted)
    case .item(let target):
      cell.configure(symbol: target.symbol, title: target.name, subtitle: target.subtitle, trailingSubtitle: true, highlighted: highlighted)
    }
    return cell
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    commit(indexPath.row)
  }
}

private final class LinkChoiceCell: UITableViewCell {
  static let reuseID = "LinkChoiceCell"
  private let card = UIView()
  private let iconView = UIImageView()
  private let titleLabel = UILabel()
  private let subtitleLabel = UILabel()
  private let textStack = UIStackView()
  private let rowStack = UIStackView()

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    backgroundColor = .clear
    selectionStyle = .none

    card.layer.cornerRadius = 7
    card.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(card)

    iconView.contentMode = .scaleAspectFit
    iconView.tintColor = HaruColors.accent
    iconView.setContentHuggingPriority(.required, for: .horizontal)
    iconView.widthAnchor.constraint(equalToConstant: 20).isActive = true

    titleLabel.font = .preferredFont(forTextStyle: .callout)
    titleLabel.textColor = HaruColors.textPrimary
    titleLabel.lineBreakMode = .byTruncatingTail

    subtitleLabel.font = .preferredFont(forTextStyle: .caption1)
    subtitleLabel.textColor = HaruColors.textSecondary
    subtitleLabel.lineBreakMode = .byTruncatingTail

    textStack.axis = .vertical
    textStack.spacing = 1
    textStack.addArrangedSubview(titleLabel)
    textStack.addArrangedSubview(subtitleLabel)

    rowStack.axis = .horizontal
    rowStack.alignment = .center
    rowStack.spacing = 10
    rowStack.translatesAutoresizingMaskIntoConstraints = false
    rowStack.addArrangedSubview(iconView)
    rowStack.addArrangedSubview(textStack)
    card.addSubview(rowStack)

    NSLayoutConstraint.activate([
      card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
      card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2),
      card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 6),
      card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -6),

      rowStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 7),
      rowStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -7),
      rowStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
      rowStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
    ])
  }

  required init?(coder: NSCoder) { nil }

  func configure(symbol: String, title: String, subtitle: String, trailingSubtitle: Bool, highlighted: Bool) {
    iconView.image = UIImage(systemName: symbol)
    titleLabel.text = title
    subtitleLabel.text = subtitle
    textStack.axis = trailingSubtitle ? .horizontal : .vertical
    textStack.spacing = trailingSubtitle ? 6 : 1
    subtitleLabel.setContentHuggingPriority(trailingSubtitle ? .required : .defaultLow, for: .horizontal)
    card.backgroundColor = highlighted ? HaruColors.accent.withAlphaComponent(0.16) : .clear
    accessibilityLabel = title
  }
}
#endif

extension String {
  func localizedCaseInsensitiveHasPrefix(_ prefix: String) -> Bool {
    guard !prefix.isEmpty else { return true }
    return range(of: prefix, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
  }
}
