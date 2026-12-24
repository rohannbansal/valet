import SwiftUI
import ValetCore

/// The words for a repeat pattern, shared by the cards, the list and the sheet.
enum RoutineCopy {
    static let weekdayNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    /// `weekday` is Calendar's number: 1 is Sunday.
    static func weekday(_ number: Int) -> String {
        weekdayNames.indices.contains(number - 1) ? weekdayNames[number - 1] : "day"
    }

    static func ordinal(_ day: Int) -> String {
        let tens = day % 100
        if (11...13).contains(tens) { return "\(day)th" }
        switch day % 10 {
        case 1: return "\(day)st"
        case 2: return "\(day)nd"
        case 3: return "\(day)rd"
        default: return "\(day)th"
        }
    }

    /// "every Monday", "on the 15th of every month", "on the first Friday of every month", "every weekday".
    static func pattern(_ pattern: RepeatPattern) -> String {
        switch pattern {
        case .weekly(let day): "every \(weekday(day))"
        case .monthly(let day): "on the \(ordinal(day)) of every month"
        case .monthlyFirst(let day): "on the first \(weekday(day)) of every month"
        case .monthlyLast(let day): "on the last \(weekday(day)) of every month"
        case .weekdays: "every weekday"
        }
    }

    /// "You add 'Weekly report' every Monday."
    static func offer(_ offer: RoutineOffer) -> String {
        "You add \u{2018}\(offer.title)\u{2019} \(pattern(offer.pattern))."
    }

    /// The line under a rule in the "Repeating" list.
    static func ruleLine(_ rule: RepeatRule) -> String {
        var line = pattern(rule.pattern)
        line = line.prefix(1).uppercased() + line.dropFirst()
        if rule.target == .overnight { line += " · drafted the night before" }
        if rule.isPaused { line += " · paused" }
        return line
    }
}

/// One routine offer on the Tasks page. "Repeat it" is blue only when `primary` is true; the Tasks page always shows
/// its blue "Add task", so it passes false.
struct RoutineCard: View {
    let offer: RoutineOffer
    let primary: Bool
    let repeatIt: () -> Void
    let notARoutine: () -> Void
    let draftTheNightBefore: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: RoutineCopy.offer(offer))
                .font(Theme.body)
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { buttons }
                VStack(alignment: .leading, spacing: 8) { buttons }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .spotlight(cornerRadius: 16)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.hairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var buttons: some View {
                if primary {
                    Button("Repeat it", action: repeatIt).buttonStyle(PrimaryPillButtonStyle())
                        .accessibleButton("Repeat \u{201C}\(offer.title)\u{201D}", action: repeatIt)
                } else {
                    Button("Repeat it", action: repeatIt).buttonStyle(SmallOutlineButtonStyle())
                        .accessibleButton("Repeat \u{201C}\(offer.title)\u{201D}", action: repeatIt)
                }
                if offer.canDraftOvernight {
                    Button("Draft it the night before", action: draftTheNightBefore)
                        .buttonStyle(SmallOutlineButtonStyle())
                        .accessibleButton("Draft \u{201C}\(offer.title)\u{201D} the night before", action: draftTheNightBefore)
                }
                Button("Not a routine", action: notARoutine)
                    .font(.system(size: 13))
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .contentShape(RoundedRectangle(cornerRadius: 8))
                    .hoverFill(.outline, shape: .rounded(8))
                    .accessibleButton("\u{201C}\(offer.title)\u{201D} is not a routine", action: notARoutine)
    }
}

/// The small "Repeating" list under the switch: Pause or Resume, and Remove. Removing never removes the to-dos a
/// rule made.
struct RepeatingList: View {
    let rules: [RepeatRule]
    let pause: (RepeatRule) -> Void
    let resume: (RepeatRule) -> Void
    let remove: (RepeatRule) -> Void
    @State private var removing: RepeatRule?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Repeating")
                .textCase(.uppercase)
                .eyebrowStyle()
                .foregroundStyle(Theme.mutedText)
                .accessibilityAddTraits(.isHeader)
            ForEach(rules) { rule in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: rule.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(rule.isPaused ? Theme.mutedText : Theme.text)
                            .lineLimit(1)
                        Text(verbatim: RoutineCopy.ruleLine(rule))
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.mutedText)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    linkButton(rule.isPaused ? "Resume" : "Pause", "\(rule.isPaused ? "Resume" : "Pause") \(rule.title)") {
                        rule.isPaused ? resume(rule) : pause(rule)
                    }
                    linkButton("Remove", "Remove \u{201C}\(rule.title)\u{201D}") { removing = rule }
                }
                .accessibilityElement(children: .contain)
            }
        }
        .confirmationDialog(removing.map { "Remove \u{201C}\($0.title)\u{201D}?" } ?? "Remove this rule?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { rule in
            Button("Remove", role: .destructive) { remove(rule) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The to-dos it made stay.")
        }
    }

    private func linkButton(_ title: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryText)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .hoverFill(.outline, shape: .rounded(8))
        .accessibilityLabel(label)
    }
}
