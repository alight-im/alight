import KCore
import TarwinMM
import TarwinMMReclaim
@testable import TarwinMMVirtReclaim
import Testing

struct EvacuationTestBytes: ByteSource {
  var data: [UInt8]

  func byteCount() -> UInt64 { UInt64(data.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { data[Int(offset)] }
}

struct EvacuationTestTable: MatchTable {
  var entries = [UInt16](repeating: 0, count: 4096)

  mutating func clear() {
    for index in entries.indices { entries[index] = 0 }
  }

  func previous(_ bucket: UInt16) -> UInt16 { entries[Int(bucket)] }

  mutating func record(_ bucket: UInt16, positionPlusOne: UInt16) {
    entries[Int(bucket)] = positionPlusOne
  }
}

func makeEvacuationNoiseFrame(seed: UInt32) -> EvacuationTestBytes {
  var data = [UInt8](repeating: 0, count: 4096)
  var state = seed | 1
  for index in 0..<256 {
    state = state &* 1_664_525 &+ 1_013_904_223
    data[index] = UInt8(state >> 24)
  }
  return EvacuationTestBytes(data: data)
}

private func withEvacuationPool(
  shardCount: Int,
  _ body: (inout CompressedSegment, inout CompressedPoolDirectory, Int) -> Void
) {
  var backing = [UInt8](repeating: 0, count: shardCount * 4096)
  var slots = [CompressedSlot](repeating: CompressedSlot(), count: shardCount * 64)
  var shardRecords = [CompressedSegmentShard](repeating: CompressedSegmentShard(), count: shardCount)
  var positions = [Int](repeating: 0, count: shardCount)
  var records = [SegmentRecord](repeating: SegmentRecord(), count: 1)
  backing.withUnsafeMutableBufferPointer { storage in
    slots.withUnsafeMutableBufferPointer { slotBuffer in
      shardRecords.withUnsafeMutableBufferPointer { shardBuffer in
        positions.withUnsafeMutableBufferPointer { positionBuffer in
          records.withUnsafeMutableBufferPointer { recordBuffer in
            guard var segment = CompressedSegment(
              identity: 1_038, storage: storage, slots: slotBuffer,
              shards: shardBuffer, shardPositions: positionBuffer)
            else { Issue.record("compressed segment"); return }
            var directory = CompressedPoolDirectory(records: recordBuffer)
            guard let segmentIndex = directory.register(
              capacity: UInt32(shardCount * 4096))
            else { Issue.record("directory segment"); return }
            body(&segment, &directory, segmentIndex)
          }
        }
      }
    }
  }
}

/// Pool-wide victim selection drives the real movement primitive without
/// retargeting compressed identities. A one-block quantum must stop inside
/// the victim and the next quantum must resume exactly there rather than
/// paying selection again or dropping part of the victim's occupants.
@Test func evacuationMaintenanceContinuesExactVictimShardAcrossQuanta() {
  withEvacuationPool(shardCount: 3) { segment, directory, segmentIndex in
    var table = EvacuationTestTable()
    let frame = makeEvacuationNoiseFrame(seed: 91)
    var references: [CompressedPage] = []
    for _ in 0..<12 {
      guard let stored = segment.store(frame, tagged: false, table: &table)
      else { Issue.record("store compressed block"); return }
      references.append(stored)
    }
    let victimOccupants = references.filter { segment.storageShard(of: $0) == 0 }
    guard victimOccupants.count >= 2 else {
      Issue.record("fixed geometry did not populate victim shard")
      return
    }
    for reference in victimOccupants.dropFirst(2) {
      if !segment.discard(reference) { Issue.record("discard victim occupant") }
    }
    guard noteCompressedSegmentAccounting(
      directory: &directory, segmentIndex: segmentIndex, segment: segment)
    else { Issue.record("directory accounting"); return }
    let originalVictimBytes = segment.shardUsedBytes(0)

    var state = VirtEvacuationMaintenanceState()
    let first = executeVirtEvacuationMaintenance(
      state: &state, directory: directory, blocks: 1,
      withPoolSegment: { index, body in
        guard index == segmentIndex else { return false }
        body(&segment)
        return true
      })

    #expect(first.segment == segmentIndex)
    #expect(first.pass.victim == 0)
    #expect(first.pass.movement.attempted == 1)
    #expect(first.pass.movement.moved == 1)
    #expect(first.pass.movement.failed == 0)
    #expect(first.continuationPending)
    #expect(state.continuationPending)
    #expect(state.continuationSegment == segmentIndex)
    #expect(state.continuationVictim == 0)
    #expect(segment.shardUsedBytes(0) != originalVictimBytes)

    // The second quantum has room to scan past the last moved occupant.
    // That extra scan is what proves victim exhaustion in the same pass; a
    // quantum ending exactly on the final move cannot distinguish completion
    // from more unseen occupants and must continue once more.
    let second = executeVirtEvacuationMaintenance(
      state: &state, directory: directory, blocks: 2,
      withPoolSegment: { index, body in
        guard index == segmentIndex else { return false }
        body(&segment)
        return true
      })

    #expect(second.continued)
    #expect(second.segment == segmentIndex)
    #expect(second.pass.victim == 0)
    #expect(second.pass.movement.attempted == 1)
    #expect(second.pass.movement.moved == 1)
    #expect(second.pass.movement.exhaustedVictim)
    #expect(!second.continuationPending)
    #expect(!state.continuationPending)
    #expect(segment.shardUsedBytes(0) == 0)
    #expect(victimOccupants.prefix(2).allSatisfy { segment.references($0) != nil })
  }
}

/// A continued byte shard that fixed geometry no longer contains is movement
/// invariant failure evidence and must surface at the scheduler level, not
/// only in the nested pass report.
@Test func evacuationMaintenancePropagatesMissingContinuedShard() {
  withEvacuationPool(shardCount: 2) { segment, directory, segmentIndex in
    var state = VirtEvacuationMaintenanceState()
    state.continueVictim(segment: segmentIndex, shard: 99)
    let report = executeVirtEvacuationMaintenance(
      state: &state, directory: directory, blocks: 1,
      withPoolSegment: { index, body in
        guard index == segmentIndex else { return false }
        body(&segment)
        return true
      })

    #expect(report.continued)
    #expect(report.victimMissing)
    #expect(report.pass.victimMissing)
    #expect(report.pass.movement.attempted == 0)
    #expect(!state.continuationPending)
  }
}

/// Missing segment composition is invariant failure evidence, not silent
/// exhaustion: the scheduler must not drop the continuation as though the
/// victim had completed, because that would hide accounting corruption.
@Test func evacuationMaintenanceReportsMissingContinuedSegment() {
  var state = VirtEvacuationMaintenanceState()
  state.continueVictim(segment: 7, shard: 2)
  var records = [SegmentRecord](repeating: SegmentRecord(), count: 1)
  records.withUnsafeMutableBufferPointer { recordBuffer in
    var directory = CompressedPoolDirectory(records: recordBuffer)
    _ = directory.register(capacity: 4096)
    let access: PoolSegmentAccess = { _, _ in false }
    let report = executeVirtEvacuationMaintenance(
      state: &state, directory: directory, blocks: 1, withPoolSegment: access)

    #expect(report.continued)
    #expect(report.victimMissing)
    #expect(report.pass.movement.attempted == 0)
    #expect(!state.continuationPending)
  }
}
