import TarwinIPC
import TarwinIPCChannels
import TarwinObject
import XCTest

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
  let objects = UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: capacity)
  slots.initialize(repeating: ServiceBindingSlot())
  let result = try {
    var table = ServiceBindingTable(slots: slots, objects: objects)!
    return try body(&table)
  }()
  slots.deinitialize()
  slots.deallocate()
  // Live objects are owned and deinitialized by ServiceBindingTable.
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
}
