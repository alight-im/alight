import FuzzCore
import TarwinIPC

private func serviceSeed(
  shape: UInt8, wire: [UInt8], operations: [(UInt8, UInt8, UInt64)]
) -> [UInt8] {
  var writer = FuzzWriter()
  writer.u8(shape)
  writer.u8(UInt8(wire.count))
  for byte in wire { writer.u8(byte) }
  writer.u8(UInt8(operations.count))
  for operation in operations {
    writer.u8(operation.0)
    writer.u8(operation.1)
    writer.u64(operation.2)
  }
  return writer.bytes
}

/// Malformed-input harness for the synchronous service-call machinery of
/// Tarwin sections 16.4 and 16.5: the v1 wire header validation the kernel
/// relies on for routing, and one call's transaction state machine driven by
/// a hostile environment.
///
/// The wire oracle is the format rule written independently: a request is
/// valid only with 24 bytes or more, a nonzero transaction matching the
/// first word exactly and none of the RESPONSE, ERROR or EVENT bits; a
/// reply only with RESPONSE and not EVENT. Short buffers, zero and mismatching
/// transactions, every flag combination and truncation are invalid.
///
/// The state-machine oracle is section 16.5: a call expires only while live
/// at or after a finite deadline; a server receives only a waiting,
/// unexpired call under a nonzero worker; a reply succeeds only from the
/// serving worker under the exact transaction while the call is still live
/// at the reply's own instant; cancellation and peer death end any live call
/// exactly once; the scheduling context is donated only to the serving
/// worker. Hostile inputs use zero and repeating transactions, zero and
/// wrong workers, deadlines at zero, one, far and the never-expiring
/// maximum, time advances of zero, one and huge steps, and operations after
/// every terminal state.
public enum ServiceCallFuzz: FuzzTarget {
  public static let name = "service-call"
  public static let surface = "service-wire-and-transaction-state"
  public static let maximumInputBytes = 2 + 64 + 1 + 48 * 10
  public static let failureVocabulary = [
    "request-validation-differs", "reply-validation-differs",
    "expire-differs", "receive-differs", "reply-differs", "cancel-differs",
    "state-differs", "server-differs", "donation-differs",
  ]

  public static func seeds() -> [[UInt8]] {
    func wire(_ transaction: UInt64, _ flags: UInt32, length: Int) -> [UInt8] {
      var bytes = [UInt8](repeating: 0, count: length)
      for index in 0..<min(8, length) {
        bytes[index] = UInt8(truncatingIfNeeded: transaction >> (8 * index))
      }
      if length >= 20 {
        for index in 0..<4 { bytes[16 + index] = UInt8(truncatingIfNeeded: flags >> (8 * index)) }
      }
      return bytes
    }
    return [
      [],
      serviceSeed(shape: 0, wire: [], operations: []),
      // A valid request for transaction 7.
      serviceSeed(shape: 0, wire: wire(7, 0, length: 24), operations: []),
      // The same bytes with the response bit: invalid as a request, valid
      // as a reply.
      serviceSeed(shape: 0, wire: wire(7, 1, length: 24), operations: []),
      // A truncated header.
      serviceSeed(shape: 0, wire: wire(7, 0, length: 16), operations: []),
      // A full lifecycle: receive, then a reply from the serving worker.
      serviceSeed(shape: 0, wire: [], operations: [
        (1, 0, 5),  // advance time by 5
        (2, 1, 0),  // receive by worker 1
        (3, 0, 0),  // reply by the serving worker under the exact transaction
      ]),
      // A deadline expiring between receive and reply.
      serviceSeed(shape: 8, wire: [], operations: [
        (2, 1, 0),
        (1, 0, 51),
        (3, 0, 0),
        (0, 0, 0),
      ]),
      // Cancel while serving, then a reply that must fail.
      serviceSeed(shape: 0, wire: [], operations: [
        (2, 1, 0),
        (4, 0, 0),
        (3, 1, 0),
      ]),
    ]
  }

  private struct Script {
    let shape: UInt8
    let wire: [UInt8]
    let operations: [(op: UInt8, a: UInt8, value: UInt64)]

    init(_ bytes: [UInt8]) {
      var input = FuzzBytes(bytes)
      shape = input.u8()
      let wireCount = min(64, Int(input.u8()))
      var wire: [UInt8] = []
      for _ in 0..<wireCount { wire.append(input.u8()) }
      self.wire = wire
      let count = min(48, Int(input.u8()))
      var operations: [(UInt8, UInt8, UInt64)] = []
      for _ in 0..<count {
        operations.append((input.u8(), input.u8(), input.u64()))
      }
      self.operations = operations
    }
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    let script = Script(input)
    var evaluation = FuzzEvaluation(outcome: "done")

    // Wire validation against the independent oracle. Transaction and flags
    // are read little-endian where present.
    func word(_ bytes: [UInt8], at offset: Int) -> UInt64 {
      var value: UInt64 = 0
      for index in 0..<8 where offset + index < bytes.count {
        value |= UInt64(bytes[offset + index]) << UInt64(index * 8)
      }
      return value
    }
    if !script.wire.isEmpty {
      let bytes = script.wire
      let flags = bytes.count >= 20 ? UInt32(truncatingIfNeeded: word(bytes, at: 16)) : 0
      // Transaction choice: the wire's own, zero, or off by one.
      let transaction: UInt64
      switch script.shape % 3 {
      case 0: transaction = word(bytes, at: 0)
      case 1: transaction = 0
      default: transaction = word(bytes, at: 0) &+ 1
      }
      let expectRequest =
        bytes.count >= 24 && transaction != 0 && word(bytes, at: 0) == transaction
        && flags & 7 == 0
      let expectReply =
        bytes.count >= 24 && transaction != 0 && word(bytes, at: 0) == transaction
        && flags & 1 != 0 && flags & 4 == 0
      let requestValid = bytes.withUnsafeBytes {
        serviceRequestTransactionValid($0, transaction: transaction)
      }
      let replyValid = bytes.withUnsafeBytes {
        serviceReplyTransactionValid($0, transaction: transaction)
      }
      evaluation.require(requestValid == expectRequest, "request-validation-differs")
      evaluation.require(replyValid == expectReply, "reply-validation-differs")
      evaluation.edge("wire:len-\(bytes.count >= 24 ? "full" : "short")")
      if expectRequest { evaluation.edge("wire:valid-request") }
      if expectReply { evaluation.edge("wire:valid-reply") }
      if flags & 7 != 0 { evaluation.edge("wire:flagged") }
    }

    // The transaction state machine. The call is created waiting; the clock
    // starts at zero and advances only forward.
    let transaction: UInt64 = script.shape & 8 != 0 ? 0 : 0x51
    let deadline: UInt64
    switch (script.shape / 4) % 4 {
    case 0: deadline = .max
    case 1: deadline = 0
    case 2: deadline = 50
    default: deadline = UInt64(script.shape) << 32
    }
    var call = ServiceCall(
      transaction: transaction, deadline: deadline, context: 0xabcd, server: 0, state: .waiting)

    // Oracle state. The oracle mirrors the implementation's transition
    // exactness: state changes only where the implementation transitions it,
    // including the short-circuit order that decides whether the internal
    // expiry check runs at all.
    enum OracleState { case waiting, serving, replied, timedOut, peerClosed, cancelled }
    var state: OracleState = .waiting
    var server: UInt64 = 0
    var now: UInt64 = 0
    func due() -> Bool { deadline != .max && now >= deadline }

    for operation in script.operations {
      switch operation.op % 6 {
      case 0:
        // Explicit expiry probe at the current instant.
        let live = state == .waiting || state == .serving
        let expect = live && due()
        let result = call.expire(now)
        evaluation.require(result == expect, "expire-differs")
        if result { state = .timedOut }
        evaluation.edge("expire:\(result ? "fired" : "quiet")")
      case 1:
        // Advance time by a hostile step: zero, one, small, huge.
        let step: UInt64
        switch operation.value % 4 {
        case 0: step = 0
        case 1: step = 1
        case 2: step = operation.value % 100
        default: step = operation.value
        }
        now = now &+ step
        evaluation.edge("time:advance")
      case 2:
        // Receive: the internal expiry runs only for a waiting call under a
        // nonzero worker, in exactly the implementation's short-circuit
        // order.
        let worker: UInt64 = operation.a % 4 == 0 ? 0 : UInt64(operation.a)
        var expect = false
        if state == .waiting && worker != 0 {
          if due() {
            state = .timedOut
          } else {
            expect = true
          }
        }
        let result = call.receive(worker, now)
        evaluation.require(result == expect, "receive-differs")
        if result {
          state = .serving
          server = worker
          evaluation.edge("receive:accepted")
        } else {
          evaluation.edge("receive:refused")
        }
      case 3:
        // Reply: the internal expiry runs only for a serving call under the
        // exact transaction and serving worker.
        let txid: UInt64
        switch operation.a % 3 {
        case 0: txid = transaction
        case 1: txid = transaction &+ 1
        default: txid = 0
        }
        let worker: UInt64
        switch (operation.a / 3) % 3 {
        case 0: worker = server
        case 1: worker = server &+ 1
        default: worker = 0
        }
        var expect = false
        if state == .serving && txid == transaction && worker == server {
          if due() {
            state = .timedOut
          } else {
            expect = true
          }
        }
        let result = call.reply(txid, worker, now)
        evaluation.require(result == expect, "reply-differs")
        if result {
          state = .replied
          evaluation.edge("reply:accepted")
        } else {
          evaluation.edge("reply:refused")
        }
      case 4:
        // Cancel or peer death: no expiry check, cancellation wins.
        let live = state == .waiting || state == .serving
        let result = call.cancel(operation.a % 2 == 0)
        evaluation.require(result == live, "cancel-differs")
        if result {
          state = operation.a % 2 == 0 ? .peerClosed : .cancelled
          evaluation.edge("cancel:live")
        } else {
          evaluation.edge("cancel:terminal")
        }
      default:
        // Donation query: a pure read of the current state, never expired
        // implicitly.
        let worker = UInt64(operation.a)
        let expect: UInt64 = state == .serving && server == worker ? 0xabcd : 0
        evaluation.require(call.donatedTo(worker) == expect, "donation-differs")
        evaluation.edge("donate:query")
      }
      // Post-state exactness: the implementation's visible state matches.
      let expectState: ServiceState
      switch state {
      case .waiting: expectState = .waiting
      case .serving: expectState = .serving
      case .replied: expectState = .replied
      case .timedOut: expectState = .timedOut
      case .peerClosed: expectState = .peerClosed
      case .cancelled: expectState = .cancelled
      }
      evaluation.require(call.state == expectState, "state-differs")
      evaluation.require(call.server == server, "server-differs")
    }
    evaluation.edge(deadline == .max ? "deadline:never" : "deadline:finite")
    evaluation.outcome = evaluation.failures.isEmpty ? "done" : "violations"
    return evaluation
  }
}
