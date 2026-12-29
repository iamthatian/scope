import SwiftUI

extension View {
  /// Run the confirmed action after dismissal so it can safely present another sheet or file panel.
  func haruConfirmation(
    _ title: LocalizedStringResource, isPresented: Binding<Bool>,
    message: LocalizedStringResource, confirm: LocalizedStringResource,
    destructive: Bool = false, action: @escaping @MainActor () -> Void
  ) -> some View {
    modifier(
      HaruConfirmation(
        title: title, isPresented: isPresented, message: message,
        confirm: confirm, destructive: destructive, action: action))
  }
}

private struct HaruConfirmation: ViewModifier {
  let title: LocalizedStringResource
  @Binding var isPresented: Bool
  let message: LocalizedStringResource
  let confirm: LocalizedStringResource
  let destructive: Bool
  let action: @MainActor () -> Void
  @SwiftUI.State private var pending: (@MainActor () -> Void)?

  func body(content: Content) -> some View {
    content.sheet(
      isPresented: $isPresented,
      onDismiss: {
        let run = pending
        pending = nil
        run?()
      }
    ) {
      #if os(macOS)
        prompt.frame(width: 420).fixedSize(horizontal: false, vertical: true)
      #else
        ScrollView { prompt }.background(Paper()).presentationDetents([.medium, .large])
      #endif
    }
  }

  private var prompt: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(title).font(HaruTypography.inlineTitle).accessibilityAddTraits(.isHeader)
      Text(message).font(HaruTypography.input).foregroundStyle(HaruColors.textSecondary)
      ViewThatFits(in: .horizontal) {
        HStack {
          Spacer(minLength: 0)
          buttons
        }
        VStack(alignment: .trailing) { buttons }.frame(maxWidth: .infinity, alignment: .trailing)
      }
    }
    .padding(24)
    .background(Paper())
    .haruTooltipHost()
  }

  @ViewBuilder private var buttons: some View {
    HaruButton("Cancel", role: .cancel) { isPresented = false }
      .buttonStyle(.haru(.secondary, scale: .compact))
      .keyboardShortcut(.cancelAction)
    HaruButton(confirm, role: destructive ? .destructive : nil) {
      pending = action
      isPresented = false
    }
    .buttonStyle(.haru(destructive ? .destructive : .primary, scale: .compact))
    .disabled(pending != nil)
  }
}
