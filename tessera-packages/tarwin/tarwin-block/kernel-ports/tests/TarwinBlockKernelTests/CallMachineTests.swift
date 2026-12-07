import TarwinBlock
import TarwinBlockKernel
import TarwinCallKernel
import TarwinIPC
import TarwinIPCKernel
import TarwinIPCObservers
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import XCTest

// Host composition evidence for `BlockKernelPortCallMachine`: the production
// wake and event provider runs over a real kernel object space, a real object
// wait table and real object headers, so the test observes exactly which
// sleepers a block port event readies and which notification edges fire. It
// does not boot a Tarwin kernel.

private struct CallMachineCopy: UserCopyPrimitive {
  func loadUserByte(from address: UInt64) -> UInt8? { nil }
  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool { false }
}

private struct CallMachineWaitWord: PinnedWaitWord {
  var physical: WaitAddress { WaitAddress(frame: 0, offset: 0) }
  func load() -> UInt64? { nil }
}

/// Reference recording state behind the per-turn machine value: the block
/// adapter copies its machine, but every copy must report into the one
/// recording the test inspects.
private final class PortMachineRecording {
  /// One `schedule` edge per entry: the slot of the ticket and, for a ready
  /// publication, the end reason.
  var readied: [(slot: Int, reason: WaitEnd)] = []
  var blocked: [Int] = []
  var portEvents: [PortQueueEvent] = []
  var signalKoids: [UInt64] = []
  var cancellations: [(port: UInt64, source: UInt64, attachment: UInt64, kind: UInt32)] = []
}

/// An inert ring backend: the block call machine's event and wake paths never
/// turn a ring, so the backend exists only to complete the machine type. A
/// composition bug that did reach it fails rather than imitating work.
private struct InertRingBackend: PortRingBackend, PortNotifications {
  mutating func portEvent(_ event: PortQueueEvent) {}
  mutating func wakeOne(port: UInt64) {}
  mutating func scheduleCancel(port: UInt64, source: UInt64, operation: PortOperation) {}
  mutating func waitSignal(
    process: UInt64, object: UInt64, mask: UInt32, mode: SignalWaitMode,
    key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> SignalRingArmResult {
    SignalRingArmResult(status: .invalidHandle, wake: 0)
  }
  mutating func setTimer(
    process: UInt64, object: UInt64, first: UInt64, period: UInt64, slack: UInt64,
    wake: Bool, key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> TimerArmResult { .invalidHandle }
  mutating func writeChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission, key: UInt64,
    table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome { .failure(2) }
  mutating func readChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission, key: UInt64,
    table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome { .failure(2) }
  mutating func callChannel(
    process: UInt64, object: UInt64, parameterBlock: UInt64, deadline: UInt64, key: UInt64,
    table: inout HandleTable, at now: UInt64, port: UInt64, queue: inout CompletionPort
  ) -> RingOperationOutcome { .failure(2) }
  mutating func submitCall(
    process: UInt64, call: PortCallSubmission, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> RingCallOutcome { .unsupported(call.call) }
}

private struct BlockFakePortMachine: PortCallMachine {
  let recording: PortMachineRecording

  var copy: CallMachineCopy { CallMachineCopy() }
  var userRange: Range<UInt64> { 0x1000..<0x1_0000_0000 }
  var cpuSlot: Int { 0 }
  var threadSlot: Int { 0 }

  func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (CallMachineWaitWord) -> R) -> R? {
    nil
  }
  func critical<R>(_ body: () -> R) -> R { body() }
  func monotonic() -> UInt64 { 0 }
  func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
  func schedule(_ event: AddressChange, deadline: UInt64) {
    switch event {
    case .ready(let ticket, _, _, let reason):
      recording.readied.append((ticket.slot, reason))
    case .block(let ticket, _, _):
      recording.blocked.append(ticket.slot)
    case .move:
      break
    }
  }
  func park(_ ticket: SleepTicket) -> WaitEnd { .cancelled }
  func destroy(_ header: UnsafePointer<ObjectHeader>) {}
  func objectInfo(
    _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
    bytesAvailable: UInt64
  ) -> ObjectInfoOutcome { .unsupported }
  func lastHandleClosed(koid: UInt64, kind: UInt32) {}
  func invalidated(process: UInt64, name: UInt64) {}
  func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {
    recording.signalKoids.append(object.pointee.koid)
  }
  func kick(process: UnsafeMutablePointer<ProcessCallState>) {}
  func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
  func exitCurrentThread(code: Int64) {}
  func terminated(process: UnsafeMutablePointer<ProcessCallState>) {}
  func prepareThread(
    _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadPreparation { .invalidArgument }
  func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
  func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
  func apply(
    _ policy: ThreadPolicy, toThread thread: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadApplyResult { .unsupported }

  func pinPortRing(memory: UnsafePointer<ObjectHeader>, offset: UInt64, length: UInt64)
    -> PortRingPin
  { .refused(2) }
  func unpinPortRing(_ pin: UInt64) {}
  func ringBackend(_ notifications: KernelPortNotifications<BlockFakePortMachine>)
    -> InertRingBackend
  { InertRingBackend() }
  func portEvent(_ event: PortQueueEvent) { recording.portEvents.append(event) }
  func cancelOperation(port: UInt64, source: UInt64, operation: PortOperation) {
    recording.cancellations.append(
      (port: port, source: source, attachment: operation.attachment, kind: operation.kind))
  }
  func disarmOperation(port: UInt64, source: UInt64, operation: PortOperation) {}
}

/// Real pinned kernel storage: the object space whose object wait table the
/// production machine publishes into, plus one real object header standing
/// for the port a block reservation retains.
private final class CallMachineFixture {
  let recording = PortMachineRecording()
  let koids: UnsafeMutablePointer<KoidSource>
  let objectSpace: UnsafeMutablePointer<KernelObjectSpace>
  let objectWaits: UnsafeMutablePointer<AddressQueue>
  let header: UnsafeMutablePointer<ObjectHeader>
  private var allocations: [UnsafeMutableRawPointer] = []

  init?() {
    // Pinned storage is tracked in a local until every stored property
    // exists: no part of the fixture may be reached through `self` before
    // then.
    var stored: [UnsafeMutableRawPointer] = []
    func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
      let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
      stored.append(UnsafeMutableRawPointer(buffer.baseAddress!))
      return buffer
    }
    func queue(buckets bucketCount: Int, sleepers sleeperCount: Int) -> UnsafePointer<AddressQueue> {
      let bucketSlab = slab(AddressBucket.self, bucketCount)
      for index in bucketSlab.indices { bucketSlab.initializeElement(at: index, to: AddressBucket()) }
      let sleeperSlab = slab(AddressSleeper.self, sleeperCount)
      for index in sleeperSlab.indices { sleeperSlab.initializeElement(at: index, to: AddressSleeper()) }
      let queuePointer = UnsafeMutablePointer<AddressQueue>.allocate(capacity: 1)
      stored.append(UnsafeMutableRawPointer(queuePointer))
      queuePointer.initialize(
        to: AddressQueue(buckets: bucketSlab, sleepers: sleeperSlab, pageBytes: 4096)!)
      return UnsafePointer(queuePointer)
    }

    let koidPointer = UnsafeMutablePointer<KoidSource>.allocate(capacity: 1)
    let spacePointer = UnsafeMutablePointer<KernelObjectSpace>.allocate(capacity: 1)
    let headerPointer = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    stored.append(contentsOf: [
      UnsafeMutableRawPointer(koidPointer), UnsafeMutableRawPointer(spacePointer),
      UnsafeMutableRawPointer(headerPointer),
    ])
    let waits = queue(buckets: 4, sleepers: 8)
    koids = koidPointer
    objectSpace = spacePointer
    header = headerPointer
    objectWaits = UnsafeMutablePointer(mutating: waits)
    koids.initialize(to: KoidSource())

    let readers = slab(EpochReaderSlot.self, 1)
    readers.initializeElement(at: 0, to: EpochReaderSlot())
    guard
      let space = KernelObjectSpace(
        koids: UnsafePointer(koids), readers: readers,
        addressWaits: queue(buckets: 1, sleepers: 1), objectWaits: waits,
        eventSlots: slab(EventSlot.self, 1), eventHeaders: slab(ObjectHeader.self, 2),
        eventRecords: slab(EventEndpoints.self, 1), eventIndex: slab(Int.self, 1),
        waitPins: slab(WaitPin.self, 8), pinIndex: slab(Int.self, 8))
    else { return nil }
    objectSpace.initialize(to: space)
    guard
      let object = ObjectHeader(source: koids.pointee, ownerJob: 1, kind: TarwinKind.port, maximumRights: 0xffff)
    else { return nil }
    header.initialize(to: object)
    allocations = stored
  }

  var koid: UInt64 { header.pointee.koid }

  func machine() -> BlockKernelPortCallMachine<BlockFakePortMachine> {
    BlockKernelPortCallMachine(
      objects: UnsafePointer(objectSpace), machine: BlockFakePortMachine(recording: recording))
  }

  /// Arm one `Object.wait` sleeper of `slot` for `mask` of this fixture's
  /// object, exactly the admission the object-wait call performs.
  @discardableResult
  func armObjectWaiter(slot: Int, mask: UInt32) -> Bool {
    let signals = header.pointee.signals
    let result = objectWaits.pointee.armObject(
      slot: slot, key: WaitAddress(frame: koid, offset: 0), objectMask: mask,
      deadline: .max, load: { UInt64(signals) }, now: { 0 },
      change: { _ in })
    guard case .blocked = result else { return false }
    return true
  }

  /// Arm one `Port.wait` sleeper of `slot` on `port`, the admission the
  /// kernel port context performs: width 4, nothing compared, FIFO at the
  /// port's wait key.
  @discardableResult
  func armPortWaiter(slot: Int, port: UInt64) -> Bool {
    let result = objectWaits.pointee.arm(
      slot: slot, key: WaitAddress(frame: port, offset: 0), width: 4, expected: 0,
      deadline: .max, load: { 0 }, now: { 0 },
      change: { _ in })
    guard case .blocked = result else { return false }
    return true
  }

  deinit {
    header.deinitialize(count: 1)
    objectSpace.deinitialize(count: 1)
    koids.deinitialize(count: 1)
    for allocation in allocations { allocation.deallocate() }
  }
}

final class CallMachineTests: XCTestCase {
  /// A readiness publication wakes exactly the object waiters whose armed
  /// mask intersects the object's signal word, readies no waiter of a
  /// disjoint mask, and hands the exact object to observer delivery.
  func testReadinessWakesMatchingObjectWaitersAndDeliversObservers() {
    guard let fixture = CallMachineFixture() else {
      XCTFail("fixture storage must initialize")
      return
    }
    XCTAssertTrue(fixture.armObjectWaiter(slot: 0, mask: 0x1))
    XCTAssertTrue(fixture.armObjectWaiter(slot: 1, mask: 0x2))
    _ = fixture.header.pointee.updateSignals(clear: 0, set: 0x1)

    let machine = fixture.machine()
    machine.blockPortEvent(
      UnsafePointer(fixture.header), .readiness(fixture.koid, 0x1))

    XCTAssertEqual(fixture.recording.readied.count, 1)
    XCTAssertEqual(fixture.recording.readied.first?.slot, 0)
    XCTAssertEqual(fixture.recording.readied.first?.reason, .woken)
    XCTAssertEqual(fixture.recording.signalKoids, [fixture.koid])
    XCTAssertTrue(fixture.recording.portEvents.isEmpty)
  }

  /// Ring traffic events are not object signal publications: they reach the
  /// port machine's event hook unchanged, wake no object waiter and run no
  /// observer delivery.
  func testRingTrafficForwardsToPortEventWithoutWakingOrSignalling() {
    guard let fixture = CallMachineFixture() else {
      XCTFail("fixture storage must initialize")
      return
    }
    XCTAssertTrue(fixture.armObjectWaiter(slot: 0, mask: 0x1))
    _ = fixture.header.pointee.updateSignals(clear: 0, set: 0x1)

    let machine = fixture.machine()
    machine.blockPortEvent(UnsafePointer(fixture.header), .scheduleTurn(fixture.koid))
    machine.blockPortEvent(UnsafePointer(fixture.header), .ringFailed(fixture.koid, 7))

    XCTAssertEqual(
      fixture.recording.portEvents,
      [.scheduleTurn(fixture.koid), .ringFailed(fixture.koid, 7)])
    XCTAssertTrue(fixture.recording.readied.isEmpty)
    XCTAssertTrue(fixture.recording.signalKoids.isEmpty)
  }

  /// A port completion wakes `Port.wait` sleepers by the port wait key in
  /// arming order, bounded by the completion count: one completion takes the
  /// longest-waiting sleeper only, and a sleeper of another port's key is
  /// never taken.
  func testWakeBlockPortWakesPortWaitSleepersInArrivalOrderBoundedByCount() {
    guard let fixture = CallMachineFixture() else {
      XCTFail("fixture storage must initialize")
      return
    }
    let otherPort = fixture.koid &+ 0x1000
    XCTAssertTrue(fixture.armPortWaiter(slot: 0, port: fixture.koid))
    XCTAssertTrue(fixture.armPortWaiter(slot: 1, port: fixture.koid))
    XCTAssertTrue(fixture.armPortWaiter(slot: 2, port: otherPort))

    let machine = fixture.machine()
    machine.wakeBlockPort(fixture.koid, count: 1)
    XCTAssertEqual(fixture.recording.readied.map { $0.slot }, [0])

    machine.wakeBlockPort(fixture.koid, count: 1)
    XCTAssertEqual(fixture.recording.readied.map { $0.slot }, [0, 1])

    // Nothing of this port remains armed; the other port's sleeper is not
    // this port's to wake.
    machine.wakeBlockPort(fixture.koid, count: 1)
    machine.wakeBlockPort(fixture.koid, count: 8)
    XCTAssertEqual(fixture.recording.readied.map { $0.slot }, [0, 1])
  }

  /// Degenerate wake counts are dropped before the wait table is touched:
  /// zero wakes nobody, and a count beyond the table's width is not a wake
  /// either.
  func testWakeBlockPortRefusesDegenerateCounts() {
    guard let fixture = CallMachineFixture() else {
      XCTFail("fixture storage must initialize")
      return
    }
    XCTAssertTrue(fixture.armPortWaiter(slot: 0, port: fixture.koid))

    let machine = fixture.machine()
    machine.wakeBlockPort(fixture.koid, count: 0)
    machine.wakeBlockPort(fixture.koid, count: Int(UInt32.max) + 1)
    XCTAssertTrue(fixture.recording.readied.isEmpty)

    machine.wakeBlockPort(fixture.koid, count: 1)
    XCTAssertEqual(fixture.recording.readied.map { $0.slot }, [0])
  }

  /// Cancellation routing is exact ownership rather than a completion-kind
  /// broadcast: a registered block source enters fixed device ingress and is
  /// consumed by the block branch, an unrouted source and a foreign kind are
  /// left for the outer machine, and ingress overflow of an owned block
  /// report is still consumed as fail-closed block evidence.
  func testCancellationRoutingSeparatesBlockOwnershipFromMachineFallthrough() {
    guard let fixture = CallMachineFixture() else {
      XCTFail("fixture storage must initialize")
      return
    }
    let portSlots = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 4)
    portSlots.initialize(repeating: PortSlot())
    let queueSlots = UnsafeMutableBufferPointer<BlockKernelCancellationSlot>.allocate(capacity: 1)
    let queue = UnsafeMutablePointer<BlockKernelCancellationQueue>.allocate(capacity: 1)
    queue.initialize(to: BlockKernelCancellationQueue(slots: queueSlots)!)
    let routeSlots = UnsafeMutableBufferPointer<BlockKernelCancellationRouteSlot>.allocate(capacity: 1)
    let routeBuckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 1)
    let router = UnsafeMutablePointer<BlockKernelCancellationRouter>.allocate(capacity: 1)
    router.initialize(to: BlockKernelCancellationRouter(slots: routeSlots, buckets: routeBuckets)!)
    defer {
      router.deinitialize(count: 1)
      router.deallocate()
      routeSlots.deinitialize()
      routeSlots.deallocate()
      routeBuckets.deinitialize()
      routeBuckets.deallocate()
      queue.deinitialize(count: 1)
      queue.deallocate()
      queueSlots.deinitialize()
      queueSlots.deallocate()
      portSlots.deinitialize()
      portSlots.deallocate()
    }
    XCTAssertTrue(router.pointee.register(
      source: 77, queue: BlockKernelCancellationHandle(UnsafePointer(queue))))

    var port = CompletionPort(storage: portSlots)!
    guard let first = port.reserve(
      object: 77, key: 1, kind: blockPortCompletionKind, attachment: 101),
      let second = port.reserve(
        object: 77, key: 2, kind: blockPortCompletionKind, attachment: 102),
      let foreign = port.reserve(object: 77, key: 3, kind: 2, attachment: 103),
      let unroutedOperation = port.reserve(
        object: 78, key: 4, kind: blockPortCompletionKind, attachment: 104)
    else {
      XCTFail("the fixture port refused its reservations")
      return
    }
    let machine = BlockKernelPortCallMachine(
      objects: UnsafePointer(fixture.objectSpace),
      machine: BlockFakePortMachine(recording: fixture.recording),
      cancellationRouter: UnsafePointer(router))

    XCTAssertEqual(
      machine.cancelBlockOperation(port: 7, source: 77, operation: first), .routed)
    XCTAssertEqual(queue.pointee.pendingCount, 1)

    XCTAssertEqual(
      machine.cancelBlockOperation(port: 7, source: 77, operation: second), .refused)
    XCTAssertEqual(queue.pointee.pendingCount, 1)
    XCTAssertTrue(queue.pointee.didOverflow)

    XCTAssertEqual(
      machine.cancelBlockOperation(port: 7, source: 77, operation: foreign), .unrouted)
    XCTAssertEqual(
      machine.cancelBlockOperation(port: 7, source: 78, operation: unroutedOperation), .unrouted)
    XCTAssertEqual(
      fixture.machine().cancelBlockOperation(port: 7, source: 77, operation: first), .unrouted)
    XCTAssertEqual(queue.pointee.pendingCount, 1)
    XCTAssertTrue(fixture.recording.cancellations.isEmpty)
  }
}
