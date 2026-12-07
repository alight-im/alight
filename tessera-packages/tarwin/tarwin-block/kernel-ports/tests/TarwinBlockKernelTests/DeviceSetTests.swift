import Synchronization
import TarwinBlock
import TarwinBlockKernel
import TarwinBlockDriver
import TarwinBlockQos
import TarwinBlockWire
import TarwinDevice
import TarwinIoCompletion
import TarwinIPC
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private struct DeviceSetPorts: IoPorts, ~Copyable {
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

private struct DeviceSetThreading: BlockQosThreading {
  var effective: UInt8?
  var ceiling: UInt8

  mutating func threadReport() -> BlockQosThreadReport? {
    guard let effective else { return nil }
    return BlockQosThreadReport(effectiveClass: effective, ioCeiling: ceiling)
  }
}

/// Ring, scheduler-slab and pair storage of one one-lane test device. The
/// device set never owns these resources; the fixture keeps them pinned until
/// after the set has been consumed.
private final class DeviceResource {
  let memory: UnsafeMutableRawBufferPointer
  let mapping: IoRingMapping
  let slots: UnsafeMutableBufferPointer<BlockSlot>
  let pairs: UnsafeMutableBufferPointer<BlockKernelRingPair>
  let driverPairs: UnsafeMutableBufferPointer<BlockDriverRingPair>

  init(epoch: UInt64 = 1) {
    memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 4096)
    mapping = IoRingMapping(initializing: memory, count: 64, stride: 64)!
    slots = UnsafeMutableBufferPointer<BlockSlot>.allocate(capacity: 8)
    for index in slots.indices { slots.initializeElement(at: index, to: BlockSlot()) }
    pairs = UnsafeMutableBufferPointer<BlockKernelRingPair>.allocate(capacity: 1)
    precondition(BlockKernelRingSet.initializePair(at: 0, into: pairs, queue: 0, mapping: mapping))
    driverPairs = UnsafeMutableBufferPointer<BlockDriverRingPair>.allocate(capacity: 1)
    precondition(
      BlockDriverRingSet.initializePair(
        at: 0, into: driverPairs, queue: 0, epoch: epoch, mapping: mapping))
  }

  deinit {
    driverPairs.deinitialize()
    driverPairs.deallocate()
    pairs.deinitialize()
    pairs.deallocate()
    slots.deinitialize()
    slots.deallocate()
    memory.deallocate()
  }

  func requestConsumer() -> RingEndpoint {
    mapping.endpoint(completion: false, producer: false)!
  }

  func completionProducer() -> RingEndpoint {
    mapping.endpoint(completion: true, producer: true)!
  }

  func corruptRequestProducer() {
    let words = memory.baseAddress!.assumingMemoryBound(to: Atomic<UInt32>.self)
    words[Int(RingFormat.requestProducer / 4)].store(65, ordering: .releasing)
  }
}

private func destroyDeviceSet(_ set: consuming BlockKernelDeviceSet) {}

final class BlockKernelDeviceSetTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func registration() -> BlockDeviceRegistration {
    BlockDeviceRegistration(
      limits: BlockLimits(
        capacity: 8192, blockBytes: 512, maxVectors: 4, flush: true, fua: false,
        discard: false, zero: false, readOnly: false)!,
      queueCount: 1, queueDepth: 2)!
  }

  private func command(_ lba: UInt64, qos: IoQos = .interactive) -> BlockCommand {
    BlockCommand(op: .write, lba: lba, blocks: 1, qos: qos, queue: 0)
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

  private func setStorage(
    _ count: Int
  ) -> (
    UnsafeMutableBufferPointer<BlockKernelDeviceSetSlot>,
    UnsafeMutableBufferPointer<Int32>,
    UnsafeMutableBufferPointer<BlockKernelPortDevice>
  ) {
    let slots = UnsafeMutableBufferPointer<BlockKernelDeviceSetSlot>.allocate(capacity: count)
    slots.initialize(repeating: BlockKernelDeviceSetSlot())
    let buckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: count)
    buckets.initialize(repeating: -1)
    let devices = UnsafeMutableBufferPointer<BlockKernelPortDevice>.allocate(capacity: count)
    return (slots, buckets, devices)
  }

  private func releaseControl(
    _ slots: UnsafeMutableBufferPointer<BlockDeviceControlSlot>,
    _ buckets: UnsafeMutableBufferPointer<Int32>
  ) {
    slots.deinitialize()
    slots.deallocate()
    buckets.deinitialize()
    buckets.deallocate()
  }

  private func releaseSetStorage(
    _ slots: UnsafeMutableBufferPointer<BlockKernelDeviceSetSlot>,
    _ buckets: UnsafeMutableBufferPointer<Int32>,
    _ devices: UnsafeMutableBufferPointer<BlockKernelPortDevice>
  ) {
    slots.deinitialize()
    slots.deallocate()
    buckets.deinitialize()
    buckets.deallocate()
    devices.deallocate()
  }

  private func portSlots(_ count: Int) -> UnsafeMutableBufferPointer<PortSlot> {
    let slots = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: count)
    slots.initialize(repeating: PortSlot())
    return slots
  }

  private func cancellationQueue(
    _ count: Int
  ) -> (UnsafeMutablePointer<BlockKernelCancellationQueue>, UnsafeMutableBufferPointer<BlockKernelCancellationSlot>) {
    let slots = UnsafeMutableBufferPointer<BlockKernelCancellationSlot>.allocate(capacity: count)
    let queue = UnsafeMutablePointer<BlockKernelCancellationQueue>.allocate(capacity: 1)
    queue.initialize(to: BlockKernelCancellationQueue(slots: slots)!)
    return (queue, slots)
  }

  private func releaseCancellationQueue(
    _ queue: UnsafeMutablePointer<BlockKernelCancellationQueue>,
    _ slots: UnsafeMutableBufferPointer<BlockKernelCancellationSlot>
  ) {
    queue.deinitialize(count: 1)
    queue.deallocate()
    slots.deinitialize()
    slots.deallocate()
  }

  @discardableResult
  private func attach(
    _ device: UInt64, _ driver: UInt64,
    control: inout BlockDeviceControl, set: inout BlockKernelDeviceSet
  ) -> (BlockKernelDeviceHandle, DeviceResource) {
    let resource = DeviceResource()
    XCTAssertNil(control.register(device: device, driver: driver, registration: registration()))
    let result = set.attach(
      device: device, control: control, slots: resource.slots, pairs: resource.pairs)
    guard case .attached(let handle) = result else {
      fatalError("device attachment failed: \(result)")
    }
    return (handle, resource)
  }

  func testGenerationCheckedSubmissionCompletionAndReleaseUseExactAttachment() {
    let resource = DeviceResource()
    let (controlSlots, controlBuckets) = controlStorage(4)
    let (setSlots, setBuckets, deviceStorage) = setStorage(2)
    let completionSlots = portSlots(4)
    defer {
      releaseControl(controlSlots, controlBuckets)
      releaseSetStorage(setSlots, setBuckets, deviceStorage)
      completionSlots.deinitialize()
      completionSlots.deallocate()
    }
    var control = BlockDeviceControl(slots: controlSlots, buckets: controlBuckets)!
    var set = BlockKernelDeviceSet(slots: setSlots, buckets: setBuckets, devices: deviceStorage)!

    XCTAssertEqual(
      set.attach(device: 9, control: control, slots: resource.slots, pairs: resource.pairs),
      .rejected(.missingDevice))
    XCTAssertNil(control.register(device: 9, driver: 101, registration: registration()))
    let attached = set.attach(
      device: 9, control: control, slots: resource.slots, pairs: resource.pairs)
    guard case .attached(let handle) = attached else {
      XCTFail("registered device did not attach")
      return
    }
    XCTAssertEqual(set.count, 1)
    XCTAssertEqual(set.servingCount, 1)
    XCTAssertEqual(
      set.attach(device: 9, control: control, slots: resource.slots, pairs: resource.pairs),
      .rejected(.duplicateDevice))

    var ports = DeviceSetPorts(storage: completionSlots)
    var threading = DeviceSetThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.utility)
    let submitted = set.submitStamped(
      handle: handle, command(3), requested: .deadline,
      object: 9, key: 11, port: 7, ports: &ports, threading: &threading)
    guard case .submitted(let id) = submitted else {
      XCTFail("generation-checked submission failed: \(submitted)")
      return
    }
    XCTAssertEqual(set.handle(of: 9), handle)
    XCTAssertNil(set.handle(of: 10))
    XCTAssertEqual(
      set.submitStamped(
        handle: BlockKernelDeviceHandle(device: 9, incarnation: handle.incarnation + 1),
        command(4), requested: nil, object: 9, key: 12, port: 7,
        ports: &ports, threading: &threading),
      .missingAttachment)

    let published = set.drainRequests(
      handle: handle, laneBudget: 1, perLaneBudget: 1, operationBudget: 1
    ) { _, _ in BlockPayload(list: 0x4000, vectors: 1) }
    XCTAssertEqual(published?.count, 1)
    var consumer = resource.requestConsumer()
    var record = RingRecord()
    XCTAssertEqual(consumer.pop(into: &record), .transferred(notifyPeer: false))
    let request = BlockRequest(record: record, epoch: 1, queue: 0)
    XCTAssertEqual(request?.id, id)
    XCTAssertEqual(request?.qos, .utility)

    var completionProducer = resource.completionProducer()
    XCTAssertEqual(
      completionProducer.push(BlockCompletion(id: id, epoch: 1, queue: 0, status: .ok).record()),
      .transferred(notifyPeer: false))
    let completions = set.drainCompletions(
      handle: handle, laneBudget: 1, perLaneBudget: 1, operationBudget: 1)
    XCTAssertEqual(completions?.accepted, 1)
    XCTAssertNil(ports.storage.take(), "acceptance is not terminal port release")
    XCTAssertEqual(
      set.releaseTerminal(handle: handle, at: 20, ports: &ports, retireBuffers: { _ in true }),
      .released(id))
    XCTAssertEqual(ports.storage.take()?.key, 11)
    XCTAssertEqual(ports.retained, 0)
    destroyDeviceSet(set)
  }

  func testMultiDeviceFanoutAlternatesServingAttachmentsAndCarriesExactIdentity() {
    let (controlSlots, controlBuckets) = controlStorage(4)
    let (setSlots, setBuckets, deviceStorage) = setStorage(2)
    let completionSlots = portSlots(8)
    defer {
      releaseControl(controlSlots, controlBuckets)
      releaseSetStorage(setSlots, setBuckets, deviceStorage)
      completionSlots.deinitialize()
      completionSlots.deallocate()
    }
    var control = BlockDeviceControl(slots: controlSlots, buckets: controlBuckets)!
    var set = BlockKernelDeviceSet(slots: setSlots, buckets: setBuckets, devices: deviceStorage)!
    let first = attach(9, 101, control: &control, set: &set)
    let second = attach(10, 102, control: &control, set: &set)
    var ports = DeviceSetPorts(storage: completionSlots)
    var threading = DeviceSetThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.interactive)
    for (handle, lba) in [(first.0, UInt64(3)), (second.0, UInt64(4))] {
      guard case .submitted = set.submitStamped(
        handle: handle, command(lba), requested: nil,
        object: 9, key: lba, port: 7, ports: &ports, threading: &threading)
      else {
        XCTFail("fanout device submission failed")
        return
      }
    }

    var payloadAttachments: [BlockKernelDeviceHandle] = []
    let payload: (BlockKernelDeviceHandle, UInt64, UInt64) -> BlockPayload? = { attachment, _, _ in
      payloadAttachments.append(attachment)
      return BlockPayload(list: 0x4000, vectors: 1)
    }
    let one = set.drainRequests(
      deviceBudget: 1, perDeviceLaneBudget: 1, perLaneBudget: 1, operationBudget: 4,
      payload: payload)
    XCTAssertEqual(one.count, 1)
    XCTAssertEqual(one.devicesVisited, 1)
    XCTAssertEqual(one.queueLanesVisited, 1)
    XCTAssertEqual(one.stop, .deviceBudget)
    let two = set.drainRequests(
      deviceBudget: 1, perDeviceLaneBudget: 1, perLaneBudget: 1, operationBudget: 4,
      payload: payload)
    XCTAssertEqual(two.count, 1)
    XCTAssertEqual(two.stop, .deviceBudget)
    XCTAssertEqual(payloadAttachments, [first.0, second.0])

    var record = RingRecord()
    var firstConsumer = first.1.requestConsumer()
    var secondConsumer = second.1.requestConsumer()
    XCTAssertEqual(firstConsumer.pop(into: &record), .transferred(notifyPeer: false))
    let firstRequest = BlockRequest(record: record, epoch: 1, queue: 0)
    XCTAssertEqual(firstRequest?.lba, 3)
    XCTAssertEqual(secondConsumer.pop(into: &record), .transferred(notifyPeer: false))
    let secondRequest = BlockRequest(record: record, epoch: 1, queue: 0)
    XCTAssertEqual(secondRequest?.lba, 4)
    guard let firstID = firstRequest?.id, let secondID = secondRequest?.id else {
      XCTFail("published fanout requests did not decode")
      return
    }
    var firstCompletion = first.1.completionProducer()
    var secondCompletion = second.1.completionProducer()
    XCTAssertEqual(
      firstCompletion.push(BlockCompletion(id: firstID, epoch: 1, queue: 0, status: .ok).record()),
      .transferred(notifyPeer: false))
    XCTAssertEqual(
      secondCompletion.push(BlockCompletion(id: secondID, epoch: 1, queue: 0, status: .ok).record()),
      .transferred(notifyPeer: false))
    let firstCompletionDrain = set.drainCompletions(
      deviceBudget: 1, perDeviceLaneBudget: 1, perLaneBudget: 1, operationBudget: 2)
    XCTAssertEqual(firstCompletionDrain.accepted, 1)
    XCTAssertEqual(firstCompletionDrain.devicesVisited, 1)
    XCTAssertEqual(firstCompletionDrain.stop, .deviceBudget)
    let secondCompletionDrain = set.drainCompletions(
      deviceBudget: 1, perDeviceLaneBudget: 1, perLaneBudget: 1, operationBudget: 2)
    XCTAssertEqual(secondCompletionDrain.accepted, 1)
    XCTAssertEqual(secondCompletionDrain.devicesVisited, 1)
    XCTAssertEqual(secondCompletionDrain.stop, .deviceBudget)
    destroyDeviceSet(set)
  }

  /// Terminal release is independent fanout work, not a hidden scan performed
  /// by completion acceptance. A failed buffer retirement remains exact retry
  /// evidence on its own device but the terminal cursor still reaches the
  /// independent device; the blocked pin cannot starve unrelated media.
  func testTerminalFanoutMovesPastRetriesAndReleasesExactGenerations() {
    let (controlSlots, controlBuckets) = controlStorage(4)
    let (setSlots, setBuckets, deviceStorage) = setStorage(2)
    let completionSlots = portSlots(8)
    defer {
      releaseControl(controlSlots, controlBuckets)
      releaseSetStorage(setSlots, setBuckets, deviceStorage)
      completionSlots.deinitialize()
      completionSlots.deallocate()
    }
    var control = BlockDeviceControl(slots: controlSlots, buckets: controlBuckets)!
    var set = BlockKernelDeviceSet(slots: setSlots, buckets: setBuckets, devices: deviceStorage)!
    let first = attach(9, 101, control: &control, set: &set)
    let second = attach(10, 102, control: &control, set: &set)
    var ports = DeviceSetPorts(storage: completionSlots)
    var threading = DeviceSetThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.interactive)
    let firstSubmission = set.submitStamped(
      handle: first.0, command(3), requested: nil,
      object: 21, key: 31, port: 7, ports: &ports, threading: &threading)
    let secondSubmission = set.submitStamped(
      handle: second.0, command(4), requested: nil,
      object: 22, key: 32, port: 7, ports: &ports, threading: &threading)
    guard case .submitted(let firstID) = firstSubmission,
      case .submitted(let secondID) = secondSubmission
    else {
      XCTFail("terminal fanout submissions failed")
      return
    }
    let publication = set.drainRequests(
      deviceBudget: 2, perDeviceLaneBudget: 1, perLaneBudget: 1, operationBudget: 2
    ) { _, _, _ in BlockPayload(list: 0x4000, vectors: 1) }
    XCTAssertEqual(publication.count, 2)

    var record = RingRecord()
    var firstConsumer = first.1.requestConsumer()
    var secondConsumer = second.1.requestConsumer()
    XCTAssertEqual(firstConsumer.pop(into: &record), .transferred(notifyPeer: false))
    XCTAssertEqual(BlockRequest(record: record, epoch: 1, queue: 0)?.id, firstID)
    XCTAssertEqual(secondConsumer.pop(into: &record), .transferred(notifyPeer: false))
    XCTAssertEqual(BlockRequest(record: record, epoch: 1, queue: 0)?.id, secondID)
    var firstCompletion = first.1.completionProducer()
    var secondCompletion = second.1.completionProducer()
    XCTAssertEqual(
      firstCompletion.push(BlockCompletion(id: firstID, epoch: 1, queue: 0, status: .ok).record()),
      .transferred(notifyPeer: false))
    XCTAssertEqual(
      secondCompletion.push(BlockCompletion(id: secondID, epoch: 1, queue: 0, status: .ok).record()),
      .transferred(notifyPeer: false))
    let completions = set.drainCompletions(
      deviceBudget: 2, perDeviceLaneBudget: 1, perLaneBudget: 1, operationBudget: 2)
    XCTAssertEqual(completions.accepted, 2)
    XCTAssertEqual(set.terminalDeviceCount, 2)
    XCTAssertNil(ports.storage.take(), "completion acceptance must not release port credit")

    var attempts: [(BlockKernelDeviceHandle, UInt64)] = []
    var firstMayRetire = false
    let firstTurn = set.releaseTerminal(
      deviceBudget: 1, operationBudget: 1, at: 40, ports: &ports
    ) { attachment, id in
      attempts.append((attachment, id))
      if attachment == first.0 && !firstMayRetire {
        firstMayRetire = true
        return false
      }
      return true
    }
    XCTAssertEqual(firstTurn.attempts, 1)
    XCTAssertEqual(firstTurn.retries, 1)
    XCTAssertEqual(attempts.count, 1)
    XCTAssertEqual(attempts[0].0, first.0)
    XCTAssertEqual(attempts[0].1, firstID)
    XCTAssertEqual(set.terminalDeviceCount, 2)

    let secondTurn = set.releaseTerminal(
      deviceBudget: 1, operationBudget: 1, at: 41, ports: &ports
    ) { attachment, id in
      attempts.append((attachment, id))
      return true
    }
    XCTAssertEqual(secondTurn.released, 1)
    XCTAssertEqual(attempts.count, 2)
    XCTAssertEqual(attempts[1].0, second.0)
    XCTAssertEqual(attempts[1].1, secondID)
    XCTAssertEqual(set.terminalDeviceCount, 1)

    let thirdTurn = set.releaseTerminal(
      deviceBudget: 1, operationBudget: 1, at: 42, ports: &ports
    ) { attachment, id in
      attempts.append((attachment, id))
      return true
    }
    XCTAssertEqual(thirdTurn.released, 1)
    XCTAssertEqual(attempts.count, 3)
    XCTAssertEqual(attempts[2].0, first.0)
    XCTAssertEqual(attempts[2].1, firstID)
    XCTAssertEqual(set.terminalDeviceCount, 0)
    XCTAssertEqual(ports.retained, 0)
    destroyDeviceSet(set)
  }

  /// Removal must not strand terminal port credit merely because the device
  /// left the serving chain. The multi-device terminal chain remains the
  /// owner-visible path for release even when no worker retained a handle.
  func testTerminalFanoutReleasesRemovedDevicesThatLeftService() {
    let (controlSlots, controlBuckets) = controlStorage(4)
    let (setSlots, setBuckets, deviceStorage) = setStorage(2)
    let completionSlots = portSlots(4)
    defer {
      releaseControl(controlSlots, controlBuckets)
      releaseSetStorage(setSlots, setBuckets, deviceStorage)
      completionSlots.deinitialize()
      completionSlots.deallocate()
    }
    var control = BlockDeviceControl(slots: controlSlots, buckets: controlBuckets)!
    var set = BlockKernelDeviceSet(slots: setSlots, buckets: setBuckets, devices: deviceStorage)!
    let attached = attach(9, 101, control: &control, set: &set)
    var ports = DeviceSetPorts(storage: completionSlots)
    var threading = DeviceSetThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.interactive)
    let submitted = set.submitStamped(
      handle: attached.0, command(3), requested: nil,
      object: 9, key: 11, port: 7, ports: &ports, threading: &threading)
    guard case .submitted(let id) = submitted else {
      XCTFail("submission before removed-device terminal fanout failed")
      return
    }

    XCTAssertNil(set.remove(handle: attached.0, control: &control, drainOldBackend: { true }))
    XCTAssertEqual(set.servingCount, 0)
    XCTAssertEqual(set.terminalDeviceCount, 1)
    XCTAssertEqual(set.phase(of: attached.0), .removing)

    var released: [(BlockKernelDeviceHandle, UInt64)] = []
    let drain = set.releaseTerminal(
      deviceBudget: 1, operationBudget: 1, at: 30, ports: &ports
    ) { attachment, operation in
      released.append((attachment, operation))
      return true
    }
    XCTAssertEqual(drain.released, 1)
    XCTAssertEqual(released.count, 1)
    XCTAssertEqual(released[0].0, attached.0)
    XCTAssertEqual(released[0].1, id)
    XCTAssertEqual(set.terminalDeviceCount, 0)
    XCTAssertEqual(set.phase(of: attached.0), .drained)
    XCTAssertNil(set.detach(attached.0))
    destroyDeviceSet(set)
  }

  /// The multi-device fanout is not merely a hand-scripted ring mux: two
  /// production synchronous driver services consume the shared rings of their
  /// own devices while generation-checked kernel submission chooses the exact
  /// attachment. Serving one driver must neither consume nor reattribute the
  /// independent driver's media work or completions.
  func testProductionSyncDriversRemainIndependentAcrossDeviceFanout() {
    let (controlSlots, controlBuckets) = controlStorage(4)
    let (setSlots, setBuckets, deviceStorage) = setStorage(2)
    let completionSlots = portSlots(8)
    defer {
      releaseControl(controlSlots, controlBuckets)
      releaseSetStorage(setSlots, setBuckets, deviceStorage)
      completionSlots.deinitialize()
      completionSlots.deallocate()
    }
    var control = BlockDeviceControl(slots: controlSlots, buckets: controlBuckets)!
    var set = BlockKernelDeviceSet(slots: setSlots, buckets: setBuckets, devices: deviceStorage)!
    let first = attach(9, 101, control: &control, set: &set)
    let second = attach(10, 102, control: &control, set: &set)
    guard let firstFanout = BlockDriverRingSet(
      registration: registration(), epoch: 1, pairs: first.1.driverPairs),
      let secondFanout = BlockDriverRingSet(
        registration: registration(), epoch: 1, pairs: second.1.driverPairs)
    else {
      XCTFail("production one-lane driver fanouts rejected registered shapes")
      return
    }
    var firstDriver = BlockDriverSyncService(fanout: firstFanout)
    var secondDriver = BlockDriverSyncService(fanout: secondFanout)
    var ports = DeviceSetPorts(storage: completionSlots)
    var threading = DeviceSetThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.interactive)

    let firstSubmission = set.submitStamped(
      handle: first.0, command(30), requested: nil,
      object: 9, key: 31, port: 7, ports: &ports, threading: &threading)
    let secondSubmission = set.submitStamped(
      handle: second.0, command(40), requested: nil,
      object: 10, key: 32, port: 7, ports: &ports, threading: &threading)
    guard case .submitted(let firstID) = firstSubmission,
      case .submitted(let secondID) = secondSubmission
    else {
      XCTFail("production fanout submissions failed: \(firstSubmission), \(secondSubmission)")
      return
    }

    var payloadAttachments: [BlockKernelDeviceHandle] = []
    let payload: (BlockKernelDeviceHandle, UInt64, UInt64) -> BlockPayload? = { attachment, _, _ in
      payloadAttachments.append(attachment)
      return BlockPayload(list: attachment == first.0 ? 0x5000 : 0x5100, vectors: 1)
    }
    let firstPublication = set.drainRequests(
      deviceBudget: 1, perDeviceLaneBudget: 1, perLaneBudget: 1, operationBudget: 1,
      payload: payload)
    XCTAssertEqual(firstPublication.count, 1)
    XCTAssertEqual(payloadAttachments, [first.0])
    let firstService = firstDriver.drain(
      laneBudget: 1, perLaneBudget: 1, operationBudget: 1
    ) { request in
      XCTAssertEqual(request.id, firstID)
      XCTAssertEqual(request.lba, 30)
      XCTAssertEqual(request.payload.list, 0x5000)
      return .ok
    }
    XCTAssertEqual(firstService.served, 1)

    let secondPublication = set.drainRequests(
      deviceBudget: 1, perDeviceLaneBudget: 1, perLaneBudget: 1, operationBudget: 1,
      payload: payload)
    XCTAssertEqual(secondPublication.count, 1)
    XCTAssertEqual(payloadAttachments, [first.0, second.0])
    let secondService = secondDriver.drain(
      laneBudget: 1, perLaneBudget: 1, operationBudget: 1
    ) { request in
      XCTAssertEqual(request.id, secondID)
      XCTAssertEqual(request.lba, 40)
      XCTAssertEqual(request.payload.list, 0x5100)
      return .ok
    }
    XCTAssertEqual(secondService.served, 1)

    let completions = set.drainCompletions(
      deviceBudget: 2, perDeviceLaneBudget: 1, perLaneBudget: 1, operationBudget: 4)
    XCTAssertEqual(completions.count, 2)
    XCTAssertEqual(completions.accepted, 2)
    XCTAssertEqual(completions.rejected, 0)
    XCTAssertEqual(completions.devicesVisited, 2)
    XCTAssertEqual(
      set.releaseTerminal(handle: first.0, at: 50, ports: &ports, retireBuffers: { _ in true }),
      .released(firstID))
    XCTAssertEqual(
      set.releaseTerminal(handle: second.0, at: 51, ports: &ports, retireBuffers: { _ in true }),
      .released(secondID))
    XCTAssertEqual(ports.storage.take()?.key, 31)
    XCTAssertEqual(ports.storage.take()?.key, 32)
    XCTAssertEqual(ports.retained, 0)
    destroyDeviceSet(set)
  }

  func testEndpointFaultQuarantinesOnlyConvictedDeviceAndRestartRestoresThatGeneration() {
    let (controlSlots, controlBuckets) = controlStorage(4)
    let (setSlots, setBuckets, deviceStorage) = setStorage(2)
    let completionSlots = portSlots(8)
    defer {
      releaseControl(controlSlots, controlBuckets)
      releaseSetStorage(setSlots, setBuckets, deviceStorage)
      completionSlots.deinitialize()
      completionSlots.deallocate()
    }
    var control = BlockDeviceControl(slots: controlSlots, buckets: controlBuckets)!
    var set = BlockKernelDeviceSet(slots: setSlots, buckets: setBuckets, devices: deviceStorage)!
    let first = attach(9, 101, control: &control, set: &set)
    let second = attach(10, 102, control: &control, set: &set)
    var ports = DeviceSetPorts(storage: completionSlots)
    var threading = DeviceSetThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.interactive)
    var firstID: UInt64 = 0
    for (handle, lba) in [(first.0, UInt64(3)), (second.0, UInt64(4))] {
      let outcome = set.submitStamped(
        handle: handle, command(lba), requested: nil,
        object: 9, key: lba, port: 7, ports: &ports, threading: &threading)
      guard case .submitted(let id) = outcome else {
        XCTFail("submission before endpoint fault failed")
        return
      }
      if handle == first.0 { firstID = id }
    }
    let secondFirstSubmission = set.submitStamped(
      handle: first.0, command(5), requested: nil,
      object: 9, key: 13, port: 7, ports: &ports, threading: &threading)
    guard case .submitted = secondFirstSubmission else {
      XCTFail("second first-device submission failed")
      return
    }
    let initialPublication = set.drainRequests(
      handle: first.0, laneBudget: 1, perLaneBudget: 1, operationBudget: 1
    ) { _, _ in BlockPayload(list: 0x4000, vectors: 1) }
    XCTAssertEqual(initialPublication?.count, 1)
    first.1.corruptRequestProducer()

    var faults: [BlockKernelDeviceFault] = []
    let drain = set.drainRequests(
      deviceBudget: 2, perDeviceLaneBudget: 1, perLaneBudget: 1, operationBudget: 4,
      payload: { _, _, _ in BlockPayload(list: 0x4000, vectors: 1) },
      faults: { faults.append($0) })
    XCTAssertEqual(drain.endpointFaults, 1)
    XCTAssertEqual(drain.count, 1, "the independent device remained servable")
    XCTAssertEqual(faults.map(\.attachment), [first.0])
    XCTAssertEqual(set.phase(of: first.0), .faulty)
    XCTAssertEqual(set.phase(of: second.0), .serving)
    XCTAssertEqual(set.servingCount, 1)
    XCTAssertNil(
      set.drainRequests(handle: first.0, laneBudget: 1, perLaneBudget: 1, operationBudget: 1) {
        _, _ in nil
      })

    XCTAssertNil(control.replace(device: 9, driver: 103, registration: registration()))
    let replacement = DeviceResource()
    XCTAssertNil(
      set.restart(
        handle: first.0, control: control, replacementPairs: replacement.pairs,
        drainOldBackend: { true }))
    XCTAssertEqual(set.phase(of: first.0), .serving)
    XCTAssertEqual(set.driver(of: first.0), 103)
    XCTAssertEqual(set.servingCount, 2)

    let replayed = set.drainRequests(
      handle: first.0, laneBudget: 1, perLaneBudget: 1, operationBudget: 1
    ) { _, _ in BlockPayload(list: 0x4000, vectors: 1) }
    XCTAssertEqual(replayed?.count, 1)
    var replacementConsumer = replacement.requestConsumer()
    var record = RingRecord()
    XCTAssertEqual(replacementConsumer.pop(into: &record), .transferred(notifyPeer: false))
    let request = BlockRequest(record: record, epoch: 2, queue: 0)
    XCTAssertEqual(request?.id, firstID)
    XCTAssertEqual(request?.lba, 3)
    destroyDeviceSet(set)
  }

  func testRemovalCannotDetachUntilTerminalPortAndPinStateIsReleased() {
    let (controlSlots, controlBuckets) = controlStorage(4)
    let (setSlots, setBuckets, deviceStorage) = setStorage(2)
    let completionSlots = portSlots(4)
    defer {
      releaseControl(controlSlots, controlBuckets)
      releaseSetStorage(setSlots, setBuckets, deviceStorage)
      completionSlots.deinitialize()
      completionSlots.deallocate()
    }
    var control = BlockDeviceControl(slots: controlSlots, buckets: controlBuckets)!
    var set = BlockKernelDeviceSet(slots: setSlots, buckets: setBuckets, devices: deviceStorage)!
    let attached = attach(9, 101, control: &control, set: &set)
    let handle = attached.0
    var ports = DeviceSetPorts(storage: completionSlots)
    var threading = DeviceSetThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.interactive)
    let submitted = set.submitStamped(
      handle: handle, command(3), requested: nil,
      object: 9, key: 11, port: 7, ports: &ports, threading: &threading)
    guard case .submitted(let id) = submitted else {
      XCTFail("submission before removal failed")
      return
    }

    XCTAssertNil(set.remove(handle: handle, control: &control, drainOldBackend: { true }))
    XCTAssertNil(control.registration(for: 9))
    XCTAssertEqual(set.phase(of: handle), .removing)
    XCTAssertEqual(set.servingCount, 0)
    XCTAssertEqual(set.detach(handle), .unresolvedOperations)
    XCTAssertEqual(
      set.releaseTerminal(handle: handle, at: 30, ports: &ports, retireBuffers: { _ in true }),
      .released(id))
    XCTAssertEqual(set.phase(of: handle), .drained)
    XCTAssertNil(set.detach(handle))
    XCTAssertFalse(set.contains(handle))
    XCTAssertEqual(
      set.submitStamped(
        handle: handle, command(4), requested: nil, object: 9, key: 12,
        port: 7, ports: &ports, threading: &threading),
      .missingAttachment)

    XCTAssertNil(control.register(device: 9, driver: 104, registration: registration()))
    let replacement = DeviceResource()
    let reattached = set.attach(
      device: 9, control: control, slots: replacement.slots, pairs: replacement.pairs)
    guard case .attached(let newHandle) = reattached else {
      XCTFail("detached device did not accept a new incarnation")
      return
    }
    XCTAssertEqual(newHandle.device, handle.device)
    XCTAssertNotEqual(newHandle.incarnation, handle.incarnation)
    XCTAssertEqual(set.handle(of: 9), newHandle)
    destroyDeviceSet(set)
  }

  func testCancellationSettlementSpendsTheMultiDeviceOperationBudget() {
    let (controlSlots, controlBuckets) = controlStorage(4)
    let (setSlots, setBuckets, deviceStorage) = setStorage(2)
    let completionSlots = portSlots(4)
    let (smallQueue, smallSlots) = cancellationQueue(1)
    let (cancelQueue, cancelSlots) = cancellationQueue(8)
    let routeSlots = UnsafeMutableBufferPointer<BlockKernelCancellationRouteSlot>.allocate(capacity: 1)
    let routeBuckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 1)
    let router = UnsafeMutablePointer<BlockKernelCancellationRouter>.allocate(capacity: 1)
    defer {
      releaseControl(controlSlots, controlBuckets)
      releaseSetStorage(setSlots, setBuckets, deviceStorage)
      completionSlots.deinitialize()
      completionSlots.deallocate()
      releaseCancellationQueue(smallQueue, smallSlots)
      releaseCancellationQueue(cancelQueue, cancelSlots)
      router.deinitialize(count: 1)
      router.deallocate()
      routeSlots.deinitialize()
      routeSlots.deallocate()
      routeBuckets.deinitialize()
      routeBuckets.deallocate()
    }
    router.initialize(to: BlockKernelCancellationRouter(slots: routeSlots, buckets: routeBuckets)!)
    var control = BlockDeviceControl(slots: controlSlots, buckets: controlBuckets)!
    var set = BlockKernelDeviceSet(slots: setSlots, buckets: setBuckets, devices: deviceStorage)!
    let resource = DeviceResource()
    XCTAssertNil(control.register(device: 9, driver: 101, registration: registration()))
    XCTAssertEqual(
      set.attach(
        device: 9, control: control, slots: resource.slots, pairs: resource.pairs,
        cancellations: UnsafePointer(smallQueue)),
      .rejected(.undersizedCancellationQueue))
    let attached = set.attach(
      device: 9, control: control, slots: resource.slots, pairs: resource.pairs,
      cancellations: UnsafePointer(cancelQueue))
    guard case .attached(let handle) = attached, let cancellation = set.cancellationHandle(of: handle)
    else {
      XCTFail("cancellation-carrying attachment failed")
      return
    }
    XCTAssertTrue(router.pointee.register(source: 9, queue: cancellation))

    var ports = DeviceSetPorts(storage: completionSlots)
    var threading = DeviceSetThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.interactive)
    let cancelledOwner = OperationHandle(process: 44, name: 1)!
    let survivingOwner = OperationHandle(process: 45, name: 1)!
    let cancelled = set.submitStamped(
      handle: handle, command(3), requested: nil, object: 9, key: 11,
      owner: cancelledOwner, port: 7, ports: &ports, threading: &threading)
    let surviving = set.submitStamped(
      handle: handle, command(4), requested: nil, object: 9, key: 12,
      owner: survivingOwner, port: 7, ports: &ports, threading: &threading)
    guard case .submitted(let cancelledID) = cancelled,
      case .submitted(let survivingID) = surviving
    else {
      XCTFail("cancellation test submissions failed")
      return
    }
    XCTAssertEqual(
      ports.storage.cancel(owner: cancelledOwner) { operation in
        XCTAssertTrue(
          router.pointee.cancelOperation(port: 7, source: operation.source, operation: operation))
      }, 1)
    XCTAssertEqual(cancellation.pendingCount, 1)

    let cancellationTurn = set.drainRequests(
      deviceBudget: 1, perDeviceLaneBudget: 1, perLaneBudget: 1, operationBudget: 1,
      payload: { _, _, _ in BlockPayload(list: 0x4000, vectors: 1) })
    XCTAssertEqual(cancellationTurn.cancellations, 1)
    XCTAssertEqual(cancellationTurn.cancellationMatches, 1)
    XCTAssertEqual(cancellationTurn.count, 0)
    XCTAssertEqual(cancellationTurn.stop, .operationBudget)
    XCTAssertEqual(set.terminalDeviceCount, 1)
    let publicationTurn = set.drainRequests(
      deviceBudget: 1, perDeviceLaneBudget: 1, perLaneBudget: 1, operationBudget: 1,
      payload: { _, _, _ in BlockPayload(list: 0x4000, vectors: 1) })
    XCTAssertEqual(publicationTurn.count, 1)
    var consumer = resource.requestConsumer()
    var record = RingRecord()
    XCTAssertEqual(consumer.pop(into: &record), .transferred(notifyPeer: false))
    XCTAssertEqual(BlockRequest(record: record, epoch: 1, queue: 0)?.id, survivingID)
    var terminalOperations: [UInt64] = []
    let terminalTurn = set.releaseTerminal(
      deviceBudget: 1, operationBudget: 1, at: 30, ports: &ports
    ) { _, operation in
      terminalOperations.append(operation)
      return true
    }
    XCTAssertEqual(terminalTurn.released, 1)
    XCTAssertEqual(terminalOperations, [cancelledID])
    XCTAssertEqual(set.terminalDeviceCount, 0)
    destroyDeviceSet(set)
  }

  private func handleOperationCosts(
    devices deviceCount: Int, iterations: Int
  ) -> (lookup: UInt64, publish: UInt64, terminal: UInt64) {
    var slotStorage = (0..<deviceCount).map { _ in BlockKernelDeviceSetSlot() }
    var bucketStorage = [Int32](repeating: -1, count: deviceCount)
    var controlSlots = (0..<deviceCount).map { _ in BlockDeviceControlSlot() }
    var controlBuckets = [Int32](repeating: -1, count: deviceCount)
    return slotStorage.withUnsafeMutableBufferPointer { slots in
      bucketStorage.withUnsafeMutableBufferPointer { buckets in
        controlSlots.withUnsafeMutableBufferPointer { cslots in
          controlBuckets.withUnsafeMutableBufferPointer { cbuckets in
            let deviceStorage = UnsafeMutableBufferPointer<BlockKernelPortDevice>.allocate(
              capacity: deviceCount)
            defer { deviceStorage.deallocate() }
            var control = BlockDeviceControl(slots: cslots, buckets: cbuckets)!
            var set = BlockKernelDeviceSet(slots: slots, buckets: buckets, devices: deviceStorage)!
            var resources: [DeviceResource] = []
            var handles: [BlockKernelDeviceHandle] = []
            let shape = registration()
            for index in 0..<deviceCount {
              let resource = DeviceResource()
              let device = UInt64(index + 1) * 65_537
              XCTAssertNil(control.register(
                device: device, driver: UInt64(index + 1) * 131_071, registration: shape))
              let result = set.attach(
                device: device, control: control, slots: resource.slots, pairs: resource.pairs)
              guard case .attached(let handle) = result else {
                XCTFail("scale attachment failed")
                destroyDeviceSet(set)
                return (UInt64.max, UInt64.max, UInt64.max)
              }
              resources.append(resource)
              handles.append(handle)
            }
            let completionSlots = portSlots(4)
            defer {
              completionSlots.deinitialize()
              completionSlots.deallocate()
            }
            var ports = DeviceSetPorts(storage: completionSlots)
            var threading = DeviceSetThreading(
              effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.interactive)
            let submitted = set.submitStamped(
              handle: handles[0], command(3), requested: nil,
              object: 9, key: 11, port: 7, ports: &ports, threading: &threading)
            guard case .submitted = submitted else {
              XCTFail("scale terminal submission failed")
              destroyDeviceSet(set)
              return (UInt64.max, UInt64.max, UInt64.max)
            }
            XCTAssertNil(set.remove(handle: handles[0], control: &control, drainOldBackend: { true }))
            guard set.terminalDeviceCount == 1 else {
              XCTFail("scale removal did not create exactly one terminal chain entry")
              destroyDeviceSet(set)
              return (UInt64.max, UInt64.max, UInt64.max)
            }

            var failures = 0
            var lookupBest = UInt64.max
            for _ in 0..<5 {
              let start = Self.nanoseconds()
              for round in 0..<iterations {
                if !set.contains(handles[round % deviceCount]) { failures += 1 }
              }
              lookupBest = min(lookupBest, Self.nanoseconds() - start)
            }
            var publishBest = UInt64.max
            for _ in 0..<5 {
              let start = Self.nanoseconds()
              for _ in 0..<iterations {
                let drain = set.drainRequests(
                  deviceBudget: 1, perDeviceLaneBudget: 1, perLaneBudget: 1,
                  operationBudget: 1,
                  payload: { _, _, _ in BlockPayload() })
                if drain.devicesVisited != 1 { failures += 1 }
              }
              publishBest = min(publishBest, Self.nanoseconds() - start)
            }
            var terminalBest = UInt64.max
            for _ in 0..<5 {
              let start = Self.nanoseconds()
              for round in 0..<iterations {
                let drain = set.releaseTerminal(
                  deviceBudget: 1, operationBudget: 1, at: UInt64(round), ports: &ports
                ) { _, _ in false }
                if drain.attempts != 1 || drain.retries != 1 || drain.devicesVisited != 1 {
                  failures += 1
                }
              }
              terminalBest = min(terminalBest, Self.nanoseconds() - start)
            }
            XCTAssertEqual(failures, 0)
            destroyDeviceSet(set)
            return (lookupBest, publishBest, terminalBest)
          }
        }
      }
    }
  }

  func testExactAttachmentOperationsDoNotScanTheDeviceSet() {
    let iterations = 5_000
    let small = handleOperationCosts(devices: 64, iterations: iterations)
    let large = handleOperationCosts(devices: 512, iterations: iterations)
    print(
      "block device attachment lookup: \(small.lookup / UInt64(iterations)) ns with 64 devices, "
        + "\(large.lookup / UInt64(iterations)) ns with 512; "
        + "one-device fanout turn: \(small.publish / UInt64(iterations)) ns with 64 devices, "
        + "\(large.publish / UInt64(iterations)) ns with 512; "
        + "one-device terminal retry: \(small.terminal / UInt64(iterations)) ns with 64 devices, "
        + "\(large.terminal / UInt64(iterations)) ns with 512")
    XCTAssertLessThanOrEqual(large.lookup, small.lookup * 4)
    XCTAssertLessThanOrEqual(large.publish, small.publish * 4)
    XCTAssertLessThanOrEqual(large.terminal, small.terminal * 4)
  }
}
