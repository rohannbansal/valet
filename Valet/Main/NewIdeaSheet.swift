import SwiftUI

/// The form for jotting down an idea by hand.
struct NewIdeaSheet: View {
    let save: (_ title: String, _ details: String) -> Void
    let cancel: () -> Void
    @State private var title = ""
    @State private var details = ""
    @FocusState private var titleFocused: Bool

    private var canSave: Bool { !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("New idea")
                .font(Theme.display(28))
                .foregroundStyle(Theme.text)
            VStack(alignment: .leading, spacing: 6) {
                Text("Title").eyebrowStyle().textCase(.uppercase).foregroundStyle(Theme.mutedText)
                TextField("", text: $title)
                    .textFieldStyle(.plain)
                    .font(Theme.body)
                    .foregroundStyle(Theme.text)
                    .focused($titleFocused)
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline, lineWidth: 1))
                    .accessibilityLabel("Title")
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Details").eyebrowStyle().textCase(.uppercase).foregroundStyle(Theme.mutedText)
                TextField("", text: $details, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Theme.body)
                    .foregroundStyle(Theme.text)
                    .lineLimit(4...8)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline, lineWidth: 1))
                    .accessibilityLabel("Details")
            }
            HStack(spacing: 10) {
                Spacer()
                Button("Cancel", action: cancel)
                    .buttonStyle(OutlinePillButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save(title, details) }
                    .buttonStyle(PrimaryPillButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .padding(28)
        .frame(width: 460)
        .valetSheet()
        .onAppear { titleFocused = true }
    }
}
