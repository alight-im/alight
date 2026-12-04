import GuestSuite
import Synchronization
import TarwinIPC
import TarwinIPCChannels
import TarwinObject

// On-target cases of the §34.1 Objects and IPC suite that the kernel's object
// and IPC packages can answer without a process boundary: the object
// population, handle lifetime, channel, port and ring semantics. Each drives
// the kernel mechanism itself and records what it did; a case holds no
// expected table of its own beyond the population the plan key names.
//
// Synchronous calls, cancellation and peer death are in SynchronousIPC.swift.

/// What a case observed, held without the heap so that a case can prove it
/// returned the heap to where it started; the capture, which grows on the
/// heap, is written only after that comparison.
struct Observations {
  private var names = InlineArray<96, StaticString>(repeating: "")
  private var held = InlineArray<96, Bool>(repeating: false)
  private var count = 0
  private var overflowed = false
  private(set) var failureCount = 0
  /// Independent finite sequences of the case that reached their last
  /// observation, as a bitset. An early return does not set a sequence's bit
  /// by escaping the compiler's control-flow analysis; the sequence itself
  /// has to say it ended, and one sequence cannot complete for another.
  private(set) var completedSegments: UInt64 = 0
  var failed: Bool { failureCount != 0 }

  mutating func completeSegment(_ number: UInt64) {
    if number < 64 { completedSegments |= UInt64(1) << number }
  }

  @discardableResult mutating func expect(_ holds: Bool, _ what: StaticString) -> Bool {
    if count < 96 {
      names[count] = what
      held[count] = holds
      count &+= 1
    } else {
      overflowed = true
    }
    if !holds { failureCount &+= 1 }
    return holds
  }

  mutating func fail(_ what: StaticString) { expect(false, what) }

  func report(_ context: inout CaseContext) {
    var index = 0
    while index < count {
      context.expect(held[index], names[index])
      index &+= 1
    }
    context.expect(!overflowed, "every observation of the case was recorded")
  }
}

/// Runs a case body between two readings of the heap. The observations are
/// returned for suites that also certify whether their finite sequence
/// completed; reporting and the heap comparison stay in this one place.
@discardableResult
func measured(_ context: inout CaseContext, _ body: (inout Observations) -> Void) -> Observations {
  let heap = HeapMark()
  var checks = Observations()
  body(&checks)
  let restored = heap.restored
  checks.report(&context)
  context.expect(restored, "the heap returned to its starting state")
  return checks
}

private func makeObject(_ ids: borrowing KoidSource, kind: UInt32, rights: UInt64)
  -> UnsafeMutablePointer<ObjectHeader>?
{
  guard let value = ObjectHeader(source: ids, ownerJob: 1, kind: kind, maximumRights: rights)
  else { return nil }
  let pointer = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  pointer.initialize(to: value)
  return pointer
}

/// Drops the creator's reference and frees the header. True when that was the
/// last reference, which is what a leak-free case leaves behind.
private func destroyObject(_ pointer: UnsafeMutablePointer<ObjectHeader>) -> Bool {
  let last = pointer.pointee.release() == .destroy
  pointer.deinitialize(count: 1)
  pointer.deallocate()
  return last
}

private func withHandleTable(slots: Int, salt: UInt8, _ body: (inout HandleTable) -> Void) -> Bool {
  let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: slots)
  defer {
    storage.deinitialize()
    storage.deallocate()
  }
  guard var table = HandleTable(storage: storage, salt: salt) else { return false }
  body(&table)
  table.drain { _ in }
  return true
}

private func installed(_ result: HandleMutation) -> UInt64 {
  if case .installed(let name) = result { return name }
  return 0
}

private enum Lookup { case found, invalid, wrongType, denied }

private func lookup(_ table: borrowing HandleTable, _ name: UInt64, kind: UInt32, need: UInt64)
  -> Lookup
{
  switch table.reader.pinWithinEpoch(name, kind: kind, need: need) {
  case .found(let pin):
    pin.drop { _ in }
    return .found
  case .invalidHandle: return .invalid
  case .wrongType: return .wrongType
  case .accessDenied: return .denied
  }
}

// MARK: objects.types-rights-signals

/// Whether the kernel creates an object of this type code.
private func typeCreated(_ ids: borrowing KoidSource, _ code: UInt32) -> Bool {
  // A Presence handle can never be duplicated or transferred.
  let rights =
    code == TarwinKind.presence
    ? TarwinRights.genericMask & ~(TarwinRights.duplicate | TarwinRights.transfer)
    : TarwinRights.genericMask
  guard let object = makeObject(ids, kind: code, rights: rights) else { return false }
  let kept = object.pointee.kind == code
  return destroyObject(object) && kept
}

/// A handle carrying only this right is admitted for it and refused for every
/// other generic right, and a handle carrying every other right is refused
/// for this one.
private func rightEnforced(_ ids: borrowing KoidSource, _ bit: UInt32) -> Bool {
  let right = UInt64(1) << UInt64(bit)
  guard let object = makeObject(ids, kind: TarwinKind.port, rights: TarwinRights.genericMask)
  else { return false }
  var enforced = false
  let ran = withHandleTable(slots: 2, salt: 0x5a) { table in
    let only = installed(table.install(object, rights: right))
    let others = installed(table.install(object, rights: TarwinRights.genericMask & ~right))
    guard only != 0, others != 0 else { return }
    var holds = lookup(table, only, kind: TarwinKind.port, need: right) == .found
    holds = holds && lookup(table, others, kind: TarwinKind.port, need: right) == .denied
    var other: UInt32 = 0
    while other < 16 {
      if other != bit {
        let need = UInt64(1) << UInt64(other)
        holds = holds && lookup(table, only, kind: TarwinKind.port, need: need) == .denied
        holds = holds && lookup(table, others, kind: TarwinKind.port, need: need) == .found
      }
      other &+= 1
    }
    enforced = holds
  }
  return destroyObject(object) && ran && enforced
}

/// An observer armed for this signal alone receives exactly it when the
/// object asserts it, and nothing when the object asserts every other signal.
private func signalObserved(_ ids: borrowing KoidSource, _ bit: UInt32) -> Bool {
  let flag = UInt32(1) << bit
  guard let object = makeObject(ids, kind: TarwinKind.event, rights: TarwinRights.genericMask)
  else { return false }
  let storage = UnsafeMutableBufferPointer<SignalObserver>.allocate(capacity: 1)
  storage.initialize(repeating: SignalObserver())
  let state = UnsafeMutablePointer<SignalObserverState>.allocate(capacity: 1)
  state.initialize(to: SignalObserverState())
  let port = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
  port.initialize(to: 0)
  var observed = false
  if let observers = SignalObserverSet(observers: storage, state: state) {
    var deliveries = 0
    var delivered: UInt32 = 0
    var key: UInt64 = 0
    let post: (SignalPosting) -> Void = {
      deliveries &+= 1
      delivered = $0.signals
      key = $0.key
    }
    let armed = observers.arm(
      signals: flag, mode: .once, port: UnsafeRawPointer(port), key: UInt64(bit) &+ 1,
      currentSignals: object.pointee.signals, post: post)
    if case .armed(_, delivered: false) = armed {
      _ = object.pointee.updateSignals(clear: 0, set: ~flag)
      observers.signalChanged(object.pointee.signals, post: post)
      let quiet = deliveries == 0
      _ = object.pointee.updateSignals(clear: 0, set: flag)
      observers.signalChanged(object.pointee.signals, post: post)
      observed =
        quiet && deliveries == 1 && delivered & flag == flag && key == UInt64(bit) &+ 1
        && object.pointee.signals & flag == flag && observers.armedCount() == 0
    }
    observers.drain { _ in }
  }
  port.deinitialize(count: 1)
  port.deallocate()
  state.deinitialize(count: 1)
  state.deallocate()
  storage.deinitialize()
  storage.deallocate()
  return destroyObject(object) && observed
}

private func coverageRow(
  _ capture: inout Capture, _ population: StaticString, _ value: UInt32, _ outcome: StaticString
) {
  capture.text(population)
  capture.byte(9)
  capture.decimal(UInt64(value))
  capture.byte(9)
  capture.text(outcome)
  capture.byte(10)
}

private func objectPopulation(_ context: inout CaseContext) {
  let ids = KoidSource()
  // Each probe is measured on its own: the capture grows on the heap between
  // them.
  var restored = true
  context.capture.text("tarwin-object-coverage\tv1\t26.11.1\n")
  context.capture.row("collection", context.collection)
  context.capture.row("key", context.key)
  context.capture.row("arch", context.architecture)
  context.capture.row("build", context.build)
  var healthy = true
  // Type codes: the kernel itself says which codes are object types. Every
  // code it allocates must create; None and the codes it reserves must not.
  var code: UInt32 = 0
  var allocated = 0
  while code <= 32 {
    let heap = HeapMark()
    let created = typeCreated(ids, code)
    if !heap.restored { restored = false }
    if objectKindAllocated(code) {
      allocated &+= 1
      coverageRow(&context.capture, "object-type", code, created ? "defined-pass" : "defined-rejected")
      if !created { healthy = false }
    } else if code == TarwinKind.none {
      coverageRow(&context.capture, "object-type", code, created ? "none-created" : "defined-pass")
      if created { healthy = false }
    } else {
      coverageRow(
        &context.capture, "object-type", code, created ? "reserved-created" : "reserved-rejected")
      if created { healthy = false }
    }
    code &+= 1
  }
  var bit: UInt32 = 0
  while bit < 16 {
    let heap = HeapMark()
    let enforced = rightEnforced(ids, bit)
    if !heap.restored { restored = false }
    coverageRow(&context.capture, "object-right", bit, enforced ? "enforced" : "not-enforced")
    if !enforced { healthy = false }
    bit &+= 1
  }
  bit = 0
  while bit < 32 {
    // The object signal word: seven common signals and eight user signals.
    if bit <= 6 || bit >= 24 {
      let heap = HeapMark()
      let observed = signalObserved(ids, bit)
      if !heap.restored { restored = false }
      coverageRow(&context.capture, "object-signal", bit, observed ? "observed" : "not-observed")
      if !observed { healthy = false }
    }
    bit &+= 1
  }
  context.capture.text("end\ttarwin-object-coverage\n")
  context.capture.note("object types the kernel allocates", UInt64(allocated))
  let beyond = typeCreated(ids, 33)
  context.expect(!beyond, "a type code past the last type creates nothing")
  context.expect(restored, "every probe returned the heap to its starting state")
  if !healthy { context.markFailed() }
}

// MARK: objects.handle-lifetime

private func handleLifetime(_ checks: inout Observations) {
  let ids = KoidSource()
  guard
    let object = makeObject(ids, kind: TarwinKind.event, rights: TarwinRights.genericMask)
  else {
    checks.fail("the kernel created an event object")
    return
  }
  let all = TarwinRights.genericMask
  let ran = withHandleTable(slots: 4, salt: 0x3c) { table in
    var retired = 0
    let first = installed(table.install(object, rights: all))
    checks.expect(first != 0, "installing an object yields a nonzero handle")
    checks.expect(object.pointee.handleReferenceCount == 1, "the object counts its one handle")
    checks.expect(
      lookup(table, first, kind: TarwinKind.event, need: TarwinRights.read) == .found,
      "the handle resolves to its object")
    checks.expect(
      lookup(table, first, kind: TarwinKind.port, need: 0) == .wrongType,
      "the handle does not resolve as another object type")
    checks.expect(
      lookup(table, first ^ (1 << 56), kind: TarwinKind.event, need: 0) == .invalid,
      "a handle with another table's salt is invalid")
    checks.expect(
      lookup(table, first &+ (1 << 20), kind: TarwinKind.event, need: 0) == .invalid,
      "a handle with another generation is invalid")

    // Duplication: a second name for the same object, never with more rights.
    let narrow = installed(table.derive(first, rights: TarwinRights.read, duplicate: true))
    checks.expect(narrow != 0 && narrow != first, "duplicating yields a distinct handle")
    checks.expect(object.pointee.handleReferenceCount == 2, "the object counts both handles")
    checks.expect(
      lookup(table, narrow, kind: TarwinKind.event, need: TarwinRights.write) == .denied,
      "the duplicate carries only the rights it was given")
    var widened = false
    if case .accessDenied = table.derive(narrow, rights: all, duplicate: true) { widened = true }
    checks.expect(widened, "a handle cannot be duplicated with more rights")
    var withoutRight = false
    if case .accessDenied = table.derive(narrow, rights: TarwinRights.read, duplicate: true) {
      withoutRight = true
    }
    checks.expect(withoutRight, "a handle without Duplicate cannot be duplicated")
    checks.expect(table.count == 2, "a refused duplication installs nothing")

    // Replacement: the old name dies with the operation.
    let replaced = installed(
      table.derive(first, rights: all & ~TarwinRights.write, duplicate: false))
    checks.expect(replaced != 0 && replaced != first, "replacing yields a new handle")
    checks.expect(
      lookup(table, first, kind: TarwinKind.event, need: 0) == .invalid,
      "the replaced handle is invalid")
    checks.expect(object.pointee.handleReferenceCount == 2, "replacement keeps the handle count")

    // Close: the name is dead at once and stays dead when its slot is reused.
    let closed = table.closeDetailed(narrow, retire: { _ in retired &+= 1 })
    checks.expect(closed.closed && !closed.lastHandle, "closing one of two handles is not the last")
    checks.expect(
      closed.koid == object.pointee.koid && closed.kind == TarwinKind.event,
      "close reports the object it closed")
    checks.expect(!table.close(narrow, retire: { _ in }), "closing a closed handle fails")
    checks.expect(
      lookup(table, narrow, kind: TarwinKind.event, need: 0) == .invalid,
      "a closed handle is invalid")
    let reused = installed(table.install(object, rights: TarwinRights.read))
    checks.expect(
      reused != 0 && reused != narrow && handleIndex(reused) == handleIndex(narrow),
      "a reused slot issues a different handle")
    checks.expect(
      lookup(table, narrow, kind: TarwinKind.event, need: 0) == .invalid,
      "the stale handle does not reach the slot's new occupant")
    _ = table.close(reused, retire: { _ in retired &+= 1 })

    // A pin taken before the close keeps the object alive past it.
    var pinnedDropLast = false
    switch table.reader.pinWithinEpoch(replaced, kind: TarwinKind.event, need: 0) {
    case .found(let pin):
      let last = table.closeDetailed(replaced, retire: { _ in retired &+= 1 })
      checks.expect(last.closed && last.lastHandle, "closing the last handle is reported as last")
      checks.expect(object.pointee.handleReferenceCount == 0, "no handle remains")
      checks.expect(retired == 0, "an operation in progress keeps the object alive")
      pinnedDropLast = !pin.drop { _ in retired &+= 1 }
    default:
      checks.fail("the last handle resolves before it is closed")
    }
    checks.expect(pinnedDropLast, "dropping an operation's reference closes no handle")
    checks.expect(table.count == 0, "the table is empty after every handle closed")

    // Exhaustion: a full table refuses and installs nothing.
    var names = InlineArray<4, UInt64>(repeating: 0)
    var index = 0
    while index < 4 {
      names[index] = installed(table.install(object, rights: all))
      index &+= 1
    }
    var full = false
    if case .limit = table.install(object, rights: all) { full = true }
    checks.expect(names[3] != 0 && full, "a full table refuses another handle")
    checks.expect(
      table.count == 4 && object.pointee.handleReferenceCount == 4,
      "the refused install changed nothing")
    // Draining, as process exit does, closes every handle and reports the last.
    var lastReports = 0
    table.drainDetailed(retire: { _ in retired &+= 1 }, lastHandle: { _, _ in lastReports &+= 1 })
    checks.expect(table.count == 0 && lastReports == 1, "draining closes every handle once")
    checks.expect(
      lookup(table, names[0], kind: TarwinKind.event, need: 0) == .invalid,
      "a drained handle is invalid")
    checks.expect(retired == 0, "the creator's reference outlives every handle")
  }
  checks.expect(ran, "the kernel constructed a handle table")
  checks.expect(destroyObject(object), "the creator's reference was the last")
  checks.completeSegment(0)
}

// MARK: ipc.channel

private struct ChannelStorage {
  let lengths: UnsafeMutableBufferPointer<ChannelSize>
  let payload: UnsafeMutableRawBufferPointer
  let grants: UnsafeMutableBufferPointer<ObjectGrant>

  init(messages: Int, bytes: Int) {
    lengths = .allocate(capacity: messages)
    lengths.initialize(repeating: ChannelSize())
    payload = .allocate(byteCount: bytes, alignment: 16)
    grants = .allocate(capacity: messages &* 64)
  }

  func queue() -> ChannelQueue? { ChannelQueue(lengths: lengths, bytes: payload, grants: grants) }

  func free() {
    grants.deallocate()
    payload.deallocate()
    lengths.deinitialize()
    lengths.deallocate()
  }
}

private func channel(_ checks: inout Observations) {
  let ids = KoidSource()
  let rights = TarwinRights.genericMask
  guard let endA = makeObject(ids, kind: TarwinKind.channel, rights: rights),
    let endB = makeObject(ids, kind: TarwinKind.channel, rights: rights),
    let carried = makeObject(ids, kind: TarwinKind.event, rights: rights)
  else {
    checks.fail("the kernel created the channel and event objects")
    return
  }
  let messages = 4
  let toA = ChannelStorage(messages: messages, bytes: 256)
  let toB = ChannelStorage(messages: messages, bytes: 256)
  let out = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
  let message = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
  let names = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
  names.initialize(repeating: 0)
  let none = UnsafeMutableBufferPointer<UInt64>(start: nil, count: 0)
  var retired = 0
  var notified = 0
  let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in retired &+= 1 }
  let notify: (UnsafePointer<ObjectHeader>) -> Void = { _ in notified &+= 1 }

  var ran = false
  if let queueA = toA.queue(), let queueB = toB.queue(),
    var pair = ChannelPair(
      a: UnsafePointer(endA), b: UnsafePointer(endB), toA: queueA, toB: queueB)
  {
    // Two processes: the sender's table and the receiver's.
    _ = withHandleTable(slots: 4, salt: 0x11) { sender in
      _ = withHandleTable(slots: 1, salt: 0x22) { receiver in
        ran = true
        var size = ChannelSize()
        checks.expect(
          endA.pointee.signals & 7 == TarwinSignal.writable
            && endB.pointee.signals & 7 == TarwinSignal.writable,
          "a new channel is writable and not readable at both ends")
        checks.expect(
          pair.receive(at: .b, into: out, names: none, table: &receiver, size: &size, notify: notify)
            == .shouldWait, "reading an empty channel would wait")

        // Order and boundaries: messages arrive whole, in the order written.
        var sent = 0
        var status = ChannelStatus.ok
        while status == .ok {
          message.storeBytes(of: UInt8(truncatingIfNeeded: sent), as: UInt8.self)
          status = pair.send(
            from: .a, UnsafeRawBufferPointer(rebasing: message[0..<(sent &+ 1)]),
            names: UnsafeBufferPointer(none), table: &sender, invalidate: { _ in },
            retire: retire, notify: notify)
          if status == .ok { sent &+= 1 }
          if sent > messages { break }
        }
        checks.expect(
          sent == messages && status == .shouldWait,
          "a full queue makes the writer wait and accepts nothing more")
        checks.expect(
          endA.pointee.signals & TarwinSignal.writable == 0
            && endB.pointee.signals & TarwinSignal.readable != 0,
          "a full queue clears WRITABLE at the writer and sets READABLE at the reader")
        var ordered = true
        var received = 0
        while received < sent {
          let small = UnsafeMutableRawBufferPointer(rebasing: out[0..<received])
          let short = pair.receive(
            at: .b, into: small, names: none, table: &receiver, size: &size, notify: notify)
          if short != .bufferTooSmall(bytes: received &+ 1, handles: 0) { ordered = false }
          let whole = pair.receive(
            at: .b, into: out, names: none, table: &receiver, size: &size, notify: notify)
          if whole != .ok || size.bytes != received &+ 1
            || out.load(as: UInt8.self) != UInt8(truncatingIfNeeded: received)
          {
            ordered = false
          }
          received &+= 1
        }
        checks.expect(
          ordered,
          "messages arrive whole and in order, and a short buffer leaves its message queued")
        checks.expect(
          endA.pointee.signals & TarwinSignal.writable != 0
            && endB.pointee.signals & TarwinSignal.readable == 0,
          "draining restores WRITABLE and clears READABLE")

        // The other direction is independent.
        message.storeBytes(of: 0xb1, as: UInt8.self)
        let back = pair.send(
          from: .b, UnsafeRawBufferPointer(rebasing: message[0..<1]),
          names: UnsafeBufferPointer(none), table: &receiver, invalidate: { _ in },
          retire: retire, notify: notify)
        let backRead = pair.receive(
          at: .a, into: out, names: none, table: &sender, size: &size, notify: notify)
        checks.expect(
          back == .ok && backRead == .ok && out.load(as: UInt8.self) == 0xb1,
          "each direction carries its own messages")

        // Handle transfer moves the handle: gone from the sender, live in the
        // receiver with the same rights, the object's handle count unchanged.
        let movable = installed(sender.install(carried, rights: rights))
        let fixed = installed(
          sender.install(carried, rights: rights & ~TarwinRights.transfer))
        names[0] = movable
        names[1] = fixed
        let refused = pair.send(
          from: .a, UnsafeRawBufferPointer(rebasing: message[0..<1]),
          names: UnsafeBufferPointer(names), table: &sender, invalidate: { _ in },
          retire: retire, notify: notify)
        checks.expect(
          refused == .accessDenied, "a handle without Transfer cannot be sent")
        checks.expect(
          sender.count == 2
            && lookup(sender, movable, kind: TarwinKind.event, need: 0) == .found
            && pair.peek(at: .b) == nil,
          "a refused write moves no handle and queues no message")
        names[1] = movable
        let twice = pair.send(
          from: .a, UnsafeRawBufferPointer(rebasing: message[0..<1]),
          names: UnsafeBufferPointer(names), table: &sender, invalidate: { _ in },
          retire: retire, notify: notify)
        checks.expect(
          twice == .invalidHandle && sender.count == 2,
          "one handle cannot be sent twice in a message")
        var invalidated: UInt64 = 0
        let moved = pair.send(
          from: .a, UnsafeRawBufferPointer(rebasing: message[0..<1]),
          names: UnsafeBufferPointer(rebasing: names[0..<1]), table: &sender,
          invalidate: { invalidated = $0 }, retire: retire, notify: notify)
        checks.expect(moved == .ok && invalidated == movable, "a transferable handle is sent")
        checks.expect(
          lookup(sender, movable, kind: TarwinKind.event, need: 0) == .invalid
            && sender.count == 1,
          "the sent handle is gone from the sender")
        checks.expect(
          carried.pointee.handleReferenceCount == 2,
          "a handle in transit still counts as the object's handle")
        let noRoom = pair.receive(
          at: .b, into: out, names: none, table: &receiver, size: &size, notify: notify)
        checks.expect(
          noRoom == .bufferTooSmall(bytes: 1, handles: 1) && pair.peek(at: .b) != nil,
          "a read without room for the handles leaves the message queued")
        names[0] = 0
        let arrived = pair.receive(
          at: .b, into: out, names: UnsafeMutableBufferPointer(rebasing: names[0..<1]),
          table: &receiver, size: &size, notify: notify)
        checks.expect(
          arrived == .ok && size.handles == 1 && names[0] != 0,
          "the receiver gets the handle with the message")
        checks.expect(
          lookup(receiver, names[0], kind: TarwinKind.event, need: rights) == .found
            && lookup(sender, names[0], kind: TarwinKind.event, need: 0) == .invalid,
          "the received handle names the object with its rights, in the receiver only")
        checks.expect(
          carried.pointee.handleReferenceCount == 2, "transfer did not change the handle count")

        // A full receiver table: the message and its handle stay queued.
        names[0] = installed(sender.install(carried, rights: rights))
        let queued = pair.send(
          from: .a, UnsafeRawBufferPointer(rebasing: message[0..<1]),
          names: UnsafeBufferPointer(rebasing: names[0..<1]), table: &sender,
          invalidate: { _ in }, retire: retire, notify: notify)
        let blocked = pair.receive(
          at: .b, into: out, names: UnsafeMutableBufferPointer(rebasing: names[0..<1]),
          table: &receiver, size: &size, notify: notify)
        checks.expect(
          queued == .ok && blocked == .handleLimit && pair.peek(at: .b) != nil
            && receiver.count == 1,
          "a receiver with no free handle slot leaves the message and its handle queued")

        // Peer closure: queued messages stay readable, then the end reports it;
        // handles in unread messages are closed with the channel.
        let before = carried.pointee.handleReferenceCount
        pair.close(.b, retire: retire, notify: notify)
        checks.expect(
          carried.pointee.handleReferenceCount == before &- 1,
          "closing an end closes the handles in its unread messages")
        checks.expect(
          endA.pointee.signals & TarwinSignal.peerClosed != 0
            && endA.pointee.signals & TarwinSignal.writable == 0,
          "the surviving end is PEER_CLOSED and no longer writable")
        let dead = pair.send(
          from: .a, UnsafeRawBufferPointer(rebasing: message[0..<1]),
          names: UnsafeBufferPointer(none), table: &sender, invalidate: { _ in },
          retire: retire, notify: notify)
        checks.expect(dead == .peerClosed, "writing to a closed peer reports it")
        let empty = pair.receive(
          at: .a, into: out, names: none, table: &sender, size: &size, notify: notify)
        checks.expect(empty == .peerClosed, "reading with a closed peer and no messages reports it")
        pair.close(.a, retire: retire, notify: notify)
        checks.expect(notified > 0, "signal changes were announced to observers")
      }
    }
  }
  checks.expect(ran, "the kernel constructed the channel pair and both handle tables")
  checks.expect(
    carried.pointee.handleReferenceCount == 0, "no handle to the carried object remains")
  names.deinitialize()
  names.deallocate()
  message.deallocate()
  out.deallocate()
  toB.free()
  toA.free()
  let lastCarried = destroyObject(carried)
  let lastB = destroyObject(endB)
  let lastA = destroyObject(endA)
  checks.expect(
    lastCarried && lastA && lastB && retired == 0,
    "every object was left with only its creator's reference")
  checks.completeSegment(0)
}

// MARK: ipc.port

private func port(_ checks: inout Observations) {
  let depth = 8
  let storage = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: depth)
  storage.initialize(repeating: PortSlot())
  if var port = CompletionPort(storage: storage) {
    checks.expect(!port.readable && port.take() == nil, "a new port has nothing to take")
    // User packets queue in order up to the port's depth and no further.
    var posted = 0
    var packet = PortPacket()
    while posted <= depth {
      packet.key = UInt64(posted) &+ 100
      packet.result0 = UInt64(posted) &* 3
      // A user packet cannot claim to be a kernel completion.
      packet.kind = 7
      if !port.post(packet) { break }
      posted &+= 1
    }
    checks.expect(posted == depth, "a port accepts user packets up to its depth and refuses beyond")
    checks.expect(port.readable && port.available == depth, "posted packets make the port readable")
    var ordered = true
    var userKind = true
    var taken = 0
    while let next = port.take() {
      if next.key != UInt64(taken) &+ 100 || next.result0 != UInt64(taken) &* 3 { ordered = false }
      if next.kind != 0 { userKind = false }
      taken &+= 1
    }
    checks.expect(taken == depth && ordered, "packets are taken once each, in the order posted")
    checks.expect(userKind, "a user packet is delivered with the user packet kind")
    checks.expect(!port.readable, "a drained port is not readable")
    packet.kind = 3
    checks.expect(port.postKernel(packet), "a taken packet's slot is free for the next packet")
    checks.expect(port.take()?.kind == 3, "a kernel packet keeps the kind the kernel gave it")

    // Completion-ring delivery: packets reach the mapped ring in order, the
    // port waits when the ring is full and resumes when the reader advances.
    let ringEntries: UInt32 = 64
    let bytes = Int(RingFormat.records) &+ 2 &* Int(ringEntries) &* 64
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 4096)
    if let mapping = RingMapping(initializing: memory, count: ringEntries, stride: 64),
      var producer = mapping.endpoint(completion: true, producer: true),
      var reader = mapping.endpoint(completion: true, producer: false)
    {
      var published = 0
      var total = 0
      var inOrder = true
      var stalled = false
      var record = RingRecord()
      // More packets than the ring holds, fed through a port shallower than it.
      while total < Int(ringEntries) &+ 16 {
        packet = PortPacket()
        packet.key = UInt64(total) &+ 1
        guard port.post(packet) else { break }
        total &+= 1
        var step = port.publishNext(to: &producer)
        if step == .wait {
          stalled = true
          // The reader consumes one record; the port can then publish again.
          if case .transferred = reader.pop(into: &record) {
            published &+= 1
            if UInt64(record.words[0]) != UInt64(published) { inOrder = false }
          }
          step = port.publishNext(to: &producer)
        }
        if case .transferred = step {} else { inOrder = false }
      }
      while case .transferred = reader.pop(into: &record) {
        published &+= 1
        if UInt64(record.words[0]) != UInt64(published) { inOrder = false }
      }
      checks.expect(
        total == Int(ringEntries) &+ 16 && published == total && inOrder,
        "every packet reaches the completion ring once, in order")
      checks.expect(stalled, "a full completion ring holds packets in the port until read")
      checks.expect(
        port.publishNext(to: &reader) == .wrongSide,
        "the port publishes only through the ring's completion producer")
    } else {
      checks.fail("the kernel constructed a completion ring and both endpoints")
    }
    memory.deallocate()

    packet = PortPacket()
    _ = port.post(packet)
    port.close()
    checks.expect(
      port.closed && !port.readable && port.take() == nil && !port.post(packet),
      "a closed port discards its packets and accepts none")
  } else {
    checks.fail("the kernel constructed a port")
  }
  storage.deinitialize()
  storage.deallocate()
  checks.completeSegment(0)
}

// MARK: ipc.ring

private func ring(_ checks: inout Observations) {
  let entries: UInt32 = 64
  let bytes = Int(RingFormat.records) &+ 2 &* Int(entries) &* 64
  let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 4096)
  if let mapping = RingMapping(initializing: memory, count: entries, stride: 64),
    var producer = mapping.endpoint(completion: false, producer: true),
    var consumer = mapping.endpoint(completion: false, producer: false)
  {
    var record = RingRecord()
    checks.expect(consumer.pop(into: &record) == .wait, "an empty ring makes the consumer wait")
    checks.expect(producer.pop(into: &record) == .wrongSide, "a producer endpoint cannot consume")
    checks.expect(consumer.push(record) == .wrongSide, "a consumer endpoint cannot produce")
    // Fill to capacity; several times around so cursors pass the ring size.
    var written: UInt32 = 0
    var read: UInt32 = 0
    var exact = true
    var lap = 0
    while lap < 5 {
      var accepted: UInt32 = 0
      while true {
        record = RingRecord()
        var word = 0
        while word < 16 {
          record.words[word] = written &* 31 &+ UInt32(word)
          word &+= 1
        }
        guard case .transferred = producer.push(record) else { break }
        written &+= 1
        accepted &+= 1
        if accepted > entries { break }
      }
      if accepted != entries { exact = false }
      if producer.push(record) != .wait { exact = false }
      // Leave some records in place on odd laps so the cursors are offset.
      let take = lap % 2 == 0 ? entries : entries / 2 &+ 3
      var index: UInt32 = 0
      while index < take {
        guard case .transferred = consumer.pop(into: &record) else {
          exact = false
          break
        }
        var word = 0
        while word < 16 {
          if record.words[word] != read &* 31 &+ UInt32(word) { exact = false }
          word &+= 1
        }
        read &+= 1
        index &+= 1
      }
      if lap % 2 == 1 {
        while case .transferred = consumer.pop(into: &record) {
          if record.words[0] != read &* 31 { exact = false }
          read &+= 1
        }
      }
      lap &+= 1
    }
    checks.expect(
      exact && written == read && written == entries &* 5,
      "a ring holds exactly its entry count and delivers every record once, in order")
    checks.expect(consumer.pop(into: &record) == .wait, "a drained ring makes the consumer wait")

    // A peer that moves its cursor backwards or past what was produced is
    // refused, and stays refused.
    let words = mapping.storage
    let consumerCursor = Int(RingFormat.requestConsumer) / 4
    let honest = words[consumerCursor].load(ordering: .sequentiallyConsistent)
    words[consumerCursor].store(honest &+ 1, ordering: .sequentiallyConsistent)
    checks.expect(
      producer.push(record) == .invalidPeer,
      "a consumer cursor past the producer's is refused")
    words[consumerCursor].store(honest, ordering: .sequentiallyConsistent)
    checks.expect(
      producer.push(record) == .invalidPeer, "an endpoint that saw an invalid peer stays failed")
    checks.expect(
      mapping.endpoint(completion: false, producer: true) == nil,
      "a ring that has carried records cannot be attached as fresh")
  } else {
    checks.fail("the kernel constructed a ring and both endpoints")
  }
  // Geometry the kernel refuses to lay out.
  checks.expect(
    RingMapping(initializing: memory, count: entries &- 1, stride: 64) == nil
      && RingMapping(initializing: memory, count: entries &* 2, stride: 64) == nil,
    "a ring whose entries are not a power of two, or do not fit its memory, is refused")
  memory.deallocate()
  checks.completeSegment(0)
}

func objectAndIPCCases() -> [GuestCase] {
  [
    GuestCase("objects.types-rights-signals", objectPopulation),
    GuestCase("objects.handle-lifetime") { context in
      measuredBehavior(
        &context, rowKind: "object-ipc-behavior", health: "tarwin-object-ipc-health",
        behavior: "handle-lifetime", handleLifetime)
    },
    GuestCase("ipc.channel") { context in
      measuredBehavior(
        &context, rowKind: "object-ipc-behavior", health: "tarwin-object-ipc-health",
        behavior: "channel-semantics", channel)
    },
    GuestCase("ipc.port") { context in
      measuredBehavior(
        &context, rowKind: "object-ipc-behavior", health: "tarwin-object-ipc-health",
        behavior: "port-semantics", port)
    },
    GuestCase("ipc.ring") { context in
      measuredBehavior(
        &context, rowKind: "object-ipc-behavior", health: "tarwin-object-ipc-health",
        behavior: "ring-semantics", ring)
    },
  ]
}
