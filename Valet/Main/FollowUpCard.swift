import SwiftUI
import ValetCore

/// The card after a meeting ends: what came out of it, then the follow-ups Claude proposes. Nothing is saved until
/// the user taps "Add selected". "Add selected" is the page's one blue button only when `primary` is true; the Today
/// page passes false while its lead card shows a blue "Let's do it".
struct FollowUpCard: View {
    let model: MeetingsViewModel
    let card: MeetingsViewModel.Card
    let primary: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: "After \(card.meeting.title)")
                .font(.system(size: 22, weight: .regular, design: .serif).italic())
                .foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
            switch card.phase {
            case .notes, .working: notesView
            case .items(let picks): itemsView(picks)
            }
            if let problem = card.problem {
                Text(verbatim: problem)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
        .spotlight(cornerRadius: 16)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.hairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }

    private var working: Bool { card.phase == .working }

    private var notesView: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("What came out of it?", text: Binding(
                get: { card.notes }, set: { model.setNotes(card.id, $0) }), axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(3...8)
                .font(Theme.body)
                .foregroundStyle(Theme.text)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.background))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline, lineWidth: 1))
                .disabled(working)
                .accessibilityLabel("What came out of it?")
            HStack(spacing: 14) {
                Button {
                    Task { await model.makeItems(card.id) }
                } label: {
                    HStack(spacing: 8) {
                        if working { ProgressView().controlSize(.small) }
                        Text("Make follow-ups")
                    }
                }
                .buttonStyle(SmallOutlineButtonStyle())
                .disabled(working || card.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                dismissLink
            }
        }
    }

    private func itemsView(_ picks: [MeetingsViewModel.Pick]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if picks.isEmpty {
                Text("Nothing in those notes needs a follow-up.")
                    .font(Theme.body)
                    .foregroundStyle(Theme.secondaryText)
            }
            ForEach(picks) { pick in
                HStack(alignment: .top, spacing: 14) {
                    Toggle(isOn: Binding(get: { pick.ticked }, set: { _ in model.toggle(card.id, pick: pick.id) })) {
                        Text(verbatim: pick.item.title)
                    }
                    .toggleStyle(RoundCheckStyle())
                    .accessibilityLabel(pick.item.title)
                    .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: pick.item.title)
                            .font(Theme.body.weight(.semibold))
                            .foregroundStyle(Theme.text)
                        Text(verbatim: model.meta(pick.item))
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.mutedText)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            HStack(spacing: 14) {
                if !picks.isEmpty { addButton(ticked: picks.filter(\.ticked).count) }
                dismissLink
            }
            .padding(.top, 4)
        }
    }

    @ViewBuilder
    private func addButton(ticked: Int) -> some View {
        let button = Button("Add selected") { Task { await model.addSelected(card.id) } }.disabled(ticked == 0)
        if primary {
            button.buttonStyle(PrimaryPillButtonStyle())
        } else {
            button.buttonStyle(SmallOutlineButtonStyle())
        }
    }

    private var dismissLink: some View {
        Button("Nothing to follow up") { Task { await model.nothingToFollowUp(card.id) } }
            .buttonStyle(SmallOutlineButtonStyle())
            .disabled(working)
    }
}
