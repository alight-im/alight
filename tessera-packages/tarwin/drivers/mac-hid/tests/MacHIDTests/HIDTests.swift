import AppKit
import Dispatch
import XCTest
import HostedDeviceWire
import HIDInput
@testable import MacHIDCapture
import MacHIDDriver
import TarwinArchHosted

final class HIDTests: XCTestCase {
  func testHostedDeviceRegistryAndEndpoint() throws {
    let (host, channel) = LoopbackChannel.pair()
    let ring = InputRing(capacity: 8)!
    let driver = MacHIDDriver(channel: channel, ring: ring)
    let registry = HostDeviceRegistry()
    let provider = try MacHIDDeviceProvider(driver: driver)
    registry.register(provider)
    let registered = try XCTUnwrap(registry.lookup(kind: "hid"))
    let port = try registered.open(slot: 0)
    XCTAssertEqual(port.kind, .send)
    let second = try registered.open(slot: 0)
    XCTAssertEqual(port.rawName, second.rawName)
    XCTAssertThrowsError(try { let bad = try registered.open(slot: 1); _ = bad.rawName }())
    let received = expectation(description: "Mach endpoint ping reaches HID driver")
    host.onReceive = { bytes in
      if FrameView(bytes)?.kind == Wire.pong { received.fulfill() }
    }
    var bytes = [UInt8](repeating: 0, count: 32)
    try bytes.withUnsafeMutableBytes { out in
      _ = FrameView.encode(family: 1, kind: Wire.ping, sequence: 1, timestampNs: 2,
        payload: .init(start: nil,count: 0), into: out)
      try HostedDriverEndpoint.send(frame: UnsafeRawBufferPointer(out), to: port)
    }
    wait(for: [received], timeout: 2)
    withExtendedLifetime((registry,provider,host)) {}
  }
  func testCodecAndMalformed() {
    var bytes = [UInt8](repeating: 0, count: 35)
    let payload: [UInt8] = [1,2,3]
    bytes.withUnsafeMutableBytes { out in
      payload.withUnsafeBytes { p in
        XCTAssertEqual(FrameView.encode(family: 3, kind: 12, flags: 5, sequence: .max,
          timestampNs: 42, payload: p, into: out), 35)
      }
    }
    bytes.withUnsafeBytes { p in
      let f = FrameView(p)!
      XCTAssertEqual(f.family, 3); XCTAssertEqual(f.sequence, .max)
      XCTAssertEqual(f.timestampNs, 42); XCTAssertEqual(Array(f.payload), payload)
      for n in 0..<35 { XCTAssertNil(FrameView(UnsafeRawBufferPointer(rebasing: p[..<n]))) }
    }
    for index in [0,4,12,15] {
      var bad = bytes; bad[index] = 0xff
      bad.withUnsafeBytes { XCTAssertNil(FrameView($0)) }
    }
    let huge = [UInt8](repeating: 0, count: 65537)
    bytes.withUnsafeMutableBytes { out in huge.withUnsafeBytes {
      XCTAssertNil(FrameView.encode(family: 1, kind: 1, sequence: 0, timestampNs: 0, payload: $0, into: out))
    } }
  }
  func testKeycodeCoverage() {
    let letters: [UInt16] = [0,11,8,2,14,3,5,4,34,38,40,37,46,45,31,35,12,15,1,17,32,9,13,7,16,6]
    for (i,k) in letters.enumerated() { XCTAssertEqual(HIDKeycodes.usage(for:k), UInt8(i+4)) }
    for (k,u) in zip([18,19,20,21,23,22,26,28,25,29], 30...39) {
      XCTAssertEqual(HIDKeycodes.usage(for: UInt16(k)), UInt8(u))
    }
    for (k,u) in zip([122,120,99,118,96,97,98,100,101,109,103,111], 58...69) {
      XCTAssertEqual(HIDKeycodes.usage(for: UInt16(k)), UInt8(u))
    }
    for (k,u) in [(123,80),(124,79),(125,81),(126,82),(59,224),(56,225),(58,226),(55,227),(62,228),(60,229),(61,230),(54,231)] {
      XCTAssertEqual(HIDKeycodes.usage(for: UInt16(k)), UInt8(u))
    }
    XCTAssertNil(HIDKeycodes.usage(for: 65535))
  }
  func testRingWrapOverrun() {
    XCTAssertNil(InputRing(capacity: 0))
    let ring = InputRing(capacity: 2)!
    XCTAssertNil(ring.pop())
    var r = InputReportRecord(); r.reportLength = 64; r.bytes[63] = 99
    XCTAssertTrue(ring.push(r)); XCTAssertTrue(ring.push(r)); XCTAssertFalse(ring.push(r))
    XCTAssertEqual(ring.overruns, 1)
    XCTAssertEqual(ring.pop()?.bytes[63], 99)
    XCTAssertTrue(ring.push(r)); XCTAssertNotNil(ring.pop()); XCTAssertNotNil(ring.pop()); XCTAssertNil(ring.pop())
    r.reportLength = 65; XCTAssertFalse(ring.push(r))
  }
  func testConcurrentRing() {
    let ring = InputRing(capacity: 64)!
    let done = DispatchGroup()
    done.enter()
    DispatchQueue.global().async {
      for i in 0..<10000 {
        var r = InputReportRecord(); r.timestampNs = UInt64(i)
        while !ring.push(r) {}
      }
      done.leave()
    }
    for i in 0..<10000 {
      var result = ring.pop()
      while result == nil { result = ring.pop() }
      XCTAssertEqual(result?.timestampNs, UInt64(i))
    }
    done.wait()
  }
  @MainActor func testHostDriverRoundTripAndFocus() {
    let (host, endpoint) = LoopbackChannel.pair()
    let ring = InputRing(capacity: 16)!
    let driver = MacHIDDriver(channel: endpoint, ring: ring)
    let translator = HIDEventTranslator(channel: host)
    let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: 0, context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0)!
    translator.translate(key, windowSize: .init(width: 100,height: 100))
    XCTAssertNil(ring.pop())
    translator.setFocused(true)
    translator.translate(key, windowSize: .init(width: 100,height: 100), timestampNs: 123)
    let report = ring.pop()!
    XCTAssertEqual(report.deviceId, 1); XCTAssertEqual(report.bytes[2], 4); XCTAssertEqual(report.timestampNs, 123)
    translator.setFocused(false, timestampNs: 124)
    XCTAssertEqual(ring.pop()?.bytes[2], 0)
    XCTAssertEqual(ring.pop()?.deviceId, 2); XCTAssertEqual(ring.pop()?.deviceId, 3)
    XCTAssertEqual(ring.pop()?.deviceId, 3); XCTAssertEqual(ring.pop()?.deviceId, 7)
    XCTAssertEqual(ring.pop()?.deviceId, 6)
    var leds: UInt8 = 0
    host.onReceive = { bytes in leds = FrameView(bytes)!.payload[0] }
    driver.setLEDs(2); XCTAssertEqual(leds, 2)
    host.close(); driver.setLEDs(0); XCTAssertEqual(leds, 2)
  }
  func testDriverMalformedAndHealth() {
    let (host, endpoint) = LoopbackChannel.pair()
    let ring = InputRing(capacity: 2)!
    let driver = MacHIDDriver(channel: endpoint, ring: ring)
    var pong = false
    host.onReceive = { bytes in pong = FrameView(bytes)?.kind == Wire.pong }
    var bytes = [UInt8](repeating: 0, count: 32)
    bytes.withUnsafeMutableBytes { out in
      _ = FrameView.encode(family: 1, kind: Wire.ping, sequence: 1, timestampNs: 7,
        payload: .init(start: nil,count: 0), into: out)
      host.send(frame: UnsafeRawBufferPointer(out))
    }
    XCTAssertTrue(pong)
    for kind: UInt16 in [1,2,3,4,6,7,900] {
      bytes.withUnsafeMutableBytes { out in
        _ = FrameView.encode(family: 1, kind: kind, sequence: 1, timestampNs: 7,
          payload: .init(start: nil,count: 0), into: out)
        driver.receive(UnsafeRawBufferPointer(out))
      }
    }
    XCTAssertNil(ring.pop())
  }
  @MainActor func testMouseAndModifierTranslation() {
    let (host, endpoint) = LoopbackChannel.pair()
    let ring = InputRing(capacity: 16)!
    let driver = MacHIDDriver(channel: endpoint, ring: ring)
    let translator = HIDEventTranslator(channel: host)
    translator.setFocused(true)
    let mouse = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 50,y: 25),
      modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1,
      clickCount: 1, pressure: 1)!
    translator.translate(mouse, windowSize: CGSize(width: 100,height: 100), timestampNs: 99)
    XCTAssertEqual(ring.pop()?.bytes[0], 1)
    let absolute = ring.pop()!
    XCTAssertEqual(absolute.deviceId, 3)
    XCTAssertEqual(UInt16(absolute.bytes[1]) | UInt16(absolute.bytes[2]) << 8, 32768)
    XCTAssertEqual(UInt16(absolute.bytes[3]) | UInt16(absolute.bytes[4]) << 8, 16384)
    translator.translate(
      mouse, windowSize: CGSize(width: 100, height: 100),
      location: CGPoint(x: 25, y: 50), timestampNs: 100)
    XCTAssertNotNil(ring.pop())
    let overridden = ring.pop()!
    XCTAssertEqual(UInt16(overridden.bytes[1]) | UInt16(overridden.bytes[2]) << 8, 16_384)
    XCTAssertEqual(UInt16(overridden.bytes[3]) | UInt16(overridden.bytes[4]) << 8, 32_768)
    for flags: NSEvent.ModifierFlags in [.shift, []] {
      let event = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags,
        timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
        isARepeat: false, keyCode: 56)!
      translator.translate(event, windowSize: .zero)
      XCTAssertEqual(ring.pop()?.bytes[0], flags.isEmpty ? 0 : 2)
    }
    for flags: NSEvent.ModifierFlags in [.capsLock, []] {
      let event = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags,
        timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
        isARepeat: false, keyCode: 57)!
      translator.translate(event, windowSize: .zero)
      XCTAssertEqual(ring.pop()?.bytes[2], 57)
      XCTAssertEqual(ring.pop()?.bytes[2], 0)
    }
    let scroll = NSEvent(cgEvent: CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
      wheelCount: 2, wheel1: 2, wheel2: -3, wheel3: 0)!)!
    translator.translate(scroll, windowSize: CGSize(width: 100,height: 100))
    XCTAssertNotNil(ring.pop()); XCTAssertNotNil(ring.pop())
    withExtendedLifetime(driver) {}
  }
  @MainActor func testMouseCancellationReleasesPressedButtons() throws {
    let (host, endpoint) = LoopbackChannel.pair()
    let ring = InputRing(capacity: 8)!
    let driver = MacHIDDriver(channel: endpoint, ring: ring)
    let translator = HIDEventTranslator(channel: host)
    translator.setFocused(true)
    let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown,
      location: NSPoint(x: 50, y: 50), modifierFlags: [], timestamp: 0, windowNumber: 0,
      context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    translator.translate(down, windowSize: CGSize(width: 100, height: 100), timestampNs: 10)
    XCTAssertEqual(ring.pop()?.bytes[0], 1)
    XCTAssertNotNil(ring.pop())

    let cancel = try XCTUnwrap(NSEvent.mouseEvent(with: .mouseCancelled,
      location: NSPoint(x: 75, y: 25), modifierFlags: [], timestamp: 0, windowNumber: 0,
      context: nil, eventNumber: 2, clickCount: 0, pressure: 0))
    translator.translate(cancel, windowSize: CGSize(width: 100, height: 100), timestampNs: 11)
    let release = try XCTUnwrap(ring.pop())
    XCTAssertEqual(release.deviceId, 2)
    XCTAssertEqual(release.bytes[0], 0)
    XCTAssertEqual(release.timestampNs, 11)
    XCTAssertNotNil(ring.pop())

    translator.translate(cancel, windowSize: CGSize(width: 100, height: 100), timestampNs: 12)
    XCTAssertNil(ring.pop())
    withExtendedLifetime(driver) {}
  }

  func testReportKindsAndFractionalScroll() {
    let (host, endpoint) = LoopbackChannel.pair()
    let ring = InputRing(capacity: 16)!
    let driver = MacHIDDriver(channel: endpoint, ring: ring)
    func send(_ kind: UInt16, _ payload: [UInt8]) {
      var bytes = [UInt8](repeating: 0, count: 32 + payload.count)
      bytes.withUnsafeMutableBytes { out in payload.withUnsafeBytes { p in
        _ = FrameView.encode(family: 1, kind: kind, flags: 1, sequence: 0, timestampNs: 123,
          payload: p, into: out)
        host.send(frame: UnsafeRawBufferPointer(out))
      } }
    }
    var pointer = [UInt8](repeating: 0, count: 17)
    pointer[7] = 0; pointer[6] = 0x80
    send(2, pointer)
    XCTAssertEqual(ring.pop()?.bytes[5], 0); XCTAssertNotNil(ring.pop())
    send(2, pointer)
    XCTAssertEqual(ring.pop()?.bytes[5], 1); XCTAssertNotNil(ring.pop())
    for (kind, size) in [(UInt16(3),13),(UInt16(4),17),(UInt16(6),2),(UInt16(7),53)] {
      var payload = [UInt8](repeating: 0, count: size); payload[0] = 3
      send(kind, payload)
      let report = ring.pop()!
      XCTAssertEqual(report.deviceId, UInt32(kind)); XCTAssertEqual(report.reportLength, UInt16(size))
      XCTAssertEqual(report.bytes[0], 3); XCTAssertEqual(report.timestampNs, 123)
      send(kind, Array(payload.dropLast())); XCTAssertNil(ring.pop())
    }
    // A force-pressure gesture frame keeps its subtype and signed 16.16 values
    // byte-exact through the driver's generic report copy.
    var pressure = [UInt8](repeating: 0, count: 17)
    pressure[0] = 5
    pressure[1] = 0x00; pressure[2] = 0x80; pressure[3] = 0xff; pressure[4] = 0xff
    pressure[5] = 0x00; pressure[6] = 0x40; pressure[9] = 2
    send(4, pressure)
    let pressureReport = ring.pop()!
    XCTAssertEqual(pressureReport.bytes[0], 5)
    for i in 1..<10 { XCTAssertEqual(pressureReport.bytes[i], pressure[i]) }
    withExtendedLifetime(driver) {}
  }
  @MainActor func testConsumerControlTranslationAndFocusRelease() throws {
    let (host, endpoint) = LoopbackChannel.pair()
    let ring = InputRing(capacity: 8)!
    let driver = MacHIDDriver(channel: endpoint, ring: ring)
    let translator = HIDEventTranslator(channel: host)
    translator.setFocused(true)
    func mediaEvent(_ key: Int, down: Bool) throws -> NSEvent {
      try XCTUnwrap(NSEvent.otherEvent(
        with: .systemDefined, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: 0, context: nil, subtype: 8,
        data1: (key << 16) | (down ? 0x0a00 : 0x0b00), data2: 0))
    }
    translator.translate(try mediaEvent(16, down: true), windowSize: .zero, timestampNs: 50)
    var report = try XCTUnwrap(ring.pop())
    XCTAssertEqual(report.deviceId, 6)
    XCTAssertEqual(report.reportLength, 2)
    XCTAssertEqual(UInt16(report.bytes[0]) | UInt16(report.bytes[1]) << 8, (1 << 9))
    XCTAssertEqual(report.timestampNs, 50)
    translator.translate(try mediaEvent(0, down: true), windowSize: .zero)
    report = try XCTUnwrap(ring.pop())
    XCTAssertEqual(UInt16(report.bytes[0]) | UInt16(report.bytes[1]) << 8, (1 << 9) | (1 << 7))
    translator.setFocused(false, timestampNs: 51)
    XCTAssertEqual(ring.pop()?.deviceId, 1)
    XCTAssertEqual(ring.pop()?.deviceId, 2)
    XCTAssertEqual(ring.pop()?.deviceId, 3)
    XCTAssertEqual(ring.pop()?.deviceId, 3)
    XCTAssertEqual(ring.pop()?.deviceId, 7)
    let released = try XCTUnwrap(ring.pop())
    XCTAssertEqual(released.deviceId, 6)
    XCTAssertEqual(released.timestampNs, 51)
    XCTAssertEqual(UInt16(released.bytes[0]) | UInt16(released.bytes[1]) << 8, 0)
    translator.setFocused(true)
    translator.translate(try mediaEvent(5, down: true), windowSize: .zero)
    XCTAssertNil(ring.pop())
    translator.translate(try mediaEvent(16, down: false), windowSize: .zero)
    XCTAssertNil(ring.pop())
    withExtendedLifetime(driver) {}
  }

  @MainActor func testMultitouchLifecycleAndHIDDescriptor() throws {
    let (host, endpoint) = LoopbackChannel.pair()
    let ring = InputRing(capacity: 16)!
    let driver = MacHIDDriver(channel: endpoint, ring: ring)
    let translator = HIDEventTranslator(channel: host)
    translator.setFocused(true)
    let firstIdentity: any NSCopying & NSObjectProtocol = NSString(string: "first")
    let secondIdentity: any NSCopying & NSObjectProtocol = NSString(string: "second")
    func sample(
      _ identity: any NSCopying & NSObjectProtocol, _ x: Double, _ y: Double,
      _ phase: NSTouch.Phase, resting: Bool = false
    ) -> HIDTouchSample {
      HIDTouchSample(identity: identity, x: x, y: y, phase: phase, resting: resting)
    }
    func word(_ report: InputReportRecord, _ offset: Int) -> UInt16 {
      UInt16(report.bytes[offset]) | UInt16(report.bytes[offset + 1]) << 8
    }

    translator.touchReport([
      sample(firstIdentity, 0.25, 0.5, .began),
      sample(secondIdentity, 0.75, 0.25, .began),
    ], time: 100_000)
    var report = try XCTUnwrap(ring.pop())
    XCTAssertEqual(report.deviceId, UInt32(HIDKind.touch))
    XCTAssertEqual(report.reportLength, 53)
    XCTAssertEqual(report.timestampNs, 100_000)
    XCTAssertEqual(report.bytes[0], 7, "slot one is confident contact 1 with tip down")
    XCTAssertEqual(word(report, 1), 16_384)
    XCTAssertEqual(word(report, 3), 32_768)
    XCTAssertEqual(report.bytes[5], 11, "slot two is confident contact 2 with tip down")
    XCTAssertEqual(word(report, 8), 49_151, "AppKit Y 0.25 from the bottom is 0.75 down the digitizer")
    XCTAssertEqual(report.bytes[52], 2)
    XCTAssertEqual(word(report, 50), 1, "scan time is in 100 microsecond units")

    // The same bytes are a valid input report under the public HID descriptor,
    // and the descriptor decodes the same contacts rather than a parallel
    // private layout.
    let descriptor = try HIDReportDescriptor(bytes: HIDDescriptors.touch)
    var wireBytes: [UInt8] = []
    for index in 0..<Int(report.reportLength) { wireBytes.append(report.bytes[index]) }
    let parsed = try HIDReport(wireBytes, kind: .input, descriptor: descriptor)
    var confidences: [Int64] = []
    var tips: [Int64] = []
    var identifiers: [Int64] = []
    var xs: [Int64] = []
    var ys: [Int64] = []
    var scanTimes: [Int64] = []
    var counts: [Int64] = []
    parsed.forEachControl(in: descriptor) { usage, value, _ in
      switch (usage.page, usage.id) {
      case (0x0d, 0x47): confidences.append(value)
      case (0x0d, 0x42): tips.append(value)
      case (0x0d, 0x51): identifiers.append(value)
      case (0x01, 0x30): xs.append(value)
      case (0x01, 0x31): ys.append(value)
      case (0x0d, 0x56): scanTimes.append(value)
      case (0x0d, 0x54): counts.append(value)
      default: break
      }
    }
    XCTAssertEqual(Array(confidences.prefix(2)), [1, 1])
    XCTAssertEqual(Array(tips.prefix(2)), [1, 1])
    XCTAssertEqual(Array(identifiers.prefix(2)), [1, 2])
    XCTAssertEqual(xs.first, 16_384)
    XCTAssertEqual(ys.first, 32_768)
    XCTAssertEqual(ys[1], 49_151)
    XCTAssertEqual(xs.count, 10)
    XCTAssertEqual(ys.count, 10)
    XCTAssertEqual(scanTimes, [1])
    XCTAssertEqual(counts, [2])

    // A resting contact is still present on the surface: the identity, tip
    // and contact number remain owned while Confidence is clear.
    translator.touchReport([
      sample(firstIdentity, 0.5, 0.5, .moved),
      sample(secondIdentity, 0.4, 0.2, .stationary, resting: true),
    ], time: 200_000)
    report = try XCTUnwrap(ring.pop())
    XCTAssertEqual(report.bytes[0] & 2, 2)
    XCTAssertEqual(word(report, 1), 32_768)
    XCTAssertEqual(report.bytes[5], 10, "resting keeps contact 2 present but clears confidence")
    XCTAssertEqual(report.bytes[52], 2)

    translator.touchReport([
      sample(firstIdentity, 0.5, 0.5, .stationary),
      sample(secondIdentity, 0.4, 0.2, .moved),
    ], time: 300_000)
    report = try XCTUnwrap(ring.pop())
    XCTAssertEqual(report.bytes[5], 11, "the same rested contact becomes confident in its old slot")
    XCTAssertEqual(report.bytes[52], 2)

    // Physical end emits one tip-up frame in the old slot, then the identity
    // leaves the fixed table and subsequent snapshots zero that slot.
    translator.touchReport([
      sample(firstIdentity, 0.5, 0.5, .stationary),
      sample(secondIdentity, 0.4, 0.2, .ended),
    ], time: 400_000)
    report = try XCTUnwrap(ring.pop())
    XCTAssertEqual(report.bytes[5], 8)
    XCTAssertEqual(report.bytes[52], 1)
    translator.touchReport([sample(firstIdentity, 0.5, 0.5, .stationary)], time: 500_000)
    report = try XCTUnwrap(ring.pop())
    XCTAssertEqual(report.bytes[5], 0)
    XCTAssertEqual(report.bytes[52], 1)

    // Cancellation is the same terminal transition, even when the cancelled
    // contact had only just occupied its slot.
    translator.touchReport([
      sample(firstIdentity, 0.5, 0.5, .stationary),
      sample(secondIdentity, 0.4, 0.2, .began),
    ], time: 550_000)
    report = try XCTUnwrap(ring.pop())
    XCTAssertEqual(report.bytes[5], 11)
    translator.touchReport([
      sample(firstIdentity, 0.5, 0.5, .stationary),
      sample(secondIdentity, 0.4, 0.2, .cancelled),
    ], time: 575_000)
    report = try XCTUnwrap(ring.pop())
    XCTAssertEqual(report.bytes[5], 8)
    XCTAssertEqual(report.bytes[52], 1)
    translator.touchReport([sample(firstIdentity, 0.5, 0.5, .stationary)], time: 590_000)
    report = try XCTUnwrap(ring.pop())
    XCTAssertEqual(report.bytes[5], 0)

    translator.setFocused(false, timestampNs: 600_000)
    XCTAssertEqual(ring.pop()?.deviceId, UInt32(HIDKind.keyboard))
    XCTAssertEqual(ring.pop()?.deviceId, UInt32(HIDKind.pointer))
    XCTAssertEqual(ring.pop()?.deviceId, UInt32(HIDKind.tablet))
    XCTAssertEqual(ring.pop()?.deviceId, UInt32(HIDKind.tablet))
    let touchReset = try XCTUnwrap(ring.pop())
    XCTAssertEqual(touchReset.deviceId, UInt32(HIDKind.touch))
    XCTAssertEqual(touchReset.bytes[0], 0)
    XCTAssertEqual(touchReset.bytes[52], 0)
    XCTAssertEqual(ring.pop()?.deviceId, UInt32(HIDKind.consumer))
    withExtendedLifetime(driver) {}
  }

  @MainActor func testTabletSwitchesExposeButtonsAndEraserEnd() throws {
    let (host, endpoint) = LoopbackChannel.pair()
    let ring = InputRing(capacity: 8)!
    let driver = MacHIDDriver(channel: endpoint, ring: ring)
    let translator = HIDEventTranslator(channel: host)
    translator.setFocused(true)

    translator.tabletReport(
      isPoint: false, x: 0, y: 0, pressure: 0, tiltX: 0, tiltY: 0, rotation: 0,
      buttonMask: [], proximityType: .eraser, enteringProximity: true, time: 10)
    var report = try XCTUnwrap(ring.pop())
    XCTAssertEqual(report.deviceId, 3)
    XCTAssertEqual(report.bytes[0] & 0x32, 0x32, "the eraser end enters inverted")
    XCTAssertEqual(report.timestampNs, 10)

    translator.tabletReport(
      isPoint: true, x: 32768, y: 16384, pressure: 0, tiltX: 0, tiltY: 0, rotation: 0,
      buttonMask: [.penTip, .penLowerSide, .penUpperSide], proximityType: .unknown,
      enteringProximity: true, time: 11)
    report = try XCTUnwrap(ring.pop())
    XCTAssertEqual(report.bytes[0] & 0x3f, 0x3f, "points keep eraser inversion and both barrel buttons")
    XCTAssertEqual(UInt16(report.bytes[1]) | UInt16(report.bytes[2]) << 8, 32768)
    XCTAssertEqual(UInt16(report.bytes[3]) | UInt16(report.bytes[4]) << 8, 16384)

    translator.tabletReport(
      isPoint: false, x: 0, y: 0, pressure: 0, tiltX: 0, tiltY: 0, rotation: 0,
      buttonMask: [], proximityType: .pen, enteringProximity: true, time: 12)
    XCTAssertEqual(ring.pop()?.bytes[0], 2)
    translator.tabletReport(
      isPoint: true, x: 0, y: 0, pressure: 1, tiltX: 0, tiltY: 0, rotation: 0,
      buttonMask: [], proximityType: .unknown, enteringProximity: true, time: 13)
    report = try XCTUnwrap(ring.pop())
    XCTAssertEqual(report.bytes[0] & 0x33, 3, "pressure is the tip fallback and inversion is cleared")
    withExtendedLifetime(driver) {}
  }

  func testTabletDescriptorNamesEverySwitchBit() {
    var page = 0, usages: [Int] = [], firstInput: [Int] = []
    var index = 0
    while index < HIDDescriptors.tablet.count {
      let prefix = HIDDescriptors.tablet[index]; index += 1
      let length = Int(prefix & 3) == 3 ? 4 : Int(prefix & 3)
      var value = 0
      for byte in 0..<length { value |= Int(HIDDescriptors.tablet[index + byte]) << (byte * 8) }
      switch prefix & 0xfc {
      case 0x04: page = value
      case 0x08: usages.append((page << 16) | value)
      case 0x80:
        firstInput = Array(usages.prefix(6))
        index = HIDDescriptors.tablet.count
      default: break
      }
      index += length
    }
    XCTAssertEqual(firstInput, [
      (0x0d << 16) | 0x42, (0x0d << 16) | 0x32,
      (0x09 << 16) | 1, (0x09 << 16) | 2,
      (0x0d << 16) | 0x3c, (0x0d << 16) | 0x45,
    ])
  }

  func testDescriptorSizes() {
    for (descriptor, expected, output) in [(HIDDescriptors.keyboard,64,8),(HIDDescriptors.pointer,72,0),
      (HIDDescriptors.tablet,104,0),(HIDDescriptors.gestures,136,0),(HIDDescriptors.consumer,16,0),
      (HIDDescriptors.touch,424,0)] {
      var index = 0, size = 0, count = 0, inputBits = 0, outputBits = 0, depth = 0
      while index < descriptor.count {
        let prefix = descriptor[index]; index += 1
        let n = Int(prefix & 3) == 3 ? 4 : Int(prefix & 3)
        XCTAssertLessThanOrEqual(index+n, descriptor.count)
        var value = 0
        for j in 0..<n { value |= Int(descriptor[index+j]) << (j*8) }
        switch prefix & 0xfc {
        case 0x74: size = value
        case 0x94: count = value
        case 0x80: inputBits += size*count
        case 0x90: outputBits += size*count
        case 0xa0: depth += 1
        case 0xc0: depth -= 1
        default: break
        }
        index += n
      }
      XCTAssertEqual(inputBits, expected); XCTAssertEqual(outputBits, output); XCTAssertEqual(depth, 0)
    }
  }
}
