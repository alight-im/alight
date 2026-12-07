import TarwinMM
import Testing

@Test func taggedBlocksSurviveCompactionAndSlotReuse() {
  for pageSize in [4096, 16384] {
    var backing = [UInt8](repeating: 0xa7, count: pageSize)
    var slots = [CompressedSlot](repeating: .init(), count: 2)
    backing.withUnsafeMutableBufferPointer { bytes in
      slots.withUnsafeMutableBufferPointer { meta in
        guard var pool = CompressedSegment(identity: 1, storage: bytes, slots: meta) else { Issue.record(); return }
        var table = TestTable(), plain = buffer(UInt64(pageSize))
        var tagged = buffer(frameBytes(UInt64(pageSize), tagged: true))
        for i in tagged.data.indices { tagged.data[i] = UInt8(i < pageSize ? i % 13 : i % 255) }
        guard let a = pool.store(plain, tagged: false, table: &table),
          let b = pool.store(tagged, tagged: true, table: &table) else { Issue.record(); return }
        #expect(pool.store(plain, tagged: false, table: &table) == nil)
        #expect(UInt64(pool.usedBytes) == a.storedBytes + b.storedBytes)
        #expect(pool.liveBlockCount == 2)
        #expect(pool.discard(a) == true)
        #expect(pool.liveBlockCount == 1)
        #expect(pool.discard(a) == false)
        #expect(pool.liveBlockCount == 1)
        guard let c = pool.store(plain, tagged: false, table: &table) else { Issue.record(); return }
        #expect(pool.restore(a, into: &plain, tagged: false) == false)
        #expect(pool.restore(b, into: &plain, tagged: false) == false)
        var output = buffer(tagged.size)
        #expect(pool.restore(b, into: &output, tagged: true) == true)
        #expect(output.data == tagged.data)
        #expect(pool.discard(c) == true)
        #expect(pool.discard(b) == true)
        #expect(pool.usedBytes == 0)
        #expect(pool.liveBlockCount == 0)
      }
    }
  }
}

@Test func incompressibleFrameNeverDisplacesResidentOrPreviouslyStoredPage() {
  var backing = [UInt8](repeating: 0, count: 4096)
  var slots = [CompressedSlot](repeating: .init(), count: 2)
  backing.withUnsafeMutableBufferPointer { bytes in
    slots.withUnsafeMutableBufferPointer { meta in
      guard var pool = CompressedSegment(identity: 7, storage: bytes, slots: meta) else { Issue.record(); return }
      var frame = buffer(4096), table = TestTable()
      guard let first = pool.store(frame, tagged: false, table: &table) else { Issue.record(); return }
      var x: UInt32 = 17
      for i in frame.data.indices {
        x ^= x << 13; x ^= x >> 17; x ^= x << 5
        frame.data[i] = UInt8(truncatingIfNeeded: x)
      }
      #expect(pool.store(frame, tagged: false, table: &table) == nil)
      #expect(UInt64(pool.usedBytes) == first.storedBytes)
      #expect(pool.restore(first, into: &frame, tagged: false) == true)
      #expect(frame.data.allSatisfy { $0 == 0 })
      let second = pool.store(frame, tagged: false, table: &table)
      #expect(second != nil)
      #expect(pool.store(frame, tagged: false, table: &table) == nil)
    }
  }
}

@Test func backgroundRecompressionPublishesZstdOrKeepsLz4() {
  var workspace = ZstdWorkspace()
  var backing = [UInt8](repeating: 0, count: 4096)
  var slots = [CompressedSlot](repeating: .init(), count: 5)
  backing.withUnsafeMutableBufferPointer { bytes in
    slots.withUnsafeMutableBufferPointer { meta in
      guard var pool = CompressedSegment(identity: 11, storage: bytes, slots: meta) else {
        Issue.record("pool")
        return
      }
      var frame = buffer(4096)
      for i in frame.data.indices { frame.data[i] = 0x31 }
      var table = TestTable()
      guard let lz4 = pool.store(frame, tagged: false, table: &table) else {
        Issue.record("lz4")
        return
      }
      #expect(pool.codec(lz4) == .lz4Reclaim)
      var scratch = buffer(4096)
      guard let zstd = pool.recompressZstd(lz4, scratch: &scratch, table: &table, workspace: &workspace) else {
        Issue.record("recompress")
        return
      }
      #expect(pool.codec(zstd) == .zstdLevel1Background)
      #expect(pool.codec(lz4) == nil)
      var restored = buffer(4096)
      let restoredOK = pool.restore(zstd, into: &restored, tagged: false)
      #expect(restoredOK)
      #expect(restored.data == frame.data)
      let missing = pool.recompressZstd(lz4, scratch: &scratch, table: &table, workspace: &workspace)
      #expect(missing == nil)
      // A periodic sparse frame now gains a real zstd compressed block rather
      // than falling back to a page-sized raw block.
      var sparse = buffer(4096)
      for i in stride(from: 0, to: 4096, by: 16) { sparse.data[i] = 0x62 }
      guard let sparseLz4 = pool.store(sparse, tagged: false, table: &table) else {
        Issue.record("sparse lz4")
        return
      }
      guard let sparseRecompressed = pool.recompressZstd(sparseLz4, scratch: &scratch, table: &table, workspace: &workspace)
      else {
        Issue.record("sparse recompress")
        return
      }
      #expect(sparseRecompressed.storedBytes < 64)
      var sparseRestored = buffer(4096)
      let sparseOK = pool.restore(sparseRecompressed, into: &sparseRestored, tagged: false)
      #expect(sparseOK && sparseRestored.data == sparse.data)

      // Many disjoint short repetitions leave too little free room in this
      // already-populated segment for the conservative one-sequence zstd
      // frame. Capacity failure must leave the published lz4 block untouched.
      var fragmented = buffer(4096)
      var x: UInt32 = 29
      for chunk in stride(from: 0, to: 4096, by: 128) {
        for i in 0..<64 {
          x ^= x << 13; x ^= x >> 17; x ^= x << 5
          let value = UInt8(truncatingIfNeeded: x)
          fragmented.data[chunk + i] = value
          fragmented.data[chunk + 64 + i] = value
        }
      }
      guard let fragmentedLz4 = pool.store(fragmented, tagged: false, table: &table) else {
        Issue.record("fragmented lz4")
        return
      }
      let fragmentedRecompressed = pool.recompressZstd(fragmentedLz4, scratch: &scratch, table: &table, workspace: &workspace)
      #expect(fragmentedRecompressed == nil)
      #expect(pool.codec(fragmentedLz4) == .lz4Reclaim)
      var fragmentedRestored = buffer(4096)
      let fragmentedOK = pool.restore(fragmentedLz4, into: &fragmentedRestored, tagged: false)
      #expect(fragmentedOK && fragmentedRestored.data == fragmented.data)
    }
  }
}

@Test func backgroundRecompressionPreservesColdnessAndFailureDoesNotRefresh() {
  var workspace = ZstdWorkspace()
  var backing = [UInt8](repeating: 0, count: 4096)
  var slots = [CompressedSlot](repeating: .init(), count: 2)
  backing.withUnsafeMutableBufferPointer { bytes in
    slots.withUnsafeMutableBufferPointer { meta in
      guard var pool = CompressedSegment(identity: 23, storage: bytes, slots: meta) else {
        Issue.record("pool")
        return
      }
      var frame = buffer(4096)
      for i in frame.data.indices { frame.data[i] = 0x43 }
      var table = TestTable()
      guard let lz4 = pool.store(frame, tagged: false, table: &table) else {
        Issue.record("lz4")
        return
      }
      pool.ageCompressedBlocks()
      pool.ageCompressedBlocks()
      pool.ageCompressedBlocks()
      guard let coldAge = pool.accessAge(lz4) else {
        Issue.record("missing age")
        return
      }
      var scratch = buffer(4096)
      guard let zstd = pool.recompressZstd(lz4, scratch: &scratch, table: &table, workspace: &workspace) else {
        Issue.record("recompress")
        return
      }
      // Moving the same cold bytes from LZ4 to zstd is not a memory access:
      // the replacement remains exactly as cold and therefore still eligible
      // for cold-segment swap selection.
      #expect(pool.accessAge(zstd) == coldAge)
      #expect(pool.swapCandidate(coldThreshold: coldAge) == zstd)
    }
  }

  var failureBacking = [UInt8](repeating: 0, count: 4096)
  var failureSlots = [CompressedSlot](repeating: .init(), count: 1)
  failureBacking.withUnsafeMutableBufferPointer { bytes in
    failureSlots.withUnsafeMutableBufferPointer { meta in
      guard var pool = CompressedSegment(identity: 29, storage: bytes, slots: meta) else {
        Issue.record("failure pool")
        return
      }
      var frame = buffer(4096)
      for i in frame.data.indices { frame.data[i] = 0x54 }
      var table = TestTable()
      guard let lz4 = pool.store(frame, tagged: false, table: &table) else {
        Issue.record("failure lz4")
        return
      }
      pool.ageCompressedBlocks()
      pool.ageCompressedBlocks()
      pool.ageCompressedBlocks()
      guard let coldAge = pool.accessAge(lz4) else {
        Issue.record("missing failure age")
        return
      }
      var scratch = buffer(4096)
      // The one metadata slot is occupied, so the replacement can never be
      // published. Failed maintenance must leave both the compressed bytes and
      // their coldness unchanged rather than making the page look recently used.
      #expect(pool.recompressZstd(lz4, scratch: &scratch, table: &table, workspace: &workspace) == nil)
      #expect(pool.codec(lz4) == .lz4Reclaim)
      #expect(pool.accessAge(lz4) == coldAge)
      #expect(pool.recompressCandidate(coldThreshold: coldAge) == lz4)
    }
  }
}

@Test func compressedBlocksReclaimOnlyAfterFinalReference() {
  var backing = [UInt8](repeating: 0, count: 4096)
  var slots = [CompressedSlot](repeating: .init(), count: 1)
  backing.withUnsafeMutableBufferPointer { bytes in
    slots.withUnsafeMutableBufferPointer { meta in
      guard var pool = CompressedSegment(identity: 19, storage: bytes, slots: meta) else {
        Issue.record("pool")
        return
      }
      let frame = buffer(4096)
      var table = TestTable()
      guard let page = pool.store(frame, tagged: false, table: &table) else {
        Issue.record("store")
        return
      }
      let retained = pool.retain(page)
      let firstDrop = pool.discard(page)
      let stillValid = pool.codec(page)
      #expect(retained && firstDrop && stillValid == .lz4Reclaim)
      #expect(pool.liveBlockCount == 1)
      let finalDrop = pool.discard(page)
      let invalid = pool.codec(page)
      let thirdDrop = pool.discard(page)
      #expect(finalDrop && invalid == nil && !thirdDrop)
      #expect(pool.usedBytes == 0)
      #expect(pool.liveBlockCount == 0)
    }
  }
}


@Test func backgroundCompactorCandidatesReflectCompressedAge() {
  var workspace = ZstdWorkspace()
  var backing = [UInt8](repeating: 0, count: 4096)
  var slots = [CompressedSlot](repeating: .init(), count: 3)
  backing.withUnsafeMutableBufferPointer { bytes in
    slots.withUnsafeMutableBufferPointer { meta in
      guard var pool = CompressedSegment(identity: 71, storage: bytes, slots: meta) else {
        Issue.record("pool")
        return
      }
      var frame = buffer(4096)
      for i in frame.data.indices { frame.data[i] = 0x31 }
      var table = TestTable()
      guard let page = pool.store(frame, tagged: false, table: &table) else {
        Issue.record("store")
        return
      }
      // Freshly compressed blocks are hot.
      #expect(pool.recompressCandidate(coldThreshold: 31) == nil)

      // Three aging epochs cool the block.
      pool.ageCompressedBlocks()
      pool.ageCompressedBlocks()
      pool.ageCompressedBlocks()
      guard let candidate = pool.recompressCandidate(coldThreshold: 31) else {
        Issue.record("cold candidate missing")
        return
      }
      #expect(candidate == page)

      // A successful restore is use: the block turns hot again.
      var output = buffer(4096)
      let restored = pool.restore(page, into: &output, tagged: false)
      #expect(restored)
      #expect(pool.recompressCandidate(coldThreshold: 31) == nil)

      // Aging cools it once more, and zstd blocks never become candidates.
      pool.ageCompressedBlocks()
      pool.ageCompressedBlocks()
      pool.ageCompressedBlocks()
      #expect(pool.recompressCandidate(coldThreshold: 31) == page)
      var scratch = buffer(4096)
      guard let zstd = pool.recompressZstd(page, scratch: &scratch, table: &table, workspace: &workspace) else {
        Issue.record("recompress")
        return
      }
      pool.ageCompressedBlocks()
      pool.ageCompressedBlocks()
      pool.ageCompressedBlocks()
      #expect(pool.recompressCandidate(coldThreshold: 255) == nil)
      let discarded = pool.discard(zstd)
      #expect(discarded)
    }
  }
}

@Test func multiShardCompressedPoolScalesBeyondOneShardAndKeepsCandidatesIndexed() {
  var workspace = ZstdWorkspace()
  let shardCount = 4
  let slotsPerShard = 64
  var backing = [UInt8](repeating: 0, count: shardCount * 4096)
  var slotRecords = [CompressedSlot](repeating: CompressedSlot(), count: shardCount * slotsPerShard)
  var shardRecords = [CompressedSegmentShard](repeating: CompressedSegmentShard(), count: shardCount)
  var positionRecords = [Int](repeating: 0, count: shardCount)
  var victimPositionRecords = [Int](repeating: 0, count: shardCount)

  backing.withUnsafeMutableBufferPointer { storage in
    slotRecords.withUnsafeMutableBufferPointer { slots in
      shardRecords.withUnsafeMutableBufferPointer { shards in
        positionRecords.withUnsafeMutableBufferPointer { positions in
          victimPositionRecords.withUnsafeMutableBufferPointer { victimPositions in
            guard var pool = CompressedSegment(
              identity: 301, storage: storage, slots: slots, shards: shards,
              shardPositions: positions, victimPositions: victimPositions)
            else {
            Issue.record("multi-shard pool")
            return
          }
          var frame = buffer(4096)
          var table = TestTable()
          var references: [CompressedPage] = []

          // One shard has only 64 slots. The 65th and subsequent zero-page
          // blocks can be published only because free-space selection crosses
          // shard boundaries instead of treating the compressed pool as one
          // fixed base page.
          for index in 0..<129 {
            frame.data[0] = UInt8(index & 0xff)
            guard let stored = pool.store(frame, tagged: false, table: &table) else {
              Issue.record("store \(index)")
              return
            }
            references.append(stored)
          }
            #expect(references.count == 129)
            #expect(pool.lastShardHeapKeyComparisons < 64)
            let hasVictimIndex = pool.hasEvacuationVictimIndex()
            let initialVictim = pool.evacuationVictim()
            #expect(hasVictimIndex)
            #expect(initialVictim != nil)

          // Recompression publishes the zstd replacement before retiring the
          // old lz4 reference in a pool whose blocks now span shard boundaries.
          // Ownership crosses that placement boundary without a copying facade
          // or a change in object-visible representation.
          var recompressionScratch = buffer(4096)
          guard let recompressed = pool.recompressZstd(
            references[1], scratch: &recompressionScratch, table: &table, workspace: &workspace)
          else {
            Issue.record("cross-shard recompression")
            return
          }
          #expect(pool.codec(recompressed) == .zstdLevel1Background)
          references[1] = recompressed

          // The private-swap age index walks exactly the live compressed
          // blocks across all shards. Cursor retry never falls back to the
          // original 64-bit slot exclusion mask, so slot identities past 63
          // participate fully.
          var cursor = pool.swapCandidate(coldThreshold: 255)
          var visited = 0
          while let candidate = cursor {
            visited += 1
            cursor = pool.swapCandidate(coldThreshold: 255, after: candidate)
          }
          #expect(visited == references.count)
          #expect(pool.swapCandidateSelectionProbes(coldThreshold: 255) == 1)
          #expect(pool.recompressCandidateSelectionProbes(coldThreshold: 255) == 1)

          // Compaction in one shard must not corrupt blocks published in
          // another shard. Restore representatives from the first shard-full
          // boundary and from the block that required a third shard.
          #expect(pool.discard(references[0]) == true)
          var restored = buffer(4096)
          #expect(pool.restore(references[63], into: &restored, tagged: false) == true)
          #expect(restored.data[0] == 63)
          #expect(pool.restore(references[128], into: &restored, tagged: false) == true)
          #expect(restored.data[0] == 128)

            for reference in references.dropFirst() {
              #expect(pool.discard(reference) == true)
            }
            #expect(pool.usedBytes == 0)
            let emptyVictim = pool.evacuationVictim()
            #expect(emptyVictim == nil)
          }
        }
      }
    }
  }
}

@Test func compressedColdCandidateIndexDoesNotScanWarmBlockHistory() {
  let shardCount = 2
  var backing = [UInt8](repeating: 0, count: shardCount * 4096)
  var slotRecords = [CompressedSlot](repeating: CompressedSlot(), count: shardCount * 64)
  var shardRecords = [CompressedSegmentShard](repeating: CompressedSegmentShard(), count: shardCount)
  var positionRecords = [Int](repeating: 0, count: shardCount)

  backing.withUnsafeMutableBufferPointer { storage in
    slotRecords.withUnsafeMutableBufferPointer { slots in
      shardRecords.withUnsafeMutableBufferPointer { shards in
        positionRecords.withUnsafeMutableBufferPointer { positions in
          guard var pool = CompressedSegment(
            identity: 302, storage: storage, slots: slots, shards: shards,
            shardPositions: positions)
          else {
            Issue.record("multi-shard pool")
            return
          }
          var frame = buffer(4096)
          var table = TestTable()
          var references: [CompressedPage] = []
          for index in 0..<80 {
            frame.data[0] = UInt8(index)
            guard let stored = pool.store(frame, tagged: false, table: &table) else {
              Issue.record("store \(index)")
              return
            }
            references.append(stored)
          }

          // Eight halving epochs carry every block to age zero. Restoring one
          // block makes it hot without touching the evidence of the other 79.
          for _ in 0..<8 { pool.ageCompressedBlocks() }
          var output = buffer(4096)
          #expect(pool.restore(references[40], into: &output, tagged: false) == true)
          #expect(pool.accessAge(references[40]) == 255)

          // The first cold block is the head of the age-zero bucket. Even
          // though there is a large warm/cold compressed history across two
          // shards, selection inspects exactly that head rather than scanning
          // the slot array or the warm age bucket.
          #expect(pool.swapCandidate(coldThreshold: 0) != nil)
          #expect(pool.swapCandidateSelectionProbes(coldThreshold: 0) == 1)
          #expect(pool.recompressCandidateSelectionProbes(coldThreshold: 0) == 1)

          for reference in references { #expect(pool.discard(reference) == true) }
          #expect(pool.usedBytes == 0)
        }
      }
    }
  }
}

@Test func multiShardCompressedPoolUsesSixteenKiBBasePages() {
  let shardCount = 2
  let shardBytes = 16_384
  var backing = [UInt8](repeating: 0, count: shardCount * shardBytes)
  var slotRecords = [CompressedSlot](repeating: CompressedSlot(), count: shardCount * 64)
  var shardRecords = [CompressedSegmentShard](repeating: CompressedSegmentShard(), count: shardCount)
  var positionRecords = [Int](repeating: 0, count: shardCount)

  backing.withUnsafeMutableBufferPointer { storage in
    slotRecords.withUnsafeMutableBufferPointer { slots in
      shardRecords.withUnsafeMutableBufferPointer { shards in
        positionRecords.withUnsafeMutableBufferPointer { positions in
          guard var pool = CompressedSegment(
            identity: 303, storage: storage, slots: slots, shards: shards,
            shardPositions: positions)
          else {
            Issue.record("16 KiB multi-shard pool")
            return
          }
          var frame = buffer(UInt64(shardBytes))
          var table = TestTable()
          var references: [CompressedPage] = []
          for index in 0..<65 {
            frame.data[0] = UInt8(index)
            guard let stored = pool.store(frame, tagged: false, table: &table) else {
              Issue.record("16 KiB store \(index)")
              return
            }
            references.append(stored)
          }
          #expect(references.count == 65)
          var output = buffer(UInt64(shardBytes))
          #expect(pool.restore(references[64], into: &output, tagged: false) == true)
          #expect(output.data[0] == 64)
          for reference in references { #expect(pool.discard(reference) == true) }
          #expect(pool.usedBytes == 0)
        }
      }
    }
  }
}

@Test func compressedCandidateCountsTrackAgeCodecSharingAndDiscard() {
  var workspace = ZstdWorkspace()
  var backing = [UInt8](repeating: 0, count: 4096)
  var slots = [CompressedSlot](repeating: .init(), count: 4)
  backing.withUnsafeMutableBufferPointer { bytes in
    slots.withUnsafeMutableBufferPointer { meta in
      guard var pool = CompressedSegment(identity: 417, storage: bytes, slots: meta) else {
        Issue.record("pool")
        return
      }
      var frame = buffer(4096)
      for i in frame.data.indices { frame.data[i] = 0x47 }
      var table = TestTable()
      guard let lz4 = pool.store(frame, tagged: false, table: &table),
        let other = pool.store(frame, tagged: false, table: &table)
      else {
        Issue.record("stores")
        return
      }

      // Fresh blocks are hot, so a cold rung has no candidates while the
      // whole live all-block and LZ4 classes are visible at age 255.
      #expect(pool.swapCandidateCount(coldThreshold: 0) == 0)
      #expect(pool.recompressCandidateCount(coldThreshold: 0) == 0)
      #expect(pool.swapCandidateCount(coldThreshold: 255) == 2)
      #expect(pool.recompressCandidateCount(coldThreshold: 255) == 2)

      pool.ageCompressedBlocks()
      #expect(pool.swapCandidateCount(coldThreshold: 126) == 0)
      #expect(pool.swapCandidateCount(coldThreshold: 127) == 2)
      #expect(pool.recompressCandidateCount(coldThreshold: 127) == 2)

      var scratch = buffer(4096)
      guard let zstd = pool.recompressZstd(lz4, scratch: &scratch, table: &table, workspace: &workspace)
      else {
        Issue.record("recompress")
        return
      }
      // Recompression preserves the block's age but moves it out of the LZ4
      // recompression class. It remains a swap candidate in the all-block class.
      #expect(pool.swapCandidateCount(coldThreshold: 127) == 2)
      #expect(pool.recompressCandidateCount(coldThreshold: 127) == 1)

      // Fault restoration is use and warms only that block. The zstd block is
      // still the single cold swap candidate, and no cold LZ4 candidate exists.
      #expect(pool.restore(other, into: &scratch, tagged: false) == true)
      #expect(pool.swapCandidateCount(coldThreshold: 127) == 1)
      #expect(pool.recompressCandidateCount(coldThreshold: 127) == 0)

      pool.ageCompressedBlocks()
      #expect(pool.swapCandidateCount(coldThreshold: 63) == 1)
      #expect(pool.swapCandidateCount(coldThreshold: 127) == 2)
      #expect(pool.recompressCandidateCount(coldThreshold: 127) == 1)

      // Sharing a compressed block does not make it two compressed-storage
      // candidates. Only the final reference drop leaves the age index.
      #expect(pool.retain(other) == true)
      #expect(pool.discard(other) == true)
      #expect(pool.swapCandidateCount(coldThreshold: 127) == 2)
      #expect(pool.recompressCandidateCount(coldThreshold: 127) == 1)
      #expect(pool.discard(other) == true)
      #expect(pool.swapCandidateCount(coldThreshold: 127) == 1)
      #expect(pool.recompressCandidateCount(coldThreshold: 127) == 0)
      #expect(pool.discard(zstd) == true)
      #expect(pool.swapCandidateCount(coldThreshold: 255) == 0)
      #expect(pool.recompressCandidateCount(coldThreshold: 255) == 0)
    }
  }
}

@Test func crossShardCompactionMovesBytesWithoutChangingCompressedIdentity() {
  let shardCount = 3
  var backing = [UInt8](repeating: 0, count: shardCount * 4096)
  var slotRecords = [CompressedSlot](repeating: CompressedSlot(), count: shardCount * 64)
  var shardRecords = [CompressedSegmentShard](repeating: CompressedSegmentShard(), count: shardCount)
  var positionRecords = [Int](repeating: 0, count: shardCount)

  backing.withUnsafeMutableBufferPointer { storage in
    slotRecords.withUnsafeMutableBufferPointer { slots in
      shardRecords.withUnsafeMutableBufferPointer { shards in
        positionRecords.withUnsafeMutableBufferPointer { positions in
          guard var pool = CompressedSegment(
            identity: 304, storage: storage, slots: slots, shards: shards,
            shardPositions: positions)
          else {
            Issue.record("compaction pool")
            return
          }
          var frame = buffer(4096)
          var table = TestTable()
          var references: [CompressedPage] = []
          for index in 0..<96 {
            frame.data[0] = UInt8(index)
            guard let stored = pool.store(frame, tagged: false, table: &table) else {
              Issue.record("store \(index)")
              return
            }
            references.append(stored)
          }

          // Free-space selection rotates tiny blocks across the shards, so
          // choose victim shard zero from observed storage rather than assuming
          // an artificial fill order. Move every one of its occupants into the
          // emptier of the other two shards. Stable slot ownership stays where
          // each block was first issued; only byte occupancy moves.
          var victimBlocks: [CompressedPage] = []
          for reference in references where pool.storageShard(of: reference) == 0 {
            victimBlocks.append(reference)
          }
          #expect(!victimBlocks.isEmpty)
          #expect(pool.moveCompressedBlock(victimBlocks[0], toShard: 0) == false)
          for reference in victimBlocks {
            let firstCount = pool.shardOccupancyCount(1) ?? Int.max
            let secondCount = pool.shardOccupancyCount(2) ?? Int.max
            let target = firstCount <= secondCount ? 1 : 2
            #expect(pool.moveCompressedBlock(reference, toShard: target) == true)
          }
          #expect(pool.shardUsedBytes(0) == 0)
          #expect(pool.shardOccupancyCount(0) == 0)
          #expect(pool.firstOccupant(ofShard: 0) == nil)
          #expect(pool.storageShard(of: victimBlocks[0]) != 0)

          var output = buffer(4096)
          for index in [0, 1, 31, 32, 63, 95] {
            #expect(pool.restore(references[index], into: &output, tagged: false) == true)
            #expect(output.data[0] == UInt8(index))
          }

          // Final discard removes bytes from the shard that currently holds
          // them, not from the shard that owns the stable slot. The pool still
          // returns exactly to empty.
          for reference in references { #expect(pool.discard(reference) == true) }
          #expect(pool.usedBytes == 0)
          #expect(pool.shardUsedBytes(0) == 0)
          #expect(pool.shardUsedBytes(1) == 0)
          #expect(pool.shardUsedBytes(2) == 0)
        }
      }
    }
  }
}

@Test func indexedEvacuationTargetsChooseExactBestFitWithoutShardScan() {
  let shardCount = 4
  var backing = [UInt8](repeating: 0, count: shardCount * 4096)
  var slotRecords = [CompressedSlot](repeating: CompressedSlot(), count: shardCount * 64)
  var shardRecords = [CompressedSegmentShard](repeating: CompressedSegmentShard(), count: shardCount)
  var positionRecords = [Int](repeating: 0, count: shardCount)
  var victimPositionRecords = [Int](repeating: 0, count: shardCount)
  var targetHeadRecords = [Int](repeating: -1, count: 4097)

  backing.withUnsafeMutableBufferPointer { storage in
    slotRecords.withUnsafeMutableBufferPointer { slots in
      shardRecords.withUnsafeMutableBufferPointer { shards in
        positionRecords.withUnsafeMutableBufferPointer { positions in
          victimPositionRecords.withUnsafeMutableBufferPointer { victimPositions in
            targetHeadRecords.withUnsafeMutableBufferPointer { targetHeads in
              guard var pool = CompressedSegment(
                identity: 509, storage: storage, slots: slots, shards: shards,
                shardPositions: positions, victimPositions: victimPositions,
                targetHeads: targetHeads)
              else {
                Issue.record("indexed evacuation pool")
                return
              }
              let hasTargetIndex = pool.hasEvacuationTargetIndex()
              #expect(hasTargetIndex)

              var frame = buffer(4096)
              var table = TestTable()
              var references: [CompressedPage] = []
              for index in 0..<64 {
                var random: UInt32 = UInt32(truncatingIfNeeded: index &* 747_796_405 &+ 2_891_234)
                let varyingBytes = (index % 11) * 16
                for byte in frame.data.indices {
                  if byte < varyingBytes {
                    random ^= random << 13
                    random ^= random >> 17
                    random ^= random << 5
                    frame.data[byte] = UInt8(truncatingIfNeeded: random)
                  } else {
                    frame.data[byte] = UInt8(truncatingIfNeeded: index &+ 1)
                  }
                }
                guard let stored = pool.store(frame, tagged: false, table: &table) else {
                  Issue.record("store \(index)")
                  return
                }
                references.append(stored)
              }

              var victim = -1
              for shard in 0..<shardCount where (pool.shardOccupancyCount(shard) ?? 0) >= 2 {
                victim = shard
                break
              }
              guard victim >= 0, let first = pool.firstOccupant(ofShard: victim),
                let second = pool.nextOccupant(after: first)
              else {
                Issue.record("victim occupants")
                return
              }

              var freeBefore = [Int](repeating: 0, count: shardCount)
              var occupancyBefore = [Int](repeating: 0, count: shardCount)
              var expectedShard = -1
              var expectedFree = Int.max
              for shard in 0..<shardCount {
                let free = pool.shardFreeBytes(shard) ?? 0
                let occupancy = pool.shardOccupancyCount(shard) ?? Int.max
                freeBefore[shard] = free
                occupancyBefore[shard] = occupancy
                if shard != victim, occupancy < 64,
                  free >= Int(first.storedBytes), free < expectedFree
                {
                  expectedShard = shard
                  expectedFree = free
                }
              }
              guard expectedShard >= 0 else {
                Issue.record("best-fit target missing")
                return
              }

              let report = pool.evacuateShard(victim: victim, blocks: 2)
              #expect(report.failed == 0)
              #expect(report.moved == 2)
              #expect(pool.lastEvacuationTargetShardVisits == 1)
              guard let firstTarget = pool.storageShard(of: first),
                let secondTarget = pool.storageShard(of: second)
              else {
                Issue.record("moved occupants missing")
                return
              }
              #expect(freeBefore[firstTarget] == expectedFree)
              #expect(firstTarget != victim)
              #expect(secondTarget != victim)

              // The second target is chosen after the first move has already
              // consumed packed free bytes. Requiring that target's exact
              // post-move best-fit key proves the bucket index is maintained
              // across movement rather than only initialized by stores.
              var freeForSecond = freeBefore
              var occupancyForSecond = occupancyBefore
              freeForSecond[firstTarget] -= Int(first.storedBytes)
              occupancyForSecond[firstTarget] += 1
              var expectedSecondFree = Int.max
              for shard in 0..<shardCount {
                let free = freeForSecond[shard]
                if shard != victim, occupancyForSecond[shard] < 64,
                  free >= Int(second.storedBytes), free < expectedSecondFree
                {
                  expectedSecondFree = free
                }
              }
              #expect(expectedSecondFree != Int.max)
              #expect(freeForSecond[secondTarget] == expectedSecondFree)

              for reference in references { #expect(pool.discard(reference) == true) }
              #expect(pool.usedBytes == 0)
            }
          }
        }
      }
    }
  }
}

@Test func compressedEvacuationNeverTargetsAnAlreadyEmptyShard() {
  var backing = [UInt8](repeating: 0, count: 4096 * 3)
  var slotRecords = [CompressedSlot](repeating: .init(), count: 3 * 64)
  var shardRecords = [CompressedSegmentShard](repeating: .init(), count: 3)
  var positionRecords = [Int](repeating: 0, count: 3)
  var victimPositionRecords = [Int](repeating: 0, count: 3)
  var targetHeadRecords = [Int](repeating: -1, count: 4097)
  backing.withUnsafeMutableBufferPointer { bytes in
    slotRecords.withUnsafeMutableBufferPointer { meta in
      shardRecords.withUnsafeMutableBufferPointer { shards in
        positionRecords.withUnsafeMutableBufferPointer { positions in
          victimPositionRecords.withUnsafeMutableBufferPointer { victims in
            targetHeadRecords.withUnsafeMutableBufferPointer { heads in
              guard var pool = CompressedSegment(
                identity: 23, storage: bytes, slots: meta, shards: shards,
                shardPositions: positions, victimPositions: victims, targetHeads: heads)
              else {
                Issue.record("pool")
                return
              }

              func frame(_ literals: Int, seed: UInt32) -> TestBytes {
                var result = buffer(4096)
                var x = seed
                for index in 0..<literals {
                  x ^= x << 13
                  x ^= x >> 17
                  x ^= x << 5
                  result.data[index] = UInt8(truncatingIfNeeded: x)
                }
                return result
              }

              // Store the victim first so heap placement begins it in shard
              // zero. The two smaller blocks together fit in shard one, but
              // leave less free room there than the victim's stored size.
              let smallFrame = frame(600, seed: 17)
              let largeFrame = frame(1900, seed: 29)
              let mediumFrame = frame(1700, seed: 43)
              var table = TestTable()
              guard let large = pool.store(largeFrame, tagged: false, table: &table),
                let medium = pool.store(mediumFrame, tagged: false, table: &table),
                let small = pool.store(smallFrame, tagged: false, table: &table)
              else {
                Issue.record("stores")
                return
              }

              // Pack the two smaller blocks into shard one and leave shard two
              // empty. Moving the victim into that empty shard would merely
              // exchange which shard is empty, not increase reclaimed storage.
              if pool.storageShard(of: small) != 1,
                !pool.moveCompressedBlock(small, toShard: 1)
              {
                Issue.record("move small")
                return
              }
              if pool.storageShard(of: medium) != 1,
                !pool.moveCompressedBlock(medium, toShard: 1)
              {
                Issue.record("move medium")
                return
              }
              if pool.storageShard(of: large) != 0,
                !pool.moveCompressedBlock(large, toShard: 0)
              {
                Issue.record("move large")
                return
              }
              guard let targetFree = pool.shardFreeBytes(1) else {
                Issue.record("target free")
                return
              }
              #expect(targetFree < Int(large.storedBytes))
              #expect(pool.shardOccupancyCount(2) == 0)
              #expect(pool.shardUsedBytes(2) == 0)

              let report = pool.evacuateShard(victim: 0, blocks: 1)
              #expect(report.attempted == 1)
              #expect(report.moved == 0)
              #expect(report.failed == 1)
              #expect(report.targetExhausted)
              #expect(pool.storageShard(of: large) == 0)
              #expect(pool.shardOccupancyCount(2) == 0)
              #expect(pool.shardUsedBytes(2) == 0)

              #expect(pool.discard(small) == true)
              #expect(pool.discard(large) == true)
              #expect(pool.discard(medium) == true)
              #expect(pool.usedBytes == 0)
            }
          }
        }
      }
    }
  }
}
