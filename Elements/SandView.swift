import SwiftUI

struct SandView: View {
    var onExit: (() -> Void)? = nil

    var body: some View {
        FluidView(onExit: onExit, labTitle: "Sand", material: .sand)
    }
}
