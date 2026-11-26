import Photos
import SwiftUI

/// The live scan: counters on top, a glowing orb with photos orbiting it, and photos flying into album cards.
struct OrganizeScanView: View {
    @ObservedObject var engine: OrganizeEngine
    let onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title2) private var statSize: CGFloat = 24

    private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        ZStack {
            Theme.organizeBackground

            VStack(spacing: 10) {
                HStack {
                    Text(statusText)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.subtle)
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.headline)
                            .padding(10)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .accessibilityLabel("עצור וסגור")
                    .accessibilityIdentifier("organize.scanClose")
                }
                .padding(.horizontal, 16)

                statsRow
                ProgressView(value: Double(engine.stats.scanned), total: Double(max(engine.stats.total, 1)))
                    .tint(Theme.glow)
                    .padding(.horizontal, 16)

                OrbView(images: engine.orbit, spinning: engine.phase != .done)
                    .frame(height: 210)
                    .background(frameReader("orb"))

                captionPill

                if let notice = engine.notice {
                    Text(notice)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.flame)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                }

                ScrollView(showsIndicators: false) {
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(engine.albums) { album in
                            AlbumCard(title: album.title, kind: album.kind, count: album.count,
                                      images: album.recent.compactMap { engine.previews[$0] })
                                .background(frameReader(album.id))
                                .transition(.scale(scale: 0.6).combined(with: .opacity))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                    .animation(.spring(response: 0.45, dampingFraction: 0.8), value: engine.albums.map(\.id))
                }

                if engine.phase == .scanning {
                    Button("עצור והצג את מה שמוין") { engine.stop() }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.subtle)
                        .accessibilityIdentifier("organize.stop")
                        .padding(.bottom, 6)
                }
            }
            .padding(.top, 8)
        }
        .coordinateSpace(name: "scan")
        // Frames are measured in the "scan" space, which is this overlay's own coordinate space.
        .overlayPreferenceValue(FrameKey.self) { frames in
            flightsLayer(frames)
        }
        .foregroundStyle(.white)
    }

    private var statusText: String {
        switch engine.phase {
        case .idle, .preparing: return "טוען את הגלריה…"
        case .scanning: return engine.usingClaude ? "Claude ממיין את התמונות…" : "ממיין על המכשיר…"
        case .finishing: return "מקבץ טיולים ומסיים…"
        case .done: return "סיימנו"
        }
    }

    private var statsRow: some View {
        HStack(spacing: 6) {
            statTile(Format.number(engine.stats.scanned), "נסרקו", .white, id: "organize.scanned")
            statTile(Format.number(engine.stats.albums), "אלבומים", .white, id: "organize.albums")
            statTile(Format.number(engine.stats.toDelete), "למחיקה", Theme.delete, id: "organize.toDelete")
            statTile(Format.bytes(engine.stats.freeBytes), "מקום שמתפנה", Theme.delete, id: "organize.freeBytes")
        }
        .padding(.horizontal, 12)
        .animation(.easeOut(duration: 0.25), value: engine.stats)
    }

    private func statTile(_ value: String, _ label: String, _ color: Color, id: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: statSize, weight: .heavy, design: .rounded))
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .contentTransition(.numericText())
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Theme.subtle)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): \(value)")
        .accessibilityIdentifier(id)
    }

    private var captionPill: some View {
        Text(engine.caption.isEmpty ? "מתחילים…" : engine.caption)
            .font(.headline.weight(.heavy))
            .foregroundStyle(Theme.navyDeep)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
            .background(Color.white, in: Capsule())
            .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
            .padding(.horizontal, 24)
            .id(engine.caption)
            .transition(.opacity.combined(with: .scale(scale: 0.92)))
            .animation(.easeOut(duration: 0.25), value: engine.caption)
            .accessibilityIdentifier("organize.caption")
    }

    private func flightsLayer(_ frames: [String: CGRect]) -> some View {
        ZStack {
            // No flights with Reduce Motion, nor in UI tests (constant animation keeps XCUITest waiting for idle).
            ForEach(reduceMotion || AppEnvironment.isUITesting ? [] : engine.flights) { flight in
                if let from = frames["orb"], let to = frames[flight.key.id] {
                    FlightView(image: flight.image,
                               from: CGPoint(x: from.midX, y: from.midY),
                               to: CGPoint(x: to.midX, y: to.midY))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .environment(\.layoutDirection, .leftToRight)
    }

    private func frameReader(_ id: String) -> some View {
        GeometryReader { geo in
            Color.clear.preference(key: FrameKey.self, value: [id: geo.frame(in: .named("scan"))])
        }
    }
}

struct FrameKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// A thumbnail flying from the orb to its album, shrinking as it lands.
struct FlightView: View {
    let image: UIImage
    let from: CGPoint
    let to: CGPoint
    @State private var arrived = false

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: 46, height: 46)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(.white.opacity(0.8), lineWidth: 1))
            .scaleEffect(arrived ? 0.35 : 1)
            .opacity(arrived ? 0.15 : 1)
            .position(arrived ? to : from)
            .onAppear {
                withAnimation(.easeIn(duration: 0.8)) { arrived = true }
            }
    }
}

/// One album: title, count, and a small fanned stack of its latest photos. Deletion albums glow red.
struct AlbumCard: View {
    let title: String
    let kind: AlbumKind
    let count: Int
    var images: [UIImage] = []
    var assets: [PHAsset] = []
    var dimmed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                Text(title)
                    .font(.subheadline.weight(.heavy))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Text(Format.number(count))
                    .font(.caption.weight(.heavy).monospacedDigit())
                    .foregroundStyle(kind.color)
            }
            HStack(spacing: -14) {
                if images.isEmpty && assets.isEmpty {
                    Image(systemName: kind.icon)
                        .font(.title2)
                        .foregroundStyle(kind.color.opacity(0.8))
                        .frame(height: 44)
                }
                ForEach(Array(images.prefix(3).enumerated()), id: \.offset) { i, image in
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .modifier(StackedThumb(index: i))
                }
                ForEach(Array(assets.prefix(3).enumerated()), id: \.offset) { i, asset in
                    AssetImage(asset: asset, pixelSize: CGSize(width: 120, height: 120))
                        .modifier(StackedThumb(index: i))
                }
                Spacer(minLength: 0)
                Image(systemName: kind.icon)
                    .font(.caption)
                    .foregroundStyle(kind.color)
            }
            .frame(height: 46)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.navy.opacity(0.9)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(kind.color.opacity(0.85), lineWidth: 1.5))
        .shadow(color: kind.color.opacity(0.45), radius: 10)
        .opacity(dimmed ? 0.4 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(Format.number(count)) תמונות\(dimmed ? ", לא נבחר" : "")")
    }
}

private struct StackedThumb: ViewModifier {
    let index: Int

    func body(content: Content) -> some View {
        content
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(.white.opacity(0.7), lineWidth: 1))
            .rotationEffect(.degrees(Double(index - 1) * 7))
            .zIndex(Double(3 - index))
    }
}

/// A glowing sphere with tilted rings and photo thumbnails orbiting it in 3D-ish perspective.
struct OrbView: View {
    /// Square thumbnails (see `OrganizeEngine.squareThumbnail`), so they can be drawn without clipping.
    let images: [UIImage]
    var spinning = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // A never-ending animation keeps XCUITest from ever seeing the app idle, so UI tests get a still frame.
        let animate = spinning && !reduceMotion && !AppEnvironment.isUITesting
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: !animate)) { timeline in
            Canvas { context, size in
                let time = animate ? timeline.date.timeIntervalSinceReferenceDate : 1.5
                OrbView.draw(&context, size: size, time: time, images: images)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }

    private struct Orbiter {
        let image: UIImage
        let center: CGPoint
        let depth: CGFloat
        let side: CGFloat
    }

    static func draw(_ ctx: inout GraphicsContext, size: CGSize, time t: Double, images: [UIImage]) {
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let rx = size.width * 0.46
        let ry = size.height * 0.26
        let radius = min(size.width, size.height) * 0.2 * CGFloat(1 + 0.03 * sin(t * 2))

        var orbiters: [Orbiter] = []
        for (i, image) in images.enumerated() {
            let ring = i % 3
            let r = 1.0 - CGFloat(ring) * 0.17
            let speed = 0.35 - Double(ring) * 0.06
            let angle = Double(i) / Double(max(images.count, 1)) * 2 * Double.pi + t * speed
            let depth = CGFloat(sin(angle))
            let point = CGPoint(x: c.x + CGFloat(cos(angle)) * rx * r,
                                y: c.y + depth * ry * r + CGFloat(ring - 1) * 8)
            orbiters.append(Orbiter(image: image, center: point, depth: depth, side: 22 + 16 * (depth + 1) / 2))
        }
        orbiters.sort { $0.depth < $1.depth }

        // Thumbnails behind the sphere.
        for o in orbiters where o.depth < 0 { drawOrbiter(o, in: ctx) }

        // Rings.
        for k in 0..<3 {
            let scale = 1.06 - CGFloat(k) * 0.14
            let rect = CGRect(x: c.x - rx * scale, y: c.y - ry * scale, width: 2 * rx * scale, height: 2 * ry * scale)
            let tilt = CGFloat(k - 1) * 0.07 + CGFloat(sin(t * 0.3 + Double(k))) * 0.02
            let transform = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: tilt).translatedBy(x: -c.x, y: -c.y)
            ctx.stroke(Path(ellipseIn: rect).applying(transform),
                       with: .color(Theme.glow.opacity(0.4 - Double(k) * 0.1)), lineWidth: 1.4)
        }

        // Glow (a radial gradient: a blur filter every frame is far too expensive) + sphere.
        let glow = CGRect(x: c.x - radius * 1.9, y: c.y - radius * 1.9, width: radius * 3.8, height: radius * 3.8)
        ctx.fill(Path(ellipseIn: glow),
                 with: .radialGradient(Gradient(colors: [Theme.glow.opacity(0.55), Theme.glow.opacity(0)]),
                                       center: c, startRadius: radius * 0.8, endRadius: radius * 1.9))
        let sphere = CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2)
        let gradient = Gradient(colors: [.white,
                                         Color(red: 0.55, green: 0.90, blue: 1.0),
                                         Color(red: 0.20, green: 0.45, blue: 1.0),
                                         Color(red: 0.08, green: 0.15, blue: 0.55)])
        ctx.fill(Path(ellipseIn: sphere),
                 with: .radialGradient(gradient, center: CGPoint(x: c.x - radius * 0.35, y: c.y - radius * 0.4),
                                       startRadius: 0, endRadius: radius * 1.7))
        ctx.draw(Text(Image(systemName: "sparkles"))
                    .font(.system(size: radius * 0.7, weight: .bold))
                    .foregroundColor(.white.opacity(0.9)),
                 at: c)

        // Thumbnails in front.
        for o in orbiters where o.depth >= 0 { drawOrbiter(o, in: ctx) }
    }

    private static func drawOrbiter(_ o: Orbiter, in ctx: GraphicsContext) {
        var layer = ctx
        layer.opacity = 0.45 + 0.55 * Double((o.depth + 1) / 2)
        let square = CGRect(x: o.center.x - o.side / 2, y: o.center.y - o.side / 2, width: o.side, height: o.side)
        layer.draw(Image(uiImage: o.image), in: square)
    }
}
