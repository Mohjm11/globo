import SwiftUI

struct LoadingSkeleton<Content: View>: View {
    let label: LocalizedStringKey
    @ViewBuilder let content: Content

    var body: some View {
        content
            .foregroundStyle(Theme.Palette.espresso.opacity(0.16))
            .allowsHitTesting(false)
            .accessibilityRepresentation { Text(label) }
    }
}
