import AppKit
import Metal
import QuartzCore
import SwiftUI

/// Direct `CAMetalLayer`-backed `NSView` for zero-latency frame presentation.
final class MetalLayerHostView: NSView, @preconcurrency CAMetalDisplayLinkDelegate {
    var onDoubleClick: (() -> Void)?
    var onPointerActivity: (() -> Void)?
    var onNotchFractionChange: ((Float) -> Void)?

    private var trackingArea: NSTrackingArea?
    private var displayLink: CAMetalDisplayLink?
    private weak var displayLinkRenderer: MetalVideoRenderer?
    private weak var renderer: MetalVideoRenderer?
    private var displayPaced = false
    private var headroomTimer: Timer?
    var onHeadroomChange: ((Float) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func makeBackingLayer() -> CALayer {
        let metalLayer = CAMetalLayer()
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.maximumDrawableCount = 2
        metalLayer.displaySyncEnabled = false
        metalLayer.presentsWithTransaction = false
        metalLayer.backgroundColor = NSColor.black.cgColor
        return metalLayer
    }

    var metalLayer: CAMetalLayer? {
        layer as? CAMetalLayer
    }

    override func layout() {
        super.layout()
        updateDrawableSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateDrawableSize()
        updateDisplayLink()
        updateHeadroomPolling()
    }

    /// EDR headroom changes with display brightness and has no notification, so sample it.
    private func updateHeadroomPolling() {
        headroomTimer?.invalidate()
        headroomTimer = nil
        guard window != nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reportHeadroom() }
        }
        RunLoop.main.add(timer, forMode: .common)
        headroomTimer = timer
        reportHeadroom()
    }

    private func reportHeadroom() {
        onHeadroomChange?(Float(window?.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1))
    }

    func configureDisplayLink(renderer: MetalVideoRenderer?, enabled: Bool) {
        if self.renderer !== renderer {
            tearDownDisplayLink()
            self.renderer = renderer
        }
        displayPaced = enabled
        updateDisplayLink()
    }

    private func tearDownDisplayLink() {
        guard displayLink != nil else { return }
        displayLink?.invalidate()
        displayLink = nil
        displayLinkRenderer?.setDisplayLinkActive(false)
        displayLinkRenderer = nil
    }

    private func updateDisplayLink() {
        guard displayPaced, window != nil, renderer != nil, let metalLayer else {
            tearDownDisplayLink()
            return
        }
        guard displayLink == nil else { return }
        let link = CAMetalDisplayLink(metalLayer: metalLayer)
        link.delegate = self
        link.add(to: .main, forMode: .common)
        displayLink = link
        displayLinkRenderer = renderer
        renderer?.setDisplayLinkActive(true)
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        guard let rate = window?.screen?.maximumFramesPerSecond, rate > 0 else { return }
        // Pin the link to the display's full rate. With any slack, macOS slows it to match what was last
        // presented, and the output can then never climb back. Checked here because the window can move
        // to another screen.
        if link.preferredFrameRateRange.minimum != Float(rate) {
            link.preferredFrameRateRange = CAFrameRateRange(
                minimum: Float(rate), maximum: Float(rate), preferred: Float(rate)
            )
        }
        renderer?.presentDisplayFrame(
            drawable: update.drawable,
            timestamp: update.targetTimestamp,
            displayRate: Double(rate)
        )
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        onPointerActivity?()
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        onPointerActivity?()
        if event.clickCount == 2 {
            onDoubleClick?()
        }
    }

    private func updateDrawableSize() {
        guard let metalLayer else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        metalLayer.contentsScale = scale
        let width = max(1, (bounds.width * scale).rounded())
        let height = max(1, (bounds.height * scale).rounded())
        let targetSize = CGSize(width: width, height: height)
        if metalLayer.drawableSize != targetSize {
            metalLayer.drawableSize = targetSize
        }
        if let screen = window?.screen ?? NSScreen.main, bounds.height > 1 {
            let notchHeight = screen.safeAreaInsets.top
            let fraction = Float(notchHeight / bounds.height)
            onNotchFractionChange?(fraction)
        } else {
            onNotchFractionChange?(0)
        }
    }
}

struct MetalVideoView: NSViewRepresentable {
    let renderer: MetalVideoRenderer?
    let displayPaced: Bool
    var onDoubleClick: () -> Void
    var onPointerActivity: () -> Void

    func makeNSView(context: Context) -> MetalLayerHostView {
        let view = MetalLayerHostView(frame: .zero)
        if let metalLayer = view.metalLayer, let renderer {
            metalLayer.device = renderer.device
            renderer.attach(layer: metalLayer)
        }
        view.onDoubleClick = onDoubleClick
        view.onPointerActivity = onPointerActivity
        view.onNotchFractionChange = { [weak renderer] fraction in
            renderer?.setTopNotchFraction(fraction)
        }
        view.onHeadroomChange = { [weak renderer] headroom in
            renderer?.setEDRHeadroom(headroom)
        }
        view.configureDisplayLink(renderer: renderer, enabled: displayPaced)
        return view
    }

    func updateNSView(_ nsView: MetalLayerHostView, context: Context) {
        nsView.onDoubleClick = onDoubleClick
        nsView.onPointerActivity = onPointerActivity
        nsView.onNotchFractionChange = { [weak renderer] fraction in
            renderer?.setTopNotchFraction(fraction)
        }
        nsView.onHeadroomChange = { [weak renderer] headroom in
            renderer?.setEDRHeadroom(headroom)
        }
        if let metalLayer = nsView.metalLayer, let renderer {
            if metalLayer.device == nil {
                metalLayer.device = renderer.device
            }
            renderer.attach(layer: metalLayer)
        }
        nsView.configureDisplayLink(renderer: renderer, enabled: displayPaced)
    }

    static func dismantleNSView(_ nsView: MetalLayerHostView, coordinator: ()) {
        nsView.onDoubleClick = nil
        nsView.onPointerActivity = nil
        nsView.onHeadroomChange = nil
        nsView.configureDisplayLink(renderer: nil, enabled: false)
    }
}
