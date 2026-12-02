import SwiftUI
import AppKit
import WaveCore

/// Icon for a gesture: SF Symbol if this macOS has it, otherwise the emoji.
struct GestureGlyph: View {
    let info: GestureInfo
    var size: CGFloat = 26
    var body: some View {
        if !info.custom, NSImage(systemSymbolName: info.symbol, accessibilityDescription: nil) != nil {
            Image(systemName: info.symbol).font(.system(size: size * 0.85)).foregroundStyle(Color.accentColor)
        } else {
            Text(info.emoji).font(.system(size: size))
        }
    }
}

/// The cheat sheet. Reads the same GestureCatalog as Practice and onboarding, plus YOUR mapping.
struct GesturesView: View {
    @ObservedObject var state: AppState
    let openPractice: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Gestures").font(.system(size: 26, weight: .bold, design: .rounded))
                Text("Always on. Just hold a hand up to the camera.").foregroundStyle(.secondary)
            }
            .padding(.bottom, 12)

            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(state.allInfo.enumerated()), id: \.element.id) { i, info in
                        GestureRow(info: info, action: state.mapping[info.kind])
                        Divider().padding(.leading, 76)
                    }
                    HStack(spacing: 16) {
                        Text(Brand.hotkeyGlyphs)
                            .font(.system(size: 17, weight: .semibold, design: .rounded))
                            .frame(width: 60, height: 44)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(GestureCatalog.hotkeyTitle).font(.headline)
                            Text(GestureCatalog.hotkeyHow).foregroundStyle(.secondary).font(.callout)
                        }
                        Spacer()
                    }.padding(.vertical, 10)
                }
            }

            HStack {
                Text("Change what each one does in Settings.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Try it in Practice", action: openPractice)
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }.padding(.top, 12)
        }
        .padding(24)
        .frame(width: 500, height: 640)
    }
}

private struct GestureRow: View {
    let info: GestureInfo
    let action: GestureAction
    var body: some View {
        HStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor.opacity(0.12))
                GestureGlyph(info: info, size: 26)
            }.frame(width: 60, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(info.emoji)
                    Text(info.name).font(.headline)
                }
                Text(info.how).foregroundStyle(.secondary).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Text(action == .none ? "Off" : "→ " + action.summary)
                .font(.callout.weight(.medium))
                .foregroundStyle(action == .none ? Color.secondary : Color.accentColor)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 120, alignment: .trailing)
        }.padding(.vertical, 8)
    }
}
