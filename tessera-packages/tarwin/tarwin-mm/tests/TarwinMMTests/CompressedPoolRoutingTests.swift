import TarwinMM
import Testing

private func withRoutingMemorySpace(_ body: (borrowing MemoryObjectSpace) -> Void) {
  let objectCount = 4
  let pageCapacity = 2
  let pageSlots = 8
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: objectCount)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: objectCount * pageCapacity)
  var pages = [MemoryPageSlot](repeating: MemoryPageSlot(), count: pageSlots)
  var memoryIndex = MemoryObjectSpaceIndex()
  var reserveWords = [UInt64](repeating: 0, count: 1)
  reserveWords[0] = UInt64(3) << 6
  let backing = UnsafeMutableRawPointer.allocate(byteCount: pageSlots * 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pages.withUnsafeMutableBufferPointer { pageBuffer in
        reserveWords.withUnsafeBufferPointer { reserve in
          let bytes = UnsafeMutableRawBufferPointer(start: backing, count: pageSlots * 4096)
          guard let space = MemoryObjectSpace(
            objects: objects, entries: entries, pages: pageBuffer, bytes: bytes,
            index: &memoryIndex,
            pageCapacity: pageCapacity, pageSize: 4096, contiguousReserve: reserve)
          else {
            Issue.record("memory object space setup")
            return
          }
          body(space)
        }
      }
    }
  }
}

private final class RoutedCompressedSegments {
  let primaryStorage = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
  let secondaryStorage = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
  let primarySlots = UnsafeMutablePointer<CompressedSlot>.allocate(capacity: 8)
  let secondarySlots = UnsafeMutablePointer<CompressedSlot>.allocate(capacity: 8)
  let primary = UnsafeMutablePointer<CompressedSegment>.allocate(capacity: 1)
  let secondary = UnsafeMutablePointer<CompressedSegment>.allocate(capacity: 1)
  var references = [CompressedPoolReference]()

  init() {
    primarySlots.initialize(repeating: CompressedSlot(), count: 8)
    secondarySlots.initialize(repeating: CompressedSlot(), count: 8)
    primary.initialize(
      to: CompressedSegment(
        identity: 71,
        storage: UnsafeMutableBufferPointer(start: primaryStorage, count: 4096),
        slots: UnsafeMutableBufferPointer(start: primarySlots, count: 8))!)
    secondary.initialize(
      to: CompressedSegment(
        identity: 97,
        storage: UnsafeMutableBufferPointer(start: secondaryStorage, count: 4096),
        slots: UnsafeMutableBufferPointer(start: secondarySlots, count: 8))!)
    references = [
      CompressedPoolReference(directoryIndex: 0, segment: primary),
      CompressedPoolReference(directoryIndex: 1, segment: secondary),
    ]
  }

  deinit {
    primary.deinitialize(count: 1)
    secondary.deinitialize(count: 1)
    primary.deallocate()
    secondary.deallocate()
    primarySlots.deinitialize(count: 8)
    secondarySlots.deinitialize(count: 8)
    primarySlots.deallocate()
    secondarySlots.deallocate()
    primaryStorage.deallocate()
    secondaryStorage.deallocate()
  }
}


@Test func compressedPoolPopulationLookupAndValidationAreExact() {
  let segments = RoutedCompressedSegments()
  segments.references.withUnsafeMutableBufferPointer { referenceBuffer in
    guard let population = CompressedPoolReferences(references: referenceBuffer) else {
      Issue.record("population setup")
      return
    }
    #expect(population.count == 2)
    #expect(population.pool(forIdentity: 71) == segments.primary)
    #expect(population.pool(forIdentity: 97) == segments.secondary)
    #expect(population.pool(forIdentity: 42) == nil)
    #expect(population.pool(atDirectoryIndex: 0) == segments.primary)
    #expect(population.pool(atDirectoryIndex: 1) == segments.secondary)
    #expect(population.pool(atDirectoryIndex: 2) == nil)
  }

  var empty = [CompressedPoolReference]()
  empty.withUnsafeMutableBufferPointer { referenceBuffer in
    #expect(CompressedPoolReferences(references: referenceBuffer) == nil)
  }
  var identityAlias = segments.references
  identityAlias[1] = CompressedPoolReference(directoryIndex: 2, segment: segments.primary)
  identityAlias.withUnsafeMutableBufferPointer { referenceBuffer in
    #expect(CompressedPoolReferences(references: referenceBuffer) == nil)
  }
  var indexAlias = segments.references
  indexAlias[1] = CompressedPoolReference(directoryIndex: 0, segment: segments.secondary)
  indexAlias.withUnsafeMutableBufferPointer { referenceBuffer in
    #expect(CompressedPoolReferences(references: referenceBuffer) == nil)
  }
}

@Test func compressedPagesAcrossSegmentsResolveCloneAndDestroyByIdentity() {
  withRoutingMemorySpace { space in
    let segments = RoutedCompressedSegments()
    segments.references.withUnsafeMutableBufferPointer { referenceBuffer in
      guard let population = CompressedPoolReferences(references: referenceBuffer) else {
        Issue.record("population setup")
        return
      }
      guard let object = space.create(kind: .anonymous, pages: 2) else {
        Issue.record("object creation")
        return
      }
      let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 8192)
      defer { inputMemory.deallocate() }
      for index in 0..<4096 { inputMemory[index] = 0x51 }
      for index in 4096..<8192 { inputMemory[index] = 0x6e }
      let written = space.write(
        object, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 8192))
      #expect(written)

      let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
      defer { scratchMemory.deallocate() }
      let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
      var table = TestTable()
      let firstCompressed = space.compressPage(
        object, page: 0, tagged: false, scratch: scratch,
        pool: &segments.primary.pointee, table: &table)
      let secondCompressed = space.compressPage(
        object, page: 1, tagged: false, scratch: scratch,
        pool: &segments.secondary.pointee, table: &table)
      #expect(firstCompressed && secondCompressed)
      #expect(space.backingIdentity(of: object, page: 0)?.compressed?.segmentIdentity == 71)
      #expect(space.backingIdentity(of: object, page: 1)?.compressed?.segmentIdentity == 97)

      // Fault resolution takes the same exact-issuer path. The swap ledger is
      // present because object fault resolution owns every backing state,
      // although these two compressed pages never consult it.
      var keyBytes = [UInt8](repeating: 0x53, count: 32)
      var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 1)
      let compressedScratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
      let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
      defer {
        compressedScratchMemory.deallocate()
        nonceMemory.deallocate()
      }
      let compressedScratch = UnsafeMutableBufferPointer(start: compressedScratchMemory, count: 4096)
      let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
      let faultsResolved = keyBytes.withUnsafeMutableBufferPointer { keyBuffer -> Bool in
        guard let key = BootSwapKey(key: keyBuffer) else { return false }
        return swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer -> Bool in
          var ledger = SwapLedger(slots: swapSlotBuffer)
          let first = space.resolveFault(
            object, page: 0, writable: false, frameScratch: scratch,
            compressedPool: &segments.primary.pointee,
            ledger: &ledger, key: key, swapInput: { _ in nil },
            compressedScratch: compressedScratch, nonceScratch: nonceScratch,
            compressedPools: population)
          let second = space.resolveFault(
            object, page: 1, writable: false, frameScratch: scratch,
            compressedPool: &segments.primary.pointee,
            ledger: &ledger, key: key, swapInput: { _ in nil },
            compressedScratch: compressedScratch, nonceScratch: nonceScratch,
            compressedPools: population)
          return first == .mapReadOnly && second == .mapReadOnly
        }
      }
      #expect(faultsResolved)
      #expect(space.pageCompressed(object, page: 0) == false)
      #expect(space.pageCompressed(object, page: 1) == false)
      let faultedFirstRecompressed = space.compressPage(
        object, page: 0, tagged: false, scratch: scratch,
        pool: &segments.primary.pointee, table: &table)
      let faultedSecondRecompressed = space.compressPage(
        object, page: 1, tagged: false, scratch: scratch,
        pool: &segments.secondary.pointee, table: &table)
      #expect(faultedFirstRecompressed && faultedSecondRecompressed)

      // Exact identity routing is not trial-and-error: cloning with only the
      // primary legacy pool refuses because the second block's issuer is
      // absent, while the population-owned form retains both issuers.
      let legacyClone = space.clone(object, compressedPool: &segments.primary.pointee)
      #expect(legacyClone == nil)
      guard let clone = space.clone(
        object, compressedPool: &segments.primary.pointee, compressedPools: population)
      else {
        Issue.record("multi-segment clone")
        return
      }
      let firstReference = space.backingIdentity(of: object, page: 0)?.compressed
      let secondReference = space.backingIdentity(of: object, page: 1)?.compressed
      let firstReferences = firstReference.map {
        segments.primary.pointee.references($0)
      }
      let secondReferences = secondReference.map {
        segments.secondary.pointee.references($0)
      }
      #expect(firstReferences == 2 && secondReferences == 2)

      let destroyedClone = space.destroy(
        clone, compressedPool: &segments.primary.pointee, compressedPools: population)
      let firstAfterCloneDestroy = firstReference.map {
        segments.primary.pointee.references($0)
      }
      let secondAfterCloneDestroy = secondReference.map {
        segments.secondary.pointee.references($0)
      }
      #expect(destroyedClone)
      #expect(firstAfterCloneDestroy == 1 && secondAfterCloneDestroy == 1)

      // Backing-transparent restoration crosses both segment identities in
      // one logical object read, then destroy drops the remaining reference
      // in each issuer rather than in the primary segment alone.
      let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 8192)
      defer { outputMemory.deallocate() }
      outputMemory.initialize(repeating: 0, count: 8192)
      let output = UnsafeMutableRawBufferPointer(start: outputMemory, count: 8192)
      let transparentRead = space.read(
        object, offset: 0, into: output, scratch: scratch,
        compressedPool: &segments.primary.pointee, compressedPools: population)
      #expect(transparentRead)
      #expect(outputMemory[0] == 0x51 && outputMemory[4096] == 0x6e)

      let recompressedFirst = space.compressPage(
        object, page: 0, tagged: false, scratch: scratch,
        pool: &segments.primary.pointee, table: &table)
      let recompressedSecond = space.compressPage(
        object, page: 1, tagged: false, scratch: scratch,
        pool: &segments.secondary.pointee, table: &table)
      #expect(recompressedFirst && recompressedSecond)
      let destroyedObject = space.destroy(
        object, compressedPool: &segments.primary.pointee, compressedPools: population)
      #expect(destroyedObject)
      #expect(segments.primary.pointee.usedBytes == 0)
      #expect(segments.secondary.pointee.usedBytes == 0)
    }
  }
}


/// The legacy uniform reclaim step still produces compressed blocks only in
/// its explicit pool, but a volatile object already backed by another exact
/// segment must be discardable when the fixed population is present.
@Test func legacyVolatilePurgeDropsBackingInItsIssuingSegment() {
  withRoutingMemorySpace { space in
    let segments = RoutedCompressedSegments()
    segments.references.withUnsafeMutableBufferPointer { referenceBuffer in
      guard let population = CompressedPoolReferences(references: referenceBuffer) else {
        Issue.record("population setup")
        return
      }
      guard let object = space.create(kind: .anonymous, pages: 1) else {
        Issue.record("object creation")
        return
      }
      var input = [UInt8](repeating: 0x63, count: 4096)
      let written = input.withUnsafeBytes { bytes in
        space.write(object, offset: 0, from: bytes)
      }
      #expect(written)

      let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
      let compressedScratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
      let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
      defer {
        scratchMemory.deallocate()
        compressedScratchMemory.deallocate()
        nonceMemory.deallocate()
      }
      let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
      let compressedScratch = UnsafeMutableBufferPointer(start: compressedScratchMemory, count: 4096)
      let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
      var table = TestTable()
      #expect(
        space.compressPage(
          object, page: 0, tagged: false, scratch: scratch,
          pool: &segments.secondary.pointee, table: &table))
      #expect(space.markPurgeable(object, volatile: true) == true)
      let compressedBytesBefore = segments.secondary.pointee.usedBytes
      #expect(compressedBytesBefore > 0)

      var keyBytes = [UInt8](repeating: 0x53, count: 32)
      var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 1)
      let outcomes = keyBytes.withUnsafeMutableBufferPointer { keyBuffer -> (ReclaimMechanism?, ReclaimMechanism?, Int?) in
        guard let key = BootSwapKey(key: keyBuffer) else { return (nil, nil, nil) }
        return swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer -> (ReclaimMechanism?, ReclaimMechanism?, Int?) in
          var ledger = SwapLedger(slots: swapSlotBuffer)
          let legacy = space.reclaimStep(
            compressedPool: &segments.primary.pointee,
            ledger: &ledger, key: key, device: .phone, coldThreshold: 0,
            frameScratch: scratch, compressedScratch: compressedScratch,
            swapOutput: { _ in nil }, nonceScratch: nonceScratch, table: &table,
            unpinFilePage: nil) { _, _ in true }
          let secondaryBytesAfterLegacy = segments.secondary.pointee.usedBytes
          let routed = space.reclaimStep(
            compressedPool: &segments.primary.pointee,
            ledger: &ledger, key: key, device: .phone, coldThreshold: 0,
            frameScratch: scratch, compressedScratch: compressedScratch,
            swapOutput: { _ in nil }, nonceScratch: nonceScratch, table: &table,
            compressedPools: population, unpinFilePage: nil) { _, _ in true }
          return (legacy, routed, secondaryBytesAfterLegacy)
        }
      }
      #expect(outcomes.0 == .exhausted)
      #expect(outcomes.2 == compressedBytesBefore)
      #expect(outcomes.1 == .purgeVolatile)
      #expect(segments.secondary.pointee.usedBytes == 0)
      #expect(segments.primary.pointee.usedBytes == 0)
    }
  }
}


@Test func foreignCompressedOwnerFailsDestroyBeforeMutation() {
  withRoutingMemorySpace { space in
    let segments = RoutedCompressedSegments()
    segments.references.withUnsafeMutableBufferPointer { referenceBuffer in
      guard let population = CompressedPoolReferences(references: referenceBuffer) else {
        Issue.record("population setup")
        return
      }
      guard let object = space.create(kind: .anonymous, pages: 2) else {
        Issue.record("object creation")
        return
      }
      var input = [UInt8](repeating: 0, count: 8192)
      for index in 0..<4096 { input[index] = 0x41 }
      for index in 4096..<8192 { input[index] = 0x62 }
      let written = input.withUnsafeBytes { bytes in
        space.write(object, offset: 0, from: bytes)
      }
      #expect(written)

      let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
      defer { scratchMemory.deallocate() }
      let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
      var table = TestTable()
      let firstCompressed = space.compressPage(
        object, page: 0, tagged: false, scratch: scratch,
        pool: &segments.primary.pointee, table: &table)
      let secondCompressed = space.compressPage(
        object, page: 1, tagged: false, scratch: scratch,
        pool: &segments.secondary.pointee, table: &table)
      #expect(firstCompressed && secondCompressed)
      let primaryBytesBefore = segments.primary.pointee.usedBytes
      let secondaryBytesBefore = segments.secondary.pointee.usedBytes

      // Without the population the secondary issuer is foreign. Destruction
      // must validate every compressed reference before dropping anything:
      // the primary reference is not retired merely because it appeared
      // first in page order.
      let legacyDestroy = space.destroy(object, compressedPool: &segments.primary.pointee)
      #expect(legacyDestroy == false)
      let survivingPages = space.info(object)?.pages
      #expect(survivingPages == 2)
      #expect(space.backingIdentity(of: object, page: 0)?.compressed?.segmentIdentity == 71)
      #expect(space.backingIdentity(of: object, page: 1)?.compressed?.segmentIdentity == 97)
      #expect(segments.primary.pointee.usedBytes == primaryBytesBefore)
      #expect(segments.secondary.pointee.usedBytes == secondaryBytesBefore)

      let routedDestroy = space.destroy(
        object, compressedPool: &segments.primary.pointee, compressedPools: population)
      #expect(routedDestroy)
      #expect(segments.primary.pointee.usedBytes == 0)
      #expect(segments.secondary.pointee.usedBytes == 0)
    }
  }
}

/// Shape mutations use the same issuer identity as destruction: shrinking
/// and decommitting a secondary-backed page releases storage in the
/// secondary even though the caller's producer pool is the primary.

@Test func resizeAndDecommitDropBackingInTheirIssuingSegments() {
  withRoutingMemorySpace { space in
    let segments = RoutedCompressedSegments()
    segments.references.withUnsafeMutableBufferPointer { referenceBuffer in
      guard let population = CompressedPoolReferences(references: referenceBuffer) else {
        Issue.record("population setup")
        return
      }
      guard let object = space.create(kind: .anonymous, pages: 2) else {
        Issue.record("object creation")
        return
      }
      var input = [UInt8](repeating: 0x71, count: 8192)
      for index in 4096..<8192 { input[index] = 0x37 }
      let written = input.withUnsafeBytes { bytes in
        space.write(object, offset: 0, from: bytes)
      }
      #expect(written)
      let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
      defer { scratchMemory.deallocate() }
      let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
      var table = TestTable()
      #expect(
        space.compressPage(
          object, page: 0, tagged: false, scratch: scratch,
          pool: &segments.primary.pointee, table: &table))
      #expect(
        space.compressPage(
          object, page: 1, tagged: false, scratch: scratch,
          pool: &segments.secondary.pointee, table: &table))
      #expect(segments.primary.pointee.usedBytes > 0)
      #expect(segments.secondary.pointee.usedBytes > 0)

      let resizedDown = space.resize(
        object, pages: 1, compressedPool: &segments.primary.pointee,
        compressedPools: population)
      #expect(resizedDown)
      #expect(segments.primary.pointee.usedBytes > 0)
      #expect(segments.secondary.pointee.usedBytes == 0)

      let resizedUp = space.resize(
        object, pages: 2, compressedPool: &segments.primary.pointee,
        compressedPools: population)
      #expect(resizedUp)
      let rewrittenSecondPage = input.withUnsafeBytes { bytes in
        space.write(object, offset: 4096, from: UnsafeRawBufferPointer(rebasing: bytes[4096..<8192]))
      }
      #expect(rewrittenSecondPage)
      #expect(
        space.compressPage(
          object, page: 1, tagged: false, scratch: scratch,
          pool: &segments.secondary.pointee, table: &table))
      #expect(segments.secondary.pointee.usedBytes > 0)
      let decommitted = space.decommit(
        object, pageRange: 1..<2, compressedPool: &segments.primary.pointee,
        compressedPools: population)
      #expect(decommitted)
      #expect(segments.secondary.pointee.usedBytes == 0)
      #expect(segments.primary.pointee.usedBytes > 0)

      let destroyed = space.destroy(
        object, compressedPool: &segments.primary.pointee, compressedPools: population)
      #expect(destroyed)
      #expect(segments.primary.pointee.usedBytes == 0)
      #expect(segments.secondary.pointee.usedBytes == 0)
    }
  }
}


/// Compressed swap victim selection is pool-wide, not primary-first. The
/// secondary block is colder than the primary block, so the first routed
/// swap must retire the secondary block even though the caller's producer
/// pool is the primary; after it is gone the next step can retire the
/// primary block in its own segment.
@Test func legacyCompressedSwapSelectsColdestVictimAcrossSegmentsExactly() {
  withRoutingMemorySpace { space in
    let segments = RoutedCompressedSegments()
    segments.references.withUnsafeMutableBufferPointer { referenceBuffer in
      guard let population = CompressedPoolReferences(references: referenceBuffer) else {
        Issue.record("population setup")
        return
      }
      guard let object = space.create(kind: .anonymous, pages: 2) else {
        Issue.record("object creation")
        return
      }
      var input = [UInt8](repeating: 0x39, count: 8192)
      for index in 4096..<8192 { input[index] = 0x64 }
      #expect(input.withUnsafeBytes { space.write(object, offset: 0, from: $0) })
      let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
      let compressedScratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
      let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
      let imageMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 8192)
      defer {
        scratchMemory.deallocate()
        compressedScratchMemory.deallocate()
        nonceMemory.deallocate()
        imageMemory.deallocate()
      }
      let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
      let compressedScratch = UnsafeMutableBufferPointer(start: compressedScratchMemory, count: 4096)
      let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
      var table = TestTable()
      #expect(space.compressPage(
        object, page: 0, tagged: false, scratch: scratch,
        pool: &segments.primary.pointee, table: &table))
      #expect(space.compressPage(
        object, page: 1, tagged: false, scratch: scratch,
        pool: &segments.secondary.pointee, table: &table))
      for _ in 0..<4 { segments.secondary.pointee.ageCompressedBlocks() }

      var keyBytes = [UInt8](repeating: 0x53, count: 32)
      var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 2)
      let outcomes = keyBytes.withUnsafeMutableBufferPointer {
        keyBuffer -> (ReclaimMechanism?, ReclaimMechanism?) in
        guard let key = BootSwapKey(key: keyBuffer) else { return (nil, nil) }
        return swapSlots.withUnsafeMutableBufferPointer {
          swapSlotBuffer -> (ReclaimMechanism?, ReclaimMechanism?) in
          var ledger = SwapLedger(slots: swapSlotBuffer)
          let swapOutput: SwapFrameSink = { slot in
            guard slot >= 0 && slot < 2 else { return nil }
            return UnsafeMutableBufferPointer(start: imageMemory + slot * 4096, count: 4096)
          }
          let first = space.reclaimStep(
            compressedPool: &segments.primary.pointee,
            ledger: &ledger, key: key, device: .laptop, coldThreshold: .max,
            frameScratch: scratch, compressedScratch: compressedScratch,
            swapOutput: swapOutput, nonceScratch: nonceScratch, table: &table,
            compressedPools: population, unpinFilePage: nil) { _, _ in true }
          let second = space.reclaimStep(
            compressedPool: &segments.primary.pointee,
            ledger: &ledger, key: key, device: .laptop, coldThreshold: .max,
            frameScratch: scratch, compressedScratch: compressedScratch,
            swapOutput: swapOutput, nonceScratch: nonceScratch, table: &table,
            compressedPools: population, unpinFilePage: nil) { _, _ in true }
          return (first, second)
        }
      }
      #expect(outcomes.0 == .swap)
      #expect(outcomes.1 == .swap)
      #expect(space.backingIdentity(of: object, page: 1)?.storage == .swapSlot)
      #expect(segments.secondary.pointee.usedBytes == 0)
      #expect(space.backingIdentity(of: object, page: 0)?.storage == .swapSlot)
      #expect(segments.primary.pointee.usedBytes == 0)
    }
  }
}
