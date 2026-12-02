import SwiftUI
import WaveCore

/// Shown when Wave.app is opened again while it is already running.
struct RunningView: View {
    @ObservedObject var state: AppState
    let controller: AppController

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "hand.raised.fill").font(.system(size: 40)).foregroundStyle(Color.accentColor)
            Text("\(Brand.name) is running").font(.system(size: 22, weight: .bold, design: .rounded))
            Text(state.statusText).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)

            HStack {
                Text(state.isOn ? "\(Brand.name) is On" : "\(Brand.name) is Off").font(.headline)
                Spacer()
                Toggle("", isOn: Binding(get: { state.isOn }, set: { controller.setOn($0) }))
                    .toggleStyle(.switch).labelsHidden()
            }
            .padding(12)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            HStack(spacing: 10) {
                Button("Gestures") { controller.showGestures() }
                Button("Practice") { controller.showPractice() }
                Button("Settings…") { controller.showSettings() }
            }.controlSize(.large)

            Text("Can't see the ✋ in your menu bar? It may be hidden behind the notch — you can always open \(Brand.name) from Spotlight.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(width: 380)
    }
}
