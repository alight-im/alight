import AppKit
import HostedDeviceWire
import HostedMetalGPU
import MacHIDCapture
import MacHIDDriver
import Metal
@testable import MacDisplay
import XCTest

@MainActor
private final class InputTransportProbe: MacDisplayTransport {
  func modeChanged(_ mode: HostedOutputMode) {}
  func outputRemoved(_ output: UInt64, generation: UInt64) {}
  func timing(_ update: MacDisplayTiming) {}
  func presentationFinished(_ result: HostedPresentation) {}
}

final class InputBridgeTests: XCTestCase {
  @MainActor
  func testScanoutViewCapturesLocalInputThroughFocusLifecycle() throws {
    NSApplication.shared.setActivationPolicy(.regular)
    NSApplication.shared.finishLaunching()
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let output = try XCTUnwrap(
      MacDisplayOutput(id: 21, device: device, transport: InputTransportProbe()))
    let (host, driverChannel) = LoopbackChannel.pair()
    let ring = try XCTUnwrap(InputRing(capacity: 16))
    let driver = MacHIDDriver(channel: driverChannel, ring: ring)
    let translator = HIDEventTranslator(channel: host)
    let bridge = try XCTUnwrap(MacDisplayInputBridge(output: output, translator: translator))
    XCTAssertNil(MacDisplayInputBridge(output: output, translator: translator))

    let container = NSView(frame: NSRect(x: 0, y: 0, width: 140, height: 80))
    let view = try XCTUnwrap(output.makeView() as? OutputView)
    XCTAssertTrue(view.acceptsFirstResponder)
    XCTAssertTrue(view.acceptsFirstMouse(for: nil))
    view.frame = NSRect(x: 10, y: 5, width: 100, height: 50)
    container.addSubview(view)
    let window = NSWindow(
      contentRect: NSRect(x: 200, y: 200, width: 140, height: 80),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0.01
    window.contentView = container
    defer {
      bridge.disconnect()
      output.stop()
      window.close()
      withExtendedLifetime((driver, host, translator)) {}
    }

    let key = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
      context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false,
      keyCode: 0))
    XCTAssertFalse(output.inputFocused)
    view.keyDown(with: key)
    XCTAssertNil(ring.pop(), "unfocused scanout input must not enter the guest")

    window.makeKeyAndOrderFront(nil)
    NSApplication.shared.activate(ignoringOtherApps: true)
    XCTAssertTrue(
      pump(timeout: 3) { output.inputFocused && window.firstResponder === view },
      "scanout view must become the focused input target; key=\(window.isKeyWindow), "
        + "active=\(NSApplication.shared.isActive), responder=\(String(describing: window.firstResponder))")
    XCTAssertTrue(translator.focused)
    view.keyDown(with: key)
    let keyboard = try XCTUnwrap(ring.pop())
    XCTAssertEqual(keyboard.deviceId, 1)
    XCTAssertEqual(keyboard.bytes[2], 4)

    let commandKey = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "a",
      charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
    XCTAssertTrue(view.performKeyEquivalent(with: commandKey))
    let equivalent = try XCTUnwrap(ring.pop())
    XCTAssertEqual(equivalent.deviceId, 1)
    XCTAssertEqual(equivalent.bytes[0], 8)
    XCTAssertEqual(equivalent.bytes[2], 4)

    let mouse = try XCTUnwrap(NSEvent.mouseEvent(
      with: .leftMouseDown, location: NSPoint(x: 35, y: 30), modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 1))
    view.mouseDown(with: mouse)
    let pointer = try XCTUnwrap(ring.pop())
    XCTAssertEqual(pointer.deviceId, 2)
    XCTAssertEqual(pointer.bytes[0], 1)
    let absolute = try XCTUnwrap(ring.pop())
    XCTAssertEqual(absolute.deviceId, 3)
    XCTAssertEqual(UInt16(absolute.bytes[1]) | UInt16(absolute.bytes[2]) << 8, 16_384)
    XCTAssertEqual(UInt16(absolute.bytes[3]) | UInt16(absolute.bytes[4]) << 8, 32_768)

    window.orderOut(nil)
    XCTAssertTrue(
      pump(timeout: 3) { !output.inputFocused },
      "scanout view must resign input focus with its window")
    XCTAssertFalse(translator.focused)
    let releaseKeys = try XCTUnwrap(ring.pop())
    XCTAssertEqual(releaseKeys.deviceId, 1)
    XCTAssertEqual(releaseKeys.bytes[2], 0)
    XCTAssertEqual(ring.pop()?.deviceId, 2)
    XCTAssertEqual(ring.pop()?.deviceId, 3)
    XCTAssertEqual(ring.pop()?.deviceId, 3)

    bridge.disconnect()
    XCTAssertNil(output.inputHandler)
    XCTAssertNil(output.focusHandler)
    let replacement = try XCTUnwrap(MacDisplayInputBridge(output: output, translator: translator))
    replacement.disconnect()
  }

  @MainActor
  func testMouseCancelledReachesScanoutInputHandler() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let output = try XCTUnwrap(
      MacDisplayOutput(id: 22, device: device, transport: InputTransportProbe()))
    let view = try XCTUnwrap(output.makeView() as? OutputView)
    var forwarded: NSEvent?
    output.inputHandler = { input in forwarded = input.event }
    defer {
      output.inputHandler = nil
      output.stop()
    }

    let event = try XCTUnwrap(NSEvent.mouseEvent(
      with: .mouseCancelled, location: NSPoint(x: 12, y: 8), modifierFlags: [], timestamp: 0,
      windowNumber: 0, context: nil, eventNumber: 3, clickCount: 0, pressure: 0))
    view.mouseCancelled(with: event)
    XCTAssertIdentical(forwarded, event)
  }

  @MainActor
  func testTouchResponderEventsReachScanoutInputHandler() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let output = try XCTUnwrap(
      MacDisplayOutput(id: 23, device: device, transport: InputTransportProbe()))
    let view = try XCTUnwrap(output.makeView() as? OutputView)
    XCTAssertTrue(view.allowedTouchTypes.contains(.indirect))
    XCTAssertFalse(view.allowedTouchTypes.contains(.direct))
    XCTAssertTrue(view.wantsRestingTouches)
    var forwarded: [NSEvent] = []
    output.inputHandler = { input in forwarded.append(input.event) }
    defer {
      output.inputHandler = nil
      output.stop()
    }
    // AppKit refuses public construction of type-29 touch events (and NSTouch
    // itself has no public initializer), so a constructible event object is the
    // test double here. The responder plumbing under test forwards the object
    // before any type-specific translation occurs.
    let event = try XCTUnwrap(NSEvent.mouseEvent(
      with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: 0, context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
    view.touchesBegan(with: event)
    view.touchesMoved(with: event)
    view.touchesEnded(with: event)
    view.touchesCancelled(with: event)
    XCTAssertEqual(forwarded.count, 4)
    XCTAssertTrue(forwarded.allSatisfy { $0 === event })
  }

  @MainActor
  private func pump(timeout: TimeInterval, until condition: () -> Bool) -> Bool {
    let deadline = Date(timeIntervalSinceNow: timeout)
    let app = NSApplication.shared
    repeat {
      if condition() { return true }
      if let event = app.nextEvent(
        matching: .any, until: Date(timeIntervalSinceNow: 0.01), inMode: .default,
        dequeue: true)
      {
        app.sendEvent(event)
      }
      app.updateWindows()
    } while Date() < deadline
    return condition()
  }
}
