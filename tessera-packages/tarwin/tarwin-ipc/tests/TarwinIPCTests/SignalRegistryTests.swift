import TarwinIPC
import TarwinIPCObservers
import TarwinObject
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private final class RegistryPort: SignalPorts {
  let id: UInt64
  let slab: UnsafeMutableBufferPointer<PortSlot>
  var port: CompletionPort
  var wakes = 0
  init(_ id: UInt64) {
    self.id = id
    slab = .allocate(capacity: 8)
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
  func wake(port: UInt64, count: Int) { wakes += count }
}

private final class RegistryFixture {
  static let capacity = 2
  let headers = UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: 3)
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 6)
  let slots = UnsafeMutableBufferPointer<ObserverSlot>.allocate(
    capacity: capacity * SignalRegistry.observerSlotsPerObject)
  let entries = UnsafeMutableBufferPointer<SignalRegistry.Entry>.allocate(capacity: capacity)
  let observerStorage = UnsafeMutableBufferPointer<SignalObserverStorage>.allocate(capacity: capacity)
  var table: HandleTable
  var ports: RegistryPort
  let source, source2, destination: UInt64

  func withRegistry<R>(_ body: (inout SignalRegistry) -> R) -> R {
    var registry = SignalRegistry(entries: slots, index: entries, observers: observerStorage)!
    return body(&registry)
  }

  init() {
    let ids = KoidSource()
    for (i, kind) in [TarwinKind.event, TarwinKind.port, TarwinKind.event].enumerated() {
      let maximumRights: UInt64 = kind == TarwinKind.port ? 139 : 129
      (headers.baseAddress! + i).initialize(
        to: ObjectHeader(source: ids, ownerJob: 1, kind: kind, maximumRights: maximumRights)!)
    }
    slots.initialize(repeating: ObserverSlot())
    entries.initialize(repeating: SignalRegistry.Entry())
    for index in observerStorage.indices {
      (observerStorage.baseAddress! + index).initialize(to: SignalObserverStorage())
    }
    table = HandleTable(storage: cells, salt: 1)!
    ports = RegistryPort(headers[1].koid)
    guard case .installed(let a) = table.install(.init(headers.baseAddress!), rights: 129),
      case .installed(let b) = table.install(.init(headers.baseAddress! + 1), rights: 8),
      case .installed(let c) = table.install(.init(headers.baseAddress! + 2), rights: 129)
    else { fatalError() }
    (source, destination, source2) = (a, b, c)
  }
  deinit {
    table.drain { _ in }
    for i in headers.indices { _ = headers[i].release() }
    headers.deinitialize()
    headers.deallocate()
    cells.deinitialize()
    cells.deallocate()
    slots.deinitialize()
    slots.deallocate()
    entries.deinitialize()
    entries.deallocate()
    observerStorage.deinitialize()
    observerStorage.deallocate()
  }

  func arm(_ registry: inout SignalRegistry, _ object: Int, mask: UInt32 = 9) -> SignalArmResult {
    guard let list = registry.vend(for: .init(headers.baseAddress! + object)) else {
      return .limit
    }
    return list.pointee.arm(
      process: 77, source: object == 2 ? source2 : source, mask: mask, mode: .once,
      destination: destination, key: 5, table: table, at: 1, ports: &ports)
  }
}

private final class RegistryScaleFixture {
  let capacity: Int
  let headers: UnsafeMutableBufferPointer<ObjectHeader>
  let slots: UnsafeMutableBufferPointer<ObserverSlot>
  let entries: UnsafeMutableBufferPointer<SignalRegistry.Entry>
  let observerStorage: UnsafeMutableBufferPointer<SignalObserverStorage>
  var registry: SignalRegistry
  var koids: [UInt64] = []

  init(capacity: Int) {
    self.capacity = capacity
    let headers = UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: capacity)
    let slots = UnsafeMutableBufferPointer<ObserverSlot>.allocate(
      capacity: capacity * SignalRegistry.observerSlotsPerObject)
    let entries = UnsafeMutableBufferPointer<SignalRegistry.Entry>.allocate(capacity: capacity)
    let observerStorage = UnsafeMutableBufferPointer<SignalObserverStorage>.allocate(capacity: capacity)
    self.headers = headers
    self.slots = slots
    self.entries = entries
    self.observerStorage = observerStorage
    slots.initialize(repeating: ObserverSlot())
    entries.initialize(repeating: SignalRegistry.Entry())
    for index in observerStorage.indices {
      (observerStorage.baseAddress! + index).initialize(to: SignalObserverStorage())
    }
    let ids = KoidSource()
    for index in 0..<capacity {
      (headers.baseAddress! + index).initialize(
        to: ObjectHeader(source: ids, ownerJob: 1, kind: TarwinKind.event, maximumRights: 129)!)
      koids.append((headers.baseAddress! + index).pointee.koid)
    }
    registry = SignalRegistry(entries: slots, index: entries, observers: observerStorage)!
  }

  deinit {
    for index in 0..<capacity { _ = (headers.baseAddress! + index).pointee.release() }
    headers.deinitialize()
    headers.deallocate()
    slots.deinitialize()
    slots.deallocate()
    entries.deinitialize()
    entries.deallocate()
    observerStorage.deinitialize()
    observerStorage.deallocate()
  }

  func header(_ index: Int) -> UnsafePointer<ObjectHeader> {
    UnsafePointer(headers.baseAddress! + index)
  }

  func destroyAll<Ports: SignalPorts & ~Copyable>(_ ports: inout Ports) {
    for koid in koids { registry.destroy(koid, at: 1, ports: &ports) }
  }
}

private func registryNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_MONOTONIC, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

/// Test mirror of the registry's kernel-controlled KOID mixing. Choosing an
/// early object in a nonempty collision chain proves the measured lookup is
/// exercising the chain rather than only a lone bucket head.
private func registryTestBucket(_ koid: UInt64, count: Int) -> Int {
  var x = koid &+ 0x9e37_79b9_7f4a_7c15
  x = (x ^ (x >> 30)) &* 0xbf58_476d_1ce4_e5b9
  x = (x ^ (x >> 27)) &* 0x94d0_49bb_1331_11eb
  x ^= x >> 31
  return Int(x % UInt64(count))
}

private func collisionHeavyKoid(
  _ koids: [UInt64], candidates: Int, buckets: Int
) -> (koid: UInt64, chain: Int) {
  var histogram = [Int](repeating: 0, count: buckets)
  for koid in koids { histogram[registryTestBucket(koid, count: buckets)] += 1 }
  var best = koids[0]
  var bestChain = 0
  for koid in koids.prefix(candidates) {
    let chain = histogram[registryTestBucket(koid, count: buckets)]
    if chain > bestChain { (best, bestChain) = (koid, chain) }
  }
  return (best, bestChain)
}

final class SignalRegistryTests: XCTestCase {
  func testLazyVendLookupMissAndExhaustion() {
    let f = RegistryFixture()
    defer { withExtendedLifetime(f) {} }
    f.withRegistry { registry in
      // No entry exists before the first arm: a change is a cheap no-op.
      XCTAssertNil(registry.lookup(f.headers[0].koid))
      registry.changed(f.headers[0].koid, at: 2, ports: &f.ports)
      XCTAssertEqual(registry.count, 0)
      // First vend creates; second vend reuses the same slot.
      XCTAssertEqual(f.arm(&registry, 0), .armed)
      XCTAssertEqual(registry.count, 1)
      XCTAssertNotNil(registry.lookup(f.headers[0].koid))
      // Two distinct objects fit; a third distinct object exhausts the slab.
      XCTAssertEqual(f.arm(&registry, 2), .armed)
      XCTAssertEqual(registry.count, 2)
      // The port header is a distinct KOID within this fixture: vend fails.
      XCTAssertNil(registry.vend(for: .init(f.headers.baseAddress! + 1)))
      XCTAssertEqual(registry.count, 2)
    }
  }

  func testRingArmVendsSourceAndAutoReleasesImmediateOneShot() {
    let f = RegistryFixture()
    defer { withExtendedLifetime(f) {} }
    f.withRegistry { registry in
      _ = f.headers[0].updateSignals(clear: .max, set: 1)
      let result = registry.armInPort(
        process: 77, source: f.source, mask: 1, mode: .once, key: 44,
        table: f.table, at: 6, port: f.ports.id, queue: &f.ports.port)
      XCTAssertEqual(result, SignalRingArmResult(status: .armed, wake: 1))
      XCTAssertEqual(registry.count, 0)
      guard let packet = f.ports.port.take() else { return XCTFail("ring wait completion missing") }
      XCTAssertEqual([packet.key, UInt64(packet.kind), packet.result0, packet.timestamp], [44, 1, 1, 6])
      XCTAssertNil(registry.lookup(f.headers[0].koid))
    }
  }

  func testSignalChangeRoutesToWaiterAndAutoReleases() {
    let f = RegistryFixture()
    defer { withExtendedLifetime(f) {} }
    f.withRegistry { registry in
      XCTAssertEqual(f.arm(&registry, 0), .armed)
      // A change asserting no masked bit publishes nothing and keeps the entry.
      _ = f.headers[0].updateSignals(clear: .max, set: 2)
      registry.changed(f.headers[0].koid, at: 5, ports: &f.ports)
      XCTAssertEqual(registry.count, 1)
      XCTAssertNil(f.ports.port.take { _ in })
      // Asserting a masked bit completes the once waiter and auto-releases.
      _ = f.headers[0].updateSignals(clear: .max, set: 1)
      registry.changed(f.headers[0].koid, at: 6, ports: &f.ports)
      XCTAssertEqual(registry.count, 0)
      XCTAssertNil(registry.lookup(f.headers[0].koid))
      var op: PortOperation?
      let packet = f.ports.port.take { op = $0 }
      XCTAssertNotNil(packet)
      XCTAssertEqual(packet?.result0, 1)
      XCTAssertEqual(packet?.key, 5)
      XCTAssertNil(op)
    }
  }

  /// Object signal changes are on every channel/port readiness edge. Lookup
  /// and first-use vending must stay independent of unrelated live objects;
  /// embedded exact-KOID chains plus a free list supply that shape.
  func testRegistryLookupCostDoesNotGrowWithLiveObjects() {
    let capacity = 256
    let perStage = 64
    let iterations = 500
    let fixture = RegistryScaleFixture(capacity: capacity)
    var ports = RegistryPort(1)
    var stageTimes: [UInt64] = []
    var vendTimes: [UInt64] = []
    var failures = 0
    var vended = 0
    let (target, targetChain) = collisionHeavyKoid(
      fixture.koids, candidates: perStage, buckets: capacity)
    XCTAssertGreaterThan(targetChain, 1)
    for _ in 0..<(capacity / perStage) {
      let vendStart = registryNanoseconds()
      for _ in 0..<perStage {
        if fixture.registry.vend(for: fixture.header(vended)) == nil { failures &+= 1 }
        vended &+= 1
      }
      vendTimes.append(registryNanoseconds() - vendStart)
      var best = UInt64.max
      for _ in 0..<3 {
        let start = registryNanoseconds()
        for _ in 0..<iterations {
          if fixture.registry.lookup(target) == nil { failures &+= 1 }
        }
        best = min(best, registryNanoseconds() - start)
      }
      stageTimes.append(best)
    }
    fixture.destroyAll(&ports)
    XCTAssertEqual(fixture.registry.count, 0)
    XCTAssertEqual(failures, 0)
    XCTAssertEqual(stageTimes.count, capacity / perStage)
    guard let first = stageTimes.first, let last = stageTimes.last else { return }
    print("signal-registry lookup/vend batch times: \(stageTimes) / \(vendTimes)")
    XCTAssertLessThanOrEqual(
      last, first * 3,
      "registry lookup cost grew from \(first) to \(last) ns as live objects occupied the slab")
    if let firstVend = vendTimes.first, let lastVend = vendTimes.last {
      XCTAssertLessThanOrEqual(
        lastVend, firstVend * 4,
        "registry vend cost grew from \(firstVend) to \(lastVend) ns as live objects occupied the slab")
    }
  }

  func testDestroyCancelsWaitersAndRecyclesSlot() {
    let f = RegistryFixture()
    defer { withExtendedLifetime(f) {} }
    f.withRegistry { registry in
      XCTAssertEqual(f.arm(&registry, 0), .armed)
      XCTAssertEqual(f.arm(&registry, 2), .armed)
      XCTAssertEqual(registry.count, 2)
      // Destroying object 0 cancels its waiter with a Cancelled completion
      // and frees the slab position while the other object stays live.
      registry.destroy(f.headers[0].koid, at: 9, ports: &f.ports)
      XCTAssertEqual(registry.count, 1)
      XCTAssertNil(registry.lookup(f.headers[0].koid))
      XCTAssertNotNil(registry.lookup(f.headers[2].koid))
      var sawCancel = false
      while let packet = f.ports.port.take(rearm: { _ in }) {
        if packet.error == 26 { sawCancel = true }
      }
      XCTAssertTrue(sawCancel)
      // The freed position is reusable for a new object.
      XCTAssertNotNil(registry.vend(for: .init(f.headers.baseAddress! + 1)))
      XCTAssertEqual(registry.count, 2)
    }
  }
}
