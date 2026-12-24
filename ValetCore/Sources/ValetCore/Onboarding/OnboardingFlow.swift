import Foundation

/// One screen of onboarding. `question` carries the index into `OnboardingQuestion.all`.
public enum OnboardingStep: Equatable, Sendable {
    case check
    case folders
    case question(Int)
    case models
}

/// The order of onboarding screens: check, folders, each question, models.
/// A relaunch starts again at `.check`; earlier answers are kept by the recorder.
public struct OnboardingFlow: Equatable, Sendable {
    public private(set) var step: OnboardingStep = .check
    private let questionCount: Int

    public init(questionCount: Int = OnboardingQuestion.all.count) {
        self.questionCount = questionCount
    }

    public mutating func next() {
        switch step {
        case .check: step = .folders
        case .folders: step = questionCount > 0 ? .question(0) : .models
        case .question(let i): step = i + 1 < questionCount ? .question(i + 1) : .models
        case .models: break
        }
    }

    public mutating func back() {
        switch step {
        case .check, .folders: break
        case .question(let i): step = i > 0 ? .question(i - 1) : .folders
        case .models: step = questionCount > 0 ? .question(questionCount - 1) : .folders
        }
    }

    public var canGoBack: Bool {
        switch step {
        case .check, .folders: false
        case .question, .models: true
        }
    }

    /// The small heading above the screen.
    public var label: String {
        switch step {
        case .check: "Setup · step 1 of 4"
        case .folders: "Setup · step 2 of 4"
        case .question(let i): "Question \(i + 1) of \(questionCount)"
        case .models: "Setup · step 4 of 4"
        }
    }

    /// Fraction of questions reached, or nil off the question screens.
    public var progress: Double? {
        guard case .question(let i) = step, questionCount > 0 else { return nil }
        return Double(i + 1) / Double(questionCount)
    }
}

extension SettingsStore {
    /// True when the key "onboardingComplete" is "true".
    public var onboardingComplete: Bool {
        get throws { try string("onboardingComplete") == "true" }
    }
}
