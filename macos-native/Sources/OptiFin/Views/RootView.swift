import SwiftUI
import OptiFinCore

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZStack {
            (model.playbackSurfaceOpen ? Color.clear : OF.background).ignoresSafeArea()
            if model.session == nil {
                ConnectView()
            } else if !model.playbackSurfaceOpen {
                ShellView()
            }
            if let player = model.player {
                PlayerScreen(controller: player)
                    .environmentObject(model)
            }
            if let notice = model.notice {
                VStack {
                    Spacer()
                    Text(notice)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(24)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .onAppear {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                        if model.notice == notice { model.notice = nil }
                    }
                }
            }
        }
        .foregroundStyle(OF.text)
    }
}
