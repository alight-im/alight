import AppKit
import HostedMetalGPU
import MacPowerHost
import Metal

/// Makes the window that holds one physical output's view. The service owns
/// the window's screen-covering frame; the factory owns behavior policy such
/// as level, space collection and input acceptance.
public typealias MacDisplayWindowFactory = @MainActor (NSScreen) -> NSWindow?

typealias MacDisplayScreenProvider = @MainActor () -> [NSScreen]

private final class ScreenWindow: NSWindow {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }
}

/// Reconciles the physical screens exposed by the host window server with
/// hosted Tarwin outputs. A screen is represented only by its nonzero window
/// server display number; a screen without that stable identity, or a second
/// logical screen with the same identity, is never given an output whose
/// lifetime would be ambiguous. Output loss is exact: removal stops the old
/// output and retires its generation instead of letting its window migrate to
/// another screen.
@MainActor
public final class MacDisplayScreenService {
  public private(set) var outputs: [UInt64: MacDisplayOutput] = [:]
  public private(set) var windows: [UInt64: NSWindow] = [:]
  public private(set) var rejectedScreenCount = 0
  public private(set) var running = false
  /// Whether this service currently owns the scanout user-idle display power
  /// assertion. When a release failure occurs this remains true so the next
  /// reconciliation or stop retries the exact assertion rather than dropping it.
  public private(set) var scanoutPowerAssertionActive = false
  public private(set) var scanoutPowerAssertionFailureCount = 0
  public private(set) var lastScanoutPowerAssertionError: (any Error)?

  private let device: any MTLDevice
  private weak var transport: (any MacDisplayTransport)?
  private let powerAssertions: any MacDisplayScanoutPowerAssertions
  private let screenProvider: MacDisplayScreenProvider
  private let windowFactory: MacDisplayWindowFactory
  private var screenObserver: NSObjectProtocol?
  private var retiredGenerations: [UInt64: UInt64] = [:]

  /// Create the physical screen service. Pass the shared
  /// `MacPowerHost.assertions` controller when the host composition has one;
  /// without one the service owns a controller for its scanout assertion. The
  /// assertion is acquired only after a real output object exists and released
  /// after the last output is retired.
  public convenience init(
    device: any MTLDevice,
    transport: any MacDisplayTransport,
    powerAssertions: (any MacDisplayScanoutPowerAssertions)? = nil,
    windowFactory: @escaping MacDisplayWindowFactory = {
      MacDisplayScreenService.makeFullScreenWindow(for: $0)
    }
  ) {
    self.init(
      device: device, transport: transport, powerAssertions: powerAssertions,
      screenProvider: { NSScreen.screens }, windowFactory: windowFactory)
  }

  init(
    device: any MTLDevice,
    transport: any MacDisplayTransport,
    powerAssertions: (any MacDisplayScanoutPowerAssertions)? = nil,
    screenProvider: @escaping MacDisplayScreenProvider,
    windowFactory: @escaping MacDisplayWindowFactory
  ) {
    self.device = device
    self.transport = transport
    self.powerAssertions = powerAssertions ?? MacPowerAssertionController()
    self.screenProvider = screenProvider
    self.windowFactory = windowFactory
  }

  isolated deinit {
    // Host shutdown must not strand a user-idle display assertion when the
    // owner forgets stop(). A failure here remains owned by the injected
    // controller, whose own teardown is the final release boundary.
    if scanoutPowerAssertionActive {
      try? powerAssertions.setScanoutPowerAssertionActive(false)
    }
  }

  /// The borderless full-screen policy used when the host does not inject one.
  /// It covers the menu and dock layers because the hosted compositor owns the
  /// whole output. The window is returned before being ordered front.
  @MainActor
  public static func makeFullScreenWindow(for screen: NSScreen) -> NSWindow {
    let window = ScreenWindow(
      contentRect: screen.frame, styleMask: [.borderless], backing: .buffered,
      defer: false, screen: screen)
    window.level = .screenSaver
    window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    window.isOpaque = true
    window.backgroundColor = .black
    window.hasShadow = false
    window.isMovable = false
    window.acceptsMouseMovedEvents = true
    return window
  }

  /// Return the stable nonzero output identity of a window-server screen.
  /// Display numbers are hardware-session identities, not positional indexes:
  /// removing the first screen must never renumber the second.
  public static func outputID(for screen: NSScreen) -> UInt64? {
    guard let value = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
      as? NSNumber
    else { return nil }
    let id = value.uint64Value
    guard id != 0, id <= UInt64(UInt32.max) else { return nil }
    return id
  }

  public func start() {
    guard !running else { return }
    running = true
    if screenObserver == nil {
      screenObserver = NotificationCenter.default.addObserver(
        forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: nil
      ) { [weak self] _ in
        Task { @MainActor [weak self] in
          self?.reconcileScreens()
        }
      }
    }
    reconcileScreens()
  }

  public func stop() {
    running = false
    if let screenObserver {
      NotificationCenter.default.removeObserver(screenObserver)
      self.screenObserver = nil
    }
    for id in outputs.keys.sorted() { retireOutput(id) }
    updateScanoutPowerAssertion()
  }

  /// Apply the current screen inventory immediately. The screen-parameters
  /// notification normally drives this; hosts with their own display event
  /// source may call it after that source as well. Reconciliation is exact
  /// rather than positional: existing identities keep their output object,
  /// absent identities are retired, and new identities receive fresh outputs.
  public func reconcileScreens() {
    guard running else { return }
    var wanted: [UInt64: NSScreen] = [:]
    var rejected = 0
    for screen in screenProvider() {
      guard let id = Self.outputID(for: screen) else {
        rejected += 1
        continue
      }
      if wanted[id] == nil {
        wanted[id] = screen
      } else {
        rejected += 1
      }
    }
    rejectedScreenCount = rejected

    for id in outputs.keys.sorted() where wanted[id] == nil {
      retireOutput(id)
    }

    for (id, screen) in wanted.sorted(by: { $0.key < $1.key }) {
      if let output = outputs[id], let window = windows[id],
        output.mode != nil, window.contentView != nil
      {
        if !window.isVisible { window.orderFrontRegardless() }
        if window.frame != screen.frame {
          window.setFrame(screen.frame, display: false)
        }
        window.contentView?.layoutSubtreeIfNeeded()
        output.refreshMode()
        continue
      }
      if outputs[id] != nil || windows[id] != nil { retireOutput(id) }

      let transportGeneration = (transport as? MacDisplayOutputGenerationSource)?
        .requiredInitialGeneration(forOutput: id) ?? 0
      let initialGeneration = max(retiredGenerations[id] ?? 0, transportGeneration)
      guard let transport,
        let output = MacDisplayOutput(
          id: id, device: device, transport: transport, initialGeneration: initialGeneration),
        let window = windowFactory(screen)
      else { continue }
      window.isReleasedWhenClosed = false
      window.setFrame(screen.frame, display: false)
      let view = output.makeView()
      outputs[id] = output
      windows[id] = window
      window.contentView = view
      window.orderFrontRegardless()
      window.contentView?.layoutSubtreeIfNeeded()
      output.refreshMode()
    }
    updateScanoutPowerAssertion()
  }

  /// Hold the host display awake exactly while at least one physical hosted
  /// output exists. No output state change calls IOKit when the desired state
  /// is unchanged, so hotplug reconciliation does not churn power management.
  /// Transition failure is diagnostic rather than scanout failure; because the
  /// power owner is all-or-nothing, the unchanged active bit makes the next
  /// reconciliation retry the exact transition.
  private func updateScanoutPowerAssertion() {
    let needed = running && !outputs.isEmpty
    guard needed != scanoutPowerAssertionActive else { return }
    do {
      try powerAssertions.setScanoutPowerAssertionActive(needed)
      scanoutPowerAssertionActive = needed
      lastScanoutPowerAssertionError = nil
    } catch {
      scanoutPowerAssertionFailureCount += 1
      lastScanoutPowerAssertionError = error
    }
  }

  private func retireOutput(_ id: UInt64) {
    let output = outputs.removeValue(forKey: id)
    let window = windows.removeValue(forKey: id)
    if let output, output.generation > (retiredGenerations[id] ?? 0) {
      retiredGenerations[id] = output.generation
    }
    output?.stop()
    window?.orderOut(nil)
    window?.close()
  }
}
