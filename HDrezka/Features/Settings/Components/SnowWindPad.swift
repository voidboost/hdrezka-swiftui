import SwiftUI

struct SnowWindPad: View {
    private static let space = "SnowWindPad"
    private static let thumbSize: CGFloat = 16
    private static let tickCountR = 4
    private static let tickCountTheta = 8
    private static let tickAffinityRadius = 0.05
    private static let tickAffinityResistance = 0.02
    private static let tickAffinityVelocityThreshold = 150.0

    @Binding var wind: SnowWind
    @Binding var wanders: Bool

    @Environment(\.isEnabled) private var isEnabled

    @State private var isActive = false
    @State private var snappedTick: (r: Double, theta: Double)?

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !wanders)) { _ in
            let shown = wanders ? SnowWind.wandering(at: SnowWind.now) : wind

            GeometryReader { proxy in
                let size = proxy.size
                let thumb = thumbOffset(size, r: shown.strength, theta: theta(of: shown))

                ZStack {
                    Circle()
                        .fill(.primary.opacity(0.06))
                        .overlay {
                            Circle()
                                .strokeBorder(isActive ? AnyShapeStyle(.primary) : AnyShapeStyle(.separator), lineWidth: 1)
                        }

                    ticks
                        .allowsHitTesting(false)

                    Path { path in
                        path.move(to: CGPoint(x: size.width / 2, y: size.height / 2))
                        path.addLine(to: CGPoint(x: size.width / 2 + thumb.width, y: size.height / 2 + thumb.height))
                    }
                    .stroke(.primary.opacity(0.5), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .allowsHitTesting(false)

                    Circle()
                        .fill(.primary)
                        .frame(width: Self.thumbSize, height: Self.thumbSize)
                        .scaleEffect(isActive ? 1.15 : 1)
                        .animation(.easeOut(duration: 0.12), value: isActive)
                        .offset(thumb)
                        .gesture(drag(size), isEnabled: isEnabled)
                }
                .frame(width: size.width, height: size.height)
            }
            .aspectRatio(1, contentMode: .fit)
            .coordinateSpace(.named(Self.space))
        }
        .frame(height: 120)
        .frame(maxWidth: .infinity)
        .opacity(isEnabled ? 1 : 0.5)
        .accessibilityElement()
        .accessibilityLabel(Text("key.snow.wind"))
        .accessibilityValue(wanders ? Text("key.snow.wind.random") : Self.summary(of: wind))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                set(SnowWind(strength: wind.strength + 0.05, direction: wind.direction))
            case .decrement:
                set(SnowWind(strength: wind.strength - 0.05, direction: wind.direction))
            @unknown default:
                break
            }
        }
    }

    static func summary(of wind: SnowWind) -> Text {
        guard wind.strength > 0 else { return Text("key.snow.wind.calm") }

        return Text(verbatim: "\(wind.strength.formatted(.percent.precision(.fractionLength(0)))) \(wind.arrow)")
    }

    private func set(_ next: SnowWind) {
        if wanders {
            wanders = false
        }

        if next != wind {
            wind = next
        }
    }

    private func theta(of wind: SnowWind) -> Double {
        (wind.direction - 90) * .pi / 180
    }

    private func set(r: Double, theta: Double) {
        set(SnowWind(strength: r, direction: theta * 180 / .pi + 90))
    }

    private func radius(_ size: CGSize) -> Double {
        Double(min(size.width, size.height)) / 2
    }

    private func position(_ size: CGSize, location: CGPoint) -> (r: Double, theta: Double)? {
        let radius = radius(size)

        guard radius > 0 else { return nil }

        let dx = Double(location.x - size.width / 2)
        let dy = Double(location.y - size.height / 2)
        let theta = atan2(dy, dx)

        return (min(1, (dx * dx + dy * dy).squareRoot() / radius), theta < 0 ? theta + 2 * .pi : theta)
    }

    private func thumbOffset(_ size: CGSize, r: Double, theta: Double) -> CGSize {
        let radius = radius(size)

        return CGSize(width: radius * r * cos(theta), height: radius * r * sin(theta))
    }

    private func applyTickAffinity(_ point: (r: Double, theta: Double), speed: Double) -> (r: Double, theta: Double) {
        if let snap = snappedTick {
            if distance(point, snap) > Self.tickAffinityRadius + Self.tickAffinityResistance {
                snappedTick = nil
                return point
            }

            return snap
        }

        let nearR = min(max((point.r * Double(Self.tickCountR)).rounded() / Double(Self.tickCountR), 0), 1)
        let step = 2 * Double.pi / Double(Self.tickCountTheta)
        let near = (r: nearR, theta: (point.theta / step).rounded() * step)

        guard distance(point, near) <= Self.tickAffinityRadius, speed <= Self.tickAffinityVelocityThreshold else { return point }

        snappedTick = near

        return near
    }

    private func distance(_ a: (r: Double, theta: Double), _ b: (r: Double, theta: Double)) -> Double {
        let dR = a.r - b.r
        let dTheta = shortestArc(a.theta, b.theta) * a.r

        return (dR * dR + dTheta * dTheta).squareRoot()
    }

    private func shortestArc(_ a: Double, _ b: Double) -> Double {
        let diff = (b - a).truncatingRemainder(dividingBy: 2 * .pi)

        if diff > .pi {
            return diff - 2 * .pi
        }
        if diff < -.pi {
            return diff + 2 * .pi
        }

        return diff
    }

    private func drag(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { drag in
                update(size, drag: drag)
                isActive = true
            }
            .onEnded { drag in
                update(size, drag: drag)
                isActive = false
                snappedTick = nil
            }
    }

    private func update(_ size: CGSize, drag: DragGesture.Value) {
        guard let point = position(size, location: drag.location) else { return }

        let snapped = applyTickAffinity(point, speed: hypot(Double(drag.velocity.width), Double(drag.velocity.height)))

        set(r: snapped.r, theta: snapped.theta)
    }

    private var ticks: some View {
        Canvas { context, size in
            let radius = min(size.width, size.height) / 2
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let lines = GraphicsContext.Shading.style(.primary.opacity(0.1))
            let rings = Self.tickCountR
            let spokes = Self.tickCountTheta

            for ir in 1 ... rings {
                let r = radius * CGFloat(ir) / CGFloat(rings)

                context.stroke(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)), with: lines, lineWidth: 1)
            }

            for it in 0 ..< spokes {
                let theta = 2 * Double.pi * Double(it) / Double(spokes)
                var spoke = Path()

                spoke.move(to: center)
                spoke.addLine(to: CGPoint(x: center.x + radius * cos(theta), y: center.y + radius * sin(theta)))
                context.stroke(spoke, with: lines, lineWidth: 1)
            }

            for ir in 1 ... rings {
                let r = radius * CGFloat(ir) / CGFloat(rings)

                for it in 0 ..< spokes {
                    let theta = 2 * Double.pi * Double(it) / Double(spokes)
                    let isSnapped = snappedTick.map { abs($0.r - Double(ir) / Double(rings)) < 0.001 && abs(shortestArc($0.theta, theta)) < 0.001 } ?? false
                    let dot: CGFloat = isSnapped ? 7 : 4
                    let point = CGPoint(x: center.x + r * cos(theta), y: center.y + r * sin(theta))

                    context.fill(
                        Path(ellipseIn: CGRect(x: point.x - dot / 2, y: point.y - dot / 2, width: dot, height: dot)),
                        with: .style(.primary.opacity(isSnapped ? 0.8 : 0.22)),
                    )
                }
            }
        }
    }
}
