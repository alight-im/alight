// Process half of the LibTessera target probe: unprivileged code whose only
// way into the kernel is LibTessera over `NativeHardwareGate`, the gate a
// native Tarwin program holds. Every step calls a typed LibTessera method
// and checks what the method returned or threw. The verdict goes into the
// image header and the process ends by issuing the system-call instruction
// from outside LibTessera's code, which the kernel must not answer.
import LibTesseraNative
import LibTesseraTarwin
import Synchronization
import TarwinABI
import TarwinIPC
import TarwinRandomCore
import TarwinTime

@_extern(c, "outside_call") func outsideCallStub(_ number: UInt64, _ argument: UInt64)
@_extern(c, "user_report") func report(_ verdict: UInt64)
@_extern(c, "probe_inherited_job") func inheritedJob() -> UInt64
@_extern(c, "probe_image_address") func imageAddress() -> UInt64
@_extern(c, "probe_set_thread_pointer") func setThreadPointer(_ value: UInt64)

/// A failed check leaves its number as the verdict and ends the process the
/// same way a pass does, so the kernel reports which check it was.
func stop(_ check: UInt64) -> Never {
  report(check)
  outsideCallStub(TarwinCall.handleClose, 0)
  while true {}
}

/// The hardware gate, counting how often LibTessera went through it. The
/// kernel half counts the traps it took; the two must agree, so a call
/// LibTessera answers itself is shown never to have reached the kernel.
struct CountedGate: NativeGate {
  var hardware = NativeHardwareGate()
  var entries: UInt64 = 0
  var isa: CallISA { hardware.isa }
  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    entries += 1
    return hardware.enter(number: number, registers: registers)
  }
}
typealias Kernel = LibTessera<CountedGate>

/// The code `body` fails with, or `.ok` when it returns.
func refusal(_ body: () throws(TesseraError) -> Void) -> ErrorCode {
  do throws(TesseraError) {
    try body()
    return .ok
  } catch {
    return error.code
  }
}

/// Exact equality of a wire blob and a static ASCII string.
func sameBytes(_ bytes: UnsafeRawBufferPointer, _ text: StaticString) -> Bool {
  guard bytes.count == text.utf8CodeUnitCount else { return false }
  for index in bytes.indices where bytes[index] != text.utf8Start[index] { return false }
  return true
}

/// Section 31 "Events" and "Objects and handles": events, pairs, signals,
/// waits that complete at once, names and info records. Returns the number
/// of the first check that failed, or zero. `passed` is a Monotonic instant
/// that is already behind the kernel's clock.
func eventChecks(_ kernel: inout Kernel, passed: UInt64) -> UInt64 {
  let user = Signals(rawValue: 1 << 24)
  let none = Signals(rawValue: 0)
  // An event starts with the signals it was created with, and a wait for a
  // signal that is already there returns the signal word without sleeping.
  guard let event = try? kernel.eventCreate(initial: user),
    let info = try? kernel.handleInfo(event), info.type == .event,
    let seen = try? kernel.objectWait(event, signals: user, deadline: passed), seen.contains(user),
    !seen.contains(.signaled)
  else { return 20 }
  // Signal sets and clears in one step; a wait for what is no longer there
  // ends at its deadline.
  guard refusal({ () throws(TesseraError) in
    try kernel.objectSignal(event, set: .signaled, clear: user) }) == .ok,
    let after = try? kernel.objectWait(event, signals: .signaled, deadline: passed),
    after.contains(.signaled), !after.contains(user),
    refusal({ () throws(TesseraError) in
      _ = try kernel.objectWait(event, signals: user, deadline: passed) }) == .timeout
  else { return 21 }
  // A kernel-owned signal and an empty mask are refused by LibTessera
  // itself: neither enters the kernel.
  var entries = kernel.gate.entries
  guard refusal({ () throws(TesseraError) in
    try kernel.objectSignal(event, set: .readable, clear: none) }) == .invalidArgument,
    refusal({ () throws(TesseraError) in
      _ = try kernel.objectWait(event, signals: none, deadline: passed) }) == .invalidArgument,
    kernel.gate.entries == entries
  else { return 22 }
  // A handle without the Signal right may wait but not signal.
  guard let waitOnly = try? kernel.handleDuplicate(event, rights: .wait),
    (try? kernel.objectWait(waitOnly, signals: .signaled, deadline: passed)) != nil,
    refusal({ () throws(TesseraError) in
      try kernel.objectSignal(waitOnly, set: user, clear: none) }) == .accessDenied,
    refusal({ () throws(TesseraError) in try kernel.handleClose(waitOnly) }) == .ok
  else { return 23 }

  // The name set through one call comes back in the object's record, with
  // the identifier Handle.info reports.
  let name = Script.bytes(Script.objectName)
  guard refusal({ () throws(TesseraError) in try kernel.objectSetName(event, name: name) }) == .ok
  else { return 24 }
  var record = InlineArray<12, UInt64>(repeating: 0)
  var described = false
  var needed: UInt64 = 0
  var foreignTopic = ErrorCode.ok
  withUnsafeMutableBytes(of: &record) { bytes in
    guard let written = try? kernel.objectInfo(
      event, topic: info.type.rawValue, version: 1, out: bytes),
      written <= UInt64(bytes.count), Wire.u64(UnsafeRawBufferPointer(bytes), 0) == info.objectId,
      Wire.u64(UnsafeRawBufferPointer(bytes), 8) == UInt64(name.count)
    else { return }
    described = true
    for index in name.indices where bytes[16 + index] != name[index] { described = false }
    // Too small a buffer is told the size it needs; another type's topic
    // is not this object's.
    let small = UnsafeMutableRawBufferPointer(rebasing: bytes[..<8])
    do throws(TesseraError) {
      _ = try kernel.objectInfo(event, topic: info.type.rawValue, version: 1, out: small)
    } catch {
      if error.code == .bufferTooSmall { needed = error.detail }
    }
    if needed != written { described = false }
    foreignTopic = refusal { () throws(TesseraError) in
      _ = try kernel.objectInfo(event, topic: info.type.rawValue + 1, version: 1, out: bytes)
    }
  }
  guard described, foreignTopic == .unsupported else { return 25 }
  // A name over the limit is refused before entry.
  entries = kernel.gate.entries
  guard refusal({ () throws(TesseraError) in
    try kernel.objectSetName(event, name: Script.bytes(Script.longMessage)) }) == .nameTooLong,
    kernel.gate.entries == entries
  else { return 26 }

  // A pair: a signal raised through one end shows on the other end only.
  guard let (near, far) = try? kernel.eventPairCreate(), near != far,
    let nearInfo = try? kernel.handleInfo(near), let farInfo = try? kernel.handleInfo(far),
    nearInfo.type == .eventPair, farInfo.type == .eventPair,
    nearInfo.objectId != farInfo.objectId
  else { return 27 }
  guard refusal({ () throws(TesseraError) in
    try kernel.objectSignal(near, set: user, clear: none) }) == .ok,
    let across = try? kernel.objectWait(far, signals: user, deadline: passed),
    across.contains(user),
    refusal({ () throws(TesseraError) in
      _ = try kernel.objectWait(near, signals: user, deadline: passed) }) == .timeout
  else { return 28 }
  // Closing one end's last handle tells the other end, which can then no
  // longer signal across.
  guard refusal({ () throws(TesseraError) in try kernel.handleClose(near) }) == .ok,
    let closed = try? kernel.objectWait(far, signals: .peerClosed, deadline: passed),
    closed.contains(.peerClosed),
    refusal({ () throws(TesseraError) in
      try kernel.objectSignal(far, set: user, clear: none) }) == .peerClosed
  else { return 29 }
  guard refusal({ () throws(TesseraError) in try kernel.handleClose(far) }) == .ok,
    refusal({ () throws(TesseraError) in try kernel.handleClose(event) }) == .ok,
    refusal({ () throws(TesseraError) in
      _ = try kernel.objectWait(event, signals: user, deadline: passed) }) == .invalidHandle
  else { return 30 }
  return 0
}

/// Section 31 "Threads and synchronization": wait-on-address and the owner
/// lock on a word of this process, with nobody else to wait for.
func syncChecks(
  _ kernel: inout Kernel, word: UnsafePointer<Atomic<UInt32>>, passed: UInt64,
  kernelAddress: UInt64
) -> UInt64 {
  let initial = word.pointee.load(ordering: .sequentiallyConsistent)
  // A word that no longer holds the expected value is answered without
  // entering the kernel.
  var entries = kernel.gate.entries
  guard refusal({ () throws(TesseraError) in
    try kernel.syncWait32(word, expected: initial &+ 1, deadline: passed) }) == .badState,
    kernel.gate.entries == entries
  else { return 40 }
  // A word that still holds it is the kernel's to wait on; the deadline is
  // behind the clock, so the wait ends there.
  guard refusal({ () throws(TesseraError) in
    try kernel.syncWait32(word, expected: initial, deadline: passed) }) == .timeout,
    kernel.gate.entries == entries + 1
  else { return 41 }
  // Nobody sleeps on the word, and memory the process cannot read holds no
  // word of its own.
  guard let woken = try? kernel.syncWake(address: UInt64(UInt(bitPattern: word)), count: .max), woken == 0,
    refusal({ () throws(TesseraError) in
      _ = try kernel.syncRequeue(
        address: kernelAddress, wakeCount: 1, target: UInt64(UInt(bitPattern: word)), requeueCount: 1)
    }) == .invalidArgument
  else { return 42 }

  // The owner lock: taking and releasing a free word never enters.
  word.pointee.store(0, ordering: .sequentiallyConsistent)
  entries = kernel.gate.entries
  let me: UInt32 = 5
  let other: UInt32 = 9
  guard refusal({ () throws(TesseraError) in
    try OwnerLock.lock(word, thread: me, deadline: passed, kernel: &kernel) }) == .ok,
    word.pointee.load(ordering: .sequentiallyConsistent) == me,
    !OwnerLock.tryLock(word, thread: other),
    refusal({ () throws(TesseraError) in
      try OwnerLock.lock(word, thread: me, deadline: passed, kernel: &kernel) }) == .badState,
    refusal({ () throws(TesseraError) in
      try OwnerLock.unlock(word, thread: me, kernel: &kernel) }) == .ok,
    word.pointee.load(ordering: .sequentiallyConsistent) == 0, kernel.gate.entries == entries
  else { return 43 }
  // A held word is marked contended and waited on in the kernel, which
  // ends the wait at the deadline; the owner's release then finds the
  // mark and enters once to wake.
  guard OwnerLock.tryLock(word, thread: other),
    refusal({ () throws(TesseraError) in
      try OwnerLock.lock(word, thread: me, deadline: passed, kernel: &kernel) }) == .timeout,
    word.pointee.load(ordering: .sequentiallyConsistent) == other | OwnerLock.waiters,
    kernel.gate.entries == entries + 1
  else { return 44 }
  guard refusal({ () throws(TesseraError) in
    try OwnerLock.unlock(word, thread: other, kernel: &kernel) }) == .ok,
    word.pointee.load(ordering: .sequentiallyConsistent) == 0, kernel.gate.entries == entries + 2
  else { return 45 }
  return 0
}

/// Whether the kernel refuses to log sixteen bytes at `address`.
func logIsRefused(_ kernel: inout Kernel, _ address: UInt64) -> Bool {
  let foreign = UnsafeRawBufferPointer(
    start: UnsafeRawPointer(bitPattern: UInt(address)), count: 16)
  do throws(TesseraError) {
    try kernel.logWrite(
      .fault, subsystem: Script.bytes(Script.subsystem), category: Script.bytes(Script.category),
      message: foreign)
    return false
  } catch {
    return error.code == .invalidArgument
  }
}

/// Section 31 "Channels and IPC": a channel made by the kernel carries wire
/// format messages and moves handles, in this process's own memory on both
/// sides. Nothing here sleeps: a read finds its message or is refused.
func channelChecks(_ kernel: inout Kernel, passed: UInt64, kernelAddress: UInt64) -> UInt64 {
  let user = Signals(rawValue: 1 << 25)
  guard let (near, far) = try? kernel.channelCreate(),
    let nearInfo = try? kernel.handleInfo(near), nearInfo.type == .channel,
    let farInfo = try? kernel.handleInfo(far), farInfo.type == .channel,
    nearInfo.objectId != farInfo.objectId
  else { return 50 }
  // Nothing is queued: a peek and a read are told to wait, and the end is
  // not readable.
  var sent = InlineArray<32, UInt64>(repeating: 0)
  var received = InlineArray<32, UInt64>(repeating: 0)
  var sentHandles = InlineArray<2, Handle>(repeating: .invalid)
  var receivedHandles = InlineArray<2, Handle>(repeating: .invalid)
  guard refusal({ () throws(TesseraError) in _ = try kernel.channelPeek(far) }) == .shouldWait,
    refusal({ () throws(TesseraError) in
      _ = try kernel.objectWait(far, signals: .readable, deadline: passed) }) == .timeout
  else { return 51 }

  // A message with a header, a number, a string and an event's handle.
  guard let event = try? kernel.eventCreate(initial: user),
    let eventInfo = try? kernel.handleInfo(event)
  else { return 52 }
  let ordinal = MessageHeader.ordinal(service: "tessera.probe.Echo", method: "Deliver")
  var failed: UInt64 = 0
  var length = 0
  withUnsafeMutableBytes(of: &sent) { bytes in
    withUnsafeMutableBytes(of: &sentHandles) { names in
      let handles = names.bindMemory(to: Handle.self)
      var encoder = MessageEncoder(
        bytes: bytes, handles: handles,
        header: MessageHeader(transactionId: 7, ordinal: ordinal, version: 202_611))
      encoder.put(UInt64(0x0123_4567_89ab_cdef))
      encoder.put(string: Script.objectName)
      encoder.put(handle: event)
      guard let count = try? encoder.finish(), encoder.handleCount == 1 else {
        failed = 53
        return
      }
      length = count
      // A payload the process cannot read is refused, and the handles of a
      // refused payload are gone with it: send a spare event that way.
      guard let spare = try? kernel.eventCreate(initial: user) else {
        failed = 53
        return
      }
      var spareName = spare
      let lost = withUnsafeMutableBytes(of: &spareName) { one in
        refusal({ () throws(TesseraError) in
          try kernel.channelWrite(
            near,
            bytes: UnsafeRawBufferPointer(
              start: UnsafeRawPointer(bitPattern: UInt(kernelAddress)), count: 32),
            handles: UnsafeBufferPointer(one.bindMemory(to: Handle.self)))
        })
      }
      guard lost != .ok,
        refusal({ () throws(TesseraError) in try kernel.handleClose(spare) }) == .invalidHandle
      else {
        failed = 54
        return
      }
      guard refusal({ () throws(TesseraError) in
        try kernel.channelWrite(
          near, bytes: UnsafeRawBufferPointer(rebasing: bytes[..<count]),
          handles: UnsafeBufferPointer(rebasing: handles[..<1]))
      }) == .ok
      else {
        failed = 55
        return
      }
    }
  }
  guard failed == 0 else { return failed }
  // The handle moved: the sender's name is dead, the far end is readable and
  // a peek tells the message's size without taking it.
  guard refusal({ () throws(TesseraError) in _ = try kernel.handleInfo(event) }) == .invalidHandle,
    let seen = try? kernel.objectWait(far, signals: .readable, deadline: passed),
    seen.contains(.readable), let next = try? kernel.channelPeek(far), next.bytes == length,
    next.handles == 1
  else { return 56 }

  withUnsafeMutableBytes(of: &received) { bytes in
    withUnsafeMutableBytes(of: &receivedHandles) { names in
      let handles = names.bindMemory(to: Handle.self)
      // Too small a buffer is told the bytes needed and takes nothing.
      var needed: UInt64 = 0
      do throws(TesseraError) {
        _ = try kernel.channelRead(
          far, bytes: UnsafeMutableRawBufferPointer(rebasing: bytes[..<8]), handles: handles)
      } catch {
        if error.code == .bufferTooSmall { needed = error.detail }
      }
      guard needed == UInt64(length),
        let taken = try? kernel.channelRead(far, bytes: bytes, handles: handles),
        taken.bytes == length, taken.handles == 1
      else {
        failed = 57
        return
      }
      // What arrives decodes to what was sent, and the handle names the
      // same event under a new name that still signals.
      guard
        var decoder = try? MessageDecoder(
          bytes: UnsafeRawBufferPointer(rebasing: bytes[..<taken.bytes]),
          handles: UnsafeBufferPointer(rebasing: handles[..<taken.handles])),
        decoder.header.ordinal == ordinal, decoder.header.transactionId == 7,
        decoder.header.version == 202_611, let number = try? decoder.get(UInt64.self),
        number == 0x0123_4567_89ab_cdef, let text = try? decoder.getBytes(),
        text.count == Script.objectName.utf8CodeUnitCount, let arrived = try? decoder.getHandle(),
        let arrivedInfo = try? kernel.handleInfo(arrived), arrivedInfo.type == .event,
        arrivedInfo.objectId == eventInfo.objectId,
        let signals = try? kernel.objectWait(arrived, signals: user, deadline: passed),
        signals.contains(user)
      else {
        failed = 58
        return
      }
      let expected = Script.bytes(Script.objectName)
      for index in expected.indices where text[index] != expected[index] { failed = 58 }
      // It goes back the other way and stays unread: closing the channel
      // has to drop it.
      handles[0] = arrived
      guard refusal({ () throws(TesseraError) in
        try kernel.channelWrite(
          far, bytes: UnsafeRawBufferPointer(rebasing: bytes[..<taken.bytes]),
          handles: UnsafeBufferPointer(rebasing: handles[..<1]))
      }) == .ok
      else {
        failed = 58
        return
      }
    }
  }
  guard failed == 0 else { return failed }

  // Closing one end tells the other at once: it reads PEER_CLOSED, and a
  // write to nobody is refused. The message nobody read went with the end
  // it was queued for.
  guard refusal({ () throws(TesseraError) in try kernel.handleClose(near) }) == .ok,
    let after = try? kernel.objectWait(far, signals: .peerClosed, deadline: passed),
    after.contains(.peerClosed),
    withUnsafeBytes(of: &sent, { bytes in
      refusal({ () throws(TesseraError) in
        try kernel.channelWrite(far, bytes: UnsafeRawBufferPointer(rebasing: bytes[..<length]))
      })
    }) == .peerClosed,
    refusal({ () throws(TesseraError) in try kernel.handleClose(far) }) == .ok,
    refusal({ () throws(TesseraError) in _ = try kernel.channelPeek(far) }) == .invalidHandle
  else { return 59 }
  return 0
}

let passVerdict: UInt64 = 0x5441_5257_494e_4f4b

/// Section 31 "Ports and completions", plain ports: posted packets come
/// back from `portWait` in order as user completions stamped by the kernel,
/// a full queue and an empty one are told apart from failures, and each
/// call asks for its right. Returns the number of the first check that
/// failed, or zero. Nothing here may sleep: every wait polls or names an
/// instant that has passed.
func portChecks(_ kernel: inout Kernel, passed: UInt64, kernelAddress: UInt64) -> UInt64 {
  guard let port = try? kernel.portCreate(), let info = try? kernel.handleInfo(port),
    info.type == .port
  else { return 60 }
  var out = (Completion(), Completion(), Completion())
  var failed: UInt64 = 0
  withUnsafeMutableBytes(of: &out) { bytes in
    let all = bytes.bindMemory(to: Completion.self)
    let one = UnsafeMutableBufferPointer(rebasing: all[..<1])
    // An empty port: a poll finds nothing, an instant that has passed is a
    // timeout, and the port is not readable.
    guard let none = try? kernel.portWait(port, out: all, deadline: Deadline.poll), none == 0,
      refusal({ () throws(TesseraError) in
        _ = try kernel.portWait(port, out: all, deadline: passed) }) == .timeout,
      refusal({ () throws(TesseraError) in
        _ = try kernel.objectWait(port, signals: .readable, deadline: passed) }) == .timeout
    else {
      failed = 61
      return
    }
    // The queue takes what it has room for and says so when it is full.
    let first = Completion(key: 0x1111, result0: 1, result1: 2, aux: 3)
    let second = Completion(key: 0x2222, result0: 4, result1: 5, aux: 6)
    guard refusal({ () throws(TesseraError) in try kernel.portPost(port, packet: first) }) == .ok,
      refusal({ () throws(TesseraError) in try kernel.portPost(port, packet: second) }) == .ok,
      refusal({ () throws(TesseraError) in
        try kernel.portPost(port, packet: Completion(key: 0x3333)) }) == .shouldWait,
      let seen = try? kernel.objectWait(port, signals: .readable, deadline: passed),
      seen.contains(.readable)
    else {
      failed = 62
      return
    }
    // One at a time, oldest first, each as the kernel stamped it.
    guard let count = try? kernel.portWait(port, out: one, deadline: passed), count == 1,
      all[0].key == 0x1111, all[0].error == nil, all[0].kind == .user, all[0].result0 == 1,
      all[0].result1 == 2, all[0].aux == 3, all[0].timestamp >= passed
    else {
      failed = 63
      return
    }
    // Room again: the rest arrive together, in the order they were posted.
    guard refusal({ () throws(TesseraError) in
        try kernel.portPost(port, packet: Completion(key: 0x3333, result0: 7)) }) == .ok,
      let rest = try? kernel.portWait(port, out: all, deadline: Deadline.poll), rest == 2,
      all[0].key == 0x2222, all[0].result0 == 4, all[0].aux == 6, all[1].key == 0x3333,
      all[1].result0 == 7, all[1].kind == .user,
      let empty = try? kernel.portWait(port, out: all, deadline: Deadline.poll), empty == 0
    else {
      failed = 64
      return
    }
    // Completions go only where the process can write, and a completion
    // that cannot be delivered stays queued.
    guard refusal({ () throws(TesseraError) in try kernel.portPost(port, packet: first) }) == .ok,
      let kernelMemory = UnsafeMutablePointer<Completion>(bitPattern: UInt(kernelAddress)),
      refusal({ () throws(TesseraError) in
        _ = try kernel.portWait(
          port, out: UnsafeMutableBufferPointer(start: kernelMemory, count: 1),
          deadline: Deadline.poll)
      }) == .invalidArgument,
      let kept = try? kernel.portWait(port, out: one, deadline: Deadline.poll), kept == 1,
      all[0].key == 0x1111
    else {
      failed = 65
      return
    }
  }
  guard failed == 0 else { return failed }

  // Nothing is pending under a key nobody registered.
  guard let cancelled = try? kernel.portCancel(port, key: 0x1111), cancelled == 0 else {
    return 66
  }
  // Posting needs Write and waiting needs Wait: a name with only one of
  // them does only that.
  guard let waitOnly = try? kernel.handleDuplicate(port, rights: .wait),
    refusal({ () throws(TesseraError) in
      try kernel.portPost(waitOnly, packet: Completion(key: 1)) }) == .accessDenied,
    let writeOnly = try? kernel.handleDuplicate(port, rights: .write),
    refusal({ () throws(TesseraError) in
      try kernel.portPost(writeOnly, packet: Completion(key: 0x4444)) }) == .ok
  else { return 67 }
  var taken = Completion()
  withUnsafeMutableBytes(of: &taken) { bytes in
    let one = bytes.bindMemory(to: Completion.self)
    guard refusal({ () throws(TesseraError) in
        _ = try kernel.portWait(writeOnly, out: one, deadline: Deadline.poll) }) == .accessDenied,
      let count = try? kernel.portWait(waitOnly, out: one, deadline: Deadline.poll), count == 1,
      one[0].key == 0x4444
    else {
      failed = 68
      return
    }
  }
  guard failed == 0 else { return failed }

  // What LibTessera can tell is wrong never reaches the kernel, and a
  // plain port has no rings to enter.
  let before = kernel.gate.entries
  guard refusal({ () throws(TesseraError) in
      _ = try kernel.portWait(
        port, out: UnsafeMutableBufferPointer(start: nil, count: 0), deadline: Deadline.poll)
    }) == .invalidArgument,
    refusal({ () throws(TesseraError) in
      _ = try kernel.portCreate(
        ring: PortRingDescriptor(memory: port, offset: 0, length: 4096, entryCount: 3))
    }) == .outOfRange, kernel.gate.entries == before,
    refusal({ () throws(TesseraError) in try kernel.portEnter(port, deadline: passed) }) != .ok
  else { return 69 }

  // A port is not a channel, and a closed port's names are dead.
  var word: UInt64 = 0
  let wrongType = withUnsafeBytes(of: &word) { bytes in
    refusal({ () throws(TesseraError) in
      try kernel.channelWrite(port, bytes: bytes, handles: UnsafeBufferPointer(start: nil, count: 0))
    })
  }
  guard wrongType == .wrongType,
    refusal({ () throws(TesseraError) in try kernel.handleClose(waitOnly) }) == .ok,
    refusal({ () throws(TesseraError) in try kernel.handleClose(writeOnly) }) == .ok,
    refusal({ () throws(TesseraError) in try kernel.handleClose(port) }) == .ok,
    refusal({ () throws(TesseraError) in
      try kernel.portPost(port, packet: Completion(key: 1)) }) == .invalidHandle
  else { return 70 }
  return 0
}

/// Section 31 "Processes and jobs": the job calls on the process's own job
/// and on jobs it makes beneath it, and `Process.current`. `job` is the
/// handle the process was started with. The process's own name from
/// `Process.current` is borrowed and stays.
func jobChecks(_ kernel: inout Kernel, job: Handle, passed: UInt64) -> UInt64 {
  func policy(processes: UInt32, maxQos: Qos) -> JobPolicy {
    var policy = JobPolicy()
    policy.maxProcesses = processes
    policy.maxQos = maxQos.rawValue
    return policy
  }
  // The handle names a job, and a job made under it is a job of its own.
  guard let info = try? kernel.handleInfo(job), info.type == .job,
    let child = try? kernel.jobCreate(parent: job, policy: policy(processes: 1, maxQos: .utility)),
    let childInfo = try? kernel.handleInfo(child), childInfo.type == .job,
    childInfo.objectId != info.objectId
  else { return 80 }
  // A child's policy may not exceed its parent's on any axis, and a policy
  // is only ever tightened.
  guard refusal({ () throws(TesseraError) in
      _ = try kernel.jobCreate(parent: child, policy: policy(processes: 2, maxQos: .utility))
    }) == .accessDenied,
    refusal({ () throws(TesseraError) in
      _ = try kernel.jobCreate(parent: child, policy: policy(processes: 1, maxQos: .userInitiated))
    }) == .accessDenied,
    refusal({ () throws(TesseraError) in
      try kernel.jobSetPolicy(child, policy: policy(processes: 2, maxQos: .utility))
    }) == .accessDenied,
    refusal({ () throws(TesseraError) in
      try kernel.jobSetPolicy(child, policy: policy(processes: 1, maxQos: .background))
    }) == .ok,
    refusal({ () throws(TesseraError) in
      try kernel.jobSetPolicy(child, policy: policy(processes: 1, maxQos: .utility))
    }) == .accessDenied
  else { return 81 }
  // A QoS class that does not exist is refused by LibTessera itself.
  var beyond = policy(processes: 1, maxQos: .realtime)
  beyond.maxQos += 1
  let entries = kernel.gate.entries
  guard refusal({ () throws(TesseraError) in _ = try kernel.jobCreate(parent: job, policy: beyond) })
      == .invalidArgument, kernel.gate.entries == entries
  else { return 82 }
  // Managing a job takes Manage, and a job handle.
  guard let inspectOnly = try? kernel.handleDuplicate(child, rights: .inspect),
    refusal({ () throws(TesseraError) in try kernel.jobKill(inspectOnly) }) == .accessDenied,
    refusal({ () throws(TesseraError) in
      _ = try kernel.jobCreate(parent: inspectOnly, policy: policy(processes: 1, maxQos: .background))
    }) == .accessDenied,
    refusal({ () throws(TesseraError) in try kernel.handleClose(inspectOnly) }) == .ok,
    refusal({ () throws(TesseraError) in try kernel.jobFreeze(inspectOnly) }) == .invalidHandle
  else { return 83 }
  // Process.current names this process, the same name each time, and a
  // process is not a job.
  let own = kernel.processCurrent()
  guard own.isValid, own != job, kernel.processCurrent() == own,
    let ownInfo = try? kernel.handleInfo(own), ownInfo.type == .process,
    refusal({ () throws(TesseraError) in try kernel.jobKill(own) }) == .wrongType
  else { return 84 }
  // A job with nothing in it freezes and thaws.
  guard refusal({ () throws(TesseraError) in try kernel.jobFreeze(child) }) == .ok,
    refusal({ () throws(TesseraError) in try kernel.jobThaw(child) }) == .ok
  else { return 85 }
  // A job that has not been killed is not terminated.
  guard refusal({ () throws(TesseraError) in
      _ = try kernel.objectWait(child, signals: .terminated, deadline: passed) }) == .timeout
  else { return 86 }
  // A killed job admits nothing more. Its TERMINATED is not asked for here:
  // the kernel's `Job.kill` does not publish it for a job that was already
  // empty (`killingAnEmptyJobTerminatesIt` in TaskKernelTests.swift).
  guard refusal({ () throws(TesseraError) in try kernel.jobKill(child) }) == .ok else { return 87 }
  guard refusal({ () throws(TesseraError) in
      _ = try kernel.jobCreate(parent: child, policy: policy(processes: 1, maxQos: .background))
    }) != .ok
  else { return 88 }
  // A job's name closes like any other.
  guard refusal({ () throws(TesseraError) in try kernel.handleClose(child) }) == .ok,
    refusal({ () throws(TesseraError) in try kernel.jobKill(child) }) == .invalidHandle,
    refusal({ () throws(TesseraError) in try kernel.handleClose(job) }) == .ok
  else { return 89 }
  return 0
}

/// Section 31 "Time": Monotonic and Boottime come from the time page and the
/// counter this process reads itself, with no kernel entry, and agree with
/// what the kernel answers for the same clocks; a clock the page does not
/// hold is the kernel's to answer. Leaves in `passed` a Monotonic instant
/// the kernel's clock is already beyond.
func clockChecks(_ kernel: inout Kernel, passed: inout UInt64) -> UInt64 {
  let entries = kernel.gate.entries
  guard
    let time = TimePage(
      page: UnsafeRawBufferPointer(
        start: UnsafeRawPointer(bitPattern: UInt(imageAddress() + Published.timePageOffset)),
        count: Published.timePageBytes))
  else { return 90 }
  // Many readings, none earlier than the one before, the last later than
  // the first, and the kernel never entered.
  guard let first = try? kernel.timeRead(.monotonic, page: time), first > 0 else { return 91 }
  var last = first
  for _ in 0..<2_000 {
    guard let now = try? kernel.timeRead(.monotonic, page: time), now >= last else { return 92 }
    last = now
  }
  guard last > first, kernel.gate.entries == entries else { return 93 }
  // The kernel reads the same counter under the same parameters, so its
  // answer lies between the page readings taken around it.
  guard let before = try? kernel.timeRead(.monotonic, page: time),
    let asked = try? kernel.timeRead(.monotonic),
    let after = try? kernel.timeRead(.monotonic, page: time),
    before >= last, before <= asked, asked <= after
  else { return 94 }
  guard let bootBefore = try? kernel.timeRead(.boottime, page: time),
    let bootAsked = try? kernel.timeRead(.boottime),
    let bootAfter = try? kernel.timeRead(.boottime, page: time),
    bootBefore >= after, bootBefore <= bootAsked, bootAsked <= bootAfter,
    kernel.gate.entries == entries + 2
  else { return 95 }
  // Nobody set the wall clock, so the page cannot answer Realtime. That is
  // the page clock's unavailable state, answered locally rather than by a
  // trap (LT-049). A CPU clock is never the page's, so it is the one clock
  // here still asked of the kernel; this kernel has no such clock and says
  // so.
  guard time.read(.realtime) == nil, time.read(.threadCpu) == nil,
    (try? kernel.timeRead(.realtime, page: time)) == nil,
    (try? kernel.timeRead(.threadCpu, page: time)) == nil,
    kernel.gate.entries == entries + 3
  else { return 96 }
  passed = before
  return 0
}


/// One byte read of a memory object, or nil when the call does not return.
func memoryByte(_ kernel: inout Kernel, _ memory: Handle, _ offset: UInt64) -> UInt8? {
  var byte: UInt8 = 0
  var ok = false
  withUnsafeMutableBytes(of: &byte) { out in
    ok = (try? kernel.memoryRead(memory, offset: offset, out: out)) != nil
  }
  return ok ? byte : nil
}

/// One byte written to a memory object: whether the call returned.
func memoryByteWritten(
  _ kernel: inout Kernel, _ memory: Handle, _ offset: UInt64, _ value: UInt8
) -> Bool {
  var byte = value
  var ok = false
  withUnsafeBytes(of: &byte) { input in
    ok = (try? kernel.memoryWrite(memory, offset: offset, in: input)) != nil
  }
  return ok
}

/// The MemoryInfo v1 record of one object through the generic `Object.info`
/// call, or nil when the call does not produce exactly that record.
func memoryInformation(_ kernel: inout Kernel, _ memory: Handle) -> MemoryInfo? {
  var storage = InlineArray<48, UInt8>(repeating: 0)
  var result: MemoryInfo? = nil
  withUnsafeMutableBytes(of: &storage) { bytes in
    guard let written = try? kernel.objectInfo(
      memory, topic: MemoryInfo.topic, version: 1, out: bytes),
      written == UInt64(bytes.count)
    else { return }
    result = MemoryInfo(wire: UnsafeRawBufferPointer(bytes))
  }
  return result
}

/// Section 31 "Ports and completions" with section 10.5's ring-backed
/// ports: the rings live in the pinned frames of one memory object, the
/// kernel stamps the ring header when the port is published, and packets
/// the process posts land in the completion ring as ring records, oldest
/// first, in the record encoding of Appendix A. A signal wait written to
/// the submission ring is armed without a kernel entry, completes when the
/// object is later signalled, and an already-signalled object completes in
/// the ring turn itself. Refusals: a memory handle that is not memory, a
/// second pin while one lives, a misaligned offset.
/// Nothing here may sleep: every wait polls or names an instant that has
/// passed. Returns the number of the first check that failed, or zero.
func ringPortChecks(_ kernel: inout Kernel, passed: UInt64) -> UInt64 {
  // Sixty-four entries of the port stride: the header page plus the two
  // rings, exactly the length the kernel requires of the range. The
  // object is one page larger, four pages in all, so the composition's
  // large-page reservation places every frame of it in one contiguous
  // aligned run and the pinned range's frames are contiguous, as the
  // rings require; the fourth page is never part of the pin.
  let entries: UInt32 = 64
  let length = UInt64(4096 + 2 * 64 * 64)
  guard let memory = try? kernel.memoryCreate(size: 4 * 4096) else { return 130 }
  var ringBase: UInt64 = 0
  // A handle that is not a memory object is wrong for rings whatever the
  // range is; a misaligned offset is invalid before the memory is looked
  // at. Both checks enter the kernel: only the entry count is the
  // library's own to know.
  guard let plainPort = try? kernel.portCreate() else { return 130 }
  guard refusal({ () throws(TesseraError) in
      _ = try kernel.portCreate(
        ring: PortRingDescriptor(memory: plainPort, offset: 0, length: length, entryCount: entries))
    }) == .wrongType,
    refusal({ () throws(TesseraError) in
      _ = try kernel.portCreate(
        ring: PortRingDescriptor(memory: memory, offset: 1, length: length, entryCount: entries))
    }) == .invalidArgument,
    refusal({ () throws(TesseraError) in try kernel.handleClose(plainPort) }) == .ok
  else { return 131 }

  guard let port = try? kernel.portCreate(
    ring: PortRingDescriptor(memory: memory, offset: 0, length: length, entryCount: entries))
  else { return 132 }

  // The frames behind the object are pages of this image's own memory.
  // The kernel stamped the ring header at the range's first frame when it
  // published the port: the magic and version of Appendix A name it.
  let backing = imageAddress() + Published.backingOffset
  for page in 0..<Published.backingPages {
    let at = backing + UInt64(page) * 4096
    guard let words = UnsafePointer<UInt32>(bitPattern: UInt(at)) else { continue }
    if words[0] == RingFormat.magic,
      words[1] & 0xffff == UInt32(RingFormat.version), words[1] >> 16 == 0
    {
      ringBase = at
      break
    }
  }
  guard ringBase != 0 else { return 133 }

  // A second pin while one lives is refused even over the same object,
  // and the first port's rings are undisturbed by the attempt.
  guard refusal({ () throws(TesseraError) in
      _ = try kernel.portCreate(
        ring: PortRingDescriptor(memory: memory, offset: 0, length: length, entryCount: entries))
    }) == .busy
  else { return 134 }

  // The completion-ring endpoint over the pinned memory: fresh, so every
  // index stands at zero and the header names the port completion side.
  var posted = false
  var popped = false
  var emptied = false
  var ringSignals = false
  if let atomic = UnsafePointer<Atomic<UInt32>>(bitPattern: UInt(ringBase)) {
    let words = UnsafeBufferPointer(start: atomic, count: Int(length) / 4)
    if var endpoint = RingEndpoint(fresh: words, completion: true, producer: false),
      endpoint.isPortCompletionReader
    {
      // Two posted packets queue on the port; the pump of Port.enter
      // moves them into the completion ring as two ring records in order,
      // stamped by the kernel with the time it published them at. The
      // third pop of an emptied ring waits. What the process reads from
      // the ring afterwards never enters the kernel.
      let first = Completion(key: 0x5151, result0: 11, result1: 12, aux: 13)
      let second = Completion(key: 0x5252, result0: 14, result1: 15, aux: 16)
      posted = refusal({ () throws(TesseraError) in try kernel.portPost(port, packet: first) })
          == .ok
        && refusal({ () throws(TesseraError) in try kernel.portPost(port, packet: second) })
          == .ok
      // The pump moves the queue into the ring before it answers; with
      // both packets gone from the queue and an instant behind the clock
      // there is nothing to wait for, so the answer is the timeout of an
      // empty port, never a sleep.
      if posted {
        posted = refusal({ () throws(TesseraError) in
          try kernel.portEnter(port, deadline: passed) }) == .timeout
      }
      if posted {
        var record = RingRecord()
        var secondRecord = RingRecord()
        if case .transferred = endpoint.pop(into: &record),
          case .transferred = endpoint.pop(into: &secondRecord)
        {
          func pair(_ record: RingRecord, _ index: Int) -> UInt64 {
            UInt64(record.words[index]) | UInt64(record.words[index + 1]) << 32
          }
          popped = pair(record, 0) == 0x5151 && pair(record, 8) == 11
            && pair(record, 10) == 12 && pair(record, 12) == 13
            && record.words[2] == 0 && pair(record, 14) >= passed
            && pair(secondRecord, 0) == 0x5252 && pair(secondRecord, 8) == 14
            && pair(secondRecord, 10) == 15 && pair(secondRecord, 12) == 16
            && pair(secondRecord, 14) >= pair(record, 14)
          var spare = RingRecord()
          if case .wait = endpoint.pop(into: &spare) { emptied = true }
        }
      }

      // A wait written to the submission ring never enters the kernel.
      // The first waits for a clear event and completes only after
      // Object.signal's call-return settlement; the second finds the event
      // still signalled and completes in the ring turn itself. Both read
      // back as Signal records through the completion ring.
      let signal = Signals(rawValue: 1 << 26)
      var armed = false
      var delivered = false
      var immediate = false
      if let event = try? kernel.eventCreate(),
        var submissions = SubmissionRing(fresh: words)
      {
        func pair(_ record: RingRecord, _ index: Int) -> UInt64 {
          UInt64(record.words[index]) | UInt64(record.words[index + 1]) << 32
        }
        func completionIsSignal(_ record: RingRecord, _ key: UInt64) -> Bool {
          pair(record, 0) == key && record.words[2] == 0 && record.words[6] == 1
            && pair(record, 8) == UInt64(signal.rawValue) && pair(record, 14) >= passed
        }
        var entriesBefore = kernel.gate.entries
        if (try? submissions.objectWaitAsync(
          event, signals: signal, options: .once, key: 0x6161)) != nil,
          kernel.gate.entries == entriesBefore,
          refusal({ () throws(TesseraError) in try kernel.portFlush(port) }) == .ok
        {
          var none = RingRecord()
          if case .wait = endpoint.pop(into: &none) { armed = true }
        }
        if armed,
          refusal({ () throws(TesseraError) in
            try kernel.objectSignal(event, set: signal, clear: Signals(rawValue: 0))
          }) == .ok,
          refusal({ () throws(TesseraError) in try kernel.portFlush(port) }) == .ok
        {
          var first = RingRecord()
          if case .transferred = endpoint.pop(into: &first) {
            delivered = completionIsSignal(first, 0x6161)
          }
        }
        entriesBefore = kernel.gate.entries
        if delivered,
          (try? submissions.objectWaitAsync(
            event, signals: signal, options: .once, key: 0x6162)) != nil,
          kernel.gate.entries == entriesBefore,
          refusal({ () throws(TesseraError) in try kernel.portFlush(port) }) == .ok
        {
          var second = RingRecord()
          if case .transferred = endpoint.pop(into: &second) {
            immediate = completionIsSignal(second, 0x6162)
          }
        }
        ringSignals = armed && delivered && immediate

        // A channel write and the read of what it queued are ring work as
        // well. Neither submission enters the kernel; `Port.flush` parks
        // the operation in the ring turn and carries it out after dropping
        // the turn's locks, completing both as Io records. The moved event
        // leaves the sender's table in the write and arrives under a new
        // name in the read.
        var ringChannels = false
        if ringSignals, let eventInfo = try? kernel.handleInfo(event),
          let (near, far) = try? kernel.channelCreate()
        {
          var sentBytes = InlineArray<16, UInt8>(repeating: 0)
          var readBytes = InlineArray<16, UInt8>(repeating: 0)
          var sentHandles = InlineArray<1, Handle>(repeating: .invalid)
          var readHandles = InlineArray<1, Handle>(repeating: .invalid)
          for index in 0..<16 { sentBytes[index] = UInt8(truncatingIfNeeded: 0x40 + index) }
          sentHandles[0] = event
          var writeCompleted = false
          var readCompleted = false
          var endsClosed = false
          func completionIsIo(
            _ record: RingRecord, _ key: UInt64, result0: UInt64, result1: UInt64
          ) -> Bool {
            pair(record, 0) == key && record.words[2] == 0
              && record.words[6] == CompletionKind.io.rawValue
              && pair(record, 8) == result0 && pair(record, 10) == result1
              && pair(record, 14) >= passed
          }
          var entriesBefore = kernel.gate.entries
          withUnsafeMutableBytes(of: &sentBytes) { sentRaw in
            withUnsafeMutableBytes(of: &sentHandles) { sentNames in
              let sending = sentNames.bindMemory(to: Handle.self)
              if (try? submissions.channelWrite(
                near, bytes: UnsafeRawBufferPointer(sentRaw),
                handles: UnsafeBufferPointer(rebasing: sending[..<1]), key: 0x6261)) != nil,
                kernel.gate.entries == entriesBefore,
                refusal({ () throws(TesseraError) in try kernel.portFlush(port) }) == .ok
              {
                var completion = RingRecord()
                if case .transferred = endpoint.pop(into: &completion) {
                  writeCompleted = completionIsIo(
                    completion, 0x6261, result0: 16, result1: 1)
                    && refusal({ () throws(TesseraError) in
                      _ = try kernel.handleInfo(event)
                    }) == .invalidHandle
                }
              }
            }
          }
          entriesBefore = kernel.gate.entries
          var arrivedClosed = false
          withUnsafeMutableBytes(of: &readBytes) { readRaw in
            withUnsafeMutableBytes(of: &readHandles) { readNames in
              let receiving = readNames.bindMemory(to: Handle.self)
              if writeCompleted,
                (try? submissions.channelRead(
                  far, bytes: readRaw, handles: receiving, key: 0x6262)) != nil,
                kernel.gate.entries == entriesBefore,
                refusal({ () throws(TesseraError) in try kernel.portFlush(port) }) == .ok
              {
                var completion = RingRecord()
                if case .transferred = endpoint.pop(into: &completion),
                  completionIsIo(completion, 0x6262, result0: 16, result1: 1),
                  let arrivedInfo = try? kernel.handleInfo(receiving[0]),
                  arrivedInfo.objectId == eventInfo.objectId
                {
                  readCompleted = true
                  for index in 0..<16 where readRaw[index] != UInt8(truncatingIfNeeded: 0x40 + index) {
                    readCompleted = false
                  }
                }
              }
              arrivedClosed = !receiving[0].isValid
                || refusal({ () throws(TesseraError) in
                  try kernel.handleClose(receiving[0])
                }) == .ok
            }
          }
          endsClosed = arrivedClosed
            && refusal({ () throws(TesseraError) in try kernel.handleClose(near) }) == .ok
            && refusal({ () throws(TesseraError) in try kernel.handleClose(far) }) == .ok
          ringChannels = writeCompleted && readCompleted && endsClosed
        }
        // A timer submission is ring work too. Its deadline already passed,
        // so flushing the turn both arms it and settles the due one-shot
        // before the completion-ring read; neither the submission nor the
        // read enters the kernel. The one expiration reports the firing
        // time, as Timer.set does through a system call.
        var ringTimers = false
        if ringSignals, let timer = try? kernel.timerCreate(clock: .monotonic) {
          entriesBefore = kernel.gate.entries
          var timerCompleted = false
          if (try? submissions.timerSet(timer, deadline: passed, key: 0x6363)) != nil,
            kernel.gate.entries == entriesBefore,
            refusal({ () throws(TesseraError) in try kernel.portFlush(port) }) == .ok,
            refusal({ () throws(TesseraError) in try kernel.portFlush(port) }) == .ok
          {
            var completion = RingRecord()
            if case .transferred = endpoint.pop(into: &completion) {
              timerCompleted = pair(completion, 0) == 0x6363 && completion.words[2] == 0
                && completion.words[6] == 2 && pair(completion, 8) == 1
                && pair(completion, 10) >= passed && pair(completion, 14) >= passed
            }
          }
          ringTimers = timerCompleted
            && refusal({ () throws(TesseraError) in try kernel.handleClose(timer) }) == .ok
        }
        ringSignals = ringSignals && ringChannels && ringTimers
        _ = try? kernel.handleClose(event)
      }
    }
  }
  guard posted, popped, emptied, ringSignals else { return 135 }

  // The port dies before its memory: closing both names in that order is
  // the lifetime section 10.5 gives the pin. The kernel settles the
  // port's death after the process is gone and must release the pin then.
  guard refusal({ () throws(TesseraError) in try kernel.handleClose(port) }) == .ok,
    refusal({ () throws(TesseraError) in try kernel.handleClose(memory) }) == .ok
  else { return 137 }
  return 0
}

/// Section 31 "Memory": memory objects over the kernel's pool. Creation,
/// the zero fill, writes and reads across a page boundary, range and size
/// refusals, resize, shared and copy-on-write slices, locking, and rights
/// narrowing. No mapping: this probe's process never maps the objects it
/// holds. Returns the number of the first check that failed, or zero.
func memoryChecks(_ kernel: inout Kernel, kernelAddress: UInt64) -> UInt64 {
  // A fresh object reads back zeros, in whole pages and across the seam.
  guard let memory = try? kernel.memoryCreate(size: 8192, options: .resizable) else { return 100 }
  var zeros = InlineArray<64, UInt8>(repeating: 1)
  var readsZero = true
  withUnsafeMutableBytes(of: &zeros) { bytes in
    guard (try? kernel.memoryRead(memory, offset: 8160, out: bytes)) != nil else {
      readsZero = false
      return
    }
    for byte in bytes where byte != 0 { readsZero = false }
  }
  guard readsZero else { return 101 }
  // The object owner's MemoryInfo answers through generic Object.info: its
  // size, options, nonzero identity and lack of a parent are exact. The
  // driver-only cache operation and contiguous allocation are refused for
  // this unentitled process, and an unknown option is invalid.
  guard let parentInformation = memoryInformation(&kernel, memory),
    parentInformation.size == 8192, parentInformation.options == .resizable,
    parentInformation.objectId != 0, parentInformation.parentId == 0
  else { return 121 }
  guard refusal({ () throws(TesseraError) in
    try kernel.memorySetCachePolicy(memory, policy: .writeCombining)
  }) == .notEntitled,
    refusal({ () throws(TesseraError) in
      _ = try kernel.memoryCreate(size: 4096, options: .contiguous)
    }) == .notEntitled,
    refusal({ () throws(TesseraError) in
      _ = try kernel.memoryCreate(size: 4096, options: MemoryOptions(rawValue: 1 << 5))
    }) == .invalidArgument
  else { return 122 }
  // Written bytes come back exactly, across the page boundary, and the
  // pages neither side of the written seam keep their zeros.
  var pattern = InlineArray<64, UInt8>(repeating: 0)
  for index in 0..<64 { pattern[index] = UInt8(truncatingIfNeeded: index &* 7 &+ 3) }
  var written = false
  withUnsafeBytes(of: &pattern) { input in
    written = (try? kernel.memoryWrite(memory, offset: 8160, in: input)) != nil
  }
  var echo = InlineArray<64, UInt8>(repeating: 0)
  var matches = true
  withUnsafeMutableBytes(of: &echo) { out in
    guard written, (try? kernel.memoryRead(memory, offset: 8160, out: out)) != nil else {
      matches = false
      return
    }
    for index in 0..<64 where out[index] != UInt8(truncatingIfNeeded: index &* 7 &+ 3) {
      matches = false
    }
  }
  guard matches else { return 102 }
  // A byte neither side of the seam keeps its zero.
  guard memoryByte(&kernel, memory, 8159) == 0, memoryByte(&kernel, memory, 8224) == 0
  else { return 120 }
  // Past the end is out of range, for reads and writes alike; a zero-length
  // object cannot be created, and LibTessera itself refuses it without
  // entering the kernel.
  var byte: UInt8 = 0
  var outOfRange = ErrorCode.ok
  var writeOutOfRange = ErrorCode.ok
  withUnsafeMutableBytes(of: &byte) { bytes in
    outOfRange = refusal { () throws(TesseraError) in
      try kernel.memoryRead(memory, offset: 8192, out: bytes) }
    writeOutOfRange = refusal { () throws(TesseraError) in
      try kernel.memoryWrite(memory, offset: 8192, in: UnsafeRawBufferPointer(bytes)) }
  }
  let entries = kernel.gate.entries
  guard outOfRange != .ok, writeOutOfRange != .ok,
    refusal({ () throws(TesseraError) in
      _ = try kernel.memoryCreate(size: 0) }) == .invalidArgument,
    kernel.gate.entries == entries
  else { return 103 }
  // The kernel's own memory is not a buffer the process can read into or
  // write from.
  let copyRefused = refusal { () throws(TesseraError) in
    try kernel.memoryRead(
      memory, offset: 0,
      out: UnsafeMutableRawBufferPointer(
        start: UnsafeMutableRawPointer(bitPattern: UInt(kernelAddress)), count: 1)) }
  let writeCopyRefused = refusal { () throws(TesseraError) in
    try kernel.memoryWrite(
      memory, offset: 0,
      in: UnsafeRawBufferPointer(
        start: UnsafeRawPointer(bitPattern: UInt(kernelAddress)), count: 1)) }
  guard copyRefused != .ok, writeCopyRefused != .ok else { return 104 }
  // Resize grows within the pool and shrinks back; the bytes below the
  // shrink survive it.
  guard refusal({ () throws(TesseraError) in try kernel.memoryResize(memory, size: 16384) }) == .ok,
    refusal({ () throws(TesseraError) in try kernel.memoryResize(memory, size: 8192) }) == .ok
  else { return 105 }
  guard memoryByte(&kernel, memory, 8160) == UInt8(truncatingIfNeeded: 3) else { return 118 }
  // An object created without the resizable option stays its size.
  guard let fixed = try? kernel.memoryCreate(size: 4096),
    refusal({ () throws(TesseraError) in try kernel.memoryResize(fixed, size: 8192) }) != .ok,
    refusal({ () throws(TesseraError) in try kernel.handleClose(fixed) }) == .ok
  else { return 106 }
  // A shared slice sees what the parent holds: the byte written at the seam
  // above is the parent's byte at 8160, the slice's at 4064.
  guard let shared = try? kernel.memorySlice(memory, offset: 4096, length: 4096, options: .shared)
  else { return 107 }
  guard let sharedInformation = memoryInformation(&kernel, shared),
    sharedInformation.size == 4096, sharedInformation.parentId == parentInformation.objectId,
    sharedInformation.objectId != parentInformation.objectId
  else { return 123 }
  guard memoryByte(&kernel, shared, 4064) == UInt8(truncatingIfNeeded: 3) else { return 108 }
  // Write through the slice, read back through the parent.
  guard memoryByteWritten(&kernel, shared, 0, 0x5a),
    memoryByte(&kernel, memory, 4096) == 0x5a,
    refusal({ () throws(TesseraError) in try kernel.handleClose(shared) }) == .ok
  else { return 109 }
  // A copy-on-write slice starts as a copy of the parent but a write to it
  // does not reach the parent. The marker is written before the slice is
  // taken: the slice is a copy of the parent as it then was.
  guard memoryByteWritten(&kernel, memory, 100, 0x3c) else { return 119 }
  guard let copy = try? kernel.memorySlice(memory, offset: 0, length: 4096, options: .copyOnWrite)
  else { return 110 }
  guard memoryByte(&kernel, copy, 100) == 0x3c else { return 111 }
  guard memoryByteWritten(&kernel, copy, 0, 0xa5),
    memoryByte(&kernel, copy, 0) == 0xa5,
    let parentZero = memoryByte(&kernel, memory, 0), parentZero != 0xa5,
    refusal({ () throws(TesseraError) in try kernel.handleClose(copy) }) == .ok
  else { return 112 }
  // A slice beyond the parent's end is out of range.
  guard refusal({ () throws(TesseraError) in
    _ = try kernel.memorySlice(memory, offset: 8192, length: 4096, options: .shared)
  }) != .ok else { return 113 }
  // Locking pins the object and unlocking releases it.
  guard let survived = try? kernel.memoryLock(memory),
    refusal({ () throws(TesseraError) in try kernel.memoryUnlock(memory) }) == .ok
  else { return 114 }
  _ = survived
  // A handle replaced by a read-only one may still read but not write, and
  // the object survives the replacement.
  guard let readOnly = try? kernel.handleReplace(
    memory, rights: Rights(rawValue: Rights.inspect.rawValue | Rights.read.rawValue))
  else { return 115 }
  guard memoryByte(&kernel, readOnly, 0) != nil else { return 116 }
  var roByte: UInt8 = 1
  var roRefused = ErrorCode.ok
  withUnsafeBytes(of: &roByte) { input in
    roRefused = refusal { () throws(TesseraError) in
      try kernel.memoryWrite(readOnly, offset: 0, in: input) }
  }
  guard roRefused == .accessDenied,
    refusal({ () throws(TesseraError) in try kernel.handleClose(readOnly) }) == .ok
  else { return 117 }
  return 0
}

/// Section 31 "Memory" with Tarwin section 13's address space: mappings of
/// memory objects in the process's own address space across the trap
/// boundary. Fixed placement, the exact query records, protection changes
/// and their W|X refusal, partial unmaps that split a mapping, floor-hint
/// placement of a mapping and a reservation in the ordinary region, and
/// commit and decommit counted in the query record. Nothing here
/// dereferences a mapping: this
/// machine publishes no translations for them, so what the checks read is
/// the kernel's exact bookkeeping, each word having crossed the boundary.
/// Every mapping is unmapped and every object closed before the checks end,
/// so the frames come back to the pool for the ring-backed port checks.
/// Returns the number of the first check that failed, or zero.
func mappingChecks(_ kernel: inout Kernel) -> UInt64 {
  // Fixed addresses inside the ordinary mapping region of Appendix A.2,
  // far enough apart that no check's extent or guard ever meets another's.
  let ordinaryBase: UInt64 = 1 << 43
  let fixedA = ordinaryBase + 0x100_0000
  let fixedC = ordinaryBase + 0x200_0000
  let fixedE = ordinaryBase + 0x300_0000
  guard let memory = try? kernel.memoryCreate(size: 8192),
    let information = memoryInformation(&kernel, memory)
  else { return 140 }

  // A fixed read-write mapping of the whole object lands exactly where it
  // was placed, and the query record is the mapping's own: base, length,
  // protection, the object's koid, no offset, and the committed count the
  // object's own MemoryInfo reports for the same pages.
  guard let placedA = try? kernel.memoryMap(
    memory, offset: 0, length: 8192, protection: Protection.read.union(.write), options: .fixed, hint: fixedA),
    placedA == fixedA
  else { return 141 }
  guard let first = try? kernel.memoryQuery(address: fixedA),
    first.base == fixedA, first.length == 8192, first.protection == Protection.read.union(.write),
    first.objectId == information.objectId, first.objectOffset == 0,
    first.committed == information.committed, first.options.contains(.fixed)
  else { return 142 }
  // An address inside the mapping answers with the mapping's base; the
  // first byte past its end is a hole.
  guard let middle = try? kernel.memoryQuery(address: fixedA + 4096), middle.base == fixedA,
    refusal({ () throws(TesseraError) in _ = try kernel.memoryQuery(address: fixedA + 8192) })
      == .notFound
  else { return 143 }

  // Protection is exact in both directions, and a writable-executable
  // request is the kernel's policy refusal in protect as it is in map,
  // leaving the mapping as it was.
  guard refusal({ () throws(TesseraError) in
    try kernel.memoryProtect(base: fixedA, length: 8192, protection: .read) }) == .ok,
    let readOnly = try? kernel.memoryQuery(address: fixedA), readOnly.protection == .read
  else { return 144 }
  guard refusal({ () throws(TesseraError) in
    try kernel.memoryProtect(base: fixedA, length: 8192, protection: Protection.read.union(.write)) }) == .ok,
    let writable = try? kernel.memoryQuery(address: fixedA),
    writable.protection == Protection.read.union(.write)
  else { return 145 }
  guard refusal({ () throws(TesseraError) in
    try kernel.memoryProtect(base: fixedA, length: 8192, protection: Protection.write.union(.execute)) })
      == .notEntitled,
    refusal({ () throws(TesseraError) in
      _ = try kernel.memoryMap(
        memory, offset: 0, length: 4096, protection: Protection.write.union(.execute), hint: fixedC + 0x8000) })
      == .notEntitled,
    let unchanged = try? kernel.memoryQuery(address: fixedA),
    unchanged.protection == Protection.read.union(.write)
  else { return 146 }
  // A second fixed mapping over the first is already occupied; an extent
  // the object does not cover is out of range before any placement.
  guard refusal({ () throws(TesseraError) in
    _ = try kernel.memoryMap(
      memory, offset: 0, length: 4096, protection: .read, options: .fixed, hint: fixedA) })
      == .alreadyExists,
    refusal({ () throws(TesseraError) in
      _ = try kernel.memoryMap(memory, offset: 4096, length: 8192, protection: .read, hint: fixedC) })
      == .outOfRange
  else { return 147 }

  // Unmapping the first page splits the mapping exactly: the head is a
  // hole, the tail keeps its base, length and object offset moved by a page.
  guard refusal({ () throws(TesseraError) in try kernel.memoryUnmap(base: fixedA, length: 4096) })
    == .ok,
    refusal({ () throws(TesseraError) in _ = try kernel.memoryQuery(address: fixedA) }) == .notFound,
    let tail = try? kernel.memoryQuery(address: fixedA + 4096),
    tail.base == fixedA + 4096, tail.length == 4096, tail.objectOffset == 4096
  else { return 148 }
  guard refusal({ () throws(TesseraError) in try kernel.memoryUnmap(base: fixedA + 4096, length: 4096) })
    == .ok,
    refusal({ () throws(TesseraError) in _ = try kernel.memoryQuery(address: fixedA + 4096) })
      == .notFound
  else { return 149 }

  // A mapping the process gives only a floor for is the first gap at or
  // above it inside the ordinary region (section 13.9): with nothing
  // occupied there, exactly the floor, and the query answers there.
  let floorG = ordinaryBase + 0x400_0000
  guard let dynamic = try? kernel.memoryMap(
    memory, offset: 0, length: 8192, protection: .read, hint: floorG),
    dynamic == floorG,
    let drawn = try? kernel.memoryQuery(address: dynamic), drawn.base == dynamic,
    refusal({ () throws(TesseraError) in try kernel.memoryUnmap(base: dynamic, length: 8192) })
      == .ok
  else { return 150 }

  // A private fixed mapping is the copy-on-write clone the kernel owns;
  // its query record names the object the process mapped, not the clone.
  guard let placedC = try? kernel.memoryMap(
    memory, offset: 0, length: 8192, protection: Protection.read.union(.write), options: MapOptions.fixed.union(.private),
    hint: fixedC),
    placedC == fixedC,
    let privateView = try? kernel.memoryQuery(address: fixedC),
    privateView.base == fixedC, privateView.objectId == information.objectId,
    privateView.options.contains(.private),
    refusal({ () throws(TesseraError) in try kernel.memoryUnmap(base: fixedC, length: 8192) })
      == .ok,
    refusal({ () throws(TesseraError) in _ = try kernel.memoryQuery(address: fixedC) }) == .notFound
  else { return 151 }

  // A reservation placed the same way: its query record is base and length
  // with no object and no protection, and unmapping the range releases it
  // whole.
  let floorR = ordinaryBase + 0x500_0000
  guard let reserved = try? kernel.memoryReserve(length: 16384, alignment: 4096, hint: floorR),
    reserved == floorR,
    let hole = try? kernel.memoryQuery(address: reserved + 4096),
    hole.base == reserved, hole.length == 16384, hole.objectId == 0,
    hole.protection.rawValue == 0,
    refusal({ () throws(TesseraError) in try kernel.memoryUnmap(base: reserved, length: 16384) })
      == .ok,
    refusal({ () throws(TesseraError) in _ = try kernel.memoryQuery(address: reserved + 4096) })
      == .notFound
  else { return 152 }

  // Commit and decommit move the query record's committed count exactly:
  // nothing of a fresh object is backed, two committed pages count 8192,
  // and decommitting the first leaves one. A commit into a hole is told
  // there is nothing there.
  guard let commitMemory = try? kernel.memoryCreate(size: 8192),
    let placedE = try? kernel.memoryMap(
      commitMemory, offset: 0, length: 8192, protection: Protection.read.union(.write), options: .fixed,
      hint: fixedE),
    placedE == fixedE,
    let uncommitted = try? kernel.memoryQuery(address: fixedE), uncommitted.committed == 0
  else { return 153 }
  guard refusal({ () throws(TesseraError) in try kernel.memoryCommit(base: fixedE, length: 8192) })
    == .ok,
    let committed = try? kernel.memoryQuery(address: fixedE), committed.committed == 8192
  else { return 154 }
  guard refusal({ () throws(TesseraError) in try kernel.memoryDecommit(base: fixedE, length: 4096) })
    == .ok,
    let lowered = try? kernel.memoryQuery(address: fixedE), lowered.committed == 4096,
    refusal({ () throws(TesseraError) in
      try kernel.memoryCommit(base: fixedE + 0x8000, length: 4096) }) == .notFound,
    refusal({ () throws(TesseraError) in try kernel.memoryUnmap(base: fixedE, length: 8192) })
      == .ok,
    refusal({ () throws(TesseraError) in try kernel.handleClose(commitMemory) }) == .ok
  else { return 155 }

  // What LibTessera can tell is malformed never enters the kernel: a
  // zero-length map and a reservation whose alignment is no power of two.
  let entriesBefore = kernel.gate.entries
  guard refusal({ () throws(TesseraError) in
    _ = try kernel.memoryMap(memory, offset: 0, length: 0, protection: .read) })
      == .invalidArgument,
    refusal({ () throws(TesseraError) in
      _ = try kernel.memoryReserve(length: 4096, alignment: 3 * 4096) }) == .invalidArgument,
    kernel.gate.entries == entriesBefore
  else { return 157 }

  guard refusal({ () throws(TesseraError) in try kernel.handleClose(memory) }) == .ok
  else { return 158 }
  return 0
}

/// Section 28.2's user trace ring: initialize the canonical shared region,
/// attach this thread's `ThreadTrace` surface, enable one category in the
/// shared bitmap and write one event of every record kind without a system
/// call. A disabled category is one bitmap load, and a malformed begin is
/// local validation; neither reaches the ring, the dropped count or the
/// kernel. The kernel half independently reads the same bytes at the end of
/// the probe.
func traceChecks(_ kernel: inout Kernel) -> UInt64 {
  // The writer's ownership token is this thread's control-block address,
  // read back from the architecture's thread pointer on every enabled event.
  // Establish the one control block before counting the entries the trace
  // surface itself must not make. The boot machine starts this process with
  // no thread pointer because its ordinary system-call probe needs none.
  let control = imageAddress() + Published.traceThreadControlBlockOffset
  guard let controlPointer = UnsafeMutableRawPointer(bitPattern: UInt(control))
  else { return 175 }
  for index in 0..<64 { controlPointer.storeBytes(of: UInt8(0), toByteOffset: index, as: UInt8.self) }
  controlPointer.storeBytes(of: control, toByteOffset: 0, as: UInt64.self)
  setThreadPointer(control)

  let entries = kernel.gate.entries
  guard let time = TimePage(
    page: UnsafeRawBufferPointer(
      start: UnsafeRawPointer(bitPattern: UInt(imageAddress() + Published.timePageOffset)),
      count: Published.timePageBytes))
  else { return 160 }
  guard let mapBase = UnsafeMutableRawPointer(
    bitPattern: UInt(imageAddress() + Published.traceEnableMapOffset))
  else { return 176 }
  let mapWords = mapBase.assumingMemoryBound(to: Atomic<UInt64>.self)
  for index in 0..<(Published.traceEnableMapBytes / 8) {
    mapWords.advanced(by: index).initialize(to: Atomic(0))
  }
  guard let category = TraceCategory(Script.bytes(Script.traceCategory)),
    let disabled = TraceCategory(Script.bytes(Script.traceDisabledCategory))
  else { return 161 }
  let bit = category.bit(of: UInt64(Published.traceEnableMapBytes * 8))
  mapWords.advanced(by: Int(bit >> 6)).pointee.store(1 << (bit & 63), ordering: .relaxed)

  let ringBase = imageAddress() + Published.traceRingOffset
  guard let ringPointer = UnsafeMutableRawPointer(bitPattern: UInt(ringBase)),
    UserTraceRingLayout.initialize(
      region: UnsafeMutableRawBufferPointer(
        start: ringPointer, count: Published.traceRingBytes),
      capacity: Published.traceRingCapacity),
    var trace = ThreadTrace(
      clock: time, ringBase: ringBase,
      enableMapBase: imageAddress() + Published.traceEnableMapOffset)
  else { return 162 }

  guard trace.traceEnabled(category: category), !trace.traceEnabled(category: disabled),
    trace.traceBegin(
      category: category, name: Script.bytes(Script.traceSliceName),
      arguments: Script.bytes(Script.traceArguments)) == .stored,
    trace.traceInstant(category: category, name: Script.bytes(Script.traceInstantName)) == .stored,
    trace.traceCounter(
      category: category, name: Script.bytes(Script.traceCounterName),
      value: Script.traceCounterValue) == .stored,
    trace.traceFlow(
      category: category, name: Script.bytes(Script.traceFlowName),
      flowId: Script.traceFlowId, phase: .step) == .stored,
    trace.traceEnd(category: category) == .stored
  else { return 163 }
  guard trace.traceBegin(category: disabled, name: Script.bytes(Script.traceSliceName)) == .disabled,
    trace.traceInstant(category: disabled, name: Script.bytes(Script.traceInstantName)) == .disabled
  else { return 164 }
  // Moving the thread pointer is what running this writer value on another
  // thread would mean. An enabled write is refused before even malformed
  // content is inspected, while a disabled write still stops at the bitmap;
  // neither reaches the records or drop count the kernel reads below.
  let foreignControl = control + 64
  guard let foreignPointer = UnsafeMutableRawPointer(bitPattern: UInt(foreignControl))
  else { return 177 }
  for index in 0..<64 { foreignPointer.storeBytes(of: UInt8(0), toByteOffset: index, as: UInt8.self) }
  foreignPointer.storeBytes(of: foreignControl, toByteOffset: 0, as: UInt64.self)
  setThreadPointer(foreignControl)
  let foreignInstant = trace.traceInstant(
    category: category, name: Script.bytes(Script.traceInstantName))
  let empty = UnsafeRawBufferPointer(start: nil, count: 0)
  let foreignInvalid = trace.traceBegin(category: category, name: empty)
  let foreignDisabled = trace.traceInstant(
    category: disabled, name: Script.bytes(Script.traceInstantName))
  setThreadPointer(control)
  guard foreignInstant == .wrongThread, foreignInvalid == .wrongThread,
    foreignDisabled == .disabled
  else { return 174 }
  guard trace.traceBegin(category: category, name: empty) == .invalid else { return 165 }

  // A second ring is filled exactly to capacity. The next enabled event
  // cannot be written: the writer reports the full ring and counts that one
  // lost event in the shared header rather than overwriting history or
  // entering the kernel.
  let fullBase = imageAddress() + Published.traceFullRingOffset
  guard let fullPointer = UnsafeMutableRawPointer(bitPattern: UInt(fullBase)),
    UserTraceRingLayout.initialize(
      region: UnsafeMutableRawBufferPointer(
        start: fullPointer, count: Published.traceRingBytes),
      capacity: Published.traceRingCapacity),
    var fullTrace = ThreadTrace(
      clock: time, ringBase: fullBase,
      enableMapBase: imageAddress() + Published.traceEnableMapOffset)
  else { return 166 }
  for _ in 0..<Int(Published.traceRingCapacity) {
    guard fullTrace.traceInstant(
      category: category, name: Script.bytes(Script.traceInstantName)) == .stored
    else { return 167 }
  }
  guard fullTrace.traceInstant(
    category: category, name: Script.bytes(Script.traceInstantName)) == .full
  else { return 168 }
  // A full ring does not change the ordering of the earlier refusals: a
  // disabled category still stops at the bitmap and malformed content still
  // fails local validation, so neither is counted as a lost enabled event.
  guard fullTrace.traceInstant(
    category: disabled, name: Script.bytes(Script.traceInstantName)) == .disabled,
    fullTrace.traceBegin(category: category, name: empty) == .invalid
  else { return 173 }

  // A consumed ring slot is reused. The probe process plays the service for
  // the tail word because this one-thread machine has no concurrent reader:
  // after sixty-four long instant records it publishes tail = head, then the
  // writer reuses slot zero with a short record. The writer must zero what
  // the long record left after the short payload rather than let stale bytes
  // reach a later reader. This is shared-memory progress too, not a call.
  let reuseBase = imageAddress() + Published.traceReuseRingOffset
  guard let reusePointer = UnsafeMutableRawPointer(bitPattern: UInt(reuseBase)),
    UserTraceRingLayout.initialize(
      region: UnsafeMutableRawBufferPointer(
        start: reusePointer, count: Published.traceRingBytes),
      capacity: Published.traceRingCapacity),
    var reuseTrace = ThreadTrace(
      clock: time, ringBase: reuseBase,
      enableMapBase: imageAddress() + Published.traceEnableMapOffset)
  else { return 169 }
  for _ in 0..<Int(Published.traceRingCapacity) {
    guard reuseTrace.traceInstant(
      category: category, name: Script.bytes(Script.traceLongInstantName),
      arguments: Script.bytes(Script.traceArguments)) == .stored
    else { return 170 }
  }
  guard let reuseTail = UnsafeMutableRawPointer(
    bitPattern: UInt(reuseBase + UserTraceRingLayout.tailOffset))
  else { return 171 }
  reuseTail.assumingMemoryBound(to: Atomic<UInt64>.self).pointee.store(
    Published.traceRingCapacity, ordering: .releasing)
  guard reuseTrace.traceInstant(
    category: category, name: Script.bytes(Script.traceInstantName)) == .stored,
    kernel.gate.entries == entries
  else { return 172 }
  return 0
}

func probeGenerationPage() -> GenerationPage? {
  GenerationPage(
    page: UnsafeRawBufferPointer(
      start: UnsafeRawPointer(bitPattern: UInt(imageAddress() + Published.generationPageOffset)),
      count: Published.generationPageBytes))
}

/// Section 31 "Random": the machine's generation comes from the shared
/// generation page with no system call. The kernel half wrote the page with
/// the independent constants of `Published`; agreement is the reader's test.
func generationChecks(_ kernel: inout Kernel) -> UInt64 {
  let entries = kernel.gate.entries
  guard let page = probeGenerationPage() else { return 8 }
  let expected = RandomEpoch.virtualMachine(
    low: Published.generationLow, high: Published.generationHigh)
  for _ in 0..<1_000 {
    guard page.current() == expected else { return 9 }
  }
  guard kernel.gate.entries == entries else { return 9 }
  return 0
}

/// One 48-byte draw. The error is returned rather than thrown so the script
/// can turn it into its check number.
func randomDraw(
  _ generator: inout ThreadRandom, _ kernel: inout Kernel, _ page: GenerationPage,
  _ out: inout InlineArray<48, UInt8>
) -> ErrorCode {
  var answer = ErrorCode.ok
  withUnsafeMutableBytes(of: &out) { bytes in
    do throws(TesseraError) {
      try generator.randomFill(bytes, kernel: &kernel, epoch: page)
    } catch {
      answer = error.code
    }
  }
  return answer
}

func sameBytes(_ a: InlineArray<48, UInt8>, _ b: InlineArray<48, UInt8>) -> Bool {
  for index in 0..<48 where a[index] != b[index] { return false }
  return true
}

/// A thread generator is seeded through one kernel call and then draws with
/// none; another thread gets another seed.
func randomChecks(_ kernel: inout Kernel) -> UInt64 {
  guard let page = probeGenerationPage() else { return 12 }
  let entries = kernel.gate.entries
  var generator = ThreadRandom()
  var first = InlineArray<48, UInt8>(repeating: 0)
  var second = InlineArray<48, UInt8>(repeating: 0)
  guard randomDraw(&generator, &kernel, page, &first) == .ok,
    kernel.gate.entries == entries + 1
  else { return 12 }
  var nonzero = false
  for index in 0..<48 where first[index] != 0 { nonzero = true }
  guard nonzero else { return 13 }
  guard randomDraw(&generator, &kernel, page, &second) == .ok,
    kernel.gate.entries == entries + 1, !sameBytes(first, second)
  else { return 13 }

  var another = ThreadRandom()
  var other = InlineArray<48, UInt8>(repeating: 0)
  guard randomDraw(&another, &kernel, page, &other) == .ok,
    kernel.gate.entries == entries + 2, !sameBytes(first, other)
  else { return 14 }
  return 0
}

func probeSystemInfoPage() -> SystemInfoPage? {
  SystemInfoPage(
    page: UnsafeRawBufferPointer(
      start: UnsafeRawPointer(bitPattern: UInt(imageAddress() + Published.systemInfoPageOffset)),
      count: Published.systemInfoPageBytes))
}

/// Section 20.3's shared page: every topic is copied locally, and Session
/// names the very process and job the kernel's handle table names.
func systemInformationChecks(_ kernel: inout Kernel, job: Handle) -> UInt64 {
  guard let page = probeSystemInfoPage() else { return 15 }
  let own = kernel.processCurrent()
  guard own.isValid, let ownInfo = try? kernel.handleInfo(own),
    let jobInfo = try? kernel.handleInfo(job)
  else { return 15 }
  let entries = kernel.gate.entries

  guard let version = try? kernel.versionInfo(page: page),
    version.osCalVer == Published.osCalVer, version.libTesseraAbi == Published.libTesseraAbi,
    version.buildId == Published.buildId, version.isDebugImage, !version.isCertified
  else { return 15 }
  guard let machine = try? kernel.machineInfo(page: page),
    machine.arch == Published.machineArch, machine.pageSize == 4096, machine.cpuCount == 1,
    machine.performanceCpuCount == 1, machine.memoryTotal == Published.machineMemoryTotal,
    machine.cacheLineSize == Published.machineCacheLineSize
  else { return 16 }
  guard let backend = try? kernel.backendInfo(page: page),
    backend.kind == BackendInfo.Kind.native.rawValue,
    backend.major == Published.kernelVersionMajor, backend.minor == Published.kernelVersionMinor,
    backend.patch == Published.kernelVersionPatch, backend.kernelRights
  else { return 17 }
  guard let session = try? kernel.sessionInfo(page: page), session.appId == 0,
    session.processId == ownInfo.objectId, session.jobId == jobInfo.objectId, !session.isMain,
    kernel.gate.entries == entries
  else { return 18 }
  return 0
}

@_cdecl("user_main")
public func userMain(_ first: UInt64, _ kernelAddress: UInt64, _ unmappedAddress: UInt64) -> Never {
  var kernel = LibTessera(gate: CountedGate())
  let bootstrap = Handle(raw: first)
  // The job handle waits where the verdict will go.
  let job = Handle(raw: inheritedJob())

  // 0. The kernel's bootstrap channel carries the process's one Startup
  // message. The runtime-startup composition decodes it into the startup
  // table and copies launch and entitlement Memory into strict records:
  // the executable node, the process's arguments and its binary-searchable
  // entitlement set.
  var original = Handle.invalid
  var launch = Handle.invalid
  var entitlements = Handle.invalid
  var startupPassed = false
  var startupBytes = InlineArray<72, UInt8>(repeating: 0)
  var startupHandles = InlineArray<3, Handle>(repeating: .invalid)
  var launchCopy = InlineArray<4096, UInt8>(repeating: 0)
  var entitlementCopy = InlineArray<4096, UInt8>(repeating: 0)
  var entitlementOffsets = InlineArray<4, UInt32>(repeating: 0)
  withUnsafeMutableBytes(of: &startupBytes) { messageBytes in
    withUnsafeMutableBytes(of: &startupHandles) { handleBytes in
      let handles = handleBytes.bindMemory(to: Handle.self)
      withUnsafeMutableBytes(of: &launchCopy) { launchBytes in
        withUnsafeMutableBytes(of: &entitlementCopy) { entitlementBytes in
          withUnsafeMutableBytes(of: &entitlementOffsets) { rawOffsets in
            let offsets = rawOffsets.bindMemory(to: UInt32.self)
            guard let startup = try? kernel.runtimeStartup(
              bootstrap, startupBytes: messageBytes, startupHandles: handles,
              launchBytes: launchBytes, entitlementBytes: entitlementBytes,
              entitlementOffsets: offsets),
              startup.message.entryCount == 3, startup.message.flags.rawValue == 0,
              startup.message.appId == 0, startup.message.processId != 0,
              startup.message.jobId != 0,
              let executable = startup.table.handle(.executable),
              let launchHandle = startup.table.handle(.launch),
              let entitlementHandle = startup.table.handle(.entitlements),
              let launchDescription = try? kernel.handleInfo(launchHandle),
              let entitlementDescription = try? kernel.handleInfo(entitlementHandle),
              launchDescription.rights
                == Rights(rawValue: Rights.inspect.rawValue | Rights.read.rawValue),
              entitlementDescription.rights == launchDescription.rights,
              startup.table.handle(.stdOut) == nil
            else { return }
            original = executable
            launch = launchHandle
            entitlements = entitlementHandle
            var argumentMarks: UInt64 = 0
            startup.arguments.forEachArgument { argument in
              if sameBytes(argument, "probe") { argumentMarks |= 1 }
              if sameBytes(argument, "--startup") { argumentMarks |= 2 }
            }
            guard startup.arguments.count == 2 else { return }
            let set = startup.entitlements
            let entitlementsRead = set.count == 2
              && set.contains(Script.bytes(Script.powerWakeEntitlement))
              && set.contains(Script.bytes(Script.realtimeEntitlement))
              && !set.contains(Script.bytes(Script.missingEntitlement))
              && set.value(Script.bytes(Script.realtimeEntitlement)) == nil
            guard argumentMarks == 3, entitlementsRead,
              let value = set.value(Script.bytes(Script.powerWakeEntitlement)),
              value.count == 1, value[0] == 1
            else { return }
            startupPassed = true
          }
        }
      }
    }
  }
  guard startupPassed, original.isValid, launch.isValid, entitlements.isValid,
    refusal({ () throws(TesseraError) in try kernel.handleClose(launch) }) == .ok,
    refusal({ () throws(TesseraError) in try kernel.handleClose(entitlements) }) == .ok,
    refusal({ () throws(TesseraError) in try kernel.handleClose(bootstrap) }) == .ok
  else { stop(19) }

  // 1. Handle.info fills a record on this process's stack; the object is the
  // executable node the startup message installed.
  guard let info = try? kernel.handleInfo(original), info.type == .node, info.objectId != 0 else {
    stop(1)
  }

  // 2. A duplicate with the same rights is a second name for that object.
  guard let duplicate = try? kernel.handleDuplicate(original, rights: .same),
    duplicate != original, duplicate.isValid,
    let duplicateInfo = try? kernel.handleInfo(duplicate), duplicateInfo == info
  else { stop(2) }

  // 3. Replace reduces the rights and kills the old name.
  let reduced = Rights(rawValue: Rights.inspect.rawValue | Rights.duplicate.rawValue)
  guard let replaced = try? kernel.handleReplace(duplicate, rights: reduced),
    let replacedInfo = try? kernel.handleInfo(replaced), replacedInfo.rights == reduced,
    replacedInfo.objectId == info.objectId
  else { stop(3) }
  do throws(TesseraError) {
    _ = try kernel.handleInfo(duplicate)
    stop(4)
  } catch {
    guard error.code == .invalidHandle else { stop(4) }
  }
  // Rights cannot grow back through a duplicate.
  do throws(TesseraError) {
    _ = try kernel.handleDuplicate(replaced, rights: info.rights)
    stop(5)
  } catch {
    guard error.code != .ok else { stop(5) }
  }

  // 4. Version information decodes to what the kernel published.
  guard let version = try? kernel.versionInfo(), version.osCalVer == Published.osCalVer,
    version.libTesseraAbi == Published.libTesseraAbi, version.buildId == Published.buildId
  else { stop(6) }
  // A buffer too small for the record is refused with the size it needs.
  var small: UInt64 = 0
  var needed: UInt64 = 0
  var refused = false
  withUnsafeMutableBytes(of: &small) { bytes in
    do throws(TesseraError) {
      _ = try kernel.systemInfo(.version, out: bytes)
    } catch {
      refused = error.code == .bufferTooSmall
      needed = error.detail
    }
  }
  guard refused, needed >= UInt64(VersionInfo.byteCount) else { stop(7) }

  // 5. The clocks, from the time page with the machine's counter and from
  // the kernel.
  var t0: UInt64 = 0
  let failedClock = clockChecks(&kernel, passed: &t0)
  guard failedClock == 0 else { stop(failedClock) }

  // 5b. The machine generation, from its shared page without the kernel,
  // and per-thread random draws seeded once each through the kernel.
  let failedGeneration = generationChecks(&kernel)
  guard failedGeneration == 0 else { stop(failedGeneration) }
  let failedRandom = randomChecks(&kernel)
  guard failedRandom == 0 else { stop(failedRandom) }
  let failedInformation = systemInformationChecks(&kernel, job: job)
  guard failedInformation == 0 else { stop(failedInformation) }

  // 5c. The no-entry trace surface: the shared bitmap and canonical ring
  // are user memory, so every enabled event is a local write whose bytes the
  // kernel half validates after the process ends.
  let failedTrace = traceChecks(&kernel)
  guard failedTrace == 0 else { stop(failedTrace) }

  // 6. Log.write has seven words: more than six, so LibTessera passes them
  // in the argument block the kernel copies from this process.
  guard let shortLevel = LogLevel(rawValue: Script.shortLevel),
    let longLevel = LogLevel(rawValue: Script.longLevel)
  else { stop(10) }
  do throws(TesseraError) {
    try kernel.logWrite(
      shortLevel, subsystem: Script.bytes(Script.subsystem), category: Script.bytes(Script.category),
      message: Script.bytes(Script.shortMessage))
    try kernel.logWrite(
      longLevel, subsystem: Script.bytes(Script.subsystem), category: Script.bytes(Script.category),
      message: Script.bytes(Script.longMessage))
  } catch { stop(10) }
  // Text the process cannot read is not something it can log: the kernel's
  // memory and an unmapped address are both refused.
  for address in [kernelAddress, unmappedAddress] as InlineArray<2, UInt64> {
    guard logIsRefused(&kernel, address) else { stop(11) }
  }

  // 7. Events, signals, object waits, names and records.
  let failedEvent = eventChecks(&kernel, passed: t0)
  guard failedEvent == 0 else { stop(failedEvent) }

  // 8. Wait-on-address and the owner lock, on a word of this stack.
  var cell: UInt32 = 7
  var failedSync: UInt64 = 0
  withUnsafeMutableBytes(of: &cell) { bytes in
    failedSync = syncChecks(
      &kernel, word: UnsafePointer(bytes.baseAddress!.assumingMemoryBound(to: Atomic<UInt32>.self)),
      passed: t0, kernelAddress: kernelAddress)
  }
  guard failedSync == 0 else { stop(failedSync) }

  // 9. Channels: creation, wire messages, handle transfer, peer close.
  let failedChannel = channelChecks(&kernel, passed: t0, kernelAddress: kernelAddress)
  guard failedChannel == 0 else { stop(failedChannel) }

  // 10. Ports: user packets through a port's queue, in order.
  let failedPort = portChecks(&kernel, passed: t0, kernelAddress: kernelAddress)
  guard failedPort == 0 else { stop(failedPort) }

  // 11. Jobs under the process's own, and the process's name for itself.
  let failedJob = jobChecks(&kernel, job: job, passed: t0)
  guard failedJob == 0 else { stop(failedJob) }

  // 11b. Memory objects: creation, reads and writes, resize, slices, lock.
  let failedMemory = memoryChecks(&kernel, kernelAddress: kernelAddress)
  guard failedMemory == 0 else { stop(failedMemory) }

  // 11b'. The process's own address space: mappings of those objects,
  // protection, query, placement, reservation and commit. Runs before the
  // ring-backed port checks for the same reason they run after the memory
  // checks: every frame these checks committed is back in the pool.
  let failedMapping = mappingChecks(&kernel)
  guard failedMapping == 0 else { stop(failedMapping) }

  // 11c. Ring-backed ports: pinned memory-object frames carry the rings,
  // posted completions land in the completion ring. Runs after the memory
  // checks so no later object reuses frames a dying ring port still names.
  let failedRingPort = ringPortChecks(&kernel, passed: t0)
  guard failedRingPort == 0 else { stop(failedRingPort) }

  // 12. Close-many takes its names from this process's memory; afterwards
  // every name is dead.
  var names = (replaced, original)
  var closed = false
  withUnsafeMutableBytes(of: &names) { bytes in
    closed = (try? kernel.handleCloseMany(UnsafeBufferPointer(bytes.bindMemory(to: Handle.self))))
      != nil
  }
  guard closed else { stop(12) }
  do throws(TesseraError) {
    try kernel.handleClose(original)
    stop(13)
  } catch {
    guard error.code == .invalidHandle else { stop(13) }
  }

  // 13. The same instruction outside LibTessera's code ends the process.
  // The verdict carries how often LibTessera entered the kernel.
  report(passVerdict &+ kernel.gate.entries)
  outsideCallStub(TarwinCall.handleClose, 0)
  while true {}
}
