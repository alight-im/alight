import Synchronization
import TarwinCallKernel
import TarwinIPC
import TarwinIoCompletion
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyscall

/// The lock classes of the stream space (Tarwin §15.1), 25 and 26 of the
/// call kernel's range. A stream's lock is taken under a process's lock (a
/// destruction) and over a port's; the gate is a leaf.
extension LockClass {
  /// `StreamRecord.lock`.
  public static var streamRecord: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(25) }
  }
  /// The stream pool's gate.
  public static var streamGate: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(26) }
  }
}

/// What the stream calls need from the kernel besides the call machine: its
/// ports, the owner of Memory objects and the route to the Devices service.
public protocol StreamCallMachine: CallMachine {
  associatedtype Ports: IoPorts & ~Copyable
  /// The kernel's ports, by koid.
  @_semantics("tarwin.context.any") func ports() -> Ports
  /// Whether `memory` can be a ring slot of `bytes` bytes: it is
  /// DeviceShareable and at least that long (LibTessera §16.1). The caller
  /// holds a reference for this call only. It runs inside the object
  /// space's read epoch and does not sleep.
  @_semantics("tarwin.context.any")
  func streamBuffer(_ memory: UnsafePointer<ObjectHeader>, bytes: UInt64) -> Bool
  /// `Device.list`, `Stream.open` and `Stream.control` are the Devices
  /// service's (LibTessera §16.3; Tarwin §25.4: it enforces the class
  /// entitlements): the kernel hands the call to its channel. `words` are
  /// the call's argument words, already range-checked, with handle names
  /// replaced by nothing: `stream` is the koid of the client end a
  /// `Stream.control` names, zero for the other two, and `port` the koid of
  /// the completion port. Answers `.submitted` once the service owns the
  /// completion.
  func forwardStream(
    number: UInt64, words: UnsafeBufferPointer<UInt64>, process: UInt64, stream: UInt64,
    port: UInt64
  ) -> StreamOutcome
}

/// The two ends of a stream.
public enum StreamEnd: Int, Sendable {
  /// The application's end: LibTessera's `Stream` calls.
  case client = 0
  /// The end of the service or driver producing or consuming the data.
  case device = 1
}

/// What `Stream.next` hands the device end.
public enum StreamEventKind: UInt32, Sendable {
  /// A slot the client enqueued; the packet follows.
  case slot = 1
  /// The stream started or stopped; the new state follows.
  case state = 2
  /// The client asked for a flush: finish what is held.
  case flush = 4
  /// The client asked for a reconfiguration; the descriptor follows.
  case reconfigure = 5
}

/// One event taken from a stream for its device end, as `Stream.next`
/// writes it: 112 bytes, the kind in the low half of the first word and the
/// slot index in the high half, then 96 bytes of payload from offset 16 (a
/// `StreamPacket`, a state or a `StreamDescriptor`).
public struct StreamEvent {
  public var words = InlineArray<14, UInt64>(repeating: 0)
  var kind: StreamEventKind = .state
  var slot = 0
  var generation: UInt64 = 0
  @_semantics("tarwin.context.any")
  init() {}
}

/// A completion the space owes a port.
struct StreamDone: ~Copyable {
  var reservation: IoReservation
  var error: UInt32
  var result0: UInt64 = 0
  var result1: UInt64 = 0
  var aux: UInt64 = 0
  var detail: UInt64 = 0
}

/// The outcome of a state change: a refusal, or the caller's own completion
/// to deliver once the space has settled.
enum StreamStep: ~Copyable {
  case failed(StreamOutcome)
  case done(IoReservation?)
}

/// One ring slot of a stream.
@safe
public struct StreamSlot: ~Copyable {
  // All under the stream's lock. The reference to the Memory object is the
  // stream's own.
  fileprivate var memory: UnsafePointer<ObjectHeader>? = nil
  fileprivate var owner = StreamSlot.fresh
  fileprivate var next = -1
  // The run it was enqueued in, its place in the enqueue order and when.
  fileprivate var run: UInt64 = 0
  fileprivate var order: UInt64 = 0
  fileprivate var enqueuedAt: UInt64 = 0
  fileprivate var timestamp: UInt64 = 0
  fileprivate var meta: UInt64 = 0
  fileprivate var sequence: UInt64 = 0
  fileprivate var error: UInt32 = 0
  fileprivate var reservation: IoReservation? = nil

  // In the client's hands, empty or as the device returned it.
  fileprivate static var fresh: UInt8 { @_semantics("tarwin.context.any") get { 0 } }
  fileprivate static var filled: UInt8 { @_semantics("tarwin.context.any") get { 3 } }
  // Enqueued and waiting for the device; in the device's hands; returned,
  // its completion not yet delivered.
  fileprivate static var queued: UInt8 { @_semantics("tarwin.context.any") get { 1 } }
  fileprivate static var held: UInt8 { @_semantics("tarwin.context.any") get { 2 } }
  fileprivate static var done: UInt8 { @_semantics("tarwin.context.any") get { 4 } }

  @_semantics("tarwin.context.any")
  public init() {}
}

/// The space's record for one stream.
public struct StreamRecord: ~Copyable {
  fileprivate let lock = KernelSpinLock(class: .streamRecord)
  // Everything below is under the lock, but `next`, which is the gate's.
  fileprivate var live = false
  fileprivate var clientGone = false
  fileprivate var deviceGone = false
  // Counts every use of the record, so an event taken from one stream is
  // never put back into its successor.
  fileprivate var generation: UInt64 = 0
  fileprivate var state: UInt32 = 0
  fileprivate var descriptor = InlineArray<12, UInt64>(repeating: 0)
  fileprivate var wanted = InlineArray<12, UInt64>(repeating: 0)
  fileprivate var count = 0
  // The enqueued slots, oldest first, and the returned ones.
  fileprivate var head = -1
  fileprivate var tail = -1
  fileprivate var doneHead = -1
  fileprivate var doneTail = -1
  fileprivate var queued = 0
  fileprivate var held = 0
  fileprivate var returned = 0
  fileprivate var filled = 0
  fileprivate var run: UInt64 = 1
  fileprivate var order: UInt64 = 0
  // What `Stream.next` has still to tell the device end.
  fileprivate var events: UInt32 = 0
  fileprivate var loss = false
  fileprivate var reconfiguring = false
  fileprivate var answered = false
  fileprivate var answer: UInt32 = 0
  fileprivate var flush: IoReservation? = nil
  fileprivate var reconfigure: IoReservation? = nil
  fileprivate var latency: UInt64 = 0
  fileprivate var dropped: UInt64 = 0
  fileprivate var delivered: UInt64 = 0
  fileprivate var underruns: UInt64 = 0
  // Which ends' signals changed since they were last published.
  fileprivate var dirty: UInt32 = 0
  // The owner and exact fixed bytes admitted while this record is occupied.
  // They are write-once for a creation and are consumed only by reclamation,
  // so neither end's early destruction can release shared storage memory.
  fileprivate var chargedOwnerJob: UInt64 = 0
  fileprivate var chargedMemory: UInt64 = 0
  fileprivate var next = -1

  fileprivate static var stateEvent: UInt32 { @_semantics("tarwin.context.any") get { 1 } }
  fileprivate static var flushEvent: UInt32 { @_semantics("tarwin.context.any") get { 2 } }
  fileprivate static var reconfigureEvent: UInt32 {
    @_semantics("tarwin.context.any") get { 4 }
  }

  @_semantics("tarwin.context.any")
  public init() {}

  fileprivate var dead: Bool { @_semantics("tarwin.context.any") get { clientGone || deviceGone } }
  fileprivate var klass: UInt32 {
    @_semantics("tarwin.context.any") get { UInt32(truncatingIfNeeded: descriptor[0]) }
  }
  fileprivate var size: UInt64 { @_semantics("tarwin.context.any") get { descriptor[2] >> 32 } }
}

/// The shape refusal or validated shape of a descriptor copied from a
/// caller. Impossible ring shape is `invalidArgument`; a size beyond the
/// fixed stream ceiling is `outOfRange`.
enum StreamShapeAssessment {
  case valid(StreamShape)
  case refused(StreamOutcome)
}

/// The validated fixed part of a `StreamDescriptor` (LibTessera §16.2), held
/// as its twelve little-endian words.
public struct StreamShape {
  public let words: InlineArray<12, UInt64>

  /// The largest buffer size a stream descriptor may carry. This fixed
  /// 64 MiB stream ceiling is independent of a device or memory object's
  /// smaller or larger usable size.
  public static let maximumBufferSize: UInt64 = 64 * 1024 * 1024

  /// Nil unless the class is one of the five, the buffer count is 2 to 32,
  /// the buffer size is no larger than the stream ceiling, only the three
  /// defined flags are set and the reserved word is zero. A real ring's
  /// size must be nonzero (the producer has computed it); a client
  /// reconfiguration request may leave it zero.
  @_semantics("tarwin.context.any")
  public init?(_ words: InlineArray<12, UInt64>, requireNonzeroBufferSize: Bool = true) {
    let count = words[2] & 0xffff_ffff
    let size = words[2] >> 32
    guard words[0] & 0xffff_ffff <= 4, (2...32).contains(count),
      size != 0 || !requireNonzeroBufferSize, size <= Self.maximumBufferSize,
      words[3] & 0xffff_ffff & ~7 == 0, words[3] >> 32 == 0
    else { return nil }
    self.words = words
  }

  /// Classify the descriptor fields exactly as a LibTessera caller does:
  /// impossible class, count, flags or reserved bits are malformed before
  /// the fixed size ceiling is considered. Zero size is malformed only when
  /// the descriptor must already describe a real ring.
  @_semantics("tarwin.context.any")
  static func assess(
    _ words: InlineArray<12, UInt64>, requireNonzeroBufferSize: Bool = true
  ) -> StreamShapeAssessment {
    let count = words[2] & 0xffff_ffff
    let size = words[2] >> 32
    guard words[0] & 0xffff_ffff <= 4, (2...32).contains(count),
      words[3] & 0xffff_ffff & ~7 == 0, words[3] >> 32 == 0
    else { return .refused(.invalidArgument) }
    if requireNonzeroBufferSize && size == 0 { return .refused(.invalidArgument) }
    if size > Self.maximumBufferSize { return .refused(.outOfRange) }
    guard let shape = Self(words, requireNonzeroBufferSize: requireNonzeroBufferSize) else {
      return .refused(.invalidArgument)
    }
    return .valid(shape)
  }

  public var deviceClass: UInt32 {
    @_semantics("tarwin.context.any") get { UInt32(truncatingIfNeeded: words[0]) }
  }
  public var bufferCount: Int {
    @_semantics("tarwin.context.any") get { Int(words[2] & 0xffff_ffff) }
  }
  public var bufferSize: UInt64 { @_semantics("tarwin.context.any") get { words[2] >> 32 } }
  /// The application fills the buffers: audio output and haptics.
  public var isOutput: Bool {
    @_semantics("tarwin.context.any") get { StreamShape.isOutput(deviceClass) }
  }
  @_semantics("tarwin.context.any")
  static func isOutput(_ deviceClass: UInt32) -> Bool { deviceClass == 2 || deviceClass == 4 }
}

/// The Memory objects of a ring, each with a reference the holder owns.
@safe
public struct StreamBuffers {
  // Invariant: Storage of exactly the element type, initialized before any read.
  var headers = unsafe InlineArray<32, UnsafePointer<ObjectHeader>?>(repeating: nil)
  @_semantics("tarwin.context.any")
  init() {}
}

/// The kernel's Stream objects (Tarwin §31, "Device streams"; LibTessera
/// §16): rings of Memory buffers between the service or driver producing a
/// stream and its client, whose ownership passes back and forth as
/// completions.
///
/// A stream is two objects of type Stream, its client end and its device
/// end, over one record. The client hands a slot to the device with
/// `Stream.enqueue`; the device end takes it with `Stream.next` while the
/// stream runs and returns it with `Stream.complete`, which is the client's
/// completion. The kernel, not either party, decides who holds a slot: a
/// slot is enqueued only from the client's hands and completed only from the
/// device's, a stopped stream hands the device nothing and returns what was
/// enqueued with `Cancelled`, and a gap the device reports (`Stream.lost`)
/// raises `OVERRUN` on the client end until a completion has carried it.
///
/// Nothing is allocated. A destroyed stream keeps its pool slot and its
/// Memory references until every handle lookup that could still see its
/// headers has left the object space's read epoch (`reclaim`).
///
/// The kernel's `CallMachine.destroy` routes a `Stream` to `destroy`, and
/// its `objectInfo` to `info`.
///
/// Locks, outermost first: a process's handle-table lock, a stream's lock,
/// then a port's or the gate. No completion is delivered and no waiter woken
/// under a stream's lock.
@safe
public struct KernelStreamSpace: ~Copyable, @unchecked Sendable {
  /// The rights of a new stream handle, either end.
  public static var streamRights: UInt64 {
    @_semantics("tarwin.context.any") get {
      TarwinRights.duplicate | TarwinRights.transfer | TarwinRights.read | TarwinRights.write
        | TarwinRights.wait | TarwinRights.inspect | TarwinRights.manage
    }
  }
  /// The ring slots a stream may have (LibTessera §16.2).
  public static var slotsPerStream: Int { @_semantics("tarwin.context.any") get { 32 } }

  /// The fixed memory one occupied stream registration charges its owner job:
  /// its record, both object headers and the full per-record ring-slot slice.
  /// Slots are dedicated storage rather than shared capacity, so the number is
  /// independent of how many buffers the stream's shape uses.
  public static var memoryPerStream: UInt64 {
    @_semantics("tarwin.context.any") get {
      UInt64(
        MemoryLayout<StreamRecord>.stride + MemoryLayout<ObjectHeader>.stride * 2
          + MemoryLayout<StreamSlot>.stride * slotsPerStream)
    }
  }

  public let objects: UnsafePointer<KernelObjectSpace>
  private let koids: UnsafePointer<KoidSource>
  private let records: UnsafeMutablePointer<StreamRecord>
  private let headers: UnsafeMutablePointer<ObjectHeader>
  private let slots: UnsafeMutablePointer<StreamSlot>
  public let capacity: Int

  private let gate = KernelSpinLock(class: .streamGate)
  // Under the gate; -1 ends a chain.
  private let freeHead = Atomic<Int>(-1)
  private let retiredHead = Atomic<Int>(-1)
  private let graceHead = Atomic<Int>(-1)
  private let graceTicket = Atomic<UInt64>(0)
  // Read without the gate.
  private let retired = Atomic<Int>(0)
  private let used = Atomic<Int>(0)

  /// All storage is the caller's, pinned for the life of the space and
  /// reached only through it: one record per stream, two headers per stream
  /// and `slotsPerStream` slots per stream.
  // Invariant: The caller's promise above, taken once. Every index used
  // below is inside the counts checked here.
  @_semantics("tarwin.context.any")
  public init?(
    objects: UnsafePointer<KernelObjectSpace>, koids: UnsafePointer<KoidSource>,
    records: UnsafeMutableBufferPointer<StreamRecord>,
    headers: UnsafeMutableBufferPointer<ObjectHeader>,
    slots: UnsafeMutableBufferPointer<StreamSlot>
  ) {
    guard let recordBase = records.baseAddress, let headerBase = headers.baseAddress,
      let slotBase = slots.baseAddress, records.count > 0,
      headers.count == records.count * 2,
      slots.count == records.count * KernelStreamSpace.slotsPerStream
    else { return nil }
    unsafe self.objects = objects
    unsafe self.koids = koids
    unsafe self.records = recordBase
    unsafe self.headers = headerBase
    unsafe self.slots = slotBase
    capacity = records.count
    var index = 0
    while index < slots.count {
      unsafe (slotBase + index).initialize(to: StreamSlot())
      index += 1
    }
    index = 0
    while index < records.count {
      unsafe (recordBase + index).initialize(to: StreamRecord())
      unsafe recordBase[index].next = index + 1 < records.count ? index + 1 : -1
      index += 1
    }
    freeHead.store(0, ordering: .relaxed)
  }

  /// Streams that exist: created and not yet returned to the pool.
  public var streamCount: Int {
    @_semantics("tarwin.context.any") get { used.load(ordering: .acquiring) }
  }
  /// Destroyed streams whose records `reclaim` has still to return.
  public var retiredCount: Int {
    @_semantics("tarwin.context.any") get { retired.load(ordering: .acquiring) }
  }

  /// The header of one end of stream `stream`.
  // Invariant: `stream` is below the capacity.
  @_semantics("tarwin.context.any")
  public func header(of stream: Int, _ end: StreamEnd) -> UnsafePointer<ObjectHeader> {
    unsafe UnsafePointer(headers + (stream * 2 + end.rawValue))
  }

  /// Which stream and end `header` is. Nil when it is not one of the
  /// space's.
  // Invariant: The addresses are compared and subtracted, never followed.
  @_semantics("tarwin.context.any")
  public func locate(_ header: UnsafePointer<ObjectHeader>) -> (stream: Int, end: StreamEnd)? {
    let first = unsafe UInt(bitPattern: headers)
    let address = UInt(bitPattern: header)
    let stride = UInt(MemoryLayout<ObjectHeader>.stride)
    guard address >= first, (address - first) % stride == 0 else { return nil }
    let index = Int((address - first) / stride)
    guard index < capacity * 2 else { return nil }
    return (index / 2, index & 1 == 0 ? .client : .device)
  }

  // Invariant: `stream` is below the capacity and `slot` below the slots of
  // one stream.
  @_semantics("tarwin.context.any")
  private func at(_ stream: Int, _ slot: Int) -> Int {
    stream * KernelStreamSpace.slotsPerStream + slot
  }

  // MARK: Signals

  // Caller holds the stream's lock. Recomputes both ends' signals from the
  // record and notes the ends whose word changed.
  // Invariant: `stream` is below the capacity; a header is written only
  // while its end exists.
  @_semantics("tarwin.context.any")
  private func refresh(_ stream: Int) {
    let all =
      TarwinSignal.readable | TarwinSignal.writable | TarwinSignal.error
      | TarwinSignal.overrun
    if unsafe !records[stream].clientGone {
      var word: UInt32 = 0
      let inHand = unsafe records[stream].count - records[stream].queued - records[stream].held
        - records[stream].returned
      if unsafe !records[stream].deviceGone, unsafe !records[stream].reconfiguring, inHand > 0 {
        word |= TarwinSignal.writable
      }
      if unsafe records[stream].filled > 0 { word |= TarwinSignal.readable }
      if unsafe records[stream].deviceGone { word |= TarwinSignal.error }
      if unsafe records[stream].loss { word |= TarwinSignal.overrun }
      let header = unsafe headers + stream * 2
      if unsafe header.pointee.signals & all != word {
        _ = unsafe header.pointee.updateSignals(clear: all, set: word)
        unsafe records[stream].dirty |= 1
      }
    }
    if unsafe !records[stream].deviceGone {
      var word: UInt32 = 0
      if unsafe !records[stream].clientGone {
        if unsafe records[stream].events != 0 || live(stream) != -1 {
          word |= TarwinSignal.readable
        }
        if unsafe records[stream].held > 0 { word |= TarwinSignal.writable }
      } else {
        word |= TarwinSignal.error
      }
      let header = unsafe headers + (stream * 2 + 1)
      if unsafe header.pointee.signals & all != word {
        _ = unsafe header.pointee.updateSignals(clear: all, set: word)
        unsafe records[stream].dirty |= 2
      }
    }
  }

  // Caller holds the stream's lock. The slot `Stream.next` would hand out:
  // the oldest enqueued one of the current run of a running stream, or -1.
  // Invariant: `stream` is below the capacity; `head` is a slot of it.
  @_semantics("tarwin.context.any")
  private func live(_ stream: Int) -> Int {
    let head = unsafe records[stream].head
    guard unsafe records[stream].state == 1, head != -1,
      unsafe slots[at(stream, head)].run == records[stream].run
    else { return -1 }
    return head
  }

  /// Wake the waiters of the ends whose signals changed since the last
  /// call. No lock is held.
  // Invariant: `stream` is below the capacity; the headers are the pool's
  // pinned storage, and a destroyed end has no waiter to wake.
  @_semantics("tarwin.context.any")
  func publish<M: StreamCallMachine>(_ stream: Int, machine: M) {
    unsafe records[stream].lock.lock()
    let dirty = unsafe records[stream].dirty
    unsafe records[stream].dirty = 0
    unsafe records[stream].lock.unlock()
    var end = 0
    while end < 2 {
      if dirty & (1 << UInt32(end)) != 0 {
        let header = unsafe UnsafePointer(headers + (stream * 2 + end))
        _ = unsafe wakeObjectWaiters(
          objects.pointee.objectWaits, object: header,
          change: { machine.schedule($0, deadline: .max) })
        unsafe machine.signalsChanged(header)
      }
      end += 1
    }
  }

  // MARK: Completions

  // Caller holds the stream's lock. Appends `slot`, which leaves the queue
  // or the device's hands, to the returned slots with the completion's
  // error.
  // Invariant: `stream` and `slot` are in range.
  @_semantics("tarwin.context.any")
  private func giveBack(_ stream: Int, _ slot: Int, error: UInt32) {
    let i = at(stream, slot)
    unsafe slots[i].owner = StreamSlot.done
    unsafe slots[i].error = error
    unsafe slots[i].next = -1
    let tail = unsafe records[stream].doneTail
    if tail == -1 {
      unsafe records[stream].doneHead = slot
    } else {
      unsafe slots[at(stream, tail)].next = slot
    }
    unsafe records[stream].doneTail = slot
    unsafe records[stream].returned += 1
  }

  // The next completion the stream owes, taken under its lock: a returned
  // slot, a slot a stop left enqueued, a flush with nothing outstanding, an
  // answered reconfiguration, or what an end's death leaves pending.
  // Invariant: `stream` is below the capacity; chain links are its slots.
  @_semantics("tarwin.context.any")
  private func owed(_ stream: Int) -> StreamDone? {
    unsafe records[stream].lock.lock()
    defer { unsafe records[stream].lock.unlock() }
    while true {
      // A stop leaves the slots of earlier runs at the head of the queue.
      let head = unsafe records[stream].head
      if head != -1, unsafe slots[at(stream, head)].run != records[stream].run {
        unsafe records[stream].head = slots[at(stream, head)].next
        if unsafe records[stream].head == -1 { unsafe records[stream].tail = -1 }
        unsafe records[stream].queued -= 1
        giveBack(stream, head, error: 26)
        continue
      }
      let slot = unsafe records[stream].doneHead
      if slot != -1 {
        let i = at(stream, slot)
        unsafe records[stream].doneHead = slots[i].next
        if unsafe records[stream].doneHead == -1 { unsafe records[stream].doneTail = -1 }
        unsafe records[stream].returned -= 1
        let error = unsafe slots[i].error
        let kept = error == 0 || error == 73 || error == 74
        if kept, unsafe !StreamShape.isOutput(records[stream].klass) {
          unsafe slots[i].owner = StreamSlot.filled
          unsafe records[stream].filled += 1
        } else {
          unsafe slots[i].owner = StreamSlot.fresh
        }
        refresh(stream)
        guard let reservation = unsafe slots[i].reservation.take() else { continue }
        return unsafe StreamDone(
          reservation: reservation, error: error, result0: UInt64(slot),
          result1: slots[i].timestamp, aux: slots[i].meta, detail: error == 0 ? 0 : UInt64(slot))
      }
      let idle = unsafe records[stream].queued + records[stream].held == 0
      let dead = unsafe records[stream].dead
      if unsafe records[stream].flush != nil, idle || dead {
        let error: UInt32 =
          unsafe records[stream].deviceGone ? 70 : unsafe records[stream].clientGone ? 26 : 0
        unsafe records[stream].events &= ~StreamRecord.flushEvent
        refresh(stream)
        guard let reservation = unsafe records[stream].flush.take() else { continue }
        return StreamDone(reservation: reservation, error: error)
      }
      if unsafe records[stream].reconfigure != nil,
        unsafe records[stream].answered || records[stream].dead
      {
        let error: UInt32 =
          unsafe records[stream].deviceGone
          ? 70 : unsafe records[stream].clientGone ? 26 : unsafe records[stream].answer
        unsafe records[stream].answered = false
        unsafe records[stream].reconfiguring = false
        unsafe records[stream].events &= ~StreamRecord.reconfigureEvent
        refresh(stream)
        guard let reservation = unsafe records[stream].reconfigure.take() else { continue }
        return unsafe StreamDone(
          reservation: reservation, error: error, result1: records[stream].size,
          aux: UInt64(records[stream].count))
      }
      return nil
    }
  }

  /// Deliver every completion the stream owes, then publish its signals.
  /// No lock is held. One step per completion.
  @_semantics("tarwin.context.any")
  func settle<M: StreamCallMachine>(_ stream: Int, machine: M) {
    while let done = owed(stream) { finish(done, machine: machine) }
    publish(stream, machine: machine)
  }

  @_semantics("tarwin.context.any")
  func finish<M: StreamCallMachine>(_ done: consuming StreamDone, machine: M) {
    var ports = machine.ports()
    let error = done.error
    let result0 = done.result0
    let result1 = done.result1
    let aux = done.aux
    let detail = done.detail
    done.reservation.finish(at: machine.monotonic(), ports: &ports) {
      var packet = PortPacket()
      packet.error = error
      packet.subsystem = error == 0 ? 0 : 1
      packet.result0 = result0
      packet.result1 = result1
      packet.aux = aux
      packet.detail = detail
      return packet
    }
  }

  // MARK: Creation

  /// Make a stream of `shape` over `buffers`, whose references become the
  /// stream's. Both ends carry the creator's reference until it installs
  /// their handles. Nil when no stream is free, the owner refuses the fixed
  /// memory or the koids ran out; the references are then still the caller's.
  /// The stream's complete fixed registration is charged once, before either
  /// object identity is issued, and remains charged until record reclamation.
  // Invariant: The record is off the free chain and nothing else names it
  // until the caller publishes its headers.
  @_semantics("tarwin.context.any")
  func create(shape: StreamShape, buffers: StreamBuffers, job: UInt64) -> Int? {
    gate.lock()
    let stream = freeHead.load(ordering: .relaxed)
    if stream != -1 { unsafe freeHead.store(records[stream].next, ordering: .relaxed) }
    gate.unlock()
    guard stream != -1 else { return nil }
    let bytes = KernelStreamSpace.memoryPerStream
    guard unsafe objects.pointee.chargeObjectMemory(ownerJob: job, bytes: bytes) else {
      returnCreationSlot(stream)
      return nil
    }
    unsafe records[stream].chargedOwnerJob = job
    unsafe records[stream].chargedMemory = bytes
    guard
      let client = unsafe ObjectHeader(
        source: koids.pointee, ownerJob: job, kind: TarwinKind.stream,
        maximumRights: KernelStreamSpace.streamRights)
    else {
      unchargeMemory(of: stream)
      returnCreationSlot(stream)
      return nil
    }
    guard
      let device = unsafe ObjectHeader(
        source: koids.pointee, ownerJob: job, kind: TarwinKind.stream,
        maximumRights: KernelStreamSpace.streamRights)
    else {
      // The client header never reached fixed storage, a registry or a
      // capability; its creator reference is provably the only reference.
      precondition(client.release() == .destroy)
      unchargeMemory(of: stream)
      returnCreationSlot(stream)
      return nil
    }
    unsafe (headers + stream * 2).initialize(to: client)
    unsafe (headers + (stream * 2 + 1)).initialize(to: device)
    unsafe records[stream].lock.lock()
    unsafe records[stream].live = true
    unsafe records[stream].descriptor = shape.words
    unsafe records[stream].count = shape.bufferCount
    var slot = 0
    while slot < shape.bufferCount {
      unsafe slots[at(stream, slot)].memory = buffers.headers[slot]
      slot += 1
    }
    refresh(stream)
    unsafe records[stream].dirty = 0
    unsafe records[stream].lock.unlock()
    used.wrappingAdd(1, ordering: .relaxed)
    return stream
  }

  // Return a record whose creation never published to the pool. The caller
  // has already reversed every other creation edge.
  // Invariant: `stream` is off the free chain and unreachable except here.
  @_semantics("tarwin.context.any")
  private func returnCreationSlot(_ stream: Int) {
    gate.lock()
    unsafe records[stream].next = freeHead.load(ordering: .relaxed)
    freeHead.store(stream, ordering: .relaxed)
    gate.unlock()
  }

  // Reverse a live or rolled-back stream registration's exact memory charge.
  // Nil evidence means this storage predate accounting or was already reset.
  // Invariant: called only while the record is unreachable except by the
  // creation or reclamation edge; failure is corruption, not a retry outcome.
  @_semantics("tarwin.context.any")
  private func unchargeMemory(of stream: Int) {
    let bytes = unsafe records[stream].chargedMemory
    guard bytes != 0 else { return }
    let owner = unsafe records[stream].chargedOwnerJob
    precondition(unsafe objects.pointee.unchargeObjectMemory(ownerJob: owner, bytes: bytes))
    unsafe records[stream].chargedOwnerJob = 0
    unsafe records[stream].chargedMemory = 0
  }

  // MARK: The client end

  /// `Stream.enqueue`: slot `slot` passes from the client's hands to the
  /// queue. `rights` are the caller's on the client end: an output stream's
  /// slot carries the client's data and needs `WRITE`, an input stream's
  /// `READ`. `reserve` makes the completion, under the stream's lock, once
  /// everything else is proved.
  // Invariant: `stream` is the client end the caller pinned.
  @_semantics("tarwin.context.any")
  func enqueue(
    _ stream: Int, slot: UInt64, packet: InlineArray<4, UInt64>, rights: UInt64, now: UInt64,
    reserve: () -> IoReservation?
  ) -> StreamOutcome {
    unsafe records[stream].lock.lock()
    defer { unsafe records[stream].lock.unlock() }
    let need =
      unsafe StreamShape.isOutput(records[stream].klass) ? TarwinRights.write : TarwinRights.read
    guard rights & need == need else { return .accessDenied }
    guard unsafe !records[stream].deviceGone else { return .deviceLost }
    guard unsafe slot < UInt64(records[stream].count) else { return .outOfRange }
    let i = at(stream, Int(slot))
    guard unsafe !records[stream].reconfiguring,
      unsafe slots[i].owner == StreamSlot.fresh || slots[i].owner == StreamSlot.filled
    else { return .badState }
    guard let reservation = reserve() else { return .outOfMemory }
    if unsafe slots[i].owner == StreamSlot.filled { unsafe records[stream].filled -= 1 }
    unsafe slots[i].reservation = consume reservation
    unsafe slots[i].owner = StreamSlot.queued
    unsafe slots[i].next = -1
    unsafe slots[i].run = records[stream].run
    unsafe records[stream].order += 1
    unsafe slots[i].order = records[stream].order
    unsafe slots[i].enqueuedAt = now
    unsafe slots[i].timestamp = packet[0]
    unsafe slots[i].meta = packet[1]
    unsafe slots[i].sequence = packet[2]
    let tail = unsafe records[stream].tail
    if tail == -1 {
      unsafe records[stream].head = Int(slot)
    } else {
      unsafe slots[at(stream, tail)].next = Int(slot)
    }
    unsafe records[stream].tail = Int(slot)
    unsafe records[stream].queued += 1
    refresh(stream)
    return .submitted
  }

  /// `Stream.start` (`running` true) and `Stream.stop`. A stop ends the
  /// run: the device is handed nothing more, the enqueued slots come back
  /// with `Cancelled` and so do the ones the device holds, once it returns
  /// them. `reserve` makes the caller's completion, or answers nil with
  /// `wanted` false when the call is synchronous.
  // Invariant: `stream` is the client end the caller pinned.
  @_semantics("tarwin.context.any")
  func transition(_ stream: Int, running: Bool, wanted: Bool, reserve: () -> IoReservation?)
    -> StreamStep
  {
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    unsafe records[stream].lock.lock()
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    defer { unsafe records[stream].lock.unlock() }
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    guard unsafe !records[stream].deviceGone else { return .failed(.deviceLost) }
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    guard unsafe !records[stream].reconfiguring,
      // Invariant: The value forms no pointer and escapes nothing; only the references already accounted move.
      unsafe (records[stream].state == 1) != running
    else { return .failed(.badState) }
    var reservation: IoReservation? = nil
    if wanted {
      guard let made = reserve() else { return .failed(.outOfMemory) }
      reservation = consume made
    }
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    unsafe records[stream].state = running ? 1 : 2
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    if !running { unsafe records[stream].run += 1 }
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    unsafe records[stream].events |= StreamRecord.stateEvent
    refresh(stream)
    return .done(reservation)
  }

  /// `Stream.flush`: the completion comes when nothing is enqueued or in
  /// the device's hands. One flush is pending at a time.
  // Invariant: `stream` is the client end the caller pinned.
  @_semantics("tarwin.context.any")
  func flush(_ stream: Int, reserve: () -> IoReservation?) -> StreamOutcome {
    unsafe records[stream].lock.lock()
    defer { unsafe records[stream].lock.unlock() }
    guard unsafe !records[stream].deviceGone else { return .deviceLost }
    guard unsafe records[stream].flush == nil else { return .badState }
    guard let reservation = reserve() else { return .outOfMemory }
    unsafe records[stream].flush = consume reservation
    if unsafe records[stream].queued + records[stream].held != 0 {
      unsafe records[stream].events |= StreamRecord.flushEvent
    }
    refresh(stream)
    return .submitted
  }

  /// `Stream.reconfigure`: only while the stream does not run and every
  /// slot is in the client's hands. The device end answers with
  /// `Stream.configure`.
  // Invariant: `stream` is the client end the caller pinned.
  @_semantics("tarwin.context.any")
  func reconfigure(_ stream: Int, wanted: InlineArray<12, UInt64>, reserve: () -> IoReservation?)
    -> StreamOutcome
  {
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    unsafe records[stream].lock.lock()
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    defer { unsafe records[stream].lock.unlock() }
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    guard unsafe !records[stream].deviceGone else { return .deviceLost }
    // Invariant: Pinned kernel storage of the documented extent; no user-controlled index reaches the access.
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    guard unsafe records[stream].state != 1, unsafe !records[stream].reconfiguring,
      // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
      unsafe records[stream].queued + records[stream].held + records[stream].returned == 0
    else { return .badState }
    guard let reservation = reserve() else { return .outOfMemory }
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    unsafe records[stream].reconfigure = consume reservation
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    unsafe records[stream].reconfiguring = true
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    unsafe records[stream].answered = false
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    unsafe records[stream].wanted = wanted
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    unsafe records[stream].events |= StreamRecord.reconfigureEvent
    refresh(stream)
    return .submitted
  }

  /// `Stream.buffer`: the Memory object of slot `slot`, with a reference
  /// for the caller, and whether the stream is an output stream. Nil with
  /// the refusal otherwise.
  // Invariant: `stream` is the client end the caller pinned; the stream's
  // own reference keeps the Memory object alive while it is retained.
  @_semantics("tarwin.context.any")
  func buffer(_ stream: Int, slot: UInt64) -> (
    memory: UnsafePointer<ObjectHeader>?, output: Bool, refusal: StreamOutcome
  ) {
    unsafe records[stream].lock.lock()
    defer { unsafe records[stream].lock.unlock() }
    let output = unsafe StreamShape.isOutput(records[stream].klass)
    guard unsafe !records[stream].deviceGone else { return (nil, output, .deviceLost) }
    guard unsafe slot < UInt64(records[stream].count) else { return (nil, output, .outOfRange) }
    guard unsafe !records[stream].reconfiguring,
      let memory = unsafe slots[at(stream, Int(slot))].memory, unsafe memory.pointee.retainIfLive()
    else { return (nil, output, .badState) }
    return unsafe (memory, output, .submitted)
  }

  // MARK: The device end

  /// `Stream.next`: the next thing the device end has to act on, removed
  /// from the stream: a state change, a reconfiguration request, a flush
  /// request, then the oldest enqueued slot of a running stream, which
  /// passes into the device's hands. Nil when there is nothing; `closed`
  /// is then true when the client end is gone.
  // Invariant: `stream` is the device end the caller pinned.
  @_semantics("tarwin.context.any")
  func next(_ stream: Int) -> (event: StreamEvent?, closed: Bool) {
    unsafe records[stream].lock.lock()
    defer { unsafe records[stream].lock.unlock() }
    guard unsafe !records[stream].clientGone else { return (nil, true) }
    var event = StreamEvent()
    event.generation = unsafe records[stream].generation
    let events = unsafe records[stream].events
    if events & StreamRecord.stateEvent != 0 {
      unsafe records[stream].events &= ~StreamRecord.stateEvent
      event.kind = .state
      event.words[2] = unsafe UInt64(records[stream].state)
    } else if events & StreamRecord.reconfigureEvent != 0 {
      unsafe records[stream].events &= ~StreamRecord.reconfigureEvent
      event.kind = .reconfigure
      var word = 0
      while word < 12 {
        event.words[2 + word] = unsafe records[stream].wanted[word]
        word += 1
      }
    } else if events & StreamRecord.flushEvent != 0 {
      unsafe records[stream].events &= ~StreamRecord.flushEvent
      event.kind = .flush
    } else {
      let slot = live(stream)
      guard slot != -1 else { return (nil, false) }
      let i = at(stream, slot)
      unsafe records[stream].head = slots[i].next
      if unsafe records[stream].head == -1 { unsafe records[stream].tail = -1 }
      unsafe records[stream].queued -= 1
      unsafe records[stream].held += 1
      unsafe slots[i].owner = StreamSlot.held
      event.kind = .slot
      event.slot = slot
      event.words[1] = unsafe slots[i].sequence
      event.words[2] = unsafe slots[i].timestamp
      event.words[3] = unsafe slots[i].meta
      event.words[4] = unsafe slots[i].sequence
    }
    event.words[0] = UInt64(event.kind.rawValue) | UInt64(event.slot) << 32
    refresh(stream)
    return (event, false)
  }

  /// Put back an event `next` took and the caller could not hand to the
  /// device: it is the next one again. A slot whose run a stop has ended
  /// meanwhile is returned to the client instead.
  // Invariant: `stream` is below the capacity; the generation proves the
  // record is still the stream the event came from.
  @_semantics("tarwin.context.any")
  func restore(_ stream: Int, _ event: StreamEvent) {
    unsafe records[stream].lock.lock()
    defer { unsafe records[stream].lock.unlock() }
    guard unsafe records[stream].live, unsafe records[stream].generation == event.generation,
      unsafe !records[stream].dead
    else { return }
    switch event.kind {
    case .state: unsafe records[stream].events |= StreamRecord.stateEvent
    case .flush:
      if unsafe records[stream].flush != nil {
        unsafe records[stream].events |= StreamRecord.flushEvent
      }
    case .reconfigure:
      if unsafe records[stream].reconfiguring, unsafe !records[stream].answered {
        unsafe records[stream].events |= StreamRecord.reconfigureEvent
      }
    case .slot:
      let i = at(stream, event.slot)
      guard unsafe slots[i].owner == StreamSlot.held else { break }
      unsafe records[stream].held -= 1
      unsafe slots[i].owner = StreamSlot.queued
      unsafe slots[i].next = records[stream].head
      unsafe records[stream].head = event.slot
      if unsafe records[stream].tail == -1 { unsafe records[stream].tail = event.slot }
      unsafe records[stream].queued += 1
    }
    refresh(stream)
  }

  /// `Stream.complete`: the device returns slot `slot` with the packet that
  /// describes it. `status` is zero, `Overrun` (73) or `Underrun` (74). The
  /// client's completion carries `Cancelled` when a stop ended the slot's
  /// run, else the status, else the gap `Stream.lost` reported since the
  /// last completion.
  // Invariant: `stream` is the device end the caller pinned.
  @_semantics("tarwin.context.any")
  func complete(
    _ stream: Int, slot: UInt64, packet: InlineArray<4, UInt64>, status: UInt32, now: UInt64
  ) -> StreamOutcome {
    unsafe records[stream].lock.lock()
    defer { unsafe records[stream].lock.unlock() }
    guard unsafe !records[stream].clientGone else { return .peerClosed }
    guard unsafe slot < UInt64(records[stream].count) else { return .outOfRange }
    let i = at(stream, Int(slot))
    guard unsafe slots[i].owner == StreamSlot.held else { return .badState }
    unsafe records[stream].held -= 1
    unsafe slots[i].timestamp = packet[0]
    unsafe slots[i].meta = packet[1]
    unsafe slots[i].sequence = packet[2]
    var error = status
    if unsafe slots[i].run != records[stream].run {
      error = 26
    } else {
      let output = unsafe StreamShape.isOutput(records[stream].klass)
      if unsafe records[stream].loss {
        if error == 0 { error = output ? 74 : 73 }
        unsafe records[stream].loss = false
      } else if error == 74 {
        unsafe records[stream].underruns &+= 1
      }
      unsafe records[stream].delivered &+= 1
      unsafe records[stream].latency = now >= slots[i].enqueuedAt ? now - slots[i].enqueuedAt : 0
    }
    giveBack(stream, Int(slot), error: error)
    refresh(stream)
    return .submitted
  }

  /// `Stream.lost`: the device reports a gap of `count` buffers it could
  /// not take or deliver; the client end raises `OVERRUN` until a
  /// completion has carried it. With `requeue` (a restarted driver, Tarwin
  /// §19.6) the slots the device held are enqueued again in their order.
  // Invariant: `stream` is the device end the caller pinned; chain links
  // are its slots.
  @_semantics("tarwin.context.any")
  func lost(_ stream: Int, count: UInt64, requeue: Bool) -> StreamOutcome {
    unsafe records[stream].lock.lock()
    defer { unsafe records[stream].lock.unlock() }
    guard unsafe !records[stream].clientGone else { return .peerClosed }
    let (sum, overflow) = unsafe records[stream].dropped.addingReportingOverflow(count)
    unsafe records[stream].dropped = overflow ? .max : sum
    if unsafe StreamShape.isOutput(records[stream].klass) {
      unsafe records[stream].underruns &+= 1
    }
    unsafe records[stream].loss = true
    if requeue {
      var slot = 0
      while unsafe slot < records[stream].count {
        let i = at(stream, slot)
        if unsafe slots[i].owner == StreamSlot.held {
          // Before the first enqueued slot that is younger.
          var before = -1
          var after = unsafe records[stream].head
          while after != -1, unsafe slots[at(stream, after)].order < slots[i].order {
            before = after
            after = unsafe slots[at(stream, after)].next
          }
          unsafe slots[i].owner = StreamSlot.queued
          unsafe slots[i].next = after
          if before == -1 {
            unsafe records[stream].head = slot
          } else {
            unsafe slots[at(stream, before)].next = slot
          }
          if after == -1 { unsafe records[stream].tail = slot }
          unsafe records[stream].held -= 1
          unsafe records[stream].queued += 1
        }
        slot += 1
      }
    }
    refresh(stream)
    return .submitted
  }

  /// `Stream.configure`: the device end answers the pending
  /// reconfiguration. With `shape` the ring becomes `buffers`, whose
  /// references become the stream's, and the stream is Configured again;
  /// the old Memory objects are handed back in `buffers` for the caller to
  /// release. With nil the request fails with `status`.
  // Invariant: `stream` is the device end the caller pinned.
  @_semantics("tarwin.context.any")
  func configure(_ stream: Int, shape: StreamShape?, buffers: inout StreamBuffers, status: UInt32)
    -> StreamOutcome
  {
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    unsafe records[stream].lock.lock()
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    defer { unsafe records[stream].lock.unlock() }
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    guard unsafe !records[stream].clientGone else { return .peerClosed }
    // Invariant: Pinned kernel storage of the documented extent; no user-controlled index reaches the access.
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    guard unsafe records[stream].reconfiguring, unsafe !records[stream].answered,
      // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
      unsafe records[stream].reconfigure != nil
    else { return .badState }
    if let shape {
      // Invariant: Pinned kernel storage of the documented extent; no user-controlled index reaches the access.
      guard unsafe shape.deviceClass == records[stream].klass else { return .invalidArgument }
      var slot = 0
      while slot < KernelStreamSpace.slotsPerStream {
        let i = at(stream, slot)
        // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
        let old = unsafe slots[i].memory
        // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
        unsafe slots[i].memory = slot < shape.bufferCount ? buffers.headers[slot] : nil
        // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
        unsafe slots[i].owner = StreamSlot.fresh
        // Invariant: The index stays below the inline array's fixed count, which the slot geometry never exceeds.
        unsafe buffers.headers[slot] = old
        slot += 1
      }
      // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
      unsafe records[stream].descriptor = shape.words
      // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
      unsafe records[stream].count = shape.bufferCount
      // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
      unsafe records[stream].filled = 0
      // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
      unsafe records[stream].state = 0
      // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
      unsafe records[stream].answer = 0
    } else {
      // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
      unsafe records[stream].answer = status
    }
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    unsafe records[stream].answered = true
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    unsafe records[stream].events &= ~StreamRecord.reconfigureEvent
    refresh(stream)
    return .submitted
  }

  // MARK: Inspection and teardown

  /// `Object.info` of a stream, either end (LibTessera §16.2,
  /// `StreamInfo`): the kernel's `CallMachine.objectInfo` calls this for an
  /// object of type Stream. Nil when `header` is not one of the space's.
  // Invariant: The address is located in the pool, never followed; the
  // record is copied under its lock and written to the user after it.
  public func info<M: StreamCallMachine>(
    _ header: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
    bytesAvailable: UInt64, machine: M
  ) -> ObjectInfoOutcome? {
    guard let (stream, _) = unsafe locate(header) else { return nil }
    guard version == 1 else { return .unsupported }
    guard bytesAvailable >= 64 else { return .bufferTooSmall(64) }
    var words = InlineArray<8, UInt64>(repeating: 0)
    unsafe records[stream].lock.lock()
    words[0] = unsafe records[stream].deviceGone ? 3 : UInt64(records[stream].state)
    words[1] = unsafe records[stream].latency
    words[2] = unsafe records[stream].dropped
    words[3] = unsafe records[stream].delivered
    words[4] = unsafe records[stream].underruns
    words[5] = unsafe records[stream].descriptor[0] & 0xffff_ffff
    words[6] = unsafe records[stream].descriptor[1]
    words[7] = unsafe records[stream].descriptor[2]
    unsafe records[stream].lock.unlock()
    let span = words.span
    let written = span.withUnsafeBufferPointer { source in
      unsafe copyWordsToUser(
        to: address, from: source, range: machine.userRange, primitive: machine.copy)
    }
    return written ? .written(64) : .fault
  }

  /// The last reference to `header` has gone (the kernel's
  /// `CallMachine.destroy`). True when it was an end of one of the space's
  /// streams. The other end learns it: the client's pending completions
  /// finish with `DeviceLost` and its end raises `ERROR`, or the device's
  /// end raises `ERROR`. It takes the stream's lock, a port's and the gate,
  /// so it may run under a handle-table lock and never under a stream's.
  // Invariant: The address is located in the pool, never followed here.
  @_semantics("tarwin.context.any")
  public func destroy<M: StreamCallMachine>(_ header: UnsafePointer<ObjectHeader>, machine: M)
    -> Bool
  {
    // Invariant: The address is only compared against the pool's cells, never followed without proof.
    guard let (stream, end) = unsafe locate(header) else { return false }
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    unsafe records[stream].lock.lock()
    if end == .client {
      // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
      unsafe records[stream].clientGone = true
    } else {
      // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
      unsafe records[stream].deviceGone = true
    }
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    let both = unsafe records[stream].clientGone && records[stream].deviceGone
    // Every slot comes back: what was enqueued, and what the device held.
    let error: UInt32 = end == .client ? 26 : 70
    var slot = 0
    // Invariant: Pinned kernel storage of the documented extent; no user-controlled index reaches the access.
    while unsafe slot < records[stream].count {
      // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
      let owner = unsafe slots[at(stream, slot)].owner
      if owner == StreamSlot.queued || owner == StreamSlot.held {
        giveBack(stream, slot, error: error)
      }
      slot += 1
    }
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    unsafe records[stream].head = -1
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    unsafe records[stream].tail = -1
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    unsafe records[stream].queued = 0
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    unsafe records[stream].held = 0
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    unsafe records[stream].events = 0
    refresh(stream)
    // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
    unsafe records[stream].lock.unlock()
    settle(stream, machine: machine)
    if both {
      gate.lock()
      // Invariant: The index is a validated stream or slot of the pinned slab; the cell is slab storage reached under the record's lock, never reallocated while the space lives.
      unsafe records[stream].next = retiredHead.load(ordering: .relaxed)
      retiredHead.store(stream, ordering: .relaxed)
      gate.unlock()
      retired.wrappingAdd(1, ordering: .relaxed)
    }
    return true
  }

  /// Drive the read epoch: return the destroyed streams whose readers have
  /// all left to the pool and their Memory references to the Memory owner,
  /// then start a grace period for the streams destroyed since. One step
  /// per slot of a stream returned; call it from a timer tick or an idle
  /// CPU while `retiredCount` is nonzero. Returns the number of streams
  /// returned.
  // Invariant: `objects` is the pinned object space the initializer was
  // promised; chain links are stream indices. A retired record is reached
  // by nothing else.
  @discardableResult
  public func reclaim<M: StreamCallMachine>(machine: M) -> Int {
    guard retired.load(ordering: .acquiring) != 0 else { return 0 }
    var batch = -1
    gate.lock()
    let ticket = graceTicket.load(ordering: .relaxed)
    if ticket != 0, unsafe objects.pointee.reclaimer.domain.finishGracePeriod(ticket) {
      batch = graceHead.load(ordering: .relaxed)
      graceHead.store(-1, ordering: .relaxed)
      graceTicket.store(0, ordering: .relaxed)
    }
    if graceTicket.load(ordering: .relaxed) == 0, retiredHead.load(ordering: .relaxed) != -1,
      let next = unsafe objects.pointee.reclaimer.domain.beginGracePeriod()
    {
      graceHead.store(retiredHead.load(ordering: .relaxed), ordering: .relaxed)
      retiredHead.store(-1, ordering: .relaxed)
      graceTicket.store(next, ordering: .relaxed)
    }
    gate.unlock()
    var freed = 0
    while batch != -1 {
      let next = unsafe records[batch].next
      var slot = 0
      while slot < KernelStreamSpace.slotsPerStream {
        let i = at(batch, slot)
        if let memory = unsafe slots[i].memory, unsafe memory.pointee.release() == .destroy {
          unsafe machine.destroy(memory)
        }
        unsafe (slots + i).pointee = StreamSlot()
        slot += 1
      }
      unchargeMemory(of: batch)
      unsafe records[batch].lock.lock()
      let generation = unsafe records[batch].generation
      unsafe records[batch].lock.unlock()
      unsafe (records + batch).pointee = StreamRecord()
      unsafe records[batch].generation = generation &+ 1
      gate.lock()
      unsafe records[batch].next = freeHead.load(ordering: .relaxed)
      freeHead.store(batch, ordering: .relaxed)
      gate.unlock()
      used.wrappingSubtract(1, ordering: .relaxed)
      freed += 1
      batch = next
    }
    if freed != 0 { retired.wrappingSubtract(freed, ordering: .relaxed) }
    return freed
  }
}
