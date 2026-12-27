#if TASKS
  import SwiftUI
  extension TaskList {
    func handleKey(_ key: KeyPress) -> KeyPress.Result {
      guard key.modifiers.intersection([.command, .control, .option]).isEmpty, panel == nil else {
        return .ignored
      }
      let list = visible
      guard !list.isEmpty else { return .ignored }
      let index = list.firstIndex { $0.id == (selected ?? highlighted) }
      if key.key == .downArrow || key.key == .upArrow {
        let step = key.key == .downArrow ? 1 : -1
        let next = max(0, min(list.count - 1, (index ?? (step == 1 ? -1 : list.count)) + step))
        if key.modifiers.contains(.shift) {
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
        return .handled
      }
      if key.key == .escape {
        endSelection()
        selected = nil
        highlighted = nil
        return .handled
      }
      if key.characters == "?" {
        present(.shortcuts)
        return .handled
      }
      guard let index else { return .ignored }
      if key.key == .return {
        if key.modifiers.contains(.shift) {
          present(.child, [list[index]])
        } else {
          endSelection()
          selected = list[index].id
          highlighted = nil
        }
        return .handled
      }
      let keys: [String: TaskTool] = [
        "p": .priority, "d": .schedule, "s": .status, "t": .tag, "m": .move, " ": .preview,
      ]
      guard let tool = keys[key.characters.lowercased()] else { return .ignored }
      present(tool)
      return .handled
    }
  }
#endif
