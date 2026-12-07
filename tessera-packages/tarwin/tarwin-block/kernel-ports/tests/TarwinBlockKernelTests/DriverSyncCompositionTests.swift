import TarwinBlock
import TarwinBlockDriver
import TarwinBlockKernel
import TarwinBlockQos
import TarwinBlockWire
import TarwinDevice
import TarwinIoCompletion
import TarwinIPC
import XCTest

private struct DriverCompositionPorts: IoPorts, ~Copyable {
  var storage: CompletionPort
  var retained = 0

  init(storage: UnsafeMutableBufferPointer<PortSlot>) {
    self.storage = CompletionPort(storage: storage)!
  }

  mutating func retainPort(_ koid: UInt64) -> Bool {
    guard koid == 77 else { return false }
    retained += 1
    return true
  }

  mutating func withLockedPort(_ koid: UInt64, _ visit: (inout CompletionPort) -> Void) {
    precondition(koid == 77)
    visit(&storage)
  }

  mutating func releasePort(_ koid: UInt64) {
    precondition(koid == 77)
    retained -= 1
  }

  mutating func wakePort(_ koid: UInt64, count: Int) {
    precondition(koid == 77)
  }
}

private struct DriverCompositionExecution: BlockQosExecutionContext {
  let effectiveClass: UInt8
  let process: UInt64

  mutating func executionReport() -> BlockQosExecutionReport? {
    BlockQosExecutionReport(effectiveClass: effectiveClass, process: process)
  }
}

/// Whole-composition evidence for storage restart: the kernel completion-port
/// device and the production synchronous driver owner share the same real IPC
/// rings rather than each side being driven by hand-written records. This is
/// the small seam on which transparent restart otherwise depends: the driver
/// stops admission and exchanges epochs while the scheduler replays the same
/// operation byte-exactly into the replacement rings.
final class BlockKernelDriverSyncCompositionTests: XCTestCase {
  private struct Lanes {
    let memories: [UnsafeMutableRawBufferPointer]
    let kernelPairs: UnsafeMutableBufferPointer<BlockKernelRingPair>
    let driverPairs: UnsafeMutableBufferPointer<BlockDriverRingPair>

    init(count: Int, epoch: UInt64) {
      var memories: [UnsafeMutableRawBufferPointer] = []
      let kernelPairs = UnsafeMutableBufferPointer<BlockKernelRingPair>.allocate(capacity: count)
      let driverPairs = UnsafeMutableBufferPointer<BlockDriverRingPair>.allocate(capacity: count)
      for index in 0..<count {
        let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 4096)
        memories.append(memory)
        let mapping = IoRingMapping(initializing: memory, count: 64, stride: 64)!
        precondition(
          BlockKernelRingSet.initializePair(
            at: index, into: kernelPairs, queue: UInt32(index), mapping: mapping))
        precondition(
          BlockDriverRingSet.initializePair(
            at: index, into: driverPairs, queue: UInt32(index), epoch: epoch,
            mapping: mapping))
      }
      self.memories = memories
      self.kernelPairs = kernelPairs
      self.driverPairs = driverPairs
    }

    func teardown() {
      driverPairs.deinitialize()
      driverPairs.deallocate()
      kernelPairs.deinitialize()
      kernelPairs.deallocate()
      for memory in memories { memory.deallocate() }
    }
  }

  private func registration() -> BlockDeviceRegistration {
    BlockDeviceRegistration(
      limits: BlockLimits(
        capacity: 4096, blockBytes: 512, maxVectors: 4, flush: true, fua: false,
        discard: false, zero: false, readOnly: false)!,
      queueCount: 2, queueDepth: 2)!
  }

  private func slots<Element: ~Copyable>(
    _ count: Int, _ make: () -> Element
  ) -> UnsafeMutableBufferPointer<Element> {
    let slots = UnsafeMutableBufferPointer<Element>.allocate(capacity: count)
    for index in slots.indices { slots.initializeElement(at: index, to: make()) }
    return slots
  }

  func testKernelPortDeviceAndSyncDriverRestartThroughSharedRings() {
    let initial = Lanes(count: 2, epoch: 1)
    let replacement = Lanes(count: 2, epoch: 2)
    let blockSlots = slots(8) { BlockSlot() }
    let portStorage = slots(2) { PortSlot() }
    let ceilingStorage = slots(2) { BlockQosCeilingSlot() }
    let controlSlots = slots(4) { BlockDeviceControlSlot() }
    let buckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 4)
    buckets.initialize(repeating: -1)
    let ceilingBuckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 2)
    ceilingBuckets.initialize(repeating: -1)
    defer {
      initial.teardown()
      replacement.teardown()
      blockSlots.deinitialize()
      blockSlots.deallocate()
      portStorage.deinitialize()
      portStorage.deallocate()
      ceilingStorage.deinitialize()
      ceilingStorage.deallocate()
      controlSlots.deinitialize()
      controlSlots.deallocate()
      buckets.deallocate()
      ceilingBuckets.deallocate()
    }

    var control = BlockDeviceControl(slots: controlSlots, buckets: buckets)!
    var initialSession = BlockControlSession(device: 9, driver: 101, role: .initial)!
    XCTAssertEqual(
      initialSession.admit(registration().record(), control: &control),
      .registered(registration()))
    var kernel = BlockKernelPortDevice(
      device: 9, control: control, slots: blockSlots, pairs: initial.kernelPairs)!
    guard let initialFanout = BlockDriverRingSet(
      registration: registration(), epoch: 1, pairs: initial.driverPairs)
    else { return XCTFail("registered initial driver fanout rejected") }
    var driver = BlockDriverSyncService(fanout: initialFanout)
    var ports = DriverCompositionPorts(storage: portStorage)
    guard let ceilings = BlockQosProcessCeilings(
      slots: ceilingStorage, buckets: ceilingBuckets)
    else { return XCTFail("fixed process ceiling storage rejected") }
    var threading = BlockQosProcessThreading(
      context: DriverCompositionExecution(
        effectiveClass: BlockThreadClass.interactive, process: 44),
      ceilings: ceilings)
    XCTAssertTrue(threading.apply(ioCeiling: BlockThreadClass.utility, process: 44))

    let id = kernel.submitStamped(
      BlockCommand(op: .write, lba: 12, blocks: 1, qos: .interactive, queue: 1),
      requested: .deadline, object: 9, key: 21, port: 77,
      ports: &ports, threading: &threading) ?? 0
    XCTAssertNotEqual(id, 0)
    let publication = kernel.drainRequests(
      laneBudget: 2, perLaneBudget: 1, operationBudget: 1
    ) { operation, epoch in
      XCTAssertEqual(operation, id)
      XCTAssertEqual(epoch, 1)
      return BlockPayload(list: 0x7000, vectors: 1)
    }
    XCTAssertEqual(publication.count, 1)

    var served: [(id: UInt64, epoch: UInt64, queue: UInt32, qos: IoQos, list: UInt64)] = []
    let initialService = driver.drain(
      laneBudget: 2, perLaneBudget: 1, operationBudget: 1
    ) { request in
      served.append(
        (
          id: request.id, epoch: request.epoch, queue: request.queue,
          qos: request.qos, list: request.payload.list))
      return .ok
    }
    XCTAssertEqual(initialService.served, 1)
    XCTAssertEqual(served.count, 1)
    XCTAssertEqual(served.first?.id, id)
    XCTAssertEqual(served.first?.epoch, 1)
    XCTAssertEqual(served.first?.queue, 1)
    XCTAssertEqual(served.first?.qos, .utility)
    XCTAssertEqual(served.first?.list, 0x7000)

    // The synchronous backend is already quiescent once its service call has
    // returned. Recovery is still explicit: admission stops, completion-only
    // drains prove the boundary and only then does the driver owner exchange
    // into fresh replacement pairs at exactly the next epoch.
    driver.beginDrain()
    let stopped = driver.drain(
      laneBudget: 2, perLaneBudget: 4, operationBudget: 4
    ) { _ in
      XCTFail("a draining synchronous driver started new media")
      return .media
    }
    XCTAssertEqual(stopped.requests, 0)
    let drainProof = driver.drainRecovery(laneBudget: 2) == .drained
    XCTAssertTrue(drainProof)
    guard let replacementFanout = BlockDriverRingSet(
      registration: registration(), epoch: 2, pairs: replacement.driverPairs)
    else { return XCTFail("registered replacement driver fanout rejected") }
    XCTAssertNil(driver.installReplacement(replacementFanout))
    XCTAssertEqual(driver.epoch, 2)

    var replacementSession = BlockControlSession(device: 9, driver: 202, role: .replacement)!
    XCTAssertEqual(
      replacementSession.admit(registration().record(), control: &control),
      .replaced(registration()))
    XCTAssertNil(
      kernel.restart(control: control, replacementPairs: replacement.kernelPairs) { drainProof })
    XCTAssertEqual(kernel.epoch, 2)
    XCTAssertEqual(kernel.driver, 202)

    // The scheduler, not the driver, owns replay. Its record carries the same
    // operation and stamped class, resolves the protected payload again and
    // reaches the production replacement driver over the shared replacement
    // rings at epoch two.
    let replayPublication = kernel.drainRequests(
      laneBudget: 2, perLaneBudget: 1, operationBudget: 1
    ) { operation, epoch in
      XCTAssertEqual(operation, id)
      XCTAssertEqual(epoch, 2)
      return BlockPayload(list: 0x7100, vectors: 1)
    }
    XCTAssertEqual(replayPublication.count, 1)
    let replacementService = driver.drain(
      laneBudget: 2, perLaneBudget: 1, operationBudget: 1
    ) { request in
      served.append(
        (
          id: request.id, epoch: request.epoch, queue: request.queue,
          qos: request.qos, list: request.payload.list))
      return .ok
    }
    XCTAssertEqual(replacementService.served, 1)
    XCTAssertEqual(served.last?.id, id)
    XCTAssertEqual(served.last?.epoch, 2)
    XCTAssertEqual(served.last?.queue, 1)
    XCTAssertEqual(served.last?.qos, .utility)
    XCTAssertEqual(served.last?.list, 0x7100)

    let completionDrain = kernel.drainCompletions(
      laneBudget: 2, perLaneBudget: 2, operationBudget: 2)
    XCTAssertEqual(completionDrain.count, 1)
    XCTAssertEqual(completionDrain.accepted, 1)
    XCTAssertEqual(completionDrain.rejected, 0)
    XCTAssertEqual(
      kernel.releaseTerminal(at: 20, ports: &ports, retireBuffers: { _ in true }),
      .released(id))
    XCTAssertEqual(ports.retained, 0)
  }

  /// Removal is a two-sided ordered transition rather than two independent
  /// terminal flags. The driver's noncommitting occupancy proof can be used
  /// by the kernel without making the driver inert when kernel recovery is
  /// refused; only after the kernel terminal transition succeeds does the
  /// production driver service enter its permanent removed state.
  func testKernelPortDeviceAndSyncDriverRemovalCommitInOrder() {
    let initial = Lanes(count: 2, epoch: 1)
    let blockSlots = slots(4) { BlockSlot() }
    let portStorage = slots(2) { PortSlot() }
    let ceilingStorage = slots(2) { BlockQosCeilingSlot() }
    let controlSlots = slots(4) { BlockDeviceControlSlot() }
    let buckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 4)
    buckets.initialize(repeating: -1)
    let ceilingBuckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 2)
    ceilingBuckets.initialize(repeating: -1)
    defer {
      initial.teardown()
      blockSlots.deinitialize()
      blockSlots.deallocate()
      portStorage.deinitialize()
      portStorage.deallocate()
      ceilingStorage.deinitialize()
      ceilingStorage.deallocate()
      controlSlots.deinitialize()
      controlSlots.deallocate()
      buckets.deallocate()
      ceilingBuckets.deallocate()
    }

    var control = BlockDeviceControl(slots: controlSlots, buckets: buckets)!
    var initialSession = BlockControlSession(device: 9, driver: 101, role: .initial)!
    XCTAssertEqual(
      initialSession.admit(registration().record(), control: &control),
      .registered(registration()))
    var kernel = BlockKernelPortDevice(
      device: 9, control: control, slots: blockSlots, pairs: initial.kernelPairs)!
    guard let initialFanout = BlockDriverRingSet(
      registration: registration(), epoch: 1, pairs: initial.driverPairs)
    else { return XCTFail("registered initial driver fanout rejected") }
    var driver = BlockDriverSyncService(fanout: initialFanout)
    var ports = DriverCompositionPorts(storage: portStorage)
    guard let ceilings = BlockQosProcessCeilings(
      slots: ceilingStorage, buckets: ceilingBuckets)
    else { return XCTFail("fixed process ceiling storage rejected") }
    var threading = BlockQosProcessThreading(
      context: DriverCompositionExecution(
        effectiveClass: BlockThreadClass.interactive, process: 44),
      ceilings: ceilings)
    XCTAssertTrue(threading.apply(ioCeiling: BlockThreadClass.utility, process: 44))

    let id = kernel.submitStamped(
      BlockCommand(op: .flush, lba: 0, blocks: 0, qos: .interactive, queue: 0),
      requested: .deadline, object: 9, key: 31, port: 77,
      ports: &ports, threading: &threading) ?? 0
    XCTAssertNotEqual(id, 0)
    let publication = kernel.drainRequests(
      laneBudget: 2, perLaneBudget: 1, operationBudget: 1
    ) { operation, epoch in
      XCTAssertEqual(operation, id)
      XCTAssertEqual(epoch, 1)
      return BlockPayload()
    }
    XCTAssertEqual(publication.count, 1)
    let service = driver.drain(
      laneBudget: 2, perLaneBudget: 1, operationBudget: 1) { request in
      XCTAssertEqual(request.id, id)
      XCTAssertEqual(request.epoch, 1)
      XCTAssertEqual(request.qos, .utility)
      return .ok
    }
    XCTAssertEqual(service.served, 1)

    driver.beginDrain()
    XCTAssertTrue(driver.isRemovalDrained)
    XCTAssertEqual(kernel.remove(control: &control) { false }, .drainIncomplete)
    XCTAssertEqual(driver.phase, .draining)
    XCTAssertNotNil(control.registration(for: 9))

    XCTAssertNil(kernel.remove(control: &control) { driver.isRemovalDrained })
    XCTAssertNil(control.registration(for: 9))
    XCTAssertEqual(driver.phase, .draining)
    XCTAssertTrue(driver.finishRemoval())
    XCTAssertEqual(driver.phase, .removed)
    XCTAssertEqual(
      driver.drainCompletions(laneBudget: 2), BlockDriverFanoutDrain(stop: .removed))
    XCTAssertEqual(
      kernel.releaseTerminal(at: 40, ports: &ports, retireBuffers: { _ in true }),
      .released(id))
    let packet = ports.storage.take()
    XCTAssertEqual(packet?.key, 31)
    XCTAssertEqual(packet?.error, 70)
    XCTAssertEqual(ports.retained, 0)
  }
}
