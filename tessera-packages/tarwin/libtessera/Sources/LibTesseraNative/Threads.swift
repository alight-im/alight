import LibTesseraTarwin
import Synchronization
import TarwinABI

// LibTessera.md section 7.

public enum Qos: UInt32, Sendable, Comparable {
  case background = 0
  case utility = 1
  case `default` = 2
  case userInitiated = 3
  case userInteractive = 4
  case realtime = 5
  public static func < (a: Qos, b: Qos) -> Bool { a.rawValue < b.rawValue }
}

public struct ThreadOptions: Sendable {
  /// Zero selects `System.info(.limits).defaultStackSize`.
  public var stackSize: UInt64 = 0
  /// Zero selects one page.
  public var guardSize: UInt64 = 0
  public var qos: Qos = .default
  public var detached = false
  public static let byteCount = 40
  public init() {}
  func encode(into b: UnsafeMutableRawBufferPointer, name: UnsafeRawBufferPointer) {
    Wire.put(stackSize, b, 0)
    Wire.put(guardSize, b, 8)
    Wire.put(qos.rawValue, b, 16)
    Wire.put(UInt32(detached ? 1 : 0), b, 20)
    Wire.put(address(name.baseAddress), b, 24)
    Wire.put(UInt64(name.count), b, 32)
  }
}

public struct RealtimePolicy: Equatable, Sendable {
  public var period, computation, constraint: UInt64
  public init(period: UInt64, computation: UInt64, constraint: UInt64) {
    self.period = period
    self.computation = computation
    self.constraint = constraint
  }
  /// computation ≤ constraint ≤ period, all nonzero: anything else can
  /// never be scheduled.
  public var isValid: Bool {
    computation != 0 && computation <= constraint && constraint <= period
  }
}

public struct ThreadInfo: Equatable, Sendable {
  public enum State: UInt32, Sendable { case created, running, blocked, terminated }
  public var threadId, processId: UInt64
  public var state: UInt32
  public var qos: UInt32
  public var exitCode: Int64
  public var cpuTime: UInt64
  public static let byteCount = 48
  public static let topic = ObjectType.thread.rawValue
  public init(wire b: UnsafeRawBufferPointer) {
    threadId = Wire.u64(b, 0)
    processId = Wire.u64(b, 8)
    state = Wire.u32(b, 16)
    qos = Wire.u32(b, 20)
    exitCode = Wire.i64(b, 24)
    cpuTime = Wire.u64(b, 32)
  }

  /// Strictly decode a complete version-1 object record. The state and QoS
  /// enumerations are closed for this version and the trailing reserved word
  /// must remain zero; impossible producer state is never exposed as valid
  /// scheduler evidence.
  public init?(strictWire b: UnsafeRawBufferPointer) {
    guard b.count == Self.byteCount else { return nil }
    self.init(wire: b)
    guard ThreadInfo.State(rawValue: state) != nil,
      Qos(rawValue: qos) != nil,
      Wire.u64(b, 40) == 0
    else { return nil }
  }
}

extension LibTessera {
  /// The index's fused `Thread.spawn` call: the kernel builds the stack from
  /// the options and starts the thread with no thread-local storage of
  /// LibTessera's. Code compiled from TVISA needs the control block and TLS
  /// that `threadSpawn(…runtime:)` sets up; this form serves threads that
  /// touch neither.
  public mutating func threadSpawnInKernel(
    entry: UInt64, argument: UInt64, options: ThreadOptions = ThreadOptions(),
    name: UnsafeRawBufferPointer = UnsafeRawBufferPointer(start: nil, count: 0)
  ) throws(TesseraError) -> Handle {
    guard entry != 0 else { throw TesseraError(.invalidArgument) }
    guard name.count <= 64 else { throw TesseraError(.nameTooLong) }
    guard wireValidUTF8(name) else { throw TesseraError(.invalidArgument) }
    return try withRecord(ThreadOptions.byteCount) { (bytes) throws(TesseraError) in
      options.encode(into: bytes, name: name)
      return Handle(
        raw: try call(TarwinCall.threadSpawn, entry, argument, address(bytes.baseAddress)).first)
    }
  }

  public mutating func threadExit(code: Int64) -> Never {
    // The kernel never resumes an exited thread. Should a gate return,
    // nothing after this point may run user code.
    while true {
      _ = gate.enter(
        number: TarwinCall.threadExit, registers: CallRegisters(UInt64(bitPattern: code)))
    }
  }

  /// A borrowed handle: never close it.
  public mutating func threadCurrent() -> Handle {
    Handle(raw: gate.enter(number: TarwinCall.threadCurrent, registers: CallRegisters()).first)
  }

  public mutating func threadId(_ thread: Handle) throws(TesseraError) -> UInt64 {
    try call(TarwinCall.threadId, thread.raw).first
  }

  /// The thread's fixed version-1 `Object.info` record, typed as
  /// `ThreadInfo`. This is a convenience over the generic query only in
  /// schema selection; rights and object validity remain the kernel's
  /// judgment.
  ///
  /// The record is live scheduler and lifecycle state. Thread handles are
  /// not transferable, so the query is meaningful to the owning process; the
  /// kernel refuses a thread record whose owning lock is not the caller's.
  public mutating func threadInfo(_ thread: Handle) throws(TesseraError) -> ThreadInfo {
    try objectRecord(thread, topic: ThreadInfo.topic, byteCount: ThreadInfo.byteCount) {
      (bytes) throws(TesseraError) in
      guard let info = ThreadInfo(strictWire: bytes) else {
        throw TesseraError(.badState, subsystem: .kernel)
      }
      return info
    }
  }

  public mutating func threadSetQos(_ thread: Handle, qos: Qos) throws(TesseraError) {
    _ = try call(TarwinCall.threadSetQos, thread.raw, UInt64(qos.rawValue))
  }

  public mutating func threadSetRealtime(_ thread: Handle, policy: RealtimePolicy)
    throws(TesseraError)
  {
    guard policy.isValid else { throw TesseraError(.invalidArgument) }
    _ = try call(
      TarwinCall.threadSetRealtime, thread.raw, policy.period, policy.computation,
      policy.constraint)
  }

  /// Sleeps until the Monotonic instant `deadline`.
  public mutating func threadSleep(deadline: UInt64) throws(TesseraError) {
    _ = try call(TarwinCall.threadSleep, deadline)
  }

  public mutating func threadYield() {
    _ = gate.enter(number: TarwinCall.threadYield, registers: CallRegisters())
  }

  public mutating func threadKill(_ thread: Handle) throws(TesseraError) {
    _ = try call(TarwinCall.threadKill, thread.raw)
  }

  public mutating func threadTlsBase() -> UInt64 {
    gate.enter(number: TarwinCall.threadTlsBase, registers: CallRegisters()).first
  }

  public mutating func threadSetTlsBase(_ base: UInt64) throws(TesseraError) {
    _ = try call(TarwinCall.threadSetTlsBase, base)
  }

  // MARK: Sync

  /// Blocks while `*address == expected`. A word that already differs is
  /// answered `badState` here, with no kernel entry (Tarwin.md section
  /// 10.4); the kernel repeats the comparison under its queue lock, so a
  /// change between this load and the entry is never lost.
  public mutating func syncWait32(
    _ word: UnsafePointer<Atomic<UInt32>>, expected: UInt32, deadline: UInt64
  ) throws(TesseraError) {
    guard word.pointee.load(ordering: .sequentiallyConsistent) == expected else {
      throw TesseraError(.badState, subsystem: .kernel)
    }
    _ = try call(TarwinCall.syncWait32, address(word), UInt64(expected), deadline)
  }

  public mutating func syncWait64(
    _ word: UnsafePointer<Atomic<UInt64>>, expected: UInt64, deadline: UInt64
  ) throws(TesseraError) {
    guard word.pointee.load(ordering: .sequentiallyConsistent) == expected else {
      throw TesseraError(.badState, subsystem: .kernel)
    }
    _ = try call(TarwinCall.syncWait64, address(word), expected, deadline)
  }

  /// Wakes up to `count` waiters (`UInt32.max` wakes all); returns how many.
  public mutating func syncWake(address at: UInt64, count: UInt32) throws(TesseraError) -> UInt32 {
    UInt32(truncatingIfNeeded: try call(TarwinCall.syncWake, at, UInt64(count)).first)
  }

  /// Wakes `wakeCount` waiters of `address` and moves up to `requeueCount`
  /// of the rest onto `target` without waking them.
  public mutating func syncRequeue(
    address at: UInt64, wakeCount: UInt32, target: UInt64, requeueCount: UInt32
  ) throws(TesseraError) -> UInt32 {
    UInt32(
      truncatingIfNeeded: try call(
        TarwinCall.syncRequeue, at, UInt64(wakeCount), target, UInt64(requeueCount)
      ).first)
  }
}

/// The priority-inheritance lock word of Tarwin.md section 15.2: the owner's
/// thread identifier in bits 0–30 and the waiters flag in bit 31. Locking and
/// unlocking an uncontended word never enter the kernel; a waiter blocks in
/// `Sync.wait32` on the word, which is what lets the kernel donate the
/// waiter's scheduling context to the owner it reads there.
public enum OwnerLock {
  public static let waiters: UInt32 = 1 << 31
  public static let ownerMask: UInt32 = waiters - 1

  @inline(__always)
  private static func validThread(_ thread: UInt32) -> Bool {
    thread != 0 && thread & waiters == 0
  }

  /// True when the word was free and now names `thread` as owner. A thread
  /// identifier outside bits 0–30 is refused rather than truncated: accepting
  /// it could make one thread's ownership indistinguishable from another's.
  @inline(__always)
  public static func tryLock(_ word: UnsafePointer<Atomic<UInt32>>, thread: UInt32) -> Bool {
    guard validThread(thread) else { return false }
    return word.pointee.compareExchange(
      expected: 0, desired: thread, ordering: .sequentiallyConsistent
    ).exchanged
  }

  /// Acquires the word for `thread` (a nonzero identifier that fits 31
  /// bits), blocking until the Monotonic `deadline`.
  public static func lock<G: NativeGate>(
    _ word: UnsafePointer<Atomic<UInt32>>, thread: UInt32, deadline: UInt64 = Deadline.never,
    kernel: inout LibTessera<G>
  ) throws(TesseraError) {
    guard validThread(thread) else { throw TesseraError(.invalidArgument) }
    let me = thread
    // Once this thread has slept on the word, others may still be asleep
    // behind it: it then takes the word with the waiters flag kept, so its
    // own unlock wakes the next one.
    var desired = me
    while true {
      let (exchanged, seen) = word.pointee.compareExchange(
        expected: 0, desired: desired, ordering: .sequentiallyConsistent)
      if exchanged { return }
      // Re-entry would wait on a word this thread alone can release.
      guard seen & ownerMask != me else { throw TesseraError(.badState) }
      let contended = seen | waiters
      if seen != contended {
        let (marked, _) = word.pointee.compareExchange(
          expected: seen, desired: contended, ordering: .sequentiallyConsistent)
        if !marked { continue }
      }
      desired = me | waiters
      do throws(TesseraError) {
        try kernel.syncWait32(word, expected: contended, deadline: deadline)
      } catch {
        // BadState is the word changing under us: simply look again.
        guard error.code == .badState else { throw error }
      }
    }
  }

  /// Releases a word `thread` owns, waking one waiter only when the
  /// waiters flag says there is one. Release is one compare-exchange loop:
  /// a waiter may publish the flag while the owner is leaving, and dropping
  /// that publication would break the wake chain.
  public static func unlock<G: NativeGate>(
    _ word: UnsafePointer<Atomic<UInt32>>, thread: UInt32, kernel: inout LibTessera<G>
  ) throws(TesseraError) {
    guard validThread(thread) else { throw TesseraError(.invalidArgument) }
    let me = thread
    while true {
      // The uncontended release remains the single compare-exchange it was
      // before a waiter arrived. A miss can only mean the waiters flag was
      // published: no other thread can change the owner field while `me`
      // owns the word.
      let (released, seen) = word.pointee.compareExchange(
        expected: me, desired: 0, ordering: .sequentiallyConsistent)
      if released { return }
      guard seen & ownerMask == me else { throw TesseraError(.badState) }
      guard word.pointee.compareExchange(
        expected: seen, desired: 0, ordering: .sequentiallyConsistent
      ).exchanged else { continue }
      _ = try kernel.syncWake(address: address(word), count: 1)
      return
    }
  }
}
