import TarwinBlock
import TarwinBlockKernel
import TarwinBlockQos
import TarwinBlockWire
import TarwinDevice
import TarwinIoCompletion
import TarwinIPC
import XCTest

private struct PortDeviceTestPorts: IoPorts, ~Copyable {
  var storage: CompletionPort
  var retained = 0

  init(storage: UnsafeMutableBufferPointer<PortSlot>) {
    self.storage = CompletionPort(storage: storage)!
  }

  mutating func retainPort(_ koid: UInt64) -> Bool {
    guard koid == 7 else { return false }
    retained += 1
    return true
  }

  mutating func withLockedPort(_ koid: UInt64, _ visit: (inout CompletionPort) -> Void) {
    precondition(koid == 7)
    visit(&storage)
  }

  mutating func releasePort(_ koid: UInt64) {
    precondition(koid == 7)
    retained -= 1
  }

  mutating func wakePort(_ koid: UInt64, count: Int) {
    precondition(koid == 7)
  }
}

private struct PortDeviceTestThreading: BlockQosThreading {
  var effective: UInt8?
  var ceiling: UInt8

  mutating func threadReport() -> BlockQosThreadReport? {
    guard let effective else { return nil }
    return BlockQosThreadReport(effectiveClass: effective, ioCeiling: ceiling)
  }
}

final class BlockKernelPortDeviceTests: XCTestCase {
  private func registration(depth: UInt32 = 2) -> BlockDeviceRegistration {
    BlockDeviceRegistration(
      limits: BlockLimits(
        capacity: 8192, blockBytes: 512, maxVectors: 4, flush: true, fua: false,
        discard: false, zero: false, readOnly: false)!,
      queueCount: 2, queueDepth: depth)!
  }

  private func command(_ lba: UInt64, queue: UInt32, qos: IoQos = .interactive) -> BlockCommand {
    BlockCommand(op: .write, lba: lba, blocks: 1, qos: qos, queue: queue)
  }

  private func blockSlots(_ count: Int) -> UnsafeMutableBufferPointer<BlockSlot> {
    let slots = UnsafeMutableBufferPointer<BlockSlot>.allocate(capacity: count)
    for index in slots.indices { slots.initializeElement(at: index, to: BlockSlot()) }
    return slots
  }

  private func portSlots(_ count: Int) -> UnsafeMutableBufferPointer<PortSlot> {
    let slots = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: count)
    slots.initialize(repeating: PortSlot())
    return slots
  }

  private func controlStorage(
    _ count: Int
  ) -> (UnsafeMutableBufferPointer<BlockDeviceControlSlot>, UnsafeMutableBufferPointer<Int32>) {
    let slots = UnsafeMutableBufferPointer<BlockDeviceControlSlot>.allocate(capacity: count)
    slots.initialize(repeating: BlockDeviceControlSlot())
    let buckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: count)
    buckets.initialize(repeating: -1)
    return (slots, buckets)
  }

  private func laneMemory() -> UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 4096)
  }

  private func pairs(
    _ first: IoRingMapping, _ second: IoRingMapping
  ) -> UnsafeMutableBufferPointer<BlockKernelRingPair> {
    let pairs = UnsafeMutableBufferPointer<BlockKernelRingPair>.allocate(capacity: 2)
    precondition(BlockKernelRingSet.initializePair(at: 0, into: pairs, queue: 0, mapping: first))
    precondition(BlockKernelRingSet.initializePair(at: 1, into: pairs, queue: 1, mapping: second))
    return pairs
  }

  private func releaseTwoLanes(
    _ memory0: UnsafeMutableRawBufferPointer, _ memory1: UnsafeMutableRawBufferPointer,
    _ slots: UnsafeMutableBufferPointer<BlockSlot>,
    _ pairs: UnsafeMutableBufferPointer<BlockKernelRingPair>
  ) {
    memory0.deallocate()
    memory1.deallocate()
    slots.deinitialize()
    slots.deallocate()
    pairs.deinitialize()
    pairs.deallocate()
  }

  func testConstructionRequiresControlRegistrationAndQosSubmissionUsesRegisteredFanout() {
    let memory0 = laneMemory()
    let memory1 = laneMemory()
    let slots = blockSlots(8)
    let mapping0 = IoRingMapping(initializing: memory0, count: 64, stride: 64)!
    let mapping1 = IoRingMapping(initializing: memory1, count: 64, stride: 64)!
    let lanePairs = pairs(mapping0, mapping1)
    let (controlSlots, controlBuckets) = controlStorage(4)
    let completionSlots = portSlots(2)
    defer {
      releaseTwoLanes(memory0, memory1, slots, lanePairs)
      controlSlots.deallocate()
      controlBuckets.deallocate()
      completionSlots.deinitialize()
      completionSlots.deallocate()
    }
    var control = BlockDeviceControl(slots: controlSlots, buckets: controlBuckets)!
    if case .some = BlockKernelPortDevice(device: 9, control: control, slots: slots, pairs: lanePairs) {
      XCTFail("an unregistered device constructed a data-plane attachment")
    }
    XCTAssertNil(control.register(device: 9, driver: 101, registration: registration()))
    let narrowPairs = UnsafeMutableBufferPointer<BlockKernelRingPair>.allocate(capacity: 1)
    precondition(
      BlockKernelRingSet.initializePair(at: 0, into: narrowPairs, queue: 0, mapping: mapping0))
    if case .some = BlockKernelPortDevice(
      device: 9, control: control, slots: slots, pairs: narrowPairs)
    {
      XCTFail("a narrower fanout than the control registration constructed a device")
    }
    narrowPairs.deinitialize()
    narrowPairs.deallocate()
    var device = BlockKernelPortDevice(device: 9, control: control, slots: slots, pairs: lanePairs)!
    var ports = PortDeviceTestPorts(storage: completionSlots)
    var threading = PortDeviceTestThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.utility)

    let id = device.submitStamped(
      command(3, queue: 1), requested: .deadline,
      object: 9, key: 11, port: 7, ports: &ports, threading: &threading)
    XCTAssertNotEqual(id ?? 0, 0)
    var driver = mapping1.endpoint(completion: false, producer: false)!
    let published = device.drainRequests(
      laneBudget: 2, perLaneBudget: 1, operationBudget: 1
    ) { _, _ in BlockPayload(list: 0x4000, vectors: 1) }
    XCTAssertEqual(published.count, 1)
    XCTAssertEqual(published.lanesVisited, 2)

    var record = RingRecord()
    XCTAssertEqual(driver.pop(into: &record), .transferred(notifyPeer: false))
    let request = BlockRequest(record: record, epoch: 1, queue: 1)
    XCTAssertEqual(request?.id, id ?? 0)
    XCTAssertEqual(request?.qos, .utility)
  }

  func testRestartRequiresReplacementControlAdmissionAndReplaysOnFreshRings() {
    let memory0 = laneMemory()
    let memory1 = laneMemory()
    let newMemory0 = laneMemory()
    let newMemory1 = laneMemory()
    let slots = blockSlots(8)
    let mapping0 = IoRingMapping(initializing: memory0, count: 64, stride: 64)!
    let mapping1 = IoRingMapping(initializing: memory1, count: 64, stride: 64)!
    let newMapping0 = IoRingMapping(initializing: newMemory0, count: 64, stride: 64)!
    let newMapping1 = IoRingMapping(initializing: newMemory1, count: 64, stride: 64)!
    let lanePairs = pairs(mapping0, mapping1)
    let replacementPairs = pairs(newMapping0, newMapping1)
    let (controlSlots, controlBuckets) = controlStorage(4)
    let completionSlots = portSlots(2)
    defer {
      releaseTwoLanes(memory0, memory1, slots, lanePairs)
      newMemory0.deallocate()
      newMemory1.deallocate()
      replacementPairs.deinitialize()
      replacementPairs.deallocate()
      controlSlots.deallocate()
      controlBuckets.deallocate()
      completionSlots.deinitialize()
      completionSlots.deallocate()
    }
    var control = BlockDeviceControl(slots: controlSlots, buckets: controlBuckets)!
    var initialSession = BlockControlSession(device: 9, driver: 101, role: .initial)!
    XCTAssertEqual(
      initialSession.admit(registration().record(), control: &control),
      .registered(registration()))
    var device = BlockKernelPortDevice(device: 9, control: control, slots: slots, pairs: lanePairs)!
    var ports = PortDeviceTestPorts(storage: completionSlots)
    var threading = PortDeviceTestThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.utility)

    let id = device.submitStamped(
      command(4, queue: 0), requested: .deadline,
      object: 9, key: 11, port: 7, ports: &ports, threading: &threading) ?? 0
    XCTAssertNotEqual(id, 0)
    var resolutionEpochs: [UInt64] = []
    var oldDriver = mapping0.endpoint(completion: false, producer: false)!
    let first = device.drainRequests(
      laneBudget: 2, perLaneBudget: 1, operationBudget: 1
    ) { _, epoch in
      resolutionEpochs.append(epoch)
      return BlockPayload(list: 0x4000, vectors: 1)
    }
    XCTAssertEqual(first.count, 1)
    var initialRecord = RingRecord()
    XCTAssertEqual(oldDriver.pop(into: &initialRecord), .transferred(notifyPeer: false))
    let initial = BlockRequest(record: initialRecord, epoch: 1, queue: 0)
    XCTAssertEqual(initial?.id, id)
    XCTAssertEqual(initial?.qos, .utility)
    XCTAssertEqual(initial?.payload.list, 0x4000)

    XCTAssertEqual(
      device.restart(control: control, replacementPairs: replacementPairs) { true },
      .noReplacement)
    var replacementSession = BlockControlSession(device: 9, driver: 202, role: .replacement)!
    XCTAssertEqual(
      replacementSession.admit(registration().record(), control: &control),
      .replaced(registration()))
    let wrongLanePairs = UnsafeMutableBufferPointer<BlockKernelRingPair>.allocate(capacity: 2)
    guard let wrongLane0 = BlockKernelRingPair(queue: 1, mapping: newMapping0),
      let wrongLane1 = BlockKernelRingPair(queue: 0, mapping: newMapping1)
    else {
      XCTFail("direct mismatched-lane test pairs did not construct")
      return
    }
    unsafe wrongLanePairs.initializeElement(at: 0, to: wrongLane0)
    unsafe wrongLanePairs.initializeElement(at: 1, to: wrongLane1)
    XCTAssertEqual(
      device.restart(control: control, replacementPairs: wrongLanePairs) { true },
      .invalidReplacementRings)
    wrongLanePairs.deinitialize()
    wrongLanePairs.deallocate()
    XCTAssertEqual(
      device.restart(control: control, replacementPairs: replacementPairs) { false },
      .drainIncomplete)
    XCTAssertEqual(device.epoch, 1)
    XCTAssertEqual(device.driver, 101)
    XCTAssertNil(device.restart(control: control, replacementPairs: replacementPairs) { true })
    XCTAssertEqual(device.epoch, 2)
    XCTAssertEqual(device.driver, 202)

    var replacementDriver = newMapping0.endpoint(completion: false, producer: false)!
    let replay = device.drainRequests(
      laneBudget: 2, perLaneBudget: 1, operationBudget: 1
    ) { _, epoch in
      resolutionEpochs.append(epoch)
      return BlockPayload(list: 0x5000, vectors: 1)
    }
    XCTAssertEqual(replay.count, 1)
    XCTAssertEqual(resolutionEpochs, [1, 2])
    var record = RingRecord()
    XCTAssertEqual(replacementDriver.pop(into: &record), .transferred(notifyPeer: false))
    let replayed = BlockRequest(record: record, epoch: 2, queue: 0)
    XCTAssertEqual(replayed?.id, id)
    XCTAssertEqual(replayed?.op, initial?.op)
    XCTAssertEqual(replayed?.qos, initial?.qos)
    XCTAssertEqual(replayed?.lba, initial?.lba)
    XCTAssertEqual(replayed?.blocks, initial?.blocks)
    XCTAssertEqual(replayed?.queue, initial?.queue)
    XCTAssertEqual(replayed?.payload.vectors, initial?.payload.vectors)
    XCTAssertEqual(replayed?.payload.zone, initial?.payload.zone)
    XCTAssertEqual(replayed?.payload.list, 0x5000)

    var completions = newMapping0.endpoint(completion: true, producer: true)!
    XCTAssertEqual(
      completions.push(BlockCompletion(id: id, epoch: 1, queue: 0, status: .ok).record()),
      .transferred(notifyPeer: false))
    XCTAssertEqual(
      completions.push(BlockCompletion(id: id, epoch: 2, queue: 0, status: .ok).record()),
      .transferred(notifyPeer: false))
    let drained = device.drainCompletions(laneBudget: 2, perLaneBudget: 2, operationBudget: 2)
    XCTAssertEqual(drained.count, 2)
    XCTAssertEqual(drained.accepted, 1)
    XCTAssertEqual(drained.rejected, 1)
    XCTAssertEqual(
      device.releaseTerminal(at: 20, ports: &ports, retireBuffers: { _ in true }),
      .released(id))
    XCTAssertEqual(ports.retained, 0)

    let changedShape = BlockDeviceRegistration(
      limits: registration().limits, queueCount: 2, queueDepth: 1)!
    XCTAssertEqual(
      control.replace(device: 9, driver: 303, registration: changedShape),
      .registrationChanged)
    XCTAssertTrue(control.remove(device: 9))
    XCTAssertNil(control.register(device: 9, driver: 303, registration: changedShape))
    XCTAssertEqual(
      device.restart(control: control, replacementPairs: replacementPairs) { true },
      .registrationChanged)
  }

  func testRestartAtFullControlAndPendingCapacityReplaysEveryLiveOperation() {
    let memory0 = laneMemory()
    let memory1 = laneMemory()
    let newMemory0 = laneMemory()
    let newMemory1 = laneMemory()
    let slots = blockSlots(8)
    let mapping0 = IoRingMapping(initializing: memory0, count: 64, stride: 64)!
    let mapping1 = IoRingMapping(initializing: memory1, count: 64, stride: 64)!
    let newMapping0 = IoRingMapping(initializing: newMemory0, count: 64, stride: 64)!
    let newMapping1 = IoRingMapping(initializing: newMemory1, count: 64, stride: 64)!
    let lanePairs = pairs(mapping0, mapping1)
    let replacementPairs = pairs(newMapping0, newMapping1)
    let (controlSlots, controlBuckets) = controlStorage(32)
    let completionSlots = portSlots(8)
    defer {
      releaseTwoLanes(memory0, memory1, slots, lanePairs)
      newMemory0.deallocate()
      newMemory1.deallocate()
      replacementPairs.deinitialize()
      replacementPairs.deallocate()
      controlSlots.deallocate()
      controlBuckets.deallocate()
      completionSlots.deinitialize()
      completionSlots.deallocate()
    }
    var control = BlockDeviceControl(slots: controlSlots, buckets: controlBuckets)!
    for device in 1..<32 {
      XCTAssertNil(
        control.register(
          device: UInt64(device), driver: UInt64(1000 + device),
          registration: registration(depth: 8)))
    }
    var initialSession = BlockControlSession(device: 1000, driver: 500, role: .initial)!
    XCTAssertEqual(
      initialSession.admit(registration(depth: 8).record(), control: &control),
      .registered(registration(depth: 8)))
    XCTAssertEqual(
      control.register(device: 2000, driver: 2000, registration: registration(depth: 8)),
      .capacity)
    var device = BlockKernelPortDevice(device: 1000, control: control, slots: slots, pairs: lanePairs)!
    var ports = PortDeviceTestPorts(storage: completionSlots)
    var threading = PortDeviceTestThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.interactive)

    var ids: [UInt64] = []
    for index in 0..<8 {
      let id = device.submitStamped(
        command(UInt64(index), queue: UInt32(index % 2)), requested: nil,
        object: 9, key: UInt64(index + 1), port: 7, ports: &ports, threading: &threading) ?? 0
      XCTAssertNotEqual(id, 0)
      ids.append(id)
    }
    XCTAssertEqual(ids.count, 8)
    XCTAssertEqual(ports.retained, 8)

    var replacementSession = BlockControlSession(device: 1000, driver: 501, role: .replacement)!
    XCTAssertEqual(
      replacementSession.admit(registration(depth: 8).record(), control: &control),
      .replaced(registration(depth: 8)))
    XCTAssertNil(device.restart(control: control, replacementPairs: replacementPairs) { true })
    var replacementDriver0 = newMapping0.endpoint(completion: false, producer: false)!
    var replacementDriver1 = newMapping1.endpoint(completion: false, producer: false)!
    var published: UInt32 = 0
    for _ in 0..<4 {
      let replay = device.drainRequests(
        laneBudget: 2, perLaneBudget: 8, operationBudget: 8
      ) { _, epoch in
        XCTAssertEqual(epoch, 2)
        return BlockPayload(list: 0x6000, vectors: 1)
      }
      XCTAssertEqual(replay.count, 2)
      published += replay.count
    }
    XCTAssertEqual(published, 8)

    for lane in 0..<2 {
      for position in 0..<4 {
        var record = RingRecord()
        if lane == 0 {
          XCTAssertEqual(replacementDriver0.pop(into: &record), .transferred(notifyPeer: false))
        } else {
          XCTAssertEqual(replacementDriver1.pop(into: &record), .transferred(notifyPeer: false))
        }
        let request = BlockRequest(record: record, epoch: 2, queue: UInt32(lane))
        XCTAssertEqual(request?.id, ids[position * 2 + lane])
        XCTAssertEqual(request?.payload.list, 0x6000)
      }
    }
  }

  func testRemovalRequiresDrainEvidenceAndErasesControlOnlyAfterTerminalTransition() {
    let memory0 = laneMemory()
    let memory1 = laneMemory()
    let slots = blockSlots(8)
    let mapping0 = IoRingMapping(initializing: memory0, count: 64, stride: 64)!
    let mapping1 = IoRingMapping(initializing: memory1, count: 64, stride: 64)!
    let lanePairs = pairs(mapping0, mapping1)
    let (controlSlots, controlBuckets) = controlStorage(4)
    let completionSlots = portSlots(2)
    defer {
      releaseTwoLanes(memory0, memory1, slots, lanePairs)
      controlSlots.deallocate()
      controlBuckets.deallocate()
      completionSlots.deinitialize()
      completionSlots.deallocate()
    }
    var control = BlockDeviceControl(slots: controlSlots, buckets: controlBuckets)!
    XCTAssertNil(control.register(device: 9, driver: 101, registration: registration()))
    var device = BlockKernelPortDevice(device: 9, control: control, slots: slots, pairs: lanePairs)!
    var ports = PortDeviceTestPorts(storage: completionSlots)
    var threading = PortDeviceTestThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.interactive)
    let id = device.submitStamped(
      command(5, queue: 0), requested: nil,
      object: 9, key: 55, port: 7, ports: &ports, threading: &threading) ?? 0
    XCTAssertNotEqual(id, 0)
    XCTAssertEqual(ports.retained, 1)
    var replacementSession = BlockControlSession(device: 9, driver: 202, role: .replacement)!
    XCTAssertEqual(
      replacementSession.admit(registration().record(), control: &control),
      .replaced(registration()))

    XCTAssertEqual(device.remove(control: &control) { false }, .drainIncomplete)
    XCTAssertNotNil(control.registration(for: 9))
    XCTAssertNil(device.remove(control: &control) { true })
    XCTAssertNil(control.registration(for: 9))
    XCTAssertEqual(
      device.releaseTerminal(at: 30, ports: &ports, retireBuffers: { _ in true }),
      .released(id))
    let lost = ports.storage.take()!
    XCTAssertEqual(lost.key, 55)
    XCTAssertEqual(lost.error, 70)
    XCTAssertEqual(ports.retained, 0)
    XCTAssertEqual(device.remove(control: &control) { true }, .missingDevice)
    XCTAssertNil(control.register(device: 9, driver: 303, registration: registration()))
    XCTAssertEqual(device.remove(control: &control) { true }, .schedulerRefused)
    XCTAssertNotNil(control.registration(for: 9))
    XCTAssertTrue(control.remove(device: 9))
    let changedShape = BlockDeviceRegistration(
      limits: registration().limits, queueCount: 2, queueDepth: 1)!
    XCTAssertNil(control.register(device: 9, driver: 303, registration: changedShape))
    XCTAssertEqual(device.remove(control: &control) { true }, .registrationChanged)
    XCTAssertNotNil(control.registration(for: 9))
  }
}
