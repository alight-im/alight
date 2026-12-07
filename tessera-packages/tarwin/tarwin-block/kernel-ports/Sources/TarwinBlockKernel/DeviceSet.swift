import TarwinBlock
import TarwinBlockQos
import TarwinBlockWire
import TarwinIoCompletion
import TarwinIPC

/// The exact generation of one block data-plane attachment. Device identity
/// alone is not enough once hot-plug removal and re-registration can reuse a
/// stable device name: the incarnation distinguishes the attachment that a
/// client or worker authenticated from a later attachment of the same device.
public struct BlockKernelDeviceHandle: Equatable, Sendable {
  public let device: UInt64
  public let incarnation: UInt64

  public init(device: UInt64, incarnation: UInt64) {
    self.device = device
    self.incarnation = incarnation
  }
}

/// Lifecycle of one attached data plane in the device set. `faulty` means
/// terminal shared-ring endpoint evidence has quarantined the attachment
/// from further data-ring drains until ordered replacement or removal.
/// `removing` means terminal removal reached the scheduler but operations
/// may still occupy terminal-release storage. `drained` means removal and
/// terminal release are both complete; only `detach` remains.
public enum BlockKernelDeviceAttachmentPhase: Equatable {
  case serving
  case faulty
  case removing
  case drained
}

/// Why a data-plane attachment could not be constructed in the device set.
public enum BlockKernelDeviceAttachmentRejection: Equatable {
  /// The device identity was zero.
  case zeroIdentity
  /// The device already has a live, removing or drained-but-undetached
  /// attachment. Reuse becomes possible only after exact teardown detachment.
  case duplicateDevice
  /// Fixed attachment storage was full.
  case capacity
  /// The control directory has no live registration for the device.
  case missingDevice
  /// The pinned ring-pair count is not the registered hardware-queue count.
  case invalidRingStorage
  /// The cancellation ingress queue is smaller than the pending-operation
  /// slab, so machine reports could become unbounded loss under legal churn.
  case undersizedCancellationQueue
  /// The remaining scheduler, registration or ring shape was refused by the
  /// production per-device constructor.
  case invalidAttachment
}

/// The outcome of attaching one registered block device to the data-plane set.
public enum BlockKernelDeviceAttachResult: Equatable {
  case attached(BlockKernelDeviceHandle)
  case rejected(BlockKernelDeviceAttachmentRejection)
}

/// The exact outcome of a mediated client submission through an attachment.
/// `missingAttachment` includes an incarnation left over from an old removal;
/// it is never folded into the threadless or queue-refusal cases.
public enum BlockKernelDeviceSubmission: Equatable {
  case missingAttachment
  case unauthenticated
  case refused
  case submitted(UInt64)
}

/// Why an attachment restart operation did not run or did not succeed.
public enum BlockKernelDeviceSetRestartRejection: Equatable {
  /// No attachment exactly matching device and incarnation exists.
  case missingAttachment
  /// Terminal removal has already begun or completed, so replacement is no
  /// longer a permissible ending of the drain.
  case notRestartable
  /// The production per-device restart operation rejected the transition.
  case attachment(BlockKernelDeviceRestartRejection)
}

/// Why an attachment removal operation did not succeed.
public enum BlockKernelDeviceSetRemovalRejection: Equatable {
  /// No attachment exactly matching device and incarnation exists.
  case missingAttachment
  /// The production per-device removal operation rejected the transition.
  case attachment(BlockKernelDeviceRemovalRejection)
}

/// Why a drained attachment could not be detached and its fixed slot reused.
public enum BlockKernelDeviceDetachRejection: Equatable {
  /// No attachment exactly matching device and incarnation exists.
  case missingAttachment
  /// The attachment has not completed terminal removal.
  case notRemoved
  /// Removal reached the scheduler, but terminal operations still hold pins
  /// or completion-port credit. `releaseTerminal` must drain them first.
  case unresolvedOperations
}

/// One block event together with the exact attachment generation that
/// produced it. A multi-device fanout must not make the composition guess
/// which device's scheduler accepted the request or completion.
public struct BlockKernelDeviceEvent: Equatable {
  public let attachment: BlockKernelDeviceHandle
  public let event: BlockEvent

  public init(attachment: BlockKernelDeviceHandle, event: BlockEvent) {
    self.attachment = attachment
    self.event = event
  }
}

/// Terminal endpoint evidence of one data-plane attachment. The attachment
/// is quarantined before the fanout continues serving independent devices.
public struct BlockKernelDeviceFault: Equatable {
  public let attachment: BlockKernelDeviceHandle
  public let lane: UInt32
  public let fault: BlockKernelFanoutEndpointFault

  public init(
    attachment: BlockKernelDeviceHandle, lane: UInt32,
    fault: BlockKernelFanoutEndpointFault
  ) {
    self.attachment = attachment
    self.lane = lane
    self.fault = fault
  }
}

/// Why a bounded multi-device fanout turn stopped. `turnComplete` means the
/// device bound allowed every serving attachment to be visited once; it does
/// not imply idle rings. `deviceBudget` means more serving attachments remain
/// for the persistent round-robin cursor. `operationBudget` means the total
/// operation budget, including cancellation settlement, was spent.
public enum BlockKernelDeviceFanoutStop: Equatable {
  case turnComplete, deviceBudget, operationBudget
}

/// The tally of one multi-device request-publication turn. `count` is the
/// number of operations published; `cancellations` and `cancellationMatches`
/// are included in the spent operation budget even though they are not wire
/// requests. `queueLanesVisited` is the sum of hardware-lane visits inside
/// the independent per-device fanouts, while `devicesVisited` is the cost of
/// this fanout's own round-robin level.
public struct BlockKernelDevicePublishDrain: Equatable {
  public let count: UInt32
  public let devicesVisited: UInt32
  public let queueLanesVisited: UInt32
  public let payloadRefusals: UInt32
  public let endpointFaults: UInt32
  public let cancellations: UInt32
  public let cancellationMatches: UInt32
  public let stop: BlockKernelDeviceFanoutStop

  public init(
    count: UInt32, devicesVisited: UInt32, queueLanesVisited: UInt32,
    payloadRefusals: UInt32, endpointFaults: UInt32, cancellations: UInt32,
    cancellationMatches: UInt32, stop: BlockKernelDeviceFanoutStop
  ) {
    self.count = count
    self.devicesVisited = devicesVisited
    self.queueLanesVisited = queueLanesVisited
    self.payloadRefusals = payloadRefusals
    self.endpointFaults = endpointFaults
    self.cancellations = cancellations
    self.cancellationMatches = cancellationMatches
    self.stop = stop
  }
}

/// The tally of one multi-device completion-consumption turn.
public struct BlockKernelDeviceCompletionDrain: Equatable {
  public let count: UInt32
  public let accepted: UInt32
  public let rejected: UInt32
  public let devicesVisited: UInt32
  public let queueLanesVisited: UInt32
  public let endpointFaults: UInt32
  public let stop: BlockKernelDeviceFanoutStop

  public init(
    count: UInt32, accepted: UInt32, rejected: UInt32, devicesVisited: UInt32,
    queueLanesVisited: UInt32, endpointFaults: UInt32,
    stop: BlockKernelDeviceFanoutStop
  ) {
    self.count = count
    self.accepted = accepted
    self.rejected = rejected
    self.devicesVisited = devicesVisited
    self.queueLanesVisited = queueLanesVisited
    self.endpointFaults = endpointFaults
    self.stop = stop
  }
}

/// The tally of one multi-device terminal-release turn. `attempts` is the
/// number of terminal operations whose buffer retirement and completion-port
/// release were tried; `empty` counts stale chain entries removed without an
/// operation attempt. A retry remains linked, but the round-robin cursor moves
/// past it so one wedged pin cannot tax or starve independent devices.
public struct BlockKernelDeviceTerminalDrain: Equatable {
  public let attempts: UInt32
  public let released: UInt32
  public let retries: UInt32
  public let empty: UInt32
  public let devicesVisited: UInt32
  public let stop: BlockKernelDeviceFanoutStop

  public init(
    attempts: UInt32, released: UInt32, retries: UInt32, empty: UInt32,
    devicesVisited: UInt32, stop: BlockKernelDeviceFanoutStop
  ) {
    self.attempts = attempts
    self.released = released
    self.retries = retries
    self.empty = empty
    self.devicesVisited = devicesVisited
    self.stop = stop
  }
}

/// One caller-pinned metadata slot of the kernel block-device set. Empty
/// slots have `device == 0` and use `next` as the free-chain link. Live slots
/// use `next`/`previous` as their device hash chain. `workNext` links only
/// attachments currently eligible for data-ring service, so round-robin
/// drains never scan empty capacity, faulty attachments or removed devices.
public struct BlockKernelDeviceSetSlot {
  var device: UInt64 = 0
  var incarnation: UInt64 = 0
  var driver: UInt64 = 0
  var phase: BlockKernelDeviceAttachmentPhase = .serving
  var next: Int32 = -1
  var previous: Int32 = -1
  var workNext: Int32 = -1
  var workPrevious: Int32 = -1
  var workLinked = false
  /// Attachments known to hold terminal operations form a second intrusive
  /// chain. It is independent of service eligibility: a device being removed
  /// leaves the data-ring chain while its terminal pins and port credit still
  /// need bounded release.
  var terminalNext: Int32 = -1
  var terminalPrevious: Int32 = -1
  var terminalLinked = false

  public init() {}
}

/// Fixed-capacity indexed composition of every live port-backed block device.
///
/// Section 20.1 makes registration per device, but a kernel does not service
/// one global block ring: every admitted device has its own scheduler and one
/// ring fanout. This value is the missing middle layer between the control
/// directory and those per-device objects. Attachment constructs the
/// production `BlockKernelPortDevice` only after control registration has
/// admitted the device, stores it in caller-pinned fixed storage and returns
/// a generation-checked handle. Lookup, submission, replacement, removal and
/// detachment validate both device identity and incarnation, so a worker left
/// over from an old hot-plug lifetime cannot mutate a reattached device.
///
/// Request and completion drains are persistent round-robin passes over only
/// serving attachments. Terminal endpoint corruption quarantines exactly that
/// device from further data-ring service: independent devices do not share
/// the convicted driver instance's memory, so their drains continue in the
/// same bounded turn. Restart can return a quarantined attachment to service
/// after control admission, unchanged shape validation, exact backend drain
/// and fresh rings. Removal is two-phase by necessity: the scheduler first
/// makes every operation terminal, then `releaseTerminal` drains pins and
/// port credit. `detach` refuses to reuse fixed attachment storage until the
/// scheduler itself reports no unresolved operation.
///
/// The value allocates nothing and scans neither empty slots nor operation
/// history in its service paths. Attachment and detachment are hash operations;
/// round-robin drains cost the serving devices they visit plus the bounded
/// per-device ring work they perform. Ring memory, scheduler slabs,
/// cancellation queues and pair storage remain caller-pinned device lifetime
/// resources. Serialize the set with the kernel storage owner's existing
/// device serialization.
@safe
public struct BlockKernelDeviceSet: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<BlockKernelDeviceSetSlot>
  private let buckets: UnsafeMutableBufferPointer<Int32>
  private let devices: UnsafeMutableBufferPointer<BlockKernelPortDevice>
  private var vacantHead: Int32 = -1
  private var workHead: Int32 = -1
  private var workTail: Int32 = -1
  private var terminalHead: Int32 = -1
  private var terminalTail: Int32 = -1
  private var requestCursor: Int32 = -1
  private var completionCursor: Int32 = -1
  private var terminalCursor: Int32 = -1
  private var nextIncarnation: UInt64 = 1
  /// Attached devices in every non-detached lifecycle phase.
  public private(set) var count = 0
  /// Attachments currently eligible for data-ring service.
  public private(set) var servingCount = 0
  /// Attachments currently known to hold terminal operations. This is device
  /// cardinality for fanout scheduling, not the number of operations; each
  /// device's scheduler remains the exact operation owner.
  public private(set) var terminalDeviceCount = 0
  /// Sticky boot-capacity evidence that fixed attachment storage overflowed.
  public private(set) var didOverflow = false

  /// Construct over initialized empty metadata slots, bucket storage at least
  /// as wide and parallel uninitialized attachment storage of the same count.
  /// Attachment elements become initialized one at a time by `attach` and are
  /// deinitialized by `detach` or by this value's destruction. All storage
  /// remains pinned and exclusive for the set's lifetime.
  public init?(
    slots: UnsafeMutableBufferPointer<BlockKernelDeviceSetSlot>,
    buckets: UnsafeMutableBufferPointer<Int32>,
    devices: UnsafeMutableBufferPointer<BlockKernelPortDevice>
  ) {
    guard !slots.isEmpty, slots.count == devices.count,
      buckets.count >= slots.count,
      slots.count <= Int(Int32.max), buckets.count <= Int(Int32.max)
    else { return nil }
    for index in slots.indices {
      if unsafe slots[index].device != 0 { return nil }
    }
    unsafe self.slots = slots
    unsafe self.buckets = buckets
    unsafe self.devices = devices
    for index in buckets.indices { unsafe buckets[index] = -1 }
    for index in slots.indices {
      unsafe slots[index].incarnation = 0
      unsafe slots[index].driver = 0
      unsafe slots[index].phase = .serving
      unsafe slots[index].previous = -1
      unsafe slots[index].workNext = -1
      unsafe slots[index].workPrevious = -1
      unsafe slots[index].workLinked = false
      unsafe slots[index].terminalNext = -1
      unsafe slots[index].terminalPrevious = -1
      unsafe slots[index].terminalLinked = false
      unsafe slots[index].next = index + 1 < slots.count ? Int32(index + 1) : -1
    }
    vacantHead = 0
  }

  deinit {
    // Composition teardown is not a record-service path. Every live element
    // must still be deinitialized exactly once even when it was quarantined
    // or removed and therefore no longer belongs to the service chain.
    let slotCount = unsafe slots.count
    for index in 0..<slotCount where unsafe slots[index].device != 0 {
      unsafe devices.baseAddress?.advanced(by: index).deinitialize(count: 1)
    }
  }

  private static func mixed(_ device: UInt64) -> UInt64 {
    var x = device &* 0x9e37_79b9_7f4a_7c15
    x ^= x >> 29
    x &*= 0xbf58_476d_1ce4_e5b9
    x ^= x >> 32
    return x
  }

  private func bucketIndex(of device: UInt64) -> Int {
    Int(Self.mixed(device) % UInt64(unsafe buckets.count))
  }

  private func slotIndex(of device: UInt64) -> Int? {
    var at = unsafe buckets[bucketIndex(of: device)]
    while at >= 0 {
      let index = Int(at)
      if unsafe slots[index].device == device { return index }
      at = unsafe slots[index].next
    }
    return nil
  }

  private func slotIndex(of handle: BlockKernelDeviceHandle) -> Int? {
    guard handle.device != 0, handle.incarnation != 0,
      let index = slotIndex(of: handle.device),
      unsafe slots[index].incarnation == handle.incarnation
    else { return nil }
    return index
  }

  private func handle(at index: Int) -> BlockKernelDeviceHandle {
    BlockKernelDeviceHandle(
      device: unsafe slots[index].device,
      incarnation: unsafe slots[index].incarnation)
  }

  private mutating func insertWork(_ index: Int) {
    guard unsafe !slots[index].workLinked else { return }
    unsafe slots[index].workPrevious = workTail
    unsafe slots[index].workNext = -1
    unsafe slots[index].workLinked = true
    if workTail >= 0 {
      unsafe slots[Int(workTail)].workNext = Int32(index)
    } else {
      workHead = Int32(index)
    }
    workTail = Int32(index)
    if requestCursor == -1 { requestCursor = Int32(index) }
    if completionCursor == -1 { completionCursor = Int32(index) }
    servingCount += 1
  }

  private mutating func removeWork(_ index: Int) {
    guard unsafe slots[index].workLinked else { return }
    let next = unsafe slots[index].workNext
    let previous = unsafe slots[index].workPrevious
    if previous >= 0 {
      unsafe slots[Int(previous)].workNext = next
    } else {
      workHead = next
    }
    if next >= 0 {
      unsafe slots[Int(next)].workPrevious = previous
    } else {
      workTail = previous
    }
    if requestCursor == Int32(index) {
      requestCursor = next >= 0 ? next : workHead
    }
    if completionCursor == Int32(index) {
      completionCursor = next >= 0 ? next : workHead
    }
    unsafe slots[index].workNext = -1
    unsafe slots[index].workPrevious = -1
    unsafe slots[index].workLinked = false
    servingCount -= 1
  }

  private mutating func insertTerminal(_ index: Int) {
    guard unsafe !slots[index].terminalLinked else { return }
    unsafe slots[index].terminalPrevious = terminalTail
    unsafe slots[index].terminalNext = -1
    unsafe slots[index].terminalLinked = true
    if terminalTail >= 0 {
      unsafe slots[Int(terminalTail)].terminalNext = Int32(index)
    } else {
      terminalHead = Int32(index)
    }
    terminalTail = Int32(index)
    if terminalCursor == -1 { terminalCursor = Int32(index) }
    terminalDeviceCount += 1
  }

  private mutating func removeTerminal(_ index: Int) {
    guard unsafe slots[index].terminalLinked else { return }
    let next = unsafe slots[index].terminalNext
    let previous = unsafe slots[index].terminalPrevious
    if previous >= 0 {
      unsafe slots[Int(previous)].terminalNext = next
    } else {
      terminalHead = next
    }
    if next >= 0 {
      unsafe slots[Int(next)].terminalPrevious = previous
    } else {
      terminalTail = previous
    }
    if terminalCursor == Int32(index) {
      terminalCursor = next >= 0 ? next : terminalHead
    }
    unsafe slots[index].terminalNext = -1
    unsafe slots[index].terminalPrevious = -1
    unsafe slots[index].terminalLinked = false
    terminalDeviceCount -= 1
  }

  /// Reclassify one attachment after an operation that can create or consume
  /// terminal state. `PortBlockQueue.hasTerminalOperations` is itself
  /// constant-time index evidence, so maintaining the chain here never scans
  /// pending slots or completion history.
  private mutating func noteTerminalState(_ index: Int) {
    if unsafe devices[index].hasTerminalOperations {
      insertTerminal(index)
    } else {
      removeTerminal(index)
    }
  }

  /// Attach the data plane of one device already admitted by the control
  /// directory. No record is published and no ring is drained here; this is
  /// the exact ownership transition that makes later submission and fanout
  /// service generation-checked. Capacity failure is sticky boot-contract
  /// evidence because attachment often happens in a resultless hot-plug path.
  @discardableResult
  public mutating func attach(
    device: UInt64, control: borrowing BlockDeviceControl,
    slots pendingSlots: UnsafeMutableBufferPointer<BlockSlot>,
    pairs: UnsafeMutableBufferPointer<BlockKernelRingPair>,
    cancellations: UnsafePointer<BlockKernelCancellationQueue>? = nil
  ) -> BlockKernelDeviceAttachResult {
    guard device != 0 else { return .rejected(.zeroIdentity) }
    guard slotIndex(of: device) == nil else { return .rejected(.duplicateDevice) }
    guard vacantHead >= 0 else {
      didOverflow = true
      return .rejected(.capacity)
    }
    guard let registration = control.registration(for: device) else {
      return .rejected(.missingDevice)
    }
    guard UInt64(registration.queueCount) == UInt64(pairs.count) else {
      return .rejected(.invalidRingStorage)
    }
    if let cancellations = unsafe cancellations,
      unsafe cancellations.pointee.capacity < pendingSlots.count
    { return .rejected(.undersizedCancellationQueue) }
    guard let attachment = unsafe BlockKernelPortDevice(
      device: device, control: control, slots: pendingSlots, pairs: pairs,
      cancellations: cancellations)
    else { return .rejected(.invalidAttachment) }

    let index = Int(vacantHead)
    vacantHead = unsafe slots[index].next
    unsafe devices.initializeElement(at: index, to: attachment)

    let incarnation = nextIncarnation
    nextIncarnation &+= 1
    if nextIncarnation == 0 { nextIncarnation = 1 }
    let bucket = bucketIndex(of: device)
    let oldHead = unsafe buckets[bucket]
    unsafe slots[index].device = device
    unsafe slots[index].incarnation = incarnation
    unsafe slots[index].driver = unsafe devices[index].driver
    unsafe slots[index].phase = .serving
    unsafe slots[index].next = oldHead
    unsafe slots[index].previous = -1
    if oldHead >= 0 { unsafe slots[Int(oldHead)].previous = Int32(index) }
    unsafe buckets[bucket] = Int32(index)
    insertWork(index)
    count += 1
    return .attached(handle(at: index))
  }

  /// Whether exactly this generation of device attachment exists.
  public func contains(_ handle: BlockKernelDeviceHandle) -> Bool {
    slotIndex(of: handle) != nil
  }

  /// The current generation attached under one stable device identity, if
  /// any. Control-plane events carry device identity rather than attachment
  /// generation; this hash lookup is how their composition obtains the exact
  /// generation token without scanning slots or trusting an identity alone.
  /// A stale copied handle remains invalid even when this lookup returns the
  /// newer incarnation.
  public func handle(of device: UInt64) -> BlockKernelDeviceHandle? {
    guard let index = slotIndex(of: device) else { return nil }
    return handle(at: index)
  }

  /// The lifecycle phase of exactly this attachment generation.
  public func phase(of handle: BlockKernelDeviceHandle) -> BlockKernelDeviceAttachmentPhase? {
    guard let index = slotIndex(of: handle) else { return nil }
    return unsafe slots[index].phase
  }

  /// The serving driver instance recorded for exactly this attachment.
  public func driver(of handle: BlockKernelDeviceHandle) -> UInt64? {
    guard let index = slotIndex(of: handle) else { return nil }
    return unsafe slots[index].driver
  }

  /// The scheduler epoch of exactly this attachment.
  public func epoch(of handle: BlockKernelDeviceHandle) -> UInt64? {
    guard let index = slotIndex(of: handle) else { return nil }
    return unsafe devices[index].epoch
  }

  /// The cancellation-routing handle of exactly this attachment, when its
  /// device was constructed with cancellation ingress.
  public func cancellationHandle(
    of handle: BlockKernelDeviceHandle
  ) -> BlockKernelCancellationHandle? {
    guard let index = slotIndex(of: handle) else { return nil }
    return unsafe devices[index].cancellationHandle
  }

  /// Submit mediated client work to exactly one attachment generation. The
  /// per-device object still performs QoS authentication, stamping, scheduler
  /// admission and completion-port reservation as one chain; this level only
  /// prevents a stale hot-plug generation or another device from receiving it.
  @discardableResult
  public mutating func submitStamped<
    T: BlockQosThreading & ~Copyable, P: IoPorts & ~Copyable
  >(
    handle: BlockKernelDeviceHandle, _ command: BlockCommand, requested: IoQos?,
    object: UInt64, key: UInt64, owner: OperationHandle? = nil, port: UInt64,
    ports: inout P, threading: inout T
  ) -> BlockKernelDeviceSubmission {
    guard let index = slotIndex(of: handle) else { return .missingAttachment }
    switch unsafe slots[index].phase {
    case .serving, .faulty:
      break
    case .removing, .drained:
      return .missingAttachment
    }
    guard let id = unsafe devices[index].submitStamped(
      command, requested: requested, object: object, key: key, owner: owner,
      port: port, ports: &ports, threading: &threading)
    else {
      noteTerminalState(index)
      return .unauthenticated
    }
    noteTerminalState(index)
    return id == 0 ? .refused : .submitted(id)
  }

  /// The wire-shaped form of generation-checked mediated submission, where
  /// the command's class byte is the client's requested lowering.
  @discardableResult
  public mutating func submitStamped<
    T: BlockQosThreading & ~Copyable, P: IoPorts & ~Copyable
  >(
    handle: BlockKernelDeviceHandle, _ command: BlockCommand,
    object: UInt64, key: UInt64, owner: OperationHandle? = nil, port: UInt64,
    ports: inout P, threading: inout T
  ) -> BlockKernelDeviceSubmission {
    submitStamped(
      handle: handle, command, requested: command.qos, object: object, key: key,
      owner: owner, port: port, ports: &ports, threading: &threading)
  }

  /// Settle cancellation ingress of exactly one attached generation. This is
  /// deliberately available while faulty or removing because stale machine
  /// reports remain fixed storage the device owner must drain, even though
  /// their operations can no longer be published.
  @discardableResult
  public mutating func settleCancellations(
    handle: BlockKernelDeviceHandle, budget: UInt32
  ) -> BlockKernelCancellationDrain? {
    guard let index = slotIndex(of: handle) else { return nil }
    let drain = unsafe devices[index].settleCancellations(budget: budget)
    noteTerminalState(index)
    return drain
  }

  /// Publish ready operations of exactly one serving attachment. Nil means
  /// the generation is absent or has been quarantined, removed or detached;
  /// those are lifecycle facts the caller can query through `phase(of:)`.
  /// Terminal endpoint evidence quarantines the attachment before returning.
  @discardableResult
  public mutating func drainRequests(
    handle: BlockKernelDeviceHandle,
    laneBudget: UInt32, perLaneBudget: UInt32, operationBudget: UInt32,
    payload: (UInt64, UInt64) -> BlockPayload?,
    events: (BlockEvent) -> Void = { _ in }
  ) -> BlockKernelFanoutPublishDrain? {
    guard let index = slotIndex(of: handle), unsafe slots[index].phase == .serving
    else { return nil }
    let drain = unsafe devices[index].drainRequests(
      laneBudget: laneBudget, perLaneBudget: perLaneBudget,
      operationBudget: operationBudget, payload: payload, events: events)
    noteTerminalState(index)
    if case .endpointFault = drain.stop { quarantine(index) }
    return drain
  }

  /// Consume completion records of exactly one serving attachment. Nil has
  /// the same lifecycle meaning as in `drainRequests(handle:)`.
  @discardableResult
  public mutating func drainCompletions(
    handle: BlockKernelDeviceHandle,
    laneBudget: UInt32, perLaneBudget: UInt32, operationBudget: UInt32,
    events: (BlockEvent) -> Void = { _ in }
  ) -> BlockKernelFanoutCompletionDrain? {
    guard let index = slotIndex(of: handle), unsafe slots[index].phase == .serving
    else { return nil }
    let drain = unsafe devices[index].drainCompletions(
      laneBudget: laneBudget, perLaneBudget: perLaneBudget,
      operationBudget: operationBudget, events: events)
    noteTerminalState(index)
    if case .endpointFault = drain.stop { quarantine(index) }
    return drain
  }

  /// Release one terminal operation of exactly one attachment generation.
  /// This remains available in `removing` and `drained` states because the
  /// completion-port and DMA lifetimes outlive data-ring service. Nil means
  /// no such generation is attached.
  @discardableResult
  public mutating func releaseTerminal<P: IoPorts & ~Copyable>(
    handle: BlockKernelDeviceHandle, at now: UInt64, ports: inout P,
    retireBuffers: (UInt64) -> Bool
  ) -> BlockTerminalRelease? {
    guard let index = slotIndex(of: handle) else { return nil }
    let release = unsafe devices[index].releaseTerminal(
      at: now, ports: &ports, retireBuffers: retireBuffers)
    noteTerminalState(index)
    if unsafe slots[index].phase == .removing,
      unsafe !devices[index].hasUnresolvedOperations
    {
      unsafe slots[index].phase = .drained
    }
    return release
  }

  /// Set polling mode on every serving attachment. This boot or power-policy
  /// transition is proportional to serving devices and their hardware lanes;
  /// per-record fanout drains remain independently bounded.
  public mutating func setBusy(_ value: Bool) {
    var at = workHead
    while at >= 0 {
      let index = Int(at)
      unsafe devices[index].setBusy(value)
      at = unsafe slots[index].workNext
    }
  }

  private mutating func quarantine(_ index: Int) {
    guard unsafe slots[index].phase == .serving else { return }
    unsafe slots[index].phase = .faulty
    removeWork(index)
  }

  /// Publish ready operations across serving devices in persistent round-robin
  /// order. `deviceBudget` bounds distinct devices visited; inside each device
  /// `perDeviceLaneBudget` bounds hardware lanes, `perLaneBudget` bounds one
  /// lane's publications and `operationBudget` bounds publication plus
  /// cancellation settlement across the whole turn. Payload resolution receives
  /// the exact attachment generation, operation id and scheduler epoch. Fault
  /// and notification closures likewise carry exact generation identity. A
  /// convicted device is quarantined and independent devices continue.
  @discardableResult
  public mutating func drainRequests(
    deviceBudget: UInt32, perDeviceLaneBudget: UInt32, perLaneBudget: UInt32,
    operationBudget: UInt32,
    payload: (BlockKernelDeviceHandle, UInt64, UInt64) -> BlockPayload?,
    events: (BlockKernelDeviceEvent) -> Void = { _ in },
    faults: (BlockKernelDeviceFault) -> Void = { _ in },
    notify: (BlockKernelDeviceHandle) -> Void = { _ in }
  ) -> BlockKernelDevicePublishDrain {
    var published: UInt32 = 0
    var devicesVisited: UInt32 = 0
    var queueLanesVisited: UInt32 = 0
    var payloadRefusals: UInt32 = 0
    var endpointFaults: UInt32 = 0
    var cancellations: UInt32 = 0
    var cancellationMatches: UInt32 = 0
    var at = requestCursor
    let servingAtTurnStart = servingCount

    while devicesVisited < deviceBudget, devicesVisited < servingAtTurnStart,
      published + cancellations < operationBudget, at >= 0
    {
      let index = Int(at)
      let handle = handle(at: index)
      let next = unsafe slots[index].workNext
      let headBeforeDevice = workHead
      let spent = published + cancellations
      let remaining = operationBudget - spent
      let drain = unsafe devices[index].drainRequests(
        laneBudget: perDeviceLaneBudget, perLaneBudget: perLaneBudget,
        operationBudget: remaining,
        payload: { id, epoch in payload(handle, id, epoch) },
        events: { event in events(BlockKernelDeviceEvent(attachment: handle, event: event)) })
      devicesVisited += 1
      published += drain.count
      queueLanesVisited += drain.lanesVisited
      payloadRefusals += drain.payloadRefusals
      cancellations += drain.cancellations
      cancellationMatches += drain.cancellationMatches
      noteTerminalState(index)
      if drain.notifyPeer { notify(handle) }

      if case .endpointFault(let lane, let fault) = drain.stop {
        endpointFaults += 1
        faults(BlockKernelDeviceFault(attachment: handle, lane: lane, fault: fault))
        quarantine(index)
        if next >= 0 {
          at = next
        } else {
          at = headBeforeDevice == Int32(index) ? -1 : headBeforeDevice
        }
      } else {
        at = next >= 0 ? next : workHead
      }
    }
    requestCursor = at

    let stop: BlockKernelDeviceFanoutStop
    if published + cancellations >= operationBudget {
      stop = .operationBudget
    } else if devicesVisited >= deviceBudget && deviceBudget < servingAtTurnStart {
      stop = .deviceBudget
    } else {
      stop = .turnComplete
    }
    return BlockKernelDevicePublishDrain(
      count: published, devicesVisited: devicesVisited,
      queueLanesVisited: queueLanesVisited, payloadRefusals: payloadRefusals,
      endpointFaults: endpointFaults, cancellations: cancellations,
      cancellationMatches: cancellationMatches, stop: stop)
  }

  /// Consume completion records across serving devices in persistent
  /// round-robin order, with the same nested device, hardware-lane, per-lane
  /// and total record budgets as request publication. Hostile records of one
  /// driver never retire another device's scheduler work; terminal endpoint
  /// corruption quarantines only the convicted attachment.
  @discardableResult
  public mutating func drainCompletions(
    deviceBudget: UInt32, perDeviceLaneBudget: UInt32, perLaneBudget: UInt32,
    operationBudget: UInt32,
    events: (BlockKernelDeviceEvent) -> Void = { _ in },
    faults: (BlockKernelDeviceFault) -> Void = { _ in },
    notify: (BlockKernelDeviceHandle) -> Void = { _ in }
  ) -> BlockKernelDeviceCompletionDrain {
    var consumed: UInt32 = 0
    var accepted: UInt32 = 0
    var rejected: UInt32 = 0
    var devicesVisited: UInt32 = 0
    var queueLanesVisited: UInt32 = 0
    var endpointFaults: UInt32 = 0
    var at = completionCursor
    let servingAtTurnStart = servingCount

    while devicesVisited < deviceBudget, devicesVisited < servingAtTurnStart,
      consumed < operationBudget, at >= 0
    {
      let index = Int(at)
      let handle = handle(at: index)
      let next = unsafe slots[index].workNext
      let headBeforeDevice = workHead
      let drain = unsafe devices[index].drainCompletions(
        laneBudget: perDeviceLaneBudget, perLaneBudget: perLaneBudget,
        operationBudget: operationBudget - consumed,
        events: { event in events(BlockKernelDeviceEvent(attachment: handle, event: event)) })
      devicesVisited += 1
      consumed += drain.count
      accepted += drain.accepted
      rejected += drain.rejected
      queueLanesVisited += drain.lanesVisited
      noteTerminalState(index)
      if drain.notifyPeer { notify(handle) }

      if case .endpointFault(let lane, let fault) = drain.stop {
        endpointFaults += 1
        faults(BlockKernelDeviceFault(attachment: handle, lane: lane, fault: fault))
        quarantine(index)
        if next >= 0 {
          at = next
        } else {
          at = headBeforeDevice == Int32(index) ? -1 : headBeforeDevice
        }
      } else {
        at = next >= 0 ? next : workHead
      }
    }
    completionCursor = at

    let stop: BlockKernelDeviceFanoutStop
    if consumed >= operationBudget {
      stop = .operationBudget
    } else if devicesVisited >= deviceBudget && deviceBudget < servingAtTurnStart {
      stop = .deviceBudget
    } else {
      stop = .turnComplete
    }
    return BlockKernelDeviceCompletionDrain(
      count: consumed, accepted: accepted, rejected: rejected,
      devicesVisited: devicesVisited, queueLanesVisited: queueLanesVisited,
      endpointFaults: endpointFaults, stop: stop)
  }

  /// Release terminal operations across devices in persistent round-robin
  /// order. This is the multi-device counterpart of the per-attachment drain:
  /// completion acceptance, cancellation and removal only make device work
  /// terminal, while buffer retirement and completion-port credit release
  /// remain separate operations that can sleep or fail independently. The
  /// terminal chain links exactly the attachments with such work, including
  /// attachments already removed from data-ring service, so this fanout never
  /// scans empty capacity or unrelated live devices to find release work.
  ///
  /// Each visited device is charged at most one operation attempt before the
  /// cursor moves on. A failed retirement is exact retry evidence and remains
  /// oldest inside that device, but does not monopolize the multi-device turn.
  /// The retirement closure receives the exact generation-checked attachment
  /// and operation ID. It is a buffer-ownership decision only: it must not
  /// re-enter this device set.
  @discardableResult
  public mutating func releaseTerminal<P: IoPorts & ~Copyable>(
    deviceBudget: UInt32, operationBudget: UInt32, at now: UInt64,
    ports: inout P,
    retireBuffers: (BlockKernelDeviceHandle, UInt64) -> Bool
  ) -> BlockKernelDeviceTerminalDrain {
    var attempts: UInt32 = 0
    var released: UInt32 = 0
    var retries: UInt32 = 0
    var empty: UInt32 = 0
    var devicesVisited: UInt32 = 0
    var at = terminalCursor
    let devicesAtTurnStart = UInt32(terminalDeviceCount)

    while devicesVisited < deviceBudget, devicesVisited < devicesAtTurnStart,
      attempts < operationBudget, at >= 0
    {
      let index = Int(at)
      let handle = handle(at: index)
      let next = unsafe slots[index].terminalNext
      let headBeforeDevice = terminalHead
      let release = unsafe devices[index].releaseTerminal(
        at: now, ports: &ports,
        retireBuffers: { id in retireBuffers(handle, id) })
      devicesVisited += 1
      switch release {
      case .released:
        attempts += 1
        released += 1
      case .retry:
        attempts += 1
        retries += 1
      case .empty:
        empty += 1
      }
      noteTerminalState(index)
      if unsafe slots[index].phase == .removing,
        unsafe !devices[index].hasUnresolvedOperations
      {
        unsafe slots[index].phase = .drained
      }

      if unsafe slots[index].terminalLinked {
        at = next >= 0 ? next : terminalHead
      } else if next >= 0 {
        at = next
      } else {
        at = headBeforeDevice == Int32(index) ? -1 : headBeforeDevice
      }
    }
    terminalCursor = at

    let stop: BlockKernelDeviceFanoutStop
    if attempts >= operationBudget {
      stop = .operationBudget
    } else if devicesVisited >= deviceBudget && deviceBudget < devicesAtTurnStart {
      stop = .deviceBudget
    } else {
      stop = .turnComplete
    }
    return BlockKernelDeviceTerminalDrain(
      attempts: attempts, released: released, retries: retries, empty: empty,
      devicesVisited: devicesVisited, stop: stop)
  }

  /// Replace the driver instance of exactly one serving or quarantined
  /// attachment generation. Success returns the attachment to serving data
  /// drains even when endpoint corruption had quarantined the old rings.
  /// Removal already begun is not a restartable state.
  @discardableResult
  public mutating func restart(
    handle: BlockKernelDeviceHandle, control: borrowing BlockDeviceControl,
    replacementPairs: UnsafeMutableBufferPointer<BlockKernelRingPair>,
    drainOldBackend: () -> Bool
  ) -> BlockKernelDeviceSetRestartRejection? {
    guard let index = slotIndex(of: handle) else { return .missingAttachment }
    switch unsafe slots[index].phase {
    case .serving, .faulty:
      break
    case .removing, .drained:
      return .notRestartable
    }
    if let rejection = unsafe devices[index].restart(
      control: control, replacementPairs: replacementPairs,
      drainOldBackend: drainOldBackend)
    { return .attachment(rejection) }
    unsafe slots[index].driver = unsafe devices[index].driver
    noteTerminalState(index)
    if unsafe slots[index].phase == .faulty {
      unsafe slots[index].phase = .serving
      insertWork(index)
    }
    return nil
  }

  /// Terminally remove exactly one attachment generation. A repeated call
  /// after successful removal is an idempotent level-state success: control
  /// identity has already been erased and the remaining work is terminal
  /// release followed by `detach`, not another scheduler transition.
  @discardableResult
  public mutating func remove(
    handle: BlockKernelDeviceHandle, control: inout BlockDeviceControl,
    drainOldBackend: () -> Bool
  ) -> BlockKernelDeviceSetRemovalRejection? {
    guard let index = slotIndex(of: handle) else { return .missingAttachment }
    switch unsafe slots[index].phase {
    case .removing, .drained:
      return nil
    case .serving, .faulty:
      break
    }
    if let rejection = unsafe devices[index].remove(
      control: &control, drainOldBackend: drainOldBackend)
    { return .attachment(rejection) }
    removeWork(index)
    noteTerminalState(index)
    unsafe slots[index].phase = unsafe devices[index].hasUnresolvedOperations ? .removing : .drained
    return nil
  }

  /// Detach exactly one fully drained removal generation. The attachment's
  /// move-only device object is deinitialized here, but ring mappings,
  /// scheduler slots, pair storage and cancellation ingress memory remain the
  /// caller's pinned resources to retire under their own ownership rules.
  /// Detachment is the only operation that makes the device identity and the
  /// fixed slot available to a later registration incarnation.
  @discardableResult
  public mutating func detach(
    _ handle: BlockKernelDeviceHandle
  ) -> BlockKernelDeviceDetachRejection? {
    guard let index = slotIndex(of: handle) else { return .missingAttachment }
    switch unsafe slots[index].phase {
    case .serving, .faulty:
      return .notRemoved
    case .removing:
      guard unsafe !devices[index].hasUnresolvedOperations else {
        return .unresolvedOperations
      }
      unsafe slots[index].phase = .drained
    case .drained:
      break
    }

    let device = unsafe slots[index].device
    let hashNext = unsafe slots[index].next
    let hashPrevious = unsafe slots[index].previous
    if hashPrevious >= 0 {
      unsafe slots[Int(hashPrevious)].next = hashNext
    } else {
      unsafe buckets[bucketIndex(of: device)] = hashNext
    }
    if hashNext >= 0 { unsafe slots[Int(hashNext)].previous = hashPrevious }
    removeWork(index)
    removeTerminal(index)

    unsafe devices.baseAddress?.advanced(by: index).deinitialize(count: 1)
    unsafe slots[index].device = 0
    unsafe slots[index].incarnation = 0
    unsafe slots[index].driver = 0
    unsafe slots[index].phase = .serving
    unsafe slots[index].previous = -1
    unsafe slots[index].next = vacantHead
    vacantHead = Int32(index)
    count -= 1
    return nil
  }
}
