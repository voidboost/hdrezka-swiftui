import Defaults
import Foundation

struct SnowWind: Equatable, Codable, Defaults.Serializable {
    static let calm = SnowWind(strength: 0, direction: 90)

    let strength: Double
    let direction: Double

    init(strength: Double, direction: Double) {
        let degrees = direction.truncatingRemainder(dividingBy: 360)

        self.strength = min(max(strength, 0), 1)
        self.direction = degrees < 0 ? degrees + 360 : degrees
    }

    init(vector: SIMD2<Double>) {
        self.init(strength: (vector.x * vector.x + vector.y * vector.y).squareRoot(), direction: atan2(vector.x, vector.y) * 180 / .pi)
    }

    var vector: SIMD2<Float> {
        let angle = direction * .pi / 180

        return SIMD2(Float(strength * sin(angle)), Float(strength * cos(angle)))
    }

    var arrow: String {
        let arrows = ["↑", "↗", "→", "↘", "↓", "↙", "←", "↖"]

        return arrows[Int((direction + 22.5) / 45) % arrows.count]
    }
}

extension SnowWind {
    private static let wanderPeriod = 45.0
    private static let seed = UInt64.random(in: 1 ... UInt64.max)

    static var now: Double {
        ProcessInfo.processInfo.systemUptime
    }

    static func wandering(at time: Double) -> SnowWind {
        let k = Int64((time / wanderPeriod).rounded(.down))
        let into = time - Double(k) * wanderPeriod
        let from = target(k - 1)
        let to = target(k)
        let t = min(1, into / (12 + 8 * unit(k, 5)))
        let ease = t * t * t * (t * (6 * t - 15) + 10)
        let gusts = 1 + 0.12 * sin(time * 0.83) * sin(time * 0.29 + 1.3)

        return SnowWind(vector: (from + (to - from) * ease) * gusts)
    }

    private static func target(_ k: Int64) -> SIMD2<Double> {
        let roll = unit(k, 0)
        let strength = roll < 0.2 ? 0.03 + 0.12 * unit(k, 1) : roll < 0.75 ? 0.2 + 0.3 * unit(k, 1) : 0.55 + 0.3 * unit(k, 1)
        let side: Double = unit(Int64((Double(k) / 3).rounded(.down)), 2) < 0.5 ? 1 : -1
        let tilt = (unit(k, 3) < 0.8 ? 30.0 : 70.0) * (2 * unit(k, 4) - 1)
        let angle = (90 + tilt) * .pi / 180

        return SIMD2(side * strength * sin(angle), strength * cos(angle))
    }

    private static func unit(_ k: Int64, _ salt: UInt64) -> Double {
        var z = seed &+ UInt64(bitPattern: k) &* 0x9E37_79B9_7F4A_7C15 &+ salt &* 0xD1B5_4A32_D192_ED03
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31

        return Double(z >> 11) / Double(UInt64(1) << 53)
    }
}
