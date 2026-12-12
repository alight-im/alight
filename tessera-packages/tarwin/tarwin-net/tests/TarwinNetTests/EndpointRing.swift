import TarwinNetIPv6
import TarwinABI
import TarwinIPC
import TarwinIPCObservers
import TarwinObject
import TarwinSyscall
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// A kernel in miniature for ring-carried endpoint operations: a real handle
/// table, a real completion port and the worker, with user memory a flat
/// byte map.
private final class RingHarness: EndpointRingContext {
  static let portKoid: UInt64 = 900
  static let process: UInt64 = 5

  let worker: NetWorker
  let operations = EndpointRingOperations()
  let slab: UnsafeMutableBufferPointer<PortSlot>
  let queue: UnsafeMutablePointer<CompletionPort>
  let cells: UnsafeMutableBufferPointer<HandleCell>
  let table: UnsafeMutablePointer<HandleTable>
  var headers: [UnsafeMutablePointer<ObjectHeader>] = []
  var ids = KoidSource()
  var memory: [UInt64: UInt8] = [:]
  var entitlements: UInt64 = (1 << 1) | (1 << 2)
  var wakes = 0
  var now: UInt64 = 1
  /// Completions the base context was asked to post to a port handle: a
  /// ring-carried operation must never produce one.
  var handlePosts = 0

  init(portCapacity: Int = 16) {
    worker = NetWorker(
      capacity: 8, interface: 1, epoch: 1, entropy: { (77, nil) },
      interfaceName: Array("test0".utf8),
      fastOpenKeys: { ((1...32).map(UInt8.init), nil) })
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [127, 0, 0, 1], prefixLength: 8)!
    ])
    slab = .allocate(capacity: portCapacity)
    slab.initialize(repeating: PortSlot())
    queue = .allocate(capacity: 1)
    queue.initialize(to: CompletionPort(storage: slab)!)
    cells = .allocate(capacity: 16)
    table = .allocate(capacity: 1)
    table.initialize(to: HandleTable(storage: cells, salt: 11)!)
  }

  deinit {
    table.pointee.drain { _ in }
    table.deinitialize(count: 1)
    table.deallocate()
    cells.deallocate()
    queue.deinitialize(count: 1)
    queue.deallocate()
    slab.deinitialize()
    slab.deallocate()
    for header in headers {
      header.deinitialize(count: 1)
      header.deallocate()
    }
  }

  // MARK: EndpointCallContext

  func pinCaller(_ visit: (HandleReadView) -> PinResult) -> PinResult {
    visit(table.pointee.reader)
  }
  func callerEntitlements() -> UInt64 { entitlements }
  func callerIsBackground() -> Bool { false }
  func copyIn(address: UInt64, bytes: Int) -> [UInt8]? {
    var out: [UInt8] = []
    out.reserveCapacity(bytes)
    for i in 0..<UInt64(bytes) {
      guard let b = memory[address + i] else { return nil }
      out.append(b)
    }
    return out
  }
  func copyOut(address: UInt64, bytes: [UInt8]) -> Bool {
    for (i, b) in bytes.enumerated() { memory[address + UInt64(i)] = b }
    return true
  }
  func mintEndpoint(rights: UInt64) -> (koid: UInt64, handle: UInt64)? {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(
        source: ids, ownerJob: 0, kind: TarwinKind.endpoint,
        maximumRights: TarwinRights.defaultCreated)!)
    headers.append(header)
    guard case .installed(let name) = table.pointee.install(UnsafePointer(header), rights: rights)
    else { return nil }
    return (header.pointee.koid, name)
  }
  func retire(_ object: UnsafePointer<ObjectHeader>) {}
  func postCompletion(
    port: UInt64, key: UInt64, error: UInt64, result0: UInt64, result1: UInt64, aux: UInt64
  ) {
    handlePosts += 1
  }

  // MARK: EndpointRingContext

  func withLockedRingPort(_ port: UInt64, _ visit: (inout CompletionPort) -> Void) {
    guard port == Self.portKoid else { return }
    visit(&queue.pointee)
  }
  func wakeRingPort(_ port: UInt64, count: Int) { wakes += count }
  func ringNow() -> UInt64 { now }

  // MARK: what a kernel does around the backend

  var calls: EndpointRingCalls<RingHarness> {
    EndpointRingCalls(context: self, operations: operations)
  }

  func write(_ address: UInt64, _ bytes: [UInt8]) {
    for (i, b) in bytes.enumerated() { memory[address + UInt64(i)] = b }
  }
  func read(_ address: UInt64, _ count: Int) -> [UInt8] {
    (0..<UInt64(count)).map { memory[address + $0] ?? 0xee }
  }

  /// The system call form, for what rings do not carry (create, bind).
  func call(_ number: UInt64, _ words: [UInt64]) -> CallResult {
    var provider = EndpointSyncCalls(self)
    return words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
  }

  /// One ring turn for one call record: the table and the port are held.
  func turn(_ call: UInt64, key: UInt64, _ operands: [UInt64]) -> RingCallOutcome {
    var o = operands
    while o.count < 5 { o.append(0) }
    let frame = PortSubmissionFrame(
      key: key, opcode: PortCallSubmission.opcode(call: call)!, object: o[0], deadline: 0,
      argument0: o[1], argument1: o[2], argument2: o[3], argument3: o[4])
    var backend = calls
    return backend.submitCall(
      process: Self.process, call: PortCallSubmission(frame: frame)!, table: &table.pointee,
      at: now, port: Self.portKoid, queue: &queue.pointee)
  }

  /// What the entering thread does after its turn: carry out parked work.
  func drain() {
    var holding = false
    while let work = queue.pointee.takeDeferred(holding: holding) {
      holding = true
      calls.carryOut(work, port: Self.portKoid)
    }
  }

  /// `Port.cancel(key)`.
  func cancel(key: UInt64) {
    var scheduled: [PortOperation] = []
    _ = queue.pointee.cancel(key: key) { scheduled.append($0) }
    for operation in scheduled { calls.cancel(port: Self.portKoid, operation: operation) }
  }

  func pass() {
    now += 1
    worker.runPass(at: now)
    for frame in worker.drainDriver() { _ = worker.pump.publishLoopback(frame.bytes) }
  }

  func packets() -> [PortPacket] {
    var out: [PortPacket] = []
    while let packet = queue.pointee.take() { out.append(packet) }
    return out
  }

  func address(_ port: UInt16) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    out[8] = 127
    out[11] = 1
    return out
  }
  func buffers(_ spans: [(UInt64, Int)]) -> [UInt8] {
    var out: [UInt8] = []
    for (address, length) in spans {
      for j in 0..<8 { out.append(UInt8((address >> UInt64(j * 8)) & 0xff)) }
      for j in 0..<8 { out.append(UInt8((UInt64(length) >> UInt64(j * 8)) & 0xff)) }
    }
    return out
  }

  /// A UDP endpoint bound to loopback `port`; returns its handle name.
  func datagramEndpoint(_ port: UInt16, at scratch: UInt64) -> UInt64 {
    let created = call(TarwinCall.endpointCreate, [0, 1, 0])
    write(scratch, address(port))
    _ = call(TarwinCall.endpointBind, [created.first, scratch])
    return created.first
  }
}

final class EndpointRingTests: XCTestCase {
  func testDatagramTransferSubmittedThroughTheRingCompletesInTheRingsPort() {
    let h = RingHarness()
    let receiver = h.datagramEndpoint(9090, at: 0x1000)
    let sender = h.datagramEndpoint(9091, at: 0x1100)
    XCTAssertNotEqual(receiver, 0)
    XCTAssertNotEqual(sender, 0)

    h.write(0x5000, [UInt8](repeating: 0, count: 64))
    h.write(0x5100, [UInt8](repeating: 0, count: 32))
    h.write(0x6000, h.buffers([(0x5000, 48)]))
    let payload = Array("carried by a ring".utf8)
    h.write(0x7000, payload)
    h.write(0x7200, h.buffers([(0x7000, 5), (0x7005, payload.count - 5)]))
    h.write(0x2000, h.address(9090))

    let received = h.turn(TarwinCall.endpointReceiveFrom, key: 701, [receiver, 0x6000, 1, 0x5100, 0])
    let sent = h.turn(TarwinCall.endpointSendTo, key: 702, [sender, 0x7200, 2, 0x2000, 0])
    XCTAssertEqual(received.outcome, .submitted)
    XCTAssertEqual(sent.outcome, .submitted)
    // Nothing is carried out while the turn holds the port.
    XCTAssertEqual(h.read(0x5000, payload.count), [UInt8](repeating: 0, count: payload.count))
    XCTAssertTrue(h.queue.pointee.owesDeferredWork)

    h.drain()
    for _ in 0..<20 { h.pass() }

    let packets = h.packets()
    XCTAssertEqual(Set(packets.map(\.key)), [701, 702])
    for packet in packets {
      XCTAssertEqual(packet.error, 0)
      XCTAssertEqual(packet.kind, received.kind)
      XCTAssertEqual(packet.result0, UInt64(payload.count))
    }
    XCTAssertEqual(h.read(0x5000, payload.count), payload)
    // The source address came back: the sender's port.
    let source = h.read(0x5100, 32)
    XCTAssertEqual(Int(source[4]) | Int(source[5]) << 8, 9091)
    XCTAssertEqual(h.wakes, 2)
    XCTAssertEqual(h.handlePosts, 0)
    XCTAssertEqual(h.operations.outstanding, 0)
  }

  func testRefusalsOfTheCallAreTheOperationsCompletion() {
    let h = RingHarness()
    let endpoint = h.datagramEndpoint(9090, at: 0x1000)
    h.write(0x6000, h.buffers([(0x5000, 8)]))

    // A name that is no handle, a list that cannot be read, and a caller
    // without the entitlement: each is refused as the system call refuses.
    func refusal(_ number: UInt64, _ operands: [UInt64]) -> (ring: PortPacket?, call: CallResult) {
      let outcome = h.turn(number, key: 31, operands)
      XCTAssertEqual(outcome.outcome, .submitted)
      h.drain()
      let ring = h.packets().first
      let direct = h.call(number, operands + [1, 31])
      return (ring, direct)
    }
    let cases: [(UInt64, [UInt64])] = [
      (TarwinCall.endpointReceiveFrom, [0xdead_0000, 0x6000, 1, 0x5100, 0]),
      (TarwinCall.endpointReceiveFrom, [endpoint, 0x9_0000, 1, 0x5100, 0]),
      (TarwinCall.endpointSend, [endpoint, 0x9_0000, 1, 0]),
      (TarwinCall.endpointAccept, [endpoint, 0x5100]),
    ]
    for (number, operands) in cases {
      let (ring, direct) = refusal(number, operands)
      XCTAssertNotEqual(direct.status, 0, "call \(number) was expected to refuse")
      XCTAssertEqual(ring?.key, 31)
      XCTAssertEqual(ring?.error, direct.code)
      XCTAssertEqual(ring?.subsystem, direct.subsystem)
    }
    XCTAssertEqual(h.operations.outstanding, 0)
    XCTAssertEqual(h.handlePosts, 0)
  }

  func testCallsTheBackendDoesNotCarryAndTheNullHandle() {
    let h = RingHarness()
    XCTAssertEqual(
      h.turn(TarwinCall.endpointCreate, key: 1, [0, 1, 0]),
      RingCallOutcome.unsupported(TarwinCall.endpointCreate))
    let null = h.turn(TarwinCall.endpointReceive, key: 1, [0, 0x6000, 1, 0])
    guard case .finished(let error, _, _, _, _) = null.outcome else {
      return XCTFail("a record naming no handle was taken")
    }
    XCTAssertNotEqual(error, 0)
    XCTAssertEqual(h.operations.outstanding, 0)
    XCTAssertFalse(h.queue.pointee.owesDeferredWork)
  }

  func testAFullPortTakesNoOperation() {
    let h = RingHarness(portCapacity: 2)
    let endpoint = h.datagramEndpoint(9090, at: 0x1000)
    h.write(0x6000, h.buffers([(0x5000, 8)]))
    var taken = 0
    var refused = false
    for key in 1...8 as ClosedRange<UInt64> {
      let outcome = h.turn(TarwinCall.endpointReceiveFrom, key: key, [endpoint, 0x6000, 1, 0, 0])
      if outcome.outcome == .capacity { refused = true } else { taken += 1 }
    }
    XCTAssertTrue(refused)
    XCTAssertEqual(h.operations.outstanding, taken)
    XCTAssertLessThanOrEqual(taken, 2)
  }

  func testCancellingParkedWorkNeverCarriesItOut() {
    let h = RingHarness()
    let endpoint = h.datagramEndpoint(9090, at: 0x1000)
    // The list is unreadable: carrying the call out would report a fault.
    XCTAssertEqual(
      h.turn(TarwinCall.endpointReceiveFrom, key: 44, [endpoint, 0x9_0000, 1, 0, 0]).outcome,
      .submitted)
    h.cancel(key: 44)
    XCTAssertTrue(h.packets().isEmpty)
    h.drain()
    let packets = h.packets()
    XCTAssertEqual(packets.count, 1)
    XCTAssertEqual(packets.first?.key, 44)
    // Cancelled, not the fault: compare against a port's own cancellation.
    let fault = RingHarness()
    let other = fault.datagramEndpoint(9090, at: 0x1000)
    _ = fault.turn(TarwinCall.endpointReceiveFrom, key: 44, [other, 0x9_0000, 1, 0, 0])
    fault.drain()
    let faulted = fault.packets().first
    XCTAssertNotEqual(faulted?.error, 0)
    XCTAssertTrue(packets.first?.error != faulted?.error || packets.first?.subsystem != faulted?.subsystem)
    XCTAssertNotEqual(packets.first?.error, 0)
    XCTAssertEqual(h.operations.outstanding, 0)
  }

  func testACancellationBetweenTheDrainAndTheCarryingOutIsHonoured() {
    let h = RingHarness()
    let endpoint = h.datagramEndpoint(9090, at: 0x1000)
    h.write(0x5000, [UInt8](repeating: 0, count: 64))
    h.write(0x6000, h.buffers([(0x5000, 48)]))
    _ = h.turn(TarwinCall.endpointReceiveFrom, key: 71, [endpoint, 0x6000, 1, 0, 0])
    guard let work = h.queue.pointee.takeDeferred(holding: false) else {
      return XCTFail("nothing was parked")
    }
    h.cancel(key: 71)
    h.calls.carryOut(work, port: RingHarness.portKoid)
    XCTAssertNil(h.queue.pointee.takeDeferred(holding: true))
    XCTAssertEqual(h.packets().map(\.key), [71])
    XCTAssertEqual(h.operations.outstanding, 0)
    // The worker was never given the receive: a datagram stays queued for
    // the next reader instead of being written to the cancelled buffers.
    let sender = h.datagramEndpoint(9091, at: 0x1100)
    let payload = Array("kept".utf8)
    h.write(0x7000, payload)
    h.write(0x7200, h.buffers([(0x7000, payload.count)]))
    h.write(0x2000, h.address(9090))
    _ = h.turn(TarwinCall.endpointSendTo, key: 72, [sender, 0x7200, 1, 0x2000, 0])
    h.drain()
    for _ in 0..<20 { h.pass() }
    XCTAssertEqual(h.read(0x5000, payload.count), [UInt8](repeating: 0, count: payload.count))
  }

  func testCancellingAnOperationTheWorkerHoldsStopsItBeforeCancelledIsReported() {
    let h = RingHarness()
    let receiver = h.datagramEndpoint(9090, at: 0x1000)
    let sender = h.datagramEndpoint(9091, at: 0x1100)
    h.write(0x5000, [UInt8](repeating: 0, count: 64))
    h.write(0x6000, h.buffers([(0x5000, 48)]))
    XCTAssertEqual(
      h.turn(TarwinCall.endpointReceiveFrom, key: 61, [receiver, 0x6000, 1, 0, 0]).outcome,
      .submitted)
    h.drain()
    h.pass()
    XCTAssertTrue(h.packets().isEmpty)
    XCTAssertEqual(h.operations.outstanding, 1)

    h.cancel(key: 61)
    let packets = h.packets()
    XCTAssertEqual(packets.count, 1)
    XCTAssertEqual(packets.first?.key, 61)
    XCTAssertNotEqual(packets.first?.error, 0)
    XCTAssertEqual(h.operations.outstanding, 0)

    // A datagram arriving now is not written into the cancelled buffers.
    let payload = Array("late".utf8)
    h.write(0x7000, payload)
    h.write(0x7200, h.buffers([(0x7000, payload.count)]))
    h.write(0x2000, h.address(9090))
    _ = h.turn(TarwinCall.endpointSendTo, key: 62, [sender, 0x7200, 1, 0x2000, 0])
    h.drain()
    for _ in 0..<20 { h.pass() }
    XCTAssertEqual(h.packets().map(\.key), [62])
    XCTAssertEqual(h.read(0x5000, payload.count), [UInt8](repeating: 0, count: payload.count))
  }

  func testAWaitingReceiveDoesNotHoldBackALaterSendOnTheSameEndpoint() {
    let h = RingHarness()
    let endpoint = h.datagramEndpoint(9090, at: 0x1000)
    h.write(0x5000, [UInt8](repeating: 0, count: 64))
    h.write(0x6000, h.buffers([(0x5000, 48)]))
    _ = h.turn(TarwinCall.endpointReceiveFrom, key: 1, [endpoint, 0x6000, 1, 0, 0])
    // Sent to an endpoint that never answers: the receive keeps waiting.
    _ = h.datagramEndpoint(9099, at: 0x1100)
    let payload = Array("out".utf8)
    h.write(0x7000, payload)
    h.write(0x7200, h.buffers([(0x7000, payload.count)]))
    h.write(0x2000, h.address(9099))
    _ = h.turn(TarwinCall.endpointSendTo, key: 2, [endpoint, 0x7200, 1, 0x2000, 0])
    h.drain()
    for _ in 0..<20 { h.pass() }
    let packets = h.packets()
    XCTAssertEqual(packets.map(\.key), [2])
    XCTAssertEqual(packets.first?.error, 0)
    XCTAssertEqual(h.operations.outstanding, 1)
  }

  func testAClosedPortsOperationsAreWithdrawn() {
    let h = RingHarness()
    let receiver = h.datagramEndpoint(9090, at: 0x1000)
    h.write(0x5000, [UInt8](repeating: 0, count: 64))
    h.write(0x6000, h.buffers([(0x5000, 48)]))
    for key in 1...3 as ClosedRange<UInt64> {
      _ = h.turn(TarwinCall.endpointReceiveFrom, key: key, [receiver, 0x6000, 1, 0, 0])
    }
    h.drain()
    _ = h.turn(TarwinCall.endpointReceiveFrom, key: 4, [receiver, 0x6000, 1, 0, 0])
    XCTAssertEqual(h.operations.outstanding, 4)
    h.queue.pointee.close()
    h.calls.portClosed(RingHarness.portKoid)
    XCTAssertEqual(h.operations.outstanding, 0)
    for _ in 0..<5 { h.pass() }
    XCTAssertEqual(h.handlePosts, 0)
    XCTAssertEqual(h.wakes, 0)
  }
}

/// The cost of taking, carrying out and completing one ring-carried
/// operation must not grow with the operations outstanding on the port.
final class EndpointRingScaleTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one operation's whole life (turn, drain, completion,
  /// packet taken) with `outstanding` others held by the worker.
  private func cost(outstanding: Int) -> Double {
    let h = RingHarness(portCapacity: outstanding + 8)
    let endpoint = h.datagramEndpoint(9090, at: 0x1000)
    h.write(0x5000, [UInt8](repeating: 0, count: 16))
    h.write(0x6000, h.buffers([(0x5000, 16)]))
    for i in 0..<outstanding {
      _ = h.turn(
        TarwinCall.endpointReceiveFrom, key: UInt64(1_000_000 + i), [endpoint, 0x6000, 1, 0, 0])
    }
    h.drain()
    XCTAssertEqual(h.operations.outstanding, outstanding)
    let rounds = 4000
    var best = Double.infinity
    for _ in 0..<5 {
      let start = Self.nanoseconds()
      for i in 0..<rounds {
        // An unreadable list: the call refuses, which is a completion.
        _ = h.turn(TarwinCall.endpointSend, key: UInt64(i), [endpoint, 0x9_0000, 1, 0])
        h.drain()
        XCTAssertNotNil(h.queue.pointee.take())
      }
      best = min(best, Double(Self.nanoseconds() - start) / Double(rounds))
    }
    XCTAssertEqual(h.operations.outstanding, outstanding)
    return best
  }

  func testOperationCostDoesNotGrowWithOutstandingOperations() {
    let small = cost(outstanding: 64)
    let large = cost(outstanding: 32_768)
    print("EndpointRing: \(Int(small)) ns/op with 64 outstanding, \(Int(large)) ns/op with 32768")
    XCTAssertLessThan(large, small * 4 + 2000)
  }
}
