import SwiftUI

/// Smart organize, presented full screen: intro → animated scan → review → celebration.
struct OrganizeFlowView: View {
    enum Step: Equatable {
        case intro
        case scan
        case review
        case celebration(Int64)
    }

    @StateObject private var engine: OrganizeEngine
    @State private var step: Step = .intro
    let onClose: () -> Void

    init(organize: OrganizeStore, onClose: @escaping () -> Void) {
        _engine = StateObject(wrappedValue: OrganizeEngine(store: organize))
        self.onClose = onClose
    }

    var body: some View {
        Group {
            switch step {
            case .intro:
                OrganizeIntroView(onStart: { useClaude in
                    engine.start(useClaude: useClaude)
                    withAnimation(.easeInOut(duration: 0.4)) { step = .scan }
                }, onClose: onClose)
            case .scan:
                OrganizeScanView(engine: engine, onClose: {
                    engine.stop()
                    onClose()
                })
                .onAppear { if engine.phase == .done { step = .review } }
                .onChange(of: engine.phase) { phase in
                    if phase == .done {
                        withAnimation(.easeInOut(duration: 0.6)) { step = .review }
                    }
                }
            case .review:
                OrganizeReviewView(engine: engine, onDeleted: { bytes in
                    withAnimation { step = .celebration(bytes) }
                }, onClose: onClose)
            case .celebration(let bytes):
                CelebrationView(freedBytes: bytes, onDone: onClose)
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// The big call-to-action button of smart organize.
struct GlowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.title3.weight(.heavy))
            .foregroundStyle(Theme.navyDeep)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 17)
            .background(Theme.aurora, in: Capsule())
            .shadow(color: Theme.glow.opacity(0.7), radius: configuration.isPressed ? 8 : 18)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}
