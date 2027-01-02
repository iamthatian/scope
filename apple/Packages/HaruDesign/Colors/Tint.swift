extension Kind {
  var stamp: HaruColors.Native { HaruColors.domainStamp(for: self) }

  var tint: HaruColors.Native { HaruColors.domainAccent(for: self) }

  var editorColor: HaruColors.Native { HaruColors.domainEditorColor(for: self) }

  var symbol: String {
    switch self {
    case .tasks: "checkmark.circle"
    case .notes: "note.text"
    case .journal: "book.closed"
    }
  }

  var koreanName: String {
    switch self {
    case .tasks: "할 일"
    case .notes: "노트"
    case .journal: "저널"
    }
  }
}

enum HaruSemantic {
  static var active: HaruColors.Native { HaruColors.statusActive }
  static var waiting: HaruColors.Native { HaruColors.statusWaiting }
  static var done: HaruColors.Native { HaruColors.statusDone }
  static var overdue: HaruColors.Native { HaruColors.statusOverdue }
  static var neutral: HaruColors.Native { HaruColors.statusNeutral }
  static var divider: HaruColors.Native { HaruColors.divider }
}
