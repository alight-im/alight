import TarwinArchX64
import TarwinSched
import TarwinSchedPorts
import XCTest

/// One x64 CPU's tiles and the rules the port depends on: a tile
/// instruction traps while the first-use trap is armed; a save or restore
/// that touches live tile data while it is armed faults; a save writes
/// only its own bits of the image's header; a restore faults on a header
/// with anything else in it and puts a component the header does not name
/// in its initial state.
private final class X64CPU: X64LazyTileHardware {
  let layout: X64LazyAMXStorageLayout
  var armed = true
  var configuration = [UInt8](repeating: 0, count: 64)
  var data = [UInt8](repeating: 0, count: 8192)
  var faults = 0
  var controlWrites = 0
  var failPublish = false

  init(layout: X64LazyAMXStorageLayout) { self.layout = layout }

  var inUse: Bool { configuration.contains { $0 != 0 } || data.contains { $0 != 0 } }

  func userFillTiles(_ value: UInt8) -> Bool {
    guard !armed else { return false }
    for i in configuration.indices { configuration[i] = value | 1 }
    for i in data.indices { data[i] = value &+ UInt8(truncatingIfNeeded: i) | 1 }
    return true
  }

  func publishUserAccess(_ access: X64UserVectorAccessMask) -> Bool {
    controlWrites += 1
    guard !failPublish else { return false }
    armed = !access.contains(.amx)
    return true
  }

  func saveTiles(_ area: LazyVectorArea) -> Bool {
    guard layout.validStorage(address: area.address, count: area.count) else { return false }
    if armed, inUse {
      faults += 1
      return false
    }
    let base = memory(area)
    let components = UInt64(0b11) << 17
    let named = base.load(fromByteOffset: 512, as: UInt64.self) & ~components
    base.storeBytes(of: named | (inUse ? components : 0), toByteOffset: 512, as: UInt64.self)
    if inUse {
      for i in configuration.indices {
        base.storeBytes(of: configuration[i], toByteOffset: Int(layout.tileConfigurationOffset) + i, as: UInt8.self)
      }
      for i in data.indices {
        base.storeBytes(of: data[i], toByteOffset: Int(layout.tileDataOffset) + i, as: UInt8.self)
      }
    }
    return true
  }

  func restoreTiles(_ area: LazyVectorArea) -> Bool {
    guard layout.validStorage(address: area.address, count: area.count) else { return false }
    let base = memory(area)
    let components = UInt64(0b11) << 17
    let named = base.load(fromByteOffset: 512, as: UInt64.self)
    guard (1..<8).allSatisfy({ base.load(fromByteOffset: 512 + $0 * 8, as: UInt64.self) == 0 }),
      !(armed && named & components != 0)
    else {
      faults += 1
      return false
    }
    for i in configuration.indices {
      configuration[i] = named & components == 0
        ? 0 : base.load(fromByteOffset: Int(layout.tileConfigurationOffset) + i, as: UInt8.self)
    }
    for i in data.indices {
      data[i] = named & components == 0
        ? 0 : base.load(fromByteOffset: Int(layout.tileDataOffset) + i, as: UInt8.self)
    }
    return true
  }
}

/// Section 12.10 rule 3 on x64: AMX through the first-use trap.
final class X64LazyTileTests: XCTestCase {
  private typealias Port = X64LazyTiles<X64CPU, Areas>
  private typealias Heart = SchedulerHeart<LazyVectorMachine<OrdinaryMachine, Port>>

  private let layout = X64LazyAMXStorageLayout(
    tileConfigurationSize: 64, tileConfigurationOffset: 2752,
    tileDataSize: 8192, tileDataOffset: 2816)!
  private let amx = ExtendedVectorUnit.amx

  private func give(_ areas: Areas, _ thread: UInt64) -> LazyVectorArea {
    areas.give(
      amx, thread: thread, bytes: Int(layout.storageBytes),
      alignment: X64LazyAMXStorageLayout.alignment)
  }

  private func heart(_ cpu: X64CPU, _ areas: Areas, identity: UInt64 = 1) -> Heart {
    // Thread zero is never a thread: its area stands for the CPU's own.
    let initial = areas.give(
      amx, thread: identity << 32, bytes: Int(layout.storageBytes),
      alignment: X64LazyAMXStorageLayout.alignment)
    return SchedulerHeart(
      now: 0, identity: identity,
      machine: LazyVectorMachine(
        machine: OrdinaryMachine(),
        port: Port(hardware: cpu, storage: areas, layout: layout, initial: initial)!))
  }

  private func twoThreads(_ heart: inout Heart) {
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(heart.wake(2, now: 0), .unchanged(thread: 1))
  }

  private var clock = UInt64(0)

  /// The running thread yields, as often as the scheduler's fairness asks,
  /// until `next` is on the CPU.
  private func yield(_ heart: inout Heart, to next: UInt64) {
    for _ in 0..<8 where heart.running != next {
      clock += tick
      _ = heart.dispatch(now: clock, yield: true)
    }
    XCTAssertEqual(heart.running, next)
  }

  func testTilesTrapUntilFirstUseAndEachThreadFindsItsOwn() {
    let cpu = X64CPU(layout: layout)
    let areas = Areas()
    var heart = heart(cpu, areas)
    twoThreads(&heart)
    _ = give(areas, 1)
    _ = give(areas, 2)

    XCTAssertFalse(cpu.userFillTiles(0x10))
    XCTAssertEqual(heart.extendedVectorFirstUse(.amx, thread: 1, now: clock), .enabled)
    XCTAssertTrue(cpu.userFillTiles(0x10))
    let first = cpu.data

    yield(&heart, to: 2)
    // The thread that never used tiles traps, and the tiles hold nothing.
    XCTAssertFalse(cpu.userFillTiles(0x20))
    XCTAssertFalse(cpu.inUse)
    XCTAssertEqual(heart.extendedVectorFirstUse(.amx, thread: 2, now: clock), .enabled)
    XCTAssertFalse(cpu.inUse)
    XCTAssertTrue(cpu.userFillTiles(0x20))
    let second = cpu.data
    XCTAssertNotEqual(first, second)

    for _ in 0..<3 {
      yield(&heart, to: 1)
      XCTAssertEqual(cpu.data, first)
      yield(&heart, to: 2)
      XCTAssertEqual(cpu.data, second)
    }
    XCTAssertEqual(cpu.faults, 0)
    XCTAssertFalse(heart.machine.port.stateLost)
  }

  func testAMigratedThreadFindsItsTilesOnTheOtherCPU() throws {
    let first = X64CPU(layout: layout)
    let second = X64CPU(layout: layout)
    let areas = Areas()
    var source = heart(first, areas, identity: 1)
    var destination = heart(second, areas, identity: 2)
    XCTAssertTrue(source.create(id: 1, qos: SchedClass.normal))
    XCTAssertEqual(source.wake(1, now: 0), .leftIdle(to: 1))
    _ = give(areas, 1)
    XCTAssertEqual(source.extendedVectorFirstUse(.amx, thread: 1, now: clock), .enabled)
    XCTAssertTrue(first.userFillTiles(0x33))
    let tiles = first.data
    XCTAssertEqual(source.blockRunning(now: clock), .enteredIdle(from: 1))
    // The idle CPU holds no tiles.
    XCTAssertFalse(first.inUse)

    let migration = try XCTUnwrap(source.migrationSnapshot(1, now: clock))
    XCTAssertTrue(source.exportMigration(migration, now: clock))
    XCTAssertNotNil(destination.importMigration(
      migration, now: clock, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertEqual(destination.wake(1, now: clock), .leftIdle(to: 1))
    XCTAssertEqual(second.data, tiles)
    XCTAssertFalse(second.armed)
    XCTAssertEqual(first.faults + second.faults, 0)
  }

  func testTilesAreRefusedWithoutStorageAndOtherUnitsAlways() {
    let cpu = X64CPU(layout: layout)
    let areas = Areas()
    var heart = heart(cpu, areas)
    twoThreads(&heart)
    XCTAssertEqual(heart.extendedVectorFirstUse(.amx, thread: 1, now: clock), .refused)
    XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 1, now: clock), .refused)
    XCTAssertEqual(heart.extendedVectorFirstUse(.sme, thread: 1, now: clock), .refused)
    XCTAssertFalse(cpu.userFillTiles(1))
    XCTAssertEqual(heart.extendedVectorSaveMask(of: 1), 0)
    // A CPU's initial image must hold a whole image.
    XCTAssertNil(Port(
      hardware: cpu, storage: areas, layout: layout,
      initial: LazyVectorArea(address: give(areas, 9).address, count: 4096)))
  }

  func testARefusedFirstUseControlWriteIsReported() {
    let cpu = X64CPU(layout: layout)
    let areas = Areas()
    var heart = heart(cpu, areas)
    twoThreads(&heart)
    _ = give(areas, 1)
    cpu.failPublish = true

    XCTAssertEqual(heart.extendedVectorFirstUse(.amx, thread: 1, now: clock), .refused)
    XCTAssertEqual(heart.extendedVectorSaveMask(of: 1), 0)
    XCTAssertTrue(heart.machine.port.stateLost)
    XCTAssertTrue(cpu.armed)
    XCTAssertFalse(cpu.userFillTiles(1))
  }

  func testTheTrapControlIsWrittenOnlyWhenOwnershipChanges() {
    let cpu = X64CPU(layout: layout)
    let areas = Areas()
    var heart = heart(cpu, areas)
    twoThreads(&heart)
    yield(&heart, to: 2)
    let settled = cpu.controlWrites
    for _ in 0..<8 {
      clock += tick
      _ = heart.dispatch(now: clock, yield: true)
    }
    XCTAssertEqual(cpu.controlWrites, settled)
  }

  /// A full resident set of threads that all own tiles, rotated: a switch
  /// copies one thread's tiles out and one in, whatever the number of
  /// threads.
  func testSwitchBenchmarkWithEveryThreadOwningTiles() {
    let cpu = X64CPU(layout: layout)
    let areas = Areas()
    var heart = heart(cpu, areas)
    for id in UInt64(1)...64 {
      XCTAssertTrue(heart.create(id: id, qos: SchedClass.normal))
      XCTAssertNotNil(heart.wake(id, now: 0))
      _ = give(areas, id)
    }
    var now = UInt64(0)
    for _ in 0..<64 {
      XCTAssertEqual(heart.extendedVectorFirstUse(.amx, thread: heart.running, now: now), .enabled)
      XCTAssertTrue(cpu.userFillTiles(UInt8(truncatingIfNeeded: heart.running)))
      now += 1_000
      _ = heart.dispatch(now: now, yield: true)
    }
    let before = areas.lookups
    var switches = 0
    measureOperations {
      for _ in 0..<64 {
        now += 1_000
        _ = heart.dispatch(now: now, yield: true)
        switches += 1
      }
    }
    XCTAssertEqual(areas.lookups - before, 2 * switches)
    XCTAssertEqual(cpu.faults, 0)
    XCTAssertFalse(heart.machine.port.stateLost)
  }
}
