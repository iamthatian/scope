import SwiftUI

struct SettingsPage<Content: View>: View {
  let title: String
  @ViewBuilder var content: () -> Content

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: HaruMetrics.Settings.pageSectionSpacing) {
        #if os(macOS)
          Text(title)
            .font(.system(size: 23, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
        #endif
        content()
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      #if os(macOS)
        .padding(.horizontal, 36)
        .padding(.vertical, 36)
      #else
        .padding(20)
      #endif
    }
    .background(Paper())
    .font(HaruTypography.input)
    .buttonStyle(.haru(.secondary, scale: .compact))
    #if os(iOS)
      .navigationTitle(title)
    #endif
  }
}

struct SettingsSection<Content: View>: View {
  let title: LocalizedStringKey
  @ViewBuilder var content: () -> Content

  var body: some View {
    VStack(alignment: .leading, spacing: HaruMetrics.Settings.sectionContentSpacing) {
      Text(title).font(HaruTypography.controlMedium.weight(.semibold)).accessibilityAddTraits(
        .isHeader)
      HaruDivider()
      content()
    }
  }
}

struct SettingsRow<Control: View>: View {
  let title: LocalizedStringKey
  @ViewBuilder var control: () -> Control

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: HaruMetrics.Settings.controlGap) {
        Text(title).fixedSize()
        Spacer(minLength: 0)
        control().fixedSize()
      }
      VStack(alignment: .leading, spacing: 8) {
        Text(title)
        control()
      }.padding(.vertical, 6)
    }
    .frame(maxWidth: .infinity, minHeight: HaruMetrics.Settings.rowHeight, alignment: .leading)
  }
}

struct SettingsSheet<Content: View>: View {
  let title: String
  @ViewBuilder var content: () -> Content
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      SettingsPage(title: title) {
        VStack(alignment: .leading, spacing: 14) {
          content()
        }
      }
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          HaruButton("Done") { dismiss() }.buttonStyle(.haru(.primary, scale: .compact))
            .keyboardShortcut(.cancelAction)
        }
      }
    }
    .haruTooltipHost()
    #if os(macOS)
      .frame(width: 500, height: 440)
    #endif
  }
}
