import SwiftUI
import ThinkingOrbsKit

struct LoadingStateView: View {
    var body: some View {
        ThinkingOrb(state: .connecting, size: .px64, displaySize: 48)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
