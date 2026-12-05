import HIDInput
import PS2Input
import TarwinDeviceKit
import XCTest

/// A scripted active-multiplexing 8042. The model is at the controller
/// boundary: loopback mode detection, per-port output commands, four muxed
/// device ports behind the one auxiliary interrupt, and the status encoding
/// that carries the mux port number in its top bits.
final class MuxChip: PS2PortBackend, PS2Delay, @unchecked Sendable {
  struct Device {
    enum Kind { case keyboard, mouse }
    let kind: Kind
    var argument: UInt8?

    mutating func receive(_ byte: UInt8) -> [UInt8] {
      if let command = argument {
        argument = nil
        var answer: [UInt8] = [0xfa]
        if command == 0xf0, byte == 0 { answer.append(0x02) }
        return answer
      }
      switch byte {
      case 0xff:
        return kind == .mouse ? [0xfa, 0xaa, 0x00] : [0xfa, 0xaa]
      case 0xf2:
        return kind == .mouse ? [0xfa, 0x00] : [0xfa, 0xab, 0x83]
      case 0xed, 0xf0, 0xf3, 0xe8:
        argument = byte
        return [0xfa]
      default:
        return [0xfa]
      }
    }
  }

  private struct Output {
    let status: UInt8
    let byte: UInt8
  }

  var version: UInt8 = 0x12
  var configuration: UInt8 = 0x45
  var muxed = false
  var muxEnabled = [false, false, false, false]
  var devices: [Int: Device]
  private var outputs: [Output] = []
  private var pendingConfiguration = false
  private var loopback = false
  private var loopStep = 0
  private var muxPrefix: Int?
  private(set) var sent: [(port: PS2Port, byte: UInt8)] = []
  private(set) var nanoseconds: UInt64 = 0

  init(devices: [Int: Device.Kind] = [0: .keyboard, 2: .mouse]) {
    self.devices = devices.mapValues { Device(kind: $0) }
  }

  func wait(microseconds: UInt64) { nanoseconds += microseconds * 1000 }

  private func enqueue(_ byte: UInt8, status: UInt8) {
    outputs.append(Output(status: status, byte: byte))
  }

  private func enqueueControl(_ byte: UInt8) { enqueue(byte, status: 0) }

  private func enqueueAuxiliary(_ byte: UInt8) { enqueue(byte, status: 0x20) }

  private func enqueueDevice(_ index: Int, _ byte: UInt8) {
    enqueue(byte, status: 0x20 | UInt8(index << 6))
  }

  /// Puts device input behind the controller's output buffer as hardware
  /// would deliver it.
  func input(_ port: PS2Port, _ bytes: [UInt8]) {
    for byte in bytes {
      if let index = port.muxIndex {
        enqueueDevice(index, byte)
      } else {
        enqueue(byte, status: port == .second ? 0x20 : 0)
      }
    }
  }

  /// A multiplexer error byte: bit 2, not the legacy parity/timeout bits.
  func inputMuxError(_ index: Int, _ byte: UInt8 = 0xfe) {
    enqueue(byte, status: 0x20 | UInt8(index << 6) | 0x04)
  }

  private func looped(_ byte: UInt8) {
    var answer = byte
    switch (loopStep, byte) {
    case (0, 0xf0):
      loopStep = 1
    case (1, 0x56):
      loopStep = 2
    case (2, 0xa4):
      answer = version
      loopStep = 0
      enqueueAuxiliary(answer)
      muxed = true
      return
    default:
      loopStep = 0
    }
    enqueueAuxiliary(answer)
  }

  func load8(port: UInt16) -> Result<UInt8, DriverError> {
    if port == 0x64 {
      guard let first = outputs.first else { return .success(0) }
      return .success(0x01 | first.status)
    }
    guard !outputs.isEmpty else { return .success(0) }
    return .success(outputs.removeFirst().byte)
  }

  func store8(port: UInt16, value: UInt8) -> Result<Void, DriverError> {
    if port == 0x64 {
      switch value {
      case 0x20: enqueueControl(configuration)
      case 0x60: pendingConfiguration = true
      case 0xaa: enqueueControl(0x55)
      case 0xab, 0xa9: enqueueControl(0)
      case 0xad: configuration |= 0x10
      case 0xae: configuration &= ~0x10
      case 0xa7, 0xa8:
        if let index = muxPrefix {
          muxEnabled[index] = value == 0xa8
          muxPrefix = nil
        } else if value == 0xa7 {
          configuration |= 0x20
        } else {
          configuration &= ~0x20
        }
      case 0xd3: loopback = true
      case 0x90...0x93: muxPrefix = Int(value - 0x90)
      default: break
      }
      return .success(())
    }

    if pendingConfiguration {
      configuration = value
      pendingConfiguration = false
      return .success(())
    }
    if loopback {
      loopback = false
      looped(value)
      return .success(())
    }
    if let index = muxPrefix {
      muxPrefix = nil
      sent.append((.mux(index), value))
      guard muxEnabled[index], var device = devices[index] else { return .success(()) }
      for answer in device.receive(value) { enqueueDevice(index, answer) }
      devices[index] = device
      return .success(())
    }
    sent.append((.first, value))
    return .success(())
  }
}

final class MuxTests: XCTestCase {
  func testMultiplexedPortsAreFoundEnabledAndRouted() throws {
    let chip = MuxChip()
    let controller = try I8042Controller(
      ports: chip, delay: chip, timestampNanoseconds: { chip.nanoseconds })
    XCTAssertTrue(controller.multiplexed)
    XCTAssertEqual(controller.muxVersion, 0x12)
    XCTAssertEqual(controller.devices, [.mux0: .keyboard, .mux2: .mouse(wheel: false, extraButtons: false)])
    XCTAssertEqual(chip.muxEnabled, [true, true, true, true])
    XCTAssertTrue(chip.sent.contains { $0.port == .mux0 && $0.byte == 0xf2 })
    XCTAssertTrue(chip.sent.contains { $0.port == .mux2 && $0.byte == 0xf2 })
    XCTAssertFalse(chip.sent.contains { $0.port == .second })

    chip.input(.mux0, [0x1c])
    // A controller quirk: the error bit is set, but the byte is valid data.
    // Because it follows mux0 input immediately, it belongs to mux0 rather
    // than the confused port number in the status bits.
    chip.inputMuxError(1, 0x41)
    chip.input(.mux2, [0x08, 1, 2])
    XCTAssertEqual(
      try controller.poll().get().map { "\($0.port.rawValue):\($0.byte)" },
      ["2:28", "2:65", "4:8", "4:1", "4:2"])

    chip.inputMuxError(3)
    XCTAssertEqual(try controller.poll().get().map { "\($0.port.rawValue):\($0.byte)" }, ["5:255"])
  }

  func testMuxWakeSelectionAndResumeRestorePorts() throws {
    let chip = MuxChip()
    let controller = try I8042Controller(ports: chip, delay: chip)
    try controller.suspend(wake: [.mux2]).get()
    XCTAssertEqual(chip.muxEnabled, [false, false, true, false])

    chip.input(.mux2, [0x08, 1, 2])
    XCTAssertEqual(try controller.resume().get(), [])
    XCTAssertEqual(chip.muxEnabled, [true, true, true, true])
    XCTAssertEqual(controller.devices, [.mux0: .keyboard, .mux2: .mouse(wheel: false, extraButtons: false)])
    XCTAssertEqual(
      try controller.poll().get().map { "\($0.port.rawValue):\($0.byte)" },
      ["4:8", "4:1", "4:2"])
  }

  func testMuxWakeBytesSurviveAControllerReset() throws {
    let chip = MuxChip()
    let controller = try I8042Controller(ports: chip, delay: chip)
    try controller.suspend(wake: [.mux2]).get()
    chip.input(.mux2, [0x08, 1, 2])
    // A configuration the resume path cannot recognize means the controller
    // was reset while asleep; the bytes that woke it are still input.
    chip.configuration ^= 0x01
    XCTAssertEqual(try controller.resume().get(), [])
    XCTAssertTrue(controller.multiplexed)
    XCTAssertEqual(
      try controller.poll().get().map { "\($0.port.rawValue):\($0.byte)" },
      ["4:8", "4:1", "4:2"])
  }

  func testPhysicalAuxiliaryWakeArmsTheMuxDevicesBehindIt() async throws {
    let chip = MuxChip()
    let environment = DriverTests.Environment(backend: chip, waiter: chip)
    let driver = PS2ControllerDriver(environment: environment, port: 70, firstKey: 71, secondKey: 72)
    try await driver.start(context: DriverContext(backend: DriverTests.Manager()), restart: nil).get()
    driver.armWake([.second])
    try await driver.suspend(target: .off).get()
    XCTAssertEqual(chip.muxEnabled, [true, false, true, false])
    try await driver.resume().get()
  }

  func testDeviceKitDriverPublishesMuxDevicesOnTheSharedInterrupt() async throws {
    let chip = MuxChip()
    let environment = DriverTests.Environment(backend: chip, waiter: chip)
    let manager = DriverTests.Manager()
    let driver = PS2ControllerDriver(environment: environment, port: 70, firstKey: 71, secondKey: 72)
    try await driver.start(context: DriverContext(backend: manager), restart: nil).get()

    let children = manager.children.values.sorted {
      ($0.busLocalAddress.first ?? 0) < ($1.busLocalAddress.first ?? 0)
    }
    XCTAssertEqual(children.map(\.name), ["keyboard", "mouse"])
    XCTAssertEqual(children.map(\.busLocalAddress), [[2], [4]])

    // Empty rings put the input service to sleep, so the first report on each
    // logical device must wake it even though both share one interrupt.
    XCTAssertTrue(environment.events(.mux0).isEmpty)
    XCTAssertTrue(environment.events(.mux2).isEmpty)
    chip.input(.mux0, [0x1c])
    chip.input(.mux2, [0x08, 1, 2])
    driver.interruptDelivered(port: .second)
    XCTAssertEqual(environment.lines[.second]?.completions, 1)

    let keyEvents = environment.events(.mux0)
    let keyboard = try XCTUnwrap(manager.endpoints[manager.child("keyboard")!] as? PS2InputEndpoint)
    let layout = try HIDReportDescriptor(bytes: keyboard.reportDescriptor)
    XCTAssertEqual(try keyEvents.last.map { try keysDown($0.report, layout) }, [0x04])
    XCTAssertFalse(environment.events(.mux2).isEmpty)
    XCTAssertGreaterThan(environment.signals[.mux0] ?? 0, 0)
    XCTAssertGreaterThan(environment.signals[.mux2] ?? 0, 0)
  }
}
