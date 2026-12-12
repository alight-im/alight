import TarwinNetIPv6
import TarwinNetWire
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class TxBridgeTests: XCTestCase {
  private func withBridge(
    slots: Int = 4,
    slotBytes: Int = 2048,
    packets: Int = 8,
    flows: Int = 4,
    _ body: (inout TxBridge) -> Void
  ) {
    let packetStorage = UnsafeMutableBufferPointer<TxSlot>.allocate(capacity: packets)
    let flowStorage = UnsafeMutableBufferPointer<TxFlow>.allocate(capacity: flows)
    let pool = UnsafeMutableRawBufferPointer.allocate(byteCount: slots * slotBytes, alignment: 4096)
    let free = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: slots)
    packetStorage.initialize(repeating: TxSlot())
    flowStorage.initialize(repeating: TxFlow())
    free.initialize(repeating: 0)
    defer {
      packetStorage.deinitialize()
      packetStorage.deallocate()
      flowStorage.deinitialize()
      flowStorage.deallocate()
      pool.deallocate()
      free.deinitialize()
      free.deallocate()
    }
    guard let pinWords = TxPinTable.storageWords(capacity: packets) else {
      return XCTFail("transmit pin storage was refused")
    }
    var words = [UInt64](repeating: 0, count: pinWords)
    words.withUnsafeMutableBufferPointer { storage in
      guard var bridge = TxBridge(
        packets: packetStorage, flows: flowStorage, pool: pool, slots: slots,
        slotBytes: slotBytes, freeSlotStorage: free, pinStorage: storage)
      else {
        return XCTFail("transmit bridge formatting was refused")
      }
      body(&bridge)
    }
  }

  private func publishCopy(
    _ bridge: inout TxBridge, _ bytes: [UInt8], flow: UInt64, notBefore: UInt64 = 0,
    background: Bool = false, tcpSegmentSize: UInt32 = 0, offloads: UInt32 = 0,
    segmentSize: UInt32 = 0, vlanTag: UInt16 = 0
  ) -> Bool {
    bytes.withUnsafeBytes {
      bridge.publishCopy(
        process: 100, flow: flow, bytes: PacketBytes($0), notBefore: notBefore,
        background: background, tcpSegmentSize: tcpSegmentSize,
        offloads: offloads, segmentSize: segmentSize, vlanTag: vlanTag)
    }
  }

  func testCopyPublishDrainRoundtripAndDeparture() {
    withBridge { bridge in
      let payload = [UInt8](repeating: 0xa5, count: 100)
      XCTAssertTrue(publishCopy(&bridge, payload, flow: 1, notBefore: 50))
      XCTAssertEqual(bridge.nextDeparture(), 50)
      XCTAssertEqual(
        bridge.drain(at: 49, congested: false) { _, _, _, _, _ in true }, 0)
      var out: [[UInt8]] = []
      XCTAssertEqual(
        bridge.drain(at: 50, congested: false) { bytes, _, _, _, _ in
          out.append(Array(bytes))
          return true
        }, 1)
      XCTAssertEqual(out, [payload])
      XCTAssertNil(bridge.nextDeparture())
    }
  }

  func testCopyPoolFullIsBackpressureAndCompletionReusesTheSlot() {
    withBridge(slots: 1) { bridge in
      XCTAssertTrue(publishCopy(&bridge, [1], flow: 1))
      XCTAssertFalse(publishCopy(&bridge, [2], flow: 1))
      XCTAssertEqual(bridge.drain(at: 0, congested: false) { _, _, _, _, _ in true }, 1)
      XCTAssertTrue(publishCopy(&bridge, [2], flow: 1))
      var out: [UInt8] = []
      XCTAssertEqual(
        bridge.drain(at: 0, congested: false) { bytes, _, _, _, _ in
          out = Array(bytes)
          return true
        }, 1)
      XCTAssertEqual(out, [2])
    }
  }

  func testDrainSuppliesTheExactOffloadMetadata() {
    withBridge { bridge in
      XCTAssertTrue(
        publishCopy(
          &bridge, [1, 2, 3], flow: 1, offloads: netFrameOffloadVlan | 2, segmentSize: 1460,
          vlanTag: 0xa064))
      var copyMetadata: (offloads: UInt32, segmentSize: UInt32, vlanTag: UInt16)?
      XCTAssertEqual(
        bridge.drain(at: 0, congested: false) { _, _, offloads, segmentSize, vlanTag in
          copyMetadata = (offloads, segmentSize, vlanTag)
          return true
        }, 1)
      XCTAssertEqual(copyMetadata?.offloads, netFrameOffloadVlan | 2)
      XCTAssertEqual(copyMetadata?.segmentSize, 1460)
      XCTAssertEqual(copyMetadata?.vlanTag, 0xa064)

      let packet = TxPacket(
        process: 100, flow: 2, memory: 7, offset: 4096, bytes: 100,
        notBefore: 0, background: false, offloads: netFrameOffloadVlan | 1, segmentSize: 0,
        scatterVectors: 2, vlanTag: 0x2065)
      XCTAssertTrue(bridge.publishReferenced(packet, pin: 77))
      let vectors = [NetDmaVector(address: 0x1000, bytes: 40), NetDmaVector(address: 0x2000, bytes: 60)]
      var scatterMetadata: (offloads: UInt32, segmentSize: UInt32, vlanTag: UInt16)?
      vectors.withUnsafeBufferPointer { list in
        XCTAssertEqual(
          bridge.drainScatter(
            at: 0, congested: false, withVectors: { _, use in use(list) },
            transmit: { _, _, offloads, segmentSize, vlanTag in
              scatterMetadata = (offloads, segmentSize, vlanTag)
              return true
            }), 1)
      }
      XCTAssertEqual(scatterMetadata?.offloads, netFrameOffloadVlan | 1)
      XCTAssertEqual(scatterMetadata?.segmentSize, 0)
      XCTAssertEqual(scatterMetadata?.vlanTag, 0x2065)
    }
  }

  func testReferencedContiguousPacketUsesNoPoolAndReleasesOnce() {
    withBridge(slots: 2) { bridge in
      let payload = [UInt8](repeating: 0x5a, count: 100)
      let pinned = UnsafeMutableRawBufferPointer.allocate(byteCount: payload.count, alignment: 1)
      defer { pinned.deallocate() }
      payload.withUnsafeBytes { pinned.copyMemory(from: $0) }
      let packet = TxPacket(
        process: 100, flow: 1, memory: 7, offset: 4096, bytes: UInt32(payload.count),
        notBefore: 0, background: false)
      XCTAssertTrue(bridge.publishReferenced(packet, pin: 42))
      XCTAssertFalse(bridge.publishReferenced(packet, pin: 42))
      XCTAssertTrue(publishCopy(&bridge, [1], flow: 2))
      XCTAssertTrue(publishCopy(&bridge, [2], flow: 3))

      var sawReferencedMemory = false
      var released: [(UInt64, TxDisposition)] = []
      let sent = bridge.drain(
        at: 0, congested: false,
        read: { pin in pin == 42 ? UnsafeRawBufferPointer(pinned) : nil },
        release: { pin, disposition in released.append((pin, disposition)) }
      ) { bytes, _, _, _, _ in
        if bytes.count == payload.count && bytes.baseAddress == UnsafeRawBufferPointer(pinned).baseAddress {
          sawReferencedMemory = true
        }
        return true
      }
      XCTAssertEqual(sent, 3)
      XCTAssertTrue(sawReferencedMemory)
      XCTAssertEqual(released.count, 1)
      XCTAssertEqual(released.first?.0, 42)
      XCTAssertEqual(released.first?.1, .transmitted)
    }
  }

  func testScatterVectorsAreValidatedBeforeTransmission() {
    withBridge { bridge in
      let packet = TxPacket(
        process: 100, flow: 1, memory: 7, offset: 4096, bytes: 100,
        notBefore: 0, background: false, scatterVectors: 2)
      XCTAssertTrue(bridge.publishReferenced(packet, pin: 77))
      let good = [NetDmaVector(address: 0x1000, bytes: 40), NetDmaVector(address: 0x2000, bytes: 60)]
      let bad = [NetDmaVector(address: 0x1000, bytes: 40), NetDmaVector(address: 0x2000, bytes: 59)]
      bad.withUnsafeBufferPointer { vectors in
        XCTAssertEqual(
          bridge.drainScatter(
            at: 0, congested: false,
            withVectors: { _, use in use(vectors) },
            transmit: { _, _, _, _, _ in true }),
          0)
      }
      var released: [UInt64] = []
      var transmitted = 0
      good.withUnsafeBufferPointer { vectors in
        XCTAssertEqual(
          bridge.drainScatter(
            at: 0, congested: false,
            withVectors: { _, use in use(vectors) },
            release: { pin, _ in released.append(pin) },
            transmit: { given, flow, _, _, _ in
              transmitted += given.reduce(0) { $0 + Int($1.bytes) }
              XCTAssertEqual(flow, 1)
              return true
            }),
          1)
      }
      XCTAssertEqual(transmitted, 100)
      XCTAssertEqual(released, [77])
    }
  }

  func testRemovalReportsEveryOutstandingReferencedPin() {
    withBridge { bridge in
      for pin: UInt64 in [42, 43] {
        let packet = TxPacket(
          process: 100, flow: pin, memory: 7, offset: 4096, bytes: 100,
          notBefore: 0, background: false)
        XCTAssertTrue(bridge.publishReferenced(packet, pin: pin))
      }
      bridge.stop()
      var released: [(UInt64, TxDisposition)] = []
      XCTAssertTrue(
        bridge.recover(removed: true, drainOldDomain: { true }) { pin, disposition in
          released.append((pin, disposition))
        })
      XCTAssertEqual(released.count, 2)
      XCTAssertEqual(Set(released.map(\.0)), [42, 43])
      XCTAssertEqual(Set(released.map(\.1)), [.deviceRemoved])
    }
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Publish/dispatch completion goes through keyed indexes and a bounded
  /// free-slot stack. Packets waiting for a future departure must not make
  /// the due fast path proportionally slower.
  func testDueCopyCostDoesNotGrowWithFutureQueuedPackets() {
    func measure(capacity: Int, unrelated: Int) -> Double {
      var result = 0.0
      withBridge(slots: 1, packets: capacity, flows: capacity) { bridge in
        for index in 0..<unrelated {
          let flow = UInt64(index + 1)
          XCTAssertTrue(
            bridge.publishReferenced(
              TxPacket(
                process: 100, flow: flow, memory: 7, offset: 4096, bytes: 64,
                notBefore: UInt64.max / 2, background: false),
              pin: flow))
        }
        let rounds = 5_000
        var best = UInt64.max
        var failures = 0
        for round in 0..<4 {
          let start = Self.nanoseconds()
          for iteration in 0..<rounds {
            let flow = UInt64(1_000_000 + iteration + round)
            if !publishCopy(&bridge, [UInt8(iteration & 0xff)], flow: flow) { failures += 1 }
            if bridge.drain(at: 0, congested: false, transmit: { _, _, _, _, _ in true }) != 1 {
              failures += 1
            }
          }
          best = min(best, Self.nanoseconds() - start)
        }
        XCTAssertEqual(failures, 0)
        result = Double(best) / Double(rounds)
      }
      return result
    }
    let small = measure(capacity: 32, unrelated: 12)
    let large = measure(capacity: 2048, unrelated: 1024)
    print("TxBridge due copy ns: 12 queued \(small), 1024 queued \(large)")
    XCTAssertLessThanOrEqual(large, small * 3 + 100)
  }

  func testTcpSegmentationFairnessChargesExpandedWireHeaders() {
    withBridge(slotBytes: 4096) { bridge in
      let path = TcpPath(
        local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
        mtu: 1500)!
      let superframe = path.encode(
        100, 700, 0x18, 60_000, [], [UInt8](repeating: 1, count: 1461),
        segmentedChecksumSeed: true)
      XCTAssertTrue(
        publishCopy(
          &bridge, superframe, flow: 1, tcpSegmentSize: 1460, offloads: 2, segmentSize: 1460))
      XCTAssertTrue(publishCopy(&bridge, [UInt8](repeating: 2, count: 1520), flow: 2))
      var order: [UInt64] = []
      XCTAssertEqual(
        bridge.drain(at: 0, congested: false) { _, flow, _, _, _ in
          order.append(flow)
          return true
        }, 2)
      XCTAssertEqual(order, [2, 1])
    }
  }
}
