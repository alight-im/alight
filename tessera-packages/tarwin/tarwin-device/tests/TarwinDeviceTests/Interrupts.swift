import TarwinABI
import TarwinDevice
import TarwinObject
import TarwinSyscall
import XCTest

private struct InterruptTeardown: GroupTeardown {
  var mask = true, unmap = true, dma = true, reset = true
  func maskInterrupts(group: UInt64) -> Bool { mask }
  func revokeMaps(group: UInt64) -> Bool { unmap }
  func retireDma(group: UInt64) -> Bool { dma }
  func reset(group: UInt64) -> Bool { reset }
}

/// Harness driving DeviceSlot.interrupts and allocateVectors through their
/// real provider dispatch. Registry object inventories, routing/remapping and
/// user copies are host fakes; handle tables and leases are the real ones.
private final class InterruptHarness: InterruptsCallContext {
  var process: ProcessExecution
  let tree: JobTree
  var registry: HardwareRegistry
  var inventory: SlotInterruptInventory?
  var slotBinding: SlotObjectLeaseBinding?
  var copyOK = true, copiedBytes = 0, copies = 0
  var allocateCalls = 0, releaseCalls = 0
  var allocateGroup: UInt64?, allocateEpoch: UInt64?, allocateCount: UInt32?
  var allocationLease: GroupLease?
  var vectorObjects: [DeviceVectorObject] = []
  var vectorsAvailable = true

  init(
    process: consuming ProcessExecution, tree: consuming JobTree,
    registry: consuming HardwareRegistry
  ) {
    self.process = consume process
    self.tree = consume tree
    self.registry = consume registry
  }

  func withLockedInterrupts(_ query: SlotInterruptsQuery) -> CallResult {
    query.issue(
      to: &process, tree: tree, registry: registry,
      lookup: { [self] header in
        guard let inventory, inventory.slot == header else { return nil }
        return inventory
      },
      names: scratchWords(Int(maximumDeviceInterrupts)),
      copyOut: { [self] _, bytes in
        copies += 1
        copiedBytes += bytes.count
        return copyOK
      })
  }

  func withLockedVectorAllocation(_ query: SlotAllocateVectorsQuery) -> CallResult {
    query.issue(
      to: &process, tree: tree, registry: registry,
      lookup: { [self] header in
        guard let slotBinding, slotBinding.slot == header else { return nil }
        return slotBinding
      },
      allocate: { [self] group, epoch, count in
        allocateCalls += 1
        allocateGroup = group
        allocateEpoch = epoch
        allocateCount = count
        guard vectorsAvailable, let lease = allocationLease else { return nil }
        return SlotVectorAllocation(lease: lease, vectors: vectorObjects, count: count)
      },
      releaseAllocation: { [self] _ in releaseCalls += 1 },
      names: scratchWords(Int(maximumDeviceInterrupts)),
      copyOut: { [self] _, bytes in
        copies += 1
        copiedBytes += bytes.count
        return copyOK
      })
  }
}

final class InterruptsCallTests: XCTestCase {
  private final class World {
    let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 1)
    let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 1)
    let threads = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 1)
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 10)
    let h = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 7)
    let ids = KoidSource()
    var harness: InterruptHarness?
    var lease: GroupLease?
    var slotName: UInt64 = 0

    init() {
      jobs.initialize(repeating: .init())
      members.initialize(repeating: .init())
      threads.initialize(repeating: .init())
      for (i, kind) in [
        TarwinKind.job, TarwinKind.process, TarwinKind.deviceSlot,
        TarwinKind.interrupt, TarwinKind.interrupt, TarwinKind.interrupt,
        TarwinKind.interrupt,
      ].enumerated() {
        (h + i).initialize(
          to: ObjectHeader(
            source: ids, ownerJob: i == 0 ? 0 : h.pointee.koid,
            kind: kind, maximumRights: 0x7ff)!)
      }
    }

    /// Headers: 0 job, 1 process, 2 slot, 3-4 wired, 5-6 allocated vectors.
    func make() -> InterruptHarness? {
      let limits = JobLimits(
        processes: 1, threadsPerProcess: 1, handlesPerProcess: 10,
        footprint: 1 << 20, cpuShare: 1, maxQos: 5, jetsamBand: 1, ioRank: 1,
        entitlements: 0, denials: 0, killOnClose: false)
      guard let tree = JobTree(jobs: jobs, members: members, root: h.pointee, limits: limits),
        let p = ProcessExecution(
          header: .init(h + 1), job: tree.root, tree: tree, slots: threads, cells: cells,
          salt: 77)
      else { return nil }
      let dev = HardwareDevice(
        location: .firmware(1), parent: nil, stable: .init(high: 7, low: 2),
        identity: 11, deviceClass: 0, group: 7, mmio: [], wiredInterrupts: 2,
        powerStates: 1, wakeCapable: false)
      guard var registry = HardwareRegistry(limit: 1) else { return nil }
      var teardown = InterruptTeardown()
      guard registry.stage([dev], reason: .orderly), registry.commit(&teardown) else { return nil }
      let harness = InterruptHarness(process: p, tree: tree, registry: consume registry)
      guard
        let lease = harness.registry.assign(
          deviceRoot: true, node: 1, process: harness.process.member.id, isolate: { _, _ in true })
      else { return nil }
      self.lease = lease
      harness.inventory = SlotInterruptInventory(
        slot: UnsafePointer(h + 2), lease: lease,
        interrupts: [UnsafePointer(h + 3), UnsafePointer(h + 4)])
      harness.slotBinding = SlotObjectLeaseBinding(slot: UnsafePointer(h + 2), lease: lease)
      harness.allocationLease = lease
      harness.vectorObjects = [
        DeviceVectorObject(vector: 101, object: UnsafePointer(h + 5))!,
        DeviceVectorObject(vector: 102, object: UnsafePointer(h + 6))!,
      ]
      self.harness = harness
      return harness
    }

    func finish() {
      guard let harness else { return }
      harness.process.withHandlesWriter { table in
        table.drain { _ in XCTFail("object released while the test holds its initial reference") }
      }
      for i in 0..<7 { XCTAssertEqual((h + i).pointee.release(), .destroy) }
      h.deinitialize(count: 7)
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

  private func withWorld(
    _ body: (World, InterruptHarness, inout InterruptsCalls<InterruptHarness>) -> Void
  ) {
    let world = World()
    guard let harness = world.make() else {
      XCTFail("world construction")
      return
    }
    var provider = InterruptsCalls(harness)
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
    _ provider: inout InterruptsCalls<InterruptHarness>, _ number: UInt64, _ words: [UInt64]
  ) -> CallResult {
    words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
  }

  func testProviderShapeAndWiredCountQuery() {
    withWorld { world, harness, provider in
      XCTAssertEqual(provider.argumentCount(for: TarwinCall.deviceSlotInterrupts), 3)
      XCTAssertEqual(provider.argumentCount(for: TarwinCall.deviceSlotAllocateVectors), 4)
      XCTAssertNil(provider.argumentCount(for: 42))
      XCTAssertFalse(provider.copyUserWords(from: 0, into: .init(start: nil, count: 0)))
      XCTAssertEqual(invoke(&provider, TarwinCall.deviceSlotInterrupts, [1]).code, 1)
      XCTAssertEqual(invoke(&provider, 9999, [0, 0, 0]).code, 10)
      let count = invoke(&provider, TarwinCall.deviceSlotInterrupts, [world.slotName, 0, 0])
      XCTAssertEqual(count.status, 0)
      XCTAssertEqual(count.first, 2)
      XCTAssertEqual(count.second, 0)
      XCTAssertEqual(harness.copies, 0)
    }
  }

  func testWiredFullShortAndCopyRollback() {
    withWorld { world, harness, provider in
      let full = invoke(&provider, TarwinCall.deviceSlotInterrupts, [world.slotName, 0x8000, 2])
      XCTAssertEqual(full.status, 0)
      XCTAssertEqual(full.first, 2)
      XCTAssertEqual(full.second, 2)
      XCTAssertEqual(harness.copiedBytes, 16)
      let short = invoke(&provider, TarwinCall.deviceSlotInterrupts, [world.slotName, 0x8000, 1])
      XCTAssertEqual(short.status, 0)
      XCTAssertEqual(short.first, 2)
      XCTAssertEqual(short.second, 1)
      harness.process.withHandlesWriter { table in
        XCTAssertEqual(table.count, 1 + 2 + 1)
      }
      harness.copyOK = false
      let before = harness.process.withHandlesWriter { $0.count }
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotInterrupts, [world.slotName, 0x8000, 2]).code, 1)
      harness.process.withHandlesWriter { table in
        XCTAssertEqual(table.count, before)
      }
    }
  }

  func testWiredRejectsBadGeometryAndAuthority() {
    withWorld { world, harness, provider in
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotInterrupts, [world.slotName, 0x8001, 1]).code, 1)
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotInterrupts, [world.slotName, 0x8000, 0]).code, 1)
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotInterrupts, [0xf00d, 0x8000, 1]).code, 2)
      let wrongKind = harness.process.withHandlesWriter { table -> UInt64 in
        guard case .installed(let name) = table.install(UnsafePointer(world.h + 3), rights: 0x7ff)
        else { return 0 }
        return name
      }
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotInterrupts, [wrongKind, 0x8000, 1]).code, 3)
      let weak = harness.process.withHandlesWriter { table -> UInt64 in
        guard case .installed(let name) = table.install(UnsafePointer(world.h + 2), rights: 64)
        else { return 0 }
        return name
      }
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotInterrupts, [weak, 0x8000, 1]).code, 4)
      harness.inventory = nil
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotInterrupts, [world.slotName, 0x8000, 1]).code, 70)
      // A one-object inventory does not match the trusted enumeration count.
      harness.inventory = SlotInterruptInventory(
        slot: UnsafePointer(world.h + 2), lease: world.lease!,
        interrupts: [UnsafePointer(world.h + 3)])
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotInterrupts, [world.slotName, 0x8000, 1]).code, 70)
    }
  }

  func testVectorAllocationSuccessAndCopyRollback() {
    withWorld { world, harness, provider in
      let result = invoke(
        &provider, TarwinCall.deviceSlotAllocateVectors, [world.slotName, 2, 0x9000, 2])
      XCTAssertEqual(result.status, 0)
      XCTAssertEqual(result.first, 2)
      XCTAssertEqual(result.second, 2)
      XCTAssertEqual(harness.allocateCalls, 1)
      XCTAssertEqual(harness.allocateGroup, 7)
      XCTAssertEqual(harness.allocateEpoch, world.lease!.epoch)
      XCTAssertEqual(harness.allocateCount, 2)
      XCTAssertEqual(harness.releaseCalls, 0)
      XCTAssertEqual(harness.copiedBytes, 16)

      harness.copyOK = false
      let before = harness.process.withHandlesWriter { $0.count }
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotAllocateVectors, [world.slotName, 2, 0x9000, 2])
          .code, 1)
      XCTAssertEqual(harness.releaseCalls, 1)
      harness.process.withHandlesWriter { table in
        XCTAssertEqual(table.count, before)
      }
    }
  }

  func testVectorAllocationRejectsBeforePlatformAndReleasesMalformedAnswer() {
    withWorld { world, harness, provider in
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotAllocateVectors, [world.slotName, 0, 0x9000, 1])
          .code, 1)
      XCTAssertEqual(
        invoke(
          &provider, TarwinCall.deviceSlotAllocateVectors,
          [world.slotName, 2049, 0x9000, 2049]
        ).code, 1)
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotAllocateVectors, [world.slotName, 2, 0x9001, 2])
          .code, 1)
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotAllocateVectors, [world.slotName, 2, 0x9000, 1])
          .code, 1)
      XCTAssertEqual(harness.allocateCalls, 0)

      harness.allocationLease = GroupLease(
        node: world.lease!.node, group: world.lease!.group,
        process: harness.process.member.id, epoch: world.lease!.epoch + 1)
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotAllocateVectors, [world.slotName, 2, 0x9000, 2])
          .code, 70)
      XCTAssertEqual(harness.allocateCalls, 1)
      XCTAssertEqual(harness.releaseCalls, 1)

      harness.allocationLease = world.lease!
      harness.vectorsAvailable = false
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotAllocateVectors, [world.slotName, 2, 0x9000, 2])
          .code, 30)
      XCTAssertEqual(harness.releaseCalls, 1)
    }
  }

  func testVectorAllocationStopsAfterRevocation() {
    withWorld { world, harness, provider in
      var teardown = InterruptTeardown()
      XCTAssertTrue(harness.registry.revoke(world.lease!, deviceRoot: true, provider: &teardown))
      XCTAssertEqual(
        invoke(&provider, TarwinCall.deviceSlotAllocateVectors, [world.slotName, 2, 0x9000, 2])
          .code, 70)
      XCTAssertEqual(harness.allocateCalls, 0)
    }
  }
}
