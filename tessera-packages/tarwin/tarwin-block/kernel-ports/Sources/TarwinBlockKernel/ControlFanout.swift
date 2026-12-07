import TarwinBlock
import TarwinDevice
import TarwinIPC

/// Why a control connection could not be attached to the kernel control
/// fanout. These are exact identity, capacity and ring-shape facts; a
/// refused attachment initializes nothing and publishes nothing.
public enum BlockKernelControlAttachmentRejection: Equatable {
  /// Device or driver-instance identity was zero.
  case zeroIdentity
  /// This driver instance already has a control connection. Replacement of
  /// a device uses a different authenticated instance identity.
  case duplicateDriver
  /// Fixed connection storage was full.
  case capacity
  /// The control mapping could not construct a valid kernel consumer ring.
  case invalidMapping
}

/// Why a bounded control-connection fanout turn stopped. `turnComplete`
/// means the lane bound allowed every attached live connection to be visited
/// once; it does not mean every ring was idle. `laneBudget` means further
/// attached connections remain for later turns. `operationBudget` means the
/// total record budget was consumed. Endpoint corruption of one driver is
/// exact per-connection evidence, not a reason to stop interpreting the
/// independent control rings of other driver instances.
public enum BlockKernelControlFanoutStop: Equatable {
  case turnComplete, laneBudget, operationBudget
}

/// One control-session event together with the authenticated connection it
/// came from. `BlockControlSessionEvent` deliberately omits identity because
/// one bound session already knows it; a fanout event must carry it or the
/// composition would have to reassemble evidence by side channel.
public struct BlockKernelControlFanoutEvent: Equatable {
  public let device: UInt64
  public let driver: UInt64
  public let event: BlockControlSessionEvent

  public init(device: UInt64, driver: UInt64, event: BlockControlSessionEvent) {
    self.device = device
    self.driver = driver
    self.event = event
  }
}

/// Terminal endpoint evidence attributed to the exact control connection
/// that produced it. The fanout detaches that connection before the same
/// drain continues, so this fault is often the composition's last chance to
/// initiate driver-instance escalation or schedule the mapping's teardown.
/// It carries no control-record payload: cursor or endpoint-side corruption
/// means none of the connection's remaining shared memory can be interpreted
/// as evidence.
public struct BlockKernelControlFanoutFault: Equatable {
  public let device: UInt64
  public let driver: UInt64
  public let stop: BlockControlDrainStop

  public init(device: UInt64, driver: UInt64, stop: BlockControlDrainStop) {
    self.device = device
    self.driver = driver
    self.stop = stop
  }
}

/// The tally of one bounded fanout drain. `count` is every control record
/// consumed across visited connections and `lanesVisited` the exact fanout
/// cost. `endpointFaults` counts connections whose endpoint produced
/// terminal cursor or wrong-side evidence during this turn; each such
/// connection is detached before the turn continues, so its latched endpoint
/// cannot become a permanent round-robin tax or contaminate independent
/// driver connections. `registeredAdmissions`
/// counts connections observed to cross into the registered state, useful
/// when the composition must begin data-ring construction only after control
/// admission. `notifyPeer` is not aggregated as a Boolean because each lane
/// is a different driver: the drain's notification closure is invoked once
/// with the exact driver instance whose producer crossed idle.
public struct BlockKernelControlFanoutDrain: Equatable {
  public let count: UInt32
  public let lanesVisited: UInt32
  public let endpointFaults: UInt32
  public let registeredAdmissions: UInt32
  public let stop: BlockKernelControlFanoutStop

  public init(
    count: UInt32, lanesVisited: UInt32, endpointFaults: UInt32,
    registeredAdmissions: UInt32, stop: BlockKernelControlFanoutStop
  ) {
    self.count = count
    self.lanesVisited = lanesVisited
    self.endpointFaults = endpointFaults
    self.registeredAdmissions = registeredAdmissions
    self.stop = stop
  }
}

/// One caller-pinned metadata slot of the control fanout. The parallel
/// connection storage is initialized only while `driver` is nonzero. Empty
/// slots use `next` as their free-chain link; live slots use `next` and
/// `previous` as their driver hash chain and `workNext`/`workPrevious` as
/// the attachment-order live chain. Keeping the live chain separate means
/// fanout drains never scan empty capacity and lookup never scans unrelated
/// attachments.
public struct BlockKernelControlSlot {
  var driver: UInt64 = 0
  var device: UInt64 = 0
  var next: Int32 = -1
  var previous: Int32 = -1
  var workNext: Int32 = -1
  var workPrevious: Int32 = -1

  public init() {}
}

/// Fixed-capacity fanout of authenticated block control connections.
///
/// Section 20.1 registration arrives on one control ring per driver
/// instance. A kernel that serves hot-plug storage cannot either serialize
/// every driver through one endpoint or scan all boot-time capacity whenever
/// any driver reports health. This value is the fixed middle layer between
/// those mistakes: attachment is indexed by exact nonzero driver-instance
/// identity, every connection is a pinned `BlockKernelControlRing` bound to
/// its own validated mapping, and bounded drains visit only live
/// connections in persistent round-robin order.
///
/// The fanout does not authenticate Family connections, choose device
/// identity or decide initial versus replacement role. Those remain control
/// composition decisions made before `attach`. It also does not own ring
/// mappings or their memory. `detach` ends this object's use of one bound
/// endpoint after the driver instance has disconnected or been convicted;
/// the composition still owns the mapping teardown and any driver restart
/// escalation. Several simultaneous connections may name the same device
/// only in the replacement window; the control directory remains the exact
/// authority on which instance is serving.
///
/// Every lookup is a hash-bucket operation. A drain has explicit connection,
/// per-connection-record and total-record budgets, keeps a persistent lane
/// cursor, and continues past one connection's terminal endpoint evidence
/// because independent drivers do not share ring memory. The fanout
/// allocates nothing and stores no control-record history.
@safe
public struct BlockKernelControlFanout: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<BlockKernelControlSlot>
  private let buckets: UnsafeMutableBufferPointer<Int32>
  private let connections: UnsafeMutableBufferPointer<BlockKernelControlRing>
  private var vacantHead: Int32 = -1
  private var workHead: Int32 = -1
  private var workTail: Int32 = -1
  private var drainCursor: Int32 = -1
  /// Live authenticated control connections. Public because capacity shape
  /// is boot-contract evidence for the composing kernel.
  public private(set) var count = 0
  /// Connections whose registration has been admitted into the control
  /// directory. Maintained incrementally across drains rather than scanned.
  public private(set) var registeredCount: UInt32 = 0
  /// Sticky boot-capacity evidence that an attachment was once refused for
  /// lack of fixed connection storage.
  public private(set) var didOverflow = false

  /// Construct over initialized empty metadata slots, bucket storage at
  /// least as wide, and parallel uninitialized connection storage of the
  /// same count. The connection elements become initialized one at a time
  /// by `attach`; every initialized element is deinitialized by `detach` or
  /// by this value's destruction. All storage remains pinned and exclusive
  /// for the fanout's lifetime.
  public init?(
    slots: UnsafeMutableBufferPointer<BlockKernelControlSlot>,
    buckets: UnsafeMutableBufferPointer<Int32>,
    connections: UnsafeMutableBufferPointer<BlockKernelControlRing>
  ) {
    guard !slots.isEmpty, slots.count == connections.count,
      buckets.count >= slots.count,
      slots.count <= Int(Int32.max), buckets.count <= Int(Int32.max)
    else { return nil }
    for index in slots.indices {
      if unsafe slots[index].driver != 0 { return nil }
    }
    unsafe self.slots = slots
    unsafe self.buckets = buckets
    unsafe self.connections = connections
    for index in buckets.indices { unsafe buckets[index] = -1 }
    for index in slots.indices {
      unsafe slots[index].device = 0
      unsafe slots[index].previous = -1
      unsafe slots[index].workPrevious = -1
      unsafe slots[index].workNext = -1
      unsafe slots[index].next = index + 1 < slots.count ? Int32(index + 1) : -1
    }
    vacantHead = 0
  }

  deinit {
    var at = workHead
    while at >= 0 {
      let index = Int(at)
      let next = unsafe slots[index].workNext
      unsafe connections.baseAddress?.advanced(by: index).deinitialize(count: 1)
      at = next
    }
  }

  private static func mixed(_ driver: UInt64) -> UInt64 {
    var x = driver &* 0x9e37_79b9_7f4a_7c15
    x ^= x >> 29
    x &*= 0xbf58_476d_1ce4_e5b9
    x ^= x >> 32
    return x
  }

  private func bucketIndex(of driver: UInt64) -> Int {
    Int(Self.mixed(driver) % UInt64(unsafe buckets.count))
  }

  private func slot(of driver: UInt64) -> Int? {
    var at = unsafe buckets[bucketIndex(of: driver)]
    while at >= 0 {
      let index = Int(at)
      if unsafe slots[index].driver == driver { return index }
      at = unsafe slots[index].next
    }
    return nil
  }

  /// Whether this exact driver instance has an attached control connection.
  public func contains(driver: UInt64) -> Bool {
    driver != 0 && slot(of: driver) != nil
  }

  /// The authenticated device identity of one attached driver instance.
  public func device(forDriver driver: UInt64) -> UInt64? {
    guard driver != 0, let index = slot(of: driver) else { return nil }
    return unsafe slots[index].device
  }

  /// Whether one attached driver instance has admitted its registration.
  /// Absence and non-admission are both false; use `contains` where the
  /// distinction matters.
  public func isRegistered(driver: UInt64) -> Bool {
    guard driver != 0, let index = slot(of: driver) else { return false }
    return unsafe connections[index].isRegistered
  }

  /// Attach one authenticated control connection. The mapping must be the
  /// fresh control ring of this driver instance; the fanout constructs the
  /// consumer half itself so a call site cannot attach the producer side by
  /// mistake. Several connections may transiently name the same device in
  /// the replacement window, but one driver-instance identity may never
  /// have two endpoints. Capacity refusal evidence is sticky because control
  /// attachment is otherwise a resultless composition step in several
  /// kernel paths.
  @discardableResult
  public mutating func attach(
    device: UInt64, driver: UInt64, role: BlockControlSessionRole,
    mapping: borrowing IoRingMapping
  ) -> BlockKernelControlAttachmentRejection? {
    guard device != 0, driver != 0 else { return .zeroIdentity }
    guard slot(of: driver) == nil else { return .duplicateDriver }
    guard vacantHead >= 0 else {
      didOverflow = true
      return .capacity
    }
    guard let connection = BlockKernelControlRing(
      device: device, driver: driver, role: role, mapping: mapping)
    else { return .invalidMapping }

    let index = Int(vacantHead)
    vacantHead = unsafe slots[index].next
    unsafe connections.initializeElement(at: index, to: connection)

    let bucket = bucketIndex(of: driver)
    let oldHead = unsafe buckets[bucket]
    unsafe slots[index].driver = driver
    unsafe slots[index].device = device
    unsafe slots[index].next = oldHead
    unsafe slots[index].previous = -1
    if oldHead >= 0 { unsafe slots[Int(oldHead)].previous = Int32(index) }
    unsafe buckets[bucket] = Int32(index)

    unsafe slots[index].workPrevious = workTail
    unsafe slots[index].workNext = -1
    if workTail >= 0 {
      unsafe slots[Int(workTail)].workNext = Int32(index)
    } else {
      workHead = Int32(index)
    }
    workTail = Int32(index)
    if drainCursor == -1 { drainCursor = Int32(index) }
    count += 1
    return nil
  }

  /// Detach exactly one driver instance after its control connection has
  /// ended or been convicted. True means the connection existed and this
  /// fanout no longer interprets its endpoint. False means the identity was
  /// absent; no other connection is touched. Ring memory remains the
  /// composition's problem and is never read or written here after the
  /// connection element is deinitialized.
  @discardableResult
  public mutating func detach(driver: UInt64) -> Bool {
    guard driver != 0, let index = slot(of: driver) else { return false }

    let wasRegistered = unsafe connections[index].isRegistered
    let hashNext = unsafe slots[index].next
    let hashPrevious = unsafe slots[index].previous
    if hashPrevious >= 0 {
      unsafe slots[Int(hashPrevious)].next = hashNext
    } else {
      unsafe buckets[bucketIndex(of: driver)] = hashNext
    }
    if hashNext >= 0 { unsafe slots[Int(hashNext)].previous = hashPrevious }

    let workNext = unsafe slots[index].workNext
    let workPrevious = unsafe slots[index].workPrevious
    if workPrevious >= 0 {
      unsafe slots[Int(workPrevious)].workNext = workNext
    } else {
      workHead = workNext
    }
    if workNext >= 0 {
      unsafe slots[Int(workNext)].workPrevious = workPrevious
    } else {
      workTail = workPrevious
    }
    if drainCursor == Int32(index) {
      drainCursor = workNext >= 0 ? workNext : workHead
    }

    unsafe connections.baseAddress?.advanced(by: index).deinitialize(count: 1)
    unsafe slots[index].driver = 0
    unsafe slots[index].device = 0
    unsafe slots[index].previous = -1
    unsafe slots[index].workPrevious = -1
    unsafe slots[index].workNext = -1
    unsafe slots[index].next = vacantHead
    vacantHead = Int32(index)
    count -= 1
    if wasRegistered { registeredCount -= 1 }
    return true
  }

  /// Enter or leave polling mode on every live control consumer. This boot
  /// or power-policy transition is proportional to attached connections;
  /// record drains remain bounded independently.
  public mutating func setBusy(_ value: Bool) {
    var at = workHead
    while at >= 0 {
      let index = Int(at)
      unsafe connections[index].setBusy(value)
      at = unsafe slots[index].workNext
    }
  }

  /// Drain control records in persistent round-robin order. At most
  /// `laneBudget` distinct live connections are visited, at most
  /// `perLaneBudget` records are consumed from one connection, and at most
  /// `operationBudget` records are consumed in total. Events are emitted in
  /// the order records are actually admitted or rejected and carry exact
  /// device/driver identity. `faults` is invoked before a convicted endpoint
  /// is detached, with the exact identities needed for driver escalation and
  /// mapping teardown. `notify` is invoked once for each visited driver whose
  /// producer crossed idle; it runs in lane order and is evidence collection
  /// for the composition's doorbell boundary, not permission to re-enter
  /// control-plane serialization from the closure.
  ///
  /// Terminal endpoint evidence of one driver increments `endpointFaults`,
  /// detaches exactly that connection and does not stop other independent
  /// connections. That differs from the data-lane fanout deliberately: lanes
  /// of one block device share one faulty driver instance, while control
  /// fanout lanes are separate driver instances whose ring memory cannot
  /// contaminate each other. Detaching the convicted endpoint is also the
  /// bounded-cost rule: a latched endpoint failure cannot consume one lane of
  /// every later round-robin turn forever. The control directory itself is
  /// not rewritten by that detachment; serving-device removal or replacement
  /// remains the control composition's ordered decision.
  @discardableResult
  public mutating func drain(
    control: inout BlockDeviceControl,
    laneBudget: UInt32, perLaneBudget: UInt32, operationBudget: UInt32,
    events: (BlockKernelControlFanoutEvent) -> Void = { _ in },
    faults: (BlockKernelControlFanoutFault) -> Void = { _ in },
    notify: (UInt64) -> Void = { _ in }
  ) -> BlockKernelControlFanoutDrain {
    var consumed: UInt32 = 0
    var lanesVisited: UInt32 = 0
    var endpointFaults: UInt32 = 0
    var registeredAdmissions: UInt32 = 0
    var at = drainCursor
    // Endpoint-fault detachment mutates `count`; the lane bound for this
    // turn must remain the set live when the turn began. Otherwise one
    // convicted connection could shorten the turn before an independent
    // driver behind it was visited.
    let lanesAtTurnStart = UInt32(count)

    while lanesVisited < laneBudget, lanesVisited < lanesAtTurnStart,
      consumed < operationBudget, at >= 0
    {
      let index = Int(at)
      let driver = unsafe slots[index].driver
      let device = unsafe slots[index].device
      let wasRegistered = unsafe connections[index].isRegistered
      let next = unsafe slots[index].workNext
      let headBeforeLane = workHead
      let remaining = operationBudget - consumed
      let laneDrain = unsafe connections[index].drain(
        control: &control, budget: min(perLaneBudget, remaining)
      ) { event in
        events(BlockKernelControlFanoutEvent(device: device, driver: driver, event: event))
      }
      lanesVisited += 1
      consumed += laneDrain.count
      if laneDrain.notifyPeer { notify(driver) }
      let nowRegistered = unsafe connections[index].isRegistered
      if !wasRegistered && nowRegistered {
        registeredCount += 1
        registeredAdmissions += 1
      }
      if laneDrain.stop == .invalidPeer || laneDrain.stop == .wrongSide {
        endpointFaults += 1
        faults(
          BlockKernelControlFanoutFault(device: device, driver: driver, stop: laneDrain.stop))
        _ = detach(driver: driver)
        // In circular lane order the successor is either the original next
        // link or the original head. If this was the sole connection, both
        // names denote the detached slot and the turn is over.
        if next >= 0 {
          at = next
        } else {
          at = headBeforeLane == Int32(index) ? -1 : headBeforeLane
        }
      } else {
        at = next >= 0 ? next : workHead
      }
    }
    drainCursor = at

    let stop: BlockKernelControlFanoutStop
    if consumed >= operationBudget {
      stop = .operationBudget
    } else if lanesVisited >= laneBudget && laneBudget < lanesAtTurnStart {
      stop = .laneBudget
    } else {
      stop = .turnComplete
    }
    return BlockKernelControlFanoutDrain(
      count: consumed, lanesVisited: lanesVisited, endpointFaults: endpointFaults,
      registeredAdmissions: registeredAdmissions, stop: stop)
  }
}
