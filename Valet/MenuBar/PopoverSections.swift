import SwiftUI
import ValetCore

/// The three looks of a popover button: 32 high, 13 semibold.
enum PopoverButtonKind {
    /// The one blue action.
    case primary
    /// Neutral outline.
    case outline
    /// Neutral fill.
    case neutral
}

struct PopoverButtonStyle: ButtonStyle {
    let kind: PopoverButtonKind
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 14)
            .frame(height: 32)
            .background(Capsule().fill(fill))
            .overlay(Capsule().strokeBorder(kind == .outline ? Theme.neutral : .clear, lineWidth: 1))
            .contentShape(Capsule())
            .hoverFill(kind == .outline ? .outline : .primary)
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
    }

    private var foreground: Color {
        switch kind {
        case .primary: Theme.onPrimary
        case .outline: Theme.neutral
        case .neutral: Theme.onNeutral
        }
    }

    private var fill: Color {
        switch kind {
        case .primary: Theme.primary
        case .outline: .clear
        case .neutral: Theme.neutral
        }
    }
}

/// Shown while the user's pause is on.
struct PausedBanner: View {
    let until: Date
    let resume: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                Text(Glance.pauseBanner(until: until, calendar: .valet))
                    .font(Theme.body.weight(.semibold))
                    .foregroundStyle(Theme.text)
                Text("Valet is not tidying or thinking in the background.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button("Resume", action: resume)
                .buttonStyle(PopoverButtonStyle(kind: .neutral))
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.neutral, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}

/// Shown after Valet updated itself: "Valet updated to 0.2 · What's new". It stays until the user closes it.
struct UpdatedBanner: View {
    let note: String
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            (Text(verbatim: note + " · ")
                + Text(.init("[What's new](\(UpdateController.releasesURL))")))
                .font(.system(size: 13))
                .foregroundStyle(Theme.text)
                .tint(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Close", action: dismiss)
                .buttonStyle(PopoverButtonStyle(kind: .neutral))
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.neutral, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}

/// Shown once while Claude's usage limit holds background work; it goes when the hold ends.
struct LimitBanner: View {
    let until: Date

    var body: some View {
        Text(UsageCopy.limitNotice(until: until, calendar: .valet))
            .font(.system(size: 13))
            .foregroundStyle(Theme.text)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.neutral, lineWidth: 1))
            .accessibilityElement(children: .combine)
    }
}

/// "TODAY" and how many to-dos are due.
struct TodayLine: View {
    let dueCount: Int
    var nextBrief: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("Today")
                .textCase(.uppercase)
                .eyebrowStyle()
                .foregroundStyle(Theme.mutedText)
            Text(Glance.todayLine(dueCount: dueCount, nextBrief: nextBrief))
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryText)
        }
    }
}

/// What waits for the user: up to three rows, then a link for the rest. "Review" opens the Tidy page and "Open" opens the idea.
struct WaitingSection: View {
    static let shown = 3

    let model: AppModel

    var body: some View {
        let rows = model.waitingRows
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Waiting for you · \(rows.count)")
                    .textCase(.uppercase)
                    .eyebrowStyle()
                    .foregroundStyle(Theme.mutedText)
                    .padding(.bottom, 4)
                    .accessibilityAddTraits(.isHeader)
                ForEach(Array(rows.prefix(Self.shown).enumerated()), id: \.element.id) { index, row in
                    WaitingRowView(row: row, isFirst: index == 0) { model.openWaitingRow(row) }
                }
                if rows.count > Self.shown {
                    Divider().overlay(Theme.hairline)
                    PopoverLink(title: "and \(rows.count - Self.shown) more", color: Theme.neutral) {
                        model.show(model.tidyCount > 0 ? .tidy : .ideas)
                    }
                        .padding(.vertical, 9)
                }
                Divider().overlay(Theme.hairline)
            }
        }
    }
}

private struct WaitingRowView: View {
    let row: WaitingRow
    let isFirst: Bool
    let action: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Divider().overlay(Theme.hairline)
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: row.title)
                        .font(Theme.body.weight(.semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(verbatim: row.detail)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button(row.action, action: action)
                    .buttonStyle(PopoverButtonStyle(kind: isFirst ? .primary : .outline))
                    .accessibilityLabel("\(row.action) \(row.title)")
            }
            .padding(.vertical, 9)
        }
    }
}

/// The newest applied batch, with Undo.
struct LastActionCard: View {
    let model: AppModel
    let last: LastAction

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Glance.lastActionHeading(last.date, now: Date(), calendar: .valet))
                    .textCase(.uppercase)
                    .eyebrowStyle()
                    .foregroundStyle(Theme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: last.what)
                    .font(Theme.body)
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                if let problem = model.lastActionProblem, problem.batch == last.id {
                    Text(verbatim: problem.text)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Button("Undo") { Task { await model.undoLastAction() } }
                .buttonStyle(PopoverButtonStyle(kind: .outline))
                .disabled(model.isUndoing)
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

/// Three equal tiles: tidy now, Today's brief, and pause or resume.
struct QuickActions: View {
    let model: AppModel
    @State private var isTidying = false

    var body: some View {
        HStack(spacing: 8) {
            QuickTile(title: "Tidy now", symbol: "trash") {
                guard !isTidying else { return }
                isTidying = true
                Task {
                    await model.runTidy(.user)
                    isTidying = false
                }
            }
            .disabled(isTidying || model.engine == nil)
            QuickTile(title: "Today's brief", symbol: "sun.max") { model.show(.today) }
            if model.pausedUntil == nil {
                QuickTile(title: "Pause 1 hour", symbol: "pause") { model.pause(hours: 1) }
            } else {
                QuickTile(title: "Resume", symbol: "play") { model.resume() }
            }
        }
    }
}

private struct QuickTile: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 16))
                    .accessibilityHidden(true)
                Text(title).font(.system(size: 13)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(Theme.text)
            .frame(maxWidth: .infinity)
            .frame(height: 64)
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.chip, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 12))
            .opacity(isEnabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .hoverFill(.row, shape: .rounded(12))
    }
}

/// "Background usage today" with how much of the plan is used, and a thin bar.
struct UsageBarSection: View {
    let model: AppModel
    @State private var usage: UsageViewModel

    init(model: AppModel) {
        self.model = model
        _usage = State(initialValue: UsageViewModel(
            log: model.usageLog, settings: model.settings, memory: model.memory,
            tier: { [weak model] key in model?.effectiveTier(key) }))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Background usage today")
                Spacer(minLength: 0)
                Text(verbatim: UsageCopy.popoverLine(fraction: usage.fraction, plan: usage.plan))
            }
            .font(.system(size: 13))
            .foregroundStyle(Theme.secondaryText)
            UsageBar(fraction: usage.fraction, height: 6, label: "Background usage today")
            if model.hold == .allowanceSpent || model.hold == .focus {
                Text(model.hold == .focus ? UsageCopy.focusHold : UsageCopy.allowanceSpent)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .task(id: model.usageRevision) { usage.load() }
        .onAppear { usage.load() }
    }
}
