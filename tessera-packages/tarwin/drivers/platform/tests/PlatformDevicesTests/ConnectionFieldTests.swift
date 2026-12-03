import PlatformDevices
import XCTest

/// GPIO controllers and I2C devices as firmware reaches them: pin levels by
/// controller and pin, byte registers by controller and address.
private final class BusHost: AMLHost, @unchecked Sendable {
  struct Pin: Hashable {
    let controller: String
    let pin: UInt16
  }
  struct Device: Hashable {
    let controller: String
    let address: UInt16
  }
  var levels: [Pin: Bool] = [:]
  var registers: [Device: [UInt8]] = [:]
  var transactions: [AMLTransaction] = []
  var pinAccesses = 0
  var memory: [UInt64: UInt8] = [:]

  func read(space: UInt8, region: String, address: UInt64, bytes: Int) -> UInt64? {
    guard space == 0, bytes == 1 else { return nil }
    return UInt64(memory[address] ?? 0)
  }
  func write(space: UInt8, region: String, address: UInt64, bytes: Int, value: UInt64) -> Bool {
    false
  }
  func supportsInterface(_ name: [UInt8]) -> Bool { false }

  private func pins(_ connection: [UInt8], _ first: Int, _ count: Int, writing: Bool) -> [Pin]? {
    guard case .gpio(let controller, let pins, let input, let output)? = acpiConnection(connection),
      writing ? output : input, first + count <= pins.count
    else { return nil }
    return pins[first..<first + count].map { Pin(controller: controller, pin: $0) }
  }
  func readPins(region: String, connection: [UInt8], first: Int, count: Int) -> UInt64? {
    pinAccesses += 1
    guard let pins = pins(connection, first, count, writing: false) else { return nil }
    var value: UInt64 = 0
    for (index, pin) in pins.enumerated() where levels[pin] == true { value |= 1 << UInt64(index) }
    return value
  }
  func writePins(region: String, connection: [UInt8], first: Int, count: Int, value: UInt64) -> Bool
  {
    pinAccesses += 1
    guard let pins = pins(connection, first, count, writing: true) else { return false }
    for (index, pin) in pins.enumerated() { levels[pin] = value >> UInt64(index) & 1 != 0 }
    return true
  }

  /// Byte and multi-byte register access; the status byte says whether the
  /// device answered.
  func transact(_ transaction: AMLTransaction, buffer: inout [UInt8]) -> Bool {
    transactions.append(transaction)
    guard transaction.space == AMLSpace.genericSerialBus,
      case .i2c(let controller, let address, _, _)? = acpiConnection(transaction.connection)
    else { return false }
    let count: Int
    switch transaction.attribute {
    case 0x06: count = 1
    case 0x0b: count = Int(transaction.accessLength)
    default: return false
    }
    let device = Device(controller: controller, address: address)
    let at = Int(transaction.command)
    guard var cells = registers[device], at + count <= cells.count, buffer.count >= 2 + count else {
      buffer[0] = 0x11
      return true
    }
    if transaction.isWrite {
      for index in 0..<count { cells[at + index] = buffer[2 + index] }
      registers[device] = cells
    } else {
      for index in 0..<count { buffer[2 + index] = cells[at + index] }
    }
    buffer[0] = 0
    buffer[1] = UInt8(count)
    return true
  }
}

/// Fields behind a `Connection` (ACPI 6.4 sections 5.5.2.4.5 and
/// 5.5.2.4.6): GPIO pins, and devices on a serial bus that exchange a
/// status, length and data buffer.
final class ConnectionFieldTests: XCTestCase {
  private typealias Descriptors = I2CDescriptionTests

  private func loaded(
    _ body: [AML.Code], host: any AMLHost, file: StaticString = #filePath, line: UInt = #line
  ) -> AMLNamespace {
    let namespace = AMLNamespace(host: host)
    if case .failure(let error) = namespace.load(table: AML.table(body)) {
      XCTFail("load failed: \(error)", file: file, line: line)
    }
    return namespace
  }
  private func integer(
    _ namespace: AMLNamespace, _ path: String, _ arguments: [AMLValue] = []
  ) -> UInt64? {
    if case .success(.integer(let value)) = namespace.evaluate(path, arguments: arguments) {
      return value
    }
    return nil
  }
  private func failure(_ result: Result<AMLValue, AMLError>) -> AMLError? {
    if case .failure(let error) = result { return error }
    return nil
  }

  private static let pinTable: [AML.Code] = [
    AML.name(
      "GPIC", AML.buffer(Descriptors.gpio("\\_SB.GPO1", pins: [3], flags: 0, connection: 1))),
    AML.region("GPOR", space: AMLSpace.generalPurposeIO, base: 0, length: 16),
    AML.field(
      "GPOR", flags: 0x01,
      elements: [
        .connection(
          Descriptors.gpio("\\_SB.GPO0", pins: [5, 9, 12], flags: 0, connection: 1)
            + Descriptors.end),
        .unit("LIDS", 1), .unit("MODE", 2),
        .named("GPIC"), .unit("LAMP", 1),
        // Pins firmware may only read.
        .connection(Descriptors.gpio("\\_SB.GPO0", pins: [20, 21], flags: 1, connection: 1)),
        .gap(1), .unit("DOCK", 1),
      ]),
    AML.method("SETM", arguments: 1, [AML.store(AML.argument(0), AML.call("MODE"))]),
    AML.method("LITE", arguments: 1, [AML.store(AML.argument(0), AML.call("LAMP"))]),
    AML.method("UNDK", [AML.store(AML.integer(0), AML.call("DOCK"))]),
  ]

  func testPinFieldsReadAndDriveThePinsOfTheirConnection() {
    let host = BusHost()
    host.levels[.init(controller: "\\_SB_.GPO0", pin: 5)] = true
    host.levels[.init(controller: "\\_SB_.GPO0", pin: 12)] = true
    host.levels[.init(controller: "\\_SB_.GPO0", pin: 21)] = true
    let namespace = loaded(Self.pinTable, host: host)

    // A field's bits are the pins counted from its connection.
    XCTAssertEqual(integer(namespace, "\\LIDS"), 1)
    XCTAssertEqual(integer(namespace, "\\MODE"), 0b10)
    XCTAssertEqual(integer(namespace, "\\LAMP"), 0)
    XCTAssertEqual(integer(namespace, "\\DOCK"), 1)

    XCTAssertNotNil(try? namespace.evaluate("\\SETM", arguments: [.integer(0b01)]).get())
    XCTAssertEqual(host.levels[.init(controller: "\\_SB_.GPO0", pin: 9)], true)
    XCTAssertEqual(host.levels[.init(controller: "\\_SB_.GPO0", pin: 12)], false)
    // The pin beside the field is not touched.
    XCTAssertEqual(host.levels[.init(controller: "\\_SB_.GPO0", pin: 5)], true)

    // A connection named by a buffer is the same as one given in place.
    XCTAssertNotNil(try? namespace.evaluate("\\LITE", arguments: [.integer(1)]).get())
    XCTAssertEqual(host.levels[.init(controller: "\\_SB_.GPO1", pin: 3)], true)
    XCTAssertEqual(integer(namespace, "\\LAMP"), 1)

    // What the host refuses fails the evaluation and changes nothing.
    XCTAssertEqual(failure(namespace.evaluate("\\UNDK")), .regionRefused("\\GPOR"))
    XCTAssertEqual(host.levels[.init(controller: "\\_SB_.GPO0", pin: 21)], true)
  }

  private static func gaugeTable(_ source: String = "\\_SB.I2C1") -> [AML.Code] {
    [
      AML.region("GAUG", space: AMLSpace.genericSerialBus, base: 0, length: 0x100),
      AML.field(
        "GAUG", flags: 0x05,
        elements: [
          .connection(Descriptors.serialBus(source, address: 0x0b, hertz: 100_000)),
          .access(type: 0x05, attribute: 0x06),
          .gap(0x08 * 8), .unit("TEMP", 8), .unit("CTRL", 8),
          .access(type: 0x05, attribute: 0x0b, length: 4),
          .gap(0x06 * 8), .unit("SERN", 8),
        ]),
      // The byte at a register.
      AML.method(
        "RTMP",
        [
          AML.store(AML.call("TEMP"), AML.local(0)),
          AML.if(AML.dereference(AML.index(AML.local(0), AML.integer(0))), [AML.return(AML.ones)]),
          AML.return(AML.dereference(AML.index(AML.local(0), AML.integer(2)))),
        ]),
      // Writes a byte; the store's value is what the bus answered.
      AML.method(
        "WCTL", arguments: 1,
        [
          AML.store(AML.buffer([0, 1, 0]), AML.local(0)),
          AML.store(AML.argument(0), AML.index(AML.local(0), AML.integer(2))),
          AML.store(AML.store(AML.local(0), AML.call("CTRL")), AML.local(1)),
          AML.return(AML.dereference(AML.index(AML.local(1), AML.integer(0)))),
        ]),
      AML.method("RSER", [AML.return(AML.call("SERN"))]),
      AML.method("WINT", [AML.store(AML.integer(7), AML.call("CTRL"))]),
    ]
  }

  func testSerialBusFieldsExchangeTheTwoWayBuffer() {
    let host = BusHost()
    let gauge = BusHost.Device(controller: "\\_SB_.I2C1", address: 0x0b)
    host.registers[gauge] = [UInt8](repeating: 0, count: 0x20)
    host.registers[gauge]![0x08] = 0x5a
    host.registers[gauge]![0x10...0x13] = [0xde, 0xad, 0xbe, 0xef]
    let namespace = loaded(Self.gaugeTable(), host: host)

    XCTAssertEqual(integer(namespace, "\\RTMP"), 0x5a)
    XCTAssertEqual(integer(namespace, "\\WCTL", [.integer(0xc3)]), 0)
    XCTAssertEqual(host.registers[gauge]![0x09], 0xc3)
    // A multi-byte protocol carries the length its access attribute names.
    XCTAssertEqual(
      try? namespace.evaluate("\\RSER").get(), .buffer([0, 4, 0xde, 0xad, 0xbe, 0xef]))

    // Each access was one transaction, at the field's offset, under the
    // attribute in force where the field was declared.
    XCTAssertEqual(host.transactions.map(\.command), [0x08, 0x09, 0x10])
    XCTAssertEqual(host.transactions.map(\.isWrite), [false, true, false])
    XCTAssertEqual(host.transactions.map(\.attribute), [0x06, 0x06, 0x0b])
    XCTAssertEqual(host.transactions.map(\.accessLength), [0, 0, 4])
    XCTAssertTrue(host.transactions.allSatisfy { $0.region == "\\GAUG" })

    // A field takes a buffer, nothing else.
    XCTAssertEqual(failure(namespace.evaluate("\\WINT")), .type)
    XCTAssertEqual(host.transactions.count, 3)
  }

  func testTheBusStatusReachesFirmware() {
    // No device answers at the address: the transaction completes with a
    // status firmware can test, on a read and as the value of a store.
    let host = BusHost()
    let namespace = loaded(Self.gaugeTable(), host: host)
    XCTAssertEqual(integer(namespace, "\\RTMP"), UInt64.max)
    XCTAssertEqual(integer(namespace, "\\WCTL", [.integer(1)]), 0x11)
  }

  func testAHostWithoutBusesRefusesAndTheRestOfTheTableLoads() {
    let body =
      Self.pinTable + Self.gaugeTable()
      + [
        // A pin field with no connection has no pins.
        AML.field("GPOR", flags: 0x01, elements: [.unit("BARE", 1)]),
        // A serial-bus field without a protocol.
        AML.field(
          "GAUG", flags: 0x05,
          elements: [
            .connection(Descriptors.serialBus("\\_SB.I2C1", address: 0x0b, hertz: 100_000)),
            .unit("NOPR", 8),
          ]),
        AML.name("AFTR", AML.integer(42)),
      ]
    let isolated = loaded(body, host: AMLIsolatedHost())
    XCTAssertEqual(integer(isolated, "\\AFTR"), 42)
    XCTAssertEqual(isolated.kind(of: "\\LIDS"), .field)
    XCTAssertEqual(failure(isolated.evaluate("\\LIDS")), .regionRefused("\\GPOR"))
    XCTAssertEqual(failure(isolated.evaluate("\\RTMP")), .regionRefused("\\GAUG"))
    XCTAssertEqual(failure(isolated.evaluate("\\WCTL", arguments: [.integer(1)])),
      .regionRefused("\\GAUG"))

    let host = BusHost()
    let namespace = loaded(body, host: host)
    XCTAssertEqual(failure(namespace.evaluate("\\BARE")), .regionRefused("\\GPOR"))
    XCTAssertEqual(failure(namespace.evaluate("\\NOPR")), .regionRefused("\\GAUG"))
    XCTAssertEqual(host.pinAccesses, 0)
    XCTAssertTrue(host.transactions.isEmpty)

    // A connection that names nothing is an undefined name, at the field.
    let unnamed = AMLNamespace(host: host)
    XCTAssertEqual(
      unnamed.load(
        table: AML.table([
          AML.region("GPOR", space: AMLSpace.generalPurposeIO, base: 0, length: 16),
          AML.field("GPOR", flags: 0x01, elements: [.named("NONE"), .unit("LIDS", 1)]),
        ])
      ).failureValue, .undefined("NONE"))
  }

  func testADeviceIsPresentWhenItsPinSaysSo() throws {
    // Enumeration runs `_STA`, and a dock's `_STA` reads a pin.
    func nodes(docked: Bool) throws -> [String] {
      let host = BusHost()
      host.levels[.init(controller: "\\_SB_.GPO0", pin: 21)] = docked
      let table = AML.table(
        Self.pinTable + [
          AML.scope(
            "\\_SB_",
            [
              AML.device(
                "DOCK",
                [
                  AML.name("_HID", AML.string("ACME0D00")),
                  AML.method(
                    "_STA",
                    [
                      AML.if(AML.call("\\DOCK"), [AML.return(AML.integer(0x0f))]),
                      AML.return(AML.integer(0)),
                    ]),
                ])
            ])
        ])
      let inventory = try platformInventory(.acpi(definitionBlocks: [table]), host: host).get()
      XCTAssertTrue(inventory.diagnostics.isEmpty)
      return inventory.nodes.map(\.path)
    }
    XCTAssertEqual(try nodes(docked: true), ["\\_SB_.DOCK"])
    XCTAssertEqual(try nodes(docked: false), [])
  }

  func testConnectionDescriptorsSayWhatTheyReach() {
    XCTAssertEqual(
      acpiConnection(Descriptors.gpio("\\_SB.GPO0", pins: [5, 9], flags: 0, connection: 1)),
      .gpio(controller: "\\_SB_.GPO0", pins: [5, 9], input: true, output: true))
    XCTAssertEqual(
      acpiConnection(
        Descriptors.gpio("GPO0", pins: [7], flags: 2, connection: 1, vendor: [1, 2])
          + Descriptors.end),
      .gpio(controller: "\\GPO0", pins: [7], input: false, output: true))
    XCTAssertEqual(
      acpiConnection(Descriptors.serialBus("\\_SB.I2C1", address: 0x2c, hertz: 400_000)),
      .i2c(controller: "\\_SB_.I2C1", address: 0x2c, tenBit: false, hertz: 400_000))
    // An interrupt, another bus and no pins are not connections to reach.
    XCTAssertNil(acpiConnection(Descriptors.gpio("\\_SB.GPO0", pins: [5], flags: 0)))
    XCTAssertNil(
      acpiConnection(Descriptors.serialBus("\\_SB.SPI1", address: 1, hertz: 1_000_000, type: 2)))
    XCTAssertNil(acpiConnection(Descriptors.gpio("\\_SB.GPO0", pins: [], flags: 0, connection: 1)))
    XCTAssertNil(acpiConnection([]))

    // Firmware's bytes are not trusted: nothing cut short or scrambled
    // traps, and what decodes names a path.
    var generator = Generator(state: 0x7a11)
    let whole = Descriptors.gpio("\\_SB.GPO0", pins: [5, 9, 12], flags: 0, connection: 1)
    for length in 0..<whole.count { _ = acpiConnection(Array(whole[..<length])) }
    for _ in 0..<20_000 {
      var bytes = generator.next() & 1 == 0
        ? whole : Descriptors.serialBus("\\_SB.I2C1", address: 0x2c, hertz: 400_000)
      for _ in 0..<1 + Int(generator.next() % 3) {
        bytes[Int(generator.next() % UInt64(bytes.count))] = UInt8(truncatingIfNeeded: generator.next())
      }
      switch acpiConnection(bytes) {
      case .gpio(let controller, let pins, _, _)?:
        XCTAssertTrue(controller.hasPrefix("\\"))
        XCTAssertFalse(pins.isEmpty)
      case .i2c(let controller, _, _, _)?: XCTAssertTrue(controller.hasPrefix("\\"))
      case nil: break
      }
    }
  }

  func testHostileFieldListsAreRefused() {
    // A connection buffer that claims more than its package holds, or more
    // than a descriptor may be, and field lists scrambled at random.
    let host = BusHost()
    let good = AML.table(Self.pinTable + Self.gaugeTable())
    var generator = Generator(state: 0x51de)
    for _ in 0..<3_000 {
      var table = good
      for _ in 0..<1 + Int(generator.next() % 3) {
        table[36 + Int(generator.next() % UInt64(table.count - 36))] =
          UInt8(truncatingIfNeeded: generator.next())
      }
      table[9] = 0
      table[9] = 0 &- table.reduce(0, &+)
      let namespace = AMLNamespace(host: host)
      _ = namespace.load(table: table)
      for name in ["\\LIDS", "\\MODE", "\\LAMP", "\\DOCK", "\\RTMP", "\\RSER", "\\UNDK"] {
        _ = namespace.evaluate(name)
      }
      _ = namespace.evaluate("\\WCTL", arguments: [.integer(1)])
    }
    let huge = AMLNamespace(host: host)
    XCTAssertNotNil(
      huge.load(
        table: AML.table([
          AML.region("GPOR", space: AMLSpace.generalPurposeIO, base: 0, length: 16),
          [0x5b, 0x81]
            + AML.package(
              AML.path("GPOR") + [0x01, 0x02, 0x11] + AML.package([0x0c, 0xff, 0xff, 0xff, 0x7f])
                + AML.segment("LIDS") + [1]),
        ])
      ).failureValue)
  }

  /// A pin read or a bus transaction is one call on the host however many
  /// fields and connections the namespace holds.
  func testReachingAPinOrADeviceCostsTheSameHoweverLargeTheNamespace() {
    func measure(_ count: Int) -> (calls: Int, time: Duration) {
      var pinElements: [AML.Element] = []
      var busElements: [AML.Element] = [.access(type: 0x05, attribute: 0x06)]
      for index in 0..<count {
        let tail = String(String(index + 0x1000, radix: 16).uppercased().suffix(3))
        pinElements += [
          .connection(
            Descriptors.gpio("\\_SB.GPO0", pins: [UInt16(index)], flags: 0, connection: 1)),
          .unit("P" + tail, 1),
        ]
        busElements += [
          .connection(
            Descriptors.serialBus("\\_SB.I2C1", address: UInt16(index % 0x70), hertz: 100_000)),
          .unit("B" + tail, 8),
        ]
      }
      let last = String(String(count - 1 + 0x1000, radix: 16).uppercased().suffix(3))
      let host = BusHost()
      host.levels[.init(controller: "\\_SB_.GPO0", pin: UInt16(count - 1))] = true
      let namespace = loaded(
        [
          AML.region("GPOR", space: AMLSpace.generalPurposeIO, base: 0, length: 16),
          AML.field("GPOR", flags: 0x01, elements: pinElements),
          AML.region("BUSR", space: AMLSpace.genericSerialBus, base: 0, length: 0x100),
          AML.field("BUSR", flags: 0x05, elements: busElements),
          AML.method(
            "BOTH",
            [
              AML.store(AML.call("B" + last), AML.local(0)),
              AML.return(AML.call("P" + last)),
            ]),
        ], host: host)
      var best = Duration.seconds(1000)
      var calls = 0
      for _ in 0..<200 {
        host.pinAccesses = 0
        host.transactions = []
        var value: UInt64?
        best = min(best, ContinuousClock().measure { value = integer(namespace, "\\BOTH") })
        XCTAssertEqual(value, 1)
        calls = host.pinAccesses + host.transactions.count
      }
      return (calls, best)
    }
    let small = measure(400)
    let large = measure(3200)
    print(
      "one pin read and one bus transaction: \(large.time) among 6400 fields (\(large.calls) host calls), \(small.time) among 800 (\(small.calls))"
    )
    XCTAssertEqual(large.calls, 2)
    XCTAssertEqual(small.calls, 2)
    XCTAssertLessThan(large.time, small.time * 3)
  }
}

extension Result {
  fileprivate var failureValue: Failure? {
    if case .failure(let error) = self { return error }
    return nil
  }
}
