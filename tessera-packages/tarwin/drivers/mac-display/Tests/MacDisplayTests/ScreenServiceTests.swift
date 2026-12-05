import AppKit
import HostedMetalGPU
import Metal
@testable import MacDisplay
import XCTest

private final class FakeScreen: NSScreen {
  let number: UInt64?
  var screenFrame: NSRect
  var scale: CGFloat
  var refresh: Int

  init(number: UInt64?, frame: NSRect, scale: CGFloat = 2, refresh: Int = 120) {
    self.number = number
    screenFrame = frame
    self.scale = scale
    self.refresh = refresh
    super.init()
  }

  override var frame: NSRect { screenFrame }
  override var visibleFrame: NSRect { screenFrame }
  override var backingScaleFactor: CGFloat { scale }
  override var maximumFramesPerSecond: Int { refresh }
  override var deviceDescription: [NSDeviceDescriptionKey: Any] {
    guard let number else { return [:] }
    return [NSDeviceDescriptionKey("NSScreenNumber"): NSNumber(value: number)]
  }
}

@MainActor
private final class ScreenProbe: MacDisplayTransport {
  var modes: [HostedOutputMode] = []
  var removed: [(output: UInt64, generation: UInt64)] = []

  func modeChanged(_ mode: HostedOutputMode) { modes.append(mode) }
  func outputRemoved(_ output: UInt64, generation: UInt64) {
    removed.append((output: output, generation: generation))
  }
  func timing(_ update: MacDisplayTiming) {}
  func presentationFinished(_ result: HostedPresentation) {}
}

private final class ScanoutPowerProbe: MacDisplayScanoutPowerAssertions, @unchecked Sendable {
  struct Failure: Error, Equatable {}

  private let lock = NSLock()
  private var activeValue = false
  private var changeValues: [Bool] = []
  private var failures: [Failure] = []

  var active: Bool {
    lock.lock()
    defer { lock.unlock() }
    return activeValue
  }

  var changes: [Bool] {
    lock.lock()
    defer { lock.unlock() }
    return changeValues
  }

  func failNextTransitions(_ count: Int) {
    lock.lock()
    failures = Array(repeating: Failure(), count: count)
    lock.unlock()
  }

  func setScanoutPowerAssertionActive(_ active: Bool) throws {
    lock.lock()
    defer { lock.unlock() }
    if !failures.isEmpty {
      failures.removeFirst()
      throw Failure()
    }
    activeValue = active
    changeValues.append(active)
  }
}

final class MacDisplayScreenServiceTests: XCTestCase {
  @MainActor
  func testPhysicalScreensBindStableOutputsAndRemovalRetiresThem() async throws {
    NSApplication.shared.setActivationPolicy(.accessory)
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let first = FakeScreen(number: 41, frame: NSRect(x: 0, y: 0, width: 64, height: 48))
    let second = FakeScreen(number: 42, frame: NSRect(x: 64, y: 0, width: 64, height: 48))
    var inventory = [first, second]
    let probe = ScreenProbe()
    let service = MacDisplayScreenService(
      device: device, transport: probe, screenProvider: { inventory },
      windowFactory: { _ in Self.invisibleWindow() })
    service.start()
    defer { service.stop() }

    XCTAssertEqual(Set(service.outputs.keys), [41, 42])
    let modes = try await poll("Physical outputs did not publish modes") {
      probe.modes.count == 2 ? probe.modes : nil
    }
    XCTAssertEqual(Set(modes.map(\.output)), [41, 42])
    let firstOutput = try XCTUnwrap(service.outputs[41])
    let firstGeneration = try XCTUnwrap(modes.first { $0.output == 41 }).generation

    inventory.removeAll { $0 === first }
    service.reconcileScreens()
    XCTAssertNil(service.outputs[41])
    XCTAssertNotNil(service.outputs[42])
    XCTAssertTrue(probe.removed.contains {
      $0.output == 41 && $0.generation == firstGeneration
    })

    inventory.insert(first, at: 0)
    service.reconcileScreens()
    let replacement = try XCTUnwrap(service.outputs[41])
    XCTAssertFalse(replacement === firstOutput)
    let replacementMode = try await poll("Reattached output did not advance its generation") {
      probe.modes.last { $0.output == 41 && $0.generation > firstGeneration }
    }
    XCTAssertEqual(replacementMode.generation, replacement.generation)
  }

  @MainActor
  func testScreenParameterChangePublishesNewGenerationWithoutReplacingOutput() async throws {
    NSApplication.shared.setActivationPolicy(.accessory)
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let screen = FakeScreen(number: 57, frame: NSRect(x: 0, y: 0, width: 64, height: 48))
    let inventory = [screen]
    let probe = ScreenProbe()
    let service = MacDisplayScreenService(
      device: device, transport: probe, screenProvider: { inventory },
      windowFactory: { _ in Self.invisibleWindow() })
    service.start()
    defer { service.stop() }

    let firstMode = try await poll("Output did not publish its initial mode") {
      probe.modes.last
    }
    let output = try XCTUnwrap(service.outputs[57])
    screen.screenFrame = NSRect(x: 0, y: 0, width: 80, height: 48)
    service.reconcileScreens()

    XCTAssertTrue(service.outputs[57] === output)
    XCTAssertEqual(service.windows[57]?.frame, screen.frame)
    let resized = try await poll("Resize did not publish a fresh generation") {
      guard let mode = probe.modes.last, mode.generation > firstMode.generation
      else { return nil as HostedOutputMode? }
      return mode
    }
    XCTAssertEqual(resized.output, 57)
  }

  @MainActor
  func testClosedOutputWindowIsRestoredWithoutReplacingOutput() async throws {
    NSApplication.shared.setActivationPolicy(.accessory)
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let screen = FakeScreen(number: 71, frame: NSRect(x: 0, y: 0, width: 48, height: 32))
    let inventory = [screen]
    let probe = ScreenProbe()
    let service = MacDisplayScreenService(
      device: device, transport: probe, screenProvider: { inventory },
      windowFactory: { _ in Self.invisibleWindow() })
    service.start()
    defer { service.stop() }

    let firstOutput = try XCTUnwrap(service.outputs[71])
    let firstMode = try await poll("Output did not publish its initial mode") {
      probe.modes.last
    }
    try XCTUnwrap(service.windows[71]).close()
    service.reconcileScreens()

    XCTAssertTrue(service.outputs[71] === firstOutput)
    XCTAssertEqual(service.windows[71]?.isVisible, true)
    XCTAssertFalse(probe.removed.contains {
      $0.output == 71 && $0.generation == firstMode.generation
    })
  }

  @MainActor
  func testDetachedOutputViewIsRetiredAndReplacedOnReconcile() async throws {
    NSApplication.shared.setActivationPolicy(.accessory)
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let screen = FakeScreen(number: 73, frame: NSRect(x: 0, y: 0, width: 48, height: 32))
    let inventory = [screen]
    let probe = ScreenProbe()
    let service = MacDisplayScreenService(
      device: device, transport: probe, screenProvider: { inventory },
      windowFactory: { _ in Self.invisibleWindow() })
    service.start()
    defer { service.stop() }

    let firstOutput = try XCTUnwrap(service.outputs[73])
    let firstMode = try await poll("Output did not publish its initial mode") {
      probe.modes.last
    }
    try XCTUnwrap(service.windows[73]).contentView = nil
    service.reconcileScreens()

    let replacement = try XCTUnwrap(service.outputs[73])
    XCTAssertFalse(replacement === firstOutput)
    XCTAssertTrue(probe.removed.contains {
      $0.output == 73 && $0.generation == firstMode.generation
    })
  }

  @MainActor
  func testUnidentifiedAndDuplicateScreensNeverProduceAmbiguousOutputs() throws {
    NSApplication.shared.setActivationPolicy(.accessory)
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let valid = FakeScreen(number: 63, frame: NSRect(x: 0, y: 0, width: 32, height: 32))
    let unidentified = FakeScreen(number: nil, frame: NSRect(x: 32, y: 0, width: 32, height: 32))
    let duplicate = FakeScreen(number: 63, frame: NSRect(x: 64, y: 0, width: 32, height: 32))
    let inventory = [valid, unidentified, duplicate]
    let probe = ScreenProbe()
    let service = MacDisplayScreenService(
      device: device, transport: probe, screenProvider: { inventory },
      windowFactory: { _ in Self.invisibleWindow() })
    service.start()
    defer { service.stop() }

    XCTAssertEqual(Set(service.outputs.keys), [63])
    XCTAssertEqual(service.rejectedScreenCount, 2)
  }

  @MainActor
  func testScanoutPowerAssertionFollowsOutputLifetimeWithoutChurn() throws {
    NSApplication.shared.setActivationPolicy(.accessory)
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let screen = FakeScreen(number: 83, frame: NSRect(x: 0, y: 0, width: 48, height: 32))
    var inventory = [screen]
    let probe = ScreenProbe()
    let power = ScanoutPowerProbe()
    let service = MacDisplayScreenService(
      device: device, transport: probe, powerAssertions: power,
      screenProvider: { inventory }, windowFactory: { _ in Self.invisibleWindow() })

    service.start()
    XCTAssertEqual(power.changes, [true])
    XCTAssertTrue(power.active)
    XCTAssertTrue(service.scanoutPowerAssertionActive)
    XCTAssertEqual(service.scanoutPowerAssertionFailureCount, 0)

    service.reconcileScreens()
    XCTAssertEqual(power.changes, [true], "unchanged reconciliation churned the power assertion")

    inventory.removeAll()
    service.reconcileScreens()
    XCTAssertEqual(power.changes, [true, false])
    XCTAssertFalse(power.active)
    XCTAssertFalse(service.scanoutPowerAssertionActive)

    inventory.append(screen)
    service.reconcileScreens()
    XCTAssertEqual(power.changes, [true, false, true])
    service.stop()
    XCTAssertEqual(power.changes, [true, false, true, false])
    XCTAssertFalse(power.active)
    XCTAssertFalse(service.scanoutPowerAssertionActive)
  }

  @MainActor
  func testScanoutPowerAssertionFailureRetriesExactTransition() throws {
    NSApplication.shared.setActivationPolicy(.accessory)
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let screen = FakeScreen(number: 89, frame: NSRect(x: 0, y: 0, width: 48, height: 32))
    var inventory = [screen]
    let probe = ScreenProbe()
    let power = ScanoutPowerProbe()
    let service = MacDisplayScreenService(
      device: device, transport: probe, powerAssertions: power,
      screenProvider: { inventory }, windowFactory: { _ in Self.invisibleWindow() })

    power.failNextTransitions(1)
    service.start()
    XCTAssertFalse(service.scanoutPowerAssertionActive)
    XCTAssertEqual(service.scanoutPowerAssertionFailureCount, 1)
    XCTAssertNotNil(service.lastScanoutPowerAssertionError)
    XCTAssertTrue(power.changes.isEmpty)

    service.reconcileScreens()
    XCTAssertEqual(power.changes, [true])
    XCTAssertTrue(service.scanoutPowerAssertionActive)
    XCTAssertNil(service.lastScanoutPowerAssertionError)

    power.failNextTransitions(1)
    inventory.removeAll()
    service.reconcileScreens()
    XCTAssertTrue(service.scanoutPowerAssertionActive)
    XCTAssertEqual(service.scanoutPowerAssertionFailureCount, 2)
    XCTAssertEqual(power.changes, [true])

    service.reconcileScreens()
    XCTAssertEqual(power.changes, [true, false])
    XCTAssertFalse(service.scanoutPowerAssertionActive)
    XCTAssertNil(service.lastScanoutPowerAssertionError)
    service.stop()
    XCTAssertEqual(power.changes, [true, false])
  }

  @MainActor
  private static func invisibleWindow() -> NSWindow {
    let window = NSWindow(
      contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    return window
  }

  @MainActor
  private func poll<T>(_ message: String, _ body: () -> T?) async throws -> T {
    let limit = ContinuousClock.now + .seconds(3)
    while ContinuousClock.now < limit {
      if let result = body() { return result }
      try await Task.sleep(for: .milliseconds(5))
    }
    return try XCTUnwrap(nil as T?, message)
  }
}
