import SwiftUI

extension Kind {
  var stamp: Color { HaruColors.domainStamp(for: self) }

  var tint: Color { HaruColors.domainAccent(for: self) }

  #if os(macOS)
    var editorColor: NSColor { HaruColors.domainEditorColor(for: self) }
  #else
    var editorColor: UIColor { HaruColors.domainEditorColor(for: self) }
  #endif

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

struct Paper: View, ShapeStyle {
  var sidebar = false
  private var color: Color { sidebar ? HaruColors.surfaceSidebar : HaruColors.surfaceBase }
  var body: some View { color }
  func resolve(in environment: EnvironmentValues) -> Color { color }
}

enum HaruSemantic {
  static var active: Color { HaruColors.statusActive }
  static var waiting: Color { HaruColors.statusWaiting }
  static var done: Color { HaruColors.statusDone }
  static var overdue: Color { HaruColors.statusOverdue }
  static var neutral: Color { HaruColors.statusNeutral }
  static var divider: Color { HaruColors.divider }
}

struct HaruSignature: View {
  @Environment(\.locale) private var locale
  let kind: Kind
  var body: some View {
    Label {
      Text(locale.language.languageCode == "ko" ? kind.koreanName : kind.rawValue)
        .font(.title2.bold())
    } icon: {
      Image(systemName: kind.symbol).font(.title2.weight(.medium)).foregroundStyle(kind.tint)
    }.accessibilityAddTraits(.isHeader)
  }
}

struct SectionCaption: View {
  let name: String
  var body: some View {
    Text(name).font(.caption.weight(.semibold))
      .foregroundStyle(.secondary).textCase(.uppercase)
      .padding(.leading, 9).padding(.top, 14).padding(.bottom, 2)
      .accessibilityAddTraits(.isHeader)
  }
}

/// Subtle pill styling for macOS toolbar buttons and menus so they feel intentional and tactile.
struct HaruToolPill: ViewModifier {
  var active = false
  var tint: Color = .accentColor
  @SwiftUI.State private var hovering = false

  func body(content: Content) -> some View {
    content
      .padding(.horizontal, 9)
      .padding(.vertical, 5)
      .background(
        active
          ? tint.opacity(0.14)
          : HaruColors.primaryTone(opacity: hovering ? 0.07 : 0),
        in: .rect(cornerRadius: 7)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 7)
          .stroke(
            active ? tint.opacity(0.18) : Color.clear,
            lineWidth: 0.75)
      )
      .contentShape(RoundedRectangle(cornerRadius: 7))
      #if os(macOS)
        .onHover { hovering = $0 }
      #endif
  }
}

extension View {
  func haruToolPill(active: Bool = false, tint: Color = .accentColor) -> some View {
    modifier(HaruToolPill(active: active, tint: tint))
  }
}

#if os(macOS)
  struct SidebarRow: ViewModifier {
    private typealias HoverState<Value> = SwiftUI.State<Value>
    @HoverState private var hovering = false
    let selected: Bool
    let kind: Kind
    var hoverID: AnyHashable? = nil
    var onHoverChanged: ((Bool) -> Void)? = nil
    func body(content: Content) -> some View {
      content
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
          selected ? HaruColors.surfaceSelected : HaruColors.primaryTone(opacity: hovering ? 0.06 : 0),
          in: .rect(cornerRadius: 8)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .haruHover(id: hoverID) { inside in
          hovering = inside
          onHoverChanged?(inside)
        }
    }
  }
#endif
