import TarwinBlock
import TarwinBlockDriver
import TarwinBlockKernel
import TarwinBlockQos
import TarwinBlockWire
import TarwinDevice
import TarwinIoCompletion
import TarwinIPC
import XCTest

private struct AsyncCompositionPorts: IoPorts, ~Copyable {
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

private struct AsyncCompositionExecution: BlockQosExecutionContext {
  let effectiveClass: UInt8
  let process: UInt64

  mutating func executionReport() -> BlockQosExecutionReport? {
    BlockQosExecutionReport(effectiveClass: effectiveClass, process: process)
  }
}

/// Whole-composition evidence for asynchronous storage restart. The small
/// synchronous composition test cannot cover the property that makes real
/// hardware difficult: media accepted in one service turn finishes later,
/// while completion-ring evidence, kernel acceptance and epoch exchange are
/// separate ordered events. This test drives the production asynchronous
/// owner and the production kernel completion-port device over the same real
/// IPC rings.
final class BlockKernelDriverAsyncCompositionTests: XCTestCase {
  private struct Lanes {
    let memories: [UnsafeMutableRawBufferPointer]
    let kernelPairs: UnsafeMutableBufferPointer<BlockKernelRingPair>
    let driverPairs: UnsafeMutableBufferPointer<BlockDriverAsyncRingPair>
    let driverSlots: [UnsafeMutableBufferPointer<BlockDriverAsyncSlot>]

    init(count: Int, depth: Int, epoch: UInt64) {
      var memories: [UnsafeMutableRawBufferPointer] = []
      var driverSlots: [UnsafeMutableBufferPointer<BlockDriverAsyncSlot>] = []
      let kernelPairs = UnsafeMutableBufferPointer<BlockKernelRingPair>.allocate(capacity: count)
      let driverPairs = UnsafeMutableBufferPointer<BlockDriverAsyncRingPair>.allocate(capacity: count)
      for index in 0..<count {
        let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 4096)
        memories.append(memory)
        let mapping = IoRingMapping(initializing: memory, count: 64, stride: 64)!
        precondition(
          BlockKernelRingSet.initializePair(
            at: index, into: kernelPairs, queue: UInt32(index), mapping: mapping))
        let slots = UnsafeMutableBufferPointer<BlockDriverAsyncSlot>.allocate(capacity: depth)
        for slot in slots.indices { slots.initializeElement(at: slot, to: BlockDriverAsyncSlot()) }
        driverSlots.append(slots)
        precondition(
          BlockDriverAsyncRingSet.initializePair(
            at: index, into: driverPairs, queue: UInt32(index), epoch: epoch,
            mapping: mapping, slots: slots))
      }
      self.memories = memories
      self.kernelPairs = kernelPairs
      self.driverPairs = driverPairs
      self.driverSlots = driverSlots
    }

    func teardown() {
      driverPairs.deinitialize()
      driverPairs.deallocate()
      kernelPairs.deinitialize()
      kernelPairs.deallocate()
      for slots in driverSlots {
        slots.deinitialize()
        slots.deallocate()
      }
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

  func testKernelPortDeviceAndAsyncDriverRestartThroughSharedRings() {
    let initial = Lanes(count: 2, depth: 2, epoch: 1)
    let replacement = Lanes(count: 2, depth: 2, epoch: 2)
    let blockSlots = slots(8) { BlockSlot() }
    let portStorage = slots(3) { PortSlot() }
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
    guard let initialFanout = BlockDriverAsyncRingSet(
      registration: registration(), epoch: 1, pairs: initial.driverPairs)
    else { return XCTFail("registered initial asynchronous driver fanout rejected") }
    var driver = BlockDriverAsyncService(fanout: initialFanout)
    var ports = AsyncCompositionPorts(storage: portStorage)
    guard let ceilings = BlockQosProcessCeilings(
      slots: ceilingStorage, buckets: ceilingBuckets)
    else { return XCTFail("fixed process ceiling storage rejected") }
    var threading = BlockQosProcessThreading(
      context: AsyncCompositionExecution(
        effectiveClass: BlockThreadClass.interactive, process: 44),
      ceilings: ceilings)
    XCTAssertTrue(threading.apply(ioCeiling: BlockThreadClass.utility, process: 44))

    let first = kernel.submitStamped(
      BlockCommand(op: .write, lba: 12, blocks: 1, qos: .interactive, queue: 1),
      requested: .deadline, object: 9, key: 21, port: 77,
      ports: &ports, threading: &threading) ?? 0
    let second = kernel.submitStamped(
      BlockCommand(op: .write, lba: 20, blocks: 1, qos: .interactive, queue: 1),
      requested: .deadline, object: 9, key: 22, port: 77,
      ports: &ports, threading: &threading) ?? 0
    XCTAssertNotEqual(first, 0)
    XCTAssertNotEqual(second, 0)
    XCTAssertNotEqual(first, second)

    let publication = kernel.drainRequests(
      laneBudget: 2, perLaneBudget: 2, operationBudget: 2
    ) { operation, epoch in
      XCTAssertEqual(epoch, 1)
      XCTAssertTrue(operation == first || operation == second)
      return BlockPayload(list: operation == first ? 0x7000 : 0x7010, vectors: 1)
    }
    XCTAssertEqual(publication.count, 2)

    var started: [(id: UInt64, epoch: UInt64, queue: UInt32, token: UInt32, qos: IoQos, list: UInt64)] = []
    let initialService = driver.drain(
      laneBudget: 2, perLaneRequestBudget: 2, perLaneCompletionBudget: 0,
      operationBudget: 2
    ) { request, token in
      started.append(
        (
          id: request.id, epoch: request.epoch, queue: request.queue, token: token,
          qos: request.qos, list: request.payload.list))
      return .accepted
    }
    XCTAssertEqual(initialService.served, 2)
    XCTAssertEqual(started.count, 2)
    XCTAssertEqual(started.first?.id, first)
    XCTAssertEqual(started.last?.id, second)
    XCTAssertEqual(started.first?.epoch, 1)
    XCTAssertEqual(started.first?.queue, 1)
    XCTAssertEqual(started.first?.qos, .utility)
    XCTAssertEqual(started.first?.list, 0x7000)
    XCTAssertEqual(driver.inFlightTotal, 2)

    // Admission stops before recovery, but asynchronous hardware still owns
    // the two tokens it accepted. Neither the driver owner nor the kernel
    // composition may treat the epoch as replaceable while that occupancy
    // exists.
    driver.beginDrain()
    var newStarts = 0
    let stopped = driver.drain(
      laneBudget: 2, perLaneRequestBudget: 4, perLaneCompletionBudget: 0,
      operationBudget: 4
    ) { _, _ in
      newStarts += 1
      return .accepted
    }
    XCTAssertEqual(stopped.served, 0)
    XCTAssertEqual(newStarts, 0)
    XCTAssertEqual(
      driver.drainRecovery(laneBudget: 2, perLaneCompletionBudget: 0),
      .draining(inFlight: 2, retainedCompletions: 0))
    guard let prematureReplacement = BlockDriverAsyncRingSet(
      registration: registration(), epoch: 2, pairs: replacement.driverPairs)
    else { return XCTFail("registered replacement asynchronous driver fanout rejected") }
    XCTAssertEqual(driver.installReplacement(prematureReplacement), .notDrained)

    var replacementSession = BlockControlSession(device: 9, driver: 202, role: .replacement)!
    XCTAssertEqual(
      replacementSession.admit(registration().record(), control: &control),
      .replaced(registration()))
    XCTAssertEqual(
      kernel.restart(control: control, replacementPairs: replacement.kernelPairs) { false },
      .drainIncomplete)
    XCTAssertEqual(kernel.epoch, 1)
    XCTAssertEqual(kernel.driver, 101)

    // Hardware completion is exact token evidence. Finish the older request
    // first and publish both completions to the old rings, but consume only
    // that older completion on the kernel side. The second completion then
    // represents genuinely uncertain media outcomes across replacement: the
    // scheduler did not accept it before the epoch advanced, so the operation
    // must replay rather than the driver fabricating or the kernel inferring
    // completion from backend drain.
    for operation in started {
      XCTAssertTrue(driver.finish(lane: operation.queue, token: operation.token, status: .ok))
    }
    XCTAssertEqual(driver.inFlightTotal, 0)
    let drainProof = driver.drainRecovery(laneBudget: 2, perLaneCompletionBudget: 2) == .drained
    XCTAssertTrue(drainProof)

    let oldCompletions = kernel.drainCompletions(
      laneBudget: 2, perLaneBudget: 1, operationBudget: 1)
    XCTAssertEqual(oldCompletions.count, 1)
    XCTAssertEqual(oldCompletions.accepted, 1)
    XCTAssertEqual(
      kernel.releaseTerminal(at: 20, ports: &ports, retireBuffers: { _ in true }),
      .released(first))
    XCTAssertEqual(ports.retained, 1)

    guard let replacementFanout = BlockDriverAsyncRingSet(
      registration: registration(), epoch: 2, pairs: replacement.driverPairs)
    else { return XCTFail("registered replacement asynchronous driver fanout rejected") }
    XCTAssertNil(driver.installReplacement(replacementFanout))
    XCTAssertEqual(driver.phase, .serving)
    XCTAssertEqual(driver.epoch, 2)

    XCTAssertNil(
      kernel.restart(control: control, replacementPairs: replacement.kernelPairs) { drainProof })
    XCTAssertEqual(kernel.epoch, 2)
    XCTAssertEqual(kernel.driver, 202)

    // Only the operation whose old-epoch completion was not accepted replays.
    // Replay is byte-exact in command shape and enforced class while its DMA
    // payload is resolved again for the replacement driver domain.
    let replayPublication = kernel.drainRequests(
      laneBudget: 2, perLaneBudget: 1, operationBudget: 1
    ) { operation, epoch in
      XCTAssertEqual(operation, second)
      XCTAssertEqual(epoch, 2)
      return BlockPayload(list: 0x7100, vectors: 1)
    }
    XCTAssertEqual(replayPublication.count, 1)
    let replacementService = driver.drain(
      laneBudget: 2, perLaneRequestBudget: 1, perLaneCompletionBudget: 0,
      operationBudget: 1
    ) { request, token in
      started.append(
        (
          id: request.id, epoch: request.epoch, queue: request.queue, token: token,
          qos: request.qos, list: request.payload.list))
      return .accepted
    }
    XCTAssertEqual(replacementService.served, 1)
    XCTAssertEqual(started.count, 3)
    XCTAssertEqual(started.last?.id, second)
    XCTAssertEqual(started.last?.epoch, 2)
    XCTAssertEqual(started.last?.queue, 1)
    XCTAssertEqual(started.last?.qos, .utility)
    XCTAssertEqual(started.last?.list, 0x7100)
    XCTAssertEqual(started.filter { $0.id == first }.count, 1)

    guard let replayed = started.last else { return XCTFail("replacement media start missing") }
    XCTAssertTrue(driver.finish(lane: replayed.queue, token: replayed.token, status: .ok))
    let completionPublication = driver.drain(
      laneBudget: 2, perLaneRequestBudget: 0, perLaneCompletionBudget: 1,
      operationBudget: 0
    ) { _, _ in
      XCTFail("completion-only service started replacement media")
      return .completed(.media)
    }
    XCTAssertEqual(completionPublication.completions, 1)
    let completionDrain = kernel.drainCompletions(
      laneBudget: 2, perLaneBudget: 1, operationBudget: 1)
    XCTAssertEqual(completionDrain.count, 1)
    XCTAssertEqual(completionDrain.accepted, 1)
    XCTAssertEqual(completionDrain.rejected, 0)
    XCTAssertEqual(
      kernel.releaseTerminal(at: 30, ports: &ports, retireBuffers: { _ in true }),
      .released(second))
    XCTAssertEqual(ports.retained, 0)
  }
}
