import XCTest

@testable import TarwinPower

func withThermalPoll<Result>(
  _ capacity: Int, _ body: (inout ThermalPoll) throws -> Result
) rethrows -> Result {
  var slots = [ThermalPollSlot](repeating: ThermalPollSlot(), count: capacity)
  var bucketCount = 1
  while bucketCount < capacity { bucketCount <<= 1 }
  var zoneBuckets = [Int](repeating: -1, count: bucketCount)
  var ownerBuckets = [Int](repeating: -1, count: bucketCount)
  return try slots.withUnsafeMutableBufferPointer { slotBuffer in
    try zoneBuckets.withUnsafeMutableBufferPointer { zoneBuffer in
      try ownerBuckets.withUnsafeMutableBufferPointer { ownerBuffer in
        var poll = ThermalPoll(
          slots: slotBuffer, zoneBuckets: zoneBuffer, ownerBuckets: ownerBuffer)!
        return try body(&poll)
      }
    }
  }
}

final class ThermalPollTests: XCTestCase {
  func testPeriodicFirmwareSamplesRecordAndMissesCoalesce() {
    withThermalZones(2) { zones in
      withThermalPoll(2) { poll in
        let zone = zones.register(
          owner: 7, origin: .firmwareTable, role: .platform,
          fair: 50_000, serious: 65_000, critical: 80_000, staleAfter: 1_000)
        XCTAssertNotEqual(zone, 0)
        XCTAssertFalse(poll.register(zone: 0, owner: 7, period: 10, firstDue: 5))
        XCTAssertFalse(poll.register(zone: zone, owner: 0, period: 10, firstDue: 5))
        XCTAssertFalse(poll.register(zone: zone, owner: 7, period: 0, firstDue: 5))
        XCTAssertTrue(poll.register(zone: zone, owner: 7, period: 10, firstDue: 5))
        XCTAssertFalse(poll.register(zone: zone, owner: 7, period: 10, firstDue: 5))
        XCTAssertEqual(poll.nextDue, 5)
        XCTAssertEqual(
          poll.registration(zone: zone),
          ThermalPollRegistration(zone: zone, owner: 7, period: 10, due: 5))

        var batch = poll.sampleDue(zones: &zones, now: 4, limit: 8) { _, _ in 45_000 }
        XCTAssertEqual(batch, ThermalPollBatch())
        XCTAssertNil(zones.zone(id: zone)?.sampledAt)

        batch = poll.sampleDue(zones: &zones, now: 5, limit: 8) { sampledZone, owner in
          XCTAssertEqual(sampledZone, zone)
          XCTAssertEqual(owner, 7)
          return 45_000
        }
        XCTAssertEqual(batch.expirations, 1)
        XCTAssertEqual(batch.recorded, 1)
        XCTAssertEqual(batch.unavailable, 0)
        XCTAssertEqual(batch.dropped, 0)
        XCTAssertEqual(zones.zone(id: zone)?.millidegrees, 45_000)
        XCTAssertEqual(zones.zone(id: zone)?.sampledAt, 5)
        XCTAssertEqual(poll.nextDue, 15)

        // Two missed periods (15 and 25) produce one current sample and the
        // entry is rearmed at the next future boundary rather than drained twice.
        batch = poll.sampleDue(zones: &zones, now: 28, limit: 8) { _, _ in 55_000 }
        XCTAssertEqual(batch.expirations, 1)
        XCTAssertEqual(batch.recorded, 1)
        XCTAssertEqual(zones.zone(id: zone)?.millidegrees, 55_000)
        XCTAssertEqual(zones.zone(id: zone)?.sampledAt, 28)
        XCTAssertEqual(poll.nextDue, 35)

        // A failed read does not fabricate freshness: the previous sample
        // keeps its own timestamp and goes stale through ThermalZones.
        batch = poll.sampleDue(zones: &zones, now: 35, limit: 8) { _, _ in nil }
        XCTAssertEqual(batch.expirations, 1)
        XCTAssertEqual(batch.recorded, 0)
        XCTAssertEqual(batch.unavailable, 1)
        XCTAssertEqual(batch.dropped, 0)
        XCTAssertEqual(zones.zone(id: zone)?.sampledAt, 28)
        XCTAssertEqual(poll.nextDue, 45)

        XCTAssertTrue(zones.remove(owner: 7, id: zone))
        batch = poll.sampleDue(zones: &zones, now: 45, limit: 8) { _, _ in 60_000 }
        XCTAssertEqual(batch.expirations, 1)
        XCTAssertEqual(batch.recorded, 0)
        XCTAssertEqual(batch.unavailable, 0)
        XCTAssertEqual(batch.dropped, 1)
        XCTAssertEqual(poll.count, 0)
        XCTAssertNil(poll.nextDue)
      }
    }
  }

  func testBoundedPassOwnerTeardownAndExplicitRemoval() {
    withThermalZones(4) { zones in
      withThermalPoll(4) { poll in
        var ids: [UInt64] = []
        for index in 0..<3 {
          let owner: UInt64 = index == 2 ? 4 : 3
          let id = zones.register(
            owner: owner, origin: .firmwareTable, role: .platform,
            fair: 40_000, serious: 60_000, critical: 70_000, staleAfter: 1_000)
          XCTAssertNotEqual(id, 0)
          ids.append(id)
          XCTAssertTrue(poll.register(zone: id, owner: owner, period: 20, firstDue: 10))
        }
        var batch = poll.sampleDue(zones: &zones, now: 10, limit: 2) { _, _ in 44_000 }
        XCTAssertEqual(batch.expirations, 2)
        XCTAssertEqual(batch.recorded, 2)
        XCTAssertEqual(poll.count, 3)
        XCTAssertEqual(poll.nextDue, 10)

        batch = poll.sampleDue(zones: &zones, now: 10, limit: 2) { _, _ in 44_000 }
        XCTAssertEqual(batch.expirations, 1)
        XCTAssertEqual(batch.recorded, 1)
        XCTAssertEqual(poll.count, 3)
        XCTAssertEqual(poll.nextDue, 30)

        poll.dropOwner(3)
        XCTAssertEqual(poll.count, 1)
        XCTAssertNil(poll.registration(zone: ids[0]))
        XCTAssertNil(poll.registration(zone: ids[1]))
        XCTAssertNotNil(poll.registration(zone: ids[2]))
        XCTAssertFalse(poll.remove(zone: ids[0]))
        XCTAssertTrue(poll.remove(zone: ids[2]))
        XCTAssertEqual(poll.count, 0)
      }
    }
  }

  func testPollHeapRemainsOrderedAcrossInterleavedRegistrationsAndRemovals() {
    withThermalPoll(32) { poll in
      var live: [UInt64] = []
      for index in 0..<24 {
        let zone = UInt64(index + 1)
        let due = UInt64((index * 37) % 19 + 1)
        XCTAssertTrue(poll.register(zone: zone, owner: 9, period: 1_000, firstDue: due))
        live.append(zone)
        if index % 3 == 2, let victim = live.first {
          live.removeFirst()
          XCTAssertTrue(poll.remove(zone: victim))
        }
      }
      var last: UInt64 = 0
      while let due = poll.nextDue {
        XCTAssertGreaterThanOrEqual(due, last)
        last = due
        var victim: UInt64?
        for zone in live {
          if poll.registration(zone: zone)?.due == due {
            victim = zone
            break
          }
        }
        guard let zone = victim else {
          XCTFail("heap head has no live registration")
          return
        }
        XCTAssertTrue(poll.remove(zone: zone))
        live.removeAll { $0 == zone }
      }
      XCTAssertEqual(poll.count, 0)
      XCTAssertTrue(live.isEmpty)
    }
  }
}
