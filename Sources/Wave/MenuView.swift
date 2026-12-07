import SwiftUI
import WaveCore

/// The whole menu-bar popover. Deliberately tiny.
struct MenuView: View {
    @ObservedObject var state: AppState
    let controller: AppController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Status line
            HStack(spacing: 8) {
                Circle().fill(lightColor).frame(width: 9, height: 9)
                Text(state.statusText).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Big on/off
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.isOn ? "\(Brand.name) is On" : "\(Brand.name) is Off")
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                    Text(Brand.hotkeyGlyphs).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: Binding(get: { state.isOn }, set: { controller.setOn($0) }))
                    .toggleStyle(.switch).labelsHidden().controlSize(.large)
            }
            .padding(14)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            ForEach(Array(state.problems.enumerated()), id: \.offset) { _, p in
                ProblemCard(problem: p, controller: controller)
            }

            VStack(spacing: 2) {
                MenuRow(title: state.previewVisible ? "Hide Camera" : "Show Camera", symbol: "video") { controller.toggleCameraPreview() }
                MenuRow(title: "Gestures", symbol: "hand.raised") { controller.showGestures() }
                MenuRow(title: "Practice", symbol: "target") { controller.showPractice() }
                MenuRow(title: "Teach Wave…", symbol: "wand.and.stars") { controller.showTeach(kinds: nil, includeRest: true) }
                MenuRow(title: "Send feedback…", symbol: "envelope") { FeedbackService.shared.open(nil) }
                MenuRow(title: "Check for Updates…", symbol: "arrow.down.circle") { UpdateService.shared.check() }
                MenuRow(title: "Settings…", symbol: "gearshape") { controller.showSettings() }
                Divider().padding(.vertical, 4)
                MenuRow(title: "Quit \(Brand.name)", symbol: "power") { controller.quit() }
            }
        }
        .padding(16)
        .frame(width: 300)
    }

    private var lightColor: Color {
        switch state.light { case .off: return .gray; case .ok: return .green; case .warn: return .orange }
    }
}

private struct MenuRow: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 20).foregroundStyle(.secondary)
                Text(title)
                Spacer()
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .contentShape(Rectangle())
            .background(hover ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

private struct ProblemCard: View {
    let problem: AppState.Problem
    let controller: AppController
    var body: some View {
        let (text, button, action): (String, String, () -> Void) = {
            switch problem {
            case .cameraDenied:
                return ("Camera access is blocked. \(Brand.name) can't see your hand without it.", "Open Settings", { controller.openCameraSettings() })
            case .cameraNotAsked:
                return ("\(Brand.name) needs your camera to see your hand. Video never leaves your Mac.", "Allow Camera", { controller.requestCamera() })
            case .noCamera:
                return ("No camera was found. Plug one in or check that another app isn't using it.", "Try Again", { controller.restartCamera() })
            case .safariBlocked:
                return ("\(Brand.name) isn't allowed to control Safari, so the open-palm panic can't open a full-screen window.", "Open Settings", { controller.openAutomationSettings() })
            case .needsAccessibility:
                return ("Allow \(Brand.name) in Accessibility so it can press keys and click for you.", "Allow", { controller.requestAccessibility() })
            }
        }()
        VStack(alignment: .leading, spacing: 8) {
            Label { Text(text).font(.callout).fixedSize(horizontal: false, vertical: true) }
                icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            Button(button, action: action).controlSize(.small)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
