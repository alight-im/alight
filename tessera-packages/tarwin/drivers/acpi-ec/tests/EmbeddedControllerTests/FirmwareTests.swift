import EmbeddedController
import EmbeddedControllerFirmware
import EmbeddedControllerSimulation
import PlatformDevices
import TarwinDeviceKit
import XCTest

/// Firmware compiled by ACPICA's compiler, run by the platform's
/// interpreter, reaching the model through the driver's family endpoint.
final class FirmwareTests: XCTestCase {
  private struct Machine {
    var bench: Bench
    let host: ECRegionHost
    let platform: ACPIPlatform
  }

  /// Enumerates the laptop before any driver runs, then starts the
  /// controller's driver on the node firmware describes.
  private func machine(attach: Bool = true) async throws -> Machine {
    let host = ECRegionHost()
    let platform = try ACPIPlatform.make(
      definitionBlocks: [Laptop.definitionBlock], host: host
    ).get()
    let bench = Bench()
    try await bench.start()
    if attach {
      host.attach(Laptop.controller, try bench.endpoint)
      XCTAssertNil(platform.connectEmbeddedController(Laptop.controller).error)
    }
    return Machine(bench: bench, host: host, platform: platform)
  }

  func testFirmwareDescribesTheControllerTheDriverMatches() async throws {
    let machine = try await machine(attach: false)
    let found = machine.platform.embeddedControllers
    XCTAssertEqual(found.map(\.path), [Laptop.controller])
    let node = try XCTUnwrap(found.first)
    XCTAssertEqual(
      node.resources, [.ports(base: 0x62, length: 1), .ports(base: 0x66, length: 1)])
    XCTAssertTrue(
      EmbeddedControllerDriver.manifestEntry.matchDictionaries.contains {
        node.matchRank($0) != nil
      })
    let lid = try XCTUnwrap(machine.platform.inventory.node(at: Laptop.lid))
    XCTAssertFalse(
      EmbeddedControllerDriver.manifestEntry.matchDictionaries.contains {
        lid.matchRank($0) != nil
      })
  }

  func testFieldsOfTheControllersRegionReadAndWriteItsAddressSpace() async throws {
    let machine = try await machine()
    let model = machine.bench.model
    let namespace = machine.platform.namespace
    // The lid is open and a battery is present, discharging.
    model[0] = 0b11
    model[1] = 1
    model[2] = 0x34
    model[3] = 0x12
    model[4] = 0x78
    model[5] = 0x56
    model[6] = 0xbc
    model[7] = 0x9a
    XCTAssertEqual(try namespace.evaluate(Laptop.lid + "._LID").get(), .integer(1))
    XCTAssertEqual(try namespace.evaluate(Laptop.battery + "._STA").get(), .integer(0x1f))
    XCTAssertEqual(
      try namespace.evaluate(Laptop.battery + "._BST").get(),
      .package([.integer(1), .integer(0x1234), .integer(0x5678), .integer(0x9abc)]))
    // A field narrower than a byte is changed without disturbing the bits
    // next to it.
    model[0x41] = 0x05
    _ = try namespace.evaluate(Laptop.controller + ".SKBL", arguments: [.integer(0xa)]).get()
    XCTAssertEqual(model[0x41], 0xa5)
    _ = try namespace.evaluate(Laptop.controller + ".SWID", arguments: [.integer(0xdead_beef)])
      .get()
    XCTAssertEqual((0x50...0x53).map { model[$0] }, [0xef, 0xbe, 0xad, 0xde])
    XCTAssertEqual(try namespace.evaluate(Laptop.controller + ".GWID").get(), .integer(0xdead_beef))
    XCTAssertEqual(model.findings, [])
  }

  func testFirmwareIsToldWhenTheAddressSpaceCanBeUsed() async throws {
    let machine = try await machine(attach: false)
    let namespace = machine.platform.namespace
    machine.bench.model[0] = 0b10
    // Before the driver is attached firmware does not look at the
    // controller, and a method that would is refused.
    XCTAssertEqual(try namespace.evaluate(Laptop.battery + "._STA").get(), .integer(0x0f))
    XCTAssertThrowsError(try namespace.evaluate(Laptop.lid + "._LID").get())
    machine.host.attach(Laptop.controller, try machine.bench.endpoint)
    XCTAssertNil(machine.platform.connectEmbeddedController(Laptop.controller).error)
    XCTAssertEqual(try namespace.evaluate(Laptop.battery + "._STA").get(), .integer(0x1f))
    XCTAssertEqual(try namespace.evaluate(Laptop.lid + "._LID").get(), .integer(0))
    // And when it no longer can.
    XCTAssertNil(
      machine.platform.connectEmbeddedController(Laptop.controller, connected: false).error)
    machine.host.detach(Laptop.controller)
    XCTAssertEqual(try namespace.evaluate(Laptop.battery + "._STA").get(), .integer(0x0f))
    XCTAssertThrowsError(try namespace.evaluate(Laptop.lid + "._LID").get())
  }

  func testEachEventRunsItsMethod() async throws {
    var machine = try await machine()
    let model = machine.bench.model
    model[0x40] = 50
    // The lid closes, the battery reports, a key turns the brightness up,
    // and the controller raises an event firmware has no method for.
    for number: UInt8 in [0x10, 0x20, 0x30, 0x99, 0x21] { model.raise(number) }
    XCTAssertTrue(machine.bench.deliver())
    XCTAssertEqual(machine.bench.environment.signals, 1)
    let served = try machine.platform.serveEmbeddedController(
      Laptop.controller, endpoint: try machine.bench.endpoint
    ).get()
    XCTAssertEqual(served.map(\.number), [0x10, 0x20, 0x30, 0x21])
    XCTAssertTrue(served.allSatisfy { $0.outcome.error == nil })
    XCTAssertEqual(served[0].outcome.changes, [.notified(path: Laptop.lid, value: 0x80)])
    XCTAssertEqual(served[1].outcome.changes, [.notified(path: Laptop.battery, value: 0x80)])
    XCTAssertEqual(served[2].outcome.changes, [])
    XCTAssertEqual(model[0x40], 60)
    // Battery information changed: nothing about the device itself did.
    XCTAssertFalse(served[3].outcome.changes.contains { if case .removed = $0 { true } else { false } })
    XCTAssertEqual(model.findings, [])
    // Nothing is served twice.
    XCTAssertEqual(
      try machine.platform.serveEmbeddedController(
        Laptop.controller, endpoint: try machine.bench.endpoint
      ).get().count, 0)
  }

  func testAMethodThatFailsOnTheControllerReportsItAndTheNextStillRuns() async throws {
    var machine = try await machine()
    let model = machine.bench.model
    model[0x40] = 10
    model.raise(0x30)
    model.raise(0x10)
    XCTAssertTrue(machine.bench.deliver())
    model.tamper(.mute)
    let served = try machine.platform.serveEmbeddedController(
      Laptop.controller, endpoint: try machine.bench.endpoint
    ).get()
    model.tamper(nil)
    XCTAssertEqual(served.map(\.number), [0x30, 0x10])
    XCTAssertEqual(served[0].outcome.error, .regionRefused(Laptop.controller + ".ERAM"))
    XCTAssertEqual(served[1].outcome.changes, [.notified(path: Laptop.lid, value: 0x80)])
    XCTAssertEqual(model[0x40], 10)
  }

  func testRegionsBelongToTheControllerTheyAreDeclaredUnder() throws {
    final class Recorder: EmbeddedControllerEndpoint, @unchecked Sendable {
      var reads: [UInt8] = []
      let fill: UInt8
      init(fill: UInt8) { self.fill = fill }
      func read(offset: UInt8, count: Int) -> Result<[UInt8], DriverError> {
        reads.append(offset)
        return .success([UInt8](repeating: fill, count: count))
      }
      func write(offset: UInt8, bytes: [UInt8]) -> Result<Void, DriverError> { .success(()) }
      func takeQueries() -> Result<[UInt8], DriverError> { .success([]) }
    }
    struct Memory: AMLHost {
      func read(space: UInt8, region: String, address: UInt64, bytes: Int) -> UInt64? {
        space == 0 ? 0x77 : nil
      }
      func write(space: UInt8, region: String, address: UInt64, bytes: Int, value: UInt64) -> Bool {
        space == 0
      }
      func supportsInterface(_ name: [UInt8]) -> Bool { true }
    }
    let host = ECRegionHost(inner: Memory())
    let outer = Recorder(fill: 1)
    let inner = Recorder(fill: 2)
    host.attach("\\_SB_.EC0_", outer)
    host.attach("\\_SB_.EC0_.EC1_", inner)
    XCTAssertEqual(host.read(space: 3, region: "\\_SB_.EC0_.ERAM", address: 4, bytes: 1), 1)
    XCTAssertEqual(host.read(space: 3, region: "\\_SB_.EC0_.EC1_.ERAM", address: 5, bytes: 2), 0x0202)
    XCTAssertEqual(outer.reads, [4])
    XCTAssertEqual(inner.reads, [5])
    // A region outside any controller, an address outside the space and a
    // device whose name merely starts the same are refused.
    XCTAssertNil(host.read(space: 3, region: "\\_SB_.ERAM", address: 0, bytes: 1))
    XCTAssertNil(host.read(space: 3, region: "\\_SB_.EC0_.ERAM", address: 256, bytes: 1))
    XCTAssertNil(host.read(space: 3, region: "\\_SB_.EC0_X.ERAM", address: 0, bytes: 1))
    XCTAssertFalse(host.write(space: 3, region: "\\_SB_.ERAM", address: 0, bytes: 1, value: 0))
    // Everything else goes to the machine's own host.
    XCTAssertEqual(host.read(space: 0, region: "\\_SB_.MEM_", address: 0, bytes: 1), 0x77)
    XCTAssertTrue(host.write(space: 0, region: "\\_SB_.MEM_", address: 0, bytes: 1, value: 0))
    XCTAssertTrue(host.supportsInterface(Array("Windows 2015".utf8)))
    XCTAssertEqual(outer.reads.count, 1)
  }

  // MARK: The boot resources table

  private func bootTable(
    command: (space: UInt8, address: UInt64) = (1, 0x66),
    data: (space: UInt8, address: UInt64) = (1, 0x62), name: [UInt8] = Array("\\_SB.EC0".utf8) + [0]
  ) -> [UInt8] {
    func little(_ value: UInt64, _ count: Int) -> [UInt8] {
      (0..<count).map { UInt8(truncatingIfNeeded: value >> UInt64($0 * 8)) }
    }
    func register(_ space: UInt8, _ address: UInt64) -> [UInt8] {
      [space, 8, 0, 1] + little(address, 8)
    }
    var table = Array("ECDT".utf8) + little(0, 4) + [1, 0] + Array("TARWIN".utf8)
    table += Array("LAPTOP  ".utf8) + little(1, 4) + Array("TEST".utf8) + little(1, 4)
    table += register(command.space, command.address) + register(data.space, data.address)
    table += little(7, 4) + [0x17] + name
    table.replaceSubrange(4..<8, with: little(UInt64(table.count), 4))
    table[9] = 0 &- table.reduce(0, &+)
    return table
  }

  func testTheBootResourcesTableSaysWhereTheControllerIs() throws {
    let resources = try XCTUnwrap(ECBootResources(table: bootTable()))
    XCTAssertEqual(resources.command, .port(0x66))
    XCTAssertEqual(resources.data, .port(0x62))
    XCTAssertEqual(resources.uid, 7)
    XCTAssertEqual(resources.event, 0x17)
    XCTAssertEqual(resources.path, "\\_SB.EC0")
    XCTAssertEqual(resources.namespacePath, "\\_SB_.EC0_")
    let mapped = try XCTUnwrap(
      ECBootResources(table: bootTable(command: (0, 0xfed0_0004), data: (0, 0xfed0_0000))))
    XCTAssertEqual(mapped.command, .memory(0xfed0_0004))
    XCTAssertEqual(mapped.data, .memory(0xfed0_0000))
    // Access size zero is the legacy undefined spelling of the same byte
    // access an eight-bit register already requires.
    var undefinedAccess = bootTable()
    undefinedAccess[39] = 0
    undefinedAccess[9] = 0
    undefinedAccess[9] = 0 &- undefinedAccess.reduce(0, &+)
    XCTAssertNotNil(ECBootResources(table: undefinedAccess))
  }

  func testABrokenBootResourcesTableIsRefused() {
    let good = bootTable()
    XCTAssertNil(ECBootResources(table: []))
    XCTAssertNil(ECBootResources(table: Array(good.dropLast())))
    var checksum = good
    checksum[40] ^= 1
    XCTAssertNil(ECBootResources(table: checksum))
    XCTAssertNil(ECBootResources(table: bootTable(command: (1, 0x1_0000))))
    XCTAssertNil(ECBootResources(table: bootTable(data: (2, 0x62))))
    XCTAssertNil(ECBootResources(table: bootTable(command: (1, 0x66), data: (1, 0x66))))
    func resealed(_ table: inout [UInt8]) {
      table[9] = 0
      table[9] = 0 &- table.reduce(0, &+)
    }
    var wide = good
    wide[37] = 16
    resealed(&wide)
    XCTAssertNil(ECBootResources(table: wide))
    var grouped = good
    grouped[39] = 2
    resealed(&grouped)
    XCTAssertNil(ECBootResources(table: grouped))
    XCTAssertNil(ECBootResources(table: bootTable(name: Array("\\_SB.EC0".utf8))))
    XCTAssertNil(ECBootResources(table: bootTable(name: [0])))
    XCTAssertNil(ECBootResources(table: bootTable(name: [0x01, 0x80, 0])))
    var signature = good
    signature[0] = UInt8(ascii: "X")
    signature[9] = 0
    signature[9] = 0 &- signature.reduce(0, &+)
    XCTAssertNil(ECBootResources(table: signature))
    // Whatever the bytes, parsing answers.
    var state: UInt64 = 0x9e37
    for _ in 0..<2000 {
      var noisy = good
      for _ in 0..<3 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        noisy[Int(state >> 33) % noisy.count] = UInt8(truncatingIfNeeded: state >> 20)
      }
      noisy[9] = 0
      noisy[9] = 0 &- noisy.reduce(0, &+)
      _ = ECBootResources(table: noisy)
    }
  }

  /// Firmware can use the ECDT owner before the driver exists, while the
  /// table's unpadded namespace string is canonicalized to the interpreter's
  /// four-character names. Finishing the boot owner closes even a stale
  /// attachment before the real driver takes the same controller.
  func testBootControllerServesFirmwareBeforeTheDriverAndHandsOff() async throws {
    let model = SimulatedEmbeddedController()
    let resources = try XCTUnwrap(ECBootResources(table: bootTable()))
    let boot = try ECBootController(resources: resources, ports: model, delay: model)
    let host = ECRegionHost()
    let runtime = EmbeddedControllerBootRuntime(bootController: boot, regionHost: host)
    let platform = try ACPIPlatform.make(
      definitionBlocks: [Laptop.definitionBlock], host: host
    ).get()
    model[0] = 1
    // No `_REG` has run and no driver has started, yet the lid method can
    // use the region through the bounded boot owner.
    XCTAssertEqual(try platform.namespace.evaluate(Laptop.lid + "._LID").get(), .integer(1))
    model.raise(0x10)
    XCTAssertEqual(try boot.takeQueries().get(), [0x10])

    // The composition finishes early ownership before it lets the real
    // driver start, then attaches only the successfully started endpoint.
    let bench = Bench(model: model)
    let handoff = try await runtime.handoff { _ async
      -> Result<any EmbeddedControllerEndpoint, DriverError> in
      switch await bench.driver.start(context: DriverContext(backend: bench.manager), restart: nil) {
      case .failure(let error): return .failure(error)
      case .success:
        guard let endpoint = bench.manager.endpoint else {
          return .failure(.invalidRequest("the driver registered no controller endpoint"))
        }
        return .success(endpoint)
      }
    }.get()
    XCTAssertNil(handoff.quiesceError)
    switch boot.read(offset: 0, count: 1) {
    case .failure(.deviceRemoved): break
    case let other: XCTFail("boot endpoint stayed usable after handoff: \(other)")
    }

    XCTAssertNil(platform.connectEmbeddedController(Laptop.controller).error)
    model[0] = 0
    XCTAssertEqual(try platform.namespace.evaluate(Laptop.lid + "._LID").get(), .integer(0))
    switch await runtime.handoff(
      startDriver: { _ in .failure(.invalidRequest("must not start again")) }
    ) {
    case .failure(.invalidRequest): break
    case let other: XCTFail("boot ownership was handed off twice: \(other)")
    }
    XCTAssertEqual(model.findings, [])
  }

  /// The same byte protocol runs over memory-mapped ECDT registers through
  /// one-byte ordered MMIO accesses.
  func testBootControllerUsesMemoryMappedRegisters() throws {
    let model = SimulatedEmbeddedController()
    let resources = try XCTUnwrap(
      ECBootResources(table: bootTable(command: (0, 0xfed0_0004), data: (0, 0xfed0_0000))))
    let memory = ECModelMemoryRegisters(model: model)
    let data = try XCTUnwrap(ECMemoryRegisterBackend(registers: memory, offset: 0))
    let command = try XCTUnwrap(ECMemoryRegisterBackend(registers: memory, offset: 4))
    XCTAssertNil(ECMemoryRegisterBackend(registers: memory, offset: 8))
    let boot = try ECBootController(
      resources: resources, data: data, command: command, delay: model)
    model[9] = 0xa5
    XCTAssertEqual(try boot.read(offset: 9, count: 1).get(), [0xa5])
    _ = try boot.write(offset: 9, bytes: [0x5a]).get()
    XCTAssertEqual(model[9], 0x5a)
    XCTAssertEqual(model.findings, [])
  }

  /// Benchmark: serving an event costs the same after any number of them.
  func testServingAnEventCostsTheSameHoweverManyCameBefore() async throws {
    var machine = try await machine()
    let endpoint = try machine.bench.endpoint
    func cost(_ machine: inout Machine) throws -> Int {
      let before = machine.bench.model.accesses
      machine.bench.model.raise(0x10)
      XCTAssertTrue(machine.bench.deliver())
      let served = try machine.platform.serveEmbeddedController(
        Laptop.controller, endpoint: endpoint
      ).get()
      XCTAssertEqual(served.count, 1)
      return machine.bench.model.accesses - before
    }
    let first = try cost(&machine)
    for _ in 0..<3000 { _ = try cost(&machine) }
    XCTAssertEqual(try cost(&machine), first)
  }
}
