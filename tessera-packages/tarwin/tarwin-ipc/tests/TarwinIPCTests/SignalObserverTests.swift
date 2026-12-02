import TarwinIPC
import TarwinIPCObservers
import TarwinObject
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func observerNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_MONOTONIC, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

private final class ObserverPort: SignalPorts {
  let id: UInt64
  let slab: UnsafeMutableBufferPointer<PortSlot>
  var port: CompletionPort
  var wakes = 0
  init(_ id: UInt64, capacity: Int = 8) {
    self.id = id
    slab = .allocate(capacity: capacity)
    slab.initialize(repeating: PortSlot())
    port = CompletionPort(storage: slab)!
  }
  deinit {
    slab.deinitialize()
    slab.deallocate()
  }
  func withPort<R>(_ id: UInt64, _ body: (inout CompletionPort) -> R) -> R? {
    id == self.id && !port.closed ? body(&port) : nil
  }
  func wake(port: UInt64, count: Int) {
    guard port == id else { return }
    wakes += count
  }
}

private final class ObserverPortPair: SignalPorts {
  let main: ObserverPort
  let target: ObserverPort
  init(main: ObserverPort, target: ObserverPort) {
    self.main = main
    self.target = target
  }
  func withPort<R>(_ id: UInt64, _ body: (inout CompletionPort) -> R) -> R? {
    if id == main.id { return main.withPort(id, body) }
    if id == target.id { return target.withPort(id, body) }
    return nil
  }
  func wake(port: UInt64, count: Int) {
    if port == main.id { main.wake(port: port, count: count) }
    if port == target.id { target.wake(port: port, count: count) }
  }
}

private final class ObserverFixture {
  let headers = UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: 3)
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 6)
  let slab: UnsafeMutableBufferPointer<ObserverSlot>
  var table: HandleTable
  var observers: SignalObservers
  var ports: ObserverPort
  let source, destination, reduced, duplicate, wrong, zeroDestination: UInt64
  init(observerCapacity: Int = 4, portCapacity: Int = 8) {
    let ids = KoidSource()
    for (i, kind) in [TarwinKind.event, TarwinKind.port, TarwinKind.event].enumerated() {
      let maximumRights: UInt64 = kind == TarwinKind.port ? 139 : 129
      (headers.baseAddress! + i).initialize(
        to: ObjectHeader(source: ids, ownerJob: 1, kind: kind, maximumRights: maximumRights)!)
    }
    slab = .allocate(capacity: observerCapacity)
    slab.initialize(repeating: ObserverSlot())
    observers = SignalObservers(object: .init(headers.baseAddress!), storage: slab)
    ports = ObserverPort(headers[1].koid, capacity: portCapacity)
    table = HandleTable(storage: cells, salt: 1)!
    guard case .installed(let a) = table.install(.init(headers.baseAddress!), rights: 129),
      case .installed(let b) = table.install(.init(headers.baseAddress! + 1), rights: 8),
      case .installed(let c) = table.derive(a, rights: 0, duplicate: true),
      case .installed(let d) = table.derive(a, rights: 128, duplicate: true),
      case .installed(let e) = table.install(.init(headers.baseAddress! + 2), rights: 128),
      case .installed(let f) = table.install(.init(headers.baseAddress! + 1), rights: 0)
    else { fatalError() }
    (source, destination, reduced, duplicate, wrong, zeroDestination) = (a, b, c, d, e, f)
  }
  deinit {
    observers.destroy(at: 90, ports: &ports)
    table.drain { _ in }
    for i in headers.indices { _ = headers[i].release() }
    headers.deinitialize()
    headers.deallocate()
    cells.deinitialize()
    cells.deallocate()
    slab.deinitialize()
    slab.deallocate()
  }
  func arm(
    _ mode: SignalWaitMode, _ key: UInt64, name: UInt64? = nil,
    to: UInt64? = nil, mask: UInt32 = 9
  ) -> SignalArmResult {
    observers.arm(
      process: 77, source: name ?? source, mask: mask, mode: mode,
      destination: to ?? destination, key: key, table: table, at: 1, ports: &ports)
  }
  func set(_ mask: UInt32, _ time: UInt64) {
    _ = headers[0].updateSignals(clear: .max, set: mask)
    observers.changed(at: time, ports: &ports)
  }
  func take(_ now: UInt64) -> PortPacket? {
    var next: PortOperation?
    let packet = ports.port.take { next = $0 }
    if let next { observers.consumed(next, port: ports.id, at: now, ports: &ports) }
    return packet
  }
}

final class SignalObserverTests: XCTestCase {
  func testArmOrderImmediateLevelEdgesAndBackpressure() {
    let f = ObserverFixture()
    f.set(8, 1)
    XCTAssertEqual(f.arm(.once, 1), .armed)
    XCTAssertEqual(f.take(1)?.result0, 8)
    XCTAssertEqual(f.observers.count, 0)
    XCTAssertEqual(f.arm(.edge, 2), .armed)
    XCTAssertNil(f.take(1))
    XCTAssertEqual(f.arm(.repeating, 3, name: f.duplicate), .armed)
    // The first level delivery cannot overtake the earlier edge.
    XCTAssertNil(f.take(1))
    f.set(9, 2)
    f.set(0, 3)
    f.set(8, 4)
    XCTAssertEqual(f.ports.port.available, 2)
    let edge = f.take(4)!
    XCTAssertEqual([edge.key, edge.result0, UInt64(edge.flags), edge.timestamp], [2, 1, 1, 2])
    let level = f.take(5)!
    XCTAssertEqual([level.key, level.result0, UInt64(level.flags)], [3, 8, 1])
    f.set(0, 6)
    XCTAssertEqual(f.take(6)?.result0, 8)  // coalesced rise during the first unread packet
    XCTAssertEqual(f.take(6)?.key, 3)
    XCTAssertNil(f.take(6))
    f.set(1, 7)
    XCTAssertEqual(f.take(7)?.key, 2)
    XCTAssertEqual(f.take(7)?.key, 3)
    XCTAssertEqual(f.take(8)?.key, 3)  // still asserted after dequeue
    XCTAssertEqual(f.ports.port.available, 1)
  }

  func testDestinationPortRequiresWriteRight() {
    let f = ObserverFixture()
    XCTAssertEqual(f.arm(.once, 1, to: f.zeroDestination), .denied)
    XCTAssertEqual(f.observers.count, 0)
    XCTAssertEqual(f.ports.port.available, 0)
  }

  func testCancellationFollowsOriginalNameAndPortClosureDetaches() {
    let f = ObserverFixture()
    XCTAssertEqual(f.arm(.once, 1, name: f.reduced), .denied)
    XCTAssertEqual(f.arm(.once, 1, name: f.wrong), .invalidHandle)
    XCTAssertEqual(f.arm(.once, 1, name: 0), .invalidHandle)
    XCTAssertEqual(f.arm(.once, 1, to: f.source), .wrongType)
    XCTAssertEqual(f.arm(.once, 1, mask: 0), .invalidArgument)
    XCTAssertEqual(f.arm(.edge, 7), .armed)
    XCTAssertEqual(f.arm(.once, 7, name: f.duplicate), .armed)
    var requests: [PortOperation] = []
    XCTAssertTrue(f.table.close(f.source, retire: { _ in XCTFail() }))
    XCTAssertEqual(
      f.ports.port.cancel(owner: .init(process: 77, name: f.source)!) { requests.append($0) }, 1)
    let op = requests[0]
    XCTAssertEqual(f.ports.port.source(of: op), f.headers[0].koid)
    f.observers.cancelled(op, port: f.ports.id + 1, at: 2, ports: &f.ports)
    XCTAssertEqual(f.observers.count, 2)
    f.observers.cancelled(op, port: f.ports.id, at: 3, ports: &f.ports)
    XCTAssertEqual(f.take(3)?.error, 26)
    f.set(8, 4)
    XCTAssertEqual(f.take(4)?.result0, 8)
    XCTAssertNil(f.ports.port.source(of: op))
    XCTAssertEqual(f.arm(.edge, 9, name: f.duplicate), .armed)
    f.ports.port.close { id, token in
      XCTAssertEqual(id, f.headers[0].koid)
      f.observers.portClosed(token, port: f.ports.id)
    }
    XCTAssertEqual(f.observers.count, 0)
    XCTAssertNil(f.take(5))
  }

  func testDestroyFinishesEveryArmedObserverOnce() {
    let f = ObserverFixture()
    for i in 0..<4 { XCTAssertEqual(f.arm(.edge, UInt64(i)), .armed) }
    XCTAssertEqual(f.arm(.once, 4), .limit)
    f.observers.destroy(at: 40, ports: &f.ports)
    XCTAssertEqual(f.observers.count, 0)
    for i in 0..<4 {
      let p = f.take(40)!
      XCTAssertEqual([p.key, UInt64(p.error), p.timestamp], [UInt64(i), 26, 40])
    }
    XCTAssertNil(f.take(41))
  }

  func testRingArmUsesImplicitDestinationPortAndDeliversImmediateLevel() {
    let f = ObserverFixture()
    f.set(8, 10)
    let result = f.observers.armInPort(
      process: 77, source: f.source, mask: 9, mode: .repeating, key: 44,
      table: f.table, at: 12, port: f.ports.id, queue: &f.ports.port)
    XCTAssertEqual(result, SignalRingArmResult(status: .armed, wake: 1))
    XCTAssertEqual(f.observers.count, 1)
    guard let packet = f.take(12) else { return XCTFail("immediate ring signal missing") }
    XCTAssertEqual(packet.key, 44)
    XCTAssertEqual(packet.kind, 1)
    XCTAssertEqual(packet.error, 0)
    XCTAssertEqual(packet.result0, 8)
    XCTAssertEqual(packet.flags, 1)
    XCTAssertEqual(packet.timestamp, 12)
    // Rearming after the consumer acknowledges the MORE packet evaluates the
    // still-asserted level, exactly as the handle-based waitAsync path does.
    XCTAssertEqual(f.take(12)?.key, 44)
  }

  /// Rearming or cancelling one observer must not scan observers armed by
  /// unrelated waits on the same object. The target is re-armed after the
  /// decoys in every iteration, so the old FIFO search would become steadily
  /// more expensive as decoys accumulate; direct operation attachments do not.
  func testObserverCallbackCostDoesNotGrowWithUnrelatedObservers() {
    let f = ObserverFixture(observerCapacity: 192, portCapacity: 400)
    let stages = [0, 64, 128]
    let rounds = 3
    let iterations = 30
    let targetPort = ObserverPort(.max, capacity: 16)
    var bothPorts = ObserverPortPair(main: f.ports, target: targetPort)
    var stageTimes: [UInt64] = []
    var nextKey: UInt64 = 1
    var failures = 0
    for decoys in stages {
      while f.observers.count < decoys {
        if f.arm(.edge, nextKey) != .armed { failures &+= 1 }
        nextKey &+= 1
      }
      var best = UInt64.max
      for _ in 0..<rounds {
        let start = observerNanoseconds()
        for iteration in 0..<iterations {
          let key = nextKey
          nextKey &+= 1
          let armed = f.observers.armInPort(
            process: 77, source: f.source, mask: 9, mode: .edge, key: key,
            table: f.table, at: 1, port: targetPort.id, queue: &targetPort.port)
          if armed.status != .armed { failures &+= 1 }
          var operations: [PortOperation] = []
          let cancelled = targetPort.port.cancel(key: key) { operations.append($0) }
          if cancelled != 1 || operations.count != 1 { failures &+= 1 }
          if let operation = operations.first {
            f.observers.cancelled(
              operation, port: targetPort.id, at: UInt64(iteration + 1), ports: &bothPorts)
          }
          if targetPort.port.take()?.error != 26 { failures &+= 1 }
        }
        best = min(best, observerNanoseconds() - start)
      }
      stageTimes.append(best)
    }
    XCTAssertEqual(failures, 0)
    XCTAssertEqual(stageTimes.count, stages.count)
    print("observer cancellation stage times (best ns per \(iterations)): \(stageTimes)")
    if let first = stageTimes.first, let last = stageTimes.last {
      XCTAssertLessThanOrEqual(
        last, first * 3,
        "observer cancellation cost grew from \(first) to \(last) ns as unrelated observers accumulated")
    }
  }

  func testRingArmKeepsSourceValidationAndOneShotConsumption() {
    let f = ObserverFixture()
    for (name, status): (UInt64, SignalArmResult) in [
      (f.reduced, .denied), (f.wrong, .invalidHandle), (0, .invalidHandle),
    ] {
      let result = f.observers.armInPort(
        process: 77, source: name, mask: 8, mode: .once, key: 1,
        table: f.table, at: 1, port: f.ports.id, queue: &f.ports.port)
      XCTAssertEqual(result.status, status)
    }
    XCTAssertEqual(f.observers.count, 0)
    f.set(8, 2)
    let result = f.observers.armInPort(
      process: 77, source: f.source, mask: 8, mode: .once, key: 45,
      table: f.table, at: 3, port: f.ports.id, queue: &f.ports.port)
    XCTAssertEqual(result, SignalRingArmResult(status: .armed, wake: 1))
    XCTAssertEqual(f.observers.count, 0)
    guard let packet = f.take(3) else { return XCTFail("one-shot ring signal missing") }
    XCTAssertEqual([packet.key, packet.result0, UInt64(packet.flags)], [45, 8, 0])
    XCTAssertNil(f.take(4))
  }
}
