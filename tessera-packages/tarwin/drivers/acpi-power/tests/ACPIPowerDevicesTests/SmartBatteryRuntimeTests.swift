import ACPIPowerDevices
import ACPIPowerFirmware
import EmbeddedController
import EmbeddedControllerFirmware
import PlatformDevices
import Synchronization
import TarwinDeviceKit
import XCTest

/// The driver-runtime invocation: smart-battery inventory and alarm routing
/// exactly follow the EC SMBus endpoint lifecycle, including observers made
/// after a host driver has already attached.
final class SmartBatteryRuntimeTests: XCTestCase {
  /// Only the AML shapes the runtime binding validates: the host device,
  /// its hardware identifier and a well-formed `_EC` word.
  private enum RuntimeAML {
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
      switch value {
      case 0: return [0x00]
      case 1: return [0x01]
      case ...0xff: return [0x0a, UInt8(value)]
      case ...0xffff: return [0x0b, UInt8(value & 0xff), UInt8(value >> 8)]
      default: fatalError("the fixture uses only word integers")
      }
    }

    static func string(_ text: String) -> Code { [0x0d] + Array(text.utf8) + [0] }
    static func name(_ name: String, _ value: Code) -> Code { [0x08] + path(name) + value }
    static func device(_ name: String, _ body: [Code]) -> Code {
      [0x5b, 0x82] + package(path(name) + body.flatMap { $0 })
    }
    static func scope(_ name: String, _ body: [Code]) -> Code {
      [0x10] + package(path(name) + body.flatMap { $0 })
    }

    static func table() -> [UInt8] {
      let code = scope(
        "\\_SB_",
        [
          device(
            "EC0_",
            [
              device(
                "SMB0",
                [
                  name("_HID", string("ACPI0001")),
                  name("_EC_", integer(0x2031)),
                ])
            ])
        ])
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

  private struct Transaction: Equatable, Sendable {
    var protocolValue: UInt8
    var address: UInt8
    var command: UInt8
  }

  private final class FixtureSMBusEndpoint: EmbeddedControllerSMBusEndpoint {
    let query: UInt8 = 0x31
    let words: [UInt8: [UInt8: UInt16]]
    private let recorded = Mutex<[Transaction]>([])

    init(words: [UInt8: [UInt8: UInt16]]) { self.words = words }

    var transactions: [Transaction] { recorded.withLock { $0 } }

    func execute(
      protocol protocolValue: UInt8, address: UInt8, command: UInt8, data: [UInt8]
    ) -> Result<ECSMBusReply, DriverError> {
      recorded.withLock {
        $0.append(Transaction(protocolValue: protocolValue, address: address, command: command))
      }
      if (protocolValue & ~ECSMBusProtocol.packetErrorChecking) == ECSMBusProtocol.readWord,
        let word = words[address]?[command]
      {
        return .success(
          ECSMBusReply(
            status: ECSMBusStatus.ok,
            data: [UInt8(truncatingIfNeeded: word), UInt8(word >> 8)]))
      }
      return .success(ECSMBusReply(status: ECSMBusStatus.deviceError))
    }

    func takeAlarm() -> Result<(address: UInt8, data: ECSMBusAlarmData)?, DriverError> {
      .success(nil)
    }
  }

  private final class FixtureClock: ECSMBusClock {
    func microseconds() -> UInt64 { 0 }
    func wait(microseconds: UInt64) {}
  }

  private let hostPath = "\\_SB_.EC0_.SMB0"

  private func makeRuntime() throws -> (ECRegionHost, EmbeddedControllerACPIRuntime) {
    let host = ECRegionHost()
    let platform = try ACPIPlatform.make(
      definitionBlocks: [RuntimeAML.table()], host: host
    ).get()
    return (
      host,
      EmbeddedControllerACPIRuntime(platform: platform, regionHost: host, clock: FixtureClock())
    )
  }

  private func fixtureEndpoint() -> FixtureSMBusEndpoint {
    FixtureSMBusEndpoint(words: [
      SmartBatteryAddress.charger.rawValue: [
        SmartBatteryChargerCommand.chargerSpecificationInfo: 0x0002,
        SmartBatteryChargerCommand.chargerStatus: 0x8010,
      ],
      SmartBatteryAddress.systemManagerOrSelector.rawValue: [
        SmartBatteryManagerCommand.state: 0x0000,
        SmartBatteryManagerCommand.information: 0x0083,
      ],
    ])
  }

  private func topology() -> SmartBatteryHostTopology {
    SmartBatteryHostTopology(
      targets: SmartBatteryPowerTargets(
        batteryPathsBySlot: [1: "\\_SB_.BAT0"], chargerPath: "\\_SB_.AC0_"
      ) { _, _ in })
  }

  func testEndpointLifecycleAttachesAndDetachesTheMachineComposition() throws {
    let (_, runtime) = try makeRuntime()
    let slot = try XCTUnwrap(DeviceSlotHandle(rawValue: 23))
    try runtime.bindSMBus(hostPath, slot: slot).get()
    let hostPath = hostPath
    let hostTopology = topology()
    let invocation = SmartBatteryMachineRuntime(runtime: runtime) { path in
      path == hostPath ? hostTopology : nil
    }

    XCTAssertEqual(invocation.composition.hostPaths, [])
    let endpoint = fixtureEndpoint()
    try runtime.attachSMBus(slot, endpoint: endpoint).get()
    XCTAssertEqual(invocation.composition.hostPaths, [hostPath])
    XCTAssertFalse(endpoint.transactions.isEmpty)
    XCTAssertEqual(
      invocation.composition.composition(hostPath: hostPath)?.fixedInventory.charger.sample?
        .status.rawValue,
      0x8010)

    runtime.detachSMBus(slot)
    XCTAssertEqual(invocation.composition.hostPaths, [])

    let replacement = fixtureEndpoint()
    try runtime.attachSMBus(slot, endpoint: replacement).get()
    XCTAssertEqual(invocation.composition.hostPaths, [hostPath])
    XCTAssertFalse(replacement.transactions.isEmpty)
    XCTAssertEqual(runtime.unbindSMBus(slot), hostPath)
    XCTAssertEqual(invocation.composition.hostPaths, [])
  }

  func testConstructionReplaysAnAttachedHostAndTeardownEndsObservation() throws {
    let (_, runtime) = try makeRuntime()
    let slot = try XCTUnwrap(DeviceSlotHandle(rawValue: 23))
    try runtime.bindSMBus(hostPath, slot: slot).get()
    let first = fixtureEndpoint()
    try runtime.attachSMBus(slot, endpoint: first).get()
    XCTAssertEqual(first.transactions, [])

    let hostPath = hostPath
    let hostTopology = topology()
    var invocation: SmartBatteryMachineRuntime? = SmartBatteryMachineRuntime(runtime: runtime) {
      path in
      path == hostPath ? hostTopology : nil
    }
    XCTAssertEqual(invocation?.composition.hostPaths, [hostPath])
    XCTAssertFalse(first.transactions.isEmpty)
    let composition = invocation?.composition

    invocation = nil
    XCTAssertEqual(composition?.hostPaths, [])

    let later = fixtureEndpoint()
    try runtime.attachSMBus(slot, endpoint: later).get()
    XCTAssertEqual(composition?.hostPaths, [])
    XCTAssertEqual(later.transactions, [])
  }
}
