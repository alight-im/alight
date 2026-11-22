import HIDInput
import PS2Input
import TarwinDeviceKit
import XCTest

/// A scripted 8042 with one keyboard, for what QEMU's cannot be made to
/// do: missing or broken hardware, a keyboard that resets itself, and
/// ports that answer with noise.
final class Chip: PS2PortBackend, PS2Delay, @unchecked Sendable {
  var present = true
  var selfTest: UInt8 = 0x55
  var secondPort = false
  var keyboardAnswers = true
  var noise: UInt64?
  var configuration: UInt8 = 0x45
  var queue: [UInt8] = []
  var lights: UInt8 = 0
  var accesses = 0
  private var pending: UInt8?
  private var expectArgument: UInt8?
  private var scanning = false

  private func random() -> UInt8 {
    noise = noise! &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return UInt8(truncatingIfNeeded: noise! >> 33)
  }
  func wait(microseconds: UInt64) { accesses += 1 }
  func load8(port: UInt16) -> Result<UInt8, DriverError> {
    accesses += 1
    if noise != nil { return .success(random()) }
    guard present else { return .success(0xff) }
    if port == 0x64 { return .success(queue.isEmpty ? 0x04 : 0x05) }
    return .success(queue.isEmpty ? 0 : queue.removeFirst())
  }
  func store8(port: UInt16, value: UInt8) -> Result<Void, DriverError> {
    accesses += 1
    guard present, noise == nil else { return .success(()) }
    if port == 0x64 {
      switch value {
      case 0x20: queue.append(configuration)
      case 0x60: pending = 0x60
      case 0xaa: queue.append(selfTest)
      case 0xa8: if secondPort { configuration &= ~0x20 }
      case 0xa7: configuration |= 0x20
      case 0xab, 0xa9: queue.append(0)
      default: break
      }
      return .success(())
    }
    if pending == 0x60 {
      configuration = value
      pending = nil
      return .success(())
    }
    guard keyboardAnswers else { return .success(()) }
    if let command = expectArgument {
      expectArgument = nil
      queue.append(0xfa)
      if command == 0xed { lights = value }
      if command == 0xf0, value == 0 { queue.append(0x02) }
      return .success(())
    }
    switch value {
    case 0xff: queue += [0xfa, 0xaa]
    case 0xf2: queue += [0xfa, 0xab, 0x83]
    case 0xed, 0xf0:
      expectArgument = value
      queue.append(0xfa)
    default: queue.append(0xfa)
    }
    return .success(())
  }
}

final class FaultTests: XCTestCase {
  func testAbsentOrBrokenControllersAreRefused() {
    let absent = Chip()
    absent.present = false
    XCTAssertThrowsError(try I8042Controller(ports: absent, delay: absent))
    let broken = Chip()
    broken.selfTest = 0xfc
    XCTAssertThrowsError(try I8042Controller(ports: broken, delay: broken))
  }

  func testAControllerWithNothingPluggedInComesUpEmpty() throws {
    let chip = Chip()
    chip.keyboardAnswers = false
    let controller = try I8042Controller(ports: chip, delay: chip)
    XCTAssertTrue(controller.devices.isEmpty)
    do {
      _ = try PS2HIDDriver(
        controller: controller, port: .first, writer: RingMemory().writer(device: 1))
      XCTFail("a driver was made for an empty port")
    } catch {}
    // A keyboard is plugged in later and says so.
    chip.keyboardAnswers = true
    chip.queue.append(0xaa)
    XCTAssertEqual(try controller.poll().get().map(\.byte), [0xaa])
    XCTAssertEqual(try controller.replugged(.first).get(), .keyboard)
    XCTAssertEqual(controller.devices, [.first: .keyboard])
  }

  func testAKeyboardThatResetsItselfLetsGoOfItsKeysAndKeepsItsLights() throws {
    let chip = Chip()
    let controller = try I8042Controller(ports: chip, delay: chip)
    XCTAssertEqual(controller.devices, [.first: .keyboard])
    var listener = Listener()
    var keyboard = try PS2HIDDriver(
      controller: controller, port: .first, writer: listener.memory.writer(device: 1))
    let layout = keyboard.device.descriptor
    var lights = try XCTUnwrap(HIDReportBuilder(.output, reportID: 0, descriptor: layout))
    try lights.set(HIDUsage(page: 8, id: 1), to: 1, descriptor: layout)
    try keyboard.device.send(lights.bytes).get()
    let lit = chip.lights
    XCTAssertNotEqual(lit, 0)

    func feed(_ bytes: [UInt8]) throws -> [PS2ByteOutcome] {
      chip.queue += bytes
      return try controller.poll().get().map {
        try keyboard.received($0.byte, timestampNanoseconds: 1).get()
      }
    }
    _ = try feed([0x1c, 0x12])
    XCTAssertEqual(try listener.events().last.map { try keysDown($0.report, layout) }, [0x04, 0xe1])
    chip.lights = 0
    // The keyboard browns out and announces itself again.
    let outcomes = try feed([0xaa])
    XCTAssertFalse(outcomes.contains { if case .replaced = $0 { true } else { false } })
    XCTAssertEqual(try listener.events().last.map { try keysDown($0.report, layout) }, [])
    XCTAssertEqual(chip.lights, lit)
    _ = try feed([0x1c])
    XCTAssertEqual(try listener.events().last.map { try keysDown($0.report, layout) }, [0x04])

    // One that never comes back is reported as gone.
    chip.keyboardAnswers = false
    XCTAssertEqual(try feed([0xaa]).last, .replaced(now: nil))
  }

  func testDamagedAndMeaninglessBytesNeverBecomeKeys() throws {
    let chip = Chip()
    let controller = try I8042Controller(ports: chip, delay: chip)
    var listener = Listener()
    var keyboard = try PS2HIDDriver(
      controller: controller, port: .first, writer: listener.memory.writer(device: 1))
    let layout = keyboard.device.descriptor
    func feed(_ bytes: [UInt8]) throws {
      chip.queue += bytes
      for (_, byte) in try controller.poll().get() {
        _ = try keyboard.received(byte, timestampNanoseconds: 1).get()
      }
    }
    // Codes no key has, stray acknowledgements, the invented shifts.
    try feed([0x02, 0x7f, 0xfa, 0xfe, 0xee, 0xe0, 0x12, 0xe0, 0xf0, 0x12, 0xf0, 0x02])
    XCTAssertTrue(listener.events().isEmpty)
    // An overrun means the keyboard no longer knows what is held.
    try feed([0x1c, 0x1b, 0x00])
    XCTAssertEqual(try listener.events().last.map { try keysDown($0.report, layout) }, [])
    // A release of a key that is not down changes nothing.
    try feed([0xf0, 0x1c])
    XCTAssertTrue(listener.events().isEmpty)
    // Every byte value in every order leaves a report the descriptor accepts.
    var seed: UInt64 = 7
    var noise: [UInt8] = []
    for _ in 0..<20_000 {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      let byte = UInt8(truncatingIfNeeded: seed >> 33)
      if byte != 0xaa { noise.append(byte) }
    }
    for start in stride(from: 0, to: noise.count, by: 100) {
      try feed(Array(noise[start..<min(start + 100, noise.count)]))
      for event in listener.events() { _ = try keysDown(event.report, layout) }
    }
  }

  func testNoiseOnThePortsNeverTrapsOrHangs() {
    for seed in 1...300 as ClosedRange<UInt64> {
      let chip = Chip()
      chip.noise = seed
      if let controller = try? I8042Controller(ports: chip, delay: chip) {
        _ = controller.poll()
        _ = controller.replugged(.first)
        _ = controller.suspend(wake: [.first])
        _ = controller.resume()
        _ = controller.poll()
      }
      XCTAssertLessThan(chip.accesses, 2_000_000)
    }
  }
}
