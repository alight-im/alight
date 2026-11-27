import TarwinIPC
import TarwinIPCChannels
import TarwinObject
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func bindingLookupNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_MONOTONIC, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

/// Best-of repeated lookup batches. The checksum makes every result live;
/// only the best batch is compared so host scheduling noise cannot make a
/// fixed hash-chain lookup look like slot-order growth.
private func measureBindingLookup(
  table: borrowing ServiceBindingTable, endpoint: UInt64,
  pair: borrowing ChannelPair, end: ChannelEnd, iterations: Int = 2_048
) -> (best: UInt64, checksum: UInt64) {
  var best = UInt64.max
  var checksum: UInt64 = 0
  for _ in 0..<9 {
    let start = bindingLookupNanoseconds()
    for _ in 0..<iterations {
      if let service = table.binding(endpoint: endpoint, pair: pair, end: end) {
        checksum &+= service.service
      }
    }
    best = min(best, bindingLookupNanoseconds() - start)
  }
  return (best, checksum)
}

private final class ServiceBindingChannelFixture {
  let heads = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 2)
  let lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 2)
  let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 2, alignment: 8)
  let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: 128)
  var pair: ChannelPair

  init(source: borrowing KoidSource) {
    for index in 0..<2 {
      (heads + index).initialize(
        to: ObjectHeader(source: source, ownerJob: 1, kind: TarwinKind.channel, maximumRights: 15)!)
    }
    lengths.initialize(repeating: ChannelSize())
    let lengths = self.lengths
    let payload = self.payload
    let grants = self.grants
    func queue(_ index: Int) -> ChannelQueue {
      ChannelQueue(
        lengths: .init(start: lengths.baseAddress! + index, count: 1),
        bytes: .init(start: payload.baseAddress! + index, count: 1),
        grants: .init(start: grants.baseAddress! + index * 64, count: 64))!
    }
    pair = ChannelPair(a: .init(heads), b: .init(heads + 1), toA: queue(0), toB: queue(1))!
  }

  deinit {
    pair.close(.a, retire: { _ in XCTFail() }, notify: { _ in })
    pair.close(.b, retire: { _ in XCTFail() }, notify: { _ in })
    for index in 0..<2 { XCTAssertEqual((heads + index).pointee.release(), .destroy) }
    heads.deinitialize(count: 2)
    heads.deallocate()
    lengths.deinitialize()
    lengths.deallocate()
    payload.deallocate()
    grants.deallocate()
  }

  func endpoint(_ end: ChannelEnd) -> UInt64 { pair.endpointKoid(end) }
}

private func withServiceBindings<R>(
  capacity: Int, _ body: (inout ServiceBindingTable) throws -> R
) rethrows -> R {
  let slots = UnsafeMutableBufferPointer<ServiceBindingSlot>.allocate(capacity: capacity)
  let objects = UnsafeMutableBufferPointer<ServiceBindingObjectStorage>.allocate(capacity: capacity)
  slots.initialize(repeating: ServiceBindingSlot())
  for index in objects.indices {
    (objects.baseAddress! + index).initialize(to: ServiceBindingObjectStorage())
  }
  let result = try {
    var table = ServiceBindingTable(slots: slots, objects: objects)!
    return try body(&table)
  }()
  slots.deinitialize()
  slots.deallocate()
  // Live object payloads are owned and emptied by ServiceBindingTable.
  objects.deinitialize()
  objects.deallocate()
  return result
}

final class ServiceBindingTests: XCTestCase {
  func testBindCreatesPrivateServiceAndRejectsDuplicateEndpoint() {
    let ids = KoidSource()
    let channel = ServiceBindingChannelFixture(source: ids)
    withServiceBindings(capacity: 2) { table in
      guard case .bound(let service) = table.bind(
        source: ids, ownerJob: 7, pair: channel.pair, end: .b)
      else { return XCTFail("service binding failed") }
      XCTAssertEqual(service.object.pointee.kind, TarwinKind.service)
      XCTAssertEqual(service.object.pointee.maximumRights, 0)
      XCTAssertEqual(service.object.pointee.ownerJob, 7)
      XCTAssertEqual(service.endpoint, channel.endpoint(.b))
      XCTAssertTrue(service.bound(to: channel.pair))
      XCTAssertEqual(table.count, 1)
      XCTAssertEqual(
        table.binding(endpoint: service.endpoint, pair: channel.pair, end: .b)?.service,
        service.service)
      XCTAssertNil(table.binding(endpoint: service.endpoint, pair: channel.pair, end: .a))
      guard case .duplicate = table.bind(
        source: ids, ownerJob: 7, pair: channel.pair, end: .b)
      else { return XCTFail("duplicate endpoint binding was accepted") }
      XCTAssertEqual(table.count, 1)
    }
  }

  func testOppositeEndsMayServeIndependentlyAndWrongPairCannotResolve() {
    let ids = KoidSource()
    let channel = ServiceBindingChannelFixture(source: ids)
    let other = ServiceBindingChannelFixture(source: ids)
    withServiceBindings(capacity: 2) { table in
      guard case .bound(let serviceA) = table.bind(
        source: ids, ownerJob: 7, pair: channel.pair, end: .a),
        case .bound(let serviceB) = table.bind(
          source: ids, ownerJob: 7, pair: channel.pair, end: .b)
      else { return XCTFail("dual-end service binding failed") }
      XCTAssertNotEqual(serviceA.service, serviceB.service)
      XCTAssertEqual(table.count, 2)
      XCTAssertNil(table.binding(endpoint: channel.endpoint(.a), pair: other.pair, end: .a))
      XCTAssertNil(table.binding(endpoint: channel.endpoint(.a), pair: channel.pair, end: .b))
    }
  }

  func testCapacityIsBounded() {
    let ids = KoidSource()
    let first = ServiceBindingChannelFixture(source: ids)
    let second = ServiceBindingChannelFixture(source: ids)
    withServiceBindings(capacity: 1) { table in
      guard case .bound = table.bind(source: ids, ownerJob: 7, pair: first.pair, end: .b)
      else { return XCTFail("first service binding failed") }
      guard case .noSpace = table.bind(source: ids, ownerJob: 7, pair: second.pair, end: .b)
      else { return XCTFail("binding beyond fixed capacity was accepted") }
      XCTAssertEqual(table.count, 1)
    }
  }

  func testUnbindDestroysBindingAndAllowsReuse() {
    let ids = KoidSource()
    let channel = ServiceBindingChannelFixture(source: ids)
    withServiceBindings(capacity: 1) { table in
      guard case .bound(let first) = table.bind(
        source: ids, ownerJob: 7, pair: channel.pair, end: .b)
      else { return XCTFail("service binding failed") }
      let firstService = first.service
      XCTAssertEqual(table.unbind(endpoint: first.endpoint), .unbound(service: firstService))
      XCTAssertEqual(table.count, 0)
      XCTAssertNil(table.binding(endpoint: first.endpoint, pair: channel.pair, end: .b))
      XCTAssertEqual(table.unbind(endpoint: first.endpoint), .notFound)
      guard case .bound(let second) = table.bind(
        source: ids, ownerJob: 7, pair: channel.pair, end: .b)
      else { return XCTFail("service slot was not reusable") }
      XCTAssertNotEqual(firstService, second.service)
      XCTAssertEqual(table.unbindPair(channel.pair), 1)
      XCTAssertEqual(table.count, 0)
    }
  }

  func testUnbindPairRemovesBothEnds() {
    let ids = KoidSource()
    let channel = ServiceBindingChannelFixture(source: ids)
    withServiceBindings(capacity: 2) { table in
      guard case .bound = table.bind(source: ids, ownerJob: 7, pair: channel.pair, end: .a),
        case .bound = table.bind(source: ids, ownerJob: 7, pair: channel.pair, end: .b)
      else { return XCTFail("dual-end service binding failed") }
      XCTAssertEqual(table.unbindPair(channel.pair), 2)
      XCTAssertEqual(table.count, 0)
      XCTAssertEqual(table.unbindPair(channel.pair), 0)
    }
  }

  func testHashChainsUnlinkAndReuseSlotsExactly() {
    let ids = KoidSource()
    let channels = (0..<24).map { _ in ServiceBindingChannelFixture(source: ids) }
    withServiceBindings(capacity: 24) { table in
      var endpoints: [UInt64] = []
      for channel in channels {
        guard case .bound(let service) = table.bind(
          source: ids, ownerJob: 7, pair: channel.pair, end: .b)
        else { return XCTFail("service binding failed") }
        endpoints.append(service.endpoint)
      }
      XCTAssertEqual(table.count, 24)
      for index in stride(from: 1, to: endpoints.count, by: 2) {
        guard case .unbound = table.unbind(endpoint: endpoints[index]) else {
          return XCTFail("live binding did not unbind")
        }
      }
      XCTAssertEqual(table.count, 12)
      for index in endpoints.indices {
        let found = table.binding(endpoint: endpoints[index], pair: channels[index].pair, end: .b)
        if index.isMultiple(of: 2) { XCTAssertNotNil(found) } else { XCTAssertNil(found) }
      }
      for index in stride(from: 1, to: endpoints.count, by: 2) {
        guard case .bound = table.bind(
          source: ids, ownerJob: 7, pair: channels[index].pair, end: .b)
        else { return XCTFail("unbound service slot was not reusable") }
      }
      XCTAssertEqual(table.count, 24)
      for index in endpoints.indices {
        XCTAssertNotNil(
          table.binding(endpoint: endpoints[index], pair: channels[index].pair, end: .b))
      }
    }
  }

  /// Repository performance rule: resolving a Service binding must not cost
  /// more because unrelated bindings occupy lower slots. The two targets are
  /// the 32nd and 256th bindings; a slot-order scan is roughly eight times as
  /// much work for the late target, while the exact hash chain is fixed.
  func testLookupCostDoesNotGrowWithBindingPosition() {
    let ids = KoidSource()
    let capacity = 256
    let channels = (0..<capacity).map { _ in ServiceBindingChannelFixture(source: ids) }
    withServiceBindings(capacity: capacity) { table in
      var endpoints = [UInt64](repeating: 0, count: capacity)
      for index in 0..<32 {
        guard case .bound(let service) = table.bind(
          source: ids, ownerJob: 7, pair: channels[index].pair, end: .b)
        else { return XCTFail("early service binding failed") }
        endpoints[index] = service.endpoint
      }
      let early = measureBindingLookup(
        table: table, endpoint: endpoints[31], pair: channels[31].pair, end: .b)
      for index in 32..<capacity {
        guard case .bound(let service) = table.bind(
          source: ids, ownerJob: 7, pair: channels[index].pair, end: .b)
        else { return XCTFail("late service binding failed") }
        endpoints[index] = service.endpoint
      }
      let late = measureBindingLookup(
        table: table, endpoint: endpoints[capacity - 1], pair: channels[capacity - 1].pair, end: .b)
      XCTAssertNotEqual(early.checksum, 0)
      XCTAssertNotEqual(late.checksum, 0)
      print(
        "service-binding lookup best batches: position 32 \(early.best) ns, "
          + "position 256 \(late.best) ns")
      XCTAssertLessThan(
        late.best, max(early.best * 3, 1),
        "binding lookup grew from \(early.best) ns at position 32 to \(late.best) ns at position 256")
    }
  }
}
