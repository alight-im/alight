import I2CBus
import I2CHID
import I2CHIDSimulation
import Synchronization
import TarwinDeviceKit
import XCTest

/// The optional idle and legacy-protocol requests of HID over I2C 1.0
/// section 7.2, at the byte level and against device-shaped answers.
final class OptionalRequestTests: XCTestCase {
  /// Records each transaction while passing it to the device unchanged.
  private final class RecordingEndpoint: I2CDeviceEndpoint {
    struct Entry: Equatable, Sendable {
      var write: [UInt8]
      var readLength: Int
    }

    let device: SimulatedI2CHIDDevice
    private let entries = Mutex<[Entry]>([])

    init(_ device: SimulatedI2CHIDDevice) { self.device = device }

    var writes: [[UInt8]] { entries.withLock { $0.map(\.write) } }
    var readLengths: [Int] { entries.withLock { $0.map(\.readLength) } }
    func clear() { entries.withLock { $0.removeAll() } }

    func transfer(write: [UInt8], readLength: Int) -> Result<[UInt8], DriverError> {
      entries.withLock { $0.append(Entry(write: write, readLength: readLength)) }
      return device.transfer(write: write, readLength: readLength)
    }
  }

  private func bring(_ configuration: SimulatedI2CHIDConfiguration) throws
    -> (transport: I2CHIDTransport, device: SimulatedI2CHIDDevice, wire: RecordingEndpoint)
  {
    let device = SimulatedI2CHIDDevice(configuration)
    let wire = RecordingEndpoint(device)
    let transport = try I2CHIDTransport(bus: wire, descriptorRegister: configuration.descriptorRegister)
    try transport.reset().get()
    device.advance(milliseconds: configuration.resetMilliseconds + 1)
    XCTAssertEqual(try transport.readInput().get(), .reset)
    wire.clear()
    XCTAssertEqual(device.findings, [])
    return (transport, device, wire)
  }

  private func optionalDevice(idle: Bool = true, protocolRequests: Bool = true)
    -> SimulatedI2CHIDConfiguration
  {
    var configuration = Fixtures.vendorDevice()
    configuration.idleRequests = idle
    configuration.protocolRequests = protocolRequests
    return configuration
  }

  func testSetIdleWritesTheDataRegisterBeforeTheCommandAndExpandsHighReportIDs() throws {
    let (transport, device, wire) = try bring(optionalDevice())
    try transport.setIdle(reportID: 0x20, durationMilliseconds: 250).get()

    XCTAssertEqual(wire.writes, [
      [6, 0, 4, 0, 250, 0],
      [5, 0, 0x0f, 0x05, 0x20],
    ])
    XCTAssertEqual(wire.readLengths, [0, 0])
    XCTAssertEqual(device.idleRate(reportID: 0x20), 250)
    XCTAssertEqual(device.findings, [])
  }

  func testGetIdleReadsTheLengthPrefixedDataRegisterAndUsesTheSameHighIDEncoding() throws {
    var configuration = optionalDevice()
    configuration.idleMilliseconds[0x20] = 125
    let (transport, device, wire) = try bring(configuration)

    XCTAssertEqual(try transport.getIdle(reportID: 0x20).get(), 125)
    XCTAssertEqual(wire.writes, [[5, 0, 0x0f, 0x04, 0x20, 6, 0]])
    XCTAssertEqual(wire.readLengths, [4])
    XCTAssertEqual(device.dataRegisterBytes, [4, 0, 125, 0])
    XCTAssertEqual(device.findings, [])
  }

  func testIdleRatesBelowTheSentinelUseTwoCommandBytesAndResetRestoresFirmwareValues() throws {
    var configuration = optionalDevice()
    configuration.idleMilliseconds[2] = 40
    let (transport, device, wire) = try bring(configuration)

    try transport.setIdle(reportID: 2, durationMilliseconds: 10).get()
    XCTAssertEqual(wire.writes.last, [5, 0, 2, 5])
    XCTAssertEqual(device.idleRate(reportID: 2), 10)

    device.resetItself()
    XCTAssertEqual(device.idleRate(reportID: 2), 40)
    XCTAssertEqual(device.protocolMode, 1)
    XCTAssertEqual(device.dataRegisterBytes, [])
  }

  func testSetProtocolWritesBootOrReportThroughTheDataRegister() throws {
    let (transport, device, wire) = try bring(optionalDevice())
    try transport.setProtocol(.boot).get()

    XCTAssertEqual(wire.writes, [
      [6, 0, 4, 0, 0, 0],
      [5, 0, 0, 7],
    ])
    XCTAssertEqual(device.protocolMode, 0)

    wire.clear()
    XCTAssertEqual(try transport.getProtocol().get(), .boot)
    XCTAssertEqual(wire.writes, [[5, 0, 0, 6, 6, 0]])
    XCTAssertEqual(wire.readLengths, [4])

    wire.clear()
    try transport.setProtocol(.report).get()
    XCTAssertEqual(wire.writes, [
      [6, 0, 4, 0, 1, 0],
      [5, 0, 0, 7],
    ])
    XCTAssertEqual(device.protocolMode, 1)
    XCTAssertEqual(device.findings, [])
  }

  func testGenericBringUpDoesNotSendLegacyProtocolOrIdleRequests() throws {
    let configuration = optionalDevice()
    let device = SimulatedI2CHIDDevice(configuration)
    var transport = try I2CHIDTransport(bus: device, descriptorRegister: configuration.descriptorRegister)
    let before = device.transactions

    XCTAssertThrowsError(try transport.selectReportProtocol().get())
    XCTAssertNoThrow(try transport.setIdleIndefinite().get())
    XCTAssertEqual(device.transactions, before)
  }

  func testMalformedControlAnswersAreRefusedRatherThanTruncatedToAValue() throws {
    let (transport, device, _) = try bring(optionalDevice())
    let lies: [[UInt8]] = [
      [3, 0, 250, 0],  // the length counts one payload byte, not two
      [5, 0, 250, 0],  // the length claims data outside the four-byte answer
      [2, 0, 250, 0],  // a length with no payload is not a control word
    ]
    for lie in lies {
      device.tamper { write, answer in
        write.count >= 4 && write[1] == 0 && write[2] == 0x0f && write[3] == 0x04 ? lie : answer
      }
      XCTAssertThrowsError(try transport.getIdle(reportID: 0x20).get(), "\(lie)")
    }
    device.tamper(nil)
  }

  func testUnsupportedOptionalRequestsAreIgnoredByTheDeviceAndVisibleToTheTest() throws {
    let (transport, device, _) = try bring(optionalDevice(idle: false, protocolRequests: false))

    guard case .failure(.unsupported) = transport.getIdle(reportID: 0x20) else {
      return XCTFail("an ignored GET_IDLE was not reported unsupported")
    }
    XCTAssertNoThrow(try transport.setIdle(reportID: 0x20, durationMilliseconds: 20).get())
    XCTAssertNil(device.idleRate(reportID: 0x20))
    guard case .failure(.unsupported) = transport.getProtocol() else {
      return XCTFail("an ignored GET_PROTOCOL was not reported unsupported")
    }
    XCTAssertNoThrow(try transport.setProtocol(.boot).get())
    XCTAssertEqual(device.protocolMode, 1)
    XCTAssertTrue(device.findings.contains { $0.contains("GET_IDLE") })
    XCTAssertTrue(device.findings.contains { $0.contains("SET_IDLE") })
    XCTAssertTrue(device.findings.contains { $0.contains("GET_PROTOCOL") })
    XCTAssertTrue(device.findings.contains { $0.contains("SET_PROTOCOL") })
  }

  func testTheDeviceJudgesMalformedDataRegisterAndReservedCommandBitsExactly() throws {
    let configuration = optionalDevice()
    let (transport, device, _) = try bring(configuration)

    // A length of three is internally consistent but is not the four-byte
    // control package SET_IDLE defines; the later command must not take it.
    _ = device.transfer(write: [6, 0, 3, 0, 9], readLength: 0)
    _ = device.transfer(write: [5, 0, 2, 5], readLength: 0)
    XCTAssertNil(device.idleRate(reportID: 2))
    XCTAssertTrue(device.findings.contains { $0.contains("length-four") })
    XCTAssertTrue(device.findings.contains { $0.contains("SET_IDLE without") })

    // Reserved bits in either command byte are punished before the opcode.
    let before = device.findings.count
    _ = device.transfer(write: [5, 0, 0, 0x85], readLength: 0)
    XCTAssertEqual(device.findings.count, before + 1)
    XCTAssertTrue(device.findings.last?.contains("reserved bit") == true)

    // The real transport never emits either malformed form.
    try transport.setIdle(reportID: 2, durationMilliseconds: 9).get()
    XCTAssertEqual(device.idleRate(reportID: 2), 9)
  }
}
