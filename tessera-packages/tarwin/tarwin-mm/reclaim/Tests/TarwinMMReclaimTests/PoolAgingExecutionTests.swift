import TarwinMM
import TarwinMMReclaim
import Testing

/// Pool-wide aging visits every memory-resident compressed segment exactly
/// once in directory order, including one being compacted, while swapped-out
/// records are write-out state rather than compressed memory to age.
@Test func poolAgingEpochAgesEveryMemoryResidentSegmentOnceAndSkipsSwapped() {
  var poolBytesA = [UInt8](repeating: 0, count: 4096)
  var poolBytesB = [UInt8](repeating: 0, count: 4096)
  var slotsA = [CompressedSlot](repeating: CompressedSlot(), count: 64)
  var slotsB = [CompressedSlot](repeating: CompressedSlot(), count: 64)
  var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 4)
  poolBytesA.withUnsafeMutableBufferPointer { storageA in
    poolBytesB.withUnsafeMutableBufferPointer { storageB in
      slotsA.withUnsafeMutableBufferPointer { slotBufferA in
        slotsB.withUnsafeMutableBufferPointer { slotBufferB in
          directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
            guard var poolA = CompressedSegment(
              identity: 1701, storage: storageA, slots: slotBufferA),
              var poolB = CompressedSegment(
                identity: 1702, storage: storageB, slots: slotBufferB)
            else { Issue.record("pool"); return }
            var directory = CompressedPoolDirectory(records: directoryBuffer)
            guard let indexA = directory.register(capacity: 4096),
              let indexB = directory.register(capacity: 4096),
              let indexSwapped = directory.register(capacity: 4096)
            else { Issue.record("register"); return }
            guard directory.beginCompaction(indexB, epoch: 1),
              directory.noteSwapped(indexSwapped)
            else { Issue.record("state"); return }

            let frame = reclaimTestBuffer(4096, fill: 0x62)
            var table = ReclaimTestTable()
            guard let refA = poolA.store(frame, tagged: false, table: &table),
              let refB = poolB.store(frame, tagged: false, table: &table)
            else { Issue.record("store"); return }

            var accesses = [Int]()
            let report = executeCompressedPoolAgingEpoch(
              directory: &directory,
              withPoolSegment: { index, body in
                accesses.append(index)
                if index == indexA { body(&poolA); return true }
                if index == indexB { body(&poolB); return true }
                return false
              })

            #expect(accesses == [indexA, indexB])
            let observedNoncopyable50 = report.recordsExamined == UInt32(directory.capacity)
            #expect(observedNoncopyable50)
            #expect(report.segmentsSelected == 2)
            #expect(report.segmentsAged == 2)
            #expect(report.compressedPagesAged == 2)
            #expect(report.coldestAge == 127)
            #expect(!report.segmentMissing)
            #expect(poolA.accessAge(refA) == 127)
            #expect(poolB.accessAge(refB) == 127)
            let observedNoncopyable58 = directory.record(indexA)?.coldestAge == 127
            #expect(observedNoncopyable58)
            let observedNoncopyable59 = directory.record(indexB)?.coldestAge == 127
            #expect(observedNoncopyable59)
            let observedNoncopyable60 = directory.record(indexA)?.pageCount == 1
            #expect(observedNoncopyable60)
            let observedNoncopyable61 = directory.record(indexB)?.pageCount == 1
            #expect(observedNoncopyable61)
            let observedNoncopyable62 = directory.totalPages == 2
            #expect(observedNoncopyable62)
          }
        }
      }
    }
  }
}

/// The complete pool epoch runs resident aging even when the compressed pool
/// itself has no segments: a resident page hot before the epoch reaches the
/// exactly halved age afterward, and no segment access is invented.
@Test func poolAgingEpochRunsResidentHalfWithoutCompressedSegments() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 1)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 1)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { backing.deallocate() }

  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 4096)
        guard let space = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
        else { Issue.record("space"); return }
        guard let object = space.create(kind: .anonymous, pages: 1)
        else { Issue.record("create"); return }
        var byte: UInt8 = 0x63
        #expect(withUnsafeBytes(of: &byte) { space.write(object, offset: 0, from: $0) })
        #expect(space.compressionCandidate(coldThreshold: 127) == nil)

        var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 1)
        directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
          var directory = CompressedPoolDirectory(records: directoryBuffer)
          var accesses = 0
          let report = executePoolAgingEpoch(
            space: space, directory: &directory,
            withPoolSegment: { _, _ in
              accesses += 1
              return false
            })

          #expect(accesses == 0)
          #expect(report.segmentsSelected == 0)
          #expect(report.segmentsAged == 0)
          #expect(space.compressionCandidate(coldThreshold: 127)?.handle == object)
        }
      }
    }
  }
}

/// A selected record naming no live segment is invariant failure evidence:
/// aging already completed stays completed, the missing segment ends the
/// epoch, and later segments are neither accessed nor silently aged.
@Test func poolAgingEpochStopsAtMissingSegmentWithoutHidingPartialEpoch() {
  var poolBytesA = [UInt8](repeating: 0, count: 4096)
  var poolBytesC = [UInt8](repeating: 0, count: 4096)
  var slotsA = [CompressedSlot](repeating: CompressedSlot(), count: 64)
  var slotsC = [CompressedSlot](repeating: CompressedSlot(), count: 64)
  var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 3)
  poolBytesA.withUnsafeMutableBufferPointer { storageA in
    poolBytesC.withUnsafeMutableBufferPointer { storageC in
      slotsA.withUnsafeMutableBufferPointer { slotBufferA in
        slotsC.withUnsafeMutableBufferPointer { slotBufferC in
          directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
            guard var poolA = CompressedSegment(
              identity: 1703, storage: storageA, slots: slotBufferA),
              var poolC = CompressedSegment(
                identity: 1704, storage: storageC, slots: slotBufferC)
            else { Issue.record("pool"); return }
            var directory = CompressedPoolDirectory(records: directoryBuffer)
            guard let indexA = directory.register(capacity: 4096),
              let missing = directory.register(capacity: 4096),
              let indexC = directory.register(capacity: 4096)
            else { Issue.record("register"); return }

            let frame = reclaimTestBuffer(4096, fill: 0x64)
            var table = ReclaimTestTable()
            guard let refA = poolA.store(frame, tagged: false, table: &table),
              let refC = poolC.store(frame, tagged: false, table: &table)
            else { Issue.record("store"); return }

            var accesses = [Int]()
            let report = executeCompressedPoolAgingEpoch(
              directory: &directory,
              withPoolSegment: { index, body in
                accesses.append(index)
                if index == indexA { body(&poolA); return true }
                if index == indexC { body(&poolC); return true }
                return false
              })

            #expect(accesses == [indexA, missing])
            #expect(report.recordsExamined == UInt32(missing + 1))
            #expect(report.segmentsSelected == 2)
            #expect(report.segmentsAged == 1)
            #expect(report.compressedPagesAged == 1)
            #expect(report.segmentMissing)
            #expect(poolA.accessAge(refA) == 127)
            #expect(poolC.accessAge(refC) == 255)
            let observedNoncopyable165 = directory.record(indexA)?.coldestAge == 127
            #expect(observedNoncopyable165)
            let observedNoncopyable166 = directory.record(indexC)?.coldestAge == 0
            #expect(observedNoncopyable166)
          }
        }
      }
    }
  }
}
