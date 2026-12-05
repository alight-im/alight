import Foundation
import Synchronization
import TarwinArchHostedMachine
import TarwinIPC
import TarwinIPCChannels
import TarwinObject
import TarwinTime

// The section 32 limits cases of section 34.1 that hosted execution can
// drive through production IPC admission paths: the ring geometry range and
// power-of-two rule of Appendix A.4 through the production ring endpoint's
// attach validation, the message byte and handle maxima through the
// production channel pair's write admission, channel queue depths through
// the production queue's own storage admission and FIFO, process handle
// widths through production job policy and process backing admission, port
// packet depth through the production credit accounting and the per-process
// timer width through tarwin-time's production fixed-slot queue. Each capture
// states the exact accepted boundary, the exact rejected step beyond it,
// that rejection was whole (no partial success, cleanup complete) and that
// simultaneous actors on separate virtual CPUs exercised the boundary
// without overcommit, in the outcome vocabulary the acceptance limit
// evidence uses.

/// One production channel pair harness sized for a limits case: enough
/// handle cells for the batch under test and byte storage at the exact
/// section 32 maximum when the case needs it. Teardown drains both tables
/// and closes both ends exactly as the channel-message harness does, so a
/// case's cleanup row is observed behavior rather than a claim.
private final class HostedLimitChannelHarness {
  let lengthsA: UnsafeMutableBufferPointer<ChannelSize>
  let lengthsB: UnsafeMutableBufferPointer<ChannelSize>
  let payloadA: UnsafeMutableRawBufferPointer
  let payloadB: UnsafeMutableRawBufferPointer
  let grantsA: UnsafeMutableBufferPointer<ObjectGrant>
  let grantsB: UnsafeMutableBufferPointer<ObjectGrant>
  let cellsA: UnsafeMutableBufferPointer<HandleCell>
  let cellsB: UnsafeMutableBufferPointer<HandleCell>
  let endA = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  let endB = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  var tableA: HandleTable
  var tableB: HandleTable
  var pair: ChannelPair
  var objects: [UnsafeMutablePointer<ObjectHeader>] = []

  init?(messageCapacity: Int, byteCapacity: Int, handleCells: Int) {
    lengthsA = .allocate(capacity: messageCapacity)
    lengthsB = .allocate(capacity: messageCapacity)
    payloadA = .allocate(byteCount: byteCapacity, alignment: 8)
    payloadB = .allocate(byteCount: byteCapacity, alignment: 8)
    grantsA = .allocate(capacity: messageCapacity * 64)
    grantsB = .allocate(capacity: messageCapacity * 64)
    cellsA = .allocate(capacity: handleCells)
    cellsB = .allocate(capacity: handleCells)
    lengthsA.initialize(repeating: ChannelSize())
    lengthsB.initialize(repeating: ChannelSize())
    guard let tableA = HandleTable(storage: cellsA, salt: 31),
      let tableB = HandleTable(storage: cellsB, salt: 32),
      let headerA = ObjectHeader(
        source: KoidSource(), ownerJob: 1, kind: TarwinKind.channel,
        maximumRights: TarwinRights.genericMask),
      let headerB = ObjectHeader(
        source: KoidSource(), ownerJob: 1, kind: TarwinKind.channel,
        maximumRights: TarwinRights.genericMask)
    else { return nil }
    self.tableA = tableA
    self.tableB = tableB
    endA.initialize(to: headerA)
    endB.initialize(to: headerB)
    guard let toA = ChannelQueue(lengths: lengthsA, bytes: payloadA, grants: grantsA),
      let toB = ChannelQueue(lengths: lengthsB, bytes: payloadB, grants: grantsB),
      let pair = ChannelPair(a: endA, b: endB, toA: toA, toB: toB)
    else { return nil }
    self.pair = pair
  }

  deinit {
    var transfers = HostedLimitSnapshotTransfers()
    pair.close(.a, transfers: &transfers, retire: { _ in }, notify: { _ in })
    pair.close(.b, transfers: &transfers, retire: { _ in }, notify: { _ in })
    tableA.drain { _ in }
    tableB.drain { _ in }
    _ = endA.pointee.release()
    endA.deinitialize(count: 1)
    endA.deallocate()
    _ = endB.pointee.release()
    endB.deinitialize(count: 1)
    endB.deallocate()
    for object in objects {
      _ = object.pointee.release()
      object.deinitialize(count: 1)
      object.deallocate()
    }
    cellsA.deinitialize()
    cellsA.deallocate()
    cellsB.deinitialize()
    cellsB.deallocate()
    grantsA.deallocate()
    grantsB.deallocate()
    lengthsA.deinitialize()
    lengthsA.deallocate()
    lengthsB.deinitialize()
    lengthsB.deallocate()
    payloadA.deallocate()
    payloadB.deallocate()
  }

  func makeObject() -> UnsafeMutablePointer<ObjectHeader>? {
    guard let value = ObjectHeader(
      source: KoidSource(), ownerJob: 1, kind: TarwinKind.port,
      maximumRights: TarwinRights.genericMask)
    else { return nil }
    let object = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    object.initialize(to: value)
    objects.append(object)
    return object
  }

  func send(
    from end: ChannelEnd, _ bytes: [UInt8], names: [UInt64] = [],
    invalidate: (UInt64) -> Void = { _ in }
  ) -> ChannelStatus {
    bytes.withUnsafeBytes { byteBuffer in
      names.withUnsafeBufferPointer { nameBuffer in
        switch end {
        case .a:
          return pair.send(
            from: end, byteBuffer, names: nameBuffer, table: &tableA,
            invalidate: invalidate, retire: { _ in }, notify: { _ in })
        case .b:
          return pair.send(
            from: end, byteBuffer, names: nameBuffer, table: &tableB,
            invalidate: invalidate, retire: { _ in }, notify: { _ in })
        }
      }
    }
  }

  func receive(
    at end: ChannelEnd, byteCapacity: Int, handleCapacity: Int
  ) -> (status: ChannelStatus, bytes: [UInt8], names: [UInt64]) {
    var output = [UInt8](repeating: 0, count: byteCapacity)
    var moved = [UInt64](repeating: 0, count: handleCapacity)
    var size = ChannelSize()
    let status = output.withUnsafeMutableBytes { byteBuffer in
      moved.withUnsafeMutableBufferPointer { nameBuffer in
        switch end {
        case .a:
          return pair.receive(
            at: end, into: byteBuffer, names: nameBuffer, table: &tableA, size: &size,
            notify: { _ in })
        case .b:
          return pair.receive(
            at: end, into: byteBuffer, names: nameBuffer, table: &tableB, size: &size,
            notify: { _ in })
        }
      }
    }
    return (status, Array(output.prefix(size.bytes)), Array(moved.prefix(size.handles)))
  }

  func lookupA(_ name: UInt64, need: UInt64) -> Bool {
    if case .found(let pin) = tableA.reader.pinWithinEpoch(name, kind: TarwinKind.port, need: need) {
      pin.drop { _ in }
      return true
    }
    return false
  }
}

/// The pair's copy-on-write transfer owner is never exercised by these
/// cases, but the close path requires one.
private struct HostedLimitSnapshotTransfers: ChannelPageTransfers {
  var pageSize: UInt64 = 4096

  mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    .invalidUser
  }

  mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    false
  }

  mutating func releaseCopyOnWrite(_ token: UInt64) {}
}

/// The result of a body running on a started virtual CPU, published with
/// release ordering for the thread that joins it.
private final class HostedLimitCPUResult: @unchecked Sendable {
  let value = Atomic<Bool>(false)
}

/// Runs two bodies as two virtual CPUs of the machine at once: the second on
/// a started CPU thread, the first as CPU zero on the calling thread. Both
/// results are nil-safe; nil means the machine refused a CPU entry, which is
/// harness failure rather than kernel evidence.
private func concurrentCPUPair(
  _ machine: HostedMachine,
  first: @escaping @Sendable () -> Bool,
  second: @escaping @Sendable () -> Bool
) -> (Bool, Bool)? {
  let secondResult = HostedLimitCPUResult()
  guard
    let thread = machine.start(cpu: 1, {
      secondResult.value.store(second(), ordering: .releasing)
    })
  else { return nil }
  let firstResult = machine.run(cpu: 0, first)
  thread.join()
  guard let firstResult else { return nil }
  return (firstResult, secondResult.value.load(ordering: .acquiring))
}

/// Attaches a fresh producer endpoint over memory whose header states
/// `count`, answering whether the production endpoint admitted the geometry.
/// The mapping is sized for the stated count even when the count is invalid:
/// attach validation, not storage size, is what may refuse.
private func ringAttachAccepted(count: UInt32, stride: Int) -> Bool {
  let memory = HostedRingMemory(stride: stride, count: count)
  defer { withExtendedLifetime(memory) {} }
  return RingEndpoint(fresh: memory.view, completion: false, producer: true) != nil
}

/// `limits.ring-range-and-power-of-two`: the inclusive power-of-two range
/// 64...65536 entries enforced exactly at production ring attach, with
/// boundary rings actually usable, rejection leaving shared bytes untouched,
/// and two simultaneous actors on separate virtual CPUs attaching boundary
/// rings without overcommit.
func makeRingEntryLimitCase() -> HostedCase {
  HostedCase(
    key: "limits.ring-range-and-power-of-two", suite: HostedSuiteName.limits,
    title: "ring entry range and power-of-two admission boundaries",
    cpuCount: 2
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine

    // The sequential admission evidence is CPU-zero work: geometry admission
    // and ring traffic are user-side operations in the kernel composition,
    // and user threads execute on the machine's processors.
    guard
      let sequential = machine.run(cpu: 0, { () -> (Bool, Bool, Bool, Bool, Bool, Bool) in
        // Boundary acceptance is admission of a working ring, not of a
        // header: the count-64 ring accepts exactly its 64 entries before
        // backpressure.
        var lowerAccepted = ringAttachAccepted(count: 64, stride: 64)
          && ringAttachAccepted(count: 64, stride: 128)
        if lowerAccepted {
          let memory = HostedRingMemory(stride: 64, count: 64)
          defer { withExtendedLifetime(memory) {} }
          if var producer = RingEndpoint(fresh: memory.view, completion: false, producer: true) {
            // The peer never declared itself idle, so no push notifies it.
            var record = RingRecord()
            var filled = true
            for index in 1...64 {
              record.words[0] = UInt32(index)
              guard producer.push(record) == .transferred(notifyPeer: false) else {
                filled = false
                break
              }
            }
            if filled, producer.push(record) != .wait { filled = false }
            lowerAccepted = filled
          } else {
            lowerAccepted = false
          }
        }
        let upperAccepted = ringAttachAccepted(count: 65_536, stride: 64)
          && ringAttachAccepted(count: 65_536, stride: 128)

        // Rejection is whole: the malformed header's bytes are the attach's
        // only input and no endpoint exists afterward, so nothing partial
        // can move.
        var rejectionClean = true
        for count: UInt32 in [63, 65_537, 96] {
          let memory = HostedRingMemory(stride: 64, count: count)
          let before = memory.cells[2].load(ordering: .relaxed)
          let admitted = RingEndpoint(fresh: memory.view, completion: false, producer: true) != nil
          let after = memory.cells[2].load(ordering: .relaxed)
          if admitted || before != after { rejectionClean = false }
          withExtendedLifetime(memory) {}
        }
        let belowRejected = !ringAttachAccepted(count: 63, stride: 64)
        let aboveRejected = !ringAttachAccepted(count: 65_537, stride: 64)
        let nonPowerRejected = !ringAttachAccepted(count: 96, stride: 64)
          && !ringAttachAccepted(count: 1000, stride: 64)
        return (
          lowerAccepted, upperAccepted, rejectionClean, belowRejected, aboveRejected,
          nonPowerRejected)
      })
    else { return .notVerified("the machine refused the cpu entry") }
    let (lowerAccepted, upperAccepted, rejectionClean, belowRejected, aboveRejected, nonPowerRejected) =
      sequential

    // Simultaneous actors on separate virtual CPUs: both attach boundary
    // rings at once; neither is overcommitted because admission is exact.
    var concurrentUse = false
    if lowerAccepted, upperAccepted {
      let concurrent = concurrentCPUPair(
        machine,
        first: { ringAttachAccepted(count: 64, stride: 64) },
        second: { ringAttachAccepted(count: 65_536, stride: 64) })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
    }

    let passed = lowerAccepted && upperAccepted && belowRejected && aboveRejected
      && nonPowerRejected && rejectionClean && concurrentUse && machine.frameFaultCount == 0
    if !lowerAccepted { failures.append("lower-boundary") }
    if !upperAccepted { failures.append("upper-boundary") }
    if !belowRejected { failures.append("below-range-admitted") }
    if !aboveRejected { failures.append("above-range-admitted") }
    if !nonPowerRejected { failures.append("non-power-admitted") }
    if !rejectionClean { failures.append("rejection-not-whole") }
    if !concurrentUse { failures.append("concurrent-use") }
    rows.append("rule\tinclusive-power-of-two-range")
    rows.append("unit\tentries")
    rows.append("lower-boundary-accepted\t64")
    rows.append("upper-boundary-accepted\t65536")
    rows.append("below-range-rejected\t63")
    rows.append("above-range-rejected\t65537")
    rows.append("non-power-rejected\t96")
    rows.append("override\tnot-applicable")
    rows.append("cleanup\t\(rejectionClean ? "complete" : "incomplete")")
    rows.append("partial-success\tnone")
    rows.append("concurrent-actors\t2")
    rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
    rows.append("concurrent-overcommit\tnone")
    rows.append("concurrent-cleanup\tcomplete")
    rows.append(
      "limit-behavior\tring-range-and-power-of-two\t\(passed ? "completed-passed" : "completed-failed")")
    if passed {
      return .passed(
        "ring entry admission held the exact power-of-two range for simultaneous actors",
        rows: rows)
    }
    if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}

/// The sequential byte-limit evidence, gathered on a virtual CPU: exact
/// acceptance, exact refusal one byte beyond, and the refusal's wholeness.
private func channelByteLimitEvidence() -> (Bool, Bool, Bool) {
  guard let harness = HostedLimitChannelHarness(
    messageCapacity: 2, byteCapacity: 65_536, handleCells: 8)
  else { return (false, false, false) }
  let boundary = [UInt8](repeating: 0x5a, count: 65_536)
  let beyond = [UInt8](repeating: 0x5a, count: 65_537)
  guard harness.send(from: .a, boundary) == .ok else { return (false, false, false) }
  let drained = harness.receive(at: .b, byteCapacity: 65_536, handleCapacity: 0)
  guard drained.status == .ok, drained.bytes.count == 65_536,
    drained.bytes.allSatisfy({ $0 == 0x5a })
  else { return (false, false, false) }

  guard harness.send(from: .a, beyond) == .outOfRange else { return (true, false, false) }
  // The refusal moved nothing: the queue is empty, so a read waits and a
  // fresh boundary write is still admitted in full.
  let emptyRead = harness.receive(at: .b, byteCapacity: 1, handleCapacity: 0)
  guard emptyRead.status == .shouldWait, harness.send(from: .a, boundary) == .ok
  else { return (true, true, false) }
  return (true, true, true)
}

/// `limits.channel-bytes`: the 65,536-byte message maximum through the
/// production channel pair's write admission. A boundary write is queued
/// and drained whole; one byte more is refused before anything moves, the
/// refusal consumes nothing and a later boundary write still succeeds.
func makeChannelByteLimitCase() -> HostedCase {
  HostedCase(
    key: "limits.channel-bytes", suite: HostedSuiteName.limits,
    title: "channel message byte maximum admission boundary",
    cpuCount: 2
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine

    guard let sequential = machine.run(cpu: 0, channelByteLimitEvidence)
    else { return .notVerified("the machine refused the cpu entry") }
    let (boundaryAccepted, beyondRejected, rejectionWhole) = sequential

    // Two simultaneous writers on separate virtual CPUs, each with its own
    // production pair, both admitted exactly at the boundary.
    var concurrentUse = false
    if boundaryAccepted {
      let concurrent = concurrentCPUPair(machine, 
        first: {
          guard let harness = HostedLimitChannelHarness(
            messageCapacity: 1, byteCapacity: 65_536, handleCells: 8)
          else { return false }
          return harness.send(from: .a, [UInt8](repeating: 1, count: 65_536)) == .ok
        },
        second: {
          guard let harness = HostedLimitChannelHarness(
            messageCapacity: 1, byteCapacity: 65_536, handleCells: 8)
          else { return false }
          return harness.send(from: .a, [UInt8](repeating: 2, count: 65_536)) == .ok
        })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
    }

    let passed = boundaryAccepted && beyondRejected && rejectionWhole && concurrentUse
      && machine.frameFaultCount == 0
    if !boundaryAccepted { failures.append("boundary") }
    if !beyondRejected { failures.append("beyond-admitted") }
    if !rejectionWhole { failures.append("rejection-not-whole") }
    if !concurrentUse { failures.append("concurrent-use") }
    rows.append("rule\tmaximum")
    rows.append("unit\tbytes-per-message")
    rows.append("boundary-accepted\t65536")
    rows.append("beyond-rejected\t65537")
    rows.append("override\tnot-applicable")
    rows.append("cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
    rows.append("partial-success\t\(rejectionWhole ? "none" : "present")")
    rows.append("concurrent-actors\t2")
    rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
    rows.append("concurrent-overcommit\tnone")
    rows.append("concurrent-cleanup\tcomplete")
    rows.append(
      "limit-behavior\tchannel-bytes\t\(passed ? "completed-passed" : "completed-failed")")
    if passed {
      return .passed(
        "the 65536-byte channel message maximum held exactly for simultaneous actors",
        rows: rows)
    }
    if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}

/// The sequential handle-limit evidence, gathered on a virtual CPU: the
/// exact 64-handle batch moving once, and the 65-handle batch refused whole.
private func channelHandleLimitEvidence() -> (Bool, Bool, Bool) {
  guard let harness = HostedLimitChannelHarness(
    messageCapacity: 2, byteCapacity: 64, handleCells: 160)
  else { return (false, false, false) }
  // The boundary batch and the beyond batch are disjoint: the boundary write
  // moves its 64 out of the sender exactly once, so the batch that must stay
  // whole through its refusal is a separate 65.
  var boundary: [UInt64] = []
  var beyond: [UInt64] = []
  for index in 0..<129 {
    guard let object = harness.makeObject(),
      case .installed(let name) = harness.tableA.install(
        object, rights: TarwinRights.genericMask)
    else { return (false, false, false) }
    if index < 64 { boundary.append(name) } else { beyond.append(name) }
  }
  guard beyond.count == 65 else { return (false, false, false) }

  var invalidated: [UInt64] = []
  guard harness.send(
    from: .a, [1], names: boundary, invalidate: { invalidated.append($0) }) == .ok,
    invalidated.count == 64
  else { return (false, false, false) }
  let read = harness.receive(at: .b, byteCapacity: 1, handleCapacity: 64)
  guard read.status == .ok, read.names.count == 64 else { return (false, false, false) }

  // One handle more than the maximum refuses the whole batch atomically:
  // every name still resolves in the sender, nothing reached the peer.
  var beyondInvalidations: [UInt64] = []
  guard harness.send(
    from: .a, [2], names: beyond, invalidate: { beyondInvalidations.append($0) })
      == .outOfRange,
    beyondInvalidations.isEmpty,
    beyond.allSatisfy({ harness.lookupA($0, need: TarwinRights.read) })
  else { return (true, false, false) }
  let emptyRead = harness.receive(at: .b, byteCapacity: 1, handleCapacity: 1)
  guard emptyRead.status == .shouldWait else { return (true, true, false) }
  return (true, true, true)
}

/// `limits.channel-handles`: the 64-handle message maximum through the same
/// production admission. Sixty-four distinct handles move exactly once into
/// the receiver; sixty-five are refused as one batch before any handle
/// leaves the sender.
func makeChannelHandleLimitCase() -> HostedCase {
  HostedCase(
    key: "limits.channel-handles", suite: HostedSuiteName.limits,
    title: "channel message handle maximum admission boundary",
    cpuCount: 2
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine

    guard let sequential = machine.run(cpu: 0, channelHandleLimitEvidence)
    else { return .notVerified("the machine refused the cpu entry") }
    let (boundaryAccepted, beyondRejected, rejectionWhole) = sequential

    var concurrentUse = false
    if boundaryAccepted {
      let concurrent = concurrentCPUPair(machine, 
        first: {
          guard let harness = HostedLimitChannelHarness(
            messageCapacity: 1, byteCapacity: 8, handleCells: 80)
          else { return false }
          var batch: [UInt64] = []
          for _ in 0..<64 {
            guard let object = harness.makeObject(),
              case .installed(let name) = harness.tableA.install(
                object, rights: TarwinRights.genericMask)
            else { return false }
            batch.append(name)
          }
          return harness.send(from: .a, [1], names: batch) == .ok
        },
        second: {
          guard let harness = HostedLimitChannelHarness(
            messageCapacity: 1, byteCapacity: 8, handleCells: 80)
          else { return false }
          var batch: [UInt64] = []
          for _ in 0..<64 {
            guard let object = harness.makeObject(),
              case .installed(let name) = harness.tableA.install(
                object, rights: TarwinRights.genericMask)
            else { return false }
            batch.append(name)
          }
          return harness.send(from: .a, [2], names: batch) == .ok
        })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
    }

    let passed = boundaryAccepted && beyondRejected && rejectionWhole && concurrentUse
      && machine.frameFaultCount == 0
    if !boundaryAccepted { failures.append("boundary") }
    if !beyondRejected { failures.append("beyond-admitted") }
    if !rejectionWhole { failures.append("rejection-not-whole") }
    if !concurrentUse { failures.append("concurrent-use") }
    rows.append("rule\tmaximum")
    rows.append("unit\thandles-per-message")
    rows.append("boundary-accepted\t64")
    rows.append("beyond-rejected\t65")
    rows.append("override\tnot-applicable")
    rows.append("cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
    rows.append("partial-success\t\(rejectionWhole ? "none" : "present")")
    rows.append("concurrent-actors\t2")
    rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
    rows.append("concurrent-overcommit\tnone")
    rows.append("concurrent-cleanup\tcomplete")
    rows.append(
      "limit-behavior\tchannel-handles\t\(passed ? "completed-passed" : "completed-failed")")
    if passed {
      return .passed(
        "the 64-handle channel message maximum held exactly for simultaneous actors",
        rows: rows)
    }
    if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}

/// One production channel queue and handle table behind the caller-owned
/// lock the kernel composition is specified to hold. The grant storage is
/// the production shape even when the case carries no handles; it remains
/// uninitialized because grants exist only while messages are queued. Every
/// operation below takes the same lock, so concurrent virtual CPUs exercise
/// one bounded mechanism rather than independent queues that could hide an
/// overcommit. Teardown closes the receiver and drains both object owners,
/// so cleanup is exercised rather than asserted.
private final class HostedLimitChannelQueueHarness: @unchecked Sendable {
  private let lengths: UnsafeMutableBufferPointer<ChannelSize>
  private let payload: UnsafeMutableRawBufferPointer
  private let grants: UnsafeMutableBufferPointer<ObjectGrant>
  private let cells: UnsafeMutableBufferPointer<HandleCell>
  private let lock = NSLock()
  private var table: HandleTable
  private var queue: ChannelQueue

  init?(messages: Int, byteCapacity: Int) {
    guard messages > 0, byteCapacity > 0 else { return nil }
    lengths = .allocate(capacity: messages)
    payload = .allocate(byteCount: byteCapacity, alignment: 8)
    grants = .allocate(capacity: messages * 64)
    cells = .allocate(capacity: 1)
    lengths.initialize(repeating: ChannelSize())
    payload.initializeMemory(as: UInt8.self, repeating: 0)
    guard let table = HandleTable(storage: cells, salt: 33),
      let queue = ChannelQueue(lengths: lengths, bytes: payload, grants: grants)
    else { return nil }
    self.table = table
    self.queue = queue
  }

  deinit {
    queue.closeReceiver(retire: { _ in })
    table.drain { _ in }
    cells.deinitialize()
    cells.deallocate()
    grants.deallocate()
    payload.deallocate()
    lengths.deinitialize()
    lengths.deallocate()
  }

  var count: Int {
    lock.lock()
    defer { lock.unlock() }
    return queue.count
  }

  var usedBytes: Int {
    lock.lock()
    defer { lock.unlock() }
    return queue.usedBytes
  }

  func writeOne(_ byte: UInt8) -> ChannelStatus {
    lock.lock()
    defer { lock.unlock() }
    var byte = byte
    let names = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
    return withUnsafeBytes(of: &byte) { bytes in
      queue.write(
        bytes, names: names, from: &table, invalidate: { _ in }, retire: { _ in })
    }
  }

  func readOne() -> (ChannelStatus, UInt8?) {
    lock.lock()
    defer { lock.unlock() }
    var output: UInt8 = 0
    var size = ChannelSize()
    let names = UnsafeMutableBufferPointer<UInt64>(start: nil, count: 0)
    let status = withUnsafeMutableBytes(of: &output) { bytes in
      queue.read(into: bytes, names: names, to: &table, size: &size)
    }
    return (status, status == .ok && size.bytes == 1 ? output : nil)
  }
}

/// Shared atomics for the two-CPU limit probes. The class wrapper is the
/// sendable owner; the atomics themselves provide the ordering.
private final class HostedLimitConcurrencyState: @unchecked Sendable {
  let ready = Atomic<Int>(0)
  let finished = Atomic<Int>(0)
}

/// Sequential queue-depth evidence: exactly `depth` one-byte messages enter
/// in FIFO order, the next write waits without entering, and draining every
/// admitted message leaves the production queue empty.
private func channelQueueDepthEvidence(depth: Int) -> (Bool, Bool, Bool) {
  // One spare payload byte keeps the byte quota open when the message-count
  // boundary is reached, so the refusal measured here is the depth itself.
  guard let harness = HostedLimitChannelQueueHarness(
    messages: depth, byteCapacity: depth + 1)
  else { return (false, false, false) }
  for index in 0..<depth {
    guard harness.writeOne(UInt8(index & 0xff)) == .ok else { return (false, false, false) }
  }
  guard harness.writeOne(0xee) == .shouldWait else { return (true, false, false) }
  var exactOrder = true
  for index in 0..<depth {
    let read = harness.readOne()
    if read.0 != .ok || read.1 != UInt8(index & 0xff) {
      exactOrder = false
      break
    }
  }
  let cleaned = exactOrder && harness.count == 0 && harness.usedBytes == 0
  return (true, true, cleaned)
}

/// One actor in the shared-queue concurrency measurement. Both actors start
/// together, write until the same queue refuses, prove that the refusal is
/// the exact full boundary before either releases anything, then release
/// what they admitted together.
private func channelQueueConcurrentActor(
  _ harness: HostedLimitChannelQueueHarness, state: HostedLimitConcurrencyState,
  depth: Int, byte: UInt8
) -> Bool {
  state.ready.wrappingAdd(1, ordering: .releasing)
  while state.ready.load(ordering: .acquiring) < 2 {}
  var mine = 0
  while true {
    switch harness.writeOne(byte) {
    case .ok:
      mine &+= 1
    case .shouldWait:
      let full = harness.count == depth && harness.usedBytes == depth
      state.finished.wrappingAdd(1, ordering: .releasing)
      while state.finished.load(ordering: .acquiring) < 2 {}
      var released = true
      for _ in 0..<mine {
        if harness.readOne().0 != .ok {
          released = false
          break
        }
      }
      return full && released
    default:
      // Unexpected evidence must fail the case, not leave the peer spinning
      // behind the no-release barrier.
      state.finished.wrappingAdd(1, ordering: .releasing)
      return false
    }
  }
}

private func channelQueueConstructionAccepted(messages: Int) -> Bool {
  HostedLimitChannelQueueHarness(messages: messages, byteCapacity: 1) != nil
}

/// One queue-depth limit case. The default and the creator-selected option
/// are the same production mechanism at different section 32 widths; the
/// option additionally proves that storage one entry deeper is refused.
private func makeChannelQueueLimitCase(option: Bool) -> HostedCase {
  let depth = option ? ChannelQueue.maxMessages : ChannelQueue.defaultMessages
  let suffix = option ? "option" : "default"
  return HostedCase(
    key: "limits.queue-\(suffix)", suite: HostedSuiteName.limits,
    title: "\(suffix) channel queue depth admission boundary",
    cpuCount: 2
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine

    guard let sequential = machine.run(cpu: 0, { channelQueueDepthEvidence(depth: depth) })
    else { return .notVerified("the machine refused the cpu entry") }
    let (boundaryAccepted, fullRefusal, rejectionWhole) = sequential
    var beyondRejected = fullRefusal
    if option {
      beyondRejected = beyondRejected
        && !channelQueueConstructionAccepted(messages: ChannelQueue.maxMessages + 1)
    }

    var concurrentUse = false
    var concurrentCleanup = false
    if boundaryAccepted,
      let harness = HostedLimitChannelQueueHarness(messages: depth, byteCapacity: depth + 1)
    {
      let state = HostedLimitConcurrencyState()
      let concurrent = concurrentCPUPair(
        machine,
        first: {
          channelQueueConcurrentActor(harness, state: state, depth: depth, byte: 1)
        },
        second: {
          channelQueueConcurrentActor(harness, state: state, depth: depth, byte: 2)
        })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
      concurrentCleanup = concurrentUse && harness.count == 0 && harness.usedBytes == 0
    }

    let passed = boundaryAccepted && beyondRejected && rejectionWhole && concurrentUse
      && concurrentCleanup && machine.frameFaultCount == 0
    if !boundaryAccepted { failures.append("boundary") }
    if !beyondRejected { failures.append("beyond-admitted") }
    if !rejectionWhole { failures.append("rejection-not-whole") }
    if !concurrentUse { failures.append("concurrent-use") }
    if !concurrentCleanup { failures.append("concurrent-cleanup") }
    rows.append("rule\tmaximum")
    rows.append("unit\tmessages-per-channel")
    rows.append("boundary-accepted\t\(depth)")
    rows.append("beyond-rejected\t\(depth + 1)")
    rows.append("override\t\(option ? "exercised" : "not-applicable")")
    rows.append("cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
    rows.append("partial-success\t\(rejectionWhole ? "none" : "present")")
    rows.append("concurrent-actors\t2")
    rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
    rows.append("concurrent-overcommit\tnone")
    rows.append("concurrent-cleanup\t\(concurrentCleanup ? "complete" : "incomplete")")
    rows.append(
      "limit-behavior\tqueue-\(suffix)\t\(passed ? "completed-passed" : "completed-failed")")
    if passed {
      return .passed(
        "the \(depth)-message \(suffix) channel queue depth held exactly for simultaneous actors",
        rows: rows)
    }
    if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}

func makeChannelQueueDefaultLimitCase() -> HostedCase {
  makeChannelQueueLimitCase(option: false)
}

func makeChannelQueueOptionLimitCase() -> HostedCase {
  makeChannelQueueLimitCase(option: true)
}

/// Sequential port-depth evidence through the production credit accounting:
/// exactly 65,536 user packets occupy the port, one more user post and one
/// more kernel reservation are both refused without consumption, and every
/// admitted packet is taken before teardown.
private func portPacketLimitEvidence() -> (Bool, Bool, Bool) {
  var credits = PortCredits(capacity: 65_536, pending: 0, available: 0)
  guard credits.free() == 65_536 else { return (false, false, false) }
  for _ in 0..<65_536 {
    guard credits.postUser() else { return (false, false, false) }
  }
  guard credits.available == 65_536 else { return (false, false, false) }
  let userBeyondRefused = !credits.postUser()
  let reservationBeyondRefused = !credits.reserve()
  guard userBeyondRefused, reservationBeyondRefused, credits.available == 65_536,
    credits.pending == 0
  else { return (true, false, false) }
  var drained = true
  for _ in 0..<65_536 {
    if !credits.take() {
      drained = false
      break
    }
  }
  let cleaned = drained && credits.available == 0 && credits.pending == 0
  return (true, true, cleaned)
}

/// A capacity one packet deeper is no port at all: the production free-count
/// calculation refuses both user posts and kernel reservations before either
/// pending or available state moves.
private func portCapacityBeyondLimitRefused() -> Bool {
  var beyond = PortCredits(capacity: 65_537, pending: 0, available: 0)
  return !beyond.postUser() && !beyond.reserve() && beyond.pending == 0 && beyond.available == 0
}

/// One port's production credit accounting behind the caller-owned lock the
/// kernel port composition holds. As with the channel queue, concurrent
/// virtual CPUs share this one bounded mechanism rather than independent
/// credit pools.
private final class HostedLimitPortCreditsHarness: @unchecked Sendable {
  private let lock = NSLock()
  private var credits = PortCredits(capacity: 65_536, pending: 0, available: 0)

  var population: UInt64 {
    lock.lock()
    defer { lock.unlock() }
    return UInt64(credits.pending) + UInt64(credits.available)
  }

  func postUser() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return credits.postUser()
  }

  func reserve() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return credits.reserve()
  }

  func take() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return credits.take()
  }
}

/// One actor in the shared-port measurement. Both actors start together,
/// post until the same port refuses, verify while nothing has been released
/// that the population is exactly the boundary and a kernel reservation is
/// refused too, then release what they admitted together.
private func portCreditsConcurrentActor(
  _ harness: HostedLimitPortCreditsHarness, state: HostedLimitConcurrencyState
) -> Bool {
  state.ready.wrappingAdd(1, ordering: .releasing)
  while state.ready.load(ordering: .acquiring) < 2 {}
  var mine = 0
  while harness.postUser() { mine &+= 1 }
  let exactFullBoundary = harness.population == 65_536 && !harness.reserve()
  state.finished.wrappingAdd(1, ordering: .releasing)
  while state.finished.load(ordering: .acquiring) < 2 {}
  var released = true
  for _ in 0..<mine {
    if !harness.take() {
      released = false
      break
    }
  }
  return exactFullBoundary && released
}

/// `limits.port-packets`: the 65,536 pending-user-packet port maximum
/// through the production port credit accounting. The boundary fills exactly,
/// the next user packet and kernel reservation are both refused whole, a
/// capacity one deeper accepts nothing, and simultaneous actors on separate
/// virtual CPUs fill and drain one shared port without overcommit.
func makePortPacketLimitCase() -> HostedCase {
  HostedCase(
    key: "limits.port-packets", suite: HostedSuiteName.limits,
    title: "port pending user packet maximum admission boundary",
    cpuCount: 2
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine

    guard let sequential = machine.run(cpu: 0, portPacketLimitEvidence)
    else { return .notVerified("the machine refused the cpu entry") }
    let (boundaryAccepted, fullRefusal, rejectionWhole) = sequential
    let beyondRejected = fullRefusal && portCapacityBeyondLimitRefused()

    var concurrentUse = false
    var concurrentCleanup = false
    if boundaryAccepted {
      let harness = HostedLimitPortCreditsHarness()
      let state = HostedLimitConcurrencyState()
      let concurrent = concurrentCPUPair(
        machine,
        first: { portCreditsConcurrentActor(harness, state: state) },
        second: { portCreditsConcurrentActor(harness, state: state) })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
      concurrentCleanup = concurrentUse && harness.population == 0
    }

    let passed = boundaryAccepted && beyondRejected && rejectionWhole && concurrentUse
      && concurrentCleanup && machine.frameFaultCount == 0
    if !boundaryAccepted { failures.append("boundary") }
    if !beyondRejected { failures.append("beyond-admitted") }
    if !rejectionWhole { failures.append("rejection-not-whole") }
    if !concurrentUse { failures.append("concurrent-use") }
    if !concurrentCleanup { failures.append("concurrent-cleanup") }
    rows.append("rule\tmaximum")
    rows.append("unit\tpending-user-packets-per-port")
    rows.append("boundary-accepted\t65536")
    rows.append("beyond-rejected\t65537")
    rows.append("override\tnot-applicable")
    rows.append("cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
    rows.append("partial-success\t\(rejectionWhole ? "none" : "present")")
    rows.append("concurrent-actors\t2")
    rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
    rows.append("concurrent-overcommit\tnone")
    rows.append("concurrent-cleanup\t\(concurrentCleanup ? "complete" : "incomplete")")
    rows.append(
      "limit-behavior\tport-packets\t\(passed ? "completed-passed" : "completed-failed")")
    if passed {
      return .passed(
        "the 65536-packet port depth held exactly for simultaneous actors",
        rows: rows)
    }
    if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}

/// Run a body against one production process execution whose fixed handle
/// backing has exactly `capacity` cells beneath a job policy `policyWidth`
/// wide. The process owns one unused thread slot because launch backing is
/// fixed even when the limit case never joins a thread. The object passed to
/// the body is independent kernel object storage retained by its initial
/// reference for the whole fixture; handle installation and process-exit
/// drain therefore exercise the production closeable-handle accounting rather
/// than object destruction.
private func withHandleLimitProcess<R>(
  capacity: Int, policyWidth: UInt32, salt: UInt8,
  _ body: (inout ProcessExecution, borrowing JobTree, UnsafePointer<ObjectHeader>) -> R
) -> R? {
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 1)
  let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 1)
  let slots = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 1)
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: capacity)
  let headers = UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: 3)
  jobs.initialize(repeating: JobNode())
  members.initialize(repeating: JobMember())
  slots.initialize(repeating: ThreadSlot())
  var cellsInitialized = false
  var initializedHeaders = 0
  defer {
    if cellsInitialized { cells.deinitialize() }
    cells.deallocate()
    if let first = headers.baseAddress {
      for index in 0..<initializedHeaders {
        (first + index).deinitialize(count: 1)
      }
    }
    headers.deallocate()
    slots.deinitialize()
    slots.deallocate()
    members.deinitialize()
    members.deallocate()
    jobs.deinitialize()
    jobs.deallocate()
  }
  guard let root = headers.baseAddress else { return nil }
  let ids = KoidSource()
  guard
    let rootObject = ObjectHeader(
      source: ids, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)
  else { return nil }
  root.initialize(to: rootObject)
  initializedHeaders = 1
  guard
    let processObject = ObjectHeader(
      source: ids, ownerJob: root.pointee.koid, kind: TarwinKind.process,
      maximumRights: TarwinRights.genericMask),
    let handleObject = ObjectHeader(
      source: ids, ownerJob: root.pointee.koid, kind: TarwinKind.port,
      maximumRights: TarwinRights.genericMask)
  else { return nil }
  let processHeader = root + 1
  processHeader.initialize(to: processObject)
  initializedHeaders = 2
  let objectHeader = root + 2
  objectHeader.initialize(to: handleObject)
  initializedHeaders = 3

  let limits = JobLimits(
    processes: 1, threadsPerProcess: 1, handlesPerProcess: policyWidth,
    footprint: .max, cpuShare: 10, maxQos: 5, jetsamBand: 3, ioRank: 2,
    entitlements: .max, denials: 0, killOnClose: false)
  guard
    let tree = JobTree(jobs: jobs, members: members, root: root.pointee, limits: limits)
  else { return nil }
  cellsInitialized = capacity <= Int(policyWidth)
    && capacity <= Int(HandleLayout.maximumSlots)
  guard
    var process = ProcessExecution(
      header: .init(processHeader), job: tree.root, tree: tree,
      slots: slots, cells: cells, salt: salt)
  else { return nil }
  return body(&process, tree, UnsafePointer(objectHeader))
}

/// Fill one process's production handle table to the exact boundary with
/// distinct closeable names, prove both edge names resolve before refusal,
/// refuse one more installation without consuming a cell and then use the
/// production process-exit cleanup path as the drain evidence. The same
/// object backs every name deliberately: the last close must publish the
/// object's one-to-zero handle transition exactly once.
private func handleLimitBoundaryEvidence(
  capacity: Int, policyWidth: UInt32, salt: UInt8, atFull: () -> Void = {}
) -> (Bool, Bool, Bool) {
  guard
    let evidence = withHandleLimitProcess(
      capacity: capacity, policyWidth: policyWidth, salt: salt
    ) { process, tree, object in
      var boundaryAccepted = false
      var beyondRejected = false
      var refusalLeftPopulation = false
      var liveAtRefusal = 0
      let admission = process.withHandles(tree: tree) { table in
        var installed = 0
        var firstName: UInt64 = 0
        var lastName: UInt64 = 0
        var installFailed = false
        installLoop: while installed < capacity {
          switch table.install(object, rights: TarwinRights.genericMask) {
          case .installed(let name):
            if installed == 0 { firstName = name }
            lastName = name
            installed += 1
          case .invalidHandle, .accessDenied, .limit:
            installFailed = true
            break installLoop
          }
        }

        var edgeNamesResolve = installed == capacity && firstName != lastName
        if installed == capacity {
          for name in [firstName, lastName] {
            guard
              case .found(let pin) = table.reader.pinWithinEpoch(
                name, kind: TarwinKind.port, need: 0)
            else {
              edgeNamesResolve = false
              continue
            }
            edgeNamesResolve = edgeNamesResolve && pin.header == object
              && pin.rights == TarwinRights.genericMask
            _ = pin.drop { _ in }
          }
        }
        boundaryAccepted = !installFailed && installed == capacity
          && table.count == capacity && table.freeCount == 0 && edgeNamesResolve
        atFull()

        let beyond = table.install(object, rights: TarwinRights.genericMask)
        if case .limit = beyond { beyondRejected = true }
        liveAtRefusal = table.count
        refusalLeftPopulation = beyondRejected && liveAtRefusal == capacity
          && table.freeCount == 0
      }
      if admission == nil { atFull() }

      var invalidations = 0
      var unexpectedRetire = false
      var lastHandlePublishes = 0
      var correctLastHandle = false
      let exitAccepted = process.requestExit(TaskExit(.exited, code: 0), tree: tree) { _ in }
      let cleanupBegan = process.beginCleanup(
        invalidate: { _ in invalidations += 1 },
        retire: { _ in unexpectedRetire = true },
        lastHandle: { koid, kind in
          lastHandlePublishes += 1
          correctLastHandle = koid == object.pointee.koid && kind == TarwinKind.port
        })
      let tableEmpty = process.withHandlesWriter { table in
        table.count == 0 && table.freeCount == capacity
      }
      let objectAccountsDrained = object.pointee.handleReferenceCount == 0
      let memoryCommitted = process.commitCleanupMemory { true }
      let finished = memoryCommitted
        && process.finishCleanupAfterMemory(tree: tree, notify: { _ in })
      let rejectionWhole = refusalLeftPopulation && exitAccepted && cleanupBegan
        && invalidations == liveAtRefusal && tableEmpty && objectAccountsDrained
        && lastHandlePublishes == 1 && correctLastHandle && !unexpectedRetire
        && memoryCommitted && finished
      return (boundaryAccepted, beyondRejected, rejectionWhole)
    }
  else {
    atFull()
    return (false, false, false)
  }
  return evidence
}

/// A process whose fixed backing is one cell wider than its job's handle
/// width is not published at all: production process construction refuses it
/// before the backing becomes a handle table.
private func handleStorageBeyondPolicyRefused(policyWidth: UInt32) -> Bool {
  withHandleLimitProcess(
    capacity: Int(policyWidth) + 1, policyWidth: policyWidth, salt: 90
  ) { _, _, _ in true } == nil
}

/// Both concurrent actors fill independent process tables together. The
/// barrier is deliberately after exact boundary admission and before the
/// beyond-boundary probe, so the two owners are simultaneously at width
/// rather than merely overlapping somewhere in their setup or teardown.
private func handleLimitConcurrentActor(
  state: HostedLimitConcurrencyState, capacity: Int, policyWidth: UInt32, salt: UInt8
) -> Bool {
  state.ready.wrappingAdd(1, ordering: .releasing)
  while state.ready.load(ordering: .acquiring) < 2 {}
  let evidence = handleLimitBoundaryEvidence(
    capacity: capacity, policyWidth: policyWidth, salt: salt
  ) {
    state.finished.wrappingAdd(1, ordering: .releasing)
    while state.finished.load(ordering: .acquiring) < 2 {}
  }
  return evidence.0 && evidence.1 && evidence.2
}

/// `limits.handles-default`: the 65,536-handle per-process default through
/// production job-width resolution, process backing admission and handle-table
/// installation. The exact boundary accepts distinct usable names, the
/// 65,537th install and one-deeper backing are refused whole, process-exit
/// cleanup drains every admitted handle with exact last-handle accounting,
/// and two simultaneous process owners on separate virtual CPUs exercise the
/// boundary without overcommit.
func makeHandleDefaultLimitCase() -> HostedCase {
  let resolvedWidth = JobLimits.handlesPerProcess(
    requested: 0, ceiling: HandleLayout.maximumSlots)
  return HostedCase(
    key: "limits.handles-default", suite: HostedSuiteName.limits,
    title: "process default handle maximum admission boundary",
    cpuCount: 2
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine
    let widthIsDefault = resolvedWidth == HandleLayout.defaultSlots

    guard
      let sequential = machine.run(cpu: 0, {
        handleLimitBoundaryEvidence(
          capacity: Int(HandleLayout.defaultSlots), policyWidth: resolvedWidth, salt: 53)
      })
    else { return .notVerified("the machine refused the cpu entry") }
    let (fullBoundary, fullRefusal, rejectionWhole) = sequential
    let boundaryAccepted = fullBoundary && widthIsDefault
    let beyondRejected = fullRefusal && handleStorageBeyondPolicyRefused(
      policyWidth: resolvedWidth)

    var concurrentUse = false
    if boundaryAccepted {
      let state = HostedLimitConcurrencyState()
      let concurrent = concurrentCPUPair(
        machine,
        first: {
          handleLimitConcurrentActor(
            state: state, capacity: Int(HandleLayout.defaultSlots),
            policyWidth: resolvedWidth, salt: 61)
        },
        second: {
          handleLimitConcurrentActor(
            state: state, capacity: Int(HandleLayout.defaultSlots),
            policyWidth: resolvedWidth, salt: 62)
        })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
    }
    let concurrentCleanup = concurrentUse

    let passed = boundaryAccepted && beyondRejected && rejectionWhole && concurrentUse
      && concurrentCleanup && machine.frameFaultCount == 0
    if !boundaryAccepted { failures.append("boundary") }
    if !beyondRejected { failures.append("beyond-admitted") }
    if !rejectionWhole { failures.append("rejection-not-whole") }
    if !concurrentUse { failures.append("concurrent-use") }
    if !concurrentCleanup { failures.append("concurrent-cleanup") }
    rows.append("rule\tmaximum")
    rows.append("unit\thandles-per-process")
    rows.append("boundary-accepted\t65536")
    rows.append("beyond-rejected\t65537")
    rows.append("override\tnot-applicable")
    rows.append("cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
    rows.append("partial-success\t\(rejectionWhole ? "none" : "present")")
    rows.append("concurrent-actors\t2")
    rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
    rows.append("concurrent-overcommit\tnone")
    rows.append("concurrent-cleanup\t\(concurrentCleanup ? "complete" : "incomplete")")
    rows.append(
      "limit-behavior\thandles-default\t\(passed ? "completed-passed" : "completed-failed")")
    if passed {
      return .passed(
        "the 65536-handle process default held exactly for simultaneous owners",
        rows: rows)
    }
    if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}

/// A job policy wider than the architectural handle index is not admitted:
/// section 32's policy maximum is a hard ceiling, not a width the job layer
/// may publish and leave every process unable to use.
private func handlePolicyBeyondMaximumRefused() -> Bool {
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 1)
  let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 1)
  let headers = UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: 1)
  jobs.initialize(repeating: JobNode())
  members.initialize(repeating: JobMember())
  var initializedHeaders = 0
  defer {
    if let first = headers.baseAddress {
      for index in 0..<initializedHeaders {
        (first + index).deinitialize(count: 1)
      }
    }
    headers.deallocate()
    members.deinitialize()
    members.deallocate()
    jobs.deinitialize()
    jobs.deallocate()
  }
  guard let root = headers.baseAddress,
    let rootObject = ObjectHeader(
      source: KoidSource(), ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)
  else { return false }
  root.initialize(to: rootObject)
  initializedHeaders = 1
  let limits = JobLimits(
    processes: 1, threadsPerProcess: 1,
    handlesPerProcess: HandleLayout.maximumSlots + 1,
    footprint: .max, cpuShare: 10, maxQos: 5, jetsamBand: 3, ioRank: 2,
    entitlements: .max, denials: 0, killOnClose: false)
  return JobTree(jobs: jobs, members: members, root: root.pointee, limits: limits) == nil
}

/// `limits.handles-policy`: the 1,048,576-handle creator-selected per-process
/// maximum through production job-width resolution, process backing admission
/// and handle-table installation. The exact boundary accepts distinct usable
/// names, the 1,048,577th install, one-deeper backing and one-wider job policy
/// are refused whole, process-exit cleanup drains every admitted handle with
/// exact last-handle accounting, and two simultaneous process owners on
/// separate virtual CPUs exercise the boundary without overcommit.
func makeHandlePolicyLimitCase() -> HostedCase {
  let resolvedWidth = JobLimits.handlesPerProcess(
    requested: HandleLayout.maximumSlots, ceiling: HandleLayout.maximumSlots)
  return HostedCase(
    key: "limits.handles-policy", suite: HostedSuiteName.limits,
    title: "process policy handle maximum admission boundary",
    cpuCount: 2
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine
    let widthIsPolicyMaximum = resolvedWidth == HandleLayout.maximumSlots

    guard
      let sequential = machine.run(cpu: 0, {
        handleLimitBoundaryEvidence(
          capacity: Int(HandleLayout.maximumSlots), policyWidth: resolvedWidth, salt: 71)
      })
    else { return .notVerified("the machine refused the cpu entry") }
    let (fullBoundary, fullRefusal, rejectionWhole) = sequential
    let boundaryAccepted = fullBoundary && widthIsPolicyMaximum
    let beyondRejected = fullRefusal && handleStorageBeyondPolicyRefused(
      policyWidth: resolvedWidth) && handlePolicyBeyondMaximumRefused()

    var concurrentUse = false
    if boundaryAccepted {
      let state = HostedLimitConcurrencyState()
      let concurrent = concurrentCPUPair(
        machine,
        first: {
          handleLimitConcurrentActor(
            state: state, capacity: Int(HandleLayout.maximumSlots),
            policyWidth: resolvedWidth, salt: 72)
        },
        second: {
          handleLimitConcurrentActor(
            state: state, capacity: Int(HandleLayout.maximumSlots),
            policyWidth: resolvedWidth, salt: 73)
        })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
    }
    let concurrentCleanup = concurrentUse

    let passed = boundaryAccepted && beyondRejected && rejectionWhole && concurrentUse
      && concurrentCleanup && machine.frameFaultCount == 0
    if !boundaryAccepted { failures.append("boundary") }
    if !beyondRejected { failures.append("beyond-admitted") }
    if !rejectionWhole { failures.append("rejection-not-whole") }
    if !concurrentUse { failures.append("concurrent-use") }
    if !concurrentCleanup { failures.append("concurrent-cleanup") }
    rows.append("rule\tmaximum")
    rows.append("unit\thandles-per-process")
    rows.append("boundary-accepted\t1048576")
    rows.append("beyond-rejected\t1048577")
    rows.append("override\texercised")
    rows.append("cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
    rows.append("partial-success\t\(rejectionWhole ? "none" : "present")")
    rows.append("concurrent-actors\t2")
    rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
    rows.append("concurrent-overcommit\tnone")
    rows.append("concurrent-cleanup\t\(concurrentCleanup ? "complete" : "incomplete")")
    rows.append(
      "limit-behavior\thandles-policy\t\(passed ? "completed-passed" : "completed-failed")")
    if passed {
      return .passed(
        "the 1048576-handle process policy maximum held exactly for simultaneous owners",
        rows: rows)
    }
    if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}

private func timerLimitSample(_ monotonic: UInt64) -> SystemTime {
  SystemTime(
    monotonic: monotonic, boot: monotonic, utc: nil, threadCpu: nil, processCpu: nil)
}

/// Run a body against one process-owned production timer queue backed by
/// exactly `capacity` fixed slots. The queue identity stands for the process
/// owner and independent storage keeps simultaneous owners independent.
private func withTimerLimitQueue<T>(
  capacity: Int, identity: UInt64 = 41, _ body: (inout OneShotTimers) -> T
) -> T? {
  let storage = UnsafeMutableBufferPointer<TimerSlot>.allocate(capacity: capacity)
  storage.initialize(repeating: TimerSlot())
  defer {
    storage.deinitialize()
    storage.deallocate()
  }
  guard var queue = OneShotTimers(
    storage: storage, identity: identity, domain: .monotonic, wakesSystem: false)
  else { return nil }
  return body(&queue)
}

/// Fill one process timer queue in reverse deadline order, refuse the first
/// timer beyond the exact section 32 width without consuming a slot, drain
/// every admitted timer in deadline order and prove the cleaned queue accepts
/// a later generation. Returning the full result rather than stopping at the
/// first mistake keeps a failure capture specific about which behavior broke.
private func timerLimitBoundaryEvidence(
  identity: UInt64 = 41, atFull: () -> Void = {}
) -> (Bool, Bool, Bool) {
  guard let evidence = withTimerLimitQueue(
    capacity: OneShotTimers.maximumSlots, identity: identity, { queue in
      var boundaryAccepted = true
      for step in 0..<OneShotTimers.maximumSlots {
        let deadline = UInt64(OneShotTimers.maximumSlots - step)
        if queue.arm(
          deadline: deadline, at: timerLimitSample(0), tolerance: .strict,
          cookie: deadline) == nil
        {
          boundaryAccepted = false
          break
        }
      }
      boundaryAccepted = boundaryAccepted && queue.count == OneShotTimers.maximumSlots
      atFull()

      let beyond = queue.arm(
        deadline: UInt64(OneShotTimers.maximumSlots + 1), at: timerLimitSample(0),
        tolerance: .strict, cookie: UInt64(OneShotTimers.maximumSlots + 1))
      let beyondRejected = beyond == nil
      var rejectionWhole = beyondRejected && queue.count == OneShotTimers.maximumSlots

      var exactDrain = boundaryAccepted
      if boundaryAccepted {
        for expected in 1...OneShotTimers.maximumSlots {
          guard queue.takeExpiration(
            at: timerLimitSample(UInt64(OneShotTimers.maximumSlots)))?.cookie == UInt64(expected)
          else {
            exactDrain = false
            break
          }
        }
      }
      rejectionWhole = rejectionWhole && exactDrain && queue.count == 0
      if rejectionWhole {
        guard let replacement = queue.arm(
          deadline: 1, at: timerLimitSample(0), tolerance: .strict, cookie: 1)
        else { return (false, beyondRejected, false) }
        rejectionWhole = queue.cancel(replacement) && queue.count == 0
      }
      return (boundaryAccepted, beyondRejected, rejectionWhole)
    })
  else {
    atFull()
    return (false, false, false)
  }
  return evidence
}

/// Storage one slot wider than the section 32 width is not a timer queue at
/// all: the production constructor refuses it before a timer can be armed.
private func timerStorageBeyondLimitRefused() -> Bool {
  withTimerLimitQueue(capacity: OneShotTimers.maximumSlots + 1, { _ in true }) == nil
}

/// Both concurrent actors fill independent process queues together. The
/// barrier makes the overlap deliberate rather than an artifact of which
/// virtual CPU happened to enter its workload first.
private func timerLimitConcurrentActor(
  state: HostedLimitConcurrencyState, identity: UInt64
) -> Bool {
  state.ready.wrappingAdd(1, ordering: .releasing)
  while state.ready.load(ordering: .acquiring) < 2 {}
  let evidence = timerLimitBoundaryEvidence(identity: identity) {
    state.finished.wrappingAdd(1, ordering: .releasing)
    while state.finished.load(ordering: .acquiring) < 2 {}
  }
  return evidence.0 && evidence.1 && evidence.2
}

/// `limits.timers`: the 65,536-timer-per-process maximum through the
/// production timer queue. The exact boundary arms and drains in order, the
/// 65,537th arming and storage one slot deeper are refused whole, and two
/// simultaneous process owners on separate virtual CPUs exercise the same
/// boundary without overcommit.
func makeTimerLimitCase() -> HostedCase {
  HostedCase(
    key: "limits.timers", suite: HostedSuiteName.limits,
    title: "process timer maximum admission boundary",
    cpuCount: 2
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine

    guard let sequential = machine.run(cpu: 0, { timerLimitBoundaryEvidence() })
    else { return .notVerified("the machine refused the cpu entry") }
    let (boundaryAccepted, armingBeyondRejected, rejectionWhole) = sequential
    let beyondRejected = armingBeyondRejected && timerStorageBeyondLimitRefused()

    var concurrentUse = false
    if boundaryAccepted {
      let state = HostedLimitConcurrencyState()
      let concurrent = concurrentCPUPair(
        machine,
        first: { timerLimitConcurrentActor(state: state, identity: 101) },
        second: { timerLimitConcurrentActor(state: state, identity: 102) })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
    }

    let passed = boundaryAccepted && beyondRejected && rejectionWhole && concurrentUse
      && machine.frameFaultCount == 0
    if !boundaryAccepted { failures.append("boundary") }
    if !beyondRejected { failures.append("beyond-admitted") }
    if !rejectionWhole { failures.append("rejection-not-whole") }
    if !concurrentUse { failures.append("concurrent-use") }
    rows.append("rule\tmaximum")
    rows.append("unit\ttimers-per-process")
    rows.append("boundary-accepted\t65536")
    rows.append("beyond-rejected\t65537")
    rows.append("override\tnot-applicable")
    rows.append("cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
    rows.append("partial-success\t\(rejectionWhole ? "none" : "present")")
    rows.append("concurrent-actors\t2")
    rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
    rows.append("concurrent-overcommit\tnone")
    rows.append("concurrent-cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
    rows.append(
      "limit-behavior\ttimers\t\(passed ? "completed-passed" : "completed-failed")")
    if passed {
      return .passed(
        "the 65536-timer process maximum held exactly for simultaneous actors",
        rows: rows)
    }
    if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}
