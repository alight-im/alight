import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// Fixed endpoint-option records (decisions NET-143 and NET-146). The
/// oracle shape is the collection of dictionaries and sets the worker used
/// before integration: replacement is complete-record atomic, presence is
/// exact even for zero and false, and owner memory never grows with repeated
/// mutation of the same endpoint.
final class EndpointOptionStateTableTests: XCTestCase {
  private func withTable<R>(
    capacity: Int, _ body: (EndpointOptionStateTable, UnsafeMutableBufferPointer<UInt64>) -> R
  ) -> R {
    var words = [UInt64](
      repeating: 0xdead_beef, count: EndpointOptionStateTable.storageWords(capacity: capacity)!)
    return words.withUnsafeMutableBufferPointer { storage in
      body(EndpointOptionStateTable(formatting: storage, capacity: capacity)!, storage)
    }
  }

  private func fullState(interface: InterfaceName?) -> EndpointOptionState {
    EndpointOptionState(
      pendingTcp: EndpointPendingTcpOptions(
        noDelay: false,
        keepAlive: EndpointPendingKeepAlive(
          idle: 0xffff_ffff_ffff_fffe, interval: 50, count: UInt64(bitPattern: Int64(-1))),
        userTimeout: 0,
        tcpFastOpen: false),
      keepAliveParameters: EndpointKeepAliveParameters(
        idle: 0xffff_fffe, interval: 10, count: 3, enabled: false),
      broadcast: true,
      dscp: 0,
      hopLimit: 0,
      receiveTimestamps: true,
      lingerSeconds: 0,
      bindToInterface: interface,
      streamReceiveBuffer: 0,
      streamSendBuffer: 1 << 20,
      datagramReceiveBuffer: 7,
      datagramSendBuffer: 0,
      rawReceiveBuffer: 65_536,
      receiveErrorQueue: true)
  }

  func testCompleteStateRoundTripsExactlyThroughAttach() {
    withTable(capacity: 2) { table, storage in
      let interface = InterfaceName([UInt8]("en0".utf8))
      let state = fullState(interface: interface)
      XCTAssertTrue(table.set(state, for: 42))
      XCTAssertEqual(table.state(of: 42), state)
      let attached = EndpointOptionStateTable(attaching: storage)
      XCTAssertNotNil(attached)
      XCTAssertEqual(attached?.state(of: 42), state)
      XCTAssertEqual(attached?.count, 1)
    }
  }

  func testCapacityReplacementRemovalAndCanonicalEmptyRecord() {
    withTable(capacity: 2) { table, _ in
      var first = EndpointOptionState()
      first.broadcast = true
      var second = EndpointOptionState()
      second.dscp = 46
      var third = EndpointOptionState()
      third.hopLimit = 64
      XCTAssertTrue(table.set(first, for: 1))
      XCTAssertTrue(table.set(second, for: 2))
      XCTAssertFalse(table.set(third, for: 3), "a third distinct endpoint cannot fit two records")
      first.hopLimit = 32
      XCTAssertTrue(table.set(first, for: 1), "replacement reuses the endpoint's fixed record")
      XCTAssertEqual(table.state(of: 1), first)
      XCTAssertEqual(table.count, 2)

      first.hopLimit = nil
      first.broadcast = false
      XCTAssertTrue(first.isEmpty)
      table[1] = first.isEmpty ? nil : first
      XCTAssertNil(table.state(of: 1))
      XCTAssertEqual(table.count, 1)
      XCTAssertTrue(table.set(third, for: 3), "removal returns its record to owner capacity")
      XCTAssertEqual(table.state(of: 3), third)
    }
  }

  func testMovePreservesEveryRecordAndLeavesSourceEmpty() {
    withTable(capacity: 3) { source, _ in
      let first = fullState(interface: nil)
      var second = EndpointOptionState(
        streamReceiveBuffer: 4096, datagramReceiveBuffer: 2048)
      second.receiveTimestamps = true
      XCTAssertTrue(source.set(first, for: 10))
      XCTAssertTrue(source.set(second, for: 20))
      var largerWords = [UInt64](
        repeating: 0, count: EndpointOptionStateTable.storageWords(capacity: 4)!)
      largerWords.withUnsafeMutableBufferPointer { storage in
        let destination = EndpointOptionStateTable(formatting: storage, capacity: 4)!
        XCTAssertTrue(source.move(into: destination))
        XCTAssertEqual(source.count, 0)
        XCTAssertEqual(destination.state(of: 10), first)
        XCTAssertEqual(destination.state(of: 20), second)
      }
    }
  }

  func testChurnAgreesWithDictionaryOracle() {
    let capacity = 16
    withTable(capacity: capacity) { table, _ in
      var oracle: [UInt64: EndpointOptionState] = [:]
      var state: UInt64 = 0x9e37_79b9_7f4a_7c15
      func random() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state >> 33
      }
      for _ in 0..<10_000 {
        let key = random() % 24
        switch random() % 4 {
        case 0, 1:
          if oracle[key] != nil || oracle.count < capacity {
            var value = EndpointOptionState()
            value.dscp = UInt8(truncatingIfNeeded: random())
            value.hopLimit = UInt8(truncatingIfNeeded: random())
            value.streamSendBuffer = UInt32(truncatingIfNeeded: random())
            value.pendingTcp.userTimeout = random()
            oracle[key] = value
            XCTAssertTrue(table.set(value, for: key))
          } else {
            var value = EndpointOptionState()
            value.broadcast = true
            XCTAssertFalse(table.set(value, for: key))
          }
        case 2:
          XCTAssertEqual(table.remove(key), oracle.removeValue(forKey: key) != nil)
        default:
          XCTAssertEqual(table.state(of: key), oracle[key])
        }
        XCTAssertEqual(table.count, oracle.count)
      }
      for key in 0..<UInt64(24) {
        XCTAssertEqual(table.state(of: key), oracle[key])
      }
    }
  }
}

/// Worker integration coverage for the fixed option records: inheritance
/// and lifecycle behavior must remain exactly the endpoint semantics the
/// dictionary-backed worker exposed.
final class EndpointOptionStateWorkerTests: XCTestCase {
  func testAcceptedStreamInheritsListenerBufferTemplate() {
    let worker = NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) })
    XCTAssertTrue(worker.createEndpoint(koid: 60))
    XCTAssertTrue(worker.setStreamBuffer(60, receive: true, bytes: 8192))
    XCTAssertTrue(worker.setStreamBuffer(60, receive: false, bytes: 4096))
    XCTAssertNil(
      worker.listenEndpoint(
        60, local: [192, 0, 2, 2], port: 80, backlog: 4, receiveBytes: 4096,
        entitlements: NetWorker.networkServer))

    let clientPath = TcpPath(
      local: [192, 0, 2, 1], remote: [192, 0, 2, 2], localPort: 40_000,
      remotePort: 80, mtu: 1500)!
    worker.deliver(clientPath.encode(500, 0, 2, 4096, [], []))
    worker.runPass(at: 1)
    guard let synAckFrame = worker.drainDriver().first,
      let synAck = tcpSegment(synAckFrame.bytes)
    else { return XCTFail("listener emitted no SYN/ACK") }
    worker.deliver(clientPath.encode(501, synAck.sequence &+ 1, 16, 4096, [], []))
    worker.runPass(at: 2)
    guard case .listener(let listener)? = worker.binding(of: 60),
      let connection = worker.takePromotion(forListener: listener)
    else { return XCTFail("handshake did not promote") }

    XCTAssertTrue(worker.createEndpoint(koid: 61))
    worker.rebindStream(61, connection: connection, inheritingFrom: 60)
    XCTAssertEqual(worker.streamBuffer(61, receive: true), 8192)
    XCTAssertEqual(worker.streamBuffer(61, receive: false), 4096)

    XCTAssertTrue(worker.setStreamBuffer(60, receive: false, bytes: 8192))
    XCTAssertEqual(worker.streamBuffer(61, receive: false), 4096,
      "inheritance is a one-time copy, not a live listener reference")
    worker.destroyEndpoint(koid: 61)
    XCTAssertNil(worker.streamBuffer(61, receive: false))
  }
}
