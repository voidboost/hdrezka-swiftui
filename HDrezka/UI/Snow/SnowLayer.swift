import simd

final class SnowLayer {
    private static let kernel: [Float] = [0.0625, 0.25, 0.375, 0.25, 0.0625]
    private static let relaxReach = 8
    private static let clingSlope: Float = 1.4
    private static let visibleThaw: Float = 0.05

    let opensAtEdges: Bool
    var origin: SIMD2<Float>
    var previousBaseY: Float
    var spill: (left: Float, right: Float) = (0, 0)

    private(set) var heights: [Float]
    private(set) var bed: [Float]
    private(set) var visible: [Bool]
    private(set) var top: Float = 0
    private(set) var bedDepth: Float = 0
    private(set) var isVisible = true
    private(set) var revision = 0

    private let columnWidth = SnowSimulation.columnWidth
    private let depth: Float
    private let phases: (Float, Float)
    private var capacity: [Float] = []
    private var corner: (radius: Float, exponent: Float) = (0, 2)
    private var parity = false
    private var dirtyLower = 0
    private var dirtyUpper = -1
    private var topRevision = -1
    private var renderedRevision = -1
    private var pendingThaw: Float = 0
    private var visibilityKey: SIMD4<Float>?
    private var visibilityOrigin: SIMD2<Float>?

    init(origin: SIMD2<Float>, columns: Int, depth: Float, opensAtEdges: Bool, phases: (Float, Float)) {
        self.origin = origin
        self.depth = depth
        self.opensAtEdges = opensAtEdges
        self.phases = phases
        previousBaseY = origin.y
        heights = Array(repeating: 0, count: columns)
        bed = Array(repeating: 0, count: columns)
        visible = Array(repeating: true, count: columns)
        updateCapacity()
    }

    var count: Int {
        heights.count
    }

    var width: Float {
        Float(heights.count) * columnWidth
    }

    var isChanged: Bool {
        revision != renderedRevision
    }

    func markRendered() {
        renderedRevision = revision
    }

    func index(at x: Float) -> Int? {
        let i = Int(((x - origin.x) / columnWidth).rounded(.down))

        return i >= 0 && i < heights.count ? i : nil
    }

    func clampedIndex(at x: Float) -> Int {
        min(max(Int(((x - origin.x) / columnWidth).rounded(.down)), 0), heights.count - 1)
    }

    func centerX(_ i: Int) -> Float {
        origin.x + (Float(i) + 0.5) * columnWidth
    }

    func floor(_ i: Int) -> Float {
        origin.y + bed[i]
    }

    func surface(_ i: Int) -> Float {
        origin.y + bed[i] + heights[i]
    }

    func fill(_ i: Int) -> Float {
        max(0, 1 - heights[i] / capacity[i])
    }

    func set(_ i: Int, _ height: Float) {
        heights[i] = max(0, height)
        invalidate(i, i)
    }

    func shapeCorners(radius: Float, exponent: Float) {
        guard radius != corner.radius || exponent != corner.exponent else { return }

        corner = (radius, exponent)
        updateBed()
        invalidate(0, heights.count - 1)
    }

    func resize(columns: Int) {
        guard columns != heights.count else { return }

        let old = heights

        heights = (0 ..< columns).map { i in
            guard !old.isEmpty else { return 0 }

            let at = (Float(i) + 0.5) * Float(old.count) / Float(columns) - 0.5
            let lower = min(max(Int(at.rounded(.down)), 0), old.count - 1)
            let upper = min(lower + 1, old.count - 1)

            return old[lower] + (old[upper] - old[lower]) * min(max(at - Float(lower), 0), 1)
        }

        visible = Array(repeating: true, count: columns)
        visibilityKey = nil
        updateCapacity()
        updateBed()
        invalidate(0, columns - 1)
    }

    func updateVisibility(clip: SIMD4<Float>) {
        guard clip != visibilityKey || origin != visibilityOrigin else { return }

        let isInside = origin.y >= clip.y && origin.y <= clip.w

        visibilityKey = clip
        visibilityOrigin = origin
        isVisible = false

        for i in heights.indices {
            let x = centerX(i)

            visible[i] = isInside && x >= clip.x && x <= clip.z
            isVisible = isVisible || visible[i]
        }
    }

    func hide() {
        guard isVisible else { return }

        isVisible = false
        visibilityKey = nil

        for i in visible.indices {
            visible[i] = false
        }
    }

    func refreshTop() {
        guard topRevision != revision else { return }

        topRevision = revision
        top = heights.max() ?? 0
    }

    @discardableResult
    func deposit(_ area: Float, at x: Float) -> Float {
        guard area > 0 else { return 0 }

        let center = Int(((x - origin.x) / columnWidth).rounded(.down)) - Self.kernel.count / 2
        let amount = area / columnWidth
        var missed: Float = 0

        for k in Self.kernel.indices {
            let i = center + k

            if i >= 0, i < heights.count {
                heights[i] += amount * Self.kernel[k]
            } else {
                missed += area * Self.kernel[k]
            }
        }

        if missed < area {
            invalidate(max(center, 0), min(center + Self.kernel.count - 1, heights.count - 1))
        }

        return missed
    }

    func relax(repose: Float, rounding: Float) {
        let count = heights.count

        guard count > 1, top > 0, dirtyLower <= dirtyUpper else { return }

        let lower = max(dirtyLower - Self.relaxReach, 0)
        let upper = min(dirtyUpper + Self.relaxReach, count - 1)

        guard lower < upper else {
            dirtyLower = 0
            dirtyUpper = -1
            return
        }

        let limit = repose * columnWidth
        let steepest = Self.clingSlope * columnWidth
        let forwardFirst = parity
        let spillsLeft = opensAtEdges && lower == 0
        let spillsRight = opensAtEdges && upper == count - 1
        var spilledLeft: Float = 0
        var spilledRight: Float = 0
        var movedLower = Int.max
        var movedUpper = Int.min

        dirtyLower = 0
        dirtyUpper = -1
        parity.toggle()

        heights.withUnsafeMutableBufferPointer { h in
            bed.withUnsafeBufferPointer { b in
                func moved(_ i: Int, _ j: Int) {
                    movedLower = min(movedLower, i)
                    movedUpper = max(movedUpper, j)
                }

                for pass in 0 ..< 6 {
                    let forward = (pass % 2 == 0) == forwardFirst
                    var shifted = false

                    for k in lower ..< upper {
                        let i = forward ? k : upper - 1 - (k - lower)

                        let difference = (b[i] + h[i]) - (b[i + 1] + h[i + 1])
                        let fall = b[i] - b[i + 1]
                        let ahead = limit + min(max(fall, 0), steepest)
                        let behind = limit + min(max(-fall, 0), steepest)

                        if difference > ahead + 0.01 {
                            let transfer = min((difference - ahead) * 0.5, h[i])

                            if transfer > 0 {
                                h[i] -= transfer
                                h[i + 1] += transfer
                                shifted = true
                                moved(i, i + 1)
                            }
                        } else if difference < -behind - 0.01 {
                            let transfer = min((-difference - behind) * 0.5, h[i + 1])

                            if transfer > 0 {
                                h[i + 1] -= transfer
                                h[i] += transfer
                                shifted = true
                                moved(i, i + 1)
                            }
                        }
                    }

                    if spillsLeft, h[0] > limit + 0.01 {
                        let transfer = (h[0] - limit) * 0.5
                        h[0] -= transfer
                        spilledLeft += transfer
                        shifted = true
                        moved(0, 0)
                    }

                    if spillsRight, h[count - 1] > limit + 0.01 {
                        let transfer = (h[count - 1] - limit) * 0.5
                        h[count - 1] -= transfer
                        spilledRight += transfer
                        shifted = true
                        moved(count - 1, count - 1)
                    }

                    if !shifted {
                        break
                    }
                }

                let kinkUpper = min(upper, count - 2)

                guard max(1, lower) < kinkUpper else { return }

                for i in max(1, lower) ..< kinkUpper {
                    let s0 = b[i - 1] + h[i - 1]
                    let s1 = b[i] + h[i]
                    let s2 = b[i + 1] + h[i + 1]
                    let s3 = b[i + 2] + h[i + 2]
                    let kink = (s1 - s2) - 0.5 * ((s0 - s1) + (s2 - s3))

                    guard abs(kink) > 0.02 else { continue }

                    let transfer = kink > 0 ? min(kink * rounding, h[i]) : max(kink * rounding, -h[i + 1])
                    h[i] -= transfer
                    h[i + 1] += transfer

                    if abs(transfer) > 0.003 {
                        moved(i, i + 1)
                    }
                }
            }
        }

        spill.left += spilledLeft * columnWidth
        spill.right += spilledRight * columnWidth

        if movedLower <= movedUpper {
            invalidate(movedLower, movedUpper)
        }
    }

    func thaw(dt: Float, down floor: Float, rate: Float, settle: Float) {
        guard top > 0 else { return }

        var deepest: Float = 0

        heights.withUnsafeMutableBufferPointer { h in
            for i in h.indices where h[i] > 0 {
                let loss = min(h[i], (rate + max(0, h[i] - floor) / settle) * dt)

                h[i] -= loss
                deepest = max(deepest, loss)
            }
        }

        pendingThaw += deepest

        if pendingThaw > Self.visibleThaw || deepest == 0 && pendingThaw > 0 {
            pendingThaw = 0
            revision &+= 1
        }
    }

    func writeSmoothed(into buffer: UnsafeMutablePointer<Float>) {
        let count = heights.count

        heights.withUnsafeBufferPointer { h in
            bed.withUnsafeBufferPointer { b in
                for i in 0 ..< count {
                    buffer[i] = b[i] + 0.25 * h[max(i - 1, 0)] + 0.5 * h[i] + 0.25 * h[min(i + 1, count - 1)]
                }

                (buffer + count).update(from: b.baseAddress!, count: count)
            }
        }
    }

    private func invalidate(_ lower: Int, _ upper: Int) {
        revision &+= 1

        if dirtyLower > dirtyUpper {
            dirtyLower = lower
            dirtyUpper = upper
        } else {
            dirtyLower = min(dirtyLower, lower)
            dirtyUpper = max(dirtyUpper, upper)
        }
    }

    private func updateBed() {
        let (radius, exponent) = corner
        let span = width

        bed = (0 ..< heights.count).map { i in
            guard radius > 0 else { return 0 }

            let x = (Float(i) + 0.5) * columnWidth
            let inset = min(x, span - x)

            guard inset < radius else { return 0 }

            let u = 1 - inset / radius

            return -radius * (1 - pow(max(0, 1 - pow(u, exponent)), 1 / exponent))
        }

        bedDepth = -(bed.min() ?? 0)
    }

    private func updateCapacity() {
        capacity = (0 ..< heights.count).map { i in
            let x = Float(i) * columnWidth
            let drift = 0.12 * sin(x * 0.0105 + phases.0) + 0.07 * sin(x * 0.037 + phases.1)

            return depth * (0.95 + drift)
        }
    }
}
