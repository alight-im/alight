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
        #expect(pool.discard(a) == true)
        #expect(pool.discard(a) == false)
        guard let c = pool.store(plain, tagged: false, table: &table) else { Issue.record(); return }
        #expect(pool.restore(a, into: &plain, tagged: false) == false)
        #expect(pool.restore(b, into: &plain, tagged: false) == false)
        var output = buffer(tagged.size)
        #expect(pool.restore(b, into: &output, tagged: true) == true)
        #expect(output.data == tagged.data)
        #expect(pool.discard(c) == true)
        #expect(pool.discard(b) == true)
        #expect(pool.usedBytes == 0)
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
  var backing = [UInt8](repeating: 0, count: 4096)
  var slots = [CompressedSlot](repeating: .init(), count: 3)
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
      guard let zstd = pool.recompressZstd(lz4, scratch: &scratch) else {
        Issue.record("recompress")
        return
      }
      #expect(pool.codec(zstd) == .zstdLevel1Background)
      #expect(pool.codec(lz4) == nil)
      var restored = buffer(4096)
      let restoredOK = pool.restore(zstd, into: &restored, tagged: false)
      #expect(restoredOK)
      #expect(restored.data == frame.data)
      let missing = pool.recompressZstd(lz4, scratch: &scratch)
      #expect(missing == nil)
      var sparse = buffer(4096)
      for i in stride(from: 0, to: 4096, by: 16) { sparse.data[i] = 0x62 }
      guard let sparseLz4 = pool.store(sparse, tagged: false, table: &table) else {
        Issue.record("sparse lz4")
        return
      }
      let sparseRecompressed = pool.recompressZstd(sparseLz4, scratch: &scratch)
      #expect(sparseRecompressed == nil)
      #expect(pool.codec(sparseLz4) == .lz4Reclaim)
      var sparseRestored = buffer(4096)
      let sparseOK = pool.restore(sparseLz4, into: &sparseRestored, tagged: false)
      #expect(sparseOK && sparseRestored.data == sparse.data)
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
      let finalDrop = pool.discard(page)
      let invalid = pool.codec(page)
      let thirdDrop = pool.discard(page)
      #expect(finalDrop && invalid == nil && !thirdDrop)
      #expect(pool.usedBytes == 0)
    }
  }
}


@Test func backgroundCompactorCandidatesReflectCompressedAge() {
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
      guard let zstd = pool.recompressZstd(page, scratch: &scratch) else {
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
