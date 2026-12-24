import SwiftUI
import ValetCore

/// "Repeat…" on a to-do: choose the pattern by hand. The sheet's one blue button is "Repeat".
struct RepeatSheet: View {
    private enum Kind: String, CaseIterable {
        case weekly = "Every week", monthly = "Every month", first = "First of the month", last = "Last of the month",
             weekdays = "Every weekday"
    }

    let title: String
    /// The weekday (Calendar numbering) and day of the month to start from.
    let startWeekday: Int
    let startDay: Int
    let save: (_ pattern: RepeatPattern, _ target: RepeatTarget) -> Void
    let cancel: () -> Void
    @State private var kind = Kind.weekly
    @State private var weekday: Int
    @State private var day: Int
    @State private var overnight = false

    init(title: String, startWeekday: Int, startDay: Int,
         save: @escaping (RepeatPattern, RepeatTarget) -> Void, cancel: @escaping () -> Void) {
        self.title = title
        self.startWeekday = startWeekday
        self.startDay = startDay
        self.save = save
        self.cancel = cancel
        _weekday = State(initialValue: startWeekday)
        _day = State(initialValue: startDay)
    }

    private var pattern: RepeatPattern {
        switch kind {
        case .weekly: .weekly(weekday: weekday)
        case .monthly: .monthly(day: day)
        case .first: .monthlyFirst(weekday: weekday)
        case .last: .monthlyLast(weekday: weekday)
        case .weekdays: .weekdays
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Repeat")
                    .font(Theme.display(28))
                    .foregroundStyle(Theme.text)
                Text(verbatim: title)
                    .font(Theme.body)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(2)
            }
            .padding(.horizontal, 28)
            .padding(.top, 24)
            .padding(.bottom, 12)
            SheetScroll(cap: 400) {
                VStack(alignment: .leading, spacing: 14) {
                FlowChips(items: Kind.allCases.map(\.rawValue), selected: kind.rawValue) { name in
                    if let chosen = Kind(rawValue: name) { kind = chosen }
                }
                if kind == .weekly || kind == .first || kind == .last {
                    Picker("Day", selection: $weekday) {
                        ForEach(1...7, id: \.self) { Text(verbatim: RoutineCopy.weekday($0)).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .fixedSize()
                }
                if kind == .monthly {
                    Stepper(value: $day, in: 1...31) {
                        Text(verbatim: "On the \(RoutineCopy.ordinal(day))")
                            .font(Theme.body)
                            .foregroundStyle(Theme.text)
                    }
                    .fixedSize()
                }
                Text(verbatim: "Valet will add this \(RoutineCopy.pattern(pattern)).")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.mutedText)
                if kind == .monthly && day >= 29 {
                    Text("In shorter months it repeats on the last day.")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.mutedText)
                }
                if RoutineDetector.isWriting(title) {
                    Toggle(isOn: $overnight) {
                        Text("Draft it the night before").font(Theme.body).foregroundStyle(Theme.text)
                    }
                    .toggleStyle(CheckRowStyle())
                }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 4)
            }
            HStack(spacing: 10) {
                Spacer()
                Button("Cancel", action: cancel)
                    .buttonStyle(OutlinePillButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button("Repeat") { save(pattern, overnight ? .overnight : .todo) }
                    .buttonStyle(PrimaryPillButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 28)
            .padding(.top, 12)
            .padding(.bottom, 20)
        }
        .frame(width: 460)
        .valetSheet()
    }
}

/// A wrapping row of small chips where one is chosen.
private struct FlowChips: View {
    let items: [String]
    let selected: String
    let choose: (String) -> Void

    var body: some View {
        // Five short chips: two rows at the sheet's width.
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) { ForEach(items.prefix(3), id: \.self) { chip($0) } }
            HStack(spacing: 8) { ForEach(items.dropFirst(3), id: \.self) { chip($0) } }
        }
    }

    private func chip(_ title: String) -> some View {
        let on = title == selected
        return Button { choose(title) } label: {
            Text(verbatim: title)
                .font(.system(size: 13, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? Theme.text : Theme.secondaryText)
                .padding(.horizontal, 14)
                .padding(.vertical, 5)
                .overlay(Capsule().strokeBorder(on ? Theme.neutral : Theme.hairline, lineWidth: on ? 1.5 : 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .hoverFill(.row)
        .accessibleButton(title, selected: on) { choose(title) }
    }
}
