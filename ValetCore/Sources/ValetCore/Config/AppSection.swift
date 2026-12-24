import Foundation

/// The pages of the main window, in sidebar order.
public enum AppSection: String, CaseIterable, Sendable {
    case today, tasks, ideas, overnight, work, tidy, memory, activity, usage, settings

    public var title: String {
        switch self {
        case .today: "Today"
        case .tasks: "Tasks"
        case .ideas: "Ideas"
        case .overnight: "Overnight"
        case .work: "Work"
        case .tidy: "Tidy"
        case .memory: "Memory"
        case .activity: "Activity"
        case .usage: "Usage"
        case .settings: "Settings"
        }
    }

    /// The sections in the sidebar's main list. Settings sits apart at the bottom.
    public static var listed: [AppSection] { allCases.filter { $0 != .settings } }
}
