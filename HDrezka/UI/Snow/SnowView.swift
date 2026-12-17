import Defaults
import MetalKit
import SwiftUI

private struct SnowUniforms {
    var viewSize: SIMD2<Float>
    var origin: SIMD2<Float> = .zero
    var columnWidth: Float
    var columnCount: Int32 = 0
    var time: Float
    var scale: Float
    var dark: Float
    var pileTop: Float = 0
    var pileBottom: Float = 0
    var surfaceWidth: Float = 0
    var cornerRadius: Float = 0
    var ledge: Float = 0
    var cornerExponent: Float = 2
}

final class SnowMetalView: MTKView {
    private struct Pipelines {
        let sprite: MTLRenderPipelineState
        let pile: MTLRenderPipelineState
    }

    private static let framesInFlight = 3
    private static let refreshInterval: CFTimeInterval = 0.1
    private static var pipelines: [UInt64: Pipelines] = [:]

    var snowSurfaces: SnowSurfaces?
    var onIdle: (() -> Void)?

    var configuration: SnowSimulation.Configuration {
        get { simulation.configuration }
        set {
            guard newValue != simulation.configuration else { return }

            simulation.configuration = newValue
            isIdle = false
            needsRefresh = true
            updatePause()
        }
    }

    private let simulation = SnowSimulation()
    private let semaphore = DispatchSemaphore(value: framesInFlight)
    private let epoch = CACurrentMediaTime()
    private var queue: MTLCommandQueue?
    private var pipelines: Pipelines?
    private var spriteBuffers: [MTLBuffer] = []
    private var heightBuffers: [MTLBuffer] = []
    private var spriteCapacity = 0
    private var heightCapacity = 0
    private var slot = 0
    private var lastTime: CFTimeInterval = 0
    private var lastRender: CFTimeInterval = 0
    private var lastDark: Float = -1
    private var needsRefresh = true
    private var isIdle = false
    private var observations: [Task<Void, Never>] = []

    init() {
        super.init(frame: .zero, device: MTLCreateSystemDefaultDevice())
        setup()
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        layer?.isOpaque = false
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        autoResizeDrawable = false
        preferredFramesPerSecond = 60

        if device == nil {
            device = MTLCreateSystemDefaultDevice()
        }

        guard let device else { return }

        queue = device.makeCommandQueue()
        pipelines = Self.pipelines(for: device, pixelFormat: colorPixelFormat)
    }

    private static func pipelines(for device: MTLDevice, pixelFormat: MTLPixelFormat) -> Pipelines? {
        if let pipelines = pipelines[device.registryID] {
            return pipelines
        }

        guard let library = device.makeDefaultLibrary(),
              let sprite = makePipeline(device: device, library: library, pixelFormat: pixelFormat, vertex: "snowSpriteVertex", fragment: "snowSpriteFragment"),
              let pile = makePipeline(device: device, library: library, pixelFormat: pixelFormat, vertex: "snowPileVertex", fragment: "snowPileFragment")
        else { return nil }

        let built = Pipelines(sprite: sprite, pile: pile)
        pipelines[device.registryID] = built

        return built
    }

    private static func makePipeline(device: MTLDevice, library: MTLLibrary, pixelFormat: MTLPixelFormat, vertex: String, fragment: String) -> MTLRenderPipelineState? {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: vertex)
        descriptor.fragmentFunction = library.makeFunction(name: fragment)

        guard let attachment = descriptor.colorAttachments[0] else { return nil }

        attachment.pixelFormat = pixelFormat
        attachment.isBlendingEnabled = true
        attachment.sourceRGBBlendFactor = .one
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha

        return try? device.makeRenderPipelineState(descriptor: descriptor)
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)

        updateDrawableSize()
        simulation.resize(width: Float(newSize.width), height: Float(newSize.height))
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()

        updateDrawableSize()
    }

    private func updateDrawableSize() {
        let scale = window?.backingScaleFactor ?? 2

        drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        needsRefresh = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()

        observations.forEach { $0.cancel() }
        observations.removeAll()

        guard let window else { return }

        let occlusionChanges = NotificationCenter.default.notifications(named: NSWindow.didChangeOcclusionStateNotification, object: window)

        updatePause()

        observations.append(Task { [weak self] in
            for await _ in occlusionChanges {
                self?.updatePause()
            }
        })
    }

    private func updatePause() {
        let isVisible = window?.occlusionState.contains(.visible) ?? false

        let isRunning = isVisible && !isIdle

        if isPaused, isRunning {
            lastTime = 0
            needsRefresh = true
        }

        isPaused = !isRunning
    }

    override func draw(_: NSRect) {
        guard let queue, let pipelines, simulation.width > 0 else { return }

        let now = CACurrentMediaTime()
        let dt = lastTime > 0 ? Float(min(now - lastTime, 0.05)) : 1 / 60
        lastTime = now

        simulation.updateSurfaces(snowSurfaces, canvas: snowSurfaces?.canvas ?? .zero)

        let isChanged = simulation.step(dt: dt)

        updateFrameRate()
        reserve(sprites: simulation.spriteCount, columns: simulation.columnCount)

        guard spriteBuffers.count == Self.framesInFlight, heightBuffers.count == Self.framesInFlight else { return }

        let dark: Float = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 1 : 0
        let isAppearanceChanged = dark != lastDark
        let drawsWindow = isChanged || isAppearanceChanged || needsRefresh || now - lastRender >= Self.refreshInterval

        lastDark = dark
        semaphore.wait()

        guard let commandBuffer = queue.makeCommandBuffer() else {
            semaphore.signal()
            return
        }

        let index = slot % Self.framesInFlight
        slot += 1

        let heightBuffer = heightBuffers[index]
        let uniforms = SnowUniforms(
            viewSize: SIMD2(simulation.width, simulation.height),
            columnWidth: SnowSimulation.columnWidth,
            time: Float((now - epoch).truncatingRemainder(dividingBy: 1000)),
            scale: Float(drawableSize.width / max(bounds.width, 1)),
            dark: dark,
        )
        var ledgeOffset = 0

        if drawsWindow, let pass = currentRenderPassDescriptor, let drawable = currentDrawable, let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
            ledgeOffset = drawWindow(into: encoder, pipelines: pipelines, sprites: spriteBuffers[index], heights: heightBuffer, uniforms: uniforms)
            encoder.endEncoding()
            commandBuffer.present(drawable)
            lastRender = now
            needsRefresh = false
        }

        drawLedges(into: commandBuffer, pipeline: pipelines.pile, heights: heightBuffer, offset: ledgeOffset, uniforms: uniforms, isAppearanceChanged: isAppearanceChanged)
        commandBuffer.addCompletedHandler(Self.completion(signaling: semaphore))
        commandBuffer.commit()

        if simulation.isIdle {
            isIdle = true
            updatePause()
            onIdle?()
        }
    }

    private func drawWindow(into encoder: MTLRenderCommandEncoder, pipelines: Pipelines, sprites spriteBuffer: MTLBuffer, heights heightBuffer: MTLBuffer, uniforms: SnowUniforms) -> Int {
        let heights = heightBuffer.contents().bindMemory(to: Float.self, capacity: heightCapacity)
        let sprites = simulation.writeSprites(into: spriteBuffer.contents().bindMemory(to: SnowSprite.self, capacity: spriteCapacity), capacity: spriteCapacity)
        let ground = simulation.writeGround(into: heights, capacity: heightCapacity)

        if let ground {
            var pile = uniforms
            pile.origin = ground.origin
            pile.columnCount = Int32(ground.count)
            pile.pileTop = ground.top + 2
            pile.pileBottom = ground.bottom

            encodePile(into: encoder, pipeline: pipelines.pile, uniforms: pile, heights: heightBuffer, offset: 0)
        }

        if sprites > 0 {
            var uniforms = uniforms

            encoder.setRenderPipelineState(pipelines.sprite)
            encoder.setVertexBuffer(spriteBuffer, offset: 0, index: 0)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<SnowUniforms>.stride, index: 1)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SnowUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: sprites)
        }

        return (ground?.count ?? 0) * 2
    }

    private func drawLedges(into commandBuffer: MTLCommandBuffer, pipeline: MTLRenderPipelineState, heights: MTLBuffer, offset: Int, uniforms: SnowUniforms, isAppearanceChanged: Bool) {
        guard let device, let ledges = snowSurfaces?.ledges.values else { return }

        let headroom = SnowSimulation.headroom
        let values = heights.contents().bindMemory(to: Float.self, capacity: heightCapacity)
        var offset = offset

        for ledge in ledges {
            guard let view = ledge.view,
                  let layer = simulation.layer(for: ledge),
                  layer.isVisible,
                  view.needsRedraw || isAppearanceChanged || layer.isChanged,
                  view.bounds.width > 0,
                  offset + layer.count * 2 <= heightCapacity
            else { continue }

            if view.metalLayer.device == nil {
                view.metalLayer.device = device
            }

            guard let drawable = view.metalLayer.nextDrawable() else { continue }

            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = drawable.texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[0].storeAction = .store

            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { continue }

            if layer.top > 0.05 {
                let cornerRadius = Float(ledge.surface?.cornerRadius ?? 0)
                var uniforms = uniforms
                uniforms.viewSize = SIMD2(Float(view.bounds.width), Float(view.bounds.height))
                uniforms.origin = SIMD2(0, cornerRadius)
                uniforms.columnCount = Int32(layer.count)
                uniforms.scale = Float(view.metalLayer.contentsScale)
                uniforms.pileTop = headroom
                uniforms.pileBottom = -cornerRadius
                uniforms.surfaceWidth = Float(view.bounds.width)
                uniforms.cornerRadius = cornerRadius
                uniforms.cornerExponent = Float(ledge.surface?.cornerExponent ?? 2)
                uniforms.ledge = 1

                layer.writeSmoothed(into: values + offset)
                encodePile(into: encoder, pipeline: pipeline, uniforms: uniforms, heights: heights, offset: offset)

                offset += layer.count * 2
            }

            encoder.endEncoding()
            commandBuffer.present(drawable)
            view.needsRedraw = false
            layer.markRendered()
        }
    }

    private func encodePile(into encoder: MTLRenderCommandEncoder, pipeline: MTLRenderPipelineState, uniforms: SnowUniforms, heights: MTLBuffer, offset: Int) {
        var uniforms = uniforms

        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<SnowUniforms>.stride, index: 0)
        encoder.setFragmentBuffer(heights, offset: offset * MemoryLayout<Float>.stride, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SnowUniforms>.stride, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    private func updateFrameRate() {
        let fastest = window?.screen?.maximumFramesPerSecond ?? 60
        let frameRate = switch simulation.pace {
        case .calm:
            30
        case .lively:
            min(60, fastest)
        case .interactive:
            fastest
        }

        if preferredFramesPerSecond != frameRate {
            preferredFramesPerSecond = frameRate
        }
    }

    private nonisolated static func completion(signaling semaphore: DispatchSemaphore) -> MTLCommandBufferHandler {
        { _ in semaphore.signal() }
    }

    private func reserve(sprites: Int, columns: Int) {
        guard let device else { return }

        if sprites > spriteCapacity || spriteBuffers.isEmpty {
            spriteCapacity = max(1024, sprites * 3 / 2)
            spriteBuffers = makeBuffers(device: device, length: spriteCapacity * MemoryLayout<SnowSprite>.stride)
        }

        if columns > heightCapacity || heightBuffers.isEmpty {
            heightCapacity = max(1024, columns * 3 / 2)
            heightBuffers = makeBuffers(device: device, length: heightCapacity * MemoryLayout<Float>.stride)
        }
    }

    private func makeBuffers(device: MTLDevice, length: Int) -> [MTLBuffer] {
        (0 ..< Self.framesInFlight).compactMap { _ in
            device.makeBuffer(length: length, options: [.storageModeShared, .cpuCacheModeWriteCombined])
        }
    }
}

private struct SnowMetalViewRepresentable: NSViewRepresentable {
    let snowSurfaces: SnowSurfaces?
    let configuration: SnowSimulation.Configuration
    let onIdle: () -> Void

    func makeNSView(context _: Context) -> SnowMetalView {
        let view = SnowMetalView()
        view.snowSurfaces = snowSurfaces
        view.configuration = configuration
        view.onIdle = onIdle

        return view
    }

    func updateNSView(_ view: SnowMetalView, context _: Context) {
        view.snowSurfaces = snowSurfaces
        view.configuration = configuration
        view.onIdle = onIdle
    }
}

struct SnowView: View {
    let snowSurfaces: SnowSurfaces?
    let isEnabled: Bool
    let onIdle: () -> Void

    @Default(.snowIntensity) private var snowIntensity
    @Default(.snowFallingOpacity) private var snowFallingOpacity
    @Default(.snowWind) private var snowWind
    @Default(.snowWindRandom) private var snowWindRandom
    @Default(.snowAccumulates) private var snowAccumulates
    @Default(.snowMelts) private var snowMelts

    private var configuration: SnowSimulation.Configuration {
        SnowSimulation.Configuration(
            intensity: Float(snowIntensity),
            fallingOpacity: Float(snowFallingOpacity),
            wind: snowWind,
            windWanders: snowWindRandom,
            accumulates: snowAccumulates,
            melts: snowMelts,
            isEnabled: isEnabled,
        )
    }

    var body: some View {
        SnowMetalViewRepresentable(snowSurfaces: snowSurfaces, configuration: configuration, onIdle: onIdle)
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { frame in
                snowSurfaces?.canvas = frame
            }
    }
}
