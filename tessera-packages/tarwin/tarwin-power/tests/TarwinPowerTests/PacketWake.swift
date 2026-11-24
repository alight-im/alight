import XCTest

@testable import TarwinPower

/// §26.2: "network packets matching registered wake patterns", on the
/// receive path of a device the kernel matches for.
final class PacketWakeTests: XCTestCase {
  /// An Ethernet frame with the given type and first payload byte.
  private func frame(type: UInt16, first: UInt8, length: Int = 64) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 64)
    bytes[12] = UInt8(type >> 8)
    bytes[13] = UInt8(type & 0xff)
    bytes[14] = first
    return Array(bytes[..<length])
  }

  private func typePattern(_ type: UInt16) throws -> WakePattern {
    try XCTUnwrap(
      WakePattern(
        offset: 12, data: [UInt8(type >> 8), UInt8(type & 0xff)], mask: [0xff, 0xff]))
  }

  private func arm(_ registry: inout WakeSourceRegistry, token: UInt64) -> Bool {
    var scratch = [UInt64](repeating: 0, count: max(registry.count, 1))
    return scratch.withUnsafeMutableBufferPointer { scratch in
      registry.armForSleep(token: token, scratch: scratch, arm: { _, _ in true }, disarm: { _, _ in })
    }
  }

  func testAPacketMatchesOnlyArmedPatternsOfItsOwnDevice() throws {
    try withWakeSources(8) { registry in
      let ipv4 = registry.register(
        owner: 5, device: 100, kind: .networkPattern, pattern: try typePattern(0x0800))
      let other = registry.register(
        owner: 6, device: 200, kind: .networkPattern, pattern: try typePattern(0x86dd))
      XCTAssertNotEqual(ipv4, 0)
      XCTAssertNotEqual(other, 0)
      let packet = frame(type: 0x0800, first: 0x45)

      // Nothing is armed while the machine runs.
      XCTAssertNil(packet.withUnsafeBufferPointer {
        registry.matchPacket(device: 100, token: 9, rawPacket: $0)
      })
      XCTAssertTrue(arm(&registry, token: 9))
      XCTAssertEqual(registry.armedPatternCount(device: 100, token: 9), 1)
      XCTAssertEqual(registry.armedPatternCount(device: 300, token: 9), 0)

      let event = packet.withUnsafeBufferPointer {
        registry.matchPacket(device: 100, token: 9, rawPacket: $0)
      }
      XCTAssertEqual(
        event, WakeEvent(source: ipv4, owner: 5, device: 100, cause: .networkPattern))
      // The same packet on the other device, under another sleep, of another
      // type, or cut short of the pattern is no wake.
      packet.withUnsafeBufferPointer {
        XCTAssertNil(registry.matchPacket(device: 200, token: 9, rawPacket: $0))
        XCTAssertNil(registry.matchPacket(device: 100, token: 18, rawPacket: $0))
        XCTAssertNil(registry.matchPacket(device: 0, token: 9, rawPacket: $0))
      }
      XCTAssertNil(frame(type: 0x0806, first: 0).withUnsafeBufferPointer {
        registry.matchPacket(device: 100, token: 9, rawPacket: $0)
      })
      XCTAssertNil(frame(type: 0x0800, first: 0, length: 13).withUnsafeBufferPointer {
        registry.matchPacket(device: 100, token: 9, rawPacket: $0)
      })
      XCTAssertNotNil(frame(type: 0x86dd, first: 0x60).withUnsafeBufferPointer {
        registry.matchPacket(device: 200, token: 9, rawPacket: $0)
      })

      // After the sleep nothing matches, and a removed pattern leaves its
      // device's chain.
      XCTAssertTrue(registry.disarmForSleep(token: 9) { _, _ in true })
      XCTAssertNil(packet.withUnsafeBufferPointer {
        registry.matchPacket(device: 100, token: 9, rawPacket: $0)
      })
      XCTAssertTrue(registry.unregister(owner: 5, id: ipv4))
      XCTAssertTrue(arm(&registry, token: 27))
      XCTAssertEqual(registry.armedPatternCount(device: 100, token: 27), 0)
      XCTAssertEqual(registry.armedPatternCount(device: 200, token: 27), 1)
    }
  }

  func testADeselectedOrDisabledPatternDoesNotWake() throws {
    try withWakeSources(4) { registry in
      let disabled = registry.register(
        owner: 5, device: 100, kind: .networkPattern, pattern: try typePattern(0x0800))
      let deselected = registry.register(
        owner: 5, device: 100, kind: .networkPattern, pattern: try typePattern(0x86dd))
      XCTAssertTrue(registry.setEnabled(owner: 5, id: disabled, enabled: false))
      XCTAssertTrue(registry.setSelected(id: deselected, selected: false))
      XCTAssertTrue(arm(&registry, token: 9))
      XCTAssertEqual(registry.armedPatternCount(device: 100, token: 9), 0)
      for type in [UInt16(0x0800), 0x86dd] {
        XCTAssertNil(frame(type: type, first: 0).withUnsafeBufferPointer {
          registry.matchPacket(device: 100, token: 9, rawPacket: $0)
        })
      }
    }
  }

  func testAProcessThatExitsDuringTheSleepStillWakesItAndThenLeaves() throws {
    try withWakeSources(4) { registry in
      let id = registry.register(
        owner: 5, device: 100, kind: .networkPattern, pattern: try typePattern(0x0800))
      XCTAssertTrue(arm(&registry, token: 9))
      registry.dropProcess(5)
      let packet = frame(type: 0x0800, first: 0x45)
      XCTAssertEqual(
        packet.withUnsafeBufferPointer {
          registry.matchPacket(device: 100, token: 9, rawPacket: $0)
        }?.source, id)
      XCTAssertTrue(registry.disarmForSleep(token: 9) { _, _ in true })
      XCTAssertEqual(registry.count, 0)
      XCTAssertTrue(arm(&registry, token: 18))
      XCTAssertEqual(registry.armedPatternCount(device: 100, token: 18), 0)
    }
  }

  func testAPatternReadsOnlyItsSignificantBytesOfAScatteredPacket() throws {
    let pattern = try XCTUnwrap(
      WakePattern(offset: 4, data: [0xaa, 0, 0xcc], mask: [0xff, 0, 0x0f]))
    let packet: [UInt8] = [0, 0, 0, 0, 0xaa, 0x55, 0x3c, 0]
    var asked: [Int] = []
    XCTAssertTrue(
      pattern.matches(count: packet.count) { index in
        asked.append(index)
        return packet[index]
      })
    XCTAssertEqual(asked, [4, 6])
    XCTAssertFalse(pattern.matches(count: 6) { packet[$0] })
    XCTAssertFalse(pattern.matches(count: packet.count) { $0 == 4 ? 0xab : packet[$0] })
    XCTAssertEqual(pattern.matches(packet), pattern.matches(count: packet.count) { packet[$0] })
  }

  func testTheWatchWakesTheSleepOnceAndCostsNothingWhileRunning() throws {
    try withWakeSources(4) { registry in
      let id = registry.register(
        owner: 5, device: 100, kind: .networkPattern, pattern: try typePattern(0x0800))
      let gate = WakeGate()
      let watch = PacketWakeWatch()
      let match = frame(type: 0x0800, first: 0x45)
      let miss = frame(type: 0x0806, first: 0)
      var asked = 0
      var kicks = 0
      func receive(_ packet: [UInt8], _ registry: borrowing WakeSourceRegistry) -> WakeEvent? {
        watch.received(gate: gate, kick: { kicks += 1 }) { sleep in
          asked += 1
          return registry.matchPacket(device: 100, token: sleep, count: packet.count) {
            packet[$0]
          }
        }
      }

      // Running: the registry is not consulted.
      XCTAssertNil(receive(match, registry))
      XCTAssertEqual(asked, 0)

      let token = try XCTUnwrap(gate.arm())
      XCTAssertTrue(arm(&registry, token: token))
      XCTAssertTrue(watch.open(token: token))
      XCTAssertFalse(watch.open(token: token + 9), "one sleep at a time")
      XCTAssertEqual(watch.watching, token)

      XCTAssertNil(receive(miss, registry))
      XCTAssertTrue(gate.armed(token), "a packet no pattern names leaves the machine asleep")
      XCTAssertEqual(receive(match, registry)?.source, id)
      XCTAssertEqual(gate.cause(token), .networkPattern)
      XCTAssertEqual(kicks, 1)
      // The sleep has its wake: later packets are not matched again.
      let before = asked
      XCTAssertNil(receive(match, registry))
      XCTAssertEqual(asked, before)
      XCTAssertEqual(kicks, 1)
      XCTAssertEqual(watch.counts.matched, 1)
      XCTAssertEqual(watch.counts.passed, 1)

      XCTAssertFalse(watch.close(token: token + 9))
      XCTAssertTrue(watch.close(token: token))
      XCTAssertEqual(watch.watching, 0)
      XCTAssertNil(receive(match, registry))
    }
  }

  func testAWakeThatCameFirstIsNotReplacedByAPacket() throws {
    try withWakeSources(4) { registry in
      _ = registry.register(
        owner: 5, device: 100, kind: .networkPattern, pattern: try typePattern(0x0800))
      let gate = WakeGate()
      let watch = PacketWakeWatch()
      let token = try XCTUnwrap(gate.arm())
      XCTAssertTrue(arm(&registry, token: token))
      XCTAssertTrue(watch.open(token: token))
      XCTAssertTrue(gate.signal(token, cause: .timer) {})
      let packet = frame(type: 0x0800, first: 0x45)
      let event = watch.received(gate: gate, kick: { XCTFail("the sleep was already woken") }) {
        registry.matchPacket(device: 100, token: $0, count: packet.count) { packet[$0] }
      }
      XCTAssertNil(event)
      XCTAssertEqual(gate.cause(token), .timer)
    }
  }

  /// A packet is matched against its device's patterns: the cost does not
  /// follow how many patterns other devices registered.
  func testMatchingCostDoesNotGrowWithOtherDevicesPatterns() throws {
    func measure(_ devices: Int) throws -> UInt64 {
      try withWakeSources(devices * 2) { registry in
        for device in 1...devices {
          for type in [UInt16(0x0800), 0x86dd] {
            XCTAssertNotEqual(
              registry.register(
                owner: UInt64(device), device: UInt64(device) << 12, kind: .networkPattern,
                pattern: try typePattern(type)), 0)
          }
        }
        XCTAssertTrue(arm(&registry, token: 9))
        let packet = frame(type: 0x0806, first: 0)
        var best = UInt64.max
        var found = 0
        packet.withUnsafeBufferPointer { raw in
          for _ in 0..<7 {
            let clock = ContinuousClock()
            let began = clock.now
            for round in 0..<20_000 {
              let device = UInt64(round % devices + 1) << 12
              if registry.matchPacket(device: device, token: 9, rawPacket: raw) != nil {
                found += 1
              }
            }
            let spent = clock.now - began
            best = min(best, UInt64(spent.components.attoseconds / 1_000_000_000)
              + UInt64(spent.components.seconds) * 1_000_000_000)
          }
        }
        XCTAssertEqual(found, 0)
        return best
      }
    }
    let small = try measure(16)
    let large = try measure(4_096)
    print("packet wake match: 16 devices \(small / 20) ps/packet, 4096 devices \(large / 20) ps/packet")
    XCTAssertLessThan(large, small * 6 + 2_000_000, "matching must read one device's chain")
  }
}
