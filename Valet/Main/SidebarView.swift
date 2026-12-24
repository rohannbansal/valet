import SwiftUI
import ValetCore

/// The sections list, the trust mode box and Settings.
struct SidebarView: View {
    @Binding var selection: AppSection
    let trustMode: TrustMode
    /// Tidy suggestions waiting; the Tidy row shows a pill when above zero.
    var tidyCount = 0
    /// Plans ready and not yet seen; the Ideas row shows a pill when above zero.
    var ideasReady = 0
    /// Overnight results not opened yet; the Overnight row shows a pill when above zero.
    var overnightReady = 0
    /// Work results waiting for review; the Work row shows a pill when above zero.
    var workReady = 0

    private func badge(for section: AppSection) -> Int {
        switch section {
        case .tidy: tidyCount
        case .ideas: ideasReady
        case .overnight: overnightReady
        case .work: workReady
        default: 0
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Valet")
                .font(Theme.display(26))
                .foregroundStyle(Theme.secondaryText)
                .padding(.horizontal, 12)
                .padding(.bottom, 20)
            ForEach(AppSection.listed, id: \.self) { section in
                SidebarRow(section: section, isSelected: section == selection,
                           badge: badge(for: section)) { selection = section }
            }
            Spacer(minLength: 0)
            TrustModeBox(trustMode: trustMode)
            SidebarRow(section: .settings, isSelected: selection == .settings) { selection = .settings }
        }
        .padding(EdgeInsets(top: 28, leading: 16, bottom: 20, trailing: 16))
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.sidebar)
    }
}

/// One section row. The selected row sits on the card colour with a hairline border.
private struct SidebarRow: View {
    let section: AppSection
    let isSelected: Bool
    var badge = 0
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack {
                Text(section.title)
                    .font(isSelected ? Theme.body.weight(.semibold) : Theme.body)
                    .foregroundStyle(isSelected ? Theme.text : Theme.secondaryText)
                Spacer(minLength: 8)
                if badge > 0 { CountPill(count: badge) }
            }
            .padding(.vertical, 9)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(isSelected ? Theme.card : .clear))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isSelected ? Theme.hairline : .clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverFill(.row, shape: .rounded(8))
        .accessibleButton(badge > 0 ? "\(section.title), \(badge) waiting" : section.title,
                          selected: isSelected, action: select)
    }
}

/// A pill with a count in the primary colour (milk chocolate / ink), as on the approved colour mock-up.
private struct CountPill: View {
    let count: Int

    var body: some View {
        Text("\(count)")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(Theme.onPrimary)
            .padding(.horizontal, 8)
            .padding(.vertical, 1)
            .background(Capsule().fill(Theme.primary))
    }
}

/// The trust mode chosen in setup.
private struct TrustModeBox: View {
    let trustMode: TrustMode

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Trust mode")
                .textCase(.uppercase)
                .eyebrowStyle()
                .foregroundStyle(Theme.mutedText)
            Text(verbatim: trustMode.title)
                .font(Theme.body)
                .foregroundStyle(Theme.text)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.background))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}
