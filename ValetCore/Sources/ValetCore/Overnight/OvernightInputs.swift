import Foundation

/// What `OvernightInputs.check` finds. `.ok` means the inputs may be saved and read.
public enum InputCheck: Sendable, Equatable {
    case ok
    /// A file or folder is off-limits, or the off-limits list is unknown (it fails closed).
    case offLimits
    /// The named file looks like it holds a secret. It is never read.
    case secret(String)
    case tooBig(String)
    /// The named file is not plain UTF-8 text, or is not a file.
    case notText(String)
    case tooMany
}

public enum OvernightInputError: Error, Equatable {
    /// A file or folder is not there any more.
    case missing
    case refused(InputCheck)
}

/// Words for the form and for a failed job.
public enum OvernightCopy {
    public static let missing = "A file for this job is missing"
    public static let plainTextOnly = "Valet can read plain text files for now."
    /// Under the form's file picker.
    public static let privacyNote = "Valet reads these files on your Mac and sends their text to Claude tonight. It never changes them."
    /// On a queued job the night's share left waiting.
    public static let shareUsed = "Waiting: tonight's share is used"
    /// By the "Think harder" switch.
    public static let harderCost = "about 4× a normal job"

    /// Why `check` refused, or nil for `.ok`.
    public static func problem(for check: InputCheck) -> String? {
        switch check {
        case .ok: nil
        case .offLimits: "A file or folder for this job is off-limits."
        case .secret(let name): "Valet won't read \(name): it looks like it holds a secret."
        case .tooBig(let name): "\(name) is too big. Files can be \(OvernightInputs.fileLimit.formatted()) characters each and \(OvernightInputs.totalLimit.formatted()) in all."
        case .notText: plainTextOnly
        case .tooMany: "A job can have up to \(OvernightInputs.maxFiles) files"
        }
    }

    public static func problem(for error: OvernightInputError) -> String {
        switch error {
        case .missing: missing
        case .refused(let check): problem(for: check) ?? plainTextOnly
        }
    }
}

/// Reads a job's input files and project folder, read-only and fresh on each call, as plan 11's project digest does:
/// - an off-limits file or folder is refused, and an off-limits list that cannot be read (nil) refuses everything;
/// - a file whose name looks secret is never opened, whether it is named directly or through a link;
/// - text that holds a private key or a well-known token is never sent;
/// - credentials in URLs are redacted;
/// - at most 5 files, 20,000 characters each and 40,000 in all.
public enum OvernightInputs {
    public static let maxFiles = 5
    public static let fileLimit = 20_000
    public static let totalLimit = 40_000
    /// A character is at most 4 bytes, so a bigger file cannot be within the cap and is not read.
    private static let byteLimit = fileLimit * 4
    private static let nameLimit = 160

    private static let refusedExtensions: Set<String> = [
        "pdf", "png", "jpg", "jpeg", "gif", "heic", "tif", "tiff", "webp", "bmp", "doc", "docx", "xls", "xlsx", "ppt",
        "pptx", "key", "pages", "numbers", "zip", "dmg", "mp3", "mp4", "mov", "wav", "sqlite", "db",
    ]

    public struct Named: Codable, Equatable, Sendable {
        public var name: String
        public var text: String

        public init(name: String, text: String) {
            self.name = name
            self.text = text
        }
    }

    /// What a run is sent: the files' text and an optional digest of the folder.
    public struct Built: Sendable, Equatable {
        public var files: [Named]
        public var project: ProjectDigest?

        public init(files: [Named], project: ProjectDigest?) {
            self.files = files
            self.project = project
        }
    }

    // MARK: Check

    /// Looks at the inputs as a save would, without keeping anything. `offLimits` is the off-limits folders' paths; nil
    /// means the list could not be read, and refuses any file or folder.
    public static func check(files: [URL], folder: URL?, offLimits: [String]?) -> InputCheck {
        switch load(files: files, folder: folder, offLimits: offLimits).result {
        case .success: .ok
        case .failure(let failure):
            switch failure {
            case .missing(let name): .notText(name)
            case .refused(let check): check
            }
        }
    }

    // MARK: Build

    /// The inputs as they are now. Throws `.missing` when a file or folder is gone, and `.refused` with what `check`
    /// would say, so a file that changed after it was saved is still never sent when it no longer qualifies.
    public static func build(files: [URL], folder: URL?, offLimits: [String]?) throws -> Built {
        let loaded = load(files: files, folder: folder, offLimits: offLimits)
        switch loaded.result {
        case .failure(.missing): throw OvernightInputError.missing
        case .failure(.refused(let check)): throw OvernightInputError.refused(check)
        case .success(let texts):
            var project: ProjectDigest?
            if let folder {
                // The folder was checked above; a nil here means it went away or cannot be listed.
                let blocked = (offLimits ?? []).map { URL(filePath: $0, directoryHint: .isDirectory) }
                guard let digest = ProjectDigest.build(folder: folder, offLimits: blocked) else {
                    throw OvernightInputError.missing
                }
                project = digest
            }
            return Built(files: texts, project: project)
        }
    }

    // MARK: Loading

    private enum Failure: Error {
        case missing(String)
        case refused(InputCheck)
    }

    private struct Loaded {
        var result: Result<[Named], Failure>
    }

    private static func load(files: [URL], folder: URL?, offLimits: [String]?) -> Loaded {
        Loaded(result: Result { try read(files: files, folder: folder, offLimits: offLimits) }
            .mapError { $0 as? Failure ?? .refused(.notText("")) })
    }

    private static func read(files: [URL], folder: URL?, offLimits: [String]?) throws -> [Named] {
        guard files.count <= maxFiles else { throw Failure.refused(.tooMany) }
        guard !files.isEmpty || folder != nil else { return [] }
        // An unknown list is never a guess.
        guard let offLimits else { throw Failure.refused(.offLimits) }
        let blocked = offLimits.map { URL(filePath: $0, directoryHint: .isDirectory) }
        let blockedAll = blocked + blocked.map { $0.resolvingSymlinksInPath() }

        if let folder {
            if isBlocked(folder, blockedAll) { throw Failure.refused(.offLimits) }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder.resolvingSymlinksInPath().path, isDirectory: &isDirectory)
            else { throw Failure.missing(clean(folder.lastPathComponent)) }
            guard isDirectory.boolValue else { throw Failure.refused(.notText(clean(folder.lastPathComponent))) }
        }

        var texts: [Named] = []
        var total = 0
        for url in files {
            let name = clean(url.lastPathComponent)
            let resolved = url.resolvingSymlinksInPath()
            if isBlocked(url, blockedAll) { throw Failure.refused(.offLimits) }
            if ProjectDigest.looksSecret(url.lastPathComponent) || ProjectDigest.looksSecret(resolved.lastPathComponent) {
                throw Failure.refused(.secret(name))
            }
            if refusedExtensions.contains(url.pathExtension.lowercased())
                || refusedExtensions.contains(resolved.pathExtension.lowercased()) {
                throw Failure.refused(.notText(name))
            }
            guard let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  FileManager.default.fileExists(atPath: resolved.path) else { throw Failure.missing(name) }
            guard values.isRegularFile == true else { throw Failure.refused(.notText(name)) }
            guard let size = values.fileSize, size <= byteLimit else { throw Failure.refused(.tooBig(name)) }
            guard let data = try? Data(contentsOf: resolved), data.count <= byteLimit else { throw Failure.missing(name) }
            guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
                throw Failure.refused(.notText(name))
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw Failure.refused(.notText(name)) }
            guard trimmed.count <= fileLimit else { throw Failure.refused(.tooBig(name)) }
            guard !looksLikeSecret(trimmed) else { throw Failure.refused(.secret(name)) }
            total += trimmed.count
            guard total <= totalLimit else { throw Failure.refused(.tooBig(name)) }
            texts.append(Named(name: name, text: ProjectDigest.redactCredentials(trimmed)))
        }
        return texts
    }

    /// True when `url`, or what it links to, is an off-limits folder or inside one.
    private static func isBlocked(_ url: URL, _ blocked: [URL]) -> Bool {
        [url, url.resolvingSymlinksInPath()].contains { !FolderPolicy.isAllowed($0, allowed: [$0], offLimits: blocked) }
    }

    private static let secretPatterns = [
        #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#,
        #"\bAKIA[0-9A-Z]{16}\b"#,
        #"\bgh[pousr]_[A-Za-z0-9]{36,}"#,
        #"\bsk-ant-[A-Za-z0-9_-]{20,}"#,
        #"\bxox[abprs]-[A-Za-z0-9-]{10,}"#,
    ]

    /// A private key block or a well-known token in the text.
    private static func looksLikeSecret(_ text: String) -> Bool {
        secretPatterns.contains { text.range(of: $0, options: .regularExpression) != nil }
    }

    /// One line of printable text, so a file name cannot carry line breaks or controls into the prompt.
    private static func clean(_ text: String) -> String {
        let flat = String(String.UnicodeScalarView(text.unicodeScalars.map {
            $0.properties.generalCategory == .control ? " " : $0
        }))
        return String(flat.prefix(nameLimit))
    }
}
