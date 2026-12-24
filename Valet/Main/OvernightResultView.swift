import SwiftUI
import ValetCore

/// One finished job: its text, and what to do with it. "Copy" is the page's one blue button.
struct OvernightResultView: View {
    let model: OvernightViewModel
    let task: OvernightTask

    var body: some View {
        @Bindable var model = model
        // A result with nothing in it is no result: the empty state, and nothing to copy.
        let result = task.result.flatMap { value in
            let empty = value.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && value.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return empty && value.nextSteps.isEmpty ? nil : value
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Button("Back") { model.close() }
                    .buttonStyle(FormPillStyle())
                    .accessibleButton("Back") { model.close() }
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: task.kind.label)
                        .textCase(.uppercase)
                        .eyebrowStyle()
                        .foregroundStyle(Theme.tag)
                    Text(verbatim: task.title)
                        .font(.system(size: 30, design: .serif))
                        .foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    if let summary = result?.summary, !summary.isEmpty {
                        Text(verbatim: summary).font(Theme.body).foregroundStyle(Theme.secondaryText)
                    }
                }
                if result == nil {
                    Text("This job has no result yet.").font(Theme.body).foregroundStyle(Theme.secondaryText)
                } else {
                    actions
                    if let note = model.note {
                        Text(verbatim: note).font(.system(size: 13)).foregroundStyle(Theme.mutedText)
                    }
                    MarkdownText(result?.body ?? "")
                    if let steps = result?.nextSteps, !steps.isEmpty { nextSteps(steps) }
                    replyRow
                }
            }
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 16)
        }
    }

    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { buttons }
            VStack(alignment: .leading, spacing: 10) { buttons }
        }
    }

    @ViewBuilder private var buttons: some View {
        Button("Copy") { model.copy(task) }
            .buttonStyle(PrimaryPillButtonStyle())
        Button("Save as…") { model.saveAs(task) }
            .buttonStyle(OutlinePillButtonStyle())
        Button(model.busyID == task.id ? "Running…" : "Run again") { Task { await model.runAgain(task) } }
            .buttonStyle(OutlinePillButtonStyle())
            .disabled(model.busyID != nil)
    }

    private func nextSteps(_ steps: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Next steps").font(Theme.body.weight(.semibold)).foregroundStyle(Theme.text)
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                Toggle(isOn: Binding(
                    get: { model.ticked.contains(index) },
                    set: { if $0 { model.ticked.insert(index) } else { model.ticked.remove(index) } })) {
                    Text(verbatim: step).font(Theme.body).foregroundStyle(Theme.text)
                }
                .toggleStyle(CheckRowStyle())
            }
            Button("Add next steps to Tasks") { model.addSteps(task) }
                .buttonStyle(OutlinePillButtonStyle())
                .disabled(model.ticked.isEmpty)
        }
    }

    private var replyRow: some View {
        @Bindable var model = model
        let blank = model.replyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(alignment: .bottom, spacing: 10) {
            TextField("Reply, and Valet will work on it tonight", text: $model.replyDraft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.body)
                .foregroundStyle(Theme.text)
                .lineLimit(1...4)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline, lineWidth: 1))
                .accessibilityLabel("Reply")
            Button("Reply") { model.reply(to: task) }
                .buttonStyle(OutlinePillButtonStyle())
                .disabled(blank)
        }
    }
}

/// Markdown as blocks: headings, list items, code and paragraphs, each with inline styling from `AttributedString`.
private struct MarkdownText: View {
    private enum Block: Identifiable {
        case heading(Int, String), item(String), numbered(String, String), quote(String), rule, code(String), paragraph(String)
        var id: String {
            switch self {
            case .heading(let level, let text): "h\(level)\(text)"
            case .item(let text): "i\(text)"
            case .numbered(let n, let text): "n\(n)\(text)"
            case .quote(let text): "q\(text)"
            case .rule: "r"
            case .code(let text): "c\(text)"
            case .paragraph(let text): "p\(text)"
            }
        }
    }

    private let blocks: [(Int, Block)]

    init(_ markdown: String) {
        var out: [Block] = []
        var paragraph: [String] = []
        var code: [String]?
        var quote: [String] = []
        func flush() {
            if !paragraph.isEmpty { out.append(.paragraph(paragraph.joined(separator: " "))); paragraph = [] }
            if !quote.isEmpty { out.append(.quote(quote.joined(separator: " "))); quote = [] }
        }
        for line in markdown.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if let lines = code { out.append(.code(lines.joined(separator: "\n"))); code = nil } else { flush(); code = [] }
            } else if code != nil {
                code?.append(line)
            } else if trimmed.isEmpty {
                flush()
            } else if trimmed.hasPrefix("#") {
                flush()
                let level = trimmed.prefix { $0 == "#" }.count
                out.append(.heading(min(level, 3), trimmed.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)))
            } else if trimmed.hasPrefix(">") {
                if !paragraph.isEmpty { flush() }
                quote.append(trimmed.drop { $0 == ">" }.trimmingCharacters(in: .whitespaces))
            } else if trimmed.count >= 3, let mark = trimmed.first, "-*_".contains(mark), trimmed.allSatisfy({ $0 == mark || $0 == " " }),
                      trimmed.filter({ $0 == mark }).count >= 3 {
                flush()
                out.append(.rule)
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                flush()
                out.append(.item(String(trimmed.dropFirst(2))))
            } else if let dot = trimmed.firstIndex(of: "."), trimmed[..<dot].allSatisfy(\.isNumber), !trimmed[..<dot].isEmpty,
                      trimmed[trimmed.index(after: dot)...].hasPrefix(" ") {
                flush()
                out.append(.numbered(String(trimmed[..<dot]), trimmed[trimmed.index(after: dot)...].trimmingCharacters(in: .whitespaces)))
            } else {
                if !quote.isEmpty { flush() }
                paragraph.append(trimmed)
            }
        }
        if let lines = code { out.append(.code(lines.joined(separator: "\n"))) }
        flush()
        blocks = Array(out.enumerated()).map { ($0.offset, $0.element) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(blocks, id: \.0) { _, block in
                switch block {
                case .heading(let level, let text):
                    Text(inline(text))
                        .font(.system(size: level == 1 ? 26 : level == 2 ? 21 : 17, design: .serif))
                        .foregroundStyle(Theme.text)
                        .padding(.top, 6)
                        .accessibilityAddTraits(.isHeader)
                case .item(let text):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: "•").foregroundStyle(Theme.mutedText)
                        Text(inline(text)).font(Theme.body).foregroundStyle(Theme.text)
                    }
                case .numbered(let number, let text):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: "\(number).").foregroundStyle(Theme.mutedText).monospacedDigit()
                        Text(inline(text)).font(Theme.body).foregroundStyle(Theme.text)
                    }
                case .quote(let text):
                    HStack(alignment: .top, spacing: 12) {
                        Rectangle().fill(Theme.hairline).frame(width: 2)
                        Text(inline(text)).font(Theme.body).foregroundStyle(Theme.secondaryText)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 8)
                case .rule:
                    Rectangle().fill(Theme.hairline).frame(height: 1).padding(.vertical, 4)
                case .code(let text):
                    Text(verbatim: text)
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(Theme.text)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
                case .paragraph(let text):
                    Text(inline(text)).font(Theme.body).foregroundStyle(Theme.text)
                }
            }
        }
        .tint(Theme.neutral)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Inline styling. Links open in the browser and look like text links; only web and mail links stay live.
    private func inline(_ text: String) -> AttributedString {
        var out = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnly))) ?? AttributedString(text)
        for run in out.runs {
            guard let url = run.link else { continue }
            if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                out[run.range].underlineStyle = .single
            } else {
                out[run.range].link = nil
            }
        }
        return out
    }
}

/// A toggle whose whole row is the control: the round tick and its words.
struct CheckRowStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(alignment: .top, spacing: 12) {
                Circle()
                    .fill(configuration.isOn ? Theme.neutral : .clear)
                    .overlay(Circle().strokeBorder(Theme.neutral, lineWidth: 1.5))
                    .overlay {
                        if configuration.isOn {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Theme.onNeutral)
                        }
                    }
                    .frame(width: 20, height: 20)
                configuration.label
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverFill(.row, shape: .rounded(8))
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}
