import SwiftUI
import ThinkingOrbsKit

struct LoadingPaginationStateView: View {
    var body: some View {
        HStack(alignment: .center) {
            Spacer()

            ThinkingOrb(state: .connecting, size: .px20, displaySize: 24)

            Spacer()
        }
        .padding(.vertical, 18)
        .padding(.horizontal, 36)
    }
}
