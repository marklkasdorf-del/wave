import AppKit
import SwiftUI

/// Small translucent pill, top-center of the screen, fades after ~1s. Never takes focus.
@MainActor
final class HUDController {
    private var panel: NSPanel?
    private var generation = 0
    private var lastShown: [String: Date] = [:]
    let bubble = PoseBubbleModel()
    private var bubblePanel: NSPanel?
    private var bubbleGen = 0
    private var bubbleLastLive = Date.distantPast

    func show(_ text: String, duration: Double = 1.0, minGap: Double = 0) {
        if minGap > 0, let last = lastShown[text], Date().timeIntervalSince(last) < minGap { return }
        lastShown[text] = Date()
        present(HUDPill(text: text), key: text, duration: duration)
    }

    private func present<V: View>(_ view: V, key: String, duration: Double) {
        generation += 1
        let gen = generation

        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.contentView = host
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            panel.setFrame(NSRect(x: f.midX - size.width / 2, y: f.maxY - size.height - 14,
                                  width: size.width, height: size.height), display: true)
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        Task { @MainActor in
            try? await Task.sleep(for: .seconds(duration))
            guard gen == self.generation else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.35
                self.panel?.animator().alphaValue = 0
            }, completionHandler: {
                Task { @MainActor in if gen == self.generation { self.panel?.orderOut(nil) } }
            })
        }
    }

    /// Filling ring while an open palm is held toward the panic action.
    func showRing(_ fraction: Double) {
        present(HUDRing(fraction: fraction), key: "ring", duration: 0.35)
    }

    func showVolume(up: Bool, level: Double?) {
        present(HUDVolume(up: up, level: level), key: "volume", duration: 0.9)
    }

    // MARK: Pose bubble (ring while a pose is held, pop + action name when it fires)

    /// A recognised pose is being held: the ring fills toward its hold time.
    func bubbleProgress(emoji: String, fraction: Double) {
        bubbleGen += 1
        bubble.emoji = emoji
        bubble.fraction = max(0.02, fraction)
        bubble.label = nil
        bubble.fired = false
        showBubblePanel()
    }

    /// The pose fired: pop and show the action's name, then fade.
    func bubbleFire(emoji: String, label: String, duration: Double = 1.0, pop: Bool = true) {
        bubbleGen += 1
        bubble.emoji = emoji
        bubble.fraction = 1
        bubble.label = label.isEmpty ? nil : label
        bubble.fired = true
        if pop { bubble.popToken += 1 }
        showBubblePanel()
        let gen = bubbleGen
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(duration))
            if gen == self.bubbleGen { self.hideBubble() }
        }
    }

    /// A "while held" action is running (scrolling): keep the bubble up without re-popping every frame.
    func bubbleLive(emoji: String, label: String) {
        let now = Date()
        let same = bubble.fired && bubble.label == label
        if same, now.timeIntervalSince(bubbleLastLive) < 0.3 { return }
        bubbleLastLive = now
        bubbleFire(emoji: emoji, label: label, duration: 0.8, pop: !same)
    }

    /// The ring stopped without firing (pose changed / hand left). Waits a beat: the fire event for a
    /// pose that just completed arrives right after the ring clears, and must not flicker.
    func bubbleCancel() {
        let gen = bubbleGen
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            if gen == self.bubbleGen, !self.bubble.fired { self.hideBubble() }
        }
    }

    private func showBubblePanel() {
        let panel = bubblePanel ?? {
            let p = makePanel()
            p.hasShadow = false
            p.contentView = NSHostingView(rootView: PoseBubbleView(model: bubble))
            bubblePanel = p
            return p
        }()
        if !panel.isVisible || panel.alphaValue < 1 {
            let size = NSSize(width: 320, height: 84)
            if let screen = NSScreen.main {
                let f = screen.visibleFrame
                panel.setFrame(NSRect(x: f.midX - size.width / 2, y: f.maxY - size.height - 6,
                                      width: size.width, height: size.height), display: true)
            }
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }
    }

    func hideBubble() {
        guard let panel = bubblePanel, panel.isVisible else { return }
        let gen = bubbleGen
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.3
            panel.animator().alphaValue = 0
        }, completionHandler: {
            Task { @MainActor in if gen == self.bubbleGen { panel.orderOut(nil) } }
        })
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .statusBar
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isReleasedWhenClosed = false
        return p
    }
}

private struct HUDPill: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 17, weight: .semibold, design: .rounded))
            .foregroundStyle(.primary)
            .padding(.horizontal, 20).padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.primary.opacity(0.08)))
            .padding(8)   // room for the shadow
    }
}


private struct HUDVolume: View {
    let up: Bool
    let level: Double?
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 18, weight: .semibold)).frame(width: 24)
            if let level {
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.15))
                    Capsule().fill(.primary.opacity(0.85)).frame(width: max(6, 120 * level))
                }.frame(width: 120, height: 6)
            } else {
                Text(up ? "Volume up" : "Volume down").font(.system(size: 17, weight: .semibold, design: .rounded))
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.primary.opacity(0.08)))
        .padding(8)
    }
    private var icon: String {
        guard let level else { return up ? "speaker.wave.3.fill" : "speaker.wave.1.fill" }
        return level <= 0.001 ? "speaker.slash.fill" : (level < 0.34 ? "speaker.wave.1.fill" : (level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"))
    }
}


private struct HUDRing: View {
    let fraction: Double
    var body: some View {
        ZStack {
            Circle().stroke(.primary.opacity(0.15), lineWidth: 6)
            Circle().trim(from: 0, to: max(0.02, fraction))
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("🖐️").font(.system(size: 20))
        }
        .frame(width: 54, height: 54)
        .padding(12)
        .background(.regularMaterial, in: Circle())
        .padding(8)
    }
}


/// What the bubble shows. Updated by `HUDController`.
@MainActor
final class PoseBubbleModel: ObservableObject {
    @Published var emoji = "✋"
    @Published var fraction = 0.0
    @Published var label: String?
    @Published var fired = false
    @Published var popToken = 0
}

/// Vibrancy capsule: emoji inside a ring that fills over the hold time; on fire it bounces and
/// the action's name slides in.
private struct PoseBubbleView: View {
    @ObservedObject var model: PoseBubbleModel
    @State private var scale: CGFloat = 1

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().stroke(.primary.opacity(0.12), lineWidth: 4)
                Circle().trim(from: 0, to: model.fraction)
                    .stroke(model.fired ? Color.green : Color.accentColor,
                            style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(model.emoji).font(.system(size: 22))
            }
            .frame(width: 42, height: 42)
            if let label = model.label {
                Text(label)
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
                    .transition(.opacity.combined(with: .move(edge: .leading)))
            }
        }
        .padding(.leading, 10).padding(.vertical, 8)
        .padding(.trailing, model.label == nil ? 10 : 20)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        .scaleEffect(scale)
        .animation(.snappy(duration: 0.18), value: model.label)
        .animation(.linear(duration: 0.06), value: model.fraction)
        .onChange(of: model.popToken) { _, _ in
            withAnimation(.spring(response: 0.16, dampingFraction: 0.45)) { scale = 1.18 }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(130))
                withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { scale = 1 }
            }
        }
        .frame(width: 320, height: 84)
    }
}
