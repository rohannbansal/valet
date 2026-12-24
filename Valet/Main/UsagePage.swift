import SwiftUI
import ValetCore

/// A thin rounded bar: `Theme.neutral` over `Theme.hairline`, filled to `fraction` (0 to 1).
struct UsageBar: View {
    let fraction: Double
    let height: CGFloat
    let label: String

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.hairline)
                Capsule().fill(Theme.neutral)
                    .frame(width: proxy.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: height)
        .clipShape(Capsule())
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(UsageCopy.percent(fraction))
    }
}

/// Usage: today's background allowance, the week by feature and which model does what. No primary button.
struct UsagePage: View {
    let app: AppModel
    @State private var model: UsageViewModel

    init(app: AppModel) {
        self.app = app
        _model = State(initialValue: UsageViewModel(
            log: app.usageLog, settings: app.settings, memory: app.memory,
            tier: { [weak app] key in app?.effectiveTier(key) },
            answerChanged: { [weak app] id in app?.settingsAnswerChanged(id) }))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                allowanceCard
                if let until = app.limitedUntil {
                    SetupNote(text: UsageCopy.limitNotice(until: until, calendar: .valet))
                }
                Text(UsageCopy.cannotSee)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
                featuresCard
                modelsCard
                if let notice = model.notice { SetupNote(text: notice.message, detail: notice.detail) }
            }
            .valetPage()
        }
        .task(id: app.usageRevision) { model.load() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Usage")
                .textCase(.uppercase)
                .eyebrowStyle()
                .foregroundStyle(Theme.mutedText)
            Theme.accentTitle("What Valet spends of your Claude")
                .font(Theme.display(48))
                .foregroundStyle(Theme.text)
        }
    }

    private var allowanceCard: some View {
        card(spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                cardTitle("Background allowance today")
                Spacer(minLength: 0)
                Menu("\(model.plan.title) · change") {
                    ForEach(UsagePlan.allCases, id: \.self) { plan in
                        Button(plan.title) { model.setPlan(plan) }
                    }
                }
                .menuStyle(.borderlessButton)
                .hoverFill(.outline, shape: .rounded(8))
                .font(.system(size: 14))
                .foregroundStyle(Theme.secondaryText)
                .tint(Theme.secondaryText)
                .fixedSize()
                .accessibilityLabel("Change plan, now \(model.plan.title)")
            }
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(verbatim: model.percent)
                    .font(Theme.display(52))
                    .foregroundStyle(Theme.text)
                Text(UsageCopy.pageNote)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            UsageBar(fraction: model.fraction, height: 10, label: "Background allowance used today")
        }
    }

    private var featuresCard: some View {
        card(spacing: 14) {
            cardTitle("This week, by feature")
            if model.features.isEmpty {
                Text("No Claude runs this week.")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.mutedText)
            }
            ForEach(model.features) { row in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 12) {
                        Text(verbatim: row.name).foregroundStyle(Theme.text)
                        Spacer(minLength: 0)
                        Text(verbatim: row.label).foregroundStyle(Theme.mutedText)
                    }
                    UsageBar(fraction: row.share, height: 8, label: row.name)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var modelsCard: some View {
        card(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                cardTitle("Which model does what")
                Spacer(minLength: 0)
                // The setup's model review is tied to the setup flow, so Change opens Settings at its models.
                Button("Change") {
                    app.settingsTarget = SettingsPage.modelsSectionID
                    app.show(.settings)
                }
                    .font(.system(size: 14))
                    .buttonStyle(.textLink(Theme.secondaryText))
            }
            .padding(.bottom, 10)
            ForEach(model.models) { row in
                Rectangle().fill(Theme.hairline).frame(height: 1)
                HStack(spacing: 12) {
                    Text(verbatim: row.job).foregroundStyle(Theme.text)
                    Spacer(minLength: 0)
                    Text(verbatim: row.line)
                        .font(Theme.body.weight(.semibold))
                        .foregroundStyle(Theme.text)
                }
                .padding(.vertical, 11)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func cardTitle(_ text: String) -> some View {
        Text(verbatim: text)
            .textCase(.uppercase)
            .eyebrowStyle()
            .foregroundStyle(Theme.mutedText)
            .accessibilityAddTraits(.isHeader)
    }

    private func card<Content: View>(spacing: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: spacing, content: content)
            .padding(EdgeInsets(top: 22, leading: 24, bottom: 22, trailing: 24))
            .frame(maxWidth: .infinity, alignment: .leading)
            .spotlight(cornerRadius: 24)
            .background(RoundedRectangle(cornerRadius: 24).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}
