import EmbeddedController
import EmbeddedControllerFirmware
import EmbeddedControllerSimulation
@testable import PlatformDevices
import Synchronization
import TarwinDeviceKit
import XCTest

/// The small part of an AML assembler this fixture needs, kept in the test
/// so the namespace really parses the host device, `_EC`, region and field.
private enum SMBusAML {
  typealias Code = [UInt8]

  static func package(_ body: Code) -> Code {
    let count = body.count
    if count + 1 <= 0x3f { return [UInt8(count + 1)] + body }
    for extra in 1...3 {
      let total = count + 1 + extra
      if total < 1 << (4 + 8 * extra) {
        var lead = [UInt8(extra << 6 | total & 0xf)]
        for index in 0..<extra { lead.append(UInt8(total >> (4 + 8 * index) & 0xff)) }
        return lead + body
      }
    }
    fatalError("package too large")
  }

  static func segment(_ name: String) -> Code {
    precondition(name.utf8.count == 4)
    return Array(name.utf8)
  }

  static func path(_ text: String) -> Code {
    var out = Code()
    var rest = text[...]
    while let first = rest.first, first == "\\" || first == "^" {
      out.append(first.asciiValue!)
      rest = rest.dropFirst()
    }
    let segments = rest.split(separator: ".").map { segment(String($0)) }
    switch segments.count {
    case 0: out.append(0)
    case 1: out += segments[0]
    case 2: out += [0x2e] + segments[0] + segments[1]
    default: out += [0x2f, UInt8(segments.count)] + segments.flatMap { $0 }
    }
    return out
  }

  static func integer(_ value: UInt64) -> Code {
    func little(_ count: Int) -> Code { (0..<count).map { UInt8(value >> UInt64($0 * 8) & 0xff) } }
    switch value {
    case 0: return [0x00]
    case 1: return [0x01]
    case ...0xff: return [0x0a] + little(1)
    case ...0xffff: return [0x0b] + little(2)
    case ...0xffff_ffff: return [0x0c] + little(4)
    default: return [0x0e] + little(8)
    }
  }

  static func string(_ text: String) -> Code { [0x0d] + Array(text.utf8) + [0] }
  static func name(_ name: String, _ value: Code) -> Code { [0x08] + path(name) + value }
  static func scope(_ name: String, _ body: [Code]) -> Code {
    [0x10] + package(path(name) + body.flatMap { $0 })
  }
  static func device(_ name: String, _ body: [Code]) -> Code {
    [0x5b, 0x82] + package(path(name) + body.flatMap { $0 })
  }
  static func region(_ name: String, space: UInt8, base: UInt64, length: UInt64) -> Code {
    [0x5b, 0x80] + path(name) + [space] + integer(base) + integer(length)
  }
  private static func bits(_ count: Int) -> Code {
    count <= 0x3f ? [UInt8(count)] : [UInt8(0x40 | count & 0xf), UInt8(count >> 4)]
  }
  static func bufferField(_ region: String, attribute: UInt8, _ name: String) -> Code {
    let elements = [0x01, 0x05, attribute] + segment(name) + bits(8)
    return [0x5b, 0x81] + package(path(region) + [0x05] + elements)
  }
  static func table(_ body: [Code]) -> [UInt8] {
    let code = body.flatMap { $0 }
    let length = UInt32(36 + code.count)
    var table = Array("DSDT".utf8)
    table += (0..<4).map { UInt8(length >> UInt32($0 * 8) & 0xff) }
    table += [2, 0]
    table += Array("TARWIN".utf8) + Array("PLATFORM".utf8) + [1, 0, 0, 0]
    table += Array("TEST".utf8) + [1, 0, 0, 0]
    table += code
    table[9] = 0 &- table.reduce(0, &+)
    return table
  }
}

private final class SMBusChildEnvironment: ECSMBusDriverEnvironment, @unchecked Sendable {
  let model: SimulatedEmbeddedController
  init(model: SimulatedEmbeddedController) { self.model = model }
  func attributes(_ slot: DeviceSlotHandle) -> Result<ECSMBusAttributes, DriverError> {
    guard let attributes = ECSMBusAttributes(value: 0x2030) else {
      return .failure(.firmwareRejected("bad _EC"))
    }
    return .success(attributes)
  }
  func clock() -> any ECSMBusClock { model }
}

private final class SMBusAlarmRecorder: Sendable {
  private let recorded = Mutex<[ECSMBusAlarm]>([])
  func record(_ alarm: ECSMBusAlarm) { recorded.withLock { $0.append(alarm) } }
  var alarms: [ECSMBusAlarm] { recorded.withLock { $0 } }
}

/// The smallest endpoint the runtime lifecycle tests need: a marker carried
/// through attachment events exactly, with transactions outside this test's
/// concern refused.
private final class LifecycleSMBusEndpoint: EmbeddedControllerSMBusEndpoint {
  let query: UInt8
  let marker: UInt8
  init(query: UInt8, marker: UInt8) {
    self.query = query
    self.marker = marker
  }
  func execute(
    protocol protocolValue: UInt8, address: UInt8, command: UInt8, data: [UInt8]
  ) -> Result<ECSMBusReply, DriverError> {
    .failure(.unsupported("lifecycle endpoint carries no transactions"))
  }
  func takeAlarm() -> Result<(address: UInt8, data: ECSMBusAlarmData)?, DriverError> {
    .success(nil)
  }
}

private final class SMBusAttachmentRecorder: Sendable {
  enum Event: Equatable, Sendable {
    case attached(String, UInt8)
    case detached(String)
  }

  private let recorded = Mutex<[Event]>([])
  func record(_ event: ECSMBusAttachmentEvent) {
    switch event {
    case .attached(path: let path, endpoint: let endpoint):
      let endpoint = endpoint as! LifecycleSMBusEndpoint
      recorded.withLock { $0.append(.attached(path, endpoint.marker)) }
    case .detached(path: let path):
      recorded.withLock { $0.append(.detached(path)) }
    }
  }
  var events: [Event] { recorded.withLock { $0 } }
}

private final class SMBusChildManager: DriverContextBackend, @unchecked Sendable {
  let info: NodeInfo
  let parent: any EmbeddedControllerEndpoint
  var registered: [String: any Sendable] = [:]

  init(parent: any EmbeddedControllerEndpoint, hid: String = "ACPI0001") {
    self.parent = parent
    info = NodeInfo(
      id: 19, stableID: StableNodeID(high: 3, low: 4), name: "smb0", provider: 9,
      families: [], properties: ["acpi.hid": .string(hid)], state: .starting, powerState: .on,
      driver: nil)
  }

  func node() -> NodeInfo { info }
  func slot() -> DeviceSlotHandle? { DeviceSlotHandle(rawValue: 23) }
  func restartState() -> MemoryObjectHandle { MemoryObjectHandle(rawValue: 4)! }
  func firmware(name: String) -> Result<MemoryObjectHandle, DriverError> {
    .failure(.firmwareMissing(name))
  }
  func publish(child: NodeDescriptionInput) -> Result<NodeHandle, DriverError> {
    .failure(.invalidRequest("the SMBus host publishes no children"))
  }
  func unpublish(child: NodeHandle) {}
  func setProperty(key: String, value: PropertyValue) {}
  func register(
    family: String, node: NodeHandle, implementation: any Sendable
  ) -> Result<FamilyEndpoint, DriverError> {
    guard node.rawValue == info.id, implementation is any EmbeddedControllerSMBusEndpoint else {
      return .failure(.invalidRequest("not this node's SMBus host"))
    }
    registered[family] = implementation
    return .success(FamilyEndpoint(rawValue: node.rawValue)!)
  }
  func connect(family: String, node: NodeHandle) async -> Result<any Sendable, DriverError> {
    guard family == EmbeddedControllerFamily.familyName, node.rawValue == info.provider else {
      return .failure(.invalidRequest("not the embedded controller provider"))
    }
    return .success(parent)
  }
  func declareDependency(on: NodeHandle, kind: DependencyKind) {}
  func power() -> any PowerControl { Silent() }
  func log() -> any DriverLog { Silent() }

  var endpoint: (any EmbeddedControllerSMBusEndpoint)? {
    registered[EmbeddedControllerSMBusFamily.familyName] as? any EmbeddedControllerSMBusEndpoint
  }
}

/// The EC-based SMBus host controller against the model, both as its
/// register protocol and as ACPI's operation-region transaction buffer.
final class SMBusTests: XCTestCase {
  private struct Machine {
    var bench: Bench
    let smbus: EmbeddedControllerSMBus
  }

  private func machine(host: Bool = true, query: UInt8 = 0x30) async throws -> Machine {
    let bench = Bench()
    try await bench.start()
    if host { bench.model.attachSMBusHost(offset: 0x20, query: query) }
    let smbus = EmbeddedControllerSMBus(
      endpoint: try bench.endpoint, clock: bench.model, offset: 0x20, query: query)
    return Machine(bench: bench, smbus: smbus)
  }

  private func battery(_ machine: Machine) -> SimulatedSMBusDevice {
    var device = SimulatedSMBusDevice()
    device.bytes[0x09] = 0x42
    device.words[0x08] = 0x0ba2
    device.blocks[0x20] = Array("TEST".utf8)
    device.processWords[0x23] = 0x5416
    device.processBlocks[0x24] = Array("ACPI".utf8)
    device.receive = [0x77]
    machine.bench.model.setSMBusDevice(device, address: 0x0b, host: 0x20)
    return device
  }

  func testTheRegisterProtocolRunsEveryDataTransferShape() async throws {
    let machine = try await machine()
    _ = battery(machine)

    XCTAssertEqual(
      try machine.smbus.execute(protocol: 0x07, address: 0x0b, command: 0x09, data: []).get(),
      ECSMBusReply(status: ECSMBusStatus.ok, data: [0x42]))
    _ = try machine.smbus.execute(protocol: 0x06, address: 0x0b, command: 0x09, data: [0x24]).get()
    XCTAssertEqual(
      try machine.smbus.execute(protocol: 0x07, address: 0x0b, command: 0x09, data: []).get().data,
      [0x24])

    XCTAssertEqual(
      try machine.smbus.execute(protocol: 0x09, address: 0x0b, command: 0x08, data: []).get().data,
      [0xa2, 0x0b])
    _ = try machine.smbus.execute(protocol: 0x08, address: 0x0b, command: 0x08, data: [0x34, 0x12])
      .get()
    XCTAssertEqual(machine.bench.model.smbusDevice(address: 0x0b, host: 0x20)?.words[0x08], 0x1234)

    _ = try machine.smbus.execute(
      protocol: 0x0a, address: 0x0b, command: 0x20, data: Array("nine".utf8)
    ).get()
    XCTAssertEqual(
      machine.bench.model.smbusDevice(address: 0x0b, host: 0x20)?.blocks[0x20], Array("nine".utf8))
    XCTAssertEqual(
      try machine.smbus.execute(protocol: 0x0b, address: 0x0b, command: 0x20, data: []).get().data,
      Array("nine".utf8))

    XCTAssertEqual(
      try machine.smbus.execute(protocol: 0x0c, address: 0x0b, command: 0x23, data: [0, 0]).get()
        .data,
      [0x16, 0x54])
    XCTAssertEqual(
      try machine.smbus.execute(protocol: 0x0d, address: 0x0b, command: 0x24, data: [1]).get().data,
      Array("ACPI".utf8))

    _ = try machine.smbus.execute(protocol: 0x04, address: 0x0b, command: 0x16, data: []).get()
    XCTAssertEqual(machine.bench.model.smbusDevice(address: 0x0b, host: 0x20)?.sentBytes, [0x16])
    XCTAssertEqual(
      try machine.smbus.execute(protocol: 0x05, address: 0x0b, command: 0, data: []).get().data,
      [0x77])
    XCTAssertEqual(machine.bench.model.pendingEvents.isEmpty, false)
    XCTAssertEqual(machine.bench.model.findings, [])
  }

  func testBusErrorsAreAnswersNotEndpointFailures() async throws {
    let machine = try await machine()
    var device = battery(machine)
    device.supportsPEC = false
    machine.bench.model.setSMBusDevice(device, address: 0x0b, host: 0x20)

    XCTAssertEqual(
      try machine.smbus.execute(protocol: 0x07, address: 0x0c, command: 0x09, data: []).get().status,
      ECSMBusStatus.addressNotAcknowledged)
    XCTAssertEqual(
      try machine.smbus.execute(protocol: 0x87, address: 0x0b, command: 0x09, data: []).get().status,
      ECSMBusStatus.unsupportedProtocol)
    XCTAssertEqual(
      try machine.smbus.execute(protocol: 0x07, address: 0x0b, command: 0x55, data: []).get().status,
      ECSMBusStatus.deviceError)
  }

  func testCompletionIsPolledUntilTheHostFinishes() async throws {
    let bench = Bench()
    try await bench.start()
    bench.model.attachSMBusHost(offset: 0x20, query: 0x30, latencyMicroseconds: 800)
    var device = SimulatedSMBusDevice()
    device.bytes[0x09] = 0x42
    bench.model.setSMBusDevice(device, address: 0x0b, host: 0x20)
    let smbus = EmbeddedControllerSMBus(
      endpoint: try bench.endpoint, clock: bench.model, offset: 0x20, query: 0x30)
    let before = bench.model.now
    XCTAssertEqual(
      try smbus.execute(protocol: 0x07, address: 0x0b, command: 0x09, data: []).get().data,
      [0x42])
    XCTAssertEqual(bench.model.now - before, 1_000)
    XCTAssertEqual(bench.model.pendingEvents.last, 0x30)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAHostThatNeverCompletesIsWaitedForOnlyWithinTheBound() async throws {
    let machine = try await machine(host: false)
    let before = machine.bench.model.now
    XCTAssertEqual(
      machine.smbus.execute(protocol: 0x07, address: 0x0b, command: 0x09, data: []),
      .failure(.deviceNotResponding))
    XCTAssertEqual(machine.bench.model.now - before, 1_000_000)
  }

  private func smbusFirmwareTable(secondHost: Bool = false) -> [UInt8] {
    var hosts: [SMBusAML.Code] = [
      SMBusAML.device(
        "SMB0",
        [
          SMBusAML.name("_HID", SMBusAML.string("ACPI0001")),
          SMBusAML.name("_EC_", SMBusAML.integer(0x2031)),
          SMBusAML.region("SMBR", space: AMLSpace.smBus, base: 0x0b09, length: 0x100),
          SMBusAML.bufferField("SMBR", attribute: 0x06, "RBYT"),
        ])
    ]
    if secondHost {
      hosts.append(
        SMBusAML.device(
          "SMB1",
          [
            SMBusAML.name("_HID", SMBusAML.string("ACPI0001")),
            SMBusAML.name("_EC_", SMBusAML.integer(0x2132)),
          ]))
    }
    return SMBusAML.table([
      SMBusAML.scope(
        "\\_SB_",
        [SMBusAML.device("EC0_", hosts)])
    ])
  }

  func testFirmwareDiscoversTheHostAndReachesItsFieldThroughTheEndpoint() async throws {
    let machine = try await machine(query: 0x31)
    _ = battery(machine)
    let host = ECRegionHost()
    host.attachSMBus("\\_SB_.EC0_.SMB0", machine.smbus)
    let platform = try ACPIPlatform.make(definitionBlocks: [smbusFirmwareTable()], host: host).get()

    XCTAssertEqual(platform.embeddedControllerSMBuses.map(\.path), ["\\_SB_.EC0_.SMB0"])
    XCTAssertEqual(
      platform.smbusAttributes(of: "\\_SB_.EC0_.SMB0"), ECSMBusAttributes(value: 0x2031))
    guard case .success(.buffer(let buffer)) = platform.namespace.evaluate(
      "\\_SB_.EC0_.SMB0.RBYT")
    else { return XCTFail("the SMBus field did not answer a buffer") }
    XCTAssertEqual(buffer.count, 34)
    XCTAssertEqual(Array(buffer[0..<4]), [0, 0, 0x42, 0])
    XCTAssertEqual(machine.bench.model.findings, [])
  }

  private func transaction(
    command: UInt64, attribute: UInt8, write: Bool
  ) -> AMLTransaction {
    AMLTransaction(
      space: AMLSpace.smBus, region: "\\_SB_.EC0_.SMB0.SBD0", connection: [],
      command: command, attribute: attribute, accessLength: 0, isWrite: write)
  }

  func testOperationRegionBuffersAreTranslatedForTheHostBelowTheirScope() async throws {
    let machine = try await machine()
    _ = battery(machine)
    let host = ECRegionHost()
    host.attachSMBus("\\_SB_.EC0_.SMB0", machine.smbus)

    var buffer = [UInt8](repeating: 0, count: 34)
    XCTAssertTrue(host.transact(transaction(command: 0x0b09, attribute: 0x06, write: false), buffer: &buffer))
    XCTAssertEqual(Array(buffer[0..<4]), [0, 0, 0x42, 0])

    buffer = [UInt8](repeating: 0, count: 34)
    buffer[2] = 0x5a
    XCTAssertTrue(host.transact(transaction(command: 0x0b09, attribute: 0x06, write: true), buffer: &buffer))
    XCTAssertEqual(buffer[0], ECSMBusStatus.ok)
    XCTAssertEqual(machine.bench.model.smbusDevice(address: 0x0b, host: 0x20)?.bytes[0x09], 0x5a)

    buffer = [UInt8](repeating: 0, count: 34)
    XCTAssertTrue(host.transact(transaction(command: 0x0b08, attribute: 0x08, write: false), buffer: &buffer))
    XCTAssertEqual(Array(buffer[0..<4]), [0, 0, 0xa2, 0x0b])

    buffer = [UInt8](repeating: 0, count: 34)
    XCTAssertTrue(host.transact(transaction(command: 0x0b20, attribute: 0x0a, write: false), buffer: &buffer))
    XCTAssertEqual(Array(buffer[0..<6]), [0, 4] + Array("TEST".utf8))

    buffer = [UInt8](repeating: 0, count: 34)
    buffer[1] = 4
    for (index, byte) in Array("test".utf8).enumerated() { buffer[2 + index] = byte }
    XCTAssertTrue(host.transact(transaction(command: 0x0b20, attribute: 0x0a, write: true), buffer: &buffer))
    XCTAssertEqual(machine.bench.model.smbusDevice(address: 0x0b, host: 0x20)?.blocks[0x20], Array("test".utf8))

    buffer = [UInt8](repeating: 0, count: 34)
    buffer[2] = 0x16
    XCTAssertTrue(host.transact(transaction(command: 0x0b00, attribute: 0x04, write: true), buffer: &buffer))
    XCTAssertEqual(machine.bench.model.smbusDevice(address: 0x0b, host: 0x20)?.sentBytes, [0x16])

    buffer = [UInt8](repeating: 0, count: 34)
    buffer[2] = 0x34
    buffer[3] = 0x12
    XCTAssertTrue(host.transact(transaction(command: 0x0b23, attribute: 0x0c, write: true), buffer: &buffer))
    XCTAssertEqual(Array(buffer[0..<4]), [0, 0, 0x16, 0x54])

    host.detachSMBus("\\_SB_.EC0_.SMB0")
    XCTAssertFalse(host.transact(transaction(command: 0x0b09, attribute: 0x06, write: false), buffer: &buffer))
    XCTAssertEqual(machine.bench.model.findings, [])
  }

  func testMalformedAndUnsupportedOperationRegionTransactionsFailClosed() async throws {
    let machine = try await machine()
    _ = battery(machine)
    var buffer = [UInt8](repeating: 0, count: 34)

    // Quick and Send/Receive have no command values other than zero.
    XCTAssertFalse(
      machine.smbus.transact(transaction(command: 0x0b01, attribute: 0x02, write: false), buffer: &buffer))
    XCTAssertFalse(
      machine.smbus.transact(transaction(command: 0x0b01, attribute: 0x04, write: true), buffer: &buffer))
    // A block write may be empty but never longer than thirty-two bytes.
    XCTAssertTrue(
      machine.smbus.transact(transaction(command: 0x0b20, attribute: 0x0a, write: true), buffer: &buffer))
    XCTAssertEqual(machine.bench.model.smbusDevice(address: 0x0b, host: 0x20)?.blocks[0x20], [])
    buffer[1] = 33
    XCTAssertFalse(
      machine.smbus.transact(transaction(command: 0x0b20, attribute: 0x0a, write: true), buffer: &buffer))
    // The high byte of an SMBus operation-region offset is an unshifted
    // seven-bit slave address.
    XCTAssertFalse(
      machine.smbus.transact(transaction(command: 0x8000, attribute: 0x06, write: false), buffer: &buffer))

    buffer = [UInt8](repeating: 0, count: 34)
    XCTAssertTrue(
      machine.smbus.transact(transaction(command: 0x0b09, attribute: 0x01, write: false), buffer: &buffer))
    XCTAssertEqual(buffer[0], ECSMBusStatus.unsupportedProtocol)
  }

  func testAlarmsAreTakenOnceAndClearedForTheNextOne() async throws {
    let machine = try await machine()
    machine.bench.model.raiseSMBusAlarm(
      host: 0x20, address: 0x0b, data: ECSMBusAlarmData(first: 0x34, second: 0x12))
    let first = try XCTUnwrap(try machine.smbus.takeAlarm().get())
    XCTAssertEqual(first.address, 0x0b)
    XCTAssertEqual(first.data, ECSMBusAlarmData(first: 0x34, second: 0x12))
    XCTAssertNil(try machine.smbus.takeAlarm().get())
    machine.bench.model.raiseSMBusAlarm(
      host: 0x20, address: 0x09, data: ECSMBusAlarmData(first: 0xcd, second: 0xab))
    let second = try XCTUnwrap(try machine.smbus.takeAlarm().get())
    XCTAssertEqual(second.address, 0x09)
    XCTAssertEqual(second.data, ECSMBusAlarmData(first: 0xcd, second: 0xab))
    XCTAssertEqual(machine.bench.model.findings, [])
  }

  func testServingAHostQueryTakesItsAlarmAndOmitsCompletionOnlyEvents() async throws {
    var machine = try await machine(query: 0x31)
    _ = battery(machine)
    let host = ECRegionHost()
    let platform = try ACPIPlatform.make(
      definitionBlocks: [Laptop.definitionBlock], host: host
    ).get()
    host.attachSMBus("\\_SB_.EC0_.SMB0", machine.smbus)

    machine.bench.model.raiseSMBusAlarm(
      host: 0x20, address: 0x0b, data: ECSMBusAlarmData(first: 0x34, second: 0x12))
    XCTAssertTrue(machine.bench.deliver())
    let alarmed = try platform.serveEmbeddedControllerEvents(
      Laptop.controller, endpoint: try machine.bench.endpoint, regionHost: host
    ).get()
    XCTAssertEqual(alarmed.count, 1)
    XCTAssertEqual(alarmed[0].number, 0x31)
    XCTAssertNil(alarmed[0].outcome)
    XCTAssertEqual(
      alarmed[0].smbusAlarm,
      ECSMBusAlarm(
        path: "\\_SB_.EC0_.SMB0", address: 0x0b,
        data: ECSMBusAlarmData(first: 0x34, second: 0x12)))

    // Completion of an ordinary transaction uses the same query value but
    // has no alarm bit and no `_Q31`; serving it consumes the event and
    // reports nothing upward.
    _ = try machine.smbus.execute(protocol: 0x07, address: 0x0b, command: 0x09, data: []).get()
    XCTAssertTrue(machine.bench.deliver())
    let completed = try platform.serveEmbeddedControllerEvents(
      Laptop.controller, endpoint: try machine.bench.endpoint, regionHost: host
    ).get()
    XCTAssertTrue(completed.isEmpty)
    XCTAssertEqual(machine.bench.model.findings, [])
  }

  func testTheDeviceKitDriverConnectsToItsProviderAndOwnsLifecycle() async throws {
    let bench = Bench()
    try await bench.start()
    bench.model.attachSMBusHost(offset: 0x20, query: 0x30)
    var device = SimulatedSMBusDevice()
    device.bytes[0x09] = 0x42
    bench.model.setSMBusDevice(device, address: 0x0b, host: 0x20)

    let manager = SMBusChildManager(parent: try bench.endpoint)
    let driver = EmbeddedControllerSMBusDriver(
      environment: SMBusChildEnvironment(model: bench.model))
    let probe = await driver.probe(node: manager.info)
    XCTAssertEqual(probe, .accept(0))
    try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
    let endpoint = try XCTUnwrap(driver.endpoint)
    XCTAssertEqual(
      try endpoint.execute(protocol: 0x07, address: 0x0b, command: 0x09, data: []).get().data,
      [0x42])

    try await driver.suspend(target: .standby).get()
    switch endpoint.execute(protocol: 0x07, address: 0x0b, command: 0x09, data: []) {
    case .failure(.invalidRequest): break
    case let other: XCTFail("suspended host answered a transaction: \(other)")
    }
    try await driver.resume().get()
    XCTAssertEqual(
      try endpoint.execute(protocol: 0x07, address: 0x0b, command: 0x09, data: []).get().data,
      [0x42])
    try await driver.stop(reason: .shutdown).get()
    switch endpoint.execute(protocol: 0x07, address: 0x0b, command: 0x09, data: []) {
    case .failure(.deviceRemoved): break
    case let other: XCTFail("stopped host answered a transaction: \(other)")
    }
    XCTAssertEqual(bench.model.findings, [])
  }

  func testTheRuntimeEvaluatesECAndAttachesTheDriverEndpointForItsLifetime() async throws {
    let bench = Bench()
    try await bench.start()
    bench.model.attachSMBusHost(offset: 0x20, query: 0x31)
    var device = SimulatedSMBusDevice()
    device.bytes[0x09] = 0x42
    bench.model.setSMBusDevice(device, address: 0x0b, host: 0x20)

    let host = ECRegionHost()
    let platform = try ACPIPlatform.make(definitionBlocks: [smbusFirmwareTable()], host: host).get()
    let runtime = EmbeddedControllerACPIRuntime(platform: platform, regionHost: host, clock: bench.model)
    let path = "\\_SB_.EC0_.SMB0"
    let slot = try XCTUnwrap(DeviceSlotHandle(rawValue: 23))
    try runtime.bindSMBus(path, slot: slot).get()
    XCTAssertEqual(
      try runtime.attributes(slot).get(), try XCTUnwrap(ECSMBusAttributes(value: 0x2031)))

    XCTAssertNil(runtime.smbusEndpoint(hostPath: path))
    let manager = SMBusChildManager(parent: try bench.endpoint)
    let driver = EmbeddedControllerSMBusDriver(environment: runtime)
    try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
    let attached = try XCTUnwrap(runtime.smbusEndpoint(hostPath: path))
    XCTAssertEqual(attached.query, 0x31)
    guard case .success(.buffer(let running)) = platform.namespace.evaluate(
      "\\_SB_.EC0_.SMB0.RBYT")
    else { return XCTFail("the running SMBus host did not serve its operation region") }
    XCTAssertEqual(Array(running[0..<4]), [0, 0, 0x42, 0])

    try await driver.stop(reason: .shutdown).get()
    XCTAssertNil(runtime.smbusEndpoint(hostPath: path))
    if case .success = platform.namespace.evaluate("\\_SB_.EC0_.SMB0.RBYT") {
      XCTFail("a stopped SMBus host still served its operation region")
    }
    XCTAssertEqual(bench.model.findings, [])
  }

  func testRuntimeAttachmentObservationFollowsEndpointLifecycleExactly() throws {
    let host = ECRegionHost()
    let platform = try ACPIPlatform.make(
      definitionBlocks: [smbusFirmwareTable(secondHost: true)], host: host
    ).get()
    let runtime = EmbeddedControllerACPIRuntime(
      platform: platform, regionHost: host, clock: SimulatedEmbeddedController())
    let path = "\\_SB_.EC0_.SMB0"
    let secondPath = "\\_SB_.EC0_.SMB1"
    let slot = try XCTUnwrap(DeviceSlotHandle(rawValue: 23))
    let recorder = SMBusAttachmentRecorder()
    let token = runtime.observeSMBusAttachments { recorder.record($0) }

    try runtime.bindSMBus(path, slot: slot).get()
    XCTAssertEqual(recorder.events, [])
    try runtime.attachSMBus(
      slot, endpoint: LifecycleSMBusEndpoint(query: 0x31, marker: 0x31)
    ).get()
    try runtime.attachSMBus(
      slot, endpoint: LifecycleSMBusEndpoint(query: 0x31, marker: 0x32)
    ).get()
    runtime.detachSMBus(slot)
    runtime.detachSMBus(slot)
    try runtime.attachSMBus(
      slot, endpoint: LifecycleSMBusEndpoint(query: 0x31, marker: 0x33)
    ).get()
    try runtime.bindSMBus(secondPath, slot: slot).get()

    XCTAssertEqual(
      recorder.events,
      [
        .attached(path, 0x31),
        .detached(path), .attached(path, 0x32),
        .detached(path),
        .attached(path, 0x33),
        .detached(path),
      ])

    runtime.removeSMBusAttachmentObserver(token)
    try runtime.bindSMBus(path, slot: slot).get()
    try runtime.attachSMBus(
      slot, endpoint: LifecycleSMBusEndpoint(query: 0x31, marker: 0x34)
    ).get()
    XCTAssertEqual(recorder.events.count, 6)
  }

  func testAttachmentObservationReplaysLiveHostsInPathOrderAndStopsExactly() throws {
    let host = ECRegionHost()
    let platform = try ACPIPlatform.make(
      definitionBlocks: [smbusFirmwareTable(secondHost: true)], host: host
    ).get()
    let runtime = EmbeddedControllerACPIRuntime(
      platform: platform, regionHost: host, clock: SimulatedEmbeddedController())
    let firstPath = "\\_SB_.EC0_.SMB0"
    let secondPath = "\\_SB_.EC0_.SMB1"
    let firstSlot = try XCTUnwrap(DeviceSlotHandle(rawValue: 23))
    let secondSlot = try XCTUnwrap(DeviceSlotHandle(rawValue: 24))
    try runtime.bindSMBus(firstPath, slot: firstSlot).get()
    try runtime.bindSMBus(secondPath, slot: secondSlot).get()
    try runtime.attachSMBus(
      secondSlot, endpoint: LifecycleSMBusEndpoint(query: 0x32, marker: 0x42)
    ).get()
    try runtime.attachSMBus(
      firstSlot, endpoint: LifecycleSMBusEndpoint(query: 0x31, marker: 0x41)
    ).get()

    let recorder = SMBusAttachmentRecorder()
    let token = runtime.observeSMBusAttachments { recorder.record($0) }
    XCTAssertEqual(
      recorder.events, [.attached(firstPath, 0x41), .attached(secondPath, 0x42)])

    runtime.detachSMBus(firstSlot)
    runtime.removeSMBusAttachmentObserver(token)
    runtime.detachSMBus(secondSlot)
    XCTAssertEqual(
      recorder.events,
      [
        .attached(firstPath, 0x41), .attached(secondPath, 0x42),
        .detached(firstPath),
      ])
  }

  func testRuntimeBindingRefusesNodesThatAreNotDistinctWellFormedHosts() throws {
    let host = ECRegionHost()
    let platform = try ACPIPlatform.make(definitionBlocks: [smbusFirmwareTable()], host: host).get()
    let runtime = EmbeddedControllerACPIRuntime(
      platform: platform, regionHost: host, clock: SimulatedEmbeddedController())
    let path = "\\_SB_.EC0_.SMB0"
    let first = try XCTUnwrap(DeviceSlotHandle(rawValue: 23))
    let second = try XCTUnwrap(DeviceSlotHandle(rawValue: 24))

    switch runtime.bindSMBus("\\_SB_.EC0_", slot: first) {
    case .failure(.invalidRequest): break
    case let other: XCTFail("the embedded controller itself bound as an SMBus host: \(other)")
    }
    switch runtime.bindSMBus("\\_SB_.NONE", slot: first) {
    case .failure(.invalidRequest): break
    case let other: XCTFail("an unknown node bound as an SMBus host: \(other)")
    }
    try runtime.bindSMBus(path, slot: first).get()
    switch runtime.bindSMBus(path, slot: second) {
    case .failure(.invalidRequest): break
    case let other: XCTFail("one SMBus node gained a second slot: \(other)")
    }
    XCTAssertEqual(runtime.unbindSMBus(first), path)
    try runtime.bindSMBus(path, slot: second).get()
  }

  func testRuntimeServingRoutesExactSMBusAlarmsOnceTheyAreTaken() async throws {
    var bench = Bench()
    try await bench.start()
    bench.model.attachSMBusHost(offset: 0x20, query: 0x31)
    let host = ECRegionHost()
    let platform = try ACPIPlatform.make(definitionBlocks: [smbusFirmwareTable()], host: host).get()
    let runtime = EmbeddedControllerACPIRuntime(platform: platform, regionHost: host, clock: bench.model)
    let path = "\\_SB_.EC0_.SMB0"
    let smbus = EmbeddedControllerSMBus(
      endpoint: try bench.endpoint, clock: bench.model, offset: 0x20, query: 0x31)
    host.attachSMBus(path, smbus)

    let recorder = SMBusAlarmRecorder()
    runtime.routeSMBusAlarm(hostPath: path, address: 0x0b) { recorder.record($0) }
    let data = ECSMBusAlarmData(first: 0x34, second: 0x12)
    bench.model.raiseSMBusAlarm(host: 0x20, address: 0x0b, data: data)
    XCTAssertTrue(bench.deliver())
    let first = try runtime.serveEmbeddedController("\\_SB_.EC0_", endpoint: try bench.endpoint).get()
    XCTAssertEqual(first.count, 1)
    XCTAssertEqual(recorder.alarms, [ECSMBusAlarm(path: path, address: 0x0b, data: data)])

    // Another address on the same segment is another device. Removing the
    // exact route leaves the alarm in the returned events but delivers it
    // nowhere.
    bench.model.raiseSMBusAlarm(host: 0x20, address: 0x09, data: data)
    XCTAssertTrue(bench.deliver())
    _ = try runtime.serveEmbeddedController("\\_SB_.EC0_", endpoint: try bench.endpoint).get()
    XCTAssertEqual(recorder.alarms.count, 1)
    runtime.removeSMBusAlarmRoute(hostPath: path, address: 0x0b)
    bench.model.raiseSMBusAlarm(host: 0x20, address: 0x0b, data: data)
    XCTAssertTrue(bench.deliver())
    let unrouted = try runtime.serveEmbeddedController("\\_SB_.EC0_", endpoint: try bench.endpoint).get()
    XCTAssertEqual(unrouted.count, 1)
    XCTAssertEqual(recorder.alarms.count, 1)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testTheECAttributeWordIsOffsetHighByteAndQueryLowByte() throws {
    let first = try XCTUnwrap(ECSMBusAttributes(value: 0x2030))
    XCTAssertEqual(first.offset, 0x20)
    XCTAssertEqual(first.query, 0x30)
    let second = try XCTUnwrap(ECSMBusAttributes(value: 0x8031))
    XCTAssertEqual(second.offset, 0x80)
    XCTAssertEqual(second.query, 0x31)
    XCTAssertNil(ECSMBusAttributes(value: 0x1_0000))
    XCTAssertNil(ECSMBusAttributes(value: 0x2000))
    XCTAssertNil(ECSMBusAttributes(value: 0xff31))
  }
}
