import TarwinArchHostedMachine
import TarwinIPC
import TarwinIPCChannels
import TarwinObject

// The Objects and IPC suite's channel-message case (Tarwin.md section 34.1,
// first row; section 16.1). It drives TarwinIPCChannels' production pair and
// queue over hosted memory: FIFO and byte backpressure, exact handle motion,
// admission validation, peer-close draining, signals and the large-message
// copy-on-write boundary.

/// A memory-manager-shaped snapshot owner. The hosted model copies at capture
/// time; the behavior under test is the ownership contract — snapshot bytes,
/// no copy-buffer occupancy, exactly-one release — not the host copy itself.
private struct HostedSnapshotTransfers: ChannelPageTransfers {
  var pageSize: UInt64 = 4096
  var next: UInt64 = 1
  var snapshots: [UInt64: [UInt8]] = [:]
  var captures: [(address: UInt64, byteCount: Int)] = []
  var released: [UInt64] = []
  var releaseFailed = false

  mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    captures.append((address, byteCount))
    guard byteCount >= 0, let base = UnsafeRawPointer(bitPattern: UInt(address)) else {
      return .invalidUser
    }
    let token = next
    next += 1
    snapshots[token] = Array(UnsafeRawBufferPointer(start: base, count: byteCount))
    return .captured(token)
  }

  mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard byteCount >= 0, output.count >= byteCount,
      let snapshot = snapshots[token], snapshot.count >= byteCount
    else { return false }
    for index in 0..<byteCount { output[index] = snapshot[index] }
    return true
  }

  mutating func releaseCopyOnWrite(_ token: UInt64) {
    if snapshots.removeValue(forKey: token) == nil {
      releaseFailed = true
    } else {
      released.append(token)
    }
  }
}

private struct HostedChannelRead {
  var status: ChannelStatus
  var accepted: Bool
  var bytes: [UInt8]
  var names: [UInt64]
  var size: ChannelSize
}

/// One production channel pair plus the two process handle tables and the
/// fixed queue storage it serializes. Storage shapes are those the kernel
/// owner supplies; nothing in the pair allocates while messages move.
private final class HostedChannelPairHarness {
  let lengthsA: UnsafeMutableBufferPointer<ChannelSize>
  let lengthsB: UnsafeMutableBufferPointer<ChannelSize>
  let payloadA: UnsafeMutableRawBufferPointer
  let payloadB: UnsafeMutableRawBufferPointer
  let grantsA: UnsafeMutableBufferPointer<ObjectGrant>
  let grantsB: UnsafeMutableBufferPointer<ObjectGrant>
  let transferSlotsA: UnsafeMutableBufferPointer<UInt64>?
  let transferSlotsB: UnsafeMutableBufferPointer<UInt64>?
  let cellsA = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 16)
  let cellsB = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 16)
  let endA = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  let endB = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  var tableA: HandleTable
  var tableB: HandleTable
  var transfers = HostedSnapshotTransfers()
  var pair: ChannelPair
  var objects: [UnsafeMutablePointer<ObjectHeader>] = []

  init(messageCapacity: Int, byteCapacity: Int, copyOnWrite: Bool = false) {
    lengthsA = .allocate(capacity: messageCapacity)
    lengthsB = .allocate(capacity: messageCapacity)
    payloadA = .allocate(byteCount: byteCapacity, alignment: 8)
    payloadB = .allocate(byteCount: byteCapacity, alignment: 8)
    grantsA = .allocate(capacity: messageCapacity * 64)
    grantsB = .allocate(capacity: messageCapacity * 64)
    lengthsA.initialize(repeating: ChannelSize())
    lengthsB.initialize(repeating: ChannelSize())
    if copyOnWrite {
      transferSlotsA = .allocate(capacity: messageCapacity)
      transferSlotsB = .allocate(capacity: messageCapacity)
      transferSlotsA?.initialize(repeating: 0)
      transferSlotsB?.initialize(repeating: 0)
    } else {
      transferSlotsA = nil
      transferSlotsB = nil
    }
    tableA = HandleTable(storage: cellsA, salt: 21)!
    tableB = HandleTable(storage: cellsB, salt: 22)!
    endA.initialize(
      to: ObjectHeader(
        source: KoidSource(), ownerJob: 1, kind: TarwinKind.channel,
        maximumRights: TarwinRights.genericMask)!)
    endB.initialize(
      to: ObjectHeader(
        source: KoidSource(), ownerJob: 1, kind: TarwinKind.channel,
        maximumRights: TarwinRights.genericMask)!)
    let toA = ChannelQueue(
      lengths: lengthsA, bytes: payloadA, grants: grantsA, transfers: transferSlotsA)!
    let toB = ChannelQueue(
      lengths: lengthsB, bytes: payloadB, grants: grantsB, transfers: transferSlotsB)!
    pair = ChannelPair(a: endA, b: endB, toA: toA, toB: toB)!
  }

  deinit {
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
    transferSlotsA?.deinitialize()
    transferSlotsA?.deallocate()
    transferSlotsB?.deinitialize()
    transferSlotsB?.deallocate()
    grantsA.deallocate()
    grantsB.deallocate()
    lengthsA.deinitialize()
    lengthsA.deallocate()
    lengthsB.deinitialize()
    lengthsB.deallocate()
    payloadA.deallocate()
    payloadB.deallocate()
  }

  func signals(of end: ChannelEnd) -> UInt32 {
    (end == .a ? endA : endB).pointee.signals
      & (TarwinSignal.readable | TarwinSignal.writable | TarwinSignal.peerClosed)
  }

  func makeObject(kind: UInt32 = TarwinKind.port, rights: UInt64 = TarwinRights.genericMask)
    -> UnsafeMutablePointer<ObjectHeader>?
  {
    guard let value = ObjectHeader(
      source: KoidSource(), ownerJob: 1, kind: kind, maximumRights: rights)
    else { return nil }
    let object = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    object.initialize(to: value)
    objects.append(object)
    return object
  }

  func lookupA(_ name: UInt64, kind: UInt32 = TarwinKind.port, need: UInt64) -> Bool {
    if case .found(let pin) = tableA.reader.pinWithinEpoch(name, kind: kind, need: need) {
      pin.drop { _ in }
      return true
    }
    return false
  }

  func lookupB(_ name: UInt64, kind: UInt32 = TarwinKind.port, need: UInt64) -> Bool {
    if case .found(let pin) = tableB.reader.pinWithinEpoch(name, kind: kind, need: need) {
      pin.drop { _ in }
      return true
    }
    return false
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

  func sendCopyOnWrite(
    from end: ChannelEnd, address: UInt64, byteCount: Int, names: [UInt64] = [],
    invalidate: (UInt64) -> Void = { _ in }
  ) -> ChannelStatus {
    names.withUnsafeBufferPointer { nameBuffer in
      switch end {
      case .a:
        return pair.sendCopyOnWrite(
          from: end, address: address, byteCount: byteCount, names: nameBuffer,
          transfers: &transfers, table: &tableA, invalidate: invalidate,
          retire: { _ in }, notify: { _ in })
      case .b:
        return pair.sendCopyOnWrite(
          from: end, address: address, byteCount: byteCount, names: nameBuffer,
          transfers: &transfers, table: &tableB, invalidate: invalidate,
          retire: { _ in }, notify: { _ in })
      }
    }
  }

  func receive(at end: ChannelEnd, byteCapacity: Int, handleCapacity: Int) -> HostedChannelRead {
    var output = [UInt8](repeating: 0xcc, count: byteCapacity)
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
    return HostedChannelRead(
      status: status, accepted: status == .ok, bytes: Array(output.prefix(size.bytes)),
      names: Array(moved.prefix(size.handles)), size: size)
  }

  func receiveIfValid(
    at end: ChannelEnd, byteCapacity: Int, handleCapacity: Int,
    validate: (UnsafeRawBufferPointer) -> Bool
  ) -> HostedChannelRead {
    var output = [UInt8](repeating: 0xcc, count: byteCapacity)
    var moved = [UInt64](repeating: 0, count: handleCapacity)
    var size = ChannelSize()
    var accepted = false
    let status = output.withUnsafeMutableBytes { byteBuffer in
      moved.withUnsafeMutableBufferPointer { nameBuffer in
        let result: (ChannelStatus, Bool)
        switch end {
        case .a:
          result = pair.receiveIfValid(
            at: end, into: byteBuffer, names: nameBuffer, table: &tableA, size: &size,
            transfers: &transfers, validate: validate, notify: { _ in })
        case .b:
          result = pair.receiveIfValid(
            at: end, into: byteBuffer, names: nameBuffer, table: &tableB, size: &size,
            transfers: &transfers, validate: validate, notify: { _ in })
        }
        accepted = result.1
        return result.0
      }
    }
    return HostedChannelRead(
      status: status, accepted: accepted, bytes: Array(output.prefix(size.bytes)),
      names: Array(moved.prefix(size.handles)), size: size)
  }

  func peekPrefix(at end: ChannelEnd, capacity: Int) -> [UInt8]? {
    var output = [UInt8](repeating: 0xcc, count: capacity)
    let count = output.withUnsafeMutableBytes {
      pair.peekPrefix(at: end, into: $0, transfers: &transfers)
    }
    guard let count else { return nil }
    return Array(output.prefix(count))
  }

  func close(_ end: ChannelEnd) {
    pair.close(end, transfers: &transfers, retire: { _ in }, notify: { _ in })
  }
}

/// The circular queue is a bounded FIFO in bytes as well as messages. A write
/// too large for the remaining byte quota waits without being partially
/// queued; once a head message leaves, later bytes — including bytes that
/// wrap the circular copy buffer — arrive in exactly send order.
private func channelFIFOByteQuotaAndSignalsHold() -> Bool {
  let harness = HostedChannelPairHarness(messageCapacity: 3, byteCapacity: 12)
  let first = [UInt8](repeating: 1, count: 5)
  let second = [UInt8](repeating: 2, count: 5)
  let third = [UInt8](repeating: 3, count: 4)
  let wrapping = [UInt8](repeating: 4, count: 2)
  guard harness.signals(of: .a) == TarwinSignal.writable,
    harness.signals(of: .b) == TarwinSignal.writable,
    harness.send(from: .a, first) == .ok,
    harness.send(from: .a, second) == .ok,
    harness.send(from: .a, third) == .shouldWait,
    harness.send(from: .a, wrapping) == .ok,
    harness.send(from: .a, [5]) == .shouldWait
  else { return false }

  guard harness.signals(of: .a) == 0,
    harness.signals(of: .b) == TarwinSignal.readable | TarwinSignal.writable
  else { return false }

  let readFirst = harness.receive(at: .b, byteCapacity: 5, handleCapacity: 0)
  guard readFirst.status == .ok, readFirst.bytes == first,
    harness.send(from: .a, third) == .ok
  else { return false }
  let readSecond = harness.receive(at: .b, byteCapacity: 5, handleCapacity: 0)
  let readWrapping = harness.receive(at: .b, byteCapacity: 2, handleCapacity: 0)
  let readThird = harness.receive(at: .b, byteCapacity: 4, handleCapacity: 0)
  guard readSecond.bytes == second, readWrapping.bytes == wrapping, readThird.bytes == third
  else { return false }
  let empty = harness.receive(at: .b, byteCapacity: 1, handleCapacity: 0)
  return empty.status == .shouldWait
    && harness.signals(of: .b) == TarwinSignal.writable
}

/// Handles move out of the sender exactly once and install in the receiver.
/// A repeated name or a name without Transfer rejects the whole batch before
/// any handle moves.
private func channelHandlesMoveExactlyOnceAndAtomicallyHold() -> Bool {
  let harness = HostedChannelPairHarness(messageCapacity: 4, byteCapacity: 64)
  guard let object = harness.makeObject() else { return false }
  guard case .installed(let name) = harness.tableA.install(
    object, rights: TarwinRights.genericMask)
  else { return false }
  var invalidated: [UInt64] = []
  guard harness.send(from: .a, [9], names: [name], invalidate: { invalidated.append($0) }) == .ok,
    invalidated == [name], !harness.lookupA(name, need: TarwinRights.read)
  else { return false }

  let read = harness.receive(at: .b, byteCapacity: 1, handleCapacity: 1)
  guard read.status == .ok, read.bytes == [9], read.names.count == 1,
    harness.lookupB(read.names[0], need: TarwinRights.transfer)
  else { return false }

  guard let repeatedObject = harness.makeObject() else { return false }
  guard case .installed(let repeated) = harness.tableA.install(
    repeatedObject, rights: TarwinRights.genericMask)
  else { return false }
  var repeatedInvalidations: [UInt64] = []
  guard harness.send(
    from: .a, [1], names: [repeated, repeated],
    invalidate: { repeatedInvalidations.append($0) }) == .invalidHandle,
    repeatedInvalidations.isEmpty,
    harness.lookupA(repeated, need: TarwinRights.transfer)
  else { return false }

  guard let noTransferObject = harness.makeObject() else { return false }
  let noTransfer = TarwinRights.genericMask & ~TarwinRights.transfer
  guard case .installed(let closed) = harness.tableA.install(noTransferObject, rights: noTransfer)
  else { return false }
  var deniedInvalidations: [UInt64] = []
  guard harness.send(
    from: .a, [2], names: [closed], invalidate: { deniedInvalidations.append($0) })
      == .accessDenied,
    deniedInvalidations.isEmpty, harness.lookupA(closed, need: TarwinRights.read)
  else { return false }
  return true
}

/// A short receive or a rejected service-admission predicate consumes nothing.
/// Closing the sending end still lets the peer drain already queued input;
/// after that input is gone reads and writes both fail PeerClosed and the
/// peer's signal word carries PEER_CLOSED.
private func channelValidationAndPeerCloseDrainHold() -> Bool {
  let harness = HostedChannelPairHarness(messageCapacity: 4, byteCapacity: 32)
  guard harness.send(from: .a, [8, 7, 6, 5]) == .ok else { return false }
  let small = harness.receive(at: .b, byteCapacity: 2, handleCapacity: 0)
  guard small.status == .bufferTooSmall(bytes: 4, handles: 0),
    harness.peekPrefix(at: .b, capacity: 2) == [8, 7]
  else { return false }

  let rejected = harness.receiveIfValid(at: .b, byteCapacity: 4, handleCapacity: 0) { _ in false }
  guard rejected.status == .ok, !rejected.accepted,
    harness.peekPrefix(at: .b, capacity: 4) == [8, 7, 6, 5]
  else { return false }
  let accepted = harness.receiveIfValid(at: .b, byteCapacity: 4, handleCapacity: 0) { _ in true }
  guard accepted.status == .ok, accepted.accepted, accepted.bytes == [8, 7, 6, 5]
  else { return false }

  guard harness.send(from: .a, [7]) == .ok else { return false }
  harness.close(.a)
  guard harness.send(from: .a, [1]) == .peerClosed,
    harness.send(from: .b, [2]) == .peerClosed,
    harness.signals(of: .b) == TarwinSignal.readable | TarwinSignal.peerClosed
  else { return false }
  let drained = harness.receive(at: .b, byteCapacity: 1, handleCapacity: 0)
  guard drained.status == .ok, drained.bytes == [7] else { return false }
  let closed = harness.receive(at: .b, byteCapacity: 1, handleCapacity: 0)
  return closed.status == .peerClosed
    && harness.signals(of: .b) == TarwinSignal.peerClosed
}

/// An eligible large message is captured once, read from the snapshot rather
/// than the mutated sender pages, left queued by peeking or admission refusal,
/// and released exactly once when consumed.
private func channelCopyOnWriteOwnershipHold() -> Bool {
  let harness = HostedChannelPairHarness(
    messageCapacity: 2, byteCapacity: 65_536, copyOnWrite: true)
  let byteCount = 16 * 1024
  let source = UnsafeMutableRawBufferPointer.allocate(byteCount: byteCount, alignment: 4096)
  defer { source.deallocate() }
  for index in 0..<byteCount {
    source[index] = UInt8(truncatingIfNeeded: index * 17 + 3)
  }
  let original = Array(UnsafeRawBufferPointer(source))
  guard let base = source.baseAddress, UInt(bitPattern: base) & 4095 == 0 else { return false }
  let address = UInt64(UInt(bitPattern: base))
  guard harness.sendCopyOnWrite(from: .a, address: address, byteCount: byteCount) == .ok,
    harness.transfers.captures.count == 1, harness.transfers.captures[0].byteCount == byteCount
  else { return false }
  source.initializeMemory(as: UInt8.self, repeating: 0xaa)

  guard harness.peekPrefix(at: .b, capacity: 32) == Array(original.prefix(32)),
    harness.transfers.released.isEmpty
  else { return false }
  let rejected = harness.receiveIfValid(
    at: .b, byteCapacity: byteCount, handleCapacity: 0) { _ in false }
  guard rejected.status == .ok, !rejected.accepted, harness.transfers.released.isEmpty
  else { return false }

  let read = harness.receiveIfValid(
    at: .b, byteCapacity: byteCount, handleCapacity: 0) { _ in true }
  guard read.status == .ok, read.accepted, read.bytes == original,
    harness.transfers.released == [1], harness.transfers.snapshots.isEmpty,
    !harness.transfers.releaseFailed
  else { return false }
  let empty = harness.receive(at: .b, byteCapacity: 1, handleCapacity: 0)
  return empty.status == .shouldWait
}

/// `objects.channel-message-semantics`: bounded FIFO transport, byte quota,
/// exact handle transfer, validation without consumption, peer-close drain
/// and copy-on-write ownership through the production channel pair.
func makeChannelMessageCase() -> HostedCase {
  HostedCase(
    key: "objects.channel-message-semantics", suite: HostedSuiteName.objectsIPC,
    title: "channel FIFO, handles, peer close and copy-on-write messages"
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      var rows: [String] = []
      var failures: [String] = []
      ipcEvidence(
        &rows, &failures, behavior: "fifo-byte-quota-wrap-and-signals",
        passed: channelFIFOByteQuotaAndSignalsHold(),
        detail: "ordering, quota, wrap or signal state wrong", family: "channel-message")
      ipcEvidence(
        &rows, &failures, behavior: "handles-move-exactly-once-atomically",
        passed: channelHandlesMoveExactlyOnceAndAtomicallyHold(),
        detail: "handle transfer moved partially or not exactly once", family: "channel-message")
      ipcEvidence(
        &rows, &failures, behavior: "validation-and-peer-close-drain",
        passed: channelValidationAndPeerCloseDrainHold(),
        detail: "admission consumed input or peer close did not drain", family: "channel-message")
      ipcEvidence(
        &rows, &failures, behavior: "copy-on-write-snapshot-exactly-once",
        passed: channelCopyOnWriteOwnershipHold(),
        detail: "snapshot bytes, queue ownership or release wrong", family: "channel-message")
      if failures.isEmpty {
        return .passed(
          "FIFO quota, exact handle motion, validation, peer-close drain and copy-on-write ownership held",
          rows: rows)
      }
      return .failed(failures.joined(separator: ","), rows: rows)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}
