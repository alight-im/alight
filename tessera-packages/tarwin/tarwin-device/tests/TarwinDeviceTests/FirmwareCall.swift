import TarwinABI
import TarwinDevice
import TarwinObject
import TarwinSyscall
import XCTest

private struct FirmwareTeardown: GroupTeardown {
  var mask = true, unmap = true, dma = true, reset = true
  func maskInterrupts(group: UInt64) -> Bool { mask }
  func revokeMaps(group: UInt64) -> Bool { unmap }
  func retireDma(group: UInt64) -> Bool { dma }
  func reset(group: UInt64) -> Bool { reset }
}

/// Harness driving DeviceSlot.firmwareCall through its real provider
/// dispatch. The mediated-service table, platform invocation and user
/// copies are host fakes; handle tables, leases and the registry are real.
private final class FirmwareHarness: FirmwareCallContext {
  var process: ProcessExecution
  let tree: JobTree
  var registry: HardwareRegistry
  var table: SlotFirmwareServices?
  var copyInOK = true, copyOutOK = true
  var copiedIn = 0, copiedOut = 0
  var invokeCalls = 0
  var invokeGroup: UInt64?, invokeEpoch: UInt64?, invokeService: UInt32?
  var invokeInputs: [UInt64] = []
  var answer: FirmwareInvocation = .completed([])

  init(
    process: consuming ProcessExecution, tree: consuming JobTree,
    registry: consuming HardwareRegistry
  ) {
    self.process = consume process
    self.tree = consume tree
    self.registry = consume registry
  }

  func withLockedFirmwareCall(_ query: SlotFirmwareCallQuery) -> CallResult {
    query.issue(
      to: &process, tree: tree, registry: registry,
      lookup: { [self] header in
        guard let table, table.slot == header else { return nil }
        return table
      },
      copyIn: { [self] _, buffer in
        for i in 0..<buffer.count { buffer[i] = UInt64(0x100 + i) }
        copiedIn += buffer.count
        return copyInOK
      },
      invoke: { [self] group, epoch, service, words in
        invokeCalls += 1
        invokeGroup = group
        invokeEpoch = epoch
        invokeService = service
        invokeInputs = Array(words)
        return answer
      },
      copyOut: { [self] _, bytes in
        copiedOut += bytes.count
        return copyOutOK
      })
  }
}

final class FirmwareCallTests: XCTestCase {
  private final class World {
    let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 1)
    let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 1)
    let threads = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 1)
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 10)
    let h = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 3)
    let ids = KoidSource()
    var harness: FirmwareHarness?
    var lease: GroupLease?
    var slotName: UInt64 = 0

    init() {
      jobs.initialize(repeating: .init())
      members.initialize(repeating: .init())
      threads.initialize(repeating: .init())
      for (i, kind) in [TarwinKind.job, TarwinKind.process, TarwinKind.deviceSlot]
        .enumerated()
      {
        (h + i).initialize(
          to: ObjectHeader(
            source: ids, ownerJob: i == 0 ? 0 : h.pointee.koid,
            kind: kind, maximumRights: 0x7ff)!)
      }
    }

    /// Services: 0 = two inputs one output, 1 = no inputs no outputs.
    func make() -> FirmwareHarness? {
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
        identity: 11, deviceClass: 0, group: 7, mmio: [], wiredInterrupts: 0,
        powerStates: 1, wakeCapable: false)
      guard var registry = HardwareRegistry(limit: 1) else { return nil }
      var teardown = FirmwareTeardown()
      guard registry.stage([dev], reason: .orderly), registry.commit(&teardown) else { return nil }
      let harness = FirmwareHarness(process: p, tree: tree, registry: consume registry)
      guard
        let lease = harness.registry.assign(
          deviceRoot: true, node: 1, process: harness.process.member.id, isolate: { _, _ in true })
      else { return nil }
      self.lease = lease
      guard
        let services = SlotFirmwareServices(
          slot: UnsafePointer(h + 2), lease: lease,
          services: [FirmwareService(inputs: 2, outputs: 1)!, FirmwareService(inputs: 0, outputs: 0)!])
      else { return nil }
      harness.table = services
      self.harness = harness
      return harness
    }

    func finish() {
      guard let harness else { return }
      harness.process.withHandlesWriter { table in
        table.drain { _ in XCTFail("object released while the test holds its initial reference") }
      }
      for i in 0..<3 { XCTAssertEqual((h + i).pointee.release(), .destroy) }
      h.deinitialize(count: 3)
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
    _ body: (World, FirmwareHarness, inout FirmwareCalls<FirmwareHarness>) -> Void
  ) {
    let world = World()
    guard let harness = world.make() else {
      XCTFail("world construction")
      return
    }
    var provider = FirmwareCalls(harness)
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
    _ provider: inout FirmwareCalls<FirmwareHarness>, _ words: [UInt64]
  ) -> CallResult {
    words.withUnsafeBufferPointer {
      provider.invoke(number: TarwinCall.deviceSlotFirmwareCall, words: $0)
    }
  }

  func testProviderShape() {
    withWorld { _, harness, provider in
      XCTAssertEqual(provider.argumentCount(for: TarwinCall.deviceSlotFirmwareCall), 6)
      XCTAssertNil(provider.argumentCount(for: TarwinCall.deviceSlotReset))
      XCTAssertNil(provider.argumentCount(for: 42))
      XCTAssertFalse(provider.copyUserWords(from: 0, into: .init(start: nil, count: 0)))
      var wrong = provider
      XCTAssertEqual(
        invoke(&wrong, [1, 2, 3]).code, 1)
      XCTAssertEqual(harness.invokeCalls, 0)
      var badNumber = FirmwareCalls(harness)
      let r = [UInt64](repeating: 0, count: 6).withUnsafeBufferPointer {
        badNumber.invoke(number: 9999, words: $0)
      }
      XCTAssertEqual(r.code, 10)
    }
  }

  func testSuccessfulInvocationCopiesExactly() {
    withWorld { world, harness, provider in
      harness.answer = .completed([0xfeed])
      let result = invoke(&provider, [world.slotName, 0, 0x8000, 2, 0x9000, 1])
      XCTAssertEqual(result.status, 0)
      XCTAssertEqual(result.first, 1)
      XCTAssertEqual(result.second, 0)
      XCTAssertEqual(harness.invokeCalls, 1)
      XCTAssertEqual(harness.invokeGroup, 7)
      XCTAssertEqual(harness.invokeEpoch, world.lease?.epoch)
      XCTAssertEqual(harness.invokeService, 0)
      XCTAssertEqual(harness.invokeInputs, [0x100, 0x101])
      XCTAssertEqual(harness.copiedIn, 2)
      XCTAssertEqual(harness.copiedOut, 8)
    }
  }

  func testZeroWordServiceRequiresZeroAddresses() {
    withWorld { world, harness, provider in
      harness.answer = .completed([])
      let result = invoke(&provider, [world.slotName, 1, 0, 0, 0, 0])
      XCTAssertEqual(result.status, 0)
      XCTAssertEqual(harness.invokeInputs, [])
      XCTAssertEqual(harness.copiedIn, 0)
      XCTAssertEqual(harness.copiedOut, 0)
      // A zero-count direction with a nonzero address is malformed.
      harness.invokeCalls = 0
      XCTAssertEqual(invoke(&provider, [world.slotName, 1, 0x8000, 0, 0, 0]).code, 1)
      XCTAssertEqual(harness.invokeCalls, 0)
    }
  }

  func testArityMismatchNeverInvokes() {
    withWorld { world, harness, provider in
      XCTAssertEqual(invoke(&provider, [world.slotName, 0, 0x8000, 1, 0x9000, 1]).code, 1)
      XCTAssertEqual(invoke(&provider, [world.slotName, 0, 0x8000, 2, 0x9000, 2]).code, 1)
      XCTAssertEqual(invoke(&provider, [world.slotName, 2, 0, 0, 0, 0]).code, 1)
      XCTAssertEqual(harness.invokeCalls, 0)
    }
  }

  func testAuthorityAndOwnership() {
    withWorld { world, harness, provider in
      XCTAssertEqual(invoke(&provider, [0xf00d, 0, 0x8000, 2, 0x9000, 1]).code, 2)
      let wrongKind = harness.process.withHandlesWriter { table -> UInt64 in
        guard case .installed(let name) = table.install(UnsafePointer(world.h + 1), rights: 0x7ff)
        else { return 0 }
        return name
      }
      XCTAssertEqual(invoke(&provider, [wrongKind, 0, 0x8000, 2, 0x9000, 1]).code, 3)
      let weak = harness.process.withHandlesWriter { table -> UInt64 in
        guard case .installed(let name) = table.install(UnsafePointer(world.h + 2), rights: 64)
        else { return 0 }
        return name
      }
      XCTAssertEqual(invoke(&provider, [weak, 0, 0x8000, 2, 0x9000, 1]).code, 4)
      // No mediated table for the live lease: a registry fault, not a driver error.
      harness.table = nil
      XCTAssertEqual(invoke(&provider, [world.slotName, 0, 0x8000, 2, 0x9000, 1]).code, 70)
      // A table bound to a different slot object is not evidence.
      let alien = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
      alien.initialize(
        to: ObjectHeader(
          source: world.ids, ownerJob: world.h.pointee.koid,
          kind: TarwinKind.deviceSlot, maximumRights: 0x7ff)!)
      harness.table = SlotFirmwareServices(
        slot: UnsafePointer(alien), lease: world.lease!,
        services: [FirmwareService(inputs: 2, outputs: 1)!])
      XCTAssertEqual(invoke(&provider, [world.slotName, 0, 0x8000, 2, 0x9000, 1]).code, 70)
      XCTAssertEqual(alien.pointee.release(), .destroy)
      alien.deinitialize(count: 1)
      alien.deallocate()
      XCTAssertEqual(harness.invokeCalls, 0)
    }
  }

  func testCopyFailuresAndPlatformCompletions() {
    withWorld { world, harness, provider in
      harness.answer = .completed([1])
      // Input copy failure: the platform is never invoked.
      harness.copyInOK = false
      XCTAssertEqual(invoke(&provider, [world.slotName, 0, 0x8000, 2, 0x9000, 1]).code, 1)
      XCTAssertEqual(harness.invokeCalls, 0)
      harness.copyInOK = true
      // Output copy failure after definite completion reports the copy error.
      harness.copyOutOK = false
      XCTAssertEqual(invoke(&provider, [world.slotName, 0, 0x8000, 2, 0x9000, 1]).code, 1)
      XCTAssertEqual(harness.invokeCalls, 1)
      harness.copyOutOK = true
      // Completion mapping: unsupported, uncertain, fault.
      harness.answer = .unsupported
      XCTAssertEqual(invoke(&provider, [world.slotName, 0, 0x8000, 2, 0x9000, 1]).code, 10)
      harness.answer = .uncertain
      XCTAssertEqual(invoke(&provider, [world.slotName, 0, 0x8000, 2, 0x9000, 1]).code, 24)
      harness.answer = .fault
      XCTAssertEqual(invoke(&provider, [world.slotName, 0, 0x8000, 2, 0x9000, 1]).code, 70)
      // A malformed platform answer with the wrong output count is a fault
      // and writes nothing.
      harness.answer = .completed([1, 2, 3])
      let before = harness.copiedOut
      XCTAssertEqual(invoke(&provider, [world.slotName, 0, 0x8000, 2, 0x9000, 1]).code, 70)
      XCTAssertEqual(harness.copiedOut, before)
    }
  }

  func testServiceTableValidation() {
    // Counts beyond the scalar bound are not mediatable services.
    XCTAssertNil(FirmwareService(inputs: 17, outputs: 0))
    XCTAssertNil(FirmwareService(inputs: 0, outputs: 17))
    XCTAssertNotNil(FirmwareService(inputs: 16, outputs: 16))
  }
}
