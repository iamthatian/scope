#if TASKS
  #if os(macOS)
  import AppKit
  typealias TaskModifiers = NSEvent.ModifierFlags
  #else
  import UIKit
  typealias TaskModifiers = UIKeyModifierFlags
  private extension UIKeyModifierFlags { static var option: Self { .alternate } }
  #endif
  extension TaskList {
    private func activeKeyTargets(in list: [Todo], index: Int?) -> [Todo] {
      if selecting {
        let rows = selectedTasks()
        if !rows.isEmpty { return rows }
      }
      return index.map { [list[$0]] } ?? []
    }

    #if os(macOS)
    func handleKey(_ event: NSEvent) -> Bool {
      guard let character = event.charactersIgnoringModifiers?.first else { return false }
      let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
      return handleTaskKey(character, event.charactersIgnoringModifiers ?? "", flags)
    }
    #else
    func handleKey(_ key: UIKey) -> Bool {
      let characters = key.charactersIgnoringModifiers
      let input: Character
      switch key.keyCode {
      case .keyboardUpArrow: input = "\u{f700}"
      case .keyboardDownArrow: input = "\u{f701}"
      case .keyboardLeftArrow: input = "\u{f702}"
      case .keyboardRightArrow: input = "\u{f703}"
      case .keyboardEscape: input = "\u{1b}"
      case .keyboardDeleteOrBackspace: input = "\u{7f}"
      default:
        guard let first = characters.first else { return false }
        input = first
      }
      return handleTaskKey(input, characters, key.modifierFlags.intersection([.command, .control, .alternate, .shift]))
    }
    #endif
    func handleTaskKey(_ input: Character, _ characters: String,
      _ modifiers: TaskModifiers) -> Bool {
      guard panel == nil, editingRowID == nil, !composer.isPresented else { return false }
      let lower = characters.lowercased()
      if modifiers == .command && lower == "a" {
        pendingChord = nil
        selectAll(displayedRows)
        return true
      }
      let list = displayedRows
      guard !list.isEmpty else { return false }
      let index = list.firstIndex { $0.id == (selected ?? highlighted) }
      let targets = activeKeyTargets(in: list, index: index)

      if input == "\u{1b}" {
        if DragSessionCoordinator.shared.isDragging {
          DragSessionCoordinator.shared.cancelDrag()
          return true
        }
        if dismissCompletionToast() { return true }
        if pendingChord != nil {
          pendingChord = nil
          return true
        }
        if inlineSubtaskParentID != nil {
          inlineSubtaskParentID = nil
          return true
        }
        if selecting {
          endSelection()
          return true
        }
        selected = nil
        highlighted = nil
        return true
      }

      // Command / Option modified shortcuts on active task(s)
      if !targets.isEmpty {
        if modifiers == .command && input == "\u{7f}" {
          pendingChord = nil
          change(targets, "trash")
          return true
        }
        if modifiers == .command && input == "\u{d}" {
          pendingChord = nil
          if let first = targets.first {
            if layout == .list && selected == nil {
              beginInlineSubtask(for: first)
            } else {
              openSubtaskComposer(for: first)
            }
          }
          return true
        }
        if modifiers == [.command, .shift] && lower == "o" {
          pendingChord = nil
          if let first = targets.first { openSubtaskComposer(for: first) }
          return true
        }
        if modifiers == [.command, .shift] && lower == "p" {
          pendingChord = nil
          present(.parent, targets)
          return true
        }
        if modifiers == .command && characters == "]" {
          pendingChord = nil
          _ = indentTasks(targets)
          return true
        }
        if modifiers == .command && characters == "[" {
          pendingChord = nil
          _ = outdentTasks(targets)
          return true
        }
        if modifiers == .option && input == "\u{f703}" {
          pendingChord = nil
          if let first = targets.first { expandSubtree(of: first.id) }
          return true
        }
        if modifiers == .option && input == "\u{f702}" {
          pendingChord = nil
          if let first = targets.first { collapseSubtree(of: first.id) }
          return true
        }
        if modifiers == .option && input == "\u{f700}" {
          pendingChord = nil
          _ = moveTasksInSiblings(targets, direction: -1)
          return true
        }
        if modifiers == .option && input == "\u{f701}" {
          pendingChord = nil
          _ = moveTasksInSiblings(targets, direction: 1)
          return true
        }
        if modifiers == [.option, .shift] && input == "\u{f700}" {
          pendingChord = nil
          _ = moveTasksInSiblings(targets, direction: -1, toBoundary: true)
          return true
        }
        if modifiers == [.option, .shift] && input == "\u{f701}" {
          pendingChord = nil
          _ = moveTasksInSiblings(targets, direction: 1, toBoundary: true)
          return true
        }
        if modifiers == .option
          && (input == "f" || lower == "f" || characters == "ƒ")
        {
          pendingChord = nil
          togglePinned(targets)
          return true
        }
      }

      guard modifiers.intersection([.command, .control, .option]).isEmpty else {
        pendingChord = nil
        return false
      }

      // Two-key "M then ..." chord for Mark as relations
      if pendingChord == "m" {
        pendingChord = nil
        guard !targets.isEmpty else { return false }
        switch lower {
        case "r":
          present(.related, targets)
          return true
        case "b":
          present(.require, targets)
          return true
        case "x":
          if let first = targets.first { present(.blocks, [first]) }
          return true
        case "m":
          if let first = targets.first { present(.merge, [first]) }
          return true
        default:
          break
        }
      }

      if input == "\u{f703}" {
        guard let index else { return false }
        let row = list[index]
        if hasChildren(row.id) {
          if folded.contains(row.id) {
            setFold(row.id, collapsed: false)
          } else if index + 1 < list.count, list[index + 1].parentID == row.id.uuidString {
            selected = nil
            highlighted = list[index + 1].id
          }
        }
        return true
      }
      if input == "\u{f702}" {
        guard let index else { return false }
        let row = list[index]
        if hasChildren(row.id), !folded.contains(row.id) {
          setFold(row.id, collapsed: true)
        } else if let pid = row.parentID, let parentUUID = UUID(uuidString: pid),
          list.contains(where: { $0.id == parentUUID })
        {
          selected = nil
          highlighted = parentUUID
        }
        return true
      }
      if input == "\u{f701}" || input == "\u{f700}" {
        let step = input == "\u{f701}" ? 1 : -1
        let next = max(0, min(list.count - 1, (index ?? (step == 1 ? -1 : list.count)) + step))
        if modifiers.contains(.shift) {
          if !selecting {
            selecting = true
            selectRange(to: list[index ?? next].id, in: list)
          }
          selection.removeAll()
          selectRange(to: list[next].id, in: list)
        } else {
          endSelection()
        }
        selected = nil
        highlighted = list[next].id
        return true
      }
      if characters == "?" {
        present(.shortcuts)
        return true
      }
      guard let index else { return false }
      if input == "\u{d}" {
        if modifiers.contains(.shift) {
          openSubtaskComposer(for: list[index])
        } else {
          endSelection()
          selected = list[index].id
          highlighted = nil
        }
        return true
      }

      // Shift + letter shortcuts
      if modifiers == .shift {
        switch lower {
        case "p":
          present(.move, targets)
          return true
        case "h":
          present(.reminder, targets)
          return true
        case "s":
          toggleSubscribed(targets)
          return true
        case "r":
          if selected == nil {
            editingRowID = list[index].id
          } else {
            present(.rename, [list[index]])
          }
          return true
        default:
          return false
        }
      }

      // Plain letter shortcuts
      if lower == "m" {
        pendingChord = "m"
        return true
      }
      if input == " " && selecting {
        toggleSelection(list[index].id, in: list)
        return true
      }
      let keys: [String: TaskTool] = [
        "p": .priority, "d": .schedule, "s": .status, "l": .tag, "t": .tag, " ": .preview,
      ]
      guard let tool = keys[lower] else { return false }
      present(tool, targets)
      return true
    }
  }
#endif
