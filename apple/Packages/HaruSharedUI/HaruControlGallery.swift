#if DEBUG
  import SwiftUI

  /// Development-only Control Gallery for evaluating Haru's shared input and control system
  /// across domain themes, scales, and interactive states outside feature screens.
  struct HaruControlGallery: View {
    @SwiftUI.State private var domain: Kind = .tasks
    @SwiftUI.State private var scale: HaruControlScale = .regular
    @SwiftUI.State private var toggleOn = true
    @SwiftUI.State private var pending = false
    @SwiftUI.State private var sampleInline = "Haru Unified Input System"
    @SwiftUI.State private var sampleSubtle = "Quick capture draft"
    @SwiftUI.State private var sampleForm = "ian@haru.app"
    @SwiftUI.State private var samplePassword = ""
    @SwiftUI.State private var sampleSearch = ""
    @SwiftUI.State private var sampleDescription = "Short project summary that grows naturally."
    @SwiftUI.State private var selectedStatus = "active"
    @SwiftUI.State private var selectedLabels: Set<String> = ["design", "personal"]
    @SwiftUI.State private var selectedMood: Set<String> = ["good"]
    @SwiftUI.State private var selectedProject: String? = "haru-ui"
    @SwiftUI.State private var checklistDone = true
    @SwiftUI.State private var automatic = true
    @SwiftUI.State private var viewMode = "list"
    @SwiftUI.State private var estimateCount: Double = 30
    @SwiftUI.State private var fontSize: Double = 16
    @SwiftUI.State private var targetDate: Date? = Date()
    @SwiftUI.State private var durationMinutes: Int? = 45
    @SwiftUI.State private var projectColor: String? = "green"
    @SwiftUI.State private var projectIcon: String? = "sparkles"

    var body: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 24) {
          headerSection
          Divider().overlay(HaruColors.borderSubtle)
          colorsSection
          Divider().overlay(HaruColors.borderSubtle)
          buttonsSection
          Divider().overlay(HaruColors.borderSubtle)
          textAndSearchSection
          Divider().overlay(HaruColors.borderSubtle)
          selectorsSection
          Divider().overlay(HaruColors.borderSubtle)
          specializedSection
          Divider().overlay(HaruColors.borderSubtle)
          inputChromeSection
          Divider().overlay(HaruColors.borderSubtle)
          tooltipsSection
          Divider().overlay(HaruColors.borderSubtle)
          propertyRowSection
        }
        .padding(20)
        .frame(maxWidth: 760, alignment: .leading)
      }
      .background(HaruColors.surfaceBase)
      .haruDomainTheme(domain)
      .haruPresentationScope()
      .haruTooltipHost()
    }

    private var headerSection: some View {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          VStack(alignment: .leading, spacing: 2) {
            Text("Haru Control Gallery")
              .font(.title2.weight(.semibold))
              .foregroundStyle(HaruColors.textPrimary)
            Text("Shared macOS & iOS input primitives, tokens, and interaction states.")
              .font(HaruTypography.supporting)
              .foregroundStyle(HaruColors.textSecondary)
          }
          Spacer()
        }

        HStack(spacing: 12) {
          HaruSegmentedTabs(
            items: [
              .init(Kind.tasks, title: "Tasks", icon: Kind.tasks.symbol),
              .init(Kind.notes, title: "Notes", icon: Kind.notes.symbol),
              .init(Kind.journal, title: "Journal", icon: Kind.journal.symbol),
            ],
            selection: $domain,
            tint: domain.tint
          )

          HaruSegmentedTabs(
            items: HaruControlScale.allCases.map { .init($0, title: $0.rawValue.capitalized) },
            selection: $scale,
            tint: domain.tint
          )
        }
      }
    }

    private var colorsSection: some View {
      VStack(alignment: .leading, spacing: 10) {
        Text("SEMANTIC COLORS")
          .font(HaruTypography.sectionCaption)
          .foregroundStyle(HaruColors.textSecondary)

        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
          swatch("surfaceInput", HaruColors.surfaceInput)
          swatch("surfaceHover", HaruColors.surfaceHover)
          swatch("surfacePressed", HaruColors.surfacePressed)
          swatch("surfaceSelected", HaruColors.surfaceSelected)
          swatch("surfacePopover", HaruColors.surfacePopover)
          swatch("borderSubtle", HaruColors.borderSubtle)
          swatch("accent", domain.tint)
          swatch("destructive", HaruColors.destructive)
          swatch("warning", HaruColors.validationWarning)
        }
      }
    }

    private func swatch(_ name: String, _ color: Color) -> some View {
      HStack(spacing: 8) {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
          .fill(color)
          .frame(width: 22, height: 22)
          .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
              .strokeBorder(HaruColors.borderSubtle, lineWidth: 0.75)
          )
        Text(name)
          .font(HaruTypography.supporting)
          .foregroundStyle(HaruColors.textPrimary)
          .lineLimit(1)
        Spacer(minLength: 0)
      }
      .padding(6)
      .background(HaruColors.surfacePopover, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 7, style: .continuous)
          .strokeBorder(HaruColors.borderSubtle, lineWidth: 0.75)
      )
    }

    private var buttonsSection: some View {
      VStack(alignment: .leading, spacing: 12) {
        Text("BUTTON ROLES")
          .font(HaruTypography.sectionCaption)
          .foregroundStyle(HaruColors.textSecondary)

        HStack(spacing: 8) {
          HaruButton("Primary") {}
            .buttonStyle(.haru(.primary, scale: scale, isPending: pending))
          HaruButton("Secondary") {}
            .buttonStyle(.haru(.secondary, scale: scale))
          HaruButton("Ghost") {}
            .buttonStyle(.haru(.ghost, scale: scale))
          HaruButton("Delete", role: .destructive) {}
            .buttonStyle(.haru(.destructive, scale: scale))
          HaruIconButton(systemImage: "slider.horizontal.3", label: "Filter", scale: scale) {}
          HaruToggleButton(title: "Bold", systemImage: "bold", isOn: $toggleOn, scale: scale)
        }

        HStack(spacing: 8) {
          HaruButton("Disabled Primary") {}
            .buttonStyle(.haru(.primary, scale: scale))
            .disabled(true)
          HaruButton("Disabled Secondary") {}
            .buttonStyle(.haru(.secondary, scale: scale))
            .disabled(true)
          HaruToggleButton(title: "Simulate Pending", systemImage: "arrow.triangle.2.circlepath", isOn: $pending, scale: .compact)
        }
      }
    }

    private var textAndSearchSection: some View {
      VStack(alignment: .leading, spacing: 12) {
        Text("TEXT & SEARCH INPUTS")
          .font(HaruTypography.sectionCaption)
          .foregroundStyle(HaruColors.textSecondary)

        HaruInlineEditor(
          label: "Project title",
          value: sampleInline,
          validate: { $0.isEmpty ? .error("Title cannot be empty.") : .valid }
        ) { sampleInline = $0 }

        HaruSearchField(text: $sampleSearch, placeholder: "Search tasks, notes, or commands…", shortcutHint: "⌘K", scale: scale)

        HaruTextField(
          title: "Email",
          text: $sampleForm,
          placeholder: "name@example.com",
          variant: .form,
          scale: scale,
          leadingIcon: "envelope",
          showClearButton: true
        )

        HaruExpandingTextField(
          title: "Description",
          text: $sampleDescription,
          placeholder: "Add details…"
        )

        HaruSecureField(
          title: "Passphrase",
          text: $samplePassword,
          placeholder: "Enter encryption passphrase",
          allowReveal: true
        )
      }
    }

    private var selectorsSection: some View {
      let statusOptions: [HaruSelectionOption<String>] = [
        .init(id: "planned", title: "Planned", systemImage: "circle.dotted", color: HaruColors.statusNeutral),
        .init(id: "active", title: "Active", systemImage: "circle.lefthalf.filled", color: domain.tint),
        .init(id: "paused", title: "Paused", systemImage: "pause.circle", color: HaruColors.statusWaiting),
        .init(id: "done", title: "Completed", systemImage: "checkmark.circle.fill", color: HaruColors.statusDone),
        .init(id: "archived", title: "Archived", systemImage: "archivebox", isEnabled: false, disabledReason: "Project has open tasks"),
      ]
      let labelOptions: [HaruSelectionOption<String>] = [
        .init(id: "design", title: "Design", color: HaruColors.namedColor("purple") ?? .secondary),
        .init(id: "personal", title: "Personal", color: HaruColors.namedColor("teal") ?? .secondary),
        .init(id: "dev", title: "Development", color: HaruColors.namedColor("blue") ?? .secondary),
        .init(id: "house", title: "Housekeeping", color: HaruColors.namedColor("orange") ?? .secondary),
      ]
      let moodOptions: [HaruSelectionOption<String>] = [
        .init(id: "low", title: "Low", systemImage: "cloud.rain"),
        .init(id: "neutral", title: "Neutral", systemImage: "cloud"),
        .init(id: "good", title: "Good", systemImage: "sun.max"),
        .init(id: "great", title: "Great", systemImage: "sparkles"),
      ]

      return VStack(alignment: .leading, spacing: 8) {
        Text("SELECTORS & OPTION GRIDS")
          .font(HaruTypography.sectionCaption)
          .foregroundStyle(HaruColors.textSecondary)

        VStack(alignment: .leading, spacing: 4) {
          HaruPropertyRow(label: "Status") {
            HaruSelect(
              label: "Status",
              selection: selectedStatus,
              options: statusOptions,
              popoverID: "gallery-status"
            ) { selectedStatus = $0 }
          }

          HaruPropertyRow(label: "Labels") {
            HaruMultiSelect(
              label: "Labels",
              selectedIDs: selectedLabels,
              options: labelOptions,
              popoverID: "gallery-labels",
              onToggle: { id in
                if selectedLabels.contains(id) {
                  selectedLabels.remove(id)
                } else {
                  selectedLabels.insert(id)
                }
              },
              onClear: { selectedLabels.removeAll() }
            )
          }

          HaruPropertyRow(label: "Mood") {
            HaruOptionGrid(
              label: "Mood",
              selectedIDs: selectedMood,
              options: moodOptions,
              columns: 2,
              popoverID: "gallery-mood",
              onSelect: { selectedMood = [$0] },
              onClear: { selectedMood.removeAll() }
            )
          }
        }
        .padding(10)
        .background(HaruColors.surfaceSidebar, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(HaruColors.borderSubtle, lineWidth: 0.75)
        )
      }
    }

    private var specializedSection: some View {
      let projects: [HaruSelectionOption<String>] = [
        .init(id: "haru-ui", title: "Haru UI System", subtitle: "Shared macOS & iOS", systemImage: "sparkles", color: domain.tint),
        .init(id: "sync", title: "CloudKit Sync", subtitle: "Replication", systemImage: "icloud", color: HaruColors.namedColor("blue") ?? .secondary),
        .init(id: "journal", title: "Winter Journal", subtitle: "Personal", systemImage: "book.closed", color: HaruColors.namedColor("orange") ?? .secondary),
      ]

      return VStack(alignment: .leading, spacing: 12) {
        Text("SPECIALIZED INPUTS")
          .font(HaruTypography.sectionCaption)
          .foregroundStyle(HaruColors.textSecondary)

        HaruSwitch(title: "Automatic updates", isOn: $automatic, scale: scale)
          .disabled(pending)

        HStack(spacing: 16) {
          Toggle("Checklist item", isOn: $checklistDone)
            .toggleStyle(.haruCheckbox)

          HaruSegmentedControl(
            segments: [
              .init("list", title: "List", systemImage: "list.bullet"),
              .init("board", title: "Board", systemImage: "rectangle.split.3x1"),
              .init("overview", title: "Overview", systemImage: "doc.text"),
            ],
            selection: $viewMode
          )
        }

        VStack(alignment: .leading, spacing: 4) {
          HaruPropertyRow(label: "Project") {
            HaruReferencePicker(
              label: "Project",
              selection: selectedProject,
              options: projects,
              recentIDs: ["haru-ui"],
              popoverID: "gallery-project",
              onClear: { selectedProject = nil },
              onSelect: { selectedProject = $0 }
            )
          }

          HaruPropertyRow(label: "Target date") {
            HaruDatePicker(
              label: "Target date",
              date: targetDate,
              popoverID: "gallery-date",
              onClear: { targetDate = nil },
              onSelect: { targetDate = $0 }
            )
          }

          HaruPropertyRow(label: "Estimate") {
            HaruDurationField(
              label: "Estimate",
              minutes: durationMinutes,
              popoverID: "gallery-duration",
              onClear: { durationMinutes = nil },
              onCommit: { durationMinutes = $0 }
            )
          }

          HaruPropertyRow(label: "Color") {
            HaruColorPicker(
              label: "Color",
              selectedID: projectColor,
              allowCustomColor: true,
              popoverID: "gallery-color",
              onClear: { projectColor = nil },
              onSelect: { projectColor = $0 }
            )
          }

          HaruPropertyRow(label: "Icon") {
            HaruIconPicker(
              label: "Icon",
              selectedID: projectIcon,
              recentIDs: ["sparkles", "folder"],
              popoverID: "gallery-icon",
              onRemove: { projectIcon = nil },
              onSelect: { projectIcon = $0 }
            )
          }

          HaruPropertyRow(label: "Lead days") {
            HaruNumberField(
              title: "Lead days",
              value: estimateCount,
              range: 0...90,
              unit: "days",
              showSteppers: true
            ) { estimateCount = $0 }
              .frame(maxWidth: 180)
          }
        }
        .padding(10)
        .background(HaruColors.surfaceSidebar, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(HaruColors.borderSubtle, lineWidth: 0.75)
        )

        HaruSlider(
          title: "Editor font size",
          value: fontSize,
          in: 12...24,
          step: 1,
          unit: "pt",
          defaultValue: 16
        ) { fontSize = $0 }
      }
    }

    private var inputChromeSection: some View {
      VStack(alignment: .leading, spacing: 12) {
        Text("INPUT PROMINENCE & VALIDATION STATES")
          .font(HaruTypography.sectionCaption)
          .foregroundStyle(HaruColors.textSecondary)

        VStack(alignment: .leading, spacing: 10) {
          TextField("Inline title", text: $sampleInline)
            .textFieldStyle(.plain)
            .font(scale.font)
            .haruInputChrome(variant: .inline, scale: scale)

          TextField("Subtle input", text: $sampleSubtle)
            .textFieldStyle(.plain)
            .font(scale.font)
            .haruInputChrome(variant: .subtle, scale: scale)

          TextField("Form field", text: $sampleForm)
            .textFieldStyle(.plain)
            .font(scale.font)
            .haruInputChrome(variant: .form, scale: scale)

          VStack(alignment: .leading, spacing: 4) {
            Text("Focused state preview")
              .font(scale.font)
              .foregroundStyle(HaruColors.textPrimary)
              .frame(maxWidth: .infinity, alignment: .leading)
              .haruInputChrome(variant: .form, scale: scale, isFocused: true)
          }

          VStack(alignment: .leading, spacing: 4) {
            Text("Invalid value")
              .font(scale.font)
              .foregroundStyle(HaruColors.textPrimary)
              .frame(maxWidth: .infinity, alignment: .leading)
              .haruInputChrome(
                variant: .form, scale: scale, validation: .error("Title cannot be empty.")
              )
            HaruFieldMessage(validation: .error("Title cannot be empty."))
          }

          VStack(alignment: .leading, spacing: 4) {
            Text("Ambiguous date")
              .font(scale.font)
              .foregroundStyle(HaruColors.textPrimary)
              .frame(maxWidth: .infinity, alignment: .leading)
              .haruInputChrome(
                variant: .subtle, scale: scale, validation: .warning("Interpreted as Dec 31, 2026.")
              )
            HaruFieldMessage(validation: .warning("Interpreted as Dec 31, 2026."))
          }
        }
      }
    }

    private var tooltipsSection: some View {
      VStack(alignment: .leading, spacing: 10) {
        Text("TOOLTIPS & SHORTCUTS")
          .font(HaruTypography.sectionCaption)
          .foregroundStyle(HaruColors.textSecondary)

        HStack(spacing: 8) {
          HaruIconButton(
            systemImage: "plus",
            label: "New task",
            command: .newTask,
            tooltipPlacement: .top,
            tooltipGroup: "gallery-tooltips",
            action: {}
          )
          HaruIconButton(
            systemImage: "sidebar.left",
            label: "Toggle sidebar",
            command: .toggleSidebar,
            tooltipPlacement: .top,
            tooltipGroup: "gallery-tooltips",
            action: {}
          )
          HaruIconButton(
            systemImage: "line.3.horizontal.decrease",
            label: "Filter tasks",
            command: .filter,
            tooltipPlacement: .top,
            tooltipGroup: "gallery-tooltips",
            action: {}
          )

          Text("5/11")
            .font(HaruTypography.compactControlMedium.monospacedDigit())
            .foregroundStyle(HaruColors.textSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(HaruColors.surfaceInput, in: RoundedRectangle(cornerRadius: HaruMetrics.cornerRadius, style: .continuous))
            .haruTooltip("5 of 11 tasks completed", placement: .top, group: "gallery-tooltips")

          Text("Planned date")
            .font(HaruTypography.compactControl)
            .foregroundStyle(HaruColors.textSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(HaruColors.surfaceInput, in: RoundedRectangle(cornerRadius: HaruMetrics.cornerRadius, style: .continuous))
            .haruTooltip(
              title: "Planned date",
              description: "When you intend to work on this task.",
              placement: .top,
              group: "gallery-tooltips"
            )

          Button("Link dependency") {}
            .buttonStyle(.haru(.secondary, scale: .compact))
            .disabled(true)
            .haruTooltip("This would create a circular dependency.", placement: .top, group: "gallery-tooltips")
        }

        HaruTruncatedText(
          "A deliberately long task title that truncates inside narrow containers and reveals the full title in a tooltip only when clipped",
          lineLimit: 1,
          font: HaruTypography.compactControl,
          placement: .bottom
        )
        .foregroundStyle(HaruColors.textPrimary)
        .frame(maxWidth: 260, alignment: .leading)
      }
    }

    private var propertyRowSection: some View {
      VStack(alignment: .leading, spacing: 6) {
        Text("PROPERTY ROWS")
          .font(HaruTypography.sectionCaption)
          .foregroundStyle(HaruColors.textSecondary)

        VStack(alignment: .leading, spacing: 2) {
          HaruPropertyRow(label: "Status") {
            HStack(spacing: HaruMetrics.iconTextSpacing) {
              Image(systemName: "circle.lefthalf.filled")
                .foregroundStyle(domain.tint)
              Text("Active")
                .foregroundStyle(HaruColors.textPrimary)
            }
            .font(HaruTypography.compactControl)
            .haruInputChrome(variant: .inline, scale: .compact)
          }

          HaruPropertyRow(label: "Health") {
            HStack(spacing: HaruMetrics.iconTextSpacing) {
              Circle()
                .fill(HaruColors.statusDone)
                .frame(width: 7, height: 7)
              Text("On track")
                .foregroundStyle(HaruColors.textPrimary)
            }
            .font(HaruTypography.compactControl)
            .haruInputChrome(variant: .inline, scale: .compact)
          }

          HaruPropertyRow(label: "Priority") {
            HStack(spacing: HaruMetrics.iconTextSpacing) {
              Image(systemName: "flag.fill")
                .foregroundStyle(HaruColors.statusWaiting)
              Text("Medium")
                .foregroundStyle(HaruColors.textPrimary)
            }
            .font(HaruTypography.compactControl)
            .haruInputChrome(variant: .inline, scale: .compact)
          }
        }
        .padding(10)
        .background(HaruColors.surfaceSidebar, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(HaruColors.borderSubtle, lineWidth: 0.75)
        )
      }
    }
  }
#endif
