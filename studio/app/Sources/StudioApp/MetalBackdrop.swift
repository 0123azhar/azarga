// GPU backdrop for the main window: a slow, domain-warped aurora drawn by a Metal fragment shader behind the Liquid Glass panels,
// so the glass has living colour to refract. One full-screen triangle, no vertex buffers, rendered at half the backing resolution
// (soft gradients lose nothing; the compositor scales it up) in Display P3 with dithering against banding. It runs at the display's
// full refresh rate (ProMotion included) only while the window is key and visible, follows the pointer, and holds a still frame
// otherwise: zero GPU work when the window is in the background, under Reduce Motion or Low Power Mode, and a flat colour under
// Reduce Transparency or on a Mac without Metal.
import AppKit
import MetalKit
import SwiftUI

struct StudioBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var body: some View {
        if reduceTransparency || BackdropRenderer.shared == nil { Theme.bg.ignoresSafeArea() } else { MetalBackdrop().ignoresSafeArea() }
    }
}

private struct MetalBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> BackdropView { BackdropView() }
    func updateNSView(_ view: BackdropView, context: Context) {}
}

/// Device, queue and pipeline, built once per process. The shader is compiled from source at first use (Metal caches it on disk),
/// which keeps the SwiftPM build free of a separate metallib step.
final class BackdropRenderer {
    static let shared = BackdropRenderer()
    let device: MTLDevice, queue: MTLCommandQueue, pipeline: MTLRenderPipelineState

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        let options = MTLCompileOptions()
        if #available(macOS 15, *) { options.mathMode = .fast }
        let desc = MTLRenderPipelineDescriptor()
        guard let lib = try? device.makeLibrary(source: Self.shader, options: options) else { return nil }
        desc.vertexFunction = lib.makeFunction(name: "backdrop_vertex")
        desc.fragmentFunction = lib.makeFunction(name: "backdrop_fragment")
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: desc) else { return nil }
        (self.device, self.queue, self.pipeline) = (device, queue, pipeline)
    }

    static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct V { float4 pos [[position]]; float2 uv; };
    struct U { float4 a; float4 b; };          // a = (width, height, time, unused), b = (pointer x, pointer y, unused, unused)

    vertex V backdrop_vertex(uint id [[vertex_id]]) {        // one triangle that covers the screen
        float2 p = float2((id << 1) & 2, id & 2);
        V o; o.pos = float4(p * 2 - 1, 0, 1); o.uv = float2(p.x, 1 - p.y); return o;
    }
    static float hash(float2 p) {                            // sine-free hash: stable under fast math
        float3 p3 = fract(float3(p.xyx) * 0.1031); p3 += dot(p3, p3.yzx + 33.33); return fract((p3.x + p3.y) * p3.z);
    }
    static float noise(float2 p) {
        float2 i = floor(p), f = fract(p); f = f * f * (3 - 2 * f);
        return mix(mix(hash(i), hash(i + float2(1, 0)), f.x), mix(hash(i + float2(0, 1)), hash(i + 1), f.x), f.y);
    }
    static float fbm(float2 p) {
        float v = 0, a = 0.5;
        for (int i = 0; i < 5; i++) { v += a * noise(p); p = p * 2.02 + 17.0; a *= 0.5; }
        return v;
    }
    fragment half4 backdrop_fragment(V in [[stage_in]], constant U& u [[buffer(0)]]) {
        float aspect = u.a.x / max(u.a.y, 1.0), t = u.a.z;
        float2 p = float2(in.uv.x * aspect, in.uv.y);
        float2 q = float2(fbm(p * 1.4 + float2(0, t * 0.030)), fbm(p * 1.4 + float2(5.2, -t * 0.025)));
        float n = fbm(p * 1.1 + q * 1.6 + float2(t * 0.020, 0));
        float3 base = float3(0.0745, 0.0745, 0.0784);        // Theme.bg
        float3 blue = float3(0.54, 0.71, 0.97), violet = float3(0.55, 0.40, 0.95), teal = float3(0.30, 0.75, 0.70);
        float3 c = base + smoothstep(0.30, 0.85, n) * 0.30 * mix(blue, violet, q.x) + smoothstep(0.55, 0.95, q.y) * 0.12 * teal;
        c += blue * 0.08 * exp(-5.0 * distance(p, float2(u.b.x * aspect, u.b.y)));          // pointer glow
        c *= 1.0 - 0.35 * pow(length(in.uv - 0.5) * 1.2, 2.0);                                  // vignette
        c += (fract(52.9829189 * fract(dot(in.pos.xy, float2(0.06711056, 0.00583715)))) - 0.5) / 255.0;   // dither
        return half4(half3(c), 1);
    }
    """
}

final class BackdropView: MTKView {
    private var time: Float = 0, last: CFTimeInterval = 0
    private var pointer = SIMD2<Float>(0.5, 0.35)
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init() {
        let r = BackdropRenderer.shared
        super.init(frame: .zero, device: r?.device)
        colorPixelFormat = .bgra8Unorm
        framebufferOnly = true
        autoResizeDrawable = false
        layer?.isOpaque = true
        (layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.displayP3)
        time = Float.random(in: 0...200)                 // a different sky each launch
    }
    required init(coder: NSCoder) { fatalError("not used") }
    deinit { observers.forEach { $0.0.removeObserver($0.1) } }

    override var acceptsFirstResponder: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }     // purely decorative: clicks go to the content above

    override func layout() {
        super.layout()
        let scale = (window?.backingScaleFactor ?? 2) * 0.5
        drawableSize = CGSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
        if isPaused { needsDisplay = true }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach { $0.0.removeObserver($0.1) }
        observers = []
        guard let window else { isPaused = true; return }
        let center = NotificationCenter.default, workspace = NSWorkspace.shared.notificationCenter
        let watch: [(NotificationCenter, Notification.Name, AnyObject?)] = [
            (center, NSWindow.didBecomeKeyNotification, window), (center, NSWindow.didResignKeyNotification, window),
            (center, NSWindow.didChangeOcclusionStateNotification, window), (center, NSWindow.didChangeScreenNotification, window),
            (center, .NSProcessInfoPowerStateDidChange, nil), (workspace, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, nil),
        ]
        observers = watch.map { c, name, object in
            (c, c.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.pace() } })
        }
        pace()
    }

    /// Full refresh rate while someone is looking at the window, a still frame otherwise.
    private func pace() {
        guard let window else { return }
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || ProcessInfo.processInfo.isLowPowerModeEnabled
        preferredFramesPerSecond = window.screen?.maximumFramesPerSecond ?? 60
        let paused = still || !window.isKeyWindow || !window.occlusionState.contains(.visible)
        if !paused && isPaused { last = 0 }
        isPaused = paused
        enableSetNeedsDisplay = paused                   // paused: redraw only on resize/appearance changes
        if paused { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let r = BackdropRenderer.shared, let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let buffer = r.queue.makeCommandBuffer(), let enc = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        let now = CACurrentMediaTime()
        if !isPaused {
            if last > 0 { time += Float(min(now - last, 1.0 / 15)) }        // no jump after a pause
            if let window, bounds.width > 0, bounds.height > 0 {
                let m = convert(window.mouseLocationOutsideOfEventStream, from: nil)
                let target = SIMD2<Float>(Float(m.x / bounds.width), Float(1 - m.y / bounds.height))
                pointer += (target - pointer) * 0.08                          // eased, so the glow trails the pointer
            }
        }
        last = now
        var u = (SIMD4<Float>(Float(drawableSize.width), Float(drawableSize.height), time, 0), SIMD4<Float>(pointer.x, pointer.y, 0, 0))
        enc.setRenderPipelineState(r.pipeline)
        enc.setFragmentBytes(&u, length: MemoryLayout<SIMD4<Float>>.stride * 2, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }
}
