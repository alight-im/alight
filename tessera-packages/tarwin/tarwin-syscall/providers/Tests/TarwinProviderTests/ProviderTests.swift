import XCTest
import TarwinABI
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall

private final class QueueContext: WaitCallContext, ObjectWaitParkContext {
  struct Word: PinnedWaitWord {
    let context: QueueContext
    let address: UInt64
    var physical: WaitAddress { WaitAddress(frame: address == 8192 ? 2 : 1, offset: 0) }
    func load() -> UInt64? {
      guard !context.fault else { return nil }
      return address == 8192 ? context.targetValue : context.value
    }
  }
  let buckets = UnsafeMutablePointer<AddressBucket>.allocate(capacity: 2)
  let sleepers = UnsafeMutablePointer<AddressSleeper>.allocate(capacity: 2)
  let queue = UnsafeMutablePointer<AddressQueue>.allocate(capacity: 1)
  let objectBuckets = UnsafeMutablePointer<AddressBucket>.allocate(capacity: 2)
  let objectSleepers = UnsafeMutablePointer<AddressSleeper>.allocate(capacity: 2)
  let objectQueue = UnsafeMutablePointer<AddressQueue>.allocate(capacity: 1)
  var waits: UnsafePointer<AddressQueue> { UnsafePointer(queue) }
  var objectWaits: UnsafePointer<AddressQueue> { UnsafePointer(objectQueue) }
  var objectWaitActive = false
  var value: UInt64 = 0
  var targetValue: UInt64 = 0
  var liveOwners: Set<UInt64> = []
  var movedOwners: [(oldOwner: UInt64, newOwner: UInt64)] = []
  var blockedOwners: [UInt64] = []
  var fault = false
  var now: UInt64 = 1
  var threadSlot = 0
  var completed: [(SleepTicket, WaitEnd)] = []
  var parked = 0
  var parkedObjectSignals: UInt32 = 8
  let source = KoidSource()
  let object = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  init() {
    object.initialize(to: ObjectHeader(source: source, ownerJob: 1, kind: TarwinKind.event, maximumRights: 128)!)
    for i in 0..<2 { (buckets + i).initialize(to: AddressBucket()); (sleepers + i).initialize(to: AddressSleeper()) }
    queue.initialize(to: AddressQueue(buckets: .init(start: buckets, count: 2),
      sleepers: .init(start: sleepers, count: 2), pageBytes: 4096)!)
    for i in 0..<2 { (objectBuckets + i).initialize(to: AddressBucket()); (objectSleepers + i).initialize(to: AddressSleeper()) }
    objectQueue.initialize(to: AddressQueue(buckets: .init(start: objectBuckets, count: 2),
      sleepers: .init(start: objectSleepers, count: 2), pageBytes: 4096)!)
  }
  func withReadable<R>(_ address: UInt64, width: UInt32, _ body: (Word) -> R) -> R? {
    address == 4096 || address == 8192 ? body(Word(context: self, address: address)) : nil
  }
  func critical<R>(_ body: () -> R) -> R { body() }
  func monotonic() -> UInt64 { now }
  var ownerWordSamples: [UInt32] = []
  func liveOwner32(encodedWord: UInt32) -> UInt64 {
    ownerWordSamples.append(encodedWord)
    guard let owner = WaitAddress.owner32(UInt64(encodedWord)), liveOwners.contains(owner)
    else { return 0 }
    return owner
  }
  func change(_ event: AddressChange, deadline: UInt64) {
    switch event {
    case .ready(let ticket, _, _, let reason): completed.append((ticket, reason))
    case .move(_, _, _, let oldOwner, let newOwner): movedOwners.append((oldOwner, newOwner))
    case .block(_, _, let owner): blockedOwners.append(owner)
    }
  }
  func park(_ ticket: SleepTicket) -> WaitEnd {
    parked += 1
    if objectWaitActive {
      // The production path is signal publication followed by wakeObject. A
      // direct scheduler wake cannot manufacture the satisfying signal word.
      _ = object.pointee.updateSignals(clear: .max, set: parkedObjectSignals)
      _ = wakeObjectWaiters(objectQueue, object: UnsafePointer(object)) {
        change($0, deadline: .max)
      }
      objectWaitActive = false
      return .woken
    }
    _ = queue.pointee.finish(ticket, reason: .woken, change: { change($0, deadline: .max) })
    return .woken
  }
  func withWaitObject(name: UInt64, mask: UInt32,
    _ body: (UnsafePointer<ObjectHeader>) -> SplitWaitResult) -> SplitWaitResult {
    guard name == 7 else { return .completed(CallResult(status: syscallStatus(2, 1))) }
    _ = object.pointee.updateSignals(clear: .max, set: UInt32(value))
    let result = body(UnsafePointer(object))
    if case .blocked = result { objectWaitActive = true }
    return result
  }
  deinit {
    _ = object.pointee.release(); object.deinitialize(count: 1); object.deallocate()
    queue.deinitialize(count: 1); queue.deallocate()
    sleepers.deinitialize(count: 2); sleepers.deallocate()
    buckets.deinitialize(count: 2); buckets.deallocate()
    objectQueue.deinitialize(count: 1); objectQueue.deallocate()
    objectSleepers.deinitialize(count: 2); objectSleepers.deallocate()
    objectBuckets.deinitialize(count: 2); objectBuckets.deallocate()
  }
}

private final class ProcessControlTestContext: ProcessControlContext {
  let fixture: ThreadCurrentFixture
  let name: UInt64
  var stops: [UInt64] = []
  init(fixture: ThreadCurrentFixture, name: UInt64) {
    self.fixture = fixture
    self.name = name
  }
  func withProcess<R>(
    named: UInt64, need: UInt64,
    _ body: (inout ProcessExecution, borrowing JobTree, (UInt64) -> Void) -> R
  ) -> ObjectLookup<R> {
    guard named == name else { return .invalidHandle }
    switch fixture.process.pointee.handleReader.pinWithinEpoch(
      named, kind: TarwinKind.process, need: need)
    {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .found(let grant):
      guard grant.header == fixture.process.pointee.header else {
        grant.drop { _ in }
        return .invalidHandle
      }
      let value = body(&fixture.process.pointee, fixture.tree.pointee, { self.stops.append($0) })
      grant.drop { _ in }
      return .value(value)
    }
  }
}

private func installControlProcessHandle(_ f: ThreadCurrentFixture, rights: UInt64) -> UInt64 {
  guard case .installed(let name)? = f.process.pointee.withHandles(tree: f.tree.pointee, {
    $0.install(f.process.pointee.header, rights: rights)
  }) else { fatalError("process handle") }
  return name
}

private final class ThreadLookupContext: ThreadObjectContext {
  let header: UnsafeMutablePointer<ObjectHeader> = .allocate(capacity: 1)
  var name: UInt64 = 7
  var kind: UInt32 = TarwinKind.thread
  var denied = false
  init() {
    header.initialize(
      to: ObjectHeader(
        source: KoidSource(), ownerJob: 1, kind: TarwinKind.thread, maximumRights: 0x700)!)
  }
  deinit {
    _ = header.pointee.release()
    header.deinitialize(count: 1)
    header.deallocate()
  }
  func withThread<R>(
    named: UInt64, need: UInt64, _ body: (UnsafePointer<ObjectHeader>) -> R
  ) -> ObjectLookup<R> {
    guard named == name else { return .invalidHandle }
    guard kind == TarwinKind.thread else { return .wrongType }
    guard !denied else { return .accessDenied }
    return .value(body(.init(header)))
  }
}

private final class ThreadCurrentFixture {
  final class Caller: CurrentThreadContext {
    let fixture: ThreadCurrentFixture
    var thread: UInt64
    init(fixture: ThreadCurrentFixture, thread: UInt64) {
      self.fixture = fixture
      self.thread = thread
    }
    func withCaller<R>(
      _ body: (inout ProcessExecution, borrowing JobTree, UInt64) -> R
    ) -> R? {
      body(&fixture.process.pointee, fixture.tree.pointee, thread)
    }
  }

  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 1)
  let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 1)
  let slots = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 1)
  let cells: UnsafeMutableBufferPointer<HandleCell>
  let headers = UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: 3)
  let tree: UnsafeMutablePointer<JobTree>
  let process: UnsafeMutablePointer<ProcessExecution>
  let record: UnsafeMutablePointer<ThreadExecution>
  let threadID: UInt64

  init(cellCount: Int = 2) {
    cells = .allocate(capacity: cellCount)
    jobs.initialize(repeating: JobNode())
    members.initialize(repeating: JobMember())
    slots.initialize(repeating: ThreadSlot())
    let ids = KoidSource()
    headers.baseAddress!.initialize(
      to: ObjectHeader(source: ids, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)!)
    let limits = JobLimits(
      processes: 1, threadsPerProcess: 1, handlesPerProcess: 32, footprint: 4096, cpuShare: 1,
      maxQos: 5, jetsamBand: 0, ioRank: 0, entitlements: 0, denials: 0, killOnClose: false)
    guard let builtTree = JobTree(
      jobs: jobs, members: members, root: headers[0], limits: limits)
    else { fatalError("tree setup") }
    tree = .allocate(capacity: 1)
    tree.initialize(to: builtTree)
    (headers.baseAddress! + 1).initialize(
      to: ObjectHeader(
        source: ids, ownerJob: headers[0].koid, kind: TarwinKind.process,
        maximumRights: TarwinObjectRights.processObjectCeiling)!)
    guard let builtProcess = ProcessExecution(
      header: .init(headers.baseAddress! + 1), job: tree.pointee.root, tree: tree.pointee,
      slots: slots, cells: cells, salt: 9)
    else { fatalError("process setup") }
    process = .allocate(capacity: 1)
    process.initialize(to: builtProcess)
    (headers.baseAddress! + 2).initialize(
      to: ObjectHeader(
        source: ids, ownerJob: headers[0].koid, kind: TarwinKind.thread, maximumRights: 0x700)!)
    guard let builtThread = ThreadExecution(
      header: .init(headers.baseAddress! + 2), process: process.pointee.member,
      job: tree.pointee.root)
    else { fatalError("thread setup") }
    record = .allocate(capacity: 1)
    record.initialize(to: builtThread)
    threadID = headers[2].koid
    guard process.pointee.join(record, qos: 0, realtimeEntitled: false, tree: tree.pointee) == .added
    else { fatalError("thread join") }
  }

  func caller() -> Caller { Caller(fixture: self, thread: threadID) }

  deinit {
    if process.pointee.threadCount != 0 {
      _ = process.pointee.requestExit(TaskExit(.exited, code: 0), tree: tree.pointee, stop: { _ in })
      _ = process.pointee.stopped(
        threadID, code: 0, tree: tree.pointee, notify: { _ in }, retire: { _ in })
    }
    _ = process.pointee.beginCleanup(invalidate: { _ in }, retire: { _ in })
    _ = process.pointee.finishCleanup(tree: tree.pointee, notify: { _ in })
    record.deinitialize(count: 1)
    record.deallocate()
    process.deinitialize(count: 1)
    process.deallocate()
    tree.deinitialize(count: 1)
    tree.deallocate()
    for i in headers.indices { _ = headers[i].release() }
    headers.deinitialize()
    headers.deallocate()
    cells.deinitialize()
    cells.deallocate()
    slots.deinitialize()
    slots.deallocate()
    members.deinitialize()
    members.deallocate()
    jobs.deinitialize()
    jobs.deallocate()
  }
}

private final class PairContext: ChannelCreateContext {
  let source = KoidSource()
  let a = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  let b = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  let cells: UnsafeMutablePointer<HandleCell>
  var table: HandleTable
  var calls = 0
  init(capacity: Int = 4) {
    cells = .allocate(capacity: capacity)
    table = HandleTable(storage: .init(start: cells, count: capacity), salt: 1)!
    a.initialize(to: ObjectHeader(source: source, ownerJob: 1, kind: TarwinKind.channel, maximumRights: 0x7cf)!)
    b.initialize(to: ObjectHeader(source: source, ownerJob: 1, kind: TarwinKind.channel, maximumRights: 0x7cf)!)
    size = capacity
  }
  let size: Int
  func withNewChannel(_ body: (UnsafePointer<ObjectHeader>, UnsafePointer<ObjectHeader>, inout HandleTable) -> CallResult) -> CallResult {
    calls += 1
    return body(UnsafePointer(a), UnsafePointer(b), &table)
  }
  deinit {
    table.drain { _ in }
    cells.deinitialize(count: size); cells.deallocate()
    _ = a.pointee.release(); _ = b.pointee.release()
    a.deinitialize(count: 1); b.deinitialize(count: 1); a.deallocate(); b.deallocate()
  }
}

private final class PropertyContext: ObjectPropertyContext {
  let userRange: Range<UInt64> = 0x1000..<0x2000
  var memory = [UInt8](repeating: 0, count: 0x1000)
  var rights: UInt64 = TarwinRights.inspect | TarwinRights.setProperty
  var fault = false
  var infoPayload: [UInt8] = [1, 2, 3, 4]
  var events: [String] = []
  let source = KoidSource()
  let object = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  init() {
    object.initialize(to: ObjectHeader(
      source: source, ownerJob: 1, kind: TarwinKind.event,
      maximumRights: TarwinRights.defaultCreated)!)
  }
  deinit {
    _ = object.pointee.release()
    object.deinitialize(count: 1)
    object.deallocate()
  }
  func readBytes(from address: UInt64, into dest: UnsafeMutableRawBufferPointer) -> Bool {
    events.append("read")
    guard !fault, address >= userRange.lowerBound,
      UInt64(dest.count) <= userRange.upperBound - address
    else { return false }
    let offset = Int(address - userRange.lowerBound)
    for i in dest.indices { dest[i] = memory[offset + i] }
    return true
  }
  func writeBytes(to address: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    guard !fault, address >= userRange.lowerBound,
      UInt64(bytes.count) <= userRange.upperBound - address
    else { return false }
    let offset = Int(address - userRange.lowerBound)
    for i in bytes.indices { memory[offset + i] = bytes[i] }
    return true
  }
  func checkObject(named: UInt64, need: UInt64) -> ObjectLookup<Void> {
    events.append("resolve")
    guard named == 7 else { return .invalidHandle }
    guard rights & need == need else { return .accessDenied }
    return .value(())
  }
  func withObject<R>(
    named: UInt64, need: UInt64, _ body: (UnsafePointer<ObjectHeader>) -> R
  ) -> ObjectLookup<R> {
    events.append("resolve")
    guard named == 7 else { return .invalidHandle }
    guard rights & need == need else { return .accessDenied }
    return .value(body(UnsafePointer(object)))
  }
  func objectInfo(
    named: UInt64, topic: UInt32, version: UInt32,
    address: UInt64, bytesAvailable: UInt64
  ) -> ObjectLookup<ObjectInfoOutcome> {
    withObject(named: named, need: TarwinRights.inspect) { _ in
      guard topic == 3, version == 1 else { return .unsupported }
      let required = UInt64(infoPayload.count)
      guard bytesAvailable >= required else { return .bufferTooSmall(required) }
      return infoPayload.withUnsafeBytes {
        writeBytes(to: address, from: $0) ? .written(required) : .fault
      }
    }
  }
}

final class ProviderTests: XCTestCase {
  func testSplitWaitWakeTimeoutCancellationAndStaleTicket() {
    let c = QueueContext()
    let provider = SplitWaitCalls(context: c)
    func arm() -> SleepTicket {
      [UInt64(4096), 0, 100].withUnsafeBufferPointer {
        guard case .blocked(let ticket) = provider.begin(number: TarwinCall.syncWait32, words: $0) else { fatalError() }
        return ticket
      }
    }
    let first = arm()
    XCTAssertEqual(c.parked, 0)
    XCTAssertEqual(c.queue.pointee.wake(.init(frame: 1, offset: 0), count: 1,
      change: { c.change($0, deadline: .max) }), 1)
    XCTAssertEqual(c.completed.first?.0, first)
    XCTAssertEqual(waitCallCompletion(c.completed[0].1).code, 0)
    let second = arm()
    XCTAssertFalse(c.queue.pointee.finish(first, reason: .timeout, change: { _ in XCTFail() }))
    XCTAssertTrue(c.queue.pointee.finish(second, reason: .timeout, change: { c.change($0, deadline: .max) }))
    XCTAssertEqual(waitCallCompletion(c.completed[1].1).code, 25)
    let third = arm()
    XCTAssertTrue(c.queue.pointee.finish(third, reason: .cancelled, change: { c.change($0, deadline: .max) }))
    XCTAssertEqual(waitCallCompletion(c.completed[2].1).code, 26)
  }
  func testSplitValidationAndSynchronousCompatibility() {
    let c = QueueContext()
    func result(_ words: [UInt64]) -> UInt32 {
      words.withUnsafeBufferPointer {
        switch SplitWaitCalls(context: c).begin(number: TarwinCall.syncWait32, words: $0) {
        case .completed(let r): return r.code
        case .blocked: XCTFail(); return .max
        }
      }
    }
    XCTAssertEqual(result([]), 1)
    XCTAssertEqual(result([4097, 0, 100]), 1)
    XCTAssertEqual(result([4096, 1, 100]), 23)
    XCTAssertEqual(result([4096, 0, 1]), 25)
    c.fault = true
    XCTAssertEqual(result([4096, 0, 100]), 1)
    c.fault = false
    let r = [UInt64(4096), 0, 100].withUnsafeBufferPointer {
      WaitCalls(context: c).invoke(number: TarwinCall.syncWait32, words: $0)
    }
    XCTAssertEqual(r.code, 0)
    XCTAssertEqual(c.parked, 1)
  }
  func testWait64ComparesAllSixtyFourBitsAndWait32RefusesWiderValues() {
    let c = QueueContext()
    func result(_ number: UInt64, _ words: [UInt64]) -> UInt32 {
      words.withUnsafeBufferPointer {
        switch SplitWaitCalls(context: c).begin(number: number, words: $0) {
        case .completed(let r): return r.code
        case .blocked: XCTFail(); return .max
        }
      }
    }
    let wide: UInt64 = 1 << 40
    c.value = wide
    // The word still holds the expected value, so the wait arms and the
    // already-passed deadline ends it.
    XCTAssertEqual(result(TarwinCall.syncWait64, [4096, wide, 1]), 25)
    // A difference only in the upper half is a difference.
    XCTAssertEqual(result(TarwinCall.syncWait64, [4096, 0, 100]), 23)
    XCTAssertEqual(result(TarwinCall.syncWait64, [4096, wide | 1, 100]), 23)
    // A 32-bit wait cannot name a value its word could never hold.
    XCTAssertEqual(result(TarwinCall.syncWait32, [4096, wide, 100]), 1)
    // A 64-bit word is 8-aligned; 4-aligned is enough only for 32 bits.
    XCTAssertEqual(result(TarwinCall.syncWait64, [0, wide, 100]), 1)
    XCTAssertEqual(result(TarwinCall.syncWait64, [4096, wide]), 1)
    c.fault = true
    XCTAssertEqual(result(TarwinCall.syncWait64, [4096, wide, 100]), 1)
    c.fault = false
    let r = [UInt64(4096), wide, 100].withUnsafeBufferPointer {
      WaitCalls(context: c).invoke(number: TarwinCall.syncWait64, words: $0)
    }
    XCTAssertEqual(r.code, 0)
    XCTAssertEqual(c.parked, 1)
  }
  func testObjectWaitImmediateBlockedAndInvalid() {
    let c = QueueContext()
    let calls = ObjectWaitCalls(context: c)
    c.value = 8
    let immediate = [UInt64(7), 8, 100].withUnsafeBufferPointer { calls.begin(number: TarwinCall.objectWait, words: $0) }
    guard case .completed(let r) = immediate else { return XCTFail() }
    XCTAssertEqual(r.first, 8)
    c.value = 0
    let blocked = [UInt64(7), 8, 100].withUnsafeBufferPointer { calls.begin(number: TarwinCall.objectWait, words: $0) }
    guard case .blocked(let ticket) = blocked else { return XCTFail() }
    c.value = 8
    _ = c.park(ticket)
    XCTAssertEqual(calls.complete(ticket, reason: .woken).first, 8)
    for words: [UInt64] in [[], [7, 0, 100], [99, 8, 100]] {
      let out = words.withUnsafeBufferPointer { calls.begin(number: TarwinCall.objectWait, words: $0) }
      guard case .completed(let e) = out else { return XCTFail() }
      XCTAssertNotEqual(e.code, 0)
    }
    c.value = 0
    let synchronous = [UInt64(7), 8, 100].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.objectWait, words: $0)
    }
    XCTAssertEqual(synchronous.code, 0)
    XCTAssertEqual(c.parked, 2)
  }
  func testObjectWaitRejectsSignalsOutsideTheObjectKindVocabulary() {
    let c = QueueContext()
    let calls = ObjectWaitCalls(context: c)
    let results = [UInt64(TarwinSignal.terminated), UInt64(1) << 16].map { mask in
      [UInt64(7), mask, 100].withUnsafeBufferPointer {
        calls.begin(number: TarwinCall.objectWait, words: $0)
      }
    }
    let codes: [UInt32] = results.map {
      guard case .completed(let result) = $0 else { return UInt32.max }
      return result.code
    }
    XCTAssertEqual(codes, [1, 1])
  }
  func testObjectWaitResultIsSnapshotFromSatisfyingPublication() {
    let c = QueueContext()
    let calls = ObjectWaitCalls(context: c)
    c.value = 0
    let blocked = [UInt64(7), 8, 100].withUnsafeBufferPointer {
      calls.begin(number: TarwinCall.objectWait, words: $0)
    }
    guard case .blocked(let ticket) = blocked else { return XCTFail() }

    _ = c.object.pointee.updateSignals(clear: .max, set: 8)
    XCTAssertEqual(wakeObjectWaiters(
      c.objectWaits, object: UnsafePointer(c.object), change: { c.change($0, deadline: .max) }), 1)
    // A clear can beat the woken thread's return to user space. The wait had
    // already completed at the publication, so that later state must not
    // rewrite the successful result into an empty or unrelated signal sample.
    _ = c.object.pointee.updateSignals(clear: .max, set: 0)
    c.value = 0

    let result = calls.complete(ticket, reason: .woken)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 8)
    XCTAssertEqual(calls.complete(ticket, reason: .timeout).status, syscallStatus(25, 1))
    XCTAssertEqual(calls.complete(ticket, reason: .cancelled).status, syscallStatus(26, 1))
  }

  /// The waiters' masks are disjoint valid Event vocabulary: SIGNALED for
  /// the first and one user bit for the second. Bit 1 (WRITABLE) is not
  /// Event vocabulary at all, so a wait armed with it is refused at entry
  /// rather than queued — the exact behavior
  /// `testObjectWaitRejectsSignalsOutsideTheObjectKindVocabulary` pins.
  func testObjectWaitWakeUsesEachWaitersSignalMask() {
    let c = QueueContext()
    let calls = ObjectWaitCalls(context: c)
    c.value = 0
    let first = [UInt64(7), 8, 100].withUnsafeBufferPointer {
      calls.begin(number: TarwinCall.objectWait, words: $0)
    }
    guard case .blocked(let firstTicket) = first else { return XCTFail() }
    c.threadSlot = 1
    let userBit = UInt64(1) << 24
    let second = [UInt64(7), userBit, 100].withUnsafeBufferPointer {
      calls.begin(number: TarwinCall.objectWait, words: $0)
    }
    guard case .blocked(let secondTicket) = second else { return XCTFail() }

    _ = c.object.pointee.updateSignals(clear: .max, set: 4)
    XCTAssertEqual(wakeObjectWaiters(
      c.objectWaits, object: UnsafePointer(c.object), change: { c.change($0, deadline: .max) }), 0)
    XCTAssertEqual(c.completed.count, 0)

    _ = c.object.pointee.updateSignals(clear: .max, set: UInt32(userBit))
    XCTAssertEqual(wakeObjectWaiters(
      c.objectWaits, object: UnsafePointer(c.object), change: { c.change($0, deadline: .max) }), 1)
    XCTAssertEqual(c.completed.map(\.0), [secondTicket])

    _ = c.object.pointee.updateSignals(clear: .max, set: 8)
    XCTAssertEqual(wakeObjectWaiters(
      c.objectWaits, object: UnsafePointer(c.object), change: { c.change($0, deadline: .max) }), 1)
    XCTAssertEqual(c.completed.map(\.0), [secondTicket, firstTicket])
  }

  func testTimeReadAndInvalidOrUnavailableClock() {
    struct Clock: TimeCallClock {
      func read(clock: UInt32) -> UInt64? { clock == 2 ? nil : 42 + UInt64(clock) }
    }
    let calls = TimeCalls(clock: Clock())
    for (words, code): ([UInt64], UInt32) in [([0], 0), ([1], 0), ([2], 23), ([3], 0), ([4], 0), ([5], 1), ([], 1)] {
      let r = words.withUnsafeBufferPointer { calls.invoke(number: TarwinCall.timeRead, words: $0) }
      XCTAssertEqual(r.code, code)
      if code == 0 { XCTAssertEqual(r.first, 42 + words[0]) }
    }
  }
  func testSyncWait32PriorityInheritanceUsesTheEqualityCheckedWord() {
    let c = QueueContext()
    let expected = UInt64(0x8000_0000) | 41
    c.value = expected
    c.liveOwners = [41]
    let result = [UInt64(4096), expected, 100].withUnsafeBufferPointer {
      SplitWaitCalls(context: c).begin(number: TarwinCall.syncWait32, words: $0)
    }
    guard case .blocked = result else { return XCTFail("PI waiter did not block") }
    XCTAssertEqual(c.ownerWordSamples, [UInt32(expected)])
    XCTAssertEqual(c.blockedOwners, [41])
  }

  func testSyncRequeueMovesPriorityInheritanceToTargetOwner() {
    let c = QueueContext()
    c.value = 0
    c.targetValue = UInt64(0x8000_0000) | 23
    c.liveOwners = [23]
    let wait = [UInt64(4096), 0, 100].withUnsafeBufferPointer {
      SplitWaitCalls(context: c).begin(number: TarwinCall.syncWait32, words: $0)
    }
    guard case .blocked = wait else { return XCTFail("source waiter did not block") }
    let result = [UInt64(4096), 0, 8192, 1].withUnsafeBufferPointer {
      SplitWaitCalls(context: c).begin(number: TarwinCall.syncRequeue, words: $0)
    }
    guard case .completed(let completed) = result else { return XCTFail("requeue did not complete") }
    XCTAssertEqual(completed.code, 0)
    // LibTessera names the result out_woken: requeued sleepers remain asleep
    // on the target and are not included in it.
    XCTAssertEqual(completed.first, 0)
    XCTAssertEqual(c.movedOwners.map(\.oldOwner), [0])
    XCTAssertEqual(c.movedOwners.map(\.newOwner), [23])
  }

  func testObjectAndAddressWaitKeySpacesAreIndependent() {
    let c = QueueContext()
    let addressWait = [UInt64(4096), 0, 100].withUnsafeBufferPointer {
      SplitWaitCalls(context: c).begin(number: TarwinCall.syncWait32, words: $0)
    }
    guard case .blocked(let addressTicket) = addressWait else { return XCTFail() }
    c.threadSlot = 1
    let objectWait = [UInt64(7), 8, 100].withUnsafeBufferPointer {
      ObjectWaitCalls(context: c).begin(number: TarwinCall.objectWait, words: $0)
    }
    guard case .blocked(let objectTicket) = objectWait else { return XCTFail() }
    XCTAssertEqual(c.object.pointee.koid, 1)
    XCTAssertEqual(c.queue.pointee.wake(.init(frame: 1, offset: 0), count: 2,
      change: { c.change($0, deadline: .max) }), 1)
    XCTAssertEqual(c.completed.count, 1)
    XCTAssertEqual(c.completed[0].0, addressTicket)
    XCTAssertTrue(c.objectQueue.pointee.finish(objectTicket, reason: .cancelled,
      change: { c.change($0, deadline: .max) }))
  }
  func testChannelCreationAndCapacityRollback() {
    let c = PairContext()
    var calls = ChannelCreateCalls(context: c)
    let r = [UInt64]().withUnsafeBufferPointer { calls.invoke(number: TarwinCall.channelCreate, words: $0) }
    XCTAssertEqual(r.code, 0)
    XCTAssertNotEqual(r.first, r.second)
    XCTAssertEqual(c.table.count, 2)
    for words: [UInt64] in [[0], [1]] {
      let bad = words.withUnsafeBufferPointer { calls.invoke(number: TarwinCall.channelCreate, words: $0) }
      XCTAssertEqual(bad.code, 1)
    }
    let small = PairContext(capacity: 1)
    var limited = ChannelCreateCalls(context: small)
    let out = [UInt64]().withUnsafeBufferPointer { limited.invoke(number: TarwinCall.channelCreate, words: $0) }
    XCTAssertEqual(out.code, 33)
    XCTAssertEqual(small.table.count, 0)
  }
  func testObjectSetNameValidatesUtf8RightsAndStoresBytes() {
    let c = PropertyContext()
    var calls = ObjectPropertyCalls(context: c)
    Array("evt-é".utf8).withUnsafeBytes { bytes in
      let offset = 0x1000
      for i in bytes.indices { c.memory[i] = bytes[i] }
      let r = [UInt64(7), UInt64(offset), UInt64(bytes.count)].withUnsafeBufferPointer {
        calls.invoke(number: TarwinCall.objectSetName, words: $0)
      }
      XCTAssertEqual(r.code, 0)
    }
    var out = [UInt8](repeating: 0, count: 64)
    let length = out.withUnsafeMutableBytes { c.object.pointee.copyDiagnosticName(into: $0) }
    XCTAssertEqual(length, UInt64(Array("evt-é".utf8).count))
    XCTAssertEqual(Array(out.prefix(Int(length))), Array("evt-é".utf8))
    for i in 0..<2 { c.memory[i] = [0xc0, 0x80][i] }
    let invalid = [UInt64(7), 0x1000, 2].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.objectSetName, words: $0)
    }
    XCTAssertEqual(invalid.code, 1)
    let tooLong = [UInt64(7), 0x1000, 65].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.objectSetName, words: $0)
    }
    XCTAssertEqual(tooLong.code, 8)
    c.rights &= ~TarwinRights.setProperty
    let denied = [UInt64(7), 0x1000, 0].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.objectSetName, words: $0)
    }
    XCTAssertEqual(denied.code, 4)
    let missing = [UInt64(8), 0x1000, 0].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.objectSetName, words: $0)
    }
    XCTAssertEqual(missing.code, 2)
    c.events = []
    c.memory[0] = 0xc0; c.memory[1] = 0x80
    let deniedBeforeCopy = [UInt64(7), 0x1000, 2].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.objectSetName, words: $0)
    }
    XCTAssertEqual(deniedBeforeCopy.code, 4)
    XCTAssertEqual(c.events, ["resolve"])
    c.rights |= TarwinRights.setProperty
    c.events = []
    let badUTF8 = [UInt64(7), 0x1000, 2].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.objectSetName, words: $0)
    }
    XCTAssertEqual(badUTF8.code, 1)
    XCTAssertEqual(c.events, ["resolve", "read"])
  }
  func testDebugBreakAndAttachmentReport() {
    final class Context: DebugCallContext {
      var attached = false
      var breaks = 0
      func breakIntoDebugger() { breaks += 1 }
      func debuggerAttached() -> Bool { attached }
    }
    let c = Context()
    var calls = DebugCalls(context: c)
    let brk = [UInt64]().withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.debugBreak, words: $0)
    }
    XCTAssertEqual(brk.code, 0)
    XCTAssertEqual(c.breaks, 1)
    let unattached = [UInt64]().withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.debugIsAttached, words: $0)
    }
    XCTAssertEqual(unattached.first, 0)
    c.attached = true
    let attached = [UInt64]().withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.debugIsAttached, words: $0)
    }
    XCTAssertEqual(attached.first, 1)
    let bad = [UInt64(1)].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.debugBreak, words: $0)
    }
    XCTAssertEqual(bad.code, 1)
  }

  func testProcessControlRequiresManageAndDrivesTaskLifecycle() {
    let f = ThreadCurrentFixture()
    let name = installControlProcessHandle(f, rights: TarwinRights.manage)
    let context = ProcessControlTestContext(fixture: f, name: name)
    var calls = ProcessControlCalls(context: context)
    let suspended = [name].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.processSuspend, words: $0)
    }
    XCTAssertEqual(suspended.code, 0)
    XCTAssertEqual(f.process.pointee.phase, .suspended)
    let resumed = [name].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.processResume, words: $0)
    }
    XCTAssertEqual(resumed.code, 0)
    XCTAssertEqual(f.process.pointee.phase, .created)
    let killed = [name].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.processKill, words: $0)
    }
    XCTAssertEqual(killed.code, 0)
    XCTAssertEqual(f.process.pointee.exit, TaskExit(.killed, code: 0))
    XCTAssertEqual(context.stops, [f.threadID])
    for words: [UInt64] in [[], [name, 0]] {
      let bad = words.withUnsafeBufferPointer {
        calls.invoke(number: TarwinCall.processKill, words: $0)
      }
      XCTAssertEqual(bad.code, 1)
    }
    let missing = [name + 1].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.processKill, words: $0)
    }
    XCTAssertEqual(missing.code, 2)

    let deniedFixture = ThreadCurrentFixture()
    let deniedName = installControlProcessHandle(deniedFixture, rights: TarwinRights.inspect)
    var deniedCalls = ProcessControlCalls(
      context: ProcessControlTestContext(fixture: deniedFixture, name: deniedName))
    let denied = [deniedName].withUnsafeBufferPointer {
      deniedCalls.invoke(number: TarwinCall.processSuspend, words: $0)
    }
    XCTAssertEqual(denied.code, 4)
    XCTAssertEqual(deniedFixture.process.pointee.phase, .created)
  }

  func testThreadIdReturnsObjectIdentityAndRejectsBadNames() {
    let c = ThreadLookupContext()
    var calls = ThreadCalls(context: c)
    let good = [UInt64(7)].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.threadId, words: $0)
    }
    XCTAssertEqual(good.code, 0)
    XCTAssertEqual(good.first, c.header.pointee.koid)
    for words: [UInt64] in [[], [7, 0]] {
      let bad = words.withUnsafeBufferPointer { calls.invoke(number: TarwinCall.threadId, words: $0) }
      XCTAssertEqual(bad.code, 1)
    }
    let missing = [UInt64(8)].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.threadId, words: $0)
    }
    XCTAssertEqual(missing.code, 2)
    c.kind = TarwinKind.process
    let wrong = [UInt64(7)].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.threadId, words: $0)
    }
    XCTAssertEqual(wrong.code, 3)
    c.kind = TarwinKind.thread
    c.denied = true
    let denied = [UInt64(7)].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.threadId, words: $0)
    }
    XCTAssertEqual(denied.code, 4)
  }

  func testThreadCurrentReturnsStableBorrowedHandleOrKernelFailure() {
    let f = ThreadCurrentFixture()
    let caller = f.caller()
    var calls = ThreadCurrentCalls(context: caller)
    let first = [UInt64]().withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.threadCurrent, words: $0)
    }
    XCTAssertEqual(first.code, 0)
    XCTAssertNotEqual(first.first, 0)
    let again = [UInt64]().withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.threadCurrent, words: $0)
    }
    XCTAssertEqual(again.first, first.first)
    let badArity = [UInt64(1)].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.threadCurrent, words: $0)
    }
    XCTAssertEqual(badArity.code, 1)
    caller.thread = f.threadID + 1
    let missing = [UInt64]().withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.threadCurrent, words: $0)
    }
    XCTAssertEqual(missing.code, 23)

    let full = ThreadCurrentFixture(cellCount: 1)
    guard case .installed? = full.process.pointee.withHandles(tree: full.tree.pointee, {
      $0.install(full.process.pointee.header, rights: 0)
    }) else { return XCTFail("filler handle") }
    var limited = ThreadCurrentCalls(context: full.caller())
    let exhausted = [UInt64]().withUnsafeBufferPointer {
      limited.invoke(number: TarwinCall.threadCurrent, words: $0)
    }
    XCTAssertEqual(exhausted.code, 33)
  }

  func testObjectInfoWritesTopicAndReportsRequiredSize() {
    let c = PropertyContext()
    var calls = ObjectPropertyCalls(context: c)
    let good = [UInt64(7), 3, 1, 0x1010, 4].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.objectInfo, words: $0)
    }
    XCTAssertEqual(good.code, 0)
    XCTAssertEqual(good.first, 4)
    XCTAssertEqual(Array(c.memory[0x10..<0x14]), [1, 2, 3, 4])
    let small = [UInt64(7), 3, 1, 0x1010, 3].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.objectInfo, words: $0)
    }
    XCTAssertEqual(small.code, 7)
    XCTAssertEqual(small.detail, 4)
    let unsupported = [UInt64(7), 4, 1, 0x1010, 4].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.objectInfo, words: $0)
    }
    XCTAssertEqual(unsupported.code, 10)
    let unalignedButValid = [UInt64(7), 3, 1, 0x1011, 4].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.objectInfo, words: $0)
    }
    XCTAssertEqual(unalignedButValid.code, 0)
    let outside = [UInt64(7), 3, 1, 0x1ffd, 4].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.objectInfo, words: $0)
    }
    XCTAssertEqual(outside.code, 1)
    c.rights &= ~TarwinRights.inspect
    let denied = [UInt64(7), 3, 1, 0x1010, 4].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.objectInfo, words: $0)
    }
    XCTAssertEqual(denied.code, 4)
  }

  func testTimeResolutionAndRealtimeDetailsValidationAndWire() {
    final class Source: TimeDetailsSource {
      var resolutions: [UInt32: UInt64] = [0: 1, 1: 1000]
      var state: RealtimeDetailsState? = RealtimeDetailsState(
        monotonicOffset: -42, synchronised: true, lastSet: 777, errorBound: 250)
      let userRange: Range<UInt64> = 0x1000..<0x2000
      var memory = [UInt8](repeating: 0, count: 128)
      var writeLimit = Int.max
      func resolution(clock: UInt32) -> UInt64? { resolutions[clock] }
      func realtimeDetails() -> RealtimeDetailsState? { state }
      func writeBytes(to address: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
        guard bytes.count <= writeLimit else { return false }
        let offset = Int(address - userRange.lowerBound)
        for i in 0..<bytes.count { memory[offset + i] = bytes[i] }
        return true
      }
    }
    var calls = TimeDetailsCalls(context: Source())
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { calls.invoke(number: number, words: $0) }
    }
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.timeResolution), 1)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.timeRealtimeDetails), 1)
    XCTAssertNil(calls.argumentCount(for: TarwinCall.timeRead))

    // resolution: arity, selector range, value pass-through, unavailable clock.
    XCTAssertEqual(invoke(TarwinCall.timeResolution, []).code, 1)
    XCTAssertEqual(invoke(TarwinCall.timeResolution, [5]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.timeResolution, [0, 0]).code, 1)
    let fine = invoke(TarwinCall.timeResolution, [1])
    XCTAssertEqual(fine.status, 0)
    XCTAssertEqual(fine.first, 1000)
    XCTAssertEqual(invoke(TarwinCall.timeResolution, [4]).code, 23)

    // details: arity, byte-granular range, availability.
    XCTAssertEqual(invoke(TarwinCall.timeRealtimeDetails, []).code, 1)
    XCTAssertEqual(invoke(TarwinCall.timeRealtimeDetails, [0x800]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.timeRealtimeDetails, [0x1FE8]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.timeRealtimeDetails, [0x1045]).status, 0)
    calls.context.state = nil
    XCTAssertEqual(invoke(TarwinCall.timeRealtimeDetails, [0x1000]).code, 23)
    calls.context.state = RealtimeDetailsState(
      monotonicOffset: -42, synchronised: true, lastSet: 777, errorBound: 250)
    // A faulting user write is InvalidArgument and reports no success.
    calls.context.writeLimit = 8
    XCTAssertEqual(invoke(TarwinCall.timeRealtimeDetails, [0x1000]).code, 1)
    calls.context.writeLimit = .max
    XCTAssertEqual(invoke(TarwinCall.timeRealtimeDetails, [0x1000]).status, 0)
    let m = calls.context.memory
    func word(_ at: Int) -> UInt64 {
      var value: UInt64 = 0
      for i in 0..<8 { value |= UInt64(m[at + i]) << (8 * i) }
      return value
    }
    XCTAssertEqual(word(0), UInt64(bitPattern: -42))
    XCTAssertEqual(word(8), 1)
    XCTAssertEqual(word(16), 777)
    XCTAssertEqual(word(24), 250)
    for i in 9..<16 { XCTAssertEqual(m[i], 0) }
    XCTAssertEqual(word(69), UInt64(bitPattern: -42))
    XCTAssertEqual(m[77], 1)
    for i in 78..<85 { XCTAssertEqual(m[i], 0) }
    XCTAssertEqual(word(85), 777)
    XCTAssertEqual(word(93), 250)
    // Unknown numbers never reach the clock.
    XCTAssertEqual(invoke(TarwinCall.timeRead, [0]).code, 10)
  }
  /// A kernel whose thread-pointer register cannot hold a value refuses it:
  /// the call fails and the register keeps what it had.
  func testThreadSetTlsBaseRefusesWhatTheRegisterCannotHold() {
    struct Context: ThreadControlContext {
      var base: UInt64 = 0x1000
      mutating func yieldNow() {}
      mutating func sleep(until deadline: UInt64) -> Bool { true }
      func tlsBase() -> UInt64 { base }
      mutating func setTlsBase(_ value: UInt64) { _ = replaceTlsBase(value) }
      mutating func replaceTlsBase(_ value: UInt64) -> Bool {
        guard value < 1 << 47 else { return false }
        base = value
        return true
      }
    }
    var calls = ThreadControlCalls(context: Context())
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { calls.invoke(number: number, words: $0) }
    }
    XCTAssertEqual(invoke(TarwinCall.threadSetTlsBase, [0x7000]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.threadSetTlsBase, [1 << 47]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.threadTlsBase, []).first, 0x7000)
  }

  func testThreadControlArityDelegationAndCancellation() {
    final class Context: ThreadControlContext {
      var yields = 0
      var sleeps: [UInt64] = []
      var sleepResult = true
      var base: UInt64 = 0x777000
      func yieldNow() { yields += 1 }
      func sleep(until deadline: UInt64) -> Bool {
        sleeps.append(deadline)
        return sleepResult
      }
      func tlsBase() -> UInt64 { base }
      func setTlsBase(_ value: UInt64) { base = value }
    }
    var calls = ThreadControlCalls(context: Context())
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { calls.invoke(number: number, words: $0) }
    }
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.threadYield), 0)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.threadSleep), 1)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.threadTlsBase), 0)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.threadSetTlsBase), 1)
    XCTAssertNil(calls.argumentCount(for: TarwinCall.threadKill))

    // Extra words are rejected everywhere; nothing reaches the context.
    XCTAssertEqual(invoke(TarwinCall.threadYield, [1]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.threadTlsBase, [1]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.threadSleep, []).code, 1)
    XCTAssertEqual(invoke(TarwinCall.threadSetTlsBase, []).code, 1)
    XCTAssertEqual(calls.context.yields, 0)
    XCTAssertTrue(calls.context.sleeps.isEmpty)

    // yield delegates and returns success.
    XCTAssertEqual(invoke(TarwinCall.threadYield, []).status, 0)
    XCTAssertEqual(calls.context.yields, 1)

    // sleep passes the deadline through; a cancelled sleep is Cancelled.
    XCTAssertEqual(invoke(TarwinCall.threadSleep, [.max]).status, 0)
    XCTAssertEqual(calls.context.sleeps, [.max])
    calls.context.sleepResult = false
    XCTAssertEqual(invoke(TarwinCall.threadSleep, [50]).code, 26)

    // tlsBase reads, setTlsBase writes, and the value is never interpreted:
    // zero and unaligned values pass straight through.
    let read = invoke(TarwinCall.threadTlsBase, [])
    XCTAssertEqual(read.status, 0)
    XCTAssertEqual(read.first, 0x777000)
    XCTAssertEqual(invoke(TarwinCall.threadSetTlsBase, [3]).status, 0)
    XCTAssertEqual(calls.context.base, 3)
    XCTAssertEqual(invoke(TarwinCall.threadSetTlsBase, [0]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.threadTlsBase, []).first, 0)

    // Unknown numbers are Unsupported.
    XCTAssertEqual(invoke(TarwinCall.threadKill, []).code, 10)
  }
  func testThreadManagementWireValidationRightsAndOutcomeMapping() {
    final class Context: ThreadManagementContext {
      var operations: [(UInt64, UInt64, ThreadOperation)] = []
      var next: ThreadApplyLookup = .applied(.ok)
      func applyThread(named: UInt64, need: UInt64, operation: ThreadOperation) -> ThreadApplyLookup {
        operations.append((named, need, operation))
        return next
      }
    }
    var calls = ThreadManagementCalls(context: Context())
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { calls.invoke(number: number, words: $0) }
    }
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.threadSetQos), 2)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.threadSetRealtime), 4)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.threadKill), 1)
    XCTAssertNil(calls.argumentCount(for: TarwinCall.threadId))

    // Wire shape and value validation happen before any delegation.
    XCTAssertEqual(invoke(TarwinCall.threadSetQos, [7]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.threadSetQos, [7, 6]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.threadSetQos, [7, UInt64(UInt32.max) + 1]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.threadSetRealtime, [7, 1, 1]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.threadSetRealtime, [7, 0, 0, 0]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.threadSetRealtime, [7, 10, 11, 11]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.threadSetRealtime, [7, 10, 9, 11]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.threadKill, []).code, 1)
    XCTAssertTrue(calls.context.operations.isEmpty)

    // Valid shapes pass through with Manage required, verbatim.
    XCTAssertEqual(invoke(TarwinCall.threadSetQos, [7, 5]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.threadSetRealtime, [9, 100, 40, 60]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.threadSetRealtime, [9, 100, 0, 100]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.threadKill, [11]).status, 0)
    XCTAssertEqual(calls.context.operations.count, 4)
    XCTAssertEqual(calls.context.operations[0].0, 7)
    XCTAssertEqual(calls.context.operations[0].1, TarwinRights.manage)
    XCTAssertEqual(calls.context.operations[0].2, .setQos(5))
    XCTAssertEqual(calls.context.operations[1].2, .setRealtime(period: 100, computation: 40, constraint: 60))
    XCTAssertEqual(calls.context.operations[2].2, .setRealtime(period: 100, computation: 0, constraint: 100))
    XCTAssertEqual(calls.context.operations[3].2, .kill)

    // Every boundary outcome maps to its wire error.
    for (lookup, code) in [
      (ThreadApplyLookup.applied(.denied), UInt32(4)),
      (ThreadApplyLookup.applied(.notEntitled), UInt32(5)),
      (.applied(.badState), 23),
      (.applied(.unsupported), 10),
      (.invalidHandle, 2),
      (.wrongType, 3),
      (.accessDenied, 4),
    ] {
      calls.context.next = lookup
      XCTAssertEqual(invoke(TarwinCall.threadKill, [11]).code, code)
    }
    // Unknown numbers are Unsupported.
    XCTAssertEqual(invoke(TarwinCall.threadId, [7]).code, 10)
  }
  func testLogWriteValidationCapsFaultsAndPassThrough() {
    final class Context: LogCallContext {
      let userRange: Range<UInt64> = 0x1000..<0x20000
      var memory = [UInt8](repeating: 0, count: 0x10000)
      var faultAt: UInt64? = nil
      var records: [(UInt32, [UInt8], [UInt8], [UInt8])] = []
      func readBytes(from address: UInt64, into bytes: UnsafeMutableRawBufferPointer) -> Bool {
        if let faultAt, address + UInt64(bytes.count) > faultAt { return false }
        let offset = Int(address - userRange.lowerBound)
        for i in 0..<bytes.count { bytes[i] = memory[offset + i] }
        return true
      }
      func appendRecord(
        level: UInt32, subsystem: UnsafeRawBufferPointer, category: UnsafeRawBufferPointer,
        message: UnsafeRawBufferPointer
      ) {
        records.append((level, Array(subsystem), Array(category), Array(message)))
      }
    }
    var calls = LogCalls(context: Context())
    func invoke(_ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { calls.invoke(number: TarwinCall.logWrite, words: $0) }
    }
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.logWrite), 7)
    XCTAssertNil(calls.argumentCount(for: TarwinCall.traceBegin))
    // Seed user memory: subsystem at 0x1000, category at 0x1100, message at 0x1200.
    calls.context.memory.replaceSubrange(0..<3, with: [UInt8](repeating: 65, count: 3))
    calls.context.memory.replaceSubrange(0x100..<0x102, with: [UInt8](repeating: 66, count: 2))
    calls.context.memory.replaceSubrange(0x200..<0x205, with: [UInt8](repeating: 67, count: 5))
    let valid: [UInt64] = [3, 0x1000, 3, 0x1100, 2, 0x1200, 5]

    // Arity, level range, size caps and user-range are rejected before any copy.
    XCTAssertEqual(invoke([3]).code, 1)
    XCTAssertEqual(invoke([7, 0x1000, 3, 0x1100, 2, 0x1200, 5]).code, 1)
    XCTAssertEqual(invoke([3, 0x1000, 65, 0x1100, 2, 0x1200, 5]).code, 8)
    XCTAssertEqual(invoke([3, 0x1000, 3, 0x1100, 65, 0x1200, 5]).code, 8)
    XCTAssertEqual(invoke([3, 0x1000, 3, 0x1100, 2, 0x1200, 4097]).code, 1)
    XCTAssertEqual(invoke([3, 0x800, 3, 0x1100, 2, 0x1200, 5]).code, 1)
    XCTAssertEqual(invoke([3, 0x1FFF0, 64, 0x1100, 2, 0x1200, 5]).code, 1)
    XCTAssertTrue(calls.context.records.isEmpty)

    // A faulting read is InvalidArgument even when the range is valid.
    calls.context.faultAt = 0x1204
    XCTAssertEqual(invoke(valid).code, 1)
    calls.context.faultAt = nil

    // The valid record passes through verbatim.
    XCTAssertEqual(invoke(valid).status, 0)
    XCTAssertEqual(calls.context.records.count, 1)
    let record = calls.context.records[0]
    XCTAssertEqual(record.0, 3)
    XCTAssertEqual(record.1, [65, 65, 65])
    XCTAssertEqual(record.2, [66, 66])
    XCTAssertEqual(record.3, [67, 67, 67, 67, 67])

    // Empty fields are accepted, including a zero-length message at the edge
    // of the user range, and maximum-length fields fit exactly.
    XCTAssertEqual(invoke([0, 0x1000, 0, 0x1100, 0, 0x20000, 0]).status, 0)
    XCTAssertEqual(invoke([6, 0x1000, 64, 0x1100, 64, 0x1200, 4096]).status, 0)
    XCTAssertEqual(calls.context.records.count, 3)
    XCTAssertTrue(calls.context.records[1].1.isEmpty)
    XCTAssertTrue(calls.context.records[1].3.isEmpty)
    XCTAssertEqual(calls.context.records[2].1.count, 64)
    XCTAssertEqual(calls.context.records[2].3.count, 4096)

    // x64 has six argument registers, so Log.write's last two words arrive
    // in the Appendix A.3 block named by the last register. The dispatcher's
    // copy reaches the same fault-recoverable user memory as the record.
    let tailAt = UInt64(0x1400)
    for (index, word) in [UInt64(0x1200), UInt64(5)].enumerated() {
      for byte in 0..<8 {
        calls.context.memory[0x400 + index * 8 + byte] =
          UInt8(truncatingIfNeeded: word >> (byte * 8))
      }
    }
    let registers = CallRegisters(3, 0x1000, 3, 0x1100, 2, tailAt)
    var scratch = [UInt64](repeating: 0, count: 7)
    let dispatched = scratch.withUnsafeMutableBufferPointer { storage in
      dispatchCall(
        isa: .x64, savedPC: 0x1002, libraryCode: 0x1000..<0x2000,
        userRange: calls.context.userRange, number: TarwinCall.logWrite,
        registers: registers, scratch: storage, provider: &calls)
    }
    guard case .returned(let tailResult) = dispatched else {
      return XCTFail("the x64 log write returns")
    }
    XCTAssertEqual(tailResult.status, 0)
    XCTAssertEqual(calls.context.records.count, 4)
    XCTAssertEqual(calls.context.records[3].3, [67, 67, 67, 67, 67])

    // A fault inside the argument block refuses the call before invocation:
    // no partial tail reaches the record path.
    calls.context.faultAt = tailAt + 1
    let faulted = scratch.withUnsafeMutableBufferPointer { storage in
      dispatchCall(
        isa: .x64, savedPC: 0x1002, libraryCode: 0x1000..<0x2000,
        userRange: calls.context.userRange, number: TarwinCall.logWrite,
        registers: registers, scratch: storage, provider: &calls)
    }
    guard case .returned(let faultResult) = faulted else {
      return XCTFail("the faulting x64 log write returns")
    }
    XCTAssertEqual(faultResult.code, 1)
    XCTAssertEqual(calls.context.records.count, 4)
    calls.context.faultAt = nil

    // Unknown numbers are Unsupported.
    XCTAssertEqual(
      [UInt64(0)].withUnsafeBufferPointer {
        calls.invoke(number: TarwinCall.traceBegin, words: $0)
      }.code, 10)
  }
  func testThreadExitArityAndCodePassThrough() {
    final class Context: ThreadExitContext {
      var exits: [Int64] = []
      func exitCurrentThread(code: Int64) { exits.append(code) }
    }
    var calls = ThreadExitCalls(context: Context())
    func invoke(_ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { calls.invoke(number: TarwinCall.threadExit, words: $0) }
    }
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.threadExit), 1)
    XCTAssertNil(calls.argumentCount(for: TarwinCall.threadKill))
    XCTAssertEqual(invoke([]).code, 1)
    XCTAssertEqual(invoke([1, 2]).code, 1)
    XCTAssertTrue(calls.context.exits.isEmpty)
    // The code is a bit-pattern pass-through, including negative values.
    XCTAssertEqual(invoke([UInt64(bitPattern: Int64(-1))]).status, 0)
    XCTAssertEqual(invoke([42]).status, 0)
    XCTAssertEqual(calls.context.exits, [-1, 42])
    XCTAssertEqual(
      [UInt64(0)].withUnsafeBufferPointer {
        calls.invoke(number: TarwinCall.threadKill, words: $0)
      }.code, 10)
  }

  func testCrashReporterArityAndOutcomeMapping() {
    final class Context: CrashReporterContext {
      var names: [UInt64] = []
      var next: CrashReporterLookup = .registered
      func registerCrashReporter(named: UInt64) -> CrashReporterLookup {
        names.append(named)
        return next
      }
    }
    var calls = CrashReporterCalls(context: Context())
    func invoke(_ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { calls.invoke(number: TarwinCall.crashSetReporter, words: $0) }
    }
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.crashSetReporter), 1)
    XCTAssertNil(calls.argumentCount(for: TarwinCall.debugBreak))
    XCTAssertEqual(invoke([]).code, 1)
    XCTAssertEqual(invoke([1, 2]).code, 1)
    XCTAssertTrue(calls.context.names.isEmpty)
    XCTAssertEqual(invoke([77]).status, 0)
    XCTAssertEqual(calls.context.names, [77])
    for (lookup, code) in [
      (CrashReporterLookup.notEntitled, UInt32(5)),
      (.accessDenied, 4),
      (.invalidHandle, 2),
      (.wrongType, 3),
      (.badState, 23),
      (.outOfMemory, 30),
    ] {
      calls.context.next = lookup
      XCTAssertEqual(invoke([77]).code, code)
    }
    XCTAssertEqual(
      [UInt64(0)].withUnsafeBufferPointer {
        calls.invoke(number: TarwinCall.debugBreak, words: $0)
      }.code, 10)
  }
  func testTraceCallsValidationCapsEnabledGatingAndPassThrough() {
    final class Context: TraceCallContext {
      let userRange: Range<UInt64> = 0x1000..<0x20000
      var memory = [UInt8](repeating: 0, count: 0x10000)
      var faultAt: UInt64? = nil
      var enabled = true
      var events: [String] = []
      func readBytes(from address: UInt64, into bytes: UnsafeMutableRawBufferPointer) -> Bool {
        if let faultAt, address + UInt64(bytes.count) > faultAt { return false }
        let offset = Int(address - userRange.lowerBound)
        for i in 0..<bytes.count { bytes[i] = memory[offset + i] }
        return true
      }
      func categoryEnabled(_ category: UnsafeRawBufferPointer) -> Bool { enabled }
      func recordBegin(category: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer, args: UnsafeRawBufferPointer) {
        events.append("begin:\(Array(category)):\(Array(name)):\(Array(args))")
      }
      func recordEnd(category: UnsafeRawBufferPointer) {
        events.append("end:\(Array(category))")
      }
      func recordInstant(category: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer, args: UnsafeRawBufferPointer) {
        events.append("instant:\(Array(category)):\(Array(name)):\(Array(args))")
      }
      func recordCounter(category: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer, value: Int64) {
        events.append("counter:\(Array(category)):\(Array(name)):\(value)")
      }
      func recordFlow(category: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer, flowId: UInt64, phase: UInt32) {
        events.append("flow:\(Array(category)):\(Array(name)):\(flowId):\(phase)")
      }
    }
    var calls = TraceCalls(context: Context())
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { calls.invoke(number: number, words: $0) }
    }
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.traceEnabled), 2)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.traceBegin), 6)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.traceEnd), 2)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.traceInstant), 6)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.traceCounter), 5)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.traceFlow), 6)
    XCTAssertNil(calls.argumentCount(for: TarwinCall.traceEnabled + 99))
    // Seed: category "ca" at 0x1000, name "nm" at 0x1100, args at 0x1200.
    calls.context.memory.replaceSubrange(0..<2, with: [99, 97])
    calls.context.memory.replaceSubrange(0x100..<0x102, with: [110, 109])
    calls.context.memory.replaceSubrange(0x200..<0x203, with: [1, 2, 3])

    // Arity and field validation before copies.
    XCTAssertEqual(invoke(TarwinCall.traceEnabled, [0x1000]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.traceEnabled, [0x1000, 65]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.traceEnabled, [0x800, 2]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.traceBegin, [0x1000, 2, 0x1100, 129, 0x1200, 3]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.traceBegin, [0x1000, 2, 0x1100, 2, 0x1200, 4097]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.traceFlow, [0x1000, 2, 0x1100, 2, 7, 3]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.traceCounter, [0x1000, 2, 0x1100]).code, 1)
    XCTAssertTrue(calls.context.events.isEmpty)

    // Faulting copies are invalid even for events that would be dropped.
    calls.context.enabled = false
    calls.context.faultAt = 0x1202
    XCTAssertEqual(invoke(TarwinCall.traceBegin, [0x1000, 2, 0x1100, 2, 0x1200, 3]).code, 1)
    calls.context.faultAt = nil
    // Disabled categories drop every event without error.
    XCTAssertEqual(invoke(TarwinCall.traceBegin, [0x1000, 2, 0x1100, 2, 0x1200, 3]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.traceEnd, [0x1000, 2]).status, 0)
    XCTAssertTrue(calls.context.events.isEmpty)
    // Enabled probe reports the bitmap.
    XCTAssertEqual(invoke(TarwinCall.traceEnabled, [0x1000, 2]).first, 0)
    calls.context.enabled = true
    XCTAssertEqual(invoke(TarwinCall.traceEnabled, [0x1000, 2]).first, 1)

    // The kernel validates the copied string snapshots themselves: malformed
    // UTF-8 cannot enter an enabled or disabled trace ring even if the user
    // bytes raced LibTessera's earlier validation.
    calls.context.memory[0] = 0xed
    calls.context.memory[1] = 0xa0
    XCTAssertEqual(invoke(TarwinCall.traceEnabled, [0x1000, 2]).code, 1)
    calls.context.enabled = false
    XCTAssertEqual(invoke(TarwinCall.traceEnd, [0x1000, 2]).code, 1)
    calls.context.memory[0] = 99
    calls.context.memory[1] = 97
    calls.context.memory[0x100] = 0xc0
    calls.context.memory[0x101] = 0x80
    XCTAssertEqual(invoke(TarwinCall.traceCounter, [0x1000, 2, 0x1100, 2, 1]).code, 1)
    calls.context.memory[0x100] = 110
    calls.context.memory[0x101] = 109
    calls.context.enabled = true
    XCTAssertTrue(calls.context.events.isEmpty)

    // Enabled events pass through verbatim.
    XCTAssertEqual(invoke(TarwinCall.traceBegin, [0x1000, 2, 0x1100, 2, 0x1200, 3]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.traceEnd, [0x1000, 2]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.traceInstant, [0x1000, 2, 0x1100, 2, 0x1200, 0]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.traceCounter, [0x1000, 2, 0x1100, 2, UInt64(bitPattern: Int64(-5))]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.traceFlow, [0x1000, 2, 0x1100, 2, 7, 2]).status, 0)
    XCTAssertEqual(calls.context.events, [
      "begin:[99, 97]:[110, 109]:[1, 2, 3]",
      "end:[99, 97]",
      "instant:[99, 97]:[110, 109]:[]",
      "counter:[99, 97]:[110, 109]:-5",
      "flow:[99, 97]:[110, 109]:7:2",
    ])
    // The Appendix A.3 tail hook uses the same fault-recoverable byte copy
    // as payload fields and writes exact machine words into dispatcher
    // scratch. Present reference architectures carry these arities directly,
    // but the provider must stay correct for a narrower entry contract.
    calls.context.memory.replaceSubrange(0x300..<0x310, with: [
      0x78, 0x56, 0x34, 0x12, 0, 0, 0, 0,
      0xef, 0xcd, 0xab, 0x89, 0x67, 0x45, 0x23, 0x01,
    ])
    var tail = [UInt64](repeating: 0, count: 2)
    let copiedTail = tail.withUnsafeMutableBufferPointer {
      calls.copyUserWords(from: 0x1300, into: $0)
    }
    XCTAssertTrue(copiedTail)
    XCTAssertEqual(tail, [0x1234_5678, 0x0123_4567_89ab_cdef])
    calls.context.faultAt = 0x1308
    let refusedTail = tail.withUnsafeMutableBufferPointer {
      calls.copyUserWords(from: 0x1300, into: $0)
    }
    XCTAssertFalse(refusedTail)
    calls.context.faultAt = nil

    // Unknown numbers are Unsupported.
    XCTAssertEqual(invoke(TarwinCall.logWrite, [0x1000, 2]).code, 10)
  }
  func testPowerCallsValidationWireAndOutcomeMapping() {
    final class Context: PowerCallContext {
      let userRange: Range<UInt64> = 0x1000..<0x20000
      var memory = [UInt8](repeating: 0, count: 0x10000)
      var faultAt: UInt64? = nil
      var outcome: PowerOutcome = .ok(0)
      var acquisitions: [(UInt32, Range<UInt64>, UInt64, UInt64, UInt64)] = []
      var wakes: [(UInt64, UInt64, UInt64, UInt64)] = []
      func writeBytes(to address: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
        let offset = Int(address - userRange.lowerBound)
        for i in 0..<bytes.count { memory[offset + i] = bytes[i] }
        return true
      }
      func copyPowerInfo(into bytes: UnsafeMutableRawBufferPointer) {
        XCTAssertEqual(bytes.count, 64)
        for i in 0..<64 { bytes[i] = UInt8(i) }
      }
      func acquireWakeLock(
        kind: UInt32, reason: Range<UInt64>, timeout: UInt64, port: UInt64, key: UInt64
      ) -> PowerOutcome {
        acquisitions.append((kind, reason, timeout, port, key))
        return outcome
      }
      func scheduleWake(deadline: UInt64, tolerance: UInt64, port: UInt64, key: UInt64) -> PowerOutcome {
        wakes.append((deadline, tolerance, port, key))
        return outcome
      }
    }
    var calls = PowerCalls(context: Context())
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { calls.invoke(number: number, words: $0) }
    }
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.powerRead), 1)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.wakeLockAcquire), 6)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.powerScheduleWake), 4)
    XCTAssertNil(calls.argumentCount(for: TarwinCall.powerRead + 99))

    // powerRead: byte-granular range, then a verbatim 64-byte snapshot.
    XCTAssertEqual(invoke(TarwinCall.powerRead, []).code, 1)
    XCTAssertEqual(invoke(TarwinCall.powerRead, [0x800]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.powerRead, [0x1FFC0 + 8]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.powerRead, [0x1000]).status, 0)
    for i in 0..<64 { XCTAssertEqual(calls.context.memory[i], UInt8(i)) }
    XCTAssertEqual(invoke(TarwinCall.powerRead, [0x1101]).status, 0)
    for i in 0..<64 { XCTAssertEqual(calls.context.memory[0x101 + i], UInt8(i)) }

    // wakeLockAcquire: kind range, reason cap and range, fault handling.
    XCTAssertEqual(invoke(TarwinCall.wakeLockAcquire, [4, 0x1000, 2, 0, 9, 5]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.wakeLockAcquire, [0, 0x1000, 65, 0, 9, 5]).code, 8)
    XCTAssertEqual(invoke(TarwinCall.wakeLockAcquire, [0, 0x800, 2, 0, 9, 5]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.wakeLockAcquire, [0, 0x1000]).code, 1)
    calls.context.memory.replaceSubrange(0..<2, with: [82, 76])
    // The reason span reaches the boundary verbatim: copying it is the
    // boundary's job, after port and entitlement validation.
    XCTAssertTrue(calls.context.acquisitions.isEmpty)
    calls.context.outcome = .ok(42)
    XCTAssertEqual(invoke(TarwinCall.wakeLockAcquire, [1, 0x1000, 2, 100, 9, 5]).first, 42)
    XCTAssertEqual(invoke(TarwinCall.wakeLockAcquire, [3, 0x1000, 0, 0, 9, 5]).status, 0)
    XCTAssertEqual(calls.context.acquisitions.count, 2)
    XCTAssertEqual(calls.context.acquisitions[0].0, 1)
    XCTAssertEqual(calls.context.acquisitions[0].1, 0x1000..<0x1002)
    XCTAssertEqual(calls.context.acquisitions[0].2, 100)
    XCTAssertEqual(calls.context.acquisitions[0].3, 9)
    XCTAssertEqual(calls.context.acquisitions[0].4, 5)
    XCTAssertEqual(calls.context.acquisitions[1].1, 0x1000..<0x1000)

    // scheduleWake passes through verbatim; every outcome maps.
    XCTAssertEqual(invoke(TarwinCall.powerScheduleWake, [1, 2]).code, 1)
    calls.context.outcome = .ok(0)
    XCTAssertEqual(invoke(TarwinCall.powerScheduleWake, [1000, 50, 9, 7]).status, 0)
    XCTAssertEqual(calls.context.wakes.count, 1)
    XCTAssertEqual(calls.context.wakes[0].0, 1000)
    XCTAssertEqual(calls.context.wakes[0].1, 50)
    XCTAssertEqual(calls.context.wakes[0].2, 9)
    XCTAssertEqual(calls.context.wakes[0].3, 7)
    for (outcome, code) in [
      (PowerOutcome.notEntitled, UInt32(5)),
      (.accessDenied, 4),
      (.invalidHandle, 2),
      (.wrongType, 3),
      (.limit, 33),
    ] {
      calls.context.outcome = outcome
      XCTAssertEqual(invoke(TarwinCall.powerScheduleWake, [1000, 50, 9, 7]).code, code)
    }
    // Unknown numbers are Unsupported.
    XCTAssertEqual(invoke(TarwinCall.powerRead + 99, [0x1000]).code, 10)
  }
  func testSystemInfoTopicVersionBufferAndWire() {
    final class Context: SystemInfoContext {
      let userRange: Range<UInt64> = 0x1000..<0x20000
      var memory = [UInt8](repeating: 0, count: 0x1F000)
      var faultAt: UInt64? = nil
      var copied: [(UInt32, UInt32, Int)] = []
      func writeBytes(to address: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
        if let faultAt, address + UInt64(bytes.count) > faultAt { return false }
        let offset = Int(address - userRange.lowerBound)
        for i in 0..<bytes.count { memory[offset + i] = bytes[i] }
        return true
      }
      func copyInfo(topic: UInt32, version: UInt32, into bytes: UnsafeMutableRawBufferPointer) {
        copied.append((topic, version, bytes.count))
        for i in 0..<bytes.count { bytes[i] = UInt8(truncatingIfNeeded: i &+ Int(topic) &+ 1) }
      }
    }
    var calls = SystemInfoCalls(context: Context())
    func invoke(_ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { calls.invoke(number: TarwinCall.systemInfo, words: $0) }
    }
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.systemInfo), 4)
    XCTAssertNil(calls.argumentCount(for: TarwinCall.systemInfo + 1))

    // Wire validation: arity, topic range, version must be exactly 1.
    XCTAssertEqual(invoke([]).code, 1)
    XCTAssertEqual(invoke([6, 1, 0x1000, 32]).code, 1)
    XCTAssertEqual(invoke([0, 0, 0x1000, 32]).code, 1)
    XCTAssertEqual(invoke([0, 2, 0x1000, 32]).code, 1)
    XCTAssertTrue(calls.context.copied.isEmpty)

    // Buffer range validation uses the smaller of available/required.
    XCTAssertEqual(invoke([0, 1, 0x800, 32]).code, 1)
    XCTAssertEqual(invoke([1, 1, 0x1FFF0, 64]).code, 1)
    XCTAssertTrue(calls.context.copied.isEmpty)

    // Undersized buffer: no write, error 7 carrying the required size, and
    // nothing copied to user memory even though the topic was produced.
    let small = invoke([1, 1, 0x1000, 32])
    XCTAssertEqual(small.code, 7)
    XCTAssertEqual(small.detail, 64)
    for i in 0..<32 { XCTAssertEqual(calls.context.memory[i], 0) }

    // Each topic reports its spec size and the produced bytes pass through.
    for (topic, size) in [(UInt64(0), 32), (1, 64), (2, 32), (3, 32), (4, 96), (5, 32)] {
      let r = invoke([topic, 1, 0x1000, UInt64(size)])
      XCTAssertEqual(r.status, 0)
      XCTAssertEqual(r.first, UInt64(size))
      XCTAssertEqual(calls.context.memory[0], UInt8(truncatingIfNeeded: topic &+ 1))
    }
    XCTAssertEqual(calls.context.copied.count, 7)
    XCTAssertEqual(calls.context.copied[6].0, 5)
    XCTAssertEqual(calls.context.copied[6].1, 1)
    XCTAssertEqual(calls.context.copied[6].2, 32)

    // A faulting write is InvalidArgument.
    calls.context.faultAt = 0x1008
    XCTAssertEqual(invoke([0, 1, 0x1000, 32]).code, 1)
    calls.context.faultAt = nil
    // Exactly-sized buffers at the edge of user memory fit.
    XCTAssertEqual(invoke([4, 1, 0x20000 - 96, 96]).status, 0)
    // Unknown numbers are Unsupported.
    XCTAssertEqual(
      [UInt64(0)].withUnsafeBufferPointer {
        calls.invoke(number: TarwinCall.powerRead, words: $0)
      }.code, 10)
  }
  func testThreadSpawnWireValidationAndOutcomeMapping() {
    final class Context: ThreadSpawnContext {
      let userRange: Range<UInt64> = 0x1000..<0x10000
      var memory = [UInt8](repeating: 0, count: 0xF000)
      var faultReads = false
      var outcome: ThreadSpawnOutcome = .spawned(77)
      var calls: [(UInt64, UInt64, UInt64, UInt64, UInt32, Bool, String)] = []
      func readBytes(from address: UInt64, into bytes: UnsafeMutableRawBufferPointer) -> Bool {
        if faultReads { return false }
        let offset = Int(address - userRange.lowerBound)
        for i in 0..<bytes.count { bytes[i] = memory[offset + i] }
        return true
      }
      func spawn(
        entry: UInt64, argument: UInt64, stackSize: UInt64, guardSize: UInt64,
        qos: UInt32, detached: Bool, name: UnsafeRawBufferPointer
      ) -> ThreadSpawnOutcome {
        calls.append((entry, argument, stackSize, guardSize, qos, detached,
          String(decoding: UnsafeBufferPointer(
            start: name.baseAddress?.assumingMemoryBound(to: UInt8.self), count: name.count), as: UTF8.self)))
        return outcome
      }
      func writeOptions(
        stackSize: UInt64 = 0, guardSize: UInt64 = 0, qos: UInt32 = 2, flags: UInt32 = 0,
        nameAddress: UInt64 = 0x2000, nameCount: UInt64 = 4, at address: UInt64 = 0x1000
      ) {
        let offset = Int(address - userRange.lowerBound)
        var fields: (UInt64, UInt64, UInt64, UInt64, UInt64) =
          (stackSize, guardSize, UInt64(qos) | UInt64(flags) << 32, nameAddress, nameCount)
        withUnsafeBytes(of: &fields) { raw in
          for i in 0..<40 { memory[offset + i] = raw[i] }
        }
        let nameOffset = Int(0x2000 - userRange.lowerBound)
        for (i, b) in "main".utf8.enumerated() { memory[nameOffset + i] = b }
      }
    }
    var calls = ThreadSpawnCalls(context: Context())
    calls.context.writeOptions()
    func invoke(_ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { calls.invoke(number: TarwinCall.threadSpawn, words: $0) }
    }
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.threadSpawn), 3)
    XCTAssertNil(calls.argumentCount(for: TarwinCall.threadSpawn + 1))

    // Arity, null entry, options range, and copy faults are InvalidArgument.
    XCTAssertEqual(invoke([]).code, 1)
    XCTAssertEqual(invoke([0, 0, 0x1000]).code, 1)
    XCTAssertEqual(invoke([0x4000, 9, 0x800]).code, 1)
    XCTAssertEqual(invoke([0x4000, 9, 0xFFF0]).code, 1)
    calls.context.faultReads = true
    XCTAssertEqual(invoke([0x4000, 9, 0x1000]).code, 1)
    calls.context.faultReads = false
    XCTAssertTrue(calls.context.calls.isEmpty)

    // qos and flags validation.
    calls.context.writeOptions(qos: 6)
    XCTAssertEqual(invoke([0x4000, 9, 0x1000]).code, 1)
    calls.context.writeOptions(flags: 2)
    XCTAssertEqual(invoke([0x4000, 9, 0x1000]).code, 1)
    calls.context.writeOptions(nameCount: 65)
    XCTAssertEqual(invoke([0x4000, 9, 0x1000]).code, 8)
    calls.context.writeOptions(nameAddress: 0xFFF8, nameCount: 9)
    XCTAssertEqual(invoke([0x4000, 9, 0x1000]).code, 1)
    XCTAssertTrue(calls.context.calls.isEmpty)

    // A valid spawn passes every field through, including the name bytes.
    calls.context.writeOptions(stackSize: 65536, guardSize: 16384, qos: 4)
    let r = invoke([0x4000, 9, 0x1000])
    XCTAssertEqual(r.status, 0)
    XCTAssertEqual(r.first, 77)
    XCTAssertEqual(calls.context.calls.count, 1)
    let got = calls.context.calls[0]
    XCTAssertEqual(got.0, 0x4000)
    XCTAssertEqual(got.1, 9)
    XCTAssertEqual(got.2, 65536)
    XCTAssertEqual(got.3, 16384)
    XCTAssertEqual(got.4, 4)
    XCTAssertFalse(got.5)
    XCTAssertEqual(got.6, "main")

    // DETACHED and an empty name are valid.
    calls.context.writeOptions(flags: 1, nameCount: 0)
    XCTAssertEqual(invoke([0x4000, 0, 0x1000]).first, 77)
    XCTAssertTrue(calls.context.calls[1].5)
    XCTAssertEqual(calls.context.calls[1].6, "")

    // Outcome mapping: quota, memory, entitlement.
    calls.context.outcome = .quotaExceeded
    XCTAssertEqual(invoke([0x4000, 0, 0x1000]).code, 32)
    calls.context.outcome = .outOfMemory
    XCTAssertEqual(invoke([0x4000, 0, 0x1000]).code, 30)
    calls.context.outcome = .notEntitled
    XCTAssertEqual(invoke([0x4000, 0, 0x1000]).code, 5)
    calls.context.outcome = .unsupported
    XCTAssertEqual(invoke([0x4000, 0, 0x1000]).code, 10)
    calls.context.outcome = .invalidArgument
    XCTAssertEqual(invoke([0x4000, 0, 0x1000]).code, 1)
    // Unknown numbers are Unsupported.
    XCTAssertEqual(
      [UInt64(0)].withUnsafeBufferPointer {
        calls.invoke(number: TarwinCall.threadYield, words: $0)
      }.code, 10)
  }
  func testProcessLaunchWirePreflightAndOutcomeMapping() {
    final class Context: ProcessLaunchContext {
      let userRange: Range<UInt64> = 0x1000..<0x10000
      var memory = [UInt8](repeating: 0, count: 0xF000)
      var faultReads = false
      var preflightOutcome: ProcessLaunchOutcome? = nil
      var failingJob: UInt64?
      var jobPreflightOutcome: ProcessLaunchOutcome = .accessDenied
      var outcome: ProcessLaunchOutcome = .submitted
      var preflights: [(UInt64, UInt64, UInt64)] = []
      var launches: [(UInt64, String, UInt64, [UInt8], UInt32, UInt32, UInt64, UInt64, UInt64, UInt64)] = []
      func readBytes(from address: UInt64, into bytes: UnsafeMutableRawBufferPointer) -> Bool {
        if faultReads { return false }
        let offset = Int(address - userRange.lowerBound)
        for i in 0..<bytes.count { bytes[i] = memory[offset + i] }
        return true
      }
      func preflight(executable: UInt64, job: UInt64, port: UInt64) -> ProcessLaunchOutcome? {
        preflights.append((executable, job, port))
        if job == failingJob { return jobPreflightOutcome }
        return preflightOutcome
      }
      func launch(
        executable: UInt64, name: UnsafeRawBufferPointer, arguments: UInt64,
        initialEntries: UnsafeRawBufferPointer, initialCount: UInt32, flags: UInt32, job: UInt64,
        stackSize: UInt64, port: UInt64, key: UInt64
      ) -> ProcessLaunchOutcome {
        launches.append((executable, String(decoding: UnsafeBufferPointer(
          start: name.baseAddress?.assumingMemoryBound(to: UInt8.self), count: name.count), as: UTF8.self),
          arguments, Array(initialEntries), initialCount, flags, job, stackSize, port, key))
        return outcome
      }
      func writeEntryTag(_ tag: UInt32, index: Int) {
        let at = Int(0x3000 - userRange.lowerBound) + index * 16
        for byte in 0..<4 { memory[at + byte] = UInt8(truncatingIfNeeded: tag >> (byte * 8)) }
      }
      func writeEntries() {
        for index in 0..<256 {
          let at = Int(0x3000 - userRange.lowerBound) + index * 16
          writeEntryTag(UInt32(4096 + index), index: index)
          let handle = UInt64(0x5000 + index)
          for byte in 0..<8 {
            memory[at + 8 + byte] = UInt8(truncatingIfNeeded: handle >> (byte * 8))
          }
        }
      }
      func writeOptions(
        nameAddress: UInt64 = 0x2000, nameCount: UInt64 = 5, arguments: UInt64 = 0,
        initialHandles: UInt64 = 0x3000, initialCount: UInt32 = 2, flags: UInt32 = 0,
        job: UInt64 = 0, stackSize: UInt64 = 0, reserved: UInt64 = 0, at address: UInt64 = 0x1000
      ) {
        let offset = Int(address - userRange.lowerBound)
        var fields: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) =
          (nameAddress, nameCount, arguments, initialHandles,
           UInt64(initialCount) | UInt64(flags) << 32, job, stackSize, reserved)
        withUnsafeBytes(of: &fields) { raw in
          for i in 0..<64 { memory[offset + i] = raw[i] }
        }
        let nameOffset = Int(0x2000 - userRange.lowerBound)
        for (i, b) in "child".utf8.enumerated() { memory[nameOffset + i] = b }
      }
    }
    var calls = ProcessLaunchCalls(context: Context())
    calls.context.writeOptions()
    calls.context.writeEntries()
    func invoke(_ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { calls.invoke(number: TarwinCall.processLaunch, words: $0) }
    }
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.processLaunch), 4)
    XCTAssertNil(calls.argumentCount(for: TarwinCall.processLaunch + 1))

    // Arity and options range.
    XCTAssertEqual(invoke([]).code, 1)
    XCTAssertEqual(invoke([11, 0x800, 22, 33]).code, 1)
    XCTAssertEqual(invoke([11, 0xFFF8, 22, 33]).code, 1)
    XCTAssertTrue(calls.context.preflights.isEmpty)

    // Preflight ordering: handle failures surface before any user copy and
    // map to their own codes.
    for (failure, code) in [(ProcessLaunchOutcome.invalidHandle, UInt32(2)), (.wrongType, 3),
        (.accessDenied, 4), (.notEntitled, 5), (.notFound, 20), (.quotaExceeded, 32)] {
      calls.context.preflightOutcome = failure
      XCTAssertEqual(invoke([11, 0x1000, 22, 33]).code, code)
    }
    calls.context.preflightOutcome = nil
    XCTAssertTrue(calls.context.launches.isEmpty)
    XCTAssertEqual(calls.context.preflights.first?.0, 11)
    XCTAssertEqual(calls.context.preflights.first?.1, 0)
    XCTAssertEqual(calls.context.preflights.first?.2, 22)

    // Options validation: name cap/range, entry cap/range, flags, reserved.
    calls.context.writeOptions(nameCount: 65)
    XCTAssertEqual(invoke([11, 0x1000, 22, 33]).code, 8)
    calls.context.writeOptions(nameAddress: 0xFFF8, nameCount: 9)
    XCTAssertEqual(invoke([11, 0x1000, 22, 33]).code, 1)
    calls.context.writeOptions(initialCount: 257)
    XCTAssertEqual(invoke([11, 0x1000, 22, 33]).code, 1)
    calls.context.writeOptions(initialHandles: 0xFFF0, initialCount: 2)
    XCTAssertEqual(invoke([11, 0x1000, 22, 33]).code, 1)
    calls.context.writeOptions(flags: 8)
    XCTAssertEqual(invoke([11, 0x1000, 22, 33]).code, 1)
    calls.context.writeOptions(reserved: 1)
    XCTAssertEqual(invoke([11, 0x1000, 22, 33]).code, 1)
    calls.context.faultReads = true
    calls.context.writeOptions()
    XCTAssertEqual(invoke([11, 0x1000, 22, 33]).code, 1)
    calls.context.faultReads = false
    XCTAssertTrue(calls.context.launches.isEmpty)

    // The copied process name is UTF-8 wire input too. Validation happens
    // after handle preflight but before the launch boundary can move one of
    // the startup handles.
    calls.context.writeOptions(nameCount: 2)
    let launchNameOffset = Int(UInt64(0x2000) - calls.context.userRange.lowerBound)
    calls.context.memory[launchNameOffset] = 0xc0
    calls.context.memory[launchNameOffset + 1] = 0x80
    XCTAssertEqual(invoke([11, 0x1000, 22, 33]).code, 1)
    XCTAssertTrue(calls.context.launches.isEmpty)
    calls.context.writeOptions()

    // Startup entries that name Launcher-minted authorities are not the
    // parent's to supply: System/Presence, containers, bundle, entitlements,
    // launch information, the private parent channel, the job and the
    // executable. Reserved tags and zero are invalid as well. The provider
    // rejects the copied wire entry before the launch boundary can move its
    // handle.
    for tag in [UInt32(0), 1, 2, 3, 4, 5, 6, 7, 8, 12, 13, 14, 15, 4095] {
      calls.context.writeEntryTag(tag, index: 0)
      XCTAssertEqual(invoke([11, 0x1000, 22, 33]).code, 1)
    }
    XCTAssertTrue(calls.context.launches.isEmpty)

    // Only the standard streams in the fixed range, and application tags from
    // 4096 upward, reach the launch boundary. Force a boundary failure so each
    // positive case proves validation passed without becoming a submission.
    calls.context.outcome = .invalidArgument
    for (offset, tag) in [UInt32(9), 10, 11, 4096].enumerated() {
      calls.context.writeEntryTag(tag, index: 0)
      XCTAssertEqual(invoke([11, 0x1000, 22, 33]).code, 1)
      XCTAssertEqual(calls.context.launches.count, offset + 1)
    }
    calls.context.outcome = .submitted
    calls.context.launches.removeAll()
    calls.context.writeEntryTag(4096, index: 0)

    // A valid launch passes every field through.
    calls.context.writeOptions(arguments: 44, initialCount: 3, flags: 5, job: 55, stackSize: 65536)
    XCTAssertEqual(invoke([11, 0x1000, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.launches.count, 1)
    let got = calls.context.launches[0]
    XCTAssertEqual(got.0, 11)
    XCTAssertEqual(got.1, "child")
    XCTAssertEqual(got.2, 44)
    XCTAssertEqual(got.3.count, 48)
    XCTAssertEqual(Array(got.3[0..<4]), [0, 16, 0, 0])
    XCTAssertEqual(Array(got.3[8..<12]), [0, 80, 0, 0])
    XCTAssertEqual(Array(got.3[16..<20]), [1, 16, 0, 0])
    XCTAssertEqual(got.4, 3)
    XCTAssertEqual(got.5, 5)
    XCTAssertEqual(got.6, 55)
    XCTAssertEqual(got.7, 65536)
    XCTAssertEqual(got.8, 22)
    XCTAssertEqual(got.9, 33)

    // The copied job handle is proved before the launch boundary can consume
    // startup handles. The first preflight cannot know it (job 0 means the
    // caller's own job); the second must name the exact copied handle.
    calls.context.failingJob = 55
    calls.context.jobPreflightOutcome = .accessDenied
    let launchesBeforeDeniedJob = calls.context.launches.count
    let preflightsBeforeDeniedJob = calls.context.preflights.count
    XCTAssertEqual(invoke([11, 0x1000, 22, 33]).code, 4)
    XCTAssertEqual(calls.context.launches.count, launchesBeforeDeniedJob)
    XCTAssertEqual(calls.context.preflights.count, preflightsBeforeDeniedJob + 2)
    XCTAssertEqual(calls.context.preflights[preflightsBeforeDeniedJob].1, 0)
    XCTAssertEqual(calls.context.preflights[preflightsBeforeDeniedJob + 1].1, 55)
    calls.context.failingJob = nil

    // Outcome mapping for failures the boundary finds after validation.
    for (failure, code) in [(ProcessLaunchOutcome.invalidArgument, UInt32(1)), (.invalidHandle, 2),
        (.wrongType, 3), (.accessDenied, 4), (.notEntitled, 5), (.notFound, 20),
        (.quotaExceeded, 32), (.outOfMemory, 30)] {
      calls.context.outcome = failure
      XCTAssertEqual(invoke([11, 0x1000, 22, 33]).code, code)
    }
    // Unknown numbers are Unsupported.
    XCTAssertEqual(
      [UInt64(0)].withUnsafeBufferPointer {
        calls.invoke(number: TarwinCall.threadSpawn, words: $0)
      }.code, 10)
  }
  func testChannelCallWirePreflightAndOutcomeMapping() {
    final class Context: ChannelCallContext {
      var userRange: Range<UInt64> = 0x1000..<0x10000
      var preflightOutcome: ChannelCallOutcome? = nil
      var outcome: ChannelCallOutcome = .submitted
      var preflights = 0
      var calls: [(UInt64, UInt64, UInt64, UInt64, UInt32, UInt64, UInt64, UInt64, UInt32, UInt64, UInt64, UInt64)] = []
      func preflight(channel: UInt64, port: UInt64) -> ChannelCallOutcome? {
        preflights += 1
        return preflightOutcome
      }
      func call(
        channel: UInt64, request: UInt64, requestCount: UInt64,
        requestHandles: UInt64, requestHandleCount: UInt32,
        response: UInt64, responseCount: UInt64,
        responseHandles: UInt64, responseHandleCapacity: UInt32,
        deadline: UInt64, port: UInt64, key: UInt64
      ) -> ChannelCallOutcome {
        calls.append((channel, request, requestCount, requestHandles, requestHandleCount,
          response, responseCount, responseHandles, responseHandleCapacity, deadline, port, key))
        return outcome
      }
    }
    var calls = ChannelCallCalls(context: Context())
    func invoke(_ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { calls.invoke(number: TarwinCall.channelCall, words: $0) }
    }
    // Valid baseline: (channel 11, req 0x2000 len 64, reqHandles 0x3000 count 2,
    // resp 0x4000 len 128, respHandles 0x5000 cap 4, deadline 99, port 22, key 33).
    let good: [UInt64] = [11, 0x2000, 64, 0x3000, 2, 0x4000, 128, 0x5000, 4, 99, 22, 33]
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.channelCall), 12)
    XCTAssertNil(calls.argumentCount(for: TarwinCall.channelCall + 1))

    // Arity.
    XCTAssertEqual(invoke([]).code, 1)

    // Preflight ordering and mapping.
    for (failure, code) in [(ChannelCallOutcome.invalidHandle, UInt32(2)), (.wrongType, 3), (.accessDenied, 4)] {
      calls.context.preflightOutcome = failure
      XCTAssertEqual(invoke(good).code, code)
    }
    calls.context.preflightOutcome = nil
    XCTAssertEqual(calls.context.preflights, 3)
    XCTAssertTrue(calls.context.calls.isEmpty)

    // Wire validation: the exact channel-message dimensions, handle-array
    // alignment, kernel-indexable capacities and buffer ranges. The wide
    // range makes the dimension checks observable instead of letting every
    // large input fail only because it does not fit the small test range.
    var bad = good; bad[2] = 23
    XCTAssertEqual(invoke(bad).code, 1)
    calls.context.userRange = 0..<UInt64.max
    bad = good; bad[2] = 65_537
    XCTAssertEqual(invoke(bad).code, 1)
    bad = good; bad[2] = 65_536
    XCTAssertEqual(invoke(bad).status, 0)
    calls.context.calls.removeAll()
    bad = good; bad[4] = 65
    XCTAssertEqual(invoke(bad).code, 1)
    bad = good; bad[8] = UInt64(UInt32.max) + 1
    XCTAssertEqual(invoke(bad).code, 1)
    bad = good; bad[6] = UInt64(Int.max) + 1
    XCTAssertEqual(invoke(bad).code, 1)
    bad = good; bad[3] += 1
    XCTAssertEqual(invoke(bad).code, 1)
    bad = good; bad[7] += 1
    XCTAssertEqual(invoke(bad).code, 1)
    XCTAssertTrue(calls.context.calls.isEmpty)
    calls.context.userRange = 0x1000..<0x10000
    bad = good; bad[1] = 0x800
    XCTAssertEqual(invoke(bad).code, 1)
    bad = good; bad[1] = 0xFFF0
    XCTAssertEqual(invoke(bad).code, 1)
    bad = good; bad[3] = 0xFFF8
    XCTAssertEqual(invoke(bad).code, 1)
    bad = good; bad[5] = 0xFFF0
    XCTAssertEqual(invoke(bad).code, 1)
    bad = good; bad[7] = 0xFFF0
    XCTAssertEqual(invoke(bad).code, 1)
    XCTAssertTrue(calls.context.calls.isEmpty)

    // Valid submission passes every word through in order.
    XCTAssertEqual(invoke(good).status, 0)
    XCTAssertEqual(calls.context.calls.count, 1)
    let got = calls.context.calls[0]
    XCTAssertEqual(got.0, 11)
    XCTAssertEqual(got.1, 0x2000)
    XCTAssertEqual(got.2, 64)
    XCTAssertEqual(got.3, 0x3000)
    XCTAssertEqual(got.4, 2)
    XCTAssertEqual(got.5, 0x4000)
    XCTAssertEqual(got.6, 128)
    XCTAssertEqual(got.7, 0x5000)
    XCTAssertEqual(got.8, 4)
    XCTAssertEqual(got.9, 99)
    XCTAssertEqual(got.10, 22)
    XCTAssertEqual(got.11, 33)

    // Empty handle arrays perform no access, so even an otherwise misaligned
    // address is never examined.
    var bare = good; bare[3] = 1; bare[4] = 0; bare[7] = 1; bare[8] = 0
    XCTAssertEqual(invoke(bare).status, 0)

    // Boundary failure mapping.
    for (failure, code) in [(ChannelCallOutcome.invalidArgument, UInt32(1)), (.invalidHandle, 2),
        (.wrongType, 3), (.accessDenied, 4), (.busy, 22), (.outOfMemory, 30)] {
      calls.context.outcome = failure
      XCTAssertEqual(invoke(good).code, code)
    }
    // Unknown numbers are Unsupported.
    XCTAssertEqual(
      [UInt64(0)].withUnsafeBufferPointer {
        calls.invoke(number: TarwinCall.processLaunch, words: $0)
      }.code, 10)
  }
  func testFileIoWirePreflightAndOutcomeMapping() {
    final class Context: FileIoContext {
      let userRange: Range<UInt64> = 0x1000..<0x10000
      var preflightOutcome: FileIoOutcome? = nil
      var ioOutcome: FileIoOutcome = .submitted
      var controlOutcome: FileIoOutcome = .submitted
      var infoOutcome: FileIoOutcome = .submitted
      var preflights: [(UInt64, UInt64, UInt64)] = []
      var ios: [(UInt64, UInt64, UInt64, UInt32, Bool, UInt64, UInt64)] = []
      var memIos: [(UInt64, UInt64, UInt64, UInt64, UInt64, Bool, UInt64, UInt64)] = []
      var controls: [(UInt64, [UInt64])] = []
      var infos: [(UInt64, UInt64)] = []
      func preflight(file: UInt64, need: UInt64, port: UInt64) -> FileIoOutcome? {
        preflights.append((file, need, port))
        return preflightOutcome
      }
      func io(
        file: UInt64, offset: UInt64, buffers: UInt64, bufferCount: UInt32,
        write: Bool, port: UInt64, key: UInt64
      ) -> FileIoOutcome {
        ios.append((file, offset, buffers, bufferCount, write, port, key))
        return ioOutcome
      }
      func ioMemory(
        file: UInt64, offset: UInt64, memory: UInt64, memoryOffset: UInt64,
        length: UInt64, write: Bool, port: UInt64, key: UInt64
      ) -> FileIoOutcome {
        memIos.append((file, offset, memory, memoryOffset, length, write, port, key))
        return ioOutcome
      }
      func control(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> FileIoOutcome {
        controls.append((number, Array(words)))
        return controlOutcome
      }
      func info(file: UInt64, into address: UInt64) -> FileIoOutcome {
        infos.append((file, address))
        return infoOutcome
      }
      func spanInRange(_ address: UInt64, _ count: UInt64) -> Bool {
        count == 0
          || (address >= userRange.lowerBound && count <= userRange.upperBound - address)
      }
    }
    var calls = FileIoCalls(context: Context())
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { calls.invoke(number: number, words: $0) }
    }
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.fileRead), 6)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.fileWriteMemory), 7)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.fileUnlock), 3)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.fileInfo), 2)
    XCTAssertNil(calls.argumentCount(for: TarwinCall.fileOpen))

    // Arity and unknown numbers.
    XCTAssertEqual(invoke(TarwinCall.fileRead, []).code, 1)
    XCTAssertEqual(invoke(TarwinCall.fileOpen, [1, 2, 3, 4]).code, 10)

    // Preflight ordering and rights: read needs Read(4), write needs Write(8).
    XCTAssertEqual(invoke(TarwinCall.fileRead, [11, 0, 0x2000, 2, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.0, 11)
    XCTAssertEqual(calls.context.preflights.last?.1, 4)
    XCTAssertEqual(calls.context.preflights.last?.2, 22)
    XCTAssertEqual(invoke(TarwinCall.fileWrite, [11, 0, 0x2000, 2, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.1, 8)
    calls.context.preflightOutcome = .accessDenied
    XCTAssertEqual(invoke(TarwinCall.fileRead, [11, 0, 0x2000, 2, 22, 33]).code, 4)
    calls.context.preflightOutcome = nil
    XCTAssertEqual(calls.context.ios.count, 2)

    // Scatter array validation: cap and range.
    XCTAssertEqual(invoke(TarwinCall.fileRead, [11, 0, 0x2000, 1025, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.fileRead, [11, 0, 0xFFF8, 2, 22, 33]).code, 1)
    XCTAssertEqual(calls.context.ios.count, 2)
    // Zero count at any pointer passes the range check and reaches the boundary.
    XCTAssertEqual(invoke(TarwinCall.fileRead, [11, 0, 0, 0, 22, 33]).status, 0)

    // Io fields pass through in order; append marker preserved.
    XCTAssertEqual(invoke(TarwinCall.fileWrite, [11, UInt64.max, 0x2000, 3, 22, 33]).status, 0)
    let io = calls.context.ios.last!
    XCTAssertEqual(io.0, 11)
    XCTAssertEqual(io.1, UInt64.max)
    XCTAssertEqual(io.2, 0x2000)
    XCTAssertEqual(io.3, 3)
    XCTAssertTrue(io.4)
    XCTAssertEqual(io.5, 22)
    XCTAssertEqual(io.6, 33)

    // Memory I/O wire shape.
    XCTAssertEqual(invoke(TarwinCall.fileReadMemory, [11, 99, 44, 8, 4096, 22, 33]).status, 0)
    let mem = calls.context.memIos.last!
    XCTAssertEqual(mem.0, 11)
    XCTAssertEqual(mem.1, 99)
    XCTAssertEqual(mem.2, 44)
    XCTAssertEqual(mem.3, 8)
    XCTAssertEqual(mem.4, 4096)
    XCTAssertFalse(mem.5)
    XCTAssertEqual(mem.6, 22)
    XCTAssertEqual(mem.7, 33)
    // readMemory preflights the file with Read, writeMemory with Write.
    XCTAssertEqual(calls.context.preflights.last?.1, 4)
    XCTAssertEqual(invoke(TarwinCall.fileWriteMemory, [11, 0, 44, 0, 1, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.1, 8)

    // Control calls: sync options validation, allocate flags, lock mode.
    XCTAssertEqual(invoke(TarwinCall.fileSync, [11, 2, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.fileSync, [11, 1, 22, 33]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.fileAllocate, [11, 0, 4096, 4, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.fileAllocate, [11, 0, 4096, 3, 22, 33]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.fileLock, [11, 0, 0, 2, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.fileLock, [11, 0, 0, 1, 22, 33]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.fileResize, [11, 8192, 22, 33]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.fileUnlock, [11, 0, 4096]).status, 0)
    // Resize/allocate preflight Write; sync/lock/unlock need no right bit.
    XCTAssertEqual(calls.context.controls.count, 5)
    XCTAssertEqual(calls.context.controls[4].0, TarwinCall.fileUnlock)

    // Info: range validation then boundary write.
    XCTAssertEqual(invoke(TarwinCall.fileInfo, [11, 0xFFF0]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.fileInfo, [11, 0x2000]).status, 0)
    XCTAssertEqual(calls.context.infos.last?.0, 11)
    XCTAssertEqual(calls.context.infos.last?.1, 0x2000)

    // Outcome mapping.
    for (failure, code) in [(FileIoOutcome.invalidArgument, UInt32(1)), (.invalidHandle, 2),
        (.wrongType, 3), (.accessDenied, 4), (.outOfRange, 6), (.busy, 22),
        (.cancelled, 26), (.noSpace, 31), (.quotaExceeded, 32), (.unsupported, 10),
        (.internalError, 90)] {
      calls.context.ioOutcome = failure
      XCTAssertEqual(invoke(TarwinCall.fileRead, [11, 0, 0x2000, 1, 22, 33]).code, code)
    }
    calls.context.ioOutcome = .submitted
    for (failure, code) in [(FileIoOutcome.busy, UInt32(22)), (.unsupported, 10), (.invalidHandle, 2)] {
      calls.context.controlOutcome = failure
      XCTAssertEqual(invoke(TarwinCall.fileResize, [11, 1, 22, 33]).code, code)
    }
  }
  func testEndpointIoWirePreflightAndOutcomeMapping() {
    final class Context: EndpointIoContext {
      var preflightOutcome: EndpointIoOutcome? = nil
      var createOutcome: EndpointIoOutcome = .created
      var createHandle: UInt64 = 77
      var stateOutcome: EndpointIoOutcome = .submitted
      var asyncOutcome: EndpointIoOutcome = .submitted
      var preflights: [(UInt64, UInt64, UInt64)] = []
      var creates: [(UInt32, UInt32, UInt64)] = []
      var states: [(UInt64, [UInt64])] = []
      var asyncs: [(UInt64, [UInt64])] = []
      let userRange: Range<UInt64> = 0x1000..<0x10000
      func preflight(endpoint: UInt64, need: UInt64, port: UInt64) -> EndpointIoOutcome? {
        preflights.append((endpoint, need, port))
        return preflightOutcome
      }
      func create(family: UInt32, proto: UInt32, options: UInt64) -> (EndpointIoOutcome, UInt64) {
        creates.append((family, proto, options))
        return (createOutcome, createHandle)
      }
      func state(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> EndpointIoOutcome {
        states.append((number, Array(words)))
        return stateOutcome
      }
      func async(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> EndpointIoOutcome {
        asyncs.append((number, Array(words)))
        return asyncOutcome
      }
      func spanInRange(_ address: UInt64, _ count: UInt64) -> Bool {
        count == 0
          || (address >= userRange.lowerBound && count <= userRange.upperBound - address)
      }
    }
    var calls = EndpointIoCalls(context: Context())
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { calls.invoke(number: number, words: $0) }
    }
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.endpointCreate), 3)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.endpointAccept), 4)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.endpointSendTo), 7)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.endpointSend), 6)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.endpointShutdown), 2)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.endpointGetOption), 4)
    XCTAssertNil(calls.argumentCount(for: TarwinCall.fileRead))

    // Arity and unknown numbers.
    XCTAssertEqual(invoke(TarwinCall.endpointCreate, []).code, 1)
    XCTAssertEqual(invoke(TarwinCall.fileRead, [1, 2, 3]).code, 10)

    // Create validation: family 0-1, protocol 0-3, options bits 0-1,
    // DualStack only on Ipv6. Handle arrives in the first result register.
    XCTAssertEqual(invoke(TarwinCall.endpointCreate, [2, 0, 0]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.endpointCreate, [0, 4, 0]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.endpointCreate, [0, 0, 4]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.endpointCreate, [0, 0, 2]).code, 1)
    let made = invoke(TarwinCall.endpointCreate, [1, 0, 2])
    XCTAssertEqual(made.status, 0)
    XCTAssertEqual(made.first, 77)
    XCTAssertEqual(calls.context.creates.last?.0, 1)
    XCTAssertEqual(calls.context.creates.last?.1, 0)
    XCTAssertEqual(calls.context.creates.last?.2, 2)
    calls.context.createOutcome = .notEntitled
    XCTAssertEqual(invoke(TarwinCall.endpointCreate, [0, 0, 0]).code, 5)
    calls.context.createOutcome = .created

    // Synchronous state calls: preflight ordering with no port, validation.
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [11, 0x2000]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.0, 11)
    XCTAssertEqual(calls.context.preflights.last?.1, 8)
    XCTAssertEqual(calls.context.preflights.last?.2, 0)
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [11, 0xFFF0]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.endpointListen, [11, UInt64(UInt32.max) + 1]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.endpointListen, [11, 128]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.endpointShutdown, [11, 3]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.endpointShutdown, [11, 2]).status, 0)
    XCTAssertEqual(calls.context.states.count, 3)
    calls.context.preflightOutcome = .accessDenied
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [11, 0x2000]).code, 4)
    calls.context.preflightOutcome = nil
    XCTAssertEqual(calls.context.states.count, 3)

    // Options: value caps, range-checked buffers, Manage for set, Inspect
    // for get.
    XCTAssertEqual(invoke(TarwinCall.endpointSetOption, [11, 22, 0x2000, 4]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.endpointSetOption, [11, 0, 0xFFF8, 16]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.endpointSetOption, [11, 0, 0x2000, 4]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.1, 512)
    XCTAssertEqual(invoke(TarwinCall.endpointSetOption, [11, 0, 0x2000, 0]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.endpointSetOption, [11, 0, 0x2000, 5]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.endpointSetOption, [11, 10, 0x2000, 35]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.endpointSetOption, [11, 10, 0x2000, 36]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.endpointGetOption, [11, 5, 0x2000, 4]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.1, 256)
    XCTAssertEqual(invoke(TarwinCall.endpointSetOption, [11, 18, 0, 0]).status, 0)

    // Accept and connect: address spans, port preflight.
    XCTAssertEqual(invoke(TarwinCall.endpointAccept, [11, 0x2000, 22, 33]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.endpointAccept, [11, 0, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.1, 4)
    XCTAssertEqual(calls.context.preflights.last?.2, 22)
    XCTAssertEqual(invoke(TarwinCall.endpointAccept, [11, 0xFFF0, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.endpointConnect, [11, 0x2000, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.1, 8)
    XCTAssertEqual(invoke(TarwinCall.endpointConnect, [11, 0xFFF0, 22, 33]).code, 1)

    // Scatter send/receive: cap, range, send flags bits 0-2 and receive
    // flags bits 0-1.
    XCTAssertEqual(invoke(TarwinCall.endpointSend, [11, 0x2000, 0, 0, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.endpointSend, [11, 0x2000, 1025, 0, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.endpointSend, [11, 0xFFF8, 2, 0, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.endpointSend, [11, 0x2000, 2, 8, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.endpointSend, [11, 0x2000, 2, 4, 22, 33]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.endpointSend, [11, 0x2000, 2, 3, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.1, 8)
    XCTAssertEqual(invoke(TarwinCall.endpointReceive, [11, 0x2000, 0, 1, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.endpointReceive, [11, 0x2000, 2, 1, 22, 33]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.endpointReceive, [11, 0x2000, 2, 4, 22, 33]).code, 1)
    XCTAssertEqual(calls.context.preflights.last?.1, 4)

    // Datagram batches use 56-byte entries.
    XCTAssertEqual(invoke(TarwinCall.endpointSendMany, [11, 0x2000, 0, 4, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.endpointSendMany, [11, 0x2000, 2, 4, 22, 33]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.endpointSendMany, [11, 0x2000, 2, 0, 22, 33]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.endpointSendMany, [11, 0xFFF0, 2, 0, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.endpointReceiveMany, [11, 0x2000, 0, 0, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.endpointReceiveMany, [11, 0x2000, 1, 0, 22, 33]).status, 0)

    // Addressed datagrams validate the address span too; transmit-time is a
    // send flag only.
    XCTAssertEqual(invoke(TarwinCall.endpointSendTo, [11, 0x2000, 0, 0x3000, 4, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.endpointSendTo, [11, 0x2000, 1, 0x3000, 4, 22, 33]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.endpointSendTo, [11, 0x2000, 1, 0x3000, 8, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.endpointSendTo, [11, 0x2000, 1, 0xFFF0, 0, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.endpointReceiveFrom, [11, 0x2000, 0, 0x3000, 1, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.endpointReceiveFrom, [11, 0x2000, 1, 0x3000, 1, 22, 33]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.endpointReceiveFrom, [11, 0x2000, 1, 0x3000, 4, 22, 33]).code, 1)
    XCTAssertEqual(calls.context.preflights.last?.1, 4)

    // Words pass through unmodified for the boundary.
    XCTAssertEqual(invoke(TarwinCall.endpointSend, [11, 0x2000, 2, 1, 22, 33]).status, 0)
    let last = calls.context.asyncs.last!
    XCTAssertEqual(last.0, TarwinCall.endpointSend)
    XCTAssertEqual(last.1, [11, 0x2000, 2, 1, 22, 33])

    // Outcome mapping.
    calls.context.asyncOutcome = .badState
    XCTAssertEqual(invoke(TarwinCall.endpointSend, [11, 0x2000, 2, 1, 22, 33]).code, 20)
    calls.context.asyncOutcome = .quotaExceeded
    XCTAssertEqual(invoke(TarwinCall.endpointSend, [11, 0x2000, 2, 1, 22, 33]).code, 32)
    calls.context.asyncOutcome = .notEntitled
    XCTAssertEqual(invoke(TarwinCall.endpointSend, [11, 0x2000, 2, 1, 22, 33]).code, 5)
    calls.context.asyncOutcome = .unsupported
    XCTAssertEqual(invoke(TarwinCall.endpointSend, [11, 0x2000, 2, 1, 22, 33]).code, 10)
  }

  func testNamespaceWirePreflightAndOutcomeMapping() {
    final class Context: NamespaceContext {
      var preflightOutcome: NamespaceOutcome? = nil
      var forwardOutcome: NamespaceOutcome = .submitted
      var watchOutcome: NamespaceOutcome? = nil
      var watchHandle: UInt64 = 88
      var watchReadOutcome: NamespaceOutcome? = nil
      var watchReadSize: UInt64 = 64
      var preflights: [(UInt64, UInt64, UInt64, UInt64)] = []
      var forwards: [(UInt64, [UInt64])] = []
      var watches: [(UInt64, UInt64)] = []
      var watchReads: [(UInt64, UInt64, UInt64)] = []
      let userRange: Range<UInt64> = 0x1000..<0x10000
      func preflight(handle: UInt64, kind: UInt64, need: UInt64, port: UInt64) -> NamespaceOutcome? {
        preflights.append((handle, kind, need, port))
        return preflightOutcome
      }
      func forward(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> NamespaceOutcome {
        forwards.append((number, Array(words)))
        return forwardOutcome
      }
      func watch(node: UInt64, mask: UInt64) -> (NamespaceOutcome?, UInt64) {
        watches.append((node, mask))
        return (watchOutcome, watchHandle)
      }
      func watchRead(watch: UInt64, out: UInt64, outBytes: UInt64) -> (NamespaceOutcome?, UInt64) {
        watchReads.append((watch, out, outBytes))
        return (watchReadOutcome, watchReadSize)
      }
      func spanInRange(_ address: UInt64, _ count: UInt64) -> Bool {
        count == 0
          || (address >= userRange.lowerBound && count <= userRange.upperBound - address)
      }
    }
    var calls = NamespaceCalls(context: Context())
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { calls.invoke(number: number, words: $0) }
    }
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.nodeLookup), 6)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.nodeCreate), 8)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.nodeRename), 9)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.nodeWatch), 2)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.watchRead), 3)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.fileOpen), 4)
    XCTAssertNil(calls.argumentCount(for: TarwinCall.endpointCreate))

    // Arity and unknown numbers.
    XCTAssertEqual(invoke(TarwinCall.nodeLookup, []).code, 1)
    XCTAssertEqual(invoke(TarwinCall.endpointCreate, [1, 2, 3]).code, 10)

    // Lookup: type-only preflight (Traverse is path-dependent), path range
    // and the 4 KiB cap.
    XCTAssertEqual(invoke(TarwinCall.nodeLookup, [11, 0x2000, 5, 0, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.0, 11)
    XCTAssertEqual(calls.context.preflights.last?.1, UInt64(TarwinKind.node))
    XCTAssertEqual(calls.context.preflights.last?.2, 0)
    XCTAssertEqual(calls.context.preflights.last?.3, 22)
    XCTAssertEqual(invoke(TarwinCall.nodeLookup, [11, 0x2000, 4097, 0, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.nodeLookup, [11, 0xFFF8, 16, 0, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.nodeLookup, [11, 0, 0, 0, 22, 33]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.nodeLookup, [11, 0x2000, 5, UInt64.max, 22, 33]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.nodeLookup, [11, 0x2000, 5, UInt64(1) << 32, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.nodeLookup, [11, 0x2000, 5, UInt64.max - 1, 22, 33]).code, 1)
    calls.context.preflightOutcome = .accessDenied
    XCTAssertEqual(invoke(TarwinCall.nodeLookup, [11, 0x2000, 5, UInt64(1) << 32, 22, 33]).code, 1)
    calls.context.preflightOutcome = nil

    // List/create/delete rights.
    XCTAssertEqual(invoke(TarwinCall.nodeList, [11, 0, 0x2000, 256, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.2, 2048)
    XCTAssertEqual(invoke(TarwinCall.nodeCreate, [11, 0x2000, 3, 0, 0, 0, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.2, 4096)
    XCTAssertEqual(invoke(TarwinCall.nodeCreate, [11, 0x2000, 3, 2, 0, 0, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.nodeCreate, [11, 0x2000, 3, 0, 4, 0, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.nodeCreate, [11, 0x2000, 3, 0, 3, 0, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.nodeCreate, [11, 0x2000, 3, 0, 0, UInt64.max, 22, 33]).code, 1)
    XCTAssertEqual(
      invoke(TarwinCall.nodeCreate, [11, 0x2000, 3, 0, 0, UInt64(1) << 32, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.nodeCreate, [11, 0x2000, 3, 0, 0, 0xffff_ffff, 22, 33]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.nodeCreate, [11, 0x2000, 256, 0, 0, 0, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.nodeDelete, [11, 0x2000, 3, 0, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.2, 8192)
    XCTAssertEqual(invoke(TarwinCall.nodeDelete, [11, 0x2000, 3, 4, 22, 33]).code, 1)

    // Rename preflights both directories before touching paths.
    XCTAssertEqual(
      invoke(TarwinCall.nodeRename, [11, 0x2000, 3, 12, 0x3000, 4, 1, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.preflights.count >= 2, true)
    let first = calls.context.preflights[calls.context.preflights.count - 2]
    let second = calls.context.preflights.last!
    XCTAssertEqual(first.0, 11)
    XCTAssertEqual(first.2, 8192)
    XCTAssertEqual(second.0, 12)
    XCTAssertEqual(second.2, 4096)
    XCTAssertEqual(
      invoke(TarwinCall.nodeRename, [11, 0x2000, 3, 12, 0x3000, 4, 4, 22, 33]).code, 1)
    XCTAssertEqual(
      invoke(TarwinCall.nodeRename, [11, 0x2000, 3, 12, 0x3000, 4, 3, 22, 33]).code, 1)

    // Info/displayPath need Inspect; setAttributes needs SetProperty|Write.
    XCTAssertEqual(invoke(TarwinCall.nodeInfo, [11, 0x2000, 128, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.2, 256)
    XCTAssertEqual(invoke(TarwinCall.nodeInfo, [11, 0xFFF0, 128, 22, 33]).code, 1)
    let forwarded = calls.context.forwards.count
    XCTAssertEqual(invoke(TarwinCall.nodeDisplayPath, [11, 0x2000, 128, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.2, 256)
    XCTAssertEqual(calls.context.forwards.last?.0, TarwinCall.nodeDisplayPath)
    XCTAssertEqual(calls.context.forwards.last?.1 ?? [], [11, 0x2000, 128, 22, 33])
    // An empty buffer asks for the size; a buffer outside user memory or a
    // length no path can have is refused before the service sees it.
    XCTAssertEqual(invoke(TarwinCall.nodeDisplayPath, [11, 0, 0, 22, 33]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.nodeDisplayPath, [11, 0xFFF0, 128, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.nodeDisplayPath, [11, 0x2000, 1 << 32, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.nodeDisplayPath, [11, 0x2000, 128, 22]).code, 1)
    XCTAssertEqual(calls.context.forwards.count, forwarded + 2)
    calls.context.preflightOutcome = .accessDenied
    XCTAssertEqual(invoke(TarwinCall.nodeDisplayPath, [11, 0x2000, 128, 22, 33]).code, 4)
    calls.context.preflightOutcome = nil
    XCTAssertEqual(invoke(TarwinCall.nodeSetAttributes, [11, 0x2000, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.2, 1032)
    XCTAssertEqual(invoke(TarwinCall.nodeSetAttributes, [11, 0xFFF0, 22, 33]).code, 1)

    // SharedContainer.open preflights only the port (zero handle).
    XCTAssertEqual(invoke(TarwinCall.sharedContainerOpen, [0x2000, 9, 0, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.0, 0)
    XCTAssertEqual(calls.context.preflights.last?.1, 0)
    XCTAssertEqual(calls.context.preflights.last?.3, 22)
    XCTAssertEqual(invoke(TarwinCall.sharedContainerOpen, [0x2000, 4097, 0, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.sharedContainerOpen, [0x2000, 0, 0, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.sharedContainerOpen, [0x2000, 9, UInt64.max, 22, 33]).code, 1)
    XCTAssertEqual(
      invoke(TarwinCall.sharedContainerOpen, [0x2000, 9, UInt64(1) << 32, 22, 33]).code, 1)
    XCTAssertEqual(
      invoke(TarwinCall.sharedContainerOpen, [0x2000, 9, 0xffff_ffff, 22, 33]).status, 0)

    // File.open requires one data-access bit and derives its preflight
    // rights from the mode bits.
    XCTAssertEqual(invoke(TarwinCall.fileOpen, [11, 0x3F + 1, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.fileOpen, [11, 1, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.2, 4)
    XCTAssertEqual(invoke(TarwinCall.fileOpen, [11, 2, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.2, 8)
    XCTAssertEqual(invoke(TarwinCall.fileOpen, [11, 5, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.2, 12)
    XCTAssertEqual(invoke(TarwinCall.fileOpen, [11, 0, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.fileOpen, [11, 0x10, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.fileOpen, [11, 0x20, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.fileOpen, [11, 0x11, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.2, 4)

    // Node.watch: mask validation, synchronous handle return. Recursive is
    // a modifier, never an event class by itself.
    XCTAssertEqual(invoke(TarwinCall.nodeWatch, [11, 0x200]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.nodeWatch, [11, 0]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.nodeWatch, [11, 0x100]).code, 1)
    let w = invoke(TarwinCall.nodeWatch, [11, 0x11F])
    XCTAssertEqual(w.status, 0)
    XCTAssertEqual(w.first, 88)
    XCTAssertEqual(calls.context.watches.last?.0, 11)
    XCTAssertEqual(calls.context.watches.last?.1, 0x11F)
    calls.context.watchOutcome = .accessDenied
    XCTAssertEqual(invoke(TarwinCall.nodeWatch, [11, 1]).code, 4)
    calls.context.watchOutcome = nil

    // Watch.read: watch kind preflight with Read, synchronous size return.
    XCTAssertEqual(invoke(TarwinCall.watchRead, [88, 0xFFF0, 64]).code, 1)
    let rd = invoke(TarwinCall.watchRead, [88, 0x2000, 256])
    XCTAssertEqual(rd.status, 0)
    XCTAssertEqual(rd.first, 64)
    XCTAssertEqual(calls.context.preflights.last?.1, 12)
    XCTAssertEqual(calls.context.preflights.last?.2, 4)
    calls.context.watchReadOutcome = .overrun
    XCTAssertEqual(invoke(TarwinCall.watchRead, [88, 0x2000, 256]).code, 73)
    calls.context.watchReadOutcome = nil

    // Words pass through unmodified; outcome mapping.
    XCTAssertEqual(invoke(TarwinCall.nodeLookup, [11, 0x2000, 5, 0, 22, 33]).status, 0)
    let last = calls.context.forwards.last!
    XCTAssertEqual(last.0, TarwinCall.nodeLookup)
    XCTAssertEqual(last.1, [11, 0x2000, 5, 0, 22, 33])
    calls.context.forwardOutcome = .notFound
    XCTAssertEqual(invoke(TarwinCall.nodeLookup, [11, 0x2000, 5, 0, 22, 33]).code, 20)
    calls.context.forwardOutcome = .alreadyExists
    XCTAssertEqual(invoke(TarwinCall.nodeLookup, [11, 0x2000, 5, 0, 22, 33]).code, 21)
    calls.context.forwardOutcome = .protectedNode
    XCTAssertEqual(invoke(TarwinCall.nodeLookup, [11, 0x2000, 5, 0, 22, 33]).code, 43)
    calls.context.forwardOutcome = .invalidPath
    XCTAssertEqual(invoke(TarwinCall.nodeLookup, [11, 0x2000, 5, 0, 22, 33]).code, 9)
  }

  func testStreamWirePreflightAndOutcomeMapping() {
    final class Context: StreamContext {
      var preflightOutcome: StreamOutcome? = nil
      var forwardOutcome: StreamOutcome = .submitted
      var bufferOutcome: StreamOutcome? = nil
      var bufferHandle: UInt64 = 99
      var preflights: [(UInt64, UInt64, UInt64)] = []
      var forwards: [(UInt64, [UInt64])] = []
      var buffers: [(UInt64, UInt64)] = []
      let userRange: Range<UInt64> = 0x1000..<0x10000
      func preflight(stream: UInt64, need: UInt64, port: UInt64) -> StreamOutcome? {
        preflights.append((stream, need, port))
        return preflightOutcome
      }
      func forward(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> StreamOutcome {
        forwards.append((number, Array(words)))
        return forwardOutcome
      }
      func buffer(stream: UInt64, index: UInt64) -> (StreamOutcome?, UInt64) {
        buffers.append((stream, index))
        return (bufferOutcome, bufferHandle)
      }
      func spanInRange(_ address: UInt64, _ count: UInt64) -> Bool {
        count == 0
          || (address >= userRange.lowerBound && count <= userRange.upperBound - address)
      }
    }
    var calls = StreamCalls(context: Context())
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { calls.invoke(number: number, words: $0) }
    }
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.deviceList), 5)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.streamOpen), 3)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.streamBuffer), 2)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.streamEnqueue), 5)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.streamReconfigure), 4)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.streamControl), 8)
    XCTAssertNil(calls.argumentCount(for: TarwinCall.nodeLookup))

    // Arity and unknown numbers.
    XCTAssertEqual(invoke(TarwinCall.streamOpen, []).code, 1)
    XCTAssertEqual(invoke(TarwinCall.nodeLookup, [1, 2, 3]).code, 10)

    // Device.list: class validation, port-only preflight, output span.
    XCTAssertEqual(invoke(TarwinCall.deviceList, [5, 0x2000, 256, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.deviceList, [2, 0x2000, 256, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.0, 0)
    XCTAssertEqual(calls.context.preflights.last?.2, 22)
    XCTAssertEqual(invoke(TarwinCall.deviceList, [2, 0xFFF0, 256, 22, 33]).code, 1)

    // Stream.open: port-only preflight, 96-byte descriptor span.
    XCTAssertEqual(invoke(TarwinCall.streamOpen, [0x2000, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.0, 0)
    XCTAssertEqual(invoke(TarwinCall.streamOpen, [0xFFF0, 22, 33]).code, 1)

    // Stream.buffer: synchronous, Inspect, handle in first register.
    let b = invoke(TarwinCall.streamBuffer, [11, 3])
    XCTAssertEqual(b.status, 0)
    XCTAssertEqual(b.first, 99)
    XCTAssertEqual(calls.context.preflights.last?.0, 11)
    XCTAssertEqual(calls.context.preflights.last?.1, 256)
    XCTAssertEqual(calls.context.preflights.last?.2, 0)
    XCTAssertEqual(calls.context.buffers.last?.0, 11)
    XCTAssertEqual(calls.context.buffers.last?.1, 3)
    calls.context.bufferOutcome = .outOfRange
    XCTAssertEqual(invoke(TarwinCall.streamBuffer, [11, 32]).code, 6)
    calls.context.bufferOutcome = nil

    // Enqueue: type-only preflight (direction-dependent rights), packet span.
    XCTAssertEqual(invoke(TarwinCall.streamEnqueue, [11, 2, 0x2000, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.1, 0)
    XCTAssertEqual(calls.context.preflights.last?.2, 22)
    XCTAssertEqual(invoke(TarwinCall.streamEnqueue, [11, 2, 0xFFF0, 22, 33]).code, 1)

    // Start/stop/flush: Write.
    XCTAssertEqual(invoke(TarwinCall.streamStart, [11, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.1, 8)
    XCTAssertEqual(invoke(TarwinCall.streamStop, [11, 22, 33]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.streamFlush, [11, 22, 33]).status, 0)

    // Reconfigure: Manage, descriptor span.
    XCTAssertEqual(invoke(TarwinCall.streamReconfigure, [11, 0x2000, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.1, 512)
    XCTAssertEqual(invoke(TarwinCall.streamReconfigure, [11, 0xFFF0, 22, 33]).code, 1)

    // Control: Write, optional in/out spans.
    XCTAssertEqual(invoke(TarwinCall.streamControl, [11, 7, 0x2000, 8, 0x3000, 8, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.preflights.last?.1, 8)
    XCTAssertEqual(invoke(TarwinCall.streamControl, [11, 7, 0xFFF8, 16, 0, 0, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.streamControl, [11, 7, 0, 0, 0xFFF8, 16, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.streamControl, [11, 7, 0, 0, 0, 0, 22, 33]).status, 0)

    // Preflight denial precedes all validation.
    calls.context.preflightOutcome = .accessDenied
    XCTAssertEqual(invoke(TarwinCall.streamStart, [11, 22, 33]).code, 4)
    calls.context.preflightOutcome = nil

    // Words pass through unmodified; outcome mapping.
    XCTAssertEqual(invoke(TarwinCall.streamStart, [11, 22, 33]).status, 0)
    let last = calls.context.forwards.last!
    XCTAssertEqual(last.0, TarwinCall.streamStart)
    XCTAssertEqual(last.1, [11, 22, 33])
    calls.context.forwardOutcome = .deviceLost
    XCTAssertEqual(invoke(TarwinCall.streamStart, [11, 22, 33]).code, 70)
    calls.context.forwardOutcome = .deviceBusy
    XCTAssertEqual(invoke(TarwinCall.streamStart, [11, 22, 33]).code, 71)
    calls.context.forwardOutcome = .formatUnsupported
    XCTAssertEqual(invoke(TarwinCall.streamStart, [11, 22, 33]).code, 72)
    calls.context.forwardOutcome = .userDenied
    XCTAssertEqual(invoke(TarwinCall.streamStart, [11, 22, 33]).code, 53)
    calls.context.forwardOutcome = .badState
    XCTAssertEqual(invoke(TarwinCall.streamStart, [11, 22, 33]).code, 23)
  }

  /// Memory object extents are page-shaped at creation, resize and slicing,
  /// while reads and writes remain byte granular. The provider proves that
  /// wire shape before the memory boundary can touch object state.
  func testMemoryObjectWireValidationAndOutcomeMapping() {
    final class Context: MemoryObjectContext {
      var outcome: MemoryObjectOutcome = .ok
      var pageSize: UInt64 = 4096
      var creations: [(UInt64, UInt32)] = []
      var resizes: [(UInt64, UInt64)] = []
      var slices: [(UInt64, UInt64, UInt64, UInt32)] = []
      var reads: [(UInt64, UInt64, UInt64, UInt64)] = []
      var writes: [(UInt64, UInt64, UInt64, UInt64)] = []
      let userRange: Range<UInt64> = 0x1000..<0x10000
      var memoryPageSize: UInt64 { pageSize }
      func memoryCreate(size: UInt64, options: UInt32) -> MemoryObjectOutcome {
        creations.append((size, options))
        return outcome
      }
      func memoryResize(memory: UInt64, size: UInt64) -> MemoryObjectOutcome {
        resizes.append((memory, size))
        return outcome
      }
      func memorySlice(parent: UInt64, offset: UInt64, length: UInt64, options: UInt32)
        -> MemoryObjectOutcome
      {
        slices.append((parent, offset, length, options))
        return outcome
      }
      func memoryRead(memory: UInt64, offset: UInt64, into: UInt64, count: UInt64)
        -> MemoryObjectOutcome
      {
        reads.append((memory, offset, into, count))
        return outcome
      }
      func memoryWrite(memory: UInt64, offset: UInt64, from: UInt64, count: UInt64)
        -> MemoryObjectOutcome
      {
        writes.append((memory, offset, from, count))
        return outcome
      }
    }
    var calls = MemoryObjectCalls(context: Context())
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { calls.invoke(number: number, words: $0) }
    }
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.memoryCreate), 2)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.memoryResize), 2)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.memorySlice), 4)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.memoryRead), 4)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.memoryWrite), 4)
    XCTAssertNil(calls.argumentCount(for: TarwinCall.memoryMap))

    // Arity and unknown numbers.
    XCTAssertEqual(invoke(TarwinCall.memoryCreate, [4096]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.memoryMap, [1, 2]).code, 10)
    XCTAssertTrue(calls.context.creations.isEmpty)

    // Create: nonzero whole machine pages and exactly the defined option bits.
    XCTAssertEqual(invoke(TarwinCall.memoryCreate, [0, 0]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.memoryCreate, [2048, 0]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.memoryCreate, [4096, 32]).code, 1)
    XCTAssertTrue(calls.context.creations.isEmpty)
    XCTAssertEqual(invoke(TarwinCall.memoryCreate, [4096, 31]).status, 0)
    XCTAssertEqual(calls.context.creations.last?.0, 4096)
    XCTAssertEqual(calls.context.creations.last?.1, 31)
    calls.context.pageSize = 16384
    XCTAssertEqual(invoke(TarwinCall.memoryCreate, [4096, 0]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.memoryCreate, [16384, 0]).status, 0)
    calls.context.pageSize = 4096

    // Resize is page shaped but may shrink an object to no pages.
    XCTAssertEqual(invoke(TarwinCall.memoryResize, [11, 2048]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.memoryResize, [11, 0]).status, 0)
    XCTAssertEqual(calls.context.resizes.last?.0, 11)
    XCTAssertEqual(calls.context.resizes.last?.1, 0)

    // Slice: a nonempty, nonoverflowing page window and exactly Shared or
    // CopyOnWrite. Malformed windows never reach the object boundary.
    XCTAssertEqual(invoke(TarwinCall.memorySlice, [11, 0, 0, 0]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.memorySlice, [11, 2048, 4096, 0]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.memorySlice, [11, 0, 2048, 0]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.memorySlice, [11, UInt64.max - 4095, 4096, 0]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.memorySlice, [11, 0, 4096, 2]).code, 1)
    XCTAssertTrue(calls.context.slices.isEmpty)
    XCTAssertEqual(invoke(TarwinCall.memorySlice, [11, 4096, 8192, 1]).status, 0)
    XCTAssertEqual(calls.context.slices.last?.0, 11)
    XCTAssertEqual(calls.context.slices.last?.1, 4096)
    XCTAssertEqual(calls.context.slices.last?.2, 8192)
    XCTAssertEqual(calls.context.slices.last?.3, 1)

    // Reads and writes are byte granular in the object but their user memory
    // span is proved before the object boundary. A zero-byte span accesses no
    // user memory and is valid at any address.
    XCTAssertEqual(invoke(TarwinCall.memoryRead, [11, 3, 0x2001, 17]).status, 0)
    XCTAssertEqual(calls.context.reads.last?.0, 11)
    XCTAssertEqual(calls.context.reads.last?.1, 3)
    XCTAssertEqual(calls.context.reads.last?.2, 0x2001)
    XCTAssertEqual(calls.context.reads.last?.3, 17)
    XCTAssertEqual(invoke(TarwinCall.memoryWrite, [11, 5, 0x3001, 19]).status, 0)
    XCTAssertEqual(calls.context.writes.last?.0, 11)
    XCTAssertEqual(calls.context.writes.last?.1, 5)
    XCTAssertEqual(calls.context.writes.last?.2, 0x3001)
    XCTAssertEqual(calls.context.writes.last?.3, 19)
    XCTAssertEqual(invoke(TarwinCall.memoryRead, [11, 0, 0xFFF0, 17]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.memoryWrite, [11, 0, 0xFFF0, 17]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.memoryRead, [11, 0, 0, 0]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.memoryWrite, [11, 0, 0, 0]).status, 0)

    // Outcomes carry the exact status and handle result shape.
    calls.context.outcome = .handle(77)
    let created = invoke(TarwinCall.memoryCreate, [4096, 0])
    XCTAssertEqual(created.status, 0)
    XCTAssertEqual(created.first, 77)
    calls.context.outcome = .invalidArgument
    XCTAssertEqual(invoke(TarwinCall.memoryResize, [11, 0]).code, 1)
    calls.context.outcome = .invalidHandle
    XCTAssertEqual(invoke(TarwinCall.memoryResize, [11, 0]).code, 2)
    calls.context.outcome = .wrongType
    XCTAssertEqual(invoke(TarwinCall.memoryResize, [11, 0]).code, 3)
    calls.context.outcome = .accessDenied
    XCTAssertEqual(invoke(TarwinCall.memoryResize, [11, 0]).code, 4)
    calls.context.outcome = .notEntitled
    XCTAssertEqual(invoke(TarwinCall.memoryResize, [11, 0]).code, 5)
    calls.context.outcome = .outOfRange
    XCTAssertEqual(invoke(TarwinCall.memoryResize, [11, 0]).code, 6)
    calls.context.outcome = .outOfMemory
    XCTAssertEqual(invoke(TarwinCall.memoryResize, [11, 0]).code, 30)
    calls.context.outcome = .quotaExceeded
    XCTAssertEqual(invoke(TarwinCall.memoryResize, [11, 0]).code, 32)
    calls.context.outcome = .busy
    XCTAssertEqual(invoke(TarwinCall.memoryResize, [11, 0]).code, 22)
  }

}












