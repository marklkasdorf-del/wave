import SwiftUI
import AVFoundation
import WaveCore

/// Mirrored live camera layer.
struct CameraLayerView: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> LayerHost { LayerHost(session: session) }
    func updateNSView(_ v: LayerHost, context: Context) {}

    final class LayerHost: NSView {
        let preview: AVCaptureVideoPreviewLayer
        init(session: AVCaptureSession) {
            preview = AVCaptureVideoPreviewLayer(session: session)
            super.init(frame: .zero)
            wantsLayer = true
            layer = CALayer()
            layer?.backgroundColor = NSColor.black.cgColor
            preview.videoGravity = .resizeAspectFill
            layer?.addSublayer(preview)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            preview.setAffineTransform(.identity)
            preview.frame = bounds
            preview.setAffineTransform(CGAffineTransform(scaleX: -1, y: 1))   // mirror like a mirror
            CATransaction.commit()
        }
    }
}

/// Draws the hand skeleton. Points are already in mirrored view space (top-left origin).
/// Each finger has its own warm colour; joints are rounded and fingertips a touch bigger.
struct SkeletonOverlay: View {
    let points: [Point2]?
    let aspect: Double

    /// thumb, index, middle, ring, little (+ the palm in soft white).
    private static let fingerColors: [Color] = [.orange, .yellow, .green, .cyan, .pink]
    private static func finger(of joint: Int) -> Int? { joint == 0 ? nil : (joint - 1) / 4 }

    var body: some View {
        Canvas { ctx, size in
            guard let pts = points, pts.count == 21 else { return }
            // Matches resizeAspectFill: the video is scaled to cover the view, cropped centered.
            let scale = max(size.width / aspect, size.height)
            let ox = (size.width - aspect * scale) / 2
            let oy = (size.height - scale) / 2
            func map(_ p: Point2) -> CGPoint { CGPoint(x: ox + p.x * aspect * scale, y: oy + p.y * scale) }
            let style = StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round)
            for (a, b) in HandSkeleton.bones {
                var bone = Path()
                bone.move(to: map(pts[a])); bone.addLine(to: map(pts[b]))
                // A bone takes the colour of the finger it belongs to; palm edges stay white.
                let f = (a == 0 || Self.finger(of: a) != Self.finger(of: b)) ? Self.finger(of: b) : Self.finger(of: a)
                let isPalm = (a >= 5 && b >= 5 && Self.finger(of: a) != Self.finger(of: b)) || (a == 0 && b != 1)
                let color: Color = (isPalm || f == nil) ? .white.opacity(0.7) : Self.fingerColors[f!].opacity(0.95)
                ctx.stroke(bone, with: .color(.black.opacity(0.25)), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                ctx.stroke(bone, with: .color(color), style: style)
            }
            for (i, p) in pts.enumerated() {
                let c = map(p)
                let isTip = i > 0 && i % 4 == 0
                let r: CGFloat = isTip ? 5.5 : 3.5
                let color = Self.finger(of: i).map { Self.fingerColors[$0] } ?? .white
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(.white))
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
                           with: .color(color), lineWidth: 2)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Video + skeleton + pose label. Shared by the floating preview, Practice and Teach Wave.
struct CameraStage: View {
    @ObservedObject var state: AppState
    @ObservedObject var model: PreviewModel
    let session: AVCaptureSession

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if state.cameraAuth == .authorized, state.cameraStatus != .noCamera {
                CameraLayerView(session: session)
                SkeletonOverlay(points: model.points, aspect: model.aspect)
            } else {
                Color.black.opacity(0.85)
                VStack(spacing: 6) {
                    Image(systemName: "video.slash").font(.title2)
                    Text(state.cameraAuth == .authorized ? "No camera found" : "Camera access needed")
                        .font(.callout)
                }.foregroundStyle(.white.opacity(0.8)).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            readout.padding(10)
        }
    }

    /// What Wave sees: pose name, a "learned" / "rules" tag, and (learned) a confidence bar.
    private var readout: some View {
        let seen = model.points != nil
        let named = seen && model.pose != .none
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle().fill(seen ? Color.green : Color.gray).frame(width: 8, height: 8)
                Text(seen ? (named ? state.poseName(model.pose) : "No pose") : "Show your hand")
                    .font(.caption.weight(.medium))
                if named {
                    Text(model.source == .learned ? "learned" : "rules")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .padding(.horizontal, 5).padding(.vertical, 1.5)
                        .background(model.source == .learned ? Color.accentColor.opacity(0.85) : Color.secondary.opacity(0.5),
                                    in: Capsule())
                        .foregroundStyle(.white)
                }
            }
            if named, model.source == .learned, let c = model.confidence {
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.15))
                    Capsule().fill(Color.accentColor).frame(width: max(4, 90 * c))
                }.frame(width: 90, height: 4)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// The small floating, draggable camera window content.
struct FloatingPreview: View {
    @ObservedObject var state: AppState
    @ObservedObject var model: PreviewModel
    let session: AVCaptureSession
    let close: () -> Void

    var body: some View {
        CameraStage(state: state, model: model, session: session)
            .aspectRatio(4.0 / 3.0, contentMode: .fill)
            .overlay(alignment: .topTrailing) {
                Button(action: close) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 18))
                        .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.5))
                }
                .buttonStyle(.plain).padding(8).help("Close camera")
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.25)))
    }
}
