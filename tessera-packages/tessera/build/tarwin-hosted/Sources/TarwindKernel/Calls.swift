import Foundation
import TarwinABI
import TarwinChannelCalls
import TarwinIPCChannels
import TarwinIPCObservers
import TarwinKernelCalls
import TarwinMM
import TarwinMMCalls
import TarwinNet
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall

func failure(_ code: UInt32) -> CallResult { CallResult(status: syscallStatus(code, 1)) }

struct Retirement: HandleRetirement {
  let state: KernelState
  let process: TarwindProcessID
  mutating func retire(_ header: UnsafePointer<ObjectHeader>) { state.retired.append(header) }
  mutating func invalidate(_ name: UInt64) { state.invalidate(name, process: process) }
}

final class CallContext: HandleCallContext, EventNamespace, ChannelCreateContext,
  ChannelNamespace, ChannelUserInput, ChannelUserOutput, TimeCallClock, WaitQueueContext,
  ObjectWaitContext {
  let state: KernelState
  let process: KernelProcess
  let id: TarwindProcessID
  let threadID: TarwinThreadID
  let threadSlot: Int
  var blocked: TarwindContinuationID?
  var waitObject: UnsafePointer<ObjectHeader>?
  var waitMask: UInt32 = 0
  var waitName: UInt64 = 0
  var waitCompletionAddress: UInt64?
  var waitCompletionCapacity: UInt32?
  var userRange: Range<UInt64> { 1..<UInt64.max }
  func readBytes(from address: UInt64, into dest: UnsafeMutableRawBufferPointer) -> Bool {
    if dest.isEmpty { return true }
    if let hosted = process.hosted {
      guard let data = try? hosted.space.copyIn(at: address, count: dest.count),
        data.count == dest.count else { return false }
      data.withUnsafeBytes { source in dest.copyMemory(from: source) }
      return true
    }
    guard let bytes = process.span(address, count: UInt64(dest.count)) else { return false }
    dest.copyMemory(from: UnsafeRawBufferPointer(bytes))
    return true
  }
  func writeBytes(to address: UInt64, from source: UnsafeRawBufferPointer) -> Bool {
    if source.isEmpty { return true }
    if let hosted = process.hosted {
      let data = Data(bytes: source.baseAddress!, count: source.count)
      return (try? hosted.space.copyOut(data, to: address)) != nil
    }
    guard let bytes = process.span(address, count: UInt64(source.count)) else { return false }
    bytes.copyMemory(from: source)
    return true
  }
  var waits: UnsafePointer<AddressQueue> { UnsafePointer(state.waits) }
  var objectWaits: UnsafePointer<AddressQueue> { UnsafePointer(state.objectWaits) }
  init(state: KernelState, process: KernelProcess, id: TarwindProcessID, threadID: TarwinThreadID, slot: Int) {
    self.state = state; self.process = process; self.id = id
    self.threadID = threadID; threadSlot = slot
  }
  func withWriter<R>(_ body: (inout HandleTable, inout Retirement) -> R) -> R {
    var retirement = Retirement(state: state, process: id)
    return process.withHandlesWriter { table in body(&table, &retirement) }
  }
  func withRead<R>(_ body: (HandleReadView, inout Retirement) -> R) -> R {
    var retirement = Retirement(state: state, process: id)
    return body(process.handleReader, &retirement)
  }
  func readWords(from address: UInt64, into dest: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard address & 7 == 0 else { return false }
    let byteCount = dest.count * 8
    if process.hosted != nil {
      var bytes = [UInt8](repeating: 0, count: byteCount)
      let copied = bytes.withUnsafeMutableBytes {
        readBytes(from: address, into: $0)
      }
      guard copied else { return false }
      for i in dest.indices { dest[i] = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i * 8, as: UInt64.self) } }
      return true
    }
    guard let bytes = process.span(address, count: UInt64(byteCount)) else { return false }
    for i in dest.indices { dest[i] = bytes.loadUnaligned(fromByteOffset: i * 8, as: UInt64.self) }
    return true
  }
  func writeWords(to address: UInt64, from words: UnsafeBufferPointer<UInt64>) -> Bool {
    guard address & 7 == 0 else { return false }
    let byteCount = words.count * 8
    if process.hosted != nil {
      var bytes = [UInt8](repeating: 0, count: byteCount)
      bytes.withUnsafeMutableBytes { raw in
        for i in words.indices { raw.storeBytes(of: words[i], toByteOffset: i * 8, as: UInt64.self) }
      }
      return bytes.withUnsafeBytes { writeBytes(to: address, from: $0) }
    }
    guard let bytes = process.span(address, count: UInt64(byteCount)) else { return false }
    for i in words.indices { bytes.storeBytes(of: words[i], toByteOffset: i * 8, as: UInt64.self) }
    return true
  }
  func newHeader(kind: UInt32, rights: UInt64) -> UnsafeMutablePointer<ObjectHeader>? {
    guard state.headers.count < 1024,
      let header = ObjectHeader(
        source: state.source, ownerJob: process.execution.pointee.job.id,
        kind: kind, maximumRights: rights)
    else { return nil }
    let stored = state.arena.store(consume header)
    state.headers.append(stored)
    return stored
  }
  func dropCreator(_ header: UnsafeMutablePointer<ObjectHeader>) {
    if header.pointee.release() == .destroy { state.retired.append(UnsafePointer(header)) }
  }
  func withNewEvent(pair: Bool, _ body: (inout EventEndpoints, inout HandleTable) -> CallResult) -> CallResult {
    let kind = pair ? TarwinKind.eventPair : TarwinKind.event
    guard let a = newHeader(kind: kind, rights: EventEndpoints.initialRights) else { return failure(33) }
    let b: UnsafeMutablePointer<ObjectHeader>?
    if pair {
      guard let second = newHeader(kind: kind, rights: EventEndpoints.initialRights) else {
        dropCreator(a); return failure(33)
      }
      b = second
    } else { b = nil }
    let endpoints = state.arena.store(EventEndpoints(first: UnsafePointer(a), second: b.map { UnsafePointer($0) })!)
    state.eventObjects[a.pointee.koid] = endpoints
    if let b { state.eventObjects[b.pointee.koid] = endpoints }
    let result = process.withHandlesWriter { table in body(&endpoints.pointee, &table) }
    dropCreator(a); if let b { dropCreator(b) }
    return result
  }
  func withEvent(named name: UInt64,
    _ body: (borrowing EventEndpoints, borrowing HandleTable, (UnsafePointer<ObjectHeader>) -> Void) -> CallResult) -> CallResult {
    switch process.handleReader.pinWithinEpoch(name, kind: 0, need: 0) {
    case .invalidHandle: return failure(2)
    case .wrongType: return failure(3)
    case .accessDenied: return failure(4)
    case .found(let grant):
      let object = grant.header
      grant.drop { state.retired.append($0) }
      guard object.pointee.kind == TarwinKind.event || object.pointee.kind == TarwinKind.eventPair else { return failure(3) }
      guard let endpoints = state.eventObjects[object.pointee.koid] else { return failure(2) }
      return process.withHandlesWriter { table in body(endpoints.pointee, table, { self.state.notify($0) }) }
    }
  }
  func queue() -> ChannelQueue {
    let lengths = state.arena.initialized(ChannelSize(), count: 8)
    let bytes = state.arena.raw(count: 65536)
    let grants = state.arena.uninitialized(ObjectGrant.self, count: 8 * 64)
    return ChannelQueue(lengths: lengths, bytes: bytes, grants: grants)!
  }
  func withNewChannel(_ body: (UnsafePointer<ObjectHeader>, UnsafePointer<ObjectHeader>, inout HandleTable) -> CallResult) -> CallResult {
    guard let a = newHeader(kind: TarwinKind.channel, rights: 0x7cf) else { return failure(33) }
    guard let b = newHeader(kind: TarwinKind.channel, rights: 0x7cf) else { dropCreator(a); return failure(33) }
    let pair = state.arena.store(ChannelPair(a: UnsafePointer(a), b: UnsafePointer(b), toA: queue(), toB: queue())!)
    state.channelObjects[a.pointee.koid] = pair; state.channelObjects[b.pointee.koid] = pair
    let result = process.withHandlesWriter { table in body(UnsafePointer(a), UnsafePointer(b), &table) }
    dropCreator(a); dropCreator(b)
    return result
  }
  func withPair(
    named name: UInt64,
    _ body: (inout ChannelPair, inout HandleTable, (UnsafePointer<ObjectHeader>) -> Void) -> CallResult
  ) -> CallResult {
    switch process.handleReader.pinWithinEpoch(name, kind: TarwinKind.channel, need: 0) {
    case .invalidHandle: return failure(2)
    case .wrongType: return failure(3)
    case .accessDenied: return failure(4)
    case .found(let grant):
      let header = grant.header
      grant.drop { state.retired.append($0) }
      guard let pair = state.channelObjects[header.pointee.koid] else { return failure(2) }
      return process.withHandlesWriter { table in body(&pair.pointee, &table) { state.notify($0) } }
    }
  }
  func withCaptured(names: Range<UInt64>, bytes: Range<UInt64>?,
    _ body: (UnsafeBufferPointer<UInt64>, UnsafeRawBufferPointer?) -> CallResult) -> CallResult? {
    guard let nameBytes = process.span(names.lowerBound, count: names.count64), names.count64 % 8 == 0 else { return nil }
    var copy: [UInt64] = []
    for i in stride(from: 0, to: nameBytes.count, by: 8) { copy.append(nameBytes.loadUnaligned(fromByteOffset: i, as: UInt64.self)) }
    guard let bytes, let payload = process.span(bytes.lowerBound, count: bytes.count64) else {
      return copy.withUnsafeBufferPointer { body($0, nil) }
    }
    let snapshot = Array(payload)
    return copy.withUnsafeBufferPointer { handles in snapshot.withUnsafeBytes { body(handles, $0) } }
  }
  func withWritable(bytes: Range<UInt64>, names: Range<UInt64>,
    _ body: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) -> CallResult) -> CallResult? {
    guard let output = process.span(bytes.lowerBound, count: bytes.count64),
      let handles = process.span(names.lowerBound, count: names.count64) else { return nil }
    return body(output, handles.bindMemory(to: UInt64.self))
  }
  func read(clock: UInt32) -> UInt64? {
    let time = state.now()
    switch clock { case 0: return time.monotonic; case 1: return time.boot; case 2: return time.utc; default: return nil }
  }
  struct Word: PinnedWaitWord {
    let bytes: UnsafeMutableRawBufferPointer?
    let width: UInt32
    let physical: WaitAddress
    var objectLoad: (() -> UInt64?)?
    func load() -> UInt64? {
      if let objectLoad { return objectLoad() }
      guard let bytes else { return nil }
      return bytes.count == 4 ? UInt64(bytes.loadUnaligned(as: UInt32.self)) : bytes.loadUnaligned(as: UInt64.self)
    }
  }
  func withReadable<R>(_ address: UInt64, width: UInt32, _ body: (Word) -> R) -> R? {
    if let span = process.span(address, count: UInt64(width)) {
      return body(Word(bytes: span, width: width,
        physical: WaitAddress(frame: address / 4096, offset: UInt32(address % 4096))))
    }
    // Memory-object-backed user memory: every spec user mapping is object
    // backed, so the object bytes ARE the user memory content. The wait key
    // is the backing identity — object slot and 4096-byte page — exactly the
    // physical-page keying Sync.wake needs to connect waiters across
    // processes that mapped the same object. Shared slices alias the backing
    // under their own object identity; that aliasing edge is a harness
    // approximation, same-object mappings key exactly.
    guard let userSpace = process.userSpace,
      let info = userSpace.space.pointee.lookup(address, write: false, execute: false)
    else { return nil }
    let objectOffset = info.objectOffset
    let frame = (UInt64(info.object.slot) << 32) | (objectOffset / 4096)
    let key = WaitAddress(frame: frame, offset: UInt32(objectOffset % 4096))
    let composition = state.memoryComposition
    let handle = info.object
    let load: () -> UInt64? = {
      var bytes = [UInt8](repeating: 0, count: Int(width))
      let ok = bytes.withUnsafeMutableBytes {
        composition.objects.read(handle, offset: Int(objectOffset), into: $0)
      }
      guard ok else { return nil }
      var value: UInt64 = 0
      for i in 0..<Int(width) { value |= UInt64(bytes[i]) << UInt64(i * 8) }
      return value
    }
    return body(Word(bytes: nil, width: width, physical: key, objectLoad: load))
  }
  func critical<R>(_ body: () -> R) -> R { body() }
  func monotonic() -> UInt64 { state.now().monotonic }
  func owner(of: Word, ifEqualTo: UInt32) -> UInt64 { 0 }
  func change(_ event: AddressChange, deadline: UInt64) {
    if case .block(let ticket, _, _) = event {
      state.nextContinuation += 1
      let continuation = TarwindContinuationID(value: state.nextContinuation)
      let pending = PendingCall(id: continuation, process: id, threadID: threadID, ticket: ticket,
        object: waitObject, mask: waitMask, name: waitName,
        completionAddress: waitCompletionAddress, completionCapacity: waitCompletionCapacity)
      if deadline != .max {
        pending.timer = state.timers.pointee.arm(deadline: deadline, at: state.now(), tolerance: .strict, cookie: continuation.value)
      }
      state.pending[continuation] = pending
      blocked = continuation
    } else { state.changed(event) }
  }
  func withWaitObject(name: UInt64, mask: UInt32,
    _ body: (UnsafePointer<ObjectHeader>) -> SplitWaitResult) -> SplitWaitResult {
    switch process.handleReader.pinWithinEpoch(name, kind: 0, need: 128) {
    case .invalidHandle: return .completed(failure(2))
    case .wrongType: return .completed(failure(3))
    case .accessDenied: return .completed(failure(4))
    case .found(let grant):
      let object = grant.header
      waitObject = object; waitMask = mask; waitName = name
      let result = body(object)
      if case .blocked = result {
        guard object.pointee.retainIfLive() else { preconditionFailure("lost pinned object") }
      }
      grant.drop { state.retired.append($0) }
      return result
    }
  }
  func observed(_ ticket: SleepTicket) -> UInt32 { waitObject?.pointee.signals ?? 0 }
}

private extension Range where Bound == UInt64 {
  var count64: UInt64 { upperBound - lowerBound }
}

/// The lane-owned synchronous memory provider over the kernel's per-call
/// context. MemorySyncCalls is a struct; the class context is constructed
/// per dispatch exactly as the lane's serialization expects.
extension CallContext {
  /// Thread.sleep as a split wait: the sleeper arms the address queue on a
  /// private key nothing ever wakes, so the only completions are the deadline
  /// itself (success) and cancellation (killed). Immediate expiry is success
  /// without blocking, exactly like a wake that lands before the park.
  func beginThreadSleep(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard words.count == 1 else { return failure(1) }
    let deadline = words[0]
    let key = WaitAddress(frame: (UInt64(1) << 63) | UInt64(threadSlot), offset: 0)
    let result = state.waits.pointee.arm(
      slot: threadSlot, key: key, width: 4, expected: 0, deadline: deadline,
      load: { 0 }, now: { state.now().monotonic },
      change: { change($0, deadline: deadline) })
    switch result {
    case .blocked:
      if let continuation = blocked,
        let wait = state.pending[continuation] { wait.isSleep = true }
      return CallResult() // The gate publishes the saved ticket, never this placeholder.
    case .timeout: return CallResult()
    case .badState, .invalidArgument, .fault: return failure(1)
    }
  }
}

extension CallContext: ThreadControlContext {
  /// A yield inside the serialized harness has no peer to switch to within
  /// the kernel lock; the scheduler heart still accounts the voluntary
  /// preemption exactly as it would with real competitors.
  func yieldNow() {
    if threadID != 0 { _ = state.schedulerHeart.dispatch(now: state.now().monotonic, yield: true) }
  }
  /// Sleeping is interception-dispatched: the provider shape is synchronous
  /// and cannot express the harness's continuation parking, so KernelCalls
  /// handles threadSleep before consulting providers. This entry point is
  /// unreachable and fails loudly rather than silently miscompleting.
  func sleep(until deadline: UInt64) -> Bool {
    fatalError("threadSleep must be interception-dispatched")
  }
  func tlsBase() -> UInt64 { process.tlsBases[threadID] ?? 0 }
  func setTlsBase(_ base: UInt64) { process.tlsBases[threadID] = base }
}

extension CallContext: ThreadObjectContext {
  /// Pin across the body exactly as the provider contract requires; the
  /// registration table keeps the object alive regardless, but the pin is
  /// what orders the read against a concurrent close of the last handle.
  func withThread<R>(
    named: UInt64, need: UInt64, _ body: (UnsafePointer<ObjectHeader>) -> R
  ) -> ObjectLookup<R> {
    switch process.handleReader.pinWithinEpoch(named, kind: TarwinKind.thread, need: need) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .found(let grant):
      let value = body(grant.header)
      grant.drop { state.retired.append($0) }
      return .value(value)
    }
  }
}

extension CallContext: CurrentThreadContext {
  /// The serialized harness already holds the kernel lock for the whole
  /// dispatch, which subsumes the job, process and table writer locks the
  /// lane contract calls out. Thread zero is the bootstrap context: it has
  /// no thread object and therefore no current handle.
  func withCaller<R>(
    _ body: (inout ProcessExecution, borrowing JobTree, UInt64) -> R
  ) -> R? {
    guard threadID != 0 else { return nil }
    return body(&process.execution.pointee, state.jobTree.pointee, threadID)
  }
}

extension CallContext: ThreadManagementContext {
  /// Validation order mirrors the lane contract: state first (a terminated
  /// thread refuses everything), then policy caps, then entitlement, then
  /// the scheduler application itself. Threads never cross processes, so the
  /// target always belongs to the caller's own process — the registration
  /// lookup is still authoritative because a handle can outlive its thread.
  func applyThread(named: UInt64, need: UInt64, operation: ThreadOperation) -> ThreadApplyLookup {
    switch process.handleReader.pinWithinEpoch(named, kind: TarwinKind.thread, need: need) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .found(let grant):
      let koid = grant.header.pointee.koid
      grant.drop { state.retired.append($0) }
      guard let registration = state.threadObjects[koid], !registration.terminated,
        let target = state.processes[registration.process]
      else { return .applied(.badState) }
      switch operation {
      case .kill:
        // No unwinding in either termination path: kill is exit without a
        // chosen code. Machine-thread teardown is the hosted seam's part;
        // the lane lifecycle stop is what join observes.
        return .applied(state.exitThread(koid, code: 0) ? .ok : .badState)
      case .setQos(let qos):
        guard let limits = state.jobTree.pointee.policy(target.execution.pointee.job),
          qos <= UInt32(limits.maxQos)
        else { return .applied(.denied) }
        if qos == 5 {
          guard target.hasRealtimeSchedulingGrant else { return .applied(.notEntitled) }
          // Realtime requires a budget; selecting it again must not discard or
          // replenish an existing reservation.
          guard target.hosted == nil, registration.realtimePolicy != nil else {
            return .applied(.unsupported)
          }
          return .applied(.ok)
        }
        let result = applyScheduling(
          threadID: koid, processID: registration.process, target: target, operation: operation)
        guard result == .ok else { return .applied(result) }
        registration.qos = qos
        registration.realtimePolicy = nil
        _ = state.schedulerHeart.dispatch(now: state.now().monotonic)
        return .applied(.ok)
      case .setRealtime(let period, let computation, let constraint):
        guard target.hasRealtimeSchedulingGrant else { return .applied(.notEntitled) }
        guard let limits = state.jobTree.pointee.policy(target.execution.pointee.job),
          limits.maxQos >= 5
        else { return .applied(.denied) }
        // Jobs carry no realtime reservation cap in the current policy model;
        // the enforced admission is the cluster total inside the heart.
        let result = applyScheduling(
          threadID: koid, processID: registration.process, target: target, operation: operation)
        guard result == .ok else { return .applied(result) }
        registration.qos = 5
        registration.realtimePolicy = (period, computation, constraint)
        _ = state.schedulerHeart.dispatch(now: state.now().monotonic)
        return .applied(.ok)
      }
    }
  }
}

extension CallContext: ObjectPropertyContext {
  func checkObject(named: UInt64, need: UInt64) -> ObjectLookup<Void> {
    switch process.handleReader.pinWithinEpoch(named, kind: 0, need: need) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .found(let grant):
      grant.drop { state.retired.append($0) }
      return .value(())
    }
  }

  func withObject<R>(
    named: UInt64, need: UInt64, _ body: (UnsafePointer<ObjectHeader>) -> R
  ) -> ObjectLookup<R> {
    switch process.handleReader.pinWithinEpoch(named, kind: 0, need: need) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .found(let grant):
      let value = body(grant.header)
      grant.drop { state.retired.append($0) }
      return .value(value)
    }
  }

  /// Topics are per object type and the topic number IS the type number, so a
  /// topic naming a different type than the object is unsupported rather than
  /// a wrong-type handle error. Production is per kind: memory topics come
  /// from the lane composition, which owns size, residency and option truth;
  /// thread topics from the registration and lane phase; everything else is
  /// honestly unsupported until its owning lane wires production.
  func objectInfo(
    named: UInt64, topic: UInt32, version: UInt32,
    address: UInt64, bytesAvailable: UInt64
  ) -> ObjectLookup<ObjectInfoOutcome> {
    withObject(named: named, need: TarwinRights.inspect) { header in
      infoOutcome(
        for: header, topic: topic, version: version,
        address: address, bytesAvailable: bytesAvailable)
    }
  }

  private func infoOutcome(
    for header: UnsafePointer<ObjectHeader>, topic: UInt32, version: UInt32,
    address: UInt64, bytesAvailable: UInt64
  ) -> ObjectInfoOutcome {
    guard topic == header.pointee.kind, version == 1 else { return .unsupported }
    let bytes: [UInt8]?
    switch header.pointee.kind {
    case TarwinKind.memory:
      bytes = state.memoryComposition.memoryInfo(header.pointee.koid)
    case TarwinKind.thread:
      bytes = threadInfo(header.pointee.koid)
    default:
      bytes = nil
    }
    guard let bytes else { return .unsupported }
    guard bytesAvailable >= bytes.count else {
      return .bufferTooSmall(UInt64(bytes.count))
    }
    let copied = bytes.withUnsafeBytes { source in
      writeBytes(to: address, from: source)
    }
    return copied ? .written(UInt64(bytes.count)) : .fault
  }

  /// §7.2 ThreadInfo v1, 48 bytes little-endian. State is the lane phase; qos
  /// and the realtime-era class record live in the registration. Hosted CPU
  /// time comes from the machine thread; logical kernel threads use the heart.
  private func threadInfo(_ koid: UInt64) -> [UInt8]? {
    guard let registration = state.threadObjects[koid] else { return nil }
    let record = state.processes[registration.process]
    guard registration.terminated || record != nil else { return nil }
    let phase = record?.execution.pointee.threadPhase(koid)
    let state32: UInt32 = switch phase {
    case .created: 0
    case .runnable: 1
    case .blocked: 2
    case .terminated, nil: 3
    }
    let cpuTime: UInt64
    if registration.terminated {
      guard let final = registration.finalCpuTime else { return nil }
      cpuTime = final
    } else if let hosted = record?.hosted {
      guard let resources = hosted.threads[koid] else {
        state.host.console("missing host thread for CPU time \(koid)")
        return nil
      }
      switch hosted.task.threadCpuTime(kernelThreadID: resources.kernelThreadID) {
      case .success(let service): cpuTime = service
      case .failure(let error):
        state.host.console("unable to read CPU time for thread \(koid): \(error)")
        return nil
      }
    } else {
      guard let service = state.schedulerHeart.serviceTime(koid, now: state.now().monotonic)
      else { return nil }
      cpuTime = service
    }
    var bytes = [UInt8](repeating: 0, count: 48)
    func put32(_ value: UInt32, _ at: Int) {
      for i in 0..<4 { bytes[at + i] = UInt8((value >> UInt32(8 * i)) & 0xff) }
    }
    func put64(_ value: UInt64, _ at: Int) {
      for i in 0..<8 { bytes[at + i] = UInt8((value >> UInt64(8 * i)) & 0xff) }
    }
    put64(koid, 0)
    put64(registration.processKoid, 8)
    put32(state32, 16)
    put32(registration.qos, 20)
    put64(UInt64(bitPattern: registration.exitCode ?? 0), 24)
    put64(cpuTime, 32)
    return bytes
  }
}

private func memoryCalls(for context: CallContext) -> MemorySyncCalls<HostedMemoryCallContext> {
  MemorySyncCalls(HostedMemoryCallContext(state: context.state, process: context.process, owner: context.id))
}

struct KernelCalls: CallProvider {
  let context: CallContext
  func argumentCount(for n: UInt64) -> UInt32? {
    if n == TarwinCall.portWait { return 4 }
    if let count = HandleCalls(context: context).argumentCount(for: n) { return count }
    if let count = EventCalls(context: context).argumentCount(for: n) { return count }
    if let count = ChannelCreateCalls(context: context).argumentCount(for: n) { return count }
    if let count = ChannelWriteCalls(space: context, memory: context,
      lifecycle: Retirement(state: context.state, process: context.id)).argumentCount(for: n) { return count }
    if let count = ChannelReceiveCalls(space: context, memory: context).argumentCount(for: n) { return count }
    if let count = PortCalls(context: context).argumentCount(for: n) { return count }
    if let count = EndpointSyncCalls(context).argumentCount(for: n) { return count }
    if let count = TimeCalls(clock: context).argumentCount(for: n) { return count }
    if let count = TimerCalls(context: context).argumentCount(for: n) { return count }
    if let count = WaitAsyncCalls(context: context).argumentCount(for: n) { return count }
    if let count = RandomCalls(context: context).argumentCount(for: n) { return count }
    if let count = SystemInfoCalls(context: context).argumentCount(for: n) { return count }
    if let count = LogCalls(context: context).argumentCount(for: n) { return count }
    if let count = ObjectWaitCalls(context: context).argumentCount(for: n) { return count }
    if let count = SplitWaitCalls(context: context).argumentCount(for: n) { return count }
    if n == TarwinCall.threadSleep { return 1 }
    if let count = ThreadControlCalls(context: context).argumentCount(for: n) { return count }
    if let count = ObjectPropertyCalls(context: context).argumentCount(for: n) { return count }
    if let count = ThreadCalls(context: context).argumentCount(for: n) { return count }
    if let count = ThreadCurrentCalls(context: context).argumentCount(for: n) { return count }
    if let count = ThreadManagementCalls(context: context).argumentCount(for: n) { return count }
    if let count = ThreadSpawnCalls(context: context).argumentCount(for: n) { return count }
    if let count = ThreadExitCalls(context: context).argumentCount(for: n) { return count }
    if let count = ProcessExitCalls(context: context).argumentCount(for: n) { return count }
    if let count = ProcessControlCalls(context: context).argumentCount(for: n) { return count }
    if let count = ProcessLaunchCalls(context: context).argumentCount(for: n) { return count }
    if let count = memoryCalls(for: context).argumentCount(for: n) { return count }
    return JobControlCalls(context: context).argumentCount(for: n)
  }
  func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    context.readWords(from: from, into: into)
  }
  func invoke(number n: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    var handles = HandleCalls(context: context)
    if handles.argumentCount(for: n) != nil { return handles.invoke(number: n, words: words) }
    var events = EventCalls(context: context)
    if events.argumentCount(for: n) != nil { return events.invoke(number: n, words: words) }
    var create = ChannelCreateCalls(context: context)
    if create.argumentCount(for: n) != nil { return create.invoke(number: n, words: words) }
    var write = ChannelWriteCalls(space: context, memory: context, lifecycle: Retirement(state: context.state, process: context.id))
    if write.argumentCount(for: n) != nil { return write.invoke(number: n, words: words) }
    var read = ChannelReceiveCalls(space: context, memory: context)
    if read.argumentCount(for: n) != nil { return read.invoke(number: n, words: words) }
    var ports = PortCalls(context: context)
    if ports.argumentCount(for: n) != nil {
      var result = ports.invoke(number: n, words: words)
      if n == TarwinCall.portCancel, words.count == 2, result.status == 0 {
        let endpoints = context.state.networkWorker.cancelOperations(port: words[0], key: words[1])
        result = CallResult(first: result.first + UInt64(endpoints))
      }
      return result
    }
    var endpoints = EndpointSyncCalls(context)
    if endpoints.argumentCount(for: n) != nil { return endpoints.invoke(number: n, words: words) }
    let time = TimeCalls(clock: context)
    if time.argumentCount(for: n) != nil { return time.invoke(number: n, words: words) }
    var timers = TimerCalls(context: context)
    if timers.argumentCount(for: n) != nil { return timers.invoke(number: n, words: words) }
    var waitAsync = WaitAsyncCalls(context: context)
    if waitAsync.argumentCount(for: n) != nil { return waitAsync.invoke(number: n, words: words) }
    var random = RandomCalls(context: context)
    if random.argumentCount(for: n) != nil { return random.invoke(number: n, words: words) }
    var systemInfo = SystemInfoCalls(context: context)
    if systemInfo.argumentCount(for: n) != nil { return systemInfo.invoke(number: n, words: words) }
    var log = LogCalls(context: context)
    if log.argumentCount(for: n) != nil { return log.invoke(number: n, words: words) }
    if n == TarwinCall.threadSleep {
      return context.beginThreadSleep(words)
    }
    var control = ThreadControlCalls(context: context)
    if control.argumentCount(for: n) != nil { return control.invoke(number: n, words: words) }
    var properties = ObjectPropertyCalls(context: context)
    if properties.argumentCount(for: n) != nil { return properties.invoke(number: n, words: words) }
    var threadObject = ThreadCalls(context: context)
    if threadObject.argumentCount(for: n) != nil { return threadObject.invoke(number: n, words: words) }
    var threadCurrent = ThreadCurrentCalls(context: context)
    if threadCurrent.argumentCount(for: n) != nil { return threadCurrent.invoke(number: n, words: words) }
    var management = ThreadManagementCalls(context: context)
    if management.argumentCount(for: n) != nil { return management.invoke(number: n, words: words) }
    var spawn = ThreadSpawnCalls(context: context)
    if spawn.argumentCount(for: n) != nil { return spawn.invoke(number: n, words: words) }
    var exit = ThreadExitCalls(context: context)
    if exit.argumentCount(for: n) != nil { return exit.invoke(number: n, words: words) }
    var processExit = ProcessExitCalls(context: context)
    if processExit.argumentCount(for: n) != nil { return processExit.invoke(number: n, words: words) }
    var processControl = ProcessControlCalls(context: context)
    if processControl.argumentCount(for: n) != nil { return processControl.invoke(number: n, words: words) }
    var processLaunch = ProcessLaunchCalls(context: context)
    if processLaunch.argumentCount(for: n) != nil { return processLaunch.invoke(number: n, words: words) }
    var memoryObject = memoryCalls(for: context)
    if memoryObject.argumentCount(for: n) != nil { return memoryObject.invoke(number: n, words: words) }
    var jobControl = JobControlCalls(context: context)
    if jobControl.argumentCount(for: n) != nil { return jobControl.invoke(number: n, words: words) }
    let result: SplitWaitResult
    if n == TarwinCall.portWait { result = context.beginHostedPortWait(words) }
    else if n == TarwinCall.objectWait { result = ObjectWaitCalls(context: context).begin(number: n, words: words) }
    else { result = SplitWaitCalls(context: context).begin(number: n, words: words) }
    switch result {
    case .completed(let result): return result
    case .blocked: return CallResult() // The gate publishes the saved ticket, never this placeholder.
    }
  }
}

extension KernelState {
  func call(process id: TarwindProcessID, registers: inout TarwinCallRegisters) -> CallOutcome {
    lock.lock()
    defer { lock.unlock() }
    func finish(_ result: CallResult) -> CallOutcome { registers.complete(result); return .completed(result) }
    guard !stopped, let process = processes[id] else { return finish(failure(2)) }
    guard let slot = (0..<64).first(where: { !usedSlots.contains($0) }),
      nextContinuation < UInt64.max, pending.count + completions.count < 4096 else { return finish(failure(33)) }
    usedSlots.insert(slot)
    let context = CallContext(state: self, process: process, id: id, threadID: registers.threadID, slot: slot)
    var provider = KernelCalls(context: context)
    var words = [UInt64](repeating: 0, count: 16)
    let result = words.withUnsafeMutableBufferPointer {
      dispatchCall(isa: .aarch64, savedPC: 0x1004, libraryCode: 0x1000..<0x1010,
        userRange: context.userRange, number: registers.number, registers: registers.arguments,
        scratch: $0, provider: &provider)
    }
    drainRearmEvents()
    drainRetired()
    if let continuation = context.blocked {
      if registers.threadID != 0 { _ = schedulerHeart.block(registers.threadID, now: now().monotonic) }
      return .blocked(continuation)
    }
    usedSlots.remove(slot)
    switch result {
    case .returned(let result): return finish(result)
    case .stopCaller: return .stopped
    case .terminateBadOrigin: return finish(failure(23))
    }
  }
}
