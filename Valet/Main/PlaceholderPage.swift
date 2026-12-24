import SwiftUI
import ValetCore

/// Stands in for a section until its own plan builds it.
struct PlaceholderPage: View {
    let section: AppSection

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Theme.accentTitle(section.title)
                .font(Theme.display(48))
                .foregroundStyle(Theme.text)
            Text("This page arrives in a later build.")
                .font(Theme.body)
                .foregroundStyle(Theme.secondaryText)
        }
        .frame(maxWidth: 660, alignment: .leading)
        .padding(.horizontal, 40)
        .padding(.top, 44)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}
