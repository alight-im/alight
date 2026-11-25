import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// A device that holds what is stored in it until it loses its state.
private final class Latch: HostedDeviceRegisters, @unchecked Sendable {
  private let lock = HostMonitor()
  private var words: [UInt64: UInt64] = [:]
  private var lost: [HostedPowerLoss] = []

  func load(offset: UInt64, width: Int) -> UInt64 { lock.withLock { words[offset] ?? 0 } }
  func store(offset: UInt64, width: Int, value: UInt64) { lock.withLock { words[offset] = value } }
  func lose(_ loss: HostedPowerLoss) {
    lock.withLock {
      words.removeAll()
      lost.append(loss)
    }
  }
  var losses: [HostedPowerLoss] { lock.withLock { lost } }
}

/// The kernel's side: the controller and its devices through mappings.
private struct PowerBoard {
  let machine: HostedMachine
  let controller: HostedPowerController
  let mapping: HostedDeviceMapping
  var latches: [Latch] = []
  var gates: [HostedGatedDevice] = []
  var devices: [HostedDeviceMapping] = []

  init(_ domains: [HostedPowerDomainDescription], devicesIn: [Int] = [], start: UInt64 = 1_000) throws {
    machine = try XCTUnwrap(HostedMachine(cpuCount: 2, lineCount: 16, counter: .manual(start: start)))
    controller = try XCTUnwrap(HostedPowerController(machine: machine, domains: domains))
    mapping = try XCTUnwrap(
      machine.mapDeviceMemory(controller, byteCount: controller.registerBytes))
    for domain in devicesIn {
      let latch = Latch()
      let gate = try XCTUnwrap(
        controller.gate(latch, domain: domain, onStateLost: { latch.lose($0) }))
      latches.append(latch)
      gates.append(gate)
      devices.append(try XCTUnwrap(machine.mapDeviceMemory(gate, byteCount: 0x100)))
    }
  }

  private func address(_ domain: Int, _ register: UInt64) -> UInt64 {
    mapping.base + HostedPowerController.registerOffset(ofDomain: domain) + register
  }

  func request(_ domain: Int, _ on: Bool) {
    XCTAssertTrue(machine.mmioStore(on ? 1 : 0, to: address(domain, 0x00), width: 4))
  }
  func state(_ domain: Int) -> UInt64? { machine.mmioLoad(address(domain, 0x04), width: 4) }
  func reset(_ domain: Int, _ value: UInt64) {
    XCTAssertTrue(machine.mmioStore(value, to: address(domain, 0x08), width: 4))
  }
  func resetRegister(_ domain: Int) -> UInt64? { machine.mmioLoad(address(domain, 0x08), width: 4) }
  func flags(_ domain: Int) -> UInt64? { machine.mmioLoad(address(domain, 0x0C), width: 4) }
  func parent(_ domain: Int) -> UInt64? { machine.mmioLoad(address(domain, 0x10), width: 4) }
  func rise(_ domain: Int) -> UInt64? { machine.mmioLoad(address(domain, 0x14), width: 4) }

  func load(_ device: Int) -> UInt64? { machine.mmioLoad(devices[device].base + 8, width: 4) }
  func store(_ device: Int, _ value: UInt64) {
    XCTAssertTrue(machine.mmioStore(value, to: devices[device].base + 8, width: 4))
  }
}

final class PlatformPowerTests: XCTestCase {
  private typealias Domain = HostedPowerDomainDescription

  func testADeviceAnswersOnlyOnceItsDomainIsUp() throws {
    let board = try PowerBoard([Domain(riseTicks: 5_000)], devicesIn: [0])
    // Nothing asked for: the device is not there.
    XCTAssertEqual(board.state(0), 3)
    XCTAssertEqual(board.flags(0), 0)
    board.store(0, 0x1234)
    XCTAssertEqual(board.load(0), 0xFFFF_FFFF)
    XCTAssertEqual(board.gates[0].unansweredAccessCount, 2)
    XCTAssertFalse(board.gates[0].isPowered)

    board.request(0, true)
    XCTAssertEqual(board.state(0), 3)
    XCTAssertEqual(board.flags(0), 1 | 2)
    board.machine.advanceCounter(by: 4_999)
    XCTAssertEqual(board.state(0), 3)
    XCTAssertEqual(board.load(0), 0xFFFF_FFFF)
    board.machine.advanceCounter(by: 1)
    XCTAssertEqual(board.state(0), 0)
    XCTAssertEqual(board.flags(0), 1)
    XCTAssertTrue(board.controller.isUp(0))
    XCTAssertTrue(board.gates[0].isPowered)

    // The store made while it was down never reached the device.
    XCTAssertEqual(board.load(0), 0)
    board.store(0, 0x1234)
    XCTAssertEqual(board.load(0), 0x1234)
    XCTAssertEqual(board.gates[0].unansweredAccessCount, 3)
    // Asking again for what is up starts no new rise.
    board.request(0, true)
    XCTAssertEqual(board.state(0), 0)
    XCTAssertTrue(board.latches[0].losses.isEmpty)
  }

  func testADomainRisesOnlyAfterTheOneAbove() throws {
    let board = try PowerBoard(
      [Domain(riseTicks: 1_000), Domain(parent: 0, riseTicks: 500)], devicesIn: [1])
    board.request(1, true)
    board.machine.advanceCounter(by: 10_000)
    // Asked for, but waiting: what feeds it is down.
    XCTAssertEqual(board.state(1), 3)
    XCTAssertEqual(board.flags(1), 1 | 4)
    XCTAssertEqual(board.load(0), 0xFFFF_FFFF)

    board.request(0, true)
    board.machine.advanceCounter(by: 1_000)
    XCTAssertEqual(board.state(0), 0)
    // Its own rise begins when the one above is up.
    XCTAssertEqual(board.state(1), 3)
    XCTAssertEqual(board.flags(1), 1 | 2)
    board.machine.advanceCounter(by: 499)
    XCTAssertEqual(board.state(1), 3)
    board.machine.advanceCounter(by: 1)
    XCTAssertEqual(board.state(1), 0)
    XCTAssertEqual(board.load(0), 0)
  }

  func testTakingADomainDownTakesWhatItsDevicesHeld() throws {
    // 0 feeds 1 and 2; 3 stands alone.
    let board = try PowerBoard(
      [
        Domain(riseTicks: 100), Domain(parent: 0, riseTicks: 100),
        Domain(parent: 0, riseTicks: 100), Domain(riseTicks: 100),
      ], devicesIn: [0, 1, 2, 3])
    for domain in [0, 1, 3] { board.request(domain, true) }
    board.machine.advanceCounter(by: 200)
    for device in [0, 1, 3] { board.store(device, UInt64(0x10 + device)) }
    XCTAssertEqual(board.load(1), 0x11)

    board.request(0, false)
    // The domain and what it feeds are gone at once, with what they held;
    // the domain never asked for had nothing to lose, the other board
    // domain is untouched.
    XCTAssertEqual(board.latches[0].losses, [.power])
    XCTAssertEqual(board.latches[1].losses, [.power])
    XCTAssertEqual(board.latches[2].losses, [])
    XCTAssertEqual(board.latches[3].losses, [])
    XCTAssertEqual(board.state(1), 3)
    XCTAssertEqual(board.load(1), 0xFFFF_FFFF)
    XCTAssertEqual(board.load(3), 0x13)
    XCTAssertEqual(board.controller.powerCycleCount(0), 1)
    XCTAssertEqual(board.controller.powerCycleCount(1), 0)

    // The request below is still held: it rises again behind the one above.
    board.request(0, true)
    board.machine.advanceCounter(by: 100)
    XCTAssertEqual(board.state(0), 0)
    XCTAssertEqual(board.state(1), 3)
    board.machine.advanceCounter(by: 100)
    XCTAssertEqual(board.state(1), 0)
    XCTAssertEqual(board.load(1), 0)
    XCTAssertEqual(board.load(0), 0)

    // Letting a domain go that was never up takes nothing.
    board.request(2, false)
    XCTAssertEqual(board.latches[2].losses, [])
  }

  func testAResetLineTakesADevicesStateAndHoldsItWhileHeld() throws {
    let board = try PowerBoard([Domain(), Domain()], devicesIn: [0, 1])
    board.request(0, true)
    board.store(0, 7)
    XCTAssertEqual(board.load(0), 7)

    // A pull: the state is gone, the device is back at once, the register
    // reads back nothing held.
    board.reset(0, 2)
    XCTAssertEqual(board.latches[0].losses, [.reset])
    XCTAssertEqual(board.resetRegister(0), 0)
    XCTAssertEqual(board.load(0), 0)
    XCTAssertEqual(board.controller.resetCount(0), 1)

    board.store(0, 9)
    board.reset(0, 1)
    XCTAssertEqual(board.latches[0].losses, [.reset, .reset])
    XCTAssertEqual(board.resetRegister(0), 1)
    XCTAssertTrue(board.controller.isHeldInReset(0))
    // Held: powered, and not there.
    XCTAssertEqual(board.state(0), 0)
    XCTAssertEqual(board.load(0), 0xFFFF_FFFF)
    board.store(0, 11)
    // Holding what is held is not another reset; releasing is none either.
    board.reset(0, 1)
    board.reset(0, 0)
    XCTAssertEqual(board.latches[0].losses, [.reset, .reset])
    XCTAssertEqual(board.load(0), 0)

    // The line of a domain without power has nothing to take.
    board.reset(1, 2)
    XCTAssertEqual(board.latches[1].losses, [])
    XCTAssertEqual(board.controller.resetCount(1), 1)
  }

  func testWhatFirmwareLeftOnIsUpWhenTheKernelIsEntered() throws {
    let board = try PowerBoard(
      [
        Domain(riseTicks: 1_000, onAtBoot: true),
        Domain(parent: 0, riseTicks: 1_000, onAtBoot: true),
        Domain(riseTicks: 1_000), Domain(parent: 2, riseTicks: 1_000, onAtBoot: true),
      ], devicesIn: [1, 3])
    XCTAssertEqual(board.state(0), 0)
    XCTAssertEqual(board.state(1), 0)
    board.store(0, 5)
    XCTAssertEqual(board.load(0), 5)
    // Left requested under a domain that is down: not up.
    XCTAssertEqual(board.state(3), 3)
    XCTAssertEqual(board.flags(3), 1 | 4)
    board.request(2, true)
    board.machine.advanceCounter(by: 1_999)
    XCTAssertEqual(board.state(3), 3)
    board.machine.advanceCounter(by: 1)
    XCTAssertEqual(board.state(3), 0)

    // Once the kernel cycles it, a domain firmware left on rises like any.
    board.request(0, false)
    board.request(0, true)
    XCTAssertEqual(board.state(0), 3)
    board.machine.advanceCounter(by: 2_000)
    XCTAssertEqual(board.state(1), 0)
    XCTAssertEqual(board.latches[0].losses, [.power])
  }

  func testTheBlockStatesItsDomainsAndTakesOnlyItsOwnWidth() throws {
    let board = try PowerBoard(
      [Domain(riseTicks: 2_500_000), Domain(parent: 0, riseTicks: 1), Domain(riseTicks: .max)])
    let identification = try XCTUnwrap(board.machine.mmioLoad(board.mapping.base, width: 4))
    XCTAssertEqual(identification & 0xFFFF, 3)
    XCTAssertEqual(board.parent(0), 0xFFFF_FFFF)
    XCTAssertEqual(board.parent(1), 0)
    // Microseconds, never less than the rise takes.
    XCTAssertEqual(board.rise(0), 2_500)
    XCTAssertEqual(board.rise(1), 1)
    XCTAssertEqual(board.rise(2), 0xFFFF_FFFF)
    // A rise that never ends does not wrap into one that has.
    board.request(2, true)
    board.machine.advanceCounter(by: 1 << 40)
    XCTAssertEqual(board.state(2), 3)

    // Read-only registers keep what they state.
    let state = board.mapping.base + HostedPowerController.registerOffset(ofDomain: 0) + 4
    XCTAssertTrue(board.machine.mmioStore(0, to: state, width: 4))
    XCTAssertEqual(board.state(0), 3)
    XCTAssertTrue(board.machine.mmioStore(9, to: board.mapping.base, width: 4))
    XCTAssertEqual(board.machine.mmioLoad(board.mapping.base, width: 4), identification)
    // Past the last domain there is nothing.
    let past = board.mapping.base + HostedPowerController.registerOffset(ofDomain: 3)
    XCTAssertTrue(board.machine.mmioStore(1, to: past, width: 4))
    XCTAssertEqual(board.machine.mmioLoad(past, width: 4), 0)

    let request = board.mapping.base + HostedPowerController.registerOffset(ofDomain: 0)
    XCTAssertEqual(board.controller.invalidAccessCount, 0)
    XCTAssertTrue(board.machine.mmioStore(1, to: request, width: 8))
    XCTAssertTrue(board.machine.mmioStore(1, to: request, width: 1))
    XCTAssertEqual(board.machine.mmioLoad(request, width: 2), 0)
    XCTAssertEqual(board.controller.invalidAccessCount, 3)
    XCTAssertFalse(board.controller.isRequested(0))
  }

  func testAControllerThatMakesNoSenseIsRefused() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    XCTAssertNil(HostedPowerController(machine: machine, domains: []))
    XCTAssertNil(HostedPowerController(machine: machine, domains: [Domain(parent: 0)]))
    XCTAssertNil(HostedPowerController(machine: machine, domains: [Domain(parent: 1), Domain()]))
    XCTAssertNil(HostedPowerController(machine: machine, domains: [Domain(), Domain(parent: -1)]))
    XCTAssertNil(
      HostedPowerController(
        machine: machine,
        domains: [Domain](repeating: Domain(), count: HostedPowerController.maximumDomains + 1)))
    let controller = try XCTUnwrap(HostedPowerController(machine: machine, domains: [Domain()]))
    XCTAssertNil(controller.gate(Latch(), domain: 1))
    XCTAssertNil(controller.gate(Latch(), domain: -1))
    XCTAssertFalse(controller.isUp(1))
    XCTAssertNil(HostedFirmwarePowerController(controller: controller, base: 0x900_0800))
  }

  func testNothingAnswersOnAMachineThatHasReset() throws {
    let board = try PowerBoard([Domain(onAtBoot: true)], devicesIn: [0])
    XCTAssertTrue(board.gates[0].isPowered)
    XCTAssertEqual(board.machine.run(cpu: 0) { board.machine.reset(.warm) }, true)
    XCTAssertFalse(board.controller.isUp(0))
    XCTAssertFalse(board.gates[0].isPowered)
    XCTAssertEqual(board.controller.load(offset: 0, width: 4), 0xFFFF_FFFF)
    board.controller.store(offset: HostedPowerController.registerOffset(ofDomain: 0), width: 4, value: 0)
    // What a reset does to the devices is the next machine's to model.
    XCTAssertEqual(board.latches[0].losses, [])
  }

  // MARK: Firmware tables

  private let controllerAt: UInt64 = 0x910_0000
  private let tablesAt: UInt64 = 0x8100_0000

  private func range(_ base: UInt64, _ bytes: UInt64) throws -> HostedFirmwareRange {
    try XCTUnwrap(HostedFirmwareRange(base: base, byteCount: bytes))
  }

  /// A serial port that is always there, a sensor in domain 1 (fed by 0)
  /// and a radio in domain 2.
  private func described(_ board: PowerBoard) throws -> HostedFirmwareDescription {
    HostedFirmwareDescription(
      memory: [try range(0x8000_0000, 1 << 30)], reserved: [try range(tablesAt, 1 << 20)],
      devices: [
        HostedFirmwareDevice(
          name: "serial", compatible: ["ns16550a"], registers: try range(0x900_0000, 8), line: 3),
        HostedFirmwareDevice(
          name: "sensor", compatible: ["vendor,sensor"], registers: try range(0x901_0000, 0x100),
          line: 4, powerDomain: 1),
        HostedFirmwareDevice(
          name: "radio", compatible: ["vendor,radio"], registers: try range(0x902_0000, 0x100),
          powerDomain: 2),
      ], console: 0,
      powerController: try XCTUnwrap(
        HostedFirmwarePowerController(controller: board.controller, base: controllerAt)))
  }

  private func threeDomains() throws -> PowerBoard {
    try PowerBoard(
      [Domain(riseTicks: 300), Domain(parent: 0, riseTicks: 200), Domain(riseTicks: 100)],
      devicesIn: [1, 2])
  }

  func testTheTreeNamesTheControllerAndEachDevicesDomain() throws {
    let board = try threeDomains()
    let description = try described(board)
    let tree = try XCTUnwrap(ReadTree(try XCTUnwrap(board.machine.firmwareTree(description))))
    let bus = try XCTUnwrap(tree.node(path: "/soc"))
    let node = try XCTUnwrap(bus.children.first { $0.has("#power-domain-cells") })
    XCTAssertEqual(node.pairs("reg"), [controllerAt, board.controller.registerBytes])
    XCTAssertEqual(node.cell("#power-domain-cells"), 1)
    XCTAssertEqual(node.cell("#reset-cells"), 1)
    let handle = try XCTUnwrap(node.cell("phandle"))
    XCTAssertTrue(tree.handles[handle] === node)

    for device in description.devices {
      let name = device.name + "@" + String(device.registers.base, radix: 16)
      let found = try XCTUnwrap(bus.child(name))
      if let domain = device.powerDomain {
        XCTAssertEqual(found.cells("power-domains"), [handle, UInt32(domain)])
        XCTAssertEqual(found.cells("resets"), [handle, UInt32(domain)])
      } else {
        XCTAssertFalse(found.has("power-domains"))
        XCTAssertFalse(found.has("resets"))
      }
    }

    // What the node names is the block the kernel then drives: the domain
    // above is the register's to state.
    let registers = try XCTUnwrap(node.pairs("reg"))
    XCTAssertEqual(registers[1], board.mapping.byteCount)
    XCTAssertEqual(board.parent(1), 0)
    board.request(0, true)
    board.request(1, true)
    board.machine.advanceCounter(by: 500)
    XCTAssertEqual(board.state(1), 0)

    // A board without a controller has no such node and no handle spent.
    var plain = description
    plain.powerController = nil
    plain.devices = [description.devices[0]]
    let without = try XCTUnwrap(ReadTree(try XCTUnwrap(board.machine.firmwareTree(plain))))
    XCTAssertEqual(try XCTUnwrap(without.node(path: "/soc")).children.count, 1)
  }

  func testTheNamespacesMethodsDriveTheSameRegisters() throws {
    let board = try threeDomains()
    let description = try described(board)
    let acpi = try XCTUnwrap(
      ReadACPI(try XCTUnwrap(board.machine.acpiTables(description, at: tablesAt))))
    let devices = acpi.devices("PRP0001")
    XCTAssertEqual(devices.count, 3)
    // A device that is always there has no power methods.
    for method in ["_PS0", "_PS3", "_PSC", "_RST"] {
      XCTAssertNil(devices[0].methods[method])
      XCTAssertNotNil(devices[1].methods[method])
    }

    // The interpreter's memory is the block at the address the region states.
    let controller = board.controller
    let base = controllerAt
    func run(_ method: String, _ device: Int) throws -> [UInt64] {
      try XCTUnwrap(
        ReadACPI.run(
          method, of: devices[device],
          load: { address, width in controller.load(offset: address - base, width: width) },
          store: { address, width, value in
            controller.store(offset: address - base, width: width, value: value)
          }))
    }

    XCTAssertEqual(try run("_PSC", 1), [3])
    // `_PS0` asks for the domain above first, then the device's own, and
    // returns: the state follows when the hardware is there.
    XCTAssertEqual(try run("_PS0", 1), [])
    XCTAssertTrue(controller.isRequested(0))
    XCTAssertTrue(controller.isRequested(1))
    XCTAssertFalse(controller.isRequested(2))
    XCTAssertEqual(try run("_PSC", 1), [3])
    board.machine.advanceCounter(by: 499)
    XCTAssertEqual(try run("_PSC", 1), [3])
    board.machine.advanceCounter(by: 1)
    XCTAssertEqual(try run("_PSC", 1), [0])
    XCTAssertEqual(try run("_PSC", 2), [3])

    board.store(0, 0x55)
    XCTAssertEqual(try run("_RST", 1), [])
    XCTAssertEqual(board.latches[0].losses, [.reset])
    XCTAssertEqual(board.load(0), 0)
    XCTAssertEqual(controller.invalidAccessCount, 0)

    // `_PS3` lets the device's own domain go, not what feeds it.
    XCTAssertEqual(try run("_PS3", 1), [])
    XCTAssertEqual(board.latches[0].losses, [.reset, .power])
    XCTAssertFalse(controller.isRequested(1))
    XCTAssertTrue(controller.isRequested(0))
    XCTAssertEqual(try run("_PSC", 1), [3])
    XCTAssertEqual(board.latches[1].losses, [])
  }

  func testABoardWhosePowerCannotBeStatedHasNoTables() throws {
    let board = try threeDomains()
    let good = try described(board)
    XCTAssertNotNil(board.machine.firmwareTree(good))
    XCTAssertNotNil(board.machine.acpiTables(good, at: tablesAt))
    func refused(_ change: (inout HostedFirmwareDescription) throws -> Void) rethrows {
      var changed = good
      try change(&changed)
      XCTAssertNil(board.machine.firmwareTree(changed))
      XCTAssertNil(board.machine.acpiTables(changed, at: tablesAt))
    }
    func device(_ base: UInt64, domain: Int) throws -> HostedFirmwareDevice {
      HostedFirmwareDevice(
        name: "extra", compatible: ["vendor,extra"], registers: try range(base, 0x100),
        powerDomain: domain)
    }
    // A domain the controller lacks, and a domain without a controller.
    try refused { $0.devices.append(try device(0x903_0000, domain: 3)) }
    try refused { $0.devices.append(try device(0x903_0000, domain: -1)) }
    refused { $0.powerController = nil }
    // The block where a device's registers are.
    try refused { $0.devices.append(try device(controllerAt + 0x100, domain: 0)) }
    // Another machine's controller.
    let other = try PowerBoard([Domain(), Domain(), Domain()])
    try refused {
      $0.powerController = try XCTUnwrap(
        HostedFirmwarePowerController(controller: other.controller, base: controllerAt))
    }

    // Two devices of one domain, or a device in the domain that feeds
    // another's: the tree states it, the methods of a namespace cannot.
    for domain in [2, 0] {
      var shared = good
      shared.devices.append(try device(0x903_0000, domain: domain))
      XCTAssertNotNil(board.machine.firmwareTree(shared))
      XCTAssertNil(board.machine.acpiTables(shared, at: tablesAt))
    }
  }

  // MARK: Benchmark

  private func nanosPerOperation(_ iterations: Int, _ body: () -> Void) -> Double {
    var best = Double.infinity
    for _ in 0..<5 {
      let start = hostMonotonicNanos()
      for _ in 0..<iterations { body() }
      best = min(best, Double(hostMonotonicNanos() - start) / Double(iterations))
    }
    return best
  }

  private func assertFlat(_ name: String, small: Double, large: Double) {
    print("benchmark \(name): small \(Int(small)) ns/op, large \(Int(large)) ns/op")
    XCTAssertLessThan(large, small * 8 + 2_000, "\(name) grows with size")
  }

  /// An access of a device behind a domain, a read of a domain's state
  /// and a power cycle cost the same however many domains and devices the
  /// controller has beside the ones concerned.
  func testPowerDoesNotGrowWithTheNumberOfDomains() throws {
    func measure(domains count: Int) throws -> [Double] {
      // One root, then pairs: a domain under the root and one under that.
      var domains = [Domain(onAtBoot: true)]
      while domains.count + 2 <= count {
        domains.append(Domain(parent: 0, onAtBoot: true))
        domains.append(Domain(parent: domains.count - 1, onAtBoot: true))
      }
      // Every domain has a device; the kernel maps the last two.
      var board = try PowerBoard(domains)
      let last = domains.count - 1
      var latches: [Latch] = []
      for domain in 1...last {
        let latch = Latch()
        let gate = try XCTUnwrap(
          board.controller.gate(latch, domain: domain, onStateLost: { latch.lose($0) }))
        latches.append(latch)
        if domain >= last - 1 {
          board.devices.append(try XCTUnwrap(board.machine.mapDeviceMemory(gate, byteCount: 0x100)))
        }
      }
      var sum: UInt64 = 0
      let access = nanosPerOperation(50_000) { sum &+= board.load(1) ?? 1 }
      let state = nanosPerOperation(50_000) { sum &+= board.state(last) ?? 1 }
      XCTAssertEqual(sum, 0)
      let cycle = nanosPerOperation(20_000) {
        board.request(last, false)
        board.request(last, true)
      }
      XCTAssertEqual(latches[last - 1].losses.count, 100_000)
      XCTAssertEqual(latches[last - 2].losses.count, 0)
      return [access, state, cycle]
    }
    let small = try measure(domains: 3)
    let large = try measure(domains: 4_095)
    assertFlat("access of a device behind a power domain", small: small[0], large: large[0])
    assertFlat("read of a power domain's state", small: small[1], large: large[1])
    assertFlat("power cycle of one domain", small: small[2], large: large[2])
  }
}
