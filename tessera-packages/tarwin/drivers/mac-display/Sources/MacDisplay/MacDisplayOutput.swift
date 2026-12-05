import AppKit
import HostedMetalGPU
import Metal
import QuartzCore
import Synchronization

public struct MacDisplayTiming: Sendable {
  public let output, generation: UInt64
  public let deadline, targetPresentation: UInt64
}

/// One input event delivered in the scanout view's own coordinate system.
/// `extent` is the view size in points and `location` is already converted
/// from window coordinates, so an output embedded away from the window origin
/// does not shift absolute pointer positions.
@MainActor
public struct MacDisplayInputEvent {
  public let event: NSEvent
  public let extent: CGSize
  public let location: CGPoint

  public init(event: NSEvent, extent: CGSize, location: CGPoint) {
    self.event = event
    self.extent = extent
    self.location = location
  }
}

public typealias MacDisplayInputHandler = @MainActor (MacDisplayInputEvent) -> Void
public typealias MacDisplayFocusHandler = @MainActor (Bool) -> Void

@MainActor
public protocol MacDisplayTransport: AnyObject {
  func modeChanged(_ mode: HostedOutputMode)
  func outputRemoved(_ output: UInt64, generation: UInt64)
  func timing(_ update: MacDisplayTiming)
  func presentationFinished(_ result: HostedPresentation)
}

enum MacDisplayFrameReception {
  case accepted, duplicate, rejected
}

/// Metal invokes schedule-time presentation callbacks off the caller's actor,
/// so drawable implementations already have to tolerate cross-thread `present`
/// calls. This box makes that externally imposed invariant explicit when the
/// Mosaic path deliberately defers the same call to completion.
private struct UncheckedSendableDrawable: @unchecked Sendable {
  let value: any MTLDrawable
}

/// The output generation visible to Metal's completion callback thread. Zero
/// is never a live scanout generation, so it also means the output stopped.
final class ScanoutGeneration: @unchecked Sendable {
  private let value = Atomic<UInt64>(0)

  func store(_ generation: UInt64) {
    value.store(generation, ordering: .releasing)
  }

  func isLive(_ generation: UInt64) -> Bool {
    generation != 0 && value.load(ordering: .acquiring) == generation
  }
}

@MainActor
public final class MacDisplayOutput: NSObject, @preconcurrency CAMetalDisplayLinkDelegate {
  public let id: UInt64
  public let layer: CAMetalLayer
  public private(set) var mode: HostedOutputMode?
  var inspectDrawable: ((any MTLBlitCommandEncoder, any MTLTexture) -> Void)?
  private let queue: any MTLCommandQueue
  private weak var transport: (any MacDisplayTransport)?
  private var link: CAMetalDisplayLink?
  private var pending: HostedOutputFrame?
  private lazy var presentation = PresentationTracker { [weak self] result in
    self?.transport?.presentationFinished(result)
  }
  public private(set) var generation: UInt64
  private var highestSerial: UInt64 = 0
  let scanoutGeneration = ScanoutGeneration()
  private weak var hostedView: OutputView?
  /// Trusted host input binding. The scanout view consumes the events it
  /// forwards while this is installed. `MacDisplayInputBridge` owns the HID
  /// use of this hook; a host installing it directly owns focus translation.
  public var inputHandler: MacDisplayInputHandler?
  public var focusHandler: MacDisplayFocusHandler?
  public private(set) var inputFocused = false

  public init?(
    id: UInt64, device: any MTLDevice, transport: any MacDisplayTransport,
    initialGeneration: UInt64 = 0
  ) {
    guard id > 0, let queue = device.makeCommandQueue() else { return nil }
    self.id = id
    self.queue = queue
    self.transport = transport
    generation = initialGeneration
    layer = CAMetalLayer()
    layer.device = device
    layer.pixelFormat = .bgra8Unorm
    layer.framebufferOnly = false
    layer.isOpaque = true
    super.init()
    if let transport = self.transport, let registry = transport as? MacDisplayOutputRegistry {
      registry.registerOutput(self)
    }
  }

  public func makeView() -> NSView {
    let view = OutputView(output: self)
    hostedView = view
    return view
  }

  func refreshMode() { hostedView?.refreshMode() }

  public func start() {
    guard link == nil else { return }
    let displayLink = CAMetalDisplayLink(metalLayer: layer)
    displayLink.delegate = self
    displayLink.preferredFrameLatency = 2
    displayLink.add(to: .main, forMode: .common)
    link = displayLink
    hostedView?.synchronizeInputFocus()
  }

  public func stop() {
    updateInputFocus(false)
    link?.invalidate()
    link = nil
    guard let mode else { return }
    scanoutGeneration.store(0)
    self.mode = nil
    discardStaleFrames()
    transport?.outputRemoved(id, generation: mode.generation)
  }

  @discardableResult
  public func updateMode(width: Int, height: Int, scale: Double, refreshHz: Int) -> Bool {
    updateMode(width: width, height: height, scale: scale, refreshHz: refreshHz, force: false)
  }

  @discardableResult
  private func updateMode(
    width: Int, height: Int, scale: Double, refreshHz: Int, force: Bool
  ) -> Bool {
    if !force, let mode, mode.width == width, mode.height == height, mode.scale == scale,
      mode.refreshHz == refreshHz
    {
      return true
    }
    guard generation < .max, let next = HostedOutputMode(
      output: id, generation: generation + 1, width: width, height: height,
      scale: scale, refreshHz: refreshHz)
    else { return false }
    generation = next.generation
    highestSerial = 0
    scanoutGeneration.store(next.generation)
    mode = next
    layer.contentsScale = scale
    layer.drawableSize = CGSize(width: width, height: height)
    discardStaleFrames()
    transport?.modeChanged(next)
    return true
  }

  /// Advance a replacement output past the driver-owned generation seed and
  /// republish the unchanged physical mode. The remote driver remains the
  /// authority when a reattached object initially repeats a retired generation.
  func reseedForTransport(minimumGeneration: UInt64) {
    guard minimumGeneration < .max, generation <= minimumGeneration else { return }
    generation = minimumGeneration
    guard let mode else { return }
    _ = updateMode(
      width: mode.width, height: mode.height, scale: mode.scale, refreshHz: mode.refreshHz,
      force: true)
  }

  func receiveForTransport(_ frame: HostedOutputFrame) -> MacDisplayFrameReception {
    if pending?.id == frame.id || presentation.inFlight == frame.id { return .duplicate }
    guard let mode, frame.id.output == id, frame.id.generation == mode.generation,
      frame.id.serial > highestSerial, pending == nil, presentation.inFlight == nil,
      frame.surface.width == mode.width, frame.surface.height == mode.height,
      frame.surface.pixelFormat == 0x42475241, frame.surface.planeCount == 0,
      frame.surface.bytesPerElement == 4
    else { return .rejected }
    highestSerial = frame.id.serial
    pending = frame
    return .accepted
  }

  @discardableResult
  public func receive(_ frame: HostedOutputFrame) -> Bool {
    let reception = receiveForTransport(frame)
    if reception == .rejected { transport?.presentationFinished(.discarded(frame.id)) }
    return reception == .accepted
  }

  public func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
    guard link === self.link, let mode else { return }
    if let deadline = Self.hostTicks(update.targetTimestamp),
      let presentation = Self.hostTicks(update.targetPresentationTimestamp)
    {
      transport?.timing(
        MacDisplayTiming(
          output: id, generation: mode.generation, deadline: deadline,
          targetPresentation: presentation))
    }
    guard self.mode == mode, let frame = pending else { return }
    let drawable = update.drawable
    guard drawable.texture.width == mode.width, drawable.texture.height == mode.height
    else { return }
    pending = nil
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm, width: mode.width, height: mode.height, mipmapped: false)
    descriptor.storageMode = .shared
    guard let source = queue.device.makeTexture(descriptor: descriptor, iosurface: frame.surface, plane: 0),
      let buffer = queue.makeCommandBuffer(), let blit = buffer.makeBlitCommandEncoder()
    else {
      transport?.presentationFinished(.discarded(frame.id))
      return
    }
    blit.copy(from: source, to: drawable.texture)
    inspectDrawable?(blit, drawable.texture)
    blit.endEncoding()

    presentation.begin(frame.id, events: MetalPresentationEvents(buffer: buffer, drawable: drawable))
    let scanoutGeneration = self.scanoutGeneration
    let frameGeneration = frame.id.generation
    Self.presentAfterCompletionAndCommit(buffer, drawable: drawable) {
      scanoutGeneration.isLive(frameGeneration)
    }
  }

  /// Scanout is a completion of the copy command buffer, never an independent
  /// immediate drawable flip and never Metal's schedule-time convenience
  /// presentation. Registering the flip before commit preserves the ordering
  /// even for a buffer that completes immediately: the drawable cannot reach
  /// the window server while its blit is still running, and a failed copy never
  /// replaces the last intact frame.
  nonisolated static func presentAfterCompletionAndCommit(
    _ buffer: any MTLCommandBuffer, drawable: any MTLDrawable,
    valid: @escaping @Sendable () -> Bool = { true }
  ) {
    let scanoutDrawable = UncheckedSendableDrawable(value: drawable)
    buffer.addCompletedHandler { completed in
      presentCompleted(status: completed.status, drawable: scanoutDrawable.value, valid: valid)
    }
    buffer.commit()
  }

  /// A frame whose mode generation stopped being live before its copy finished
  /// must never replace the scanout, even though Metal cannot cancel the copy.
  nonisolated static func presentCompleted(
    status: MTLCommandBufferStatus, drawable: any MTLDrawable, valid: () -> Bool
  ) {
    guard status == .completed, valid() else { return }
    drawable.present()
  }

  func deliverInput(_ event: NSEvent, view: NSView) {
    guard let inputHandler else { return }
    inputHandler(
      MacDisplayInputEvent(
        event: event, extent: view.bounds.size,
        location: view.convert(event.locationInWindow, from: nil)))
  }

  func updateInputFocus(_ focused: Bool) {
    guard inputFocused != focused else { return }
    inputFocused = focused
    focusHandler?(focused)
  }

  private func discardStaleFrames() {
    if let frame = pending {
      pending = nil
      transport?.presentationFinished(.discarded(frame.id))
    }
    presentation.setGeneration(mode?.generation)
  }

  private static func hostTicks(_ time: Double) -> UInt64? {
    var timebase = mach_timebase_info_data_t()
    guard mach_timebase_info(&timebase) == KERN_SUCCESS, timebase.numer != 0 else { return nil }
    let ticks = time * 1_000_000_000 * Double(timebase.denom) / Double(timebase.numer)
    guard ticks.isFinite, ticks >= 1, ticks < Double(UInt64.max) else { return nil }
    return UInt64(ticks)
  }
}

@MainActor
final class OutputView: NSView {
  private weak var output: MacDisplayOutput?
  private var keyObservers: [NSObjectProtocol] = []

  init(output: MacDisplayOutput) {
    self.output = output
    super.init(frame: .zero)
    wantsLayer = true
    // macOS otherwise defaults linked applications to direct-touch delivery;
    // a scanout surface must opt in to indirect trackpad contacts. Resting
    // contacts are deliberately delivered so the HID translator can preserve
    // identity and slot continuity while a thumb is parked on the pad.
    allowedTouchTypes = [.indirect]
    wantsRestingTouches = true
  }

  required init?(coder: NSCoder) { nil }

  isolated deinit {
    for observer in keyObservers { NotificationCenter.default.removeObserver(observer) }
  }

  override var acceptsFirstResponder: Bool { true }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func makeBackingLayer() -> CALayer { output?.layer ?? super.makeBackingLayer() }

  override func becomeFirstResponder() -> Bool {
    let accepted = super.becomeFirstResponder()
    if accepted { synchronizeInputFocus() }
    return accepted
  }

  override func resignFirstResponder() -> Bool {
    let resigned = super.resignFirstResponder()
    if resigned { synchronizeInputFocus() }
    return resigned
  }

  func synchronizeInputFocus() {
    output?.updateInputFocus(window?.isKeyWindow == true && window?.firstResponder === self)
  }

  private func removeKeyObservers() {
    for observer in keyObservers { NotificationCenter.default.removeObserver(observer) }
    keyObservers.removeAll()
  }

  /// Claim input only when the window has no embedded control as its current
  /// responder. A deliberate host control keeps focus across later activations.
  private func claimFirstResponderIfAvailable(in window: NSWindow) {
    let responder = window.firstResponder
    if responder == nil || responder === window || responder === window.contentView {
      window.makeFirstResponder(self)
    }
  }

  private func observeKeyState(of window: NSWindow) {
    removeKeyObservers()
    for (name, becomeKey) in [
      (NSWindow.didBecomeKeyNotification, true),
      (NSWindow.didResignKeyNotification, false),
    ] {
      keyObservers.append(NotificationCenter.default.addObserver(
        forName: name, object: window, queue: nil
      ) { [weak self] _ in
        Task { @MainActor [weak self] in
          guard let self else { return }
          if becomeKey, let window = self.window {
            self.claimFirstResponderIfAvailable(in: window)
          }
          self.synchronizeInputFocus()
        }
      })
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeScreenNotification, object: nil)
    guard let window else {
      removeKeyObservers()
      output?.updateInputFocus(false)
      output?.stop()
      return
    }
    window.acceptsMouseMovedEvents = true
    observeKeyState(of: window)
    claimFirstResponderIfAvailable(in: window)
    NotificationCenter.default.addObserver(
      self, selector: #selector(refreshMode), name: NSWindow.didChangeScreenNotification, object: window)
    refreshMode()
    synchronizeInputFocus()
    output?.start()
  }

  @discardableResult
  private func forward(_ event: NSEvent) -> Bool {
    guard let output, output.inputHandler != nil else { return false }
    output.deliverInput(event, view: self)
    return true
  }

  override func keyDown(with event: NSEvent) {
    if !forward(event) { super.keyDown(with: event) }
  }

  override func keyUp(with event: NSEvent) {
    if !forward(event) { super.keyUp(with: event) }
  }

  override func flagsChanged(with event: NSEvent) {
    if !forward(event) { super.flagsChanged(with: event) }
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    forward(event) || super.performKeyEquivalent(with: event)
  }

  override func mouseMoved(with event: NSEvent) {
    if !forward(event) { super.mouseMoved(with: event) }
  }

  override func mouseDragged(with event: NSEvent) {
    if !forward(event) { super.mouseDragged(with: event) }
  }

  override func rightMouseDragged(with event: NSEvent) {
    if !forward(event) { super.rightMouseDragged(with: event) }
  }

  override func otherMouseDragged(with event: NSEvent) {
    if !forward(event) { super.otherMouseDragged(with: event) }
  }

  override func mouseDown(with event: NSEvent) {
    if !forward(event) { super.mouseDown(with: event) }
  }

  override func mouseUp(with event: NSEvent) {
    if !forward(event) { super.mouseUp(with: event) }
  }

  override func rightMouseDown(with event: NSEvent) {
    if !forward(event) { super.rightMouseDown(with: event) }
  }

  override func rightMouseUp(with event: NSEvent) {
    if !forward(event) { super.rightMouseUp(with: event) }
  }

  override func otherMouseDown(with event: NSEvent) {
    if !forward(event) { super.otherMouseDown(with: event) }
  }

  override func otherMouseUp(with event: NSEvent) {
    if !forward(event) { super.otherMouseUp(with: event) }
  }

  override func scrollWheel(with event: NSEvent) {
    if !forward(event) { super.scrollWheel(with: event) }
  }

  override func mouseCancelled(with event: NSEvent) {
    if !forward(event) { super.mouseCancelled(with: event) }
  }

  override func magnify(with event: NSEvent) {
    if !forward(event) { super.magnify(with: event) }
  }

  override func rotate(with event: NSEvent) {
    if !forward(event) { super.rotate(with: event) }
  }

  override func swipe(with event: NSEvent) {
    if !forward(event) { super.swipe(with: event) }
  }

  override func smartMagnify(with event: NSEvent) {
    if !forward(event) { super.smartMagnify(with: event) }
  }

  override func pressureChange(with event: NSEvent) {
    if !forward(event) { super.pressureChange(with: event) }
  }

  override func tabletPoint(with event: NSEvent) {
    if !forward(event) { super.tabletPoint(with: event) }
  }

  override func tabletProximity(with event: NSEvent) {
    if !forward(event) { super.tabletProximity(with: event) }
  }

  override func touchesBegan(with event: NSEvent) {
    if !forward(event) { super.touchesBegan(with: event) }
  }

  override func touchesMoved(with event: NSEvent) {
    if !forward(event) { super.touchesMoved(with: event) }
  }

  override func touchesEnded(with event: NSEvent) {
    if !forward(event) { super.touchesEnded(with: event) }
  }

  override func touchesCancelled(with event: NSEvent) {
    if !forward(event) { super.touchesCancelled(with: event) }
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    refreshMode()
  }

  override func layout() {
    super.layout()
    refreshMode()
  }

  @objc func refreshMode() {
    guard let window else { return }
    let pixels = convertToBacking(bounds).size
    guard pixels.width.isFinite, pixels.height.isFinite,
      (1...16384).contains(pixels.width), (1...16384).contains(pixels.height)
    else { return }
    let refresh = window.screen?.maximumFramesPerSecond ?? 60
    output?.updateMode(
      width: Int(pixels.width.rounded()), height: Int(pixels.height.rounded()),
      scale: window.backingScaleFactor, refreshHz: refresh > 0 ? refresh : 60)
  }
}
