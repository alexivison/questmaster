import SwiftUI

/// The Battle Report's list while no session is known yet (the app opens on the page): ghosts of master rows, a portrait's disc beside a name and a
/// message, breathing together (`SkeletonPulse`).
struct DashboardListSkeleton: View {
    var body: some View {
        SkeletonPulse(from: DashboardLayout.logSkeletonPulseFrom, to: DashboardLayout.logSkeletonPulseTo) {
            VStack(alignment: .leading, spacing: DashboardLayout.listSkeletonRowGap) {
                ForEach(0..<DashboardLayout.listSkeletonRows, id: \.self) { _ in
                    row
                }
            }
            .padding(DashboardLayout.rowPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .accessibilityLabel("Loading sessions")
    }

    private var row: some View {
        HStack(alignment: .top, spacing: Space.item) {
            Circle()
                .fill(AppPalette.item.swiftUI)
                .overlay(Circle().strokeBorder(AppPalette.line.swiftUI, lineWidth: Token.Size.divider))
                .frame(width: DashboardLayout.listSkeletonPortrait, height: DashboardLayout.listSkeletonPortrait)
            VStack(alignment: .leading, spacing: Space.item) {
                ForEach(DashboardLayout.listSkeletonLines, id: \.self) { width in
                    SkeletonBar(width: width)
                }
            }
        }
    }
}
