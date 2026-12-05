import GPIOBus
import I2CBus
import PL061GPIO
import PL061Simulation
import PlatformBuses
import PlatformDevices
import Synchronization
import TarwinDeviceKit
import XCTest

/// The shipped PL061 line logic over the controller's register model, as
/// the controller its driver registers.
private final class Lines: GPIOController {
  let model: SimulatedPL061
  private let lines: Mutex<PL061Lines>
  init(_ model: SimulatedPL061 = SimulatedPL061()) throws {
    self.model = model
    lines = Mutex(try PL061Lines(backend: model, interrupts: false))
  }
  var lineCount: Int { PL061Lines.lineCount }
  private func attempt<T>(_ body: (inout PL061Lines) throws(DriverError) -> T)
    -> Result<T, DriverError>
  {
    lines.withLock { lines in
      do throws(DriverError) { return .success(try body(&lines)) } catch { return .failure(error) }
    }
  }
  func configure(line: Int, _ direction: GPIODirection) -> Result<Void, DriverError> {
    attempt { lines throws(DriverError) in try lines.configure(line: line, direction) }
  }
  func read(line: Int) -> Result<Bool, DriverError> {
    attempt { lines throws(DriverError) in try lines.level(line: line) }
  }
  func write(line: Int, high: Bool) -> Result<Void, DriverError> {
    attempt { lines throws(DriverError) in try lines.drive(line: line, high: high) }
  }
  func interrupt(line: Int, trigger: GPIOTrigger) -> Result<any InterruptSourceBackend, DriverError>
  { .failure(.unsupported("no interrupts")) }
  func releaseInterrupt(line: Int) -> Result<Void, DriverError> { .success(()) }
}

/// An I2C bus with register-map devices on it: the first byte written
/// selects a register, the rest are stored from there, and reads continue
/// from the register selected. Everything on the wire is kept.
private final class Bus: I2CController, @unchecked Sendable {
  struct Transfer: Equatable {
    let address: UInt16
    let write: [UInt8]
    let readLength: Int
  }
  var devices: [UInt16: [UInt8]] = [:]
  var selected: [UInt16: Int] = [:]
  var transfers: [Transfer] = []
  var failure: DriverError?

  func transfer(to target: I2CTarget, write: [UInt8], readLength: Int)
    -> Result<[UInt8], DriverError>
  {
    transfers.append(Transfer(address: target.address, write: write, readLength: readLength))
    if let failure { return .failure(failure) }
    guard var cells = devices[target.address] else { return .failure(.deviceNotResponding) }
    var at = selected[target.address] ?? 0
    if let register = write.first {
      at = Int(register)
      for byte in write.dropFirst() {
        cells[at % cells.count] = byte
        at += 1
      }
      devices[target.address] = cells
      at = Int(register)
    }
    var answer: [UInt8] = []
    for _ in 0..<readLength {
      answer.append(cells[at % cells.count])
      at += 1
    }
    selected[target.address] = at
    return .success(answer)
  }
}

/// Firmware reaching GPIO controllers and I2C devices through the drivers
/// that own them (`BusRegionHost`).
final class BusRegionTests: XCTestCase {
  private typealias Descriptors = I2CDescriptionTests

  private static let table: [AML.Code] = [
    AML.scope(
      "\\_SB_",
      [
        AML.device(
          "GPO0",
          [
            AML.name("_HID", AML.string("ARMH0061")),
            AML.name("AVBL", AML.integer(0)),
            AML.method(
              "_REG", arguments: 2,
              [
                AML.if(
                  AML.equal(AML.argument(0), AML.integer(UInt64(AMLSpace.generalPurposeIO))),
                  [AML.store(AML.argument(1), AML.call("AVBL"))])
              ]),
            AML.region("PINS", space: AMLSpace.generalPurposeIO, base: 0, length: 8),
            AML.field(
              "PINS", flags: 0x01,
              elements: [
                .connection(Descriptors.gpio("\\_SB.GPO0", pins: [2, 3], flags: 1, connection: 1)),
                .unit("SWCH", 2),
                .connection(Descriptors.gpio("\\_SB.GPO0", pins: [6, 7], flags: 0, connection: 1)),
                .unit("LEDS", 2),
                .connection(Descriptors.gpio("\\_SB.GPO0", pins: [4], flags: 2, connection: 1)),
                .unit("OUTP", 1),
                .connection(Descriptors.gpio("\\_SB.GPO0", pins: [9], flags: 0, connection: 1)),
                .unit("NONE", 1),
              ]),
          ]),
        AML.device(
          "I2C1",
          [
            AML.name("_HID", AML.string("ACME0B00")),
            AML.region("GAUG", space: AMLSpace.genericSerialBus, base: 0, length: 0x100),
            AML.field(
              "GAUG", flags: 0x05,
              elements: [
                .connection(Descriptors.serialBus("\\_SB.I2C1", address: 0x0b, hertz: 100_000)),
                .access(type: 0x05, attribute: 0x06), .gap(0x08 * 8), .unit("BYTE", 8),
                .access(type: 0x05, attribute: 0x08), .unit("WORD", 8),
                .access(type: 0x05, attribute: 0x0a), .gap(0x16 * 8), .unit("BLCK", 8),
                .access(type: 0x05, attribute: 0x0b, length: 3), .gap(0x0f * 8),
                .unit("MANY", 8),
                .access(type: 0x05, attribute: 0x0c), .unit("CALL", 8),
                .access(type: 0x05, attribute: 0x02), .unit("QUIK", 8),
                .connection(Descriptors.serialBus("\\_SB.I2C1", address: 0x33, hertz: 100_000)),
                .access(type: 0x05, attribute: 0x06), .unit("GONE", 8),
              ]),
          ]),
      ]),
    AML.method("SETL", arguments: 1, [AML.store(AML.argument(0), AML.call("\\_SB_.GPO0.LEDS"))]),
    AML.method("SETS", arguments: 1, [AML.store(AML.argument(0), AML.call("\\_SB_.GPO0.SWCH"))]),
    AML.method("SETO", arguments: 1, [AML.store(AML.argument(0), AML.call("\\_SB_.GPO0.OUTP"))]),
    // Stores the buffer in Arg1 to the field Arg0 selects; the bus's answer.
    AML.method(
      "SEND", arguments: 2,
      [
        AML.if(
          AML.equal(AML.argument(0), AML.integer(0)),
          [AML.return(AML.store(AML.argument(1), AML.call("\\_SB_.I2C1.BYTE")))]),
        AML.if(
          AML.equal(AML.argument(0), AML.integer(1)),
          [AML.return(AML.store(AML.argument(1), AML.call("\\_SB_.I2C1.WORD")))]),
        AML.if(
          AML.equal(AML.argument(0), AML.integer(2)),
          [AML.return(AML.store(AML.argument(1), AML.call("\\_SB_.I2C1.BLCK")))]),
        AML.if(
          AML.equal(AML.argument(0), AML.integer(3)),
          [AML.return(AML.store(AML.argument(1), AML.call("\\_SB_.I2C1.MANY")))]),
        AML.return(AML.store(AML.argument(1), AML.call("\\_SB_.I2C1.CALL"))),
      ]),
  ]

  private func machine() throws -> (platform: ACPIPlatform, host: BusRegionHost) {
    let host = BusRegionHost()
    let platform = try ACPIPlatform.make(definitionBlocks: [AML.table(Self.table)], host: host)
      .get()
    return (platform, host)
  }
  private func value(_ platform: ACPIPlatform, _ path: String, _ arguments: [AMLValue] = [])
    -> AMLValue?
  { try? platform.namespace.evaluate(path, arguments: arguments).get() }
  private func refused(_ platform: ACPIPlatform, _ path: String, _ arguments: [AMLValue] = [])
    -> Bool
  {
    if case .failure(.regionRefused) = platform.namespace.evaluate(path, arguments: arguments) {
      return true
    }
    return false
  }

  func testFirmwareReadsAndDrivesTheControllersLines() throws {
    let (platform, host) = try machine()
    let gpio = try Lines()
    gpio.model.drive(line: 3, high: true)

    // Before the controller's driver has started there are no pins.
    XCTAssertTrue(refused(platform, "\\_SB_.GPO0.SWCH"))
    host.attachGPIO("\\_SB_.GPO0", gpio)
    XCTAssertEqual(value(platform, "\\_SB_.GPO0.AVBL"), .integer(0))
    XCTAssertNil(platform.connectBus("\\_SB_.GPO0", space: AMLSpace.generalPurposeIO).error)
    XCTAssertEqual(value(platform, "\\_SB_.GPO0.AVBL"), .integer(1))

    XCTAssertEqual(value(platform, "\\_SB_.GPO0.SWCH"), .integer(0b10))
    gpio.model.drive(line: 2, high: true)
    XCTAssertEqual(value(platform, "\\_SB_.GPO0.SWCH"), .integer(0b11))

    // Driving a line that was an input makes it an output at that level;
    // driving it again only changes the level.
    XCTAssertFalse(gpio.model.isOutput(line: 6))
    XCTAssertNotNil(value(platform, "\\SETL", [.integer(0b01)]))
    XCTAssertTrue(gpio.model.isOutput(line: 6) && gpio.model.isOutput(line: 7))
    XCTAssertEqual([gpio.model.level(line: 6), gpio.model.level(line: 7)], [true, false])
    XCTAssertNotNil(value(platform, "\\SETL", [.integer(0b10)]))
    XCTAssertEqual([gpio.model.level(line: 6), gpio.model.level(line: 7)], [false, true])
    XCTAssertEqual(value(platform, "\\_SB_.GPO0.LEDS"), .integer(0b10))
    // Each level was driven once.
    XCTAssertEqual(gpio.model.history(line: 6).suffix(2), [true, false])
    XCTAssertEqual(gpio.model.history(line: 7).suffix(2), [false, true])

    // Pins firmware may only read stay inputs; an output-only pin can be
    // driven but never sampled back through firmware; and a pin the
    // controller does not have is refused.
    XCTAssertTrue(refused(platform, "\\SETS", [.integer(0)]))
    XCTAssertFalse(gpio.model.isOutput(line: 2) || gpio.model.isOutput(line: 3))
    XCTAssertTrue(refused(platform, "\\_SB_.GPO0.OUTP"))
    XCTAssertNotNil(value(platform, "\\SETO", [.integer(1)]))
    XCTAssertTrue(gpio.model.isOutput(line: 4) && gpio.model.level(line: 4))
    XCTAssertTrue(refused(platform, "\\_SB_.GPO0.NONE"))
    XCTAssertTrue(gpio.model.findings.isEmpty, "\(gpio.model.findings)")

    // The controller going away takes its pins with it.
    host.detachGPIO("\\_SB_.GPO0")
    XCTAssertNil(
      platform.connectBus("\\_SB_.GPO0", space: AMLSpace.generalPurposeIO, connected: false).error)
    XCTAssertEqual(value(platform, "\\_SB_.GPO0.AVBL"), .integer(0))
    XCTAssertTrue(refused(platform, "\\_SB_.GPO0.LEDS"))
  }

  func testSerialBusProtocolsAreTheSMBusOnesOnTheWire() throws {
    let (platform, host) = try machine()
    let bus = Bus()
    var cells = [UInt8](repeating: 0, count: 0x40)
    cells[0x08] = 0x5a
    cells[0x09] = 0x34
    cells[0x0a] = 0x12
    cells[0x20...0x23] = [3, 0x41, 0x42, 0x43]
    cells[0x21 + 3] = 0xff
    bus.devices[0x0b] = cells
    XCTAssertTrue(refused(platform, "\\_SB_.I2C1.BYTE"))
    host.attachI2C("\\_SB_.I2C1", bus)

    // Byte and word: the command, then the data after a repeated start.
    XCTAssertEqual(value(platform, "\\_SB_.I2C1.BYTE"), .buffer([0, 1, 0x5a]))
    XCTAssertEqual(value(platform, "\\_SB_.I2C1.WORD"), .buffer([0, 2, 0x34, 0x12]))
    XCTAssertEqual(
      bus.transfers,
      [
        .init(address: 0x0b, write: [0x08], readLength: 1),
        .init(address: 0x0b, write: [0x09], readLength: 2),
      ])
    bus.transfers = []

    XCTAssertEqual(
      value(platform, "\\SEND", [.integer(0), .buffer([0, 1, 0xc3])]), .buffer([0, 1, 0xc3]))
    XCTAssertEqual(
      value(platform, "\\SEND", [.integer(1), .buffer([0, 2, 0xcd, 0xab])])
        .map { if case .buffer(let bytes) = $0 { bytes[0] } else { 0xff } }, SerialBusStatus.ok)
    XCTAssertEqual(
      bus.transfers.map(\.write), [[0x08, 0xc3], [0x09, 0xcd, 0xab]])
    XCTAssertEqual(Array(bus.devices[0x0b]![0x08...0x0a]), [0xc3, 0xcd, 0xab])
    bus.transfers = []

    // A block names its own length, in both directions.
    guard case .buffer(let block)? = value(platform, "\\_SB_.I2C1.BLCK") else {
      return XCTFail("block read failed")
    }
    XCTAssertEqual(Array(block.prefix(5)), [0, 3, 0x41, 0x42, 0x43])
    XCTAssertTrue(block.dropFirst(5).allSatisfy { $0 == 0 })
    XCTAssertNotNil(value(platform, "\\SEND", [.integer(2), .buffer([0, 2, 0x61, 0x62, 0x63])]))
    XCTAssertEqual(bus.transfers.last?.write, [0x20, 2, 0x61, 0x62])
    bus.transfers = []

    // A byte-count protocol carries exactly the bytes `AccessAs` names.
    XCTAssertEqual(
      value(platform, "\\SEND", [.integer(3), .buffer([0, 3, 1, 2, 3, 4, 5])]).map {
        if case .buffer(let bytes) = $0 { bytes.count } else { 0 }
      }, 5)
    XCTAssertEqual(bus.transfers.last, .init(address: 0x0b, write: [0x30, 1, 2, 3], readLength: 0))
    XCTAssertEqual(value(platform, "\\_SB_.I2C1.MANY"), .buffer([0, 3, 1, 2, 3]))

    // A process call sends a word and takes the word that answers.
    XCTAssertEqual(
      value(platform, "\\SEND", [.integer(4), .buffer([0, 2, 0x11, 0x22])]),
      .buffer([0, 2, 0x11, 0x22]))
    XCTAssertEqual(bus.transfers.last, .init(address: 0x0b, write: [0x31, 0x11, 0x22], readLength: 2))
  }

  func testWhatTheBusFailsIsAStatusFirmwareReads() throws {
    let (platform, host) = try machine()
    let bus = Bus()
    bus.devices[0x0b] = [UInt8](repeating: 0, count: 0x40)
    host.attachI2C("\\_SB_.I2C1", bus)
    func status(_ path: String) -> UInt8? {
      guard case .buffer(let bytes)? = value(platform, path) else { return nil }
      return bytes.first
    }
    // Nothing at the address; the bus itself failing; the controller gone.
    XCTAssertEqual(status("\\_SB_.I2C1.GONE"), SerialBusStatus.addressNotAcknowledged)
    bus.failure = .hardware(0, "arbitration lost")
    XCTAssertEqual(status("\\_SB_.I2C1.BYTE"), SerialBusStatus.deviceError)
    bus.failure = .deviceRemoved
    XCTAssertEqual(status("\\_SB_.I2C1.BYTE"), SerialBusStatus.accessDenied)
    bus.failure = nil
    XCTAssertEqual(status("\\_SB_.I2C1.BYTE"), SerialBusStatus.ok)

    // A protocol plain I2C cannot carry never reaches the wire.
    let before = bus.transfers.count
    XCTAssertEqual(status("\\_SB_.I2C1.QUIK"), SerialBusStatus.unsupportedProtocol)
    // A block of nothing, or of more than a block may be.
    for sent in [[0, 0], [0, 33] + [UInt8](repeating: 1, count: 40)] as [[UInt8]] {
      guard case .buffer(let answer)? = value(platform, "\\SEND", [.integer(2), .buffer(sent)])
      else { return XCTFail("no answer") }
      XCTAssertEqual(answer.first, SerialBusStatus.unsupportedProtocol)
    }
    XCTAssertEqual(bus.transfers.count, before)

    // A device that claims a block longer than a block is not believed.
    bus.devices[0x0b]![0x20] = 200
    XCTAssertEqual(status("\\_SB_.I2C1.BLCK"), SerialBusStatus.deviceError)
  }

  func testOtherSpacesAndBusesGoToTheHostBehind() throws {
    final class Behind: AMLHost, @unchecked Sendable {
      var transactions = 0
      var pins = 0
      var waits: [UInt64] = []
      func read(space: UInt8, region: String, address: UInt64, bytes: Int) -> UInt64? { 7 }
      func write(space: UInt8, region: String, address: UInt64, bytes: Int, value: UInt64) -> Bool {
        true
      }
      func supportsInterface(_ name: [UInt8]) -> Bool { true }
      func readPins(region: String, connection: [UInt8], first: Int, count: Int) -> UInt64? {
        pins += 1
        return 1
      }
      func transact(_ transaction: AMLTransaction, buffer: inout [UInt8]) -> Bool {
        transactions += 1
        buffer[2] = 0x77
        return true
      }
      func wait(microseconds: UInt64) -> Bool {
        waits.append(microseconds)
        return true
      }
    }
    let behind = Behind()
    let host = BusRegionHost(inner: behind)
    let namespace = AMLNamespace(host: host)
    XCTAssertNotNil(
      try? namespace.load(
        table: AML.table([
          AML.region("MEMR", space: 0, base: 0x1000, length: 1),
          AML.field("MEMR", flags: 0x01, [("MEMF", 8)]),
          AML.region("SMBR", space: AMLSpace.smBus, base: 0x0b00, length: 0x100),
          AML.field(
            "SMBR", flags: 0x05, elements: [.access(type: 0x05, attribute: 0x06), .unit("SMBF", 8)]),
          AML.region("SPIR", space: AMLSpace.genericSerialBus, base: 0, length: 0x100),
          AML.field(
            "SPIR", flags: 0x05,
            elements: [
              .connection(Descriptors.serialBus("\\_SB.SPI1", address: 1, hertz: 1_000_000, type: 2)),
              .access(type: 0x05, attribute: 0x06), .unit("SPIF", 8),
            ]),
          AML.region("PINR", space: AMLSpace.generalPurposeIO, base: 0, length: 1),
          AML.field(
            "PINR", flags: 0x01,
            elements: [.connection([0x8c, 0x02, 0x00, 0x01, 0x01]), .unit("ODDP", 1)]),
          AML.method("WAIT", [AML.stall(3)]),
        ])
      ).get())
    XCTAssertEqual(try? namespace.evaluate("\\MEMF").get(), .integer(7))
    guard case .buffer(let sm)? = try? namespace.evaluate("\\SMBF").get(),
      case .buffer(let spi)? = try? namespace.evaluate("\\SPIF").get()
    else { return XCTFail("not passed on") }
    XCTAssertEqual([sm[2], spi[2]], [0x77, 0x77])
    XCTAssertEqual(behind.transactions, 2)
    XCTAssertEqual(try? namespace.evaluate("\\ODDP").get(), .integer(1))
    XCTAssertEqual(behind.pins, 1)
    XCTAssertNotNil(try? namespace.evaluate("\\WAIT").get())
    XCTAssertEqual(behind.waits, [3])
  }

  /// A pin read and a bus transaction cost the same with one controller
  /// attached and with a thousand.
  func testServingAFieldCostsTheSameHoweverManyControllers() throws {
    func measure(_ controllers: Int) throws -> (transfers: Int, time: Duration) {
      let (platform, host) = try machine()
      let bus = Bus()
      bus.devices[0x0b] = [UInt8](repeating: 0x21, count: 0x40)
      let gpio = try Lines()
      for index in 0..<controllers {
        host.attachI2C("\\_SB_.B\(index)", Bus())
        host.attachGPIO("\\_SB_.G\(index)", gpio)
      }
      host.attachI2C("\\_SB_.I2C1", bus)
      host.attachGPIO("\\_SB_.GPO0", gpio)
      var best = Duration.seconds(1000)
      for _ in 0..<300 {
        bus.transfers = []
        var answers: [AMLValue?] = []
        best = min(
          best,
          ContinuousClock().measure {
            answers = [value(platform, "\\_SB_.I2C1.BYTE"), value(platform, "\\_SB_.GPO0.SWCH")]
          })
        XCTAssertEqual(answers, [.buffer([0, 1, 0x21]), .integer(0)])
      }
      return (bus.transfers.count, best)
    }
    let few = try measure(1)
    let many = try measure(1000)
    print(
      "one bus transaction and one pin read: \(many.time) with 1000 controllers attached (\(many.transfers) transfer), \(few.time) with one (\(few.transfers))"
    )
    XCTAssertEqual(many.transfers, 1)
    XCTAssertEqual(few.transfers, 1)
    XCTAssertLessThan(many.time, few.time * 3)
  }
}
