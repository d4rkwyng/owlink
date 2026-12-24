import CoreGraphics
import Foundation
import Metal
import QuartzCore
import simd

/// Draws a `ModelMesh` with Metal, on the Mac and iOS alike. (SceneKit is
/// in maintenance mode, and RealityKit is far more than flat-shaded
/// triangles need.) AppKit and UIKit load Metal anyway, so this adds nothing
/// to launch; the device, shaders and buffers are made with the first model.
///
/// Make it off the main thread; then use it from one thread at a time. It
/// draws only when asked: a model at rest costs nothing.
public final class ModelRenderer: @unchecked Sendable {
    public enum Failure: Error { case noMetal, noMemory }

    private struct Uniforms {
        var viewProjection: simd_float4x4
        var view: simd_float4x4
        /// The model's center, and what scales it to radius 1.
        var fit: SIMD4<Float>
        var color: SIMD4<Float>
    }

    /// Flat shading from the corners themselves (`dfdx`/`dfdy`), lit from
    /// both sides: files with missing or backward normals look right.
    private static let shaders = """
    #include <metal_stdlib>
    using namespace metal;
    struct Uniforms { float4x4 viewProjection; float4x4 view; float4 fit; float4 color; };
    struct Point { float4 position [[position]]; float3 eye; };
    vertex Point model_vertex(uint i [[vertex_id]], const device packed_float3 *p [[buffer(0)]], constant Uniforms &u [[buffer(1)]]) {
        float4 w = float4((float3(p[i]) - u.fit.xyz) * u.fit.w, 1);
        Point o;
        o.position = u.viewProjection * w;
        o.eye = (u.view * w).xyz;
        return o;
    }
    fragment float4 model_fragment(Point in [[stage_in]], constant Uniforms &u [[buffer(1)]]) {
        float3 c = cross(dfdx(in.eye), dfdy(in.eye));
        float3 toEye = normalize(-in.eye);
        float l = length(c);
        float3 n = l > 0 ? c / l : toEye;
        if (dot(n, toEye) < 0) n = -n;
        float key = max(dot(n, normalize(float3(-0.4, 0.7, 0.6))), 0.0);
        float fill = max(dot(n, normalize(float3(0.8, -0.1, 0.5))), 0.0);
        return float4(u.color.rgb * (0.38 + 0.6 * key + 0.25 * fill), 1);
    }
    """

    private static let pixelFormat = MTLPixelFormat.bgra8Unorm
    private static let samples = 4
    /// Where the file has no color.
    static let plainColor = SIMD3<Float>(0.64, 0.71, 0.82)

    /// A color as drawn. Black and white are common filaments: black is
    /// lifted a little, or all its sides would be the same black, and white
    /// lowered, or its top would be lost on a white background.
    static func drawn(_ c: SIMD3<Float>) -> SIMD3<Float> { c + max(0, 0.2 - c.max()) + min(0, 0.85 - c.min()) }

    private let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let pipeline: any MTLRenderPipelineState
    private let depthState: any MTLDepthStencilState
    private let vertices: any MTLBuffer
    private let indices: (any MTLBuffer)?
    private let groups: [ModelMesh.Group]
    private let fit: SIMD4<Float>
    private var targets: (color: any MTLTexture, depth: any MTLTexture)?

    public init(mesh: ModelMesh) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw Failure.noMetal }
        self.device = device
        self.queue = queue
        let library = try device.makeLibrary(source: Self.shaders, options: nil)
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "model_vertex")
        d.fragmentFunction = library.makeFunction(name: "model_fragment")
        d.colorAttachments[0].pixelFormat = Self.pixelFormat
        d.depthAttachmentPixelFormat = .depth32Float
        d.rasterSampleCount = Self.samples
        pipeline = try device.makeRenderPipelineState(descriptor: d)
        let z = MTLDepthStencilDescriptor()
        z.depthCompareFunction = .less
        z.isDepthWriteEnabled = true
        guard let depthState = device.makeDepthStencilState(descriptor: z) else { throw Failure.noMetal }
        self.depthState = depthState
        vertices = try mesh.positions.withUnsafeBytes { try Self.buffer($0, device, queue) }
        indices = mesh.indices.isEmpty ? nil : try mesh.indices.withUnsafeBytes { try Self.buffer($0, device, queue) }
        groups = mesh.groups
        let radius = simd_length(mesh.size) / 2
        fit = SIMD4((mesh.low + mesh.high) / 2, radius > 0 ? 1 / radius : 1)
    }

    /// In the GPU's own memory where that isn't the Mac's (Intel).
    private static func buffer(_ bytes: UnsafeRawBufferPointer, _ device: any MTLDevice, _ queue: any MTLCommandQueue) throws -> any MTLBuffer {
        guard let base = bytes.baseAddress, bytes.count <= device.maxBufferLength,
              let shared = device.makeBuffer(bytes: base, length: bytes.count, options: .storageModeShared) else { throw Failure.noMemory }
        guard !device.hasUnifiedMemory, let own = device.makeBuffer(length: bytes.count, options: .storageModePrivate),
              let commands = queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder() else { return shared }
        blit.copy(from: shared, sourceOffset: 0, to: own, destinationOffset: 0, size: bytes.count)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        return commands.status == .completed ? own : shared
    }

    /// Sets a view's layer up for `draw(in:)`.
    public func prepare(_ layer: CAMetalLayer) {
        layer.device = device
        layer.pixelFormat = Self.pixelFormat
        layer.framebufferOnly = true
        // Shown with the window's own changes, so a resize doesn't wobble.
        layer.presentsWithTransaction = true
    }

    /// One frame at the layer's `drawableSize`. False when the system has
    /// nothing to draw into right now.
    @discardableResult
    public func draw(in layer: CAMetalLayer, camera: ModelCamera, background: SIMD3<Float>) -> Bool {
        guard layer.drawableSize.width >= 1, layer.drawableSize.height >= 1, let drawable = layer.nextDrawable(),
              let commands = encode(to: drawable.texture, camera: camera, background: background) else { return false }
        commands.commit()
        commands.waitUntilScheduled()
        drawable.present()
        return true
    }

    /// The picture as an image, for the checks and tests.
    public func image(width: Int, height: Int, camera: ModelCamera, background: SIMD3<Float>) -> CGImage? {
        guard (1...8192).contains(width), (1...8192).contains(height) else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.pixelFormat, width: width, height: height, mipmapped: false)
        d.usage = .renderTarget
        d.storageMode = .private
        let row = (width * 4 + 255) & ~255
        guard let texture = device.makeTexture(descriptor: d), let out = device.makeBuffer(length: row * height, options: .storageModeShared),
              let commands = encode(to: texture, camera: camera, background: background), let blit = commands.makeBlitCommandEncoder() else { return nil }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: out, destinationOffset: 0, destinationBytesPerRow: row, destinationBytesPerImage: row * height)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed, let provider = CGDataProvider(data: Data(bytes: out.contents(), count: row * height) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue).union(.byteOrder32Little)
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row, space: space, bitmapInfo: info,
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private func encode(to texture: any MTLTexture, camera: ModelCamera, background: SIMD3<Float>) -> (any MTLCommandBuffer)? {
        let w = texture.width, h = texture.height
        if targets == nil || targets!.color.width != w || targets!.color.height != h {
            guard let c = target(Self.pixelFormat, w, h), let z = target(.depth32Float, w, h) else { return nil }
            targets = (c, z)
        }
        guard let targets, let commands = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = targets.color
        pass.colorAttachments[0].resolveTexture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(background.x), green: Double(background.y), blue: Double(background.z), alpha: 1)
        pass.depthAttachment.texture = targets.depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 1
        guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        let m = camera.matrices(aspect: Float(w) / Float(h))
        var u = Uniforms(viewProjection: m.projection * m.view, view: m.view, fit: fit, color: .zero)
        e.setRenderPipelineState(pipeline)
        e.setDepthStencilState(depthState)
        e.setVertexBuffer(vertices, offset: 0, index: 0)
        for g in groups {
            u.color = SIMD4(Self.drawn(g.color ?? Self.plainColor), 1)
            e.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            if let indices {
                e.drawIndexedPrimitives(type: .triangle, indexCount: g.count, indexType: .uint32, indexBuffer: indices,
                                        indexBufferOffset: g.start * MemoryLayout<UInt32>.stride)
            } else {
                e.drawPrimitives(type: .triangle, vertexStart: g.start, vertexCount: g.count)
            }
        }
        e.endEncoding()
        return commands
    }

    private func target(_ format: MTLPixelFormat, _ w: Int, _ h: Int) -> (any MTLTexture)? {
        let d = MTLTextureDescriptor()
        d.textureType = .type2DMultisample
        d.pixelFormat = format
        d.width = w
        d.height = h
        d.sampleCount = Self.samples
        d.usage = .renderTarget
        d.storageMode = .private
        #if !targetEnvironment(simulator)
        if device.supportsFamily(.apple1) { d.storageMode = .memoryless }
        #endif
        return device.makeTexture(descriptor: d)
    }
}
