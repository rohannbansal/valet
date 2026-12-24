import Foundation

/// The words the Activity page uses for one journal entry.
public enum JournalCopy {
    /// What the batch did: "Moved 4 installers to Trash". Counts the operations that went through: `done` for an
    /// applied batch, `undone` for one that was undone.
    public static func what(_ batch: StoredBatch, operations: [StoredOperation]) -> String {
        let counted: OperationState = batch.status == .undone ? .undone : .done
        let matching = operations.filter { $0.state == counted }
        let count = matching.count
        switch batch.kind {
        case .organise:
            let name = batch.folder?.lastPathComponent ?? batch.title
            let moved = matching.filter { $0.destinationFolder != nil }.count
            let trashed = count - moved
            var parts: [String] = []
            if moved > 0 { parts.append("\(moved) moved") }
            if trashed > 0 { parts.append("\(trashed) to Trash") }
            return parts.isEmpty ? "Tidied \(name)" : "Tidied \(name): \(parts.joined(separator: ", "))"
        case .installers: return "Moved \(count) \(count == 1 ? "installer" : "installers") to Trash"
        case .duplicates: return "Moved \(count) \(count == 1 ? "duplicate" : "duplicates") to Trash"
        case .screenshots: return "Moved \(count) \(count == 1 ? "old screenshot" : "old screenshots") to Trash"
        case .emptyFolders: return "Moved \(count) \(count == 1 ? "empty folder" : "empty folders") to Trash"
        case .space: return "Freed up space: \(count) \(count == 1 ? "file" : "files") to Trash"
        case .renames: return "Named \(count) \(count == 1 ? "screenshot" : "screenshots")"
        case .scan:
            // `TidyStore.logScan` stores "Looked through A, B, C".
            let title = batch.title
            let list = title.hasPrefix(scanPrefix) ? String(title.dropFirst(scanPrefix.count)) : title
            return "Scanned \(joined(list.components(separatedBy: ", ")))"
        }
    }

    /// Who decided and on what grounds: "You approved this after a preview", "Done on its own · your rule for
    /// installers", "Looked only · nothing was changed".
    public static func how(_ batch: StoredBatch) -> String {
        if batch.kind == .space { return "You chose these files" }
        if batch.kind == .scan { return "Looked only · nothing was changed" }
        guard batch.decidedBy == .valet else { return "You approved this after a preview" }
        switch batch.kind {
        case .installers: return "Done on its own · your rule for installers"
        case .duplicates: return "Done on its own · your rule for duplicate downloads"
        case .screenshots: return "Done on its own · your rule for screenshots"
        case .emptyFolders: return "Done on its own · Hands off"
        case .renames: return "Done on its own · you turned on screenshot names"
        // The batch does not record the trust mode it ran under.
        case .organise, .scan, .space: return "Done on its own"
        }
    }

    /// "Today", "Yesterday", else the date as in "14 Nov" (the user's order and language).
    public static func dayTitle(_ date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        // A calendar built without a locale has an empty (root) one, which prints "M11 20".
        if let locale = calendar.locale, !locale.identifier.isEmpty {
            formatter.locale = locale
        } else {
            formatter.locale = .current
        }
        formatter.setLocalizedDateFormatFromTemplate("dMMM")
        return formatter.string(from: date)
    }

    private static let scanPrefix = "Looked through "

    /// "A", "A and B", "A, B and C".
    private static func joined(_ names: [String]) -> String {
        guard let last = names.last, names.count > 1 else { return names.first ?? "" }
        return "\(names.dropLast().joined(separator: ", ")) and \(last)"
    }
}
