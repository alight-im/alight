import TarwinABI
import TarwinDevice
import TarwinObject
import TarwinSyscall
import XCTest

private struct Teardown: GroupTeardown {
  var mask = true, unmap = true, dma = true, reset = true
  func maskInterrupts(group: UInt64) -> Bool { mask }
  func revokeMaps(group: UInt64) -> Bool { unmap }
  func retireDma(group: UInt64) -> Bool { dma }
  func reset(group: UInt64) -> Bool { reset }
}

/// Harness driving the two MmioRange selectors through their real provider
/// dispatch. The lookup closures model the device registry's retained
/// inventory and bindings; copy and mapping primitives are host fakes.
private final class MmioHarness: MmioCallContext {
  var process: ProcessExecution
  let tree: JobTree
  var registry: HardwareRegistry
  var inventory: SlotMmioInventory?
  var binding: SlotMmioRangeBinding?
  var copyOK = true, copiedBytes = 0, copies = 0
  var mapOutcome: MmioMapOutcome = .mapped(0xdead0000)
  var mappedBase: UInt64?, mappedLength: UInt64?, mappedCache: DeviceCache?
  var mapCalls = 0

  init(
    process: consuming ProcessExecution, tree: consuming JobTree,
    registry: consuming HardwareRegistry
  ) {
    self.process = consume process
    self.tree = consume tree
    self.registry = consume registry
  }

  func withLockedMmioRanges(_ query: SlotMmioRangesQuery) -> CallResult {
    query.issue(
      to: &process, tree: tree, registry: registry,
      lookup: { [self] header in
        guard let inventory, inventory.slot == header else { return nil }
        return inventory
      },
      copyOut: { [self] _, bytes in
        copies += 1
        copiedBytes += bytes.count
        return copyOK
      })
  }

  func withLockedMmioMap(_ query: SlotMmioMapQuery) -> CallResult {
    query.issue(
      to: &process, tree: tree, registry: registry, pageSize: 4096,
      lookup: { [self] header in
        guard let binding, binding.range == header else { return nil }
        return binding
      },
      mapNx: { [self] _, base, length, cache in
        mapCalls += 1
        mappedBase = base
        mappedLength = length
        mappedCache = cache
        return mapOutcome
      })
  }
}

final class MmioCallTests: XCTestCase {
  private final class World {
    let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 1)
    let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 1)
    let threads = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 1)
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 8)
    let h = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 5)
    let ids = KoidSource()
    var harness: MmioHarness?
    var lease: GroupLease?
    var slotName: UInt64 = 0
    init() {
      jobs.initialize(repeating: .init())
      members.initialize(repeating: .init())
      threads.initialize(repeating: .init())
      for (i, kind) in [
        TarwinKind.job, TarwinKind.process, TarwinKind.deviceSlot,
        TarwinKind.mmioRange, TarwinKind.mmioRange,
      ].enumerated() {
        (h + i).initialize(
          to: ObjectHeader(
            source: ids, ownerJob: i == 0 ? 0 : h.pointee.koid,
            kind: kind, maximumRights: 0x7ff)!)
      }
    }
    /// Headers: 0 job, 1 process, 2 slot, 3 register range, 4 framebuffer range.
    func make() -> MmioHarness? {
      let limits = JobLimits(
        processes: 1, threadsPerProcess: 1, handlesPerProcess: 8,
        footprint: 1 << 20, cpuShare: 1, maxQos: 5, jetsamBand: 1, ioRank: 1, entitlements: 0,
        denials: 0, killOnClose: false)
      guard let tree = JobTree(jobs: jobs, members: members, root: h.pointee, limits: limits),
        let p = ProcessExecution(
          header: .init(h + 1), job: tree.root, tree: tree, slots: threads, cells: cells, salt: 77)
      else { return nil }
      let dev = HardwareDevice(
        location: .firmware(1), parent: nil, stable: .init(high: 7, low: 2),
        identity: 11, deviceClass: 0, group: 7,
        mmio: [
          MmioAperture(range: DeviceRange(base: 0x1_0000_0000, length: 0x4000), frameBuffer: false),
          MmioAperture(
            range: DeviceRange(base: 0x1_0001_0000, length: 0x8000), frameBuffer: true),
        ],
        wiredInterrupts: 0, powerStates: 1, wakeCapable: false)
      guard var registry = HardwareRegistry(limit: 1) else { return nil }
      var teardown = Teardown()
      guard registry.stage([dev], reason: .orderly), registry.commit(&teardown) else { return nil }
      let harness = MmioHarness(process: p, tree: tree, registry: consume registry)
      guard
        let lease = harness.registry.assign(
          deviceRoot: true, node: 1, process: harness.process.member.id, isolate: { _, _ in true })
      else { return nil }
      self.lease = lease
      harness.inventory = SlotMmioInventory(
        slot: UnsafePointer(h + 2), lease: lease, ranges: [UnsafePointer(h + 3), UnsafePointer(h + 4)])
      harness.binding = SlotMmioRangeBinding(
        range: UnsafePointer(h + 3), lease: lease, node: 1, apertureIndex: 0)
      self.harness = harness
      return harness
    }
    func finish() {
      guard let harness else { return }
      harness.process.withHandlesWriter { table in
        table.drain { _ in XCTFail("object released while the test holds its initial reference") }
      }
      for i in 0..<5 { XCTAssertEqual((h + i).pointee.release(), .destroy) }
      h.deinitialize(count: 5)
      h.deallocate()
      cells.deinitialize()
      cells.deallocate()
      threads.deinitialize()
      threads.deallocate()
      jobs.deinitialize()
      jobs.deallocate()
      members.deinitialize()
      members.deallocate()
    }
  }

  private func withWorld(_ body: (World, MmioHarness, inout MmioCalls<MmioHarness>) -> Void) {
    let world = World()
    guard let harness = world.make() else {
      XCTFail("world construction")
      return
    }
    var provider = MmioCalls(harness)
    var tableProbe = [UInt64](repeating: 0, count: 8)
    _ = tableProbe
    // Install the slot handle through the process table writer.
    let installed = harness.process.withHandlesWriter { table -> UInt64 in
      guard case .installed(let name) = table.install(UnsafePointer(world.h + 2), rights: 0x7ff)
      else { return 0 }
      return name
    }
    XCTAssertNotEqual(installed, 0)
    world.slotName = installed
    body(world, harness, &provider)
    world.finish()
  }

  private func invoke(
    _ provider: inout MmioCalls<MmioHarness>, _ number: UInt64, _ words: [UInt64]
  ) -> CallResult {
    words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
  }

  func testProviderShapeAndRangesCountQuery() {
    withWorld { world, harness, provider in
      XCTAssertEqual(provider.argumentCount(for: TarwinCall.deviceSlotMmioRanges), 3)
      XCTAssertEqual(provider.argumentCount(for: TarwinCall.mmioRangeMap), 4)
      XCTAssertNil(provider.argumentCount(for: 42))
      XCTAssertFalse(provider.copyUserWords(from: 0, into: .init(start: nil, count: 0)))
      // Bad argument count and unknown selector are plain errors.
      XCTAssertEqual(invoke(&provider, TarwinCall.deviceSlotMmioRanges, [1]).code, 1)
      XCTAssertEqual(invoke(&provider, 9999, [0, 0, 0]).code, 10)
      // Count query: no output written, total reported.
      let count = invoke(&provider, TarwinCall.deviceSlotMmioRanges, [world.slotName, 0, 0])
      XCTAssertEqual(count.status, 0)
      XCTAssertEqual(count.first, 2)
      XCTAssertEqual(count.second, 0)
      XCTAssertEqual(harness.copies, 0)
    }
  }

  func testRangesFullShortAndRollback() {
    withWorld { world, harness, provider in
      // Full query writes both handles.
      let full = invoke(&provider, TarwinCall.deviceSlotMmioRanges, [world.slotName, 0x8000, 2])
      XCTAssertEqual(full.status, 0)
      XCTAssertEqual(full.first, 2)
      XCTAssertEqual(full.second, 2)
      XCTAssertEqual(harness.copiedBytes, 16)
      // A short output is explicit: total still 2, written 1.
      let short = invoke(&provider, TarwinCall.deviceSlotMmioRanges, [world.slotName, 0x8000, 1])
      XCTAssertEqual(short.status, 0)
      XCTAssertEqual(short.first, 2)
      XCTAssertEqual(short.second, 1)
      // Capacity above the inventory writes everything.
      let wide = invoke(&provider, TarwinCall.deviceSlotMmioRanges, [world.slotName, 0x8000, 16])
      XCTAssertEqual(wide.first, 2)
      XCTAssertEqual(wide.second, 2)
      harness.process.withHandlesWriter { table in
        XCTAssertEqual(table.count, 1 + 2 + 1 + 2)
      }
      // Copy failure rolls back every installed handle.
      harness.copyOK = false
      let before = harness.process.withHandlesWriter { $0.count }
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotMmioRanges, [world.slotName, 0x8000, 2]).code, 1)
      harness.process.withHandlesWriter { table in
        XCTAssertEqual(table.count, before)
      }
    }
  }

  func testRangesRejectsBadArgumentsAndAuthority() {
    withWorld { world, harness, provider in
      // Misaligned output, impossible capacity, unknown handle.
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotMmioRanges, [world.slotName, 0x8001, 1]).code, 1)
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotMmioRanges, [world.slotName, 0x8000, 17]).code, 1)
      // The count query is exactly capacity zero and output zero.
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotMmioRanges, [world.slotName, 0x8000, 0]).code, 1)
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotMmioRanges, [0xf00d, 0x8000, 1]).code, 2)
      // Wrong object kind: the mmio range itself is not a slot.
      let wrongKind = harness.process.withHandlesWriter { table -> UInt64 in
        guard case .installed(let name) = table.install(UnsafePointer(world.h + 3), rights: 0x7ff)
        else { return 0 }
        return name
      }
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotMmioRanges, [wrongKind, 0x8000, 1]).code, 3)
      // A slot handle without manage rights cannot enumerate the inventory.
      let weak = harness.process.withHandlesWriter { table -> UInt64 in
        guard case .installed(let name) = table.install(UnsafePointer(world.h + 2), rights: 16)
        else { return 0 }
        return name
      }
      XCTAssertNotEqual(weak, 0)
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotMmioRanges, [weak, 0x8000, 1]).code, 4)
      // No published inventory: stale epoch.
      harness.inventory = nil
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotMmioRanges, [world.slotName, 0x8000, 1]).code, 70)
      // An inventory naming another node is not the registry's lease.
      harness.inventory = SlotMmioInventory(
        slot: UnsafePointer(world.h + 2),
        lease: GroupLease(node: 99, group: 7, process: harness.process.member.id, epoch: 1),
        ranges: [UnsafePointer(world.h + 3)])
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotMmioRanges, [world.slotName, 0x8000, 1]).code, 70)
      // A lease owned by another process is not the caller's.
      harness.inventory = SlotMmioInventory(
        slot: UnsafePointer(world.h + 2),
        lease: GroupLease(node: 1, group: 7, process: 4242, epoch: 1),
        ranges: [UnsafePointer(world.h + 3)])
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotMmioRanges, [world.slotName, 0x8000, 1]).code, 4)
    }
  }

  func testRangesHandleTableLimit() {
    withWorld { world, harness, provider in
      // Fill the table to capacity (slot plus six more cells filled one by one).
      harness.process.withHandlesWriter { table in
        while table.freeCount > 1 {
          guard case .installed = table.install(UnsafePointer(world.h + 3), rights: 16)
          else { break }
        }
      }
      let before = harness.process.withHandlesWriter { $0.count }
      // Two ranges do not fit into one free cell.
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotMmioRanges, [world.slotName, 0x8000, 2]).code, 33)
      harness.process.withHandlesWriter { table in
        XCTAssertEqual(table.count, before)
      }
    }
  }

  func testMapRegisterAndFrameBuffer() {
    withWorld { world, harness, provider in
      // Install both ranges with the driver rights.
      let (reg, fb) = harness.process.withHandlesWriter { table -> (UInt64, UInt64) in
        guard case .installed(let a) = table.install(UnsafePointer(world.h + 3), rights: 528),
          case .installed(let b) = table.install(UnsafePointer(world.h + 4), rights: 528)
        else { return (0, 0) }
        return (a, b)
      }
      XCTAssertNotEqual(reg, 0)
      XCTAssertNotEqual(fb, 0)
      // Device-register mapping inside the aperture.
      let r = invoke(&provider, TarwinCall.mmioRangeMap, [reg, 0x1000, 0x2000, 0])
      XCTAssertEqual(r.status, 0)
      XCTAssertEqual(r.first, 0xdead0000)
      XCTAssertEqual(harness.mappedBase, 0x1_0000_1000)
      XCTAssertEqual(harness.mappedLength, 0x2000)
      XCTAssertEqual(harness.mappedCache, .register)
      // Write-combining requires a framebuffer aperture.
      XCTAssertEqual(invoke(&provider, TarwinCall.mmioRangeMap, [reg, 0, 0x1000, 1]).code, 4)
      // The framebuffer binding must target its own aperture.
      harness.binding = SlotMmioRangeBinding(
        range: UnsafePointer(world.h + 4), lease: world.lease!, node: 1, apertureIndex: 1)
      let f = invoke(&provider, TarwinCall.mmioRangeMap, [fb, 0, 0x4000, 1])
      XCTAssertEqual(f.status, 0)
      XCTAssertEqual(harness.mappedBase, 0x1_0001_0000)
      XCTAssertEqual(harness.mappedCache, .frameBuffer)
    }
  }

  func testMapRejectsBadGeometryAndAuthority() {
    withWorld { world, harness, provider in
      let reg = harness.process.withHandlesWriter { table -> UInt64 in
        guard case .installed(let a) = table.install(UnsafePointer(world.h + 3), rights: 528)
        else { return 0 }
        return a
      }
      // Zero bytes, unknown cache mode, beyond-aperture end, unaligned offset.
      XCTAssertEqual(invoke(&provider, TarwinCall.mmioRangeMap, [reg, 0, 0, 0]).code, 1)
      XCTAssertEqual(invoke(&provider, TarwinCall.mmioRangeMap, [reg, 0, 0x1000, 2]).code, 1)
      XCTAssertEqual(invoke(&provider, TarwinCall.mmioRangeMap, [reg, 0x3000, 0x2000, 0]).code, 1)
      XCTAssertEqual(invoke(&provider, TarwinCall.mmioRangeMap, [reg, 0x800, 0x1000, 0]).code, 1)
      XCTAssertEqual(invoke(&provider, TarwinCall.mmioRangeMap, [reg, 0x1000, 0x800, 0]).code, 1)
      XCTAssertEqual(harness.mapCalls, 0)
      // Unknown handle, wrong kind, missing the map right.
      XCTAssertEqual(invoke(&provider, TarwinCall.mmioRangeMap, [0xf00d, 0, 0x1000, 0]).code, 2)
      XCTAssertEqual(
        invoke(&provider, TarwinCall.mmioRangeMap, [world.slotName, 0, 0x1000, 0]).code, 3)
      let weak = harness.process.withHandlesWriter { table -> UInt64 in
        guard case .installed(let a) = table.install(UnsafePointer(world.h + 3), rights: 512)
        else { return 0 }
        return a
      }
      XCTAssertEqual(invoke(&provider, TarwinCall.mmioRangeMap, [weak, 0, 0x1000, 0]).code, 4)
      // No binding: the object is not part of a live epoch.
      harness.binding = nil
      XCTAssertEqual(invoke(&provider, TarwinCall.mmioRangeMap, [reg, 0, 0x1000, 0]).code, 70)
      // A binding owned by another process is not the caller's.
      harness.binding = SlotMmioRangeBinding(
        range: UnsafePointer(world.h + 3),
        lease: GroupLease(node: 1, group: 7, process: 4242, epoch: 1), node: 1, apertureIndex: 0)
      XCTAssertEqual(invoke(&provider, TarwinCall.mmioRangeMap, [reg, 0, 0x1000, 0]).code, 4)
    }
  }

  func testMapPlatformFailureAndRevocation() {
    withWorld { world, harness, provider in
      let reg = harness.process.withHandlesWriter { table -> UInt64 in
        guard case .installed(let a) = table.install(UnsafePointer(world.h + 3), rights: 528)
        else { return 0 }
        return a
      }
      harness.mapOutcome = .outOfMemory
      XCTAssertEqual(invoke(&provider, TarwinCall.mmioRangeMap, [reg, 0, 0x1000, 0]).code, 30)
      harness.mapOutcome = .unsupported
      XCTAssertEqual(invoke(&provider, TarwinCall.mmioRangeMap, [reg, 0, 0x1000, 0]).code, 10)
      harness.mapOutcome = .mapped(0xdead0000)
      XCTAssertEqual(invoke(&provider, TarwinCall.mmioRangeMap, [reg, 0, 0x1000, 0]).status, 0)
      // After the group's revocation the lease is dead and mapping refuses.
      var teardown = Teardown()
      XCTAssertTrue(
        harness.registry.revoke(world.lease!, deviceRoot: true, provider: &teardown))
      XCTAssertEqual(invoke(&provider, TarwinCall.mmioRangeMap, [reg, 0, 0x1000, 0]).code, 70)
    }
  }
}
