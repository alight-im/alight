import FuzzCore
import TarwinIPC
import TarwinIPCChannels
import TarwinObject

/// A copy-on-write boundary modeled on the memory manager's contract: the
/// user range is one aligned 128 KiB buffer, anything outside it faults as
/// `invalidUser`, and injected failures exercise `transferFailed`. Snapshot
/// bytes are a pure function of address and offset, so a read-back can be
/// checked byte for byte without the provider dereferencing hostile
/// addresses.
private struct SnapshotTransfers: ChannelPageTransfers {
  let pageSize: UInt64 = 4096
  let userBase: UInt64
  let userBytes: UInt64
  var next: UInt64 = 1
  var live: [UInt64: (address: UInt64, byteCount: Int)] = [:]
  var failCapture = false
  var failRead = false
  var zeroToken = false

  static func byte(_ address: UInt64, _ index: Int) -> UInt8 {
    UInt8(truncatingIfNeeded: (address / 4096) &+ UInt64(index) &* 167 &+ 41)
  }

  mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    guard byteCount >= 0, address >= userBase,
      UInt64(byteCount) <= userBytes, address - userBase <= userBytes - UInt64(byteCount)
    else { return .invalidUser }
    if failCapture { return .internalFailure }
    if zeroToken { return .captured(0) }
    let token = next
    next += 1
    live[token] = (address, byteCount)
    return .captured(token)
  }

  mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard !failRead, let snapshot = live[token], byteCount <= snapshot.byteCount,
      output.count >= byteCount
    else { return false }
    for index in 0..<byteCount { output[index] = SnapshotTransfers.byte(snapshot.address, index) }
    return true
  }

  var strayReleases = 0

  mutating func releaseCopyOnWrite(_ token: UInt64) {
    if live.removeValue(forKey: token) == nil { strayReleases += 1 }
  }
}

private struct ChannelWireOperation {
  var op: UInt8 = 0
  var a: UInt8 = 0
  var b: UInt8 = 0
  var c: UInt8 = 0
  var value: UInt64 = 0
}

private struct ChannelWireScript {
  let messages: Int
  let quota: Int
  let transfers: Bool
  let receiverCells: Int
  let operations: [ChannelWireOperation]

  init(_ bytes: [UInt8]) {
    var input = FuzzBytes(bytes)
    let shape = input.u8()
    messages = [2, 4, 8, 16][Int(shape % 4)]
    quota = [256, 2048, 16384, 65536][Int((shape / 4) % 4)]
    transfers = shape & 16 != 0
    receiverCells = shape & 32 != 0 ? 3 : 16
    let count = min(40, Int(input.u8()))
    var operations: [ChannelWireOperation] = []
    operations.reserveCapacity(count)
    for _ in 0..<count {
      var operation = ChannelWireOperation()
      operation.op = input.u8()
      operation.a = input.u8()
      operation.b = input.u8()
      operation.c = input.u8()
      operation.value = input.u64()
      operations.append(operation)
    }
    self.operations = operations
  }
}

private func wireSeed(shape: UInt8, operations: [(UInt8, UInt8, UInt8, UInt8, UInt64)]) -> [UInt8] {
  var writer = FuzzWriter()
  writer.u8(shape)
  writer.u8(UInt8(operations.count))
  for operation in operations {
    writer.u8(operation.0)
    writer.u8(operation.1)
    writer.u8(operation.2)
    writer.u8(operation.3)
    writer.u64(operation.4)
  }
  return writer.bytes
}

/// One queued message in the oracle: its exact bytes or its copy-on-write
/// provenance, and how many handles travel with it.
private struct WireModelMessage {
  var copied: [UInt8] = []
  var cowAddress: UInt64 = 0
  var byteCount = 0
  var handles = 0
  var isCopyOnWrite = false

  func byte(at index: Int) -> UInt8 {
    isCopyOnWrite ? SnapshotTransfers.byte(cowAddress, index) : copied[index]
  }
}

/// Malformed-input harness for the channel message transport of Tarwin
/// section 16.1: one `ChannelQueue` driven with hostile writes, reads and
/// closures. Byte counts sit on both sides of the 64 KiB wire limit and of
/// the byte quota, handle batches are empty, oversized, duplicated, zero,
/// fabricated, stale, without Transfer and moved under every transport
/// outcome, copy-on-write captures are aligned, unaligned, out of range,
/// failing and read-back-failing, reads offer exact, short and oversized
/// byte and handle room, validators reject, and both halves close at
/// arbitrary points.
///
/// The oracle is the transport's documented contract, written independently
/// of the implementation: an oversized handle list is refused before
/// anything moves; a valid batch is all-or-nothing and, once proved, moves
/// even when the write itself fails, the moved handles then being destroyed;
/// a batch with an invalid, duplicated or Transfer-less name moves nothing;
/// a read that is short of byte or handle room, or whose validator rejects,
/// consumes nothing; a copy-on-write capture is released exactly once across
/// every outcome; and the byte quota counts logical payload bytes of both
/// copied and transferred messages.
public enum ChannelWireFuzz: FuzzTarget {
  public static let name = "channel-wire"
  public static let surface = "channel-message-transport"
  public static let maximumInputBytes = 2 + 40 * 12
  public static let failureVocabulary = [
    "status-differs", "oversized-batch-moved", "invalid-batch-moved",
    "valid-batch-not-moved", "receiver-count-differs",
    "count-differs", "used-bytes-differ", "readable-differs", "writable-differs",
    "read-status-differs", "read-bytes-differ", "read-size-differs",
    "read-guard-touched", "buffer-too-small-differs", "rejected-read-consumed",
    "small-read-consumed", "handle-limit-consumed", "empty-read-differs",
    "peek-differs", "discard-differs", "capture-leak", "capture-double-release",
    "unexpected-retire", "reference-count-leak", "cow-read-bytes-differ",
  ]

  public static func seeds() -> [[UInt8]] {
    // shape 20: 2 message slots, 256 quota bytes, transfers on, roomy
    // receiver. Shape 59: 16 slots, 65536 quota, transfers on, tight
    // receiver.
    return [
      [],
      wireSeed(shape: 20, operations: []),
      // A copied write of 5 bytes with one valid handle, then an exact read.
      wireSeed(shape: 20, operations: [
        (0, 1, 0, 0, (5 << 8) | 11),
        (2, 0, 1, 0, 0),
      ]),
      // A 16 KiB copy-on-write write then a read-back.
      wireSeed(shape: 59, operations: [
        (1, 0, 0, 0, 0),
        (2, 3, 2, 0, 0),
      ]),
      // An oversized handle batch, then a duplicated-name batch.
      wireSeed(shape: 20, operations: [
        (0, 5, 0, 0, 11),
        (0, 6, 0, 0, 11),
      ]),
      // Fill both slots; the third write must wait. Close the sender, drain
      // and read the empty queue, which must report peerClosed.
      wireSeed(shape: 20, operations: [
        (0, 0, 0, 0, (3 << 8) | 11),
        (0, 0, 0, 0, (3 << 8) | 11),
        (0, 0, 0, 0, (3 << 8) | 11),
        (5, 0, 0, 0, 0),
        (2, 0, 1, 0, 0),
        (2, 0, 1, 0, 0),
        (2, 0, 1, 0, 0),
      ]),
      // A rejecting validator consumes nothing; a later accepting read
      // takes the message.
      wireSeed(shape: 20, operations: [
        (0, 1, 0, 0, (5 << 8) | 11),
        (2, 0, 1, 1, 0),
        (2, 0, 1, 0, 0),
      ]),
      // Discard a copy-on-write message and close the receiver; a later
      // write must report peerClosed.
      wireSeed(shape: 59, operations: [
        (1, 0, 0, 0, 0),
        (4, 0, 0, 0, 0),
        (6, 0, 0, 0, 0),
        (0, 0, 0, 0, (3 << 8) | 11),
      ]),
      // Byte counts across the wire limit on a 64 KiB quota: 65536 fits,
      // 65537 is out of range.
      wireSeed(shape: 31, operations: [
        (0, 0, 0, 0, 8),
        (0, 0, 0, 0, 9),
      ]),
    ]
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    run(input, trace: nil)
  }

  /// Evaluate with a human-readable step log, for counterexample analysis.
  public static func evaluateTraced(_ input: [UInt8]) -> (FuzzEvaluation, [String]) {
    var lines: [String] = []
    let evaluation = run(input, trace: { lines.append($0) })
    return (evaluation, lines)
  }

  private static func run(_ input: [UInt8], trace: ((String) -> Void)?) -> FuzzEvaluation {
    // Lazy: interpolation costs nothing when no trace is recorded, which is
    // every fuzz-engine execution.
    func note(_ make: () -> String) {
      guard let trace else { return }
      trace(make())
    }
    let script = ChannelWireScript(input)
    var evaluation = FuzzEvaluation(outcome: "done")

    let lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: script.messages)
    lengths.initialize(repeating: ChannelSize())
    let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: script.quota, alignment: 8)
    payload.initializeMemory(as: UInt8.self, repeating: 0)
    let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: script.messages * 64)
    let transferSlots: UnsafeMutableBufferPointer<UInt64>? =
      script.transfers
      ? UnsafeMutableBufferPointer<UInt64>.allocate(capacity: script.messages) : nil
    transferSlots?.initialize(repeating: 0)
    let sendCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 16)
    let receiveCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: script.receiverCells)
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(source: KoidSource(), ownerJob: 1, kind: TarwinKind.port, maximumRights: 0xffff)!)

    let userBytes = 128 * 1024
    let user = UnsafeMutableRawBufferPointer.allocate(byteCount: userBytes, alignment: 4096)
    let userBase = UInt64(UInt(bitPattern: user.baseAddress!))

    var retireCount = 0
    var table = HandleTable(storage: sendCells, salt: 9)!
    var receiver = HandleTable(storage: receiveCells, salt: 10)!
    var provider = SnapshotTransfers(userBase: userBase, userBytes: UInt64(userBytes))
    var queue = ChannelQueue(
      lengths: lengths, bytes: payload, grants: grants, transfers: transferSlots)!

    // Oracle state.
    var model: [WireModelMessage] = []
    var modelBytes = 0
    var senderClosed = false
    var receiverClosed = false
    var receiverNames = 0
    var closeReceiverDone = false

    func checkInvariants() {
      evaluation.require(queue.count == model.count, "count-differs")
      evaluation.require(queue.usedBytes == modelBytes, "used-bytes-differ")
      evaluation.require(
        queue.readable == (!model.isEmpty && !receiverClosed), "readable-differs")
      evaluation.require(
        queue.writable
          == (!senderClosed && !receiverClosed && model.count < script.messages
            && modelBytes < script.quota),
        "writable-differs")
    }

    func installSender(withTransfer: Bool) -> UInt64? {
      let rights: UInt64 =
        withTransfer
        ? TarwinRights.transfer | TarwinRights.read : TarwinRights.read
      guard case .installed(let name) = table.install(header, rights: rights) else { return nil }
      return name
    }

    // Build one hostile handle batch. `error` is the batch verdict: nil for
    // an all-valid batch with Transfer on every name.
    func batch(_ countMode: UInt8, _ quality: UInt8) -> (names: [UInt64], error: ChannelStatus?) {
      var count: Int
      var duplicated = false
      switch countMode % 8 {
      case 0: count = 0
      case 1: count = 1
      case 2: count = 2
      case 3: count = 3
      case 4: count = 64
      case 5: count = 65
      case 6: count = 2; duplicated = true
      default: count = Int(countMode % 5)
      }
      if count == 0 { return ([], nil) }
      if count > 64 {
        // Refused before anything is inspected or moved.
        return (Array(repeating: 0, count: count), .outOfRange)
      }
      switch quality % 6 {
      case 1:
        // Live but without Transfer: accessDenied, nothing moves.
        var names: [UInt64] = []
        for _ in 0..<count {
          if let name = installSender(withTransfer: false) { names.append(name) }
        }
        return names.isEmpty ? (names, nil) : (names, .accessDenied)
      case 2, 3, 4:
        // One poisoned entry among valid ones: zero, fabricated or stale.
        var names: [UInt64] = []
        for _ in 0..<max(0, count - 1) {
          if let name = installSender(withTransfer: true) { names.append(name) }
        }
        switch quality % 6 {
        case 2:
          names.append(0)
        case 3:
          names.append(0xffff_ffff_ffff_f01d)
        default:
          if let stale = installSender(withTransfer: true) {
            _ = table.close(stale, retire: { _ in })
            names.append(stale)
          } else {
            names.append(0)
          }
        }
        return (names, .invalidHandle)
      default:
        var names: [UInt64] = []
        for _ in 0..<count {
          if let name = installSender(withTransfer: true) { names.append(name) }
        }
        if duplicated, names.count == 2 {
          return ([names[0], names[0]], .invalidHandle)
        }
        return (names, nil)
      }
    }

    for (step, operation) in script.operations.enumerated() {
      note { "step \(step) op \(operation.op % 8) a \(operation.a) b \(operation.b) c \(operation.c) value \(String(operation.value, radix: 16)) model \(model.count) msgs \(modelBytes) bytes" }
      switch operation.op % 8 {
      case 0, 1:
        let cow = operation.op % 8 == 1
        let count: Int
        if cow {
          count = [16384, 16385, 65536, 16383, 65537, 0, 4096, 65535][Int(operation.value % 8)]
        } else {
          switch operation.value & 0xff {
          case 0: count = 0
          case 1: count = 1
          case 2: count = 15
          case 3: count = 64
          case 4: count = 4095
          case 5: count = 16383
          case 6: count = 16384
          case 7: count = 65535
          case 8: count = 65536
          case 9: count = 65537
          case 10: count = max(0, min(65537, script.quota - modelBytes))
          default: count = Int((operation.value >> 8) % 300)
          }
        }
        let (names, batchError) = batch(operation.a, operation.b)
        evaluation.edge(
          batchError == nil
            ? "write:batch-valid"
            : batchError == .outOfRange ? "write:batch-oversized" : "write:batch-invalid")

        var cowAddress: UInt64 = 0
        if cow {
          switch operation.a % 6 {
          case 0: cowAddress = userBase
          case 1: cowAddress = userBase + 1
          case 2: cowAddress = 0
          case 3: cowAddress = userBase + 4096
          case 4: cowAddress = userBase + (1 << 20)  // aligned, outside the user range
          default: cowAddress = userBase + 3
          }
        }
        // Oracle transport status in the contract's order.
        let eligible =
          !cow
          || (count >= 16 * 1024 && count <= 65536 && cowAddress != 0 && cowAddress & 4095 == 0)
        let fits = count <= 65536 && names.count <= 64
        var expected: ChannelStatus
        if batchError == .outOfRange {
          expected = .outOfRange
        } else if !eligible || !fits {
          expected = .outOfRange
        } else if senderClosed || receiverClosed {
          expected = .peerClosed
        } else if model.count >= script.messages || modelBytes >= script.quota
          || count > script.quota - modelBytes
        {
          expected = .shouldWait
        } else {
          expected = .ok
        }
        if cow, expected == .ok, !script.transfers { expected = .transferFailed }
        if cow, expected == .ok {
          let inUserRange =
            cowAddress >= userBase && UInt64(count) <= UInt64(userBytes)
            && cowAddress - userBase <= UInt64(userBytes) - UInt64(count)
          if !inUserRange {
            expected = .invalidArgument
          } else if operation.b % 8 == 5 || operation.b % 8 == 7 {
            expected = .transferFailed
          }
        }

        let beforeCount = table.count
        let status: ChannelStatus
        if cow {
          provider.failCapture = operation.b % 8 == 5
          provider.zeroToken = operation.b % 8 == 7
          status = names.withUnsafeBufferPointer { names in
            queue.writeCopyOnWrite(
              address: cowAddress, byteCount: count, names: names, transfers: &provider,
              from: &table, invalidate: { _ in }) { _ in retireCount += 1 }
          }
          provider.failCapture = false
          provider.zeroToken = false
        } else {
          var bytes = [UInt8](repeating: 0, count: count)
          for index in bytes.indices {
            bytes[index] = UInt8(truncatingIfNeeded: operation.value &+ UInt64(index) &* 31 &+ 7)
          }
          status = bytes.withUnsafeBytes { buffer in
            names.withUnsafeBufferPointer { names in
              queue.write(
                buffer, names: names, from: &table, invalidate: { _ in }) { _ in retireCount += 1 }
            }
          }
        }

        let batchInvalid = batchError != nil && batchError != .outOfRange
        let expectedFinal = batchInvalid ? batchError! : expected
        note { "write cow=\(cow) count=\(count) names=\(names.count) status=\(status) expected=\(expectedFinal) table \(beforeCount)->\(table.count)" }
        evaluation.require(status == expectedFinal, "status-differs")
        evaluation.edge("write:\(status)")
        let moves = batchError == nil
        if batchError == .outOfRange {
          evaluation.require(table.count == beforeCount, "oversized-batch-moved")
        }
        if batchInvalid {
          evaluation.require(table.count == beforeCount, "invalid-batch-moved")
        }
        if moves {
          evaluation.require(table.count == beforeCount - names.count, "valid-batch-not-moved")
          if status == .ok {
            var message = WireModelMessage()
            message.handles = names.count
            message.byteCount = count
            if cow {
              message.isCopyOnWrite = true
              message.cowAddress = cowAddress
            } else {
              var bytes = [UInt8](repeating: 0, count: count)
              for index in bytes.indices {
                bytes[index] = UInt8(truncatingIfNeeded: operation.value &+ UInt64(index) &* 31 &+ 7)
              }
              message.copied = bytes
            }
            model.append(message)
            modelBytes += count
            evaluation.edge("write:accepted")
          }
        }
        checkInvariants()

      case 2:
        // Read with hostile byte and handle room and a validator that may
        // reject; copy-on-write read-back failure is injected too.
        let head = model.first
        let capacity: Int
        switch operation.a % 6 {
        case 0: capacity = head?.byteCount ?? 64
        case 1: capacity = max(0, (head?.byteCount ?? 1) - 1)
        case 2: capacity = (head?.byteCount ?? 0) + 1
        case 3: capacity = 65536 + 16
        case 4: capacity = 0
        default: capacity = (head?.byteCount ?? 2) / 2
        }
        let namesCapacity: Int
        switch operation.b % 4 {
        case 0: namesCapacity = 0
        case 1: namesCapacity = head?.handles ?? 1
        case 2: namesCapacity = 64
        default: namesCapacity = max(0, (head?.handles ?? 1) - 1)
        }
        let rejects = operation.c % 3 == 1
        let failRead = operation.c % 3 == 2
        provider.failRead = failRead
        let receiverFreeBefore = receiver.freeCount

        var output = [UInt8](repeating: 0xcc, count: capacity + 16)
        var outNames = [UInt64](repeating: 0, count: max(1, namesCapacity))
        var size = ChannelSize()
        let (status, consumed) = output.withUnsafeMutableBytes { buffer in
          outNames.withUnsafeMutableBufferPointer { names in
            let nameSlice = UnsafeMutableBufferPointer(
              start: names.baseAddress, count: namesCapacity)
            return queue.readIfValid(
              into: UnsafeMutableRawBufferPointer(start: buffer.baseAddress, count: capacity),
              names: nameSlice, to: &receiver, size: &size, transfers: &provider,
              validate: { _ in !rejects })
          }
        }
        provider.failRead = false

        guard let head else {
          note { "read empty branch: status \(status) consumed \(consumed)" }
          evaluation.require(!consumed, "empty-read-differs")
          evaluation.require(
            status == (senderClosed || receiverClosed ? .peerClosed : .shouldWait),
            "empty-read-differs")
          evaluation.edge("read:empty")
          checkInvariants()
          continue
        }
        if head.byteCount > capacity || head.handles > namesCapacity {
          note { "read too-small branch: status \(status) consumed \(consumed)" }
          evaluation.require(!consumed, "small-read-consumed")
          evaluation.require(
            status == .bufferTooSmall(bytes: head.byteCount, handles: head.handles),
            "buffer-too-small-differs")
          evaluation.edge("read:too-small")
          checkInvariants()
          continue
        }
        if receiverFreeBefore < head.handles {
          note { "read handle-limit branch: status \(status) consumed \(consumed) free \(receiverFreeBefore) need \(head.handles)" }
          evaluation.require(!consumed, "handle-limit-consumed")
          evaluation.require(status == .handleLimit, "read-status-differs")
          evaluation.edge("read:handle-limit")
          checkInvariants()
          continue
        }
        if head.isCopyOnWrite && failRead {
          evaluation.require(!consumed, "read-status-differs")
          evaluation.require(status == .transferFailed, "read-status-differs")
          evaluation.edge("read:transfer-failed")
          checkInvariants()
          continue
        }
        note { "read status=\(status) consumed=\(consumed) head bytes=\(head.byteCount) handles=\(head.handles) cap=\(capacity) namesCap=\(namesCapacity)" }
        evaluation.require(status == .ok, "read-status-differs")
        if rejects {
          evaluation.require(!consumed, "rejected-read-consumed")
          evaluation.edge("read:rejected")
          checkInvariants()
          continue
        }
        evaluation.require(consumed, "read-status-differs")
        evaluation.require(
          size.bytes == head.byteCount && size.handles == head.handles, "read-size-differs")
        var bytesMatch = true
        for index in 0..<head.byteCount where output[index] != head.byte(at: index) {
          bytesMatch = false
          break
        }
        evaluation.require(
          bytesMatch, head.isCopyOnWrite ? "cow-read-bytes-differ" : "read-bytes-differ")
        var guardIntact = true
        for index in capacity..<(capacity + 16) where output[index] != 0xcc {
          guardIntact = false
          break
        }
        evaluation.require(guardIntact, "read-guard-touched")
        receiverNames += head.handles
        evaluation.require(receiver.count == receiverNames, "receiver-count-differs")
        model.removeFirst()
        modelBytes -= head.byteCount
        evaluation.edge("read:consumed")
        checkInvariants()

      case 3:
        // Peek the head message's leading bytes without consuming.
        var output = [UInt8](repeating: 0xcc, count: 96)
        let count = output.withUnsafeMutableBytes { buffer in
          queue.peekPrefix(into: buffer, transfers: &provider)
        }
        if let head = model.first, !receiverClosed {
          let wanted = min(head.byteCount, 96)
          evaluation.require(count == wanted, "peek-differs")
          var match = true
          for index in 0..<wanted where output[index] != head.byte(at: index) {
            match = false
            break
          }
          evaluation.require(match, "peek-differs")
          evaluation.edge("peek:some")
        } else {
          evaluation.require(count == nil, "peek-differs")
          evaluation.edge("peek:none")
        }
        checkInvariants()

      case 4:
        let dropped = queue.discardNext(transfers: &provider) { _ in retireCount += 1 }
        let expected = !model.isEmpty && !receiverClosed
        evaluation.require(dropped == expected, "discard-differs")
        if dropped {
          let head = model.removeFirst()
          modelBytes -= head.byteCount
          evaluation.edge("discard:some")
        } else {
          evaluation.edge("discard:none")
        }
        checkInvariants()

      case 5:
        queue.closeSender()
        senderClosed = true
        evaluation.edge("close-sender")
        checkInvariants()

      case 6:
        if !closeReceiverDone {
          queue.closeReceiver(transfers: &provider) { _ in retireCount += 1 }
          closeReceiverDone = true
          receiverClosed = true
          model.removeAll()
          modelBytes = 0
          evaluation.edge("close-receiver")
        }
        checkInvariants()

      default:
        // Fill the receiver table to force handle-limit reads.
        if receiver.freeCount > 0, operation.a % 3 != 0 {
          if case .installed = receiver.install(header, rights: TarwinRights.read) {
            receiverNames += 1
            evaluation.edge("receiver:filler-installed")
          }
        }
        checkInvariants()
      }
    }

    evaluation.edge(senderClosed ? "end:sender-closed" : "end:sender-open")
    evaluation.edge(receiverClosed ? "end:receiver-closed" : "end:receiver-open")

    // Teardown exactness: closing the receiver releases every capture of
    // every unread message exactly once, no object retired while its
    // creating reference lived, references balanced.
    queue.closeReceiver(transfers: &provider) { _ in retireCount += 1 }
    evaluation.require(provider.live.isEmpty, "capture-leak")
    evaluation.require(provider.strayReleases == 0, "capture-double-release")
    evaluation.require(retireCount == 0, "unexpected-retire")
    table.drain { _ in }
    receiver.drain { _ in }
    if header.pointee.release() != .destroy {
      evaluation.fail("reference-count-leak")
    }
    header.deinitialize(count: 1)
    header.deallocate()
    sendCells.deinitialize()
    sendCells.deallocate()
    receiveCells.deinitialize()
    receiveCells.deallocate()
    transferSlots?.deinitialize()
    transferSlots?.deallocate()
    grants.deallocate()
    lengths.deinitialize()
    lengths.deallocate()
    payload.deallocate()
    user.deallocate()
    evaluation.outcome = evaluation.failures.isEmpty ? "done" : "violations"
    return evaluation
  }
}
