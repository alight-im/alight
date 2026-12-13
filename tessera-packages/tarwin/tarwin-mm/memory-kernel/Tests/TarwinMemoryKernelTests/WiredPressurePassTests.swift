import Foundation
import KCore
import TarwinMM
import TarwinMMReclaim
import TarwinMMVirt
import TarwinMMVirtReclaim
import XCTest

@testable import TarwinMemoryKernel

/// Exact requests the test's governed swap-file backing received. The log is
/// separate from the ownership fixture so the extension closure can capture it
/// before the fixture is fully initialized.
private final class SwapFileGrowthLog: @unchecked Sendable {
  private(set) var requests: [(slots: UInt64, bytes: UInt64)] = []
  var refuse = false

  func extend(_ slots: UInt64, bytes: UInt64) -> Bool {
    requests.append((slots: slots, bytes: bytes))
    return !refuse
  }
}

/// Late binding used by backing-specific publisher tests: the publisher
/// closure must exist before the ownership fixture, while the host it writes
/// through can exist only after that fixture has supplied the accounting edge.
private final class PublisherHostBox: @unchecked Sendable {
  var host: Host?
}

/// Exact frame metadata a backing-specific publisher observed before it
/// committed the frame to the host's fixed memory-image swap backing.
private final class SwapPublicationLog: @unchecked Sendable {
  private(set) var attempts:
    [(logicalBytes: Int, tagged: Bool, codec: CompressedCodec, compressedBytes: Int)] = []
  private(set) var frames:
    [(logicalBytes: Int, tagged: Bool, codec: CompressedCodec, compressedBytes: Int)] = []
  /// Ledger publication window observed inside each attempt, before that
  /// attempt commits or refuses the frame.
  private(set) var attemptWindows: [Int] = []

  func recordAttempt(
    logicalBytes: Int, tagged: Bool, codec: CompressedCodec, compressedBytes: Int,
    publishedSlots: Int
  ) {
    attempts.append(
      (logicalBytes: logicalBytes, tagged: tagged, codec: codec,
       compressedBytes: compressedBytes))
    attemptWindows.append(publishedSlots)
  }

  func record(logicalBytes: Int, tagged: Bool, codec: CompressedCodec, compressedBytes: Int) {
    frames.append(
      (logicalBytes: logicalBytes, tagged: tagged, codec: codec,
       compressedBytes: compressedBytes))
  }
}

/// A backing-specific publisher whose durable edge is the host composition's
/// ordinary fixed memory image. The indirection is deliberate: production
/// must thread the publisher port, while the test still restores through the
/// same bytes and ledger the host's memory owner reads.
private func fixedImageSwapPublisher(
  box: PublisherHostBox, log: SwapPublicationLog
) -> SwapSlotPublisher {
  { input, logicalBytes, tagged, codec, writeLedger, writeKey, writeNonce in
    log.recordAttempt(
      logicalBytes: logicalBytes, tagged: tagged, codec: codec,
      compressedBytes: input.count, publishedSlots: writeLedger.publishedSlotCount())
    guard let host = box.host, let providers = host.composition.pointee.backingProviders
    else { return nil }
    let slot = swapWriteFrame(
      ledger: &writeLedger, key: writeKey, compressed: input,
      logicalBytes: logicalBytes, tagged: tagged, codec: codec,
      swapOutput: providers.swapOutput, nonceScratch: writeNonce)
    if slot != nil {
      log.record(
        logicalBytes: logicalBytes, tagged: tagged, codec: codec,
        compressedBytes: input.count)
    }
    return slot
  }
}

/// Pinned ownership of one wired measured-pressure-pass composition: the
/// compressed-pool directory, the pass state, the fault director translations
/// are published through and the purge backing scratch, with the directory
/// mirror already wired as the host's compressed-pool accounting edge.
private final class WiredReclaimOwnership: @unchecked Sendable {
  let ownershipPointer: UnsafeMutablePointer<KernelMemoryReclaimOwnership>
  let directoryPointer: UnsafeMutablePointer<CompressedPoolDirectory>
  let statePointer: UnsafeMutablePointer<VirtPressureMaintenanceState>
  let directorPointer: UnsafeMutablePointer<VirtFaultDirector>
  let poolSegment: Int
  let poolIdentity: UInt64
  let growthLog = SwapFileGrowthLog()
  private(set) var governorPointer: UnsafeMutablePointer<SwapFileGovernor>?

  private let directoryRecords: UnsafeMutableBufferPointer<SegmentRecord>
  private let backingScratch: UnsafeMutableBufferPointer<MemoryBackingIdentity?>
  private let shareRecords: UnsafeMutableBufferPointer<VirtShareRecord>
  private let shareState: UnsafeMutablePointer<VirtShareIndexState>
  private let handoffRecords: UnsafeMutableBufferPointer<VirtHandoffRecord>
  private let handoffState: UnsafeMutablePointer<VirtHandoffIndexState>
  private let transactionRecords: UnsafeMutableBufferPointer<VirtFaultTransactionRecord>
  private let transactionState: UnsafeMutablePointer<VirtFaultTransactionIndexState>

  init?(
    poolBytes: Int, poolIdentity: UInt64, poolSegments: Int = 1,
    swapGeometry: SwapFileGeometry? = nil,
    swapPublisher: SwapSlotPublisher? = nil
  ) {
    directoryRecords = .allocate(capacity: poolSegments)
    directoryRecords.initialize(repeating: SegmentRecord())
    backingScratch = .allocate(capacity: 16)
    backingScratch.initialize(repeating: nil)
    shareRecords = .allocate(capacity: 64)
    shareRecords.initialize(repeating: VirtShareRecord())
    shareState = .allocate(capacity: 1)
    shareState.initialize(to: VirtShareIndexState())
    handoffRecords = .allocate(capacity: 32)
    handoffRecords.initialize(repeating: VirtHandoffRecord())
    handoffState = .allocate(capacity: 1)
    handoffState.initialize(to: VirtHandoffIndexState())
    transactionRecords = .allocate(capacity: 8)
    transactionRecords.initialize(repeating: VirtFaultTransactionRecord())
    transactionState = .allocate(capacity: 1)
    transactionState.initialize(to: VirtFaultTransactionIndexState())
    governorPointer = nil

    var directory = CompressedPoolDirectory(records: directoryRecords)
    var primarySegment = -1
    for _ in 0..<poolSegments {
      guard let segment = directory.register(capacity: UInt32(poolBytes)) else { return nil }
      if primarySegment < 0 { primarySegment = segment }
    }
    guard primarySegment >= 0 else { return nil }
    poolSegment = primarySegment
    self.poolIdentity = poolIdentity
    directoryPointer = .allocate(capacity: 1)
    directoryPointer.initialize(to: consume directory)
    statePointer = .allocate(capacity: 1)
    statePointer.initialize(to: VirtPressureMaintenanceState())
    directorPointer = .allocate(capacity: 1)
    directorPointer.initialize(
      to: VirtFaultDirector(
        transactions: transactionRecords, transactionState: transactionState,
        shares: VirtShareIndex(records: shareRecords, state: shareState),
        handoffs: VirtHandoffLedger(records: handoffRecords, state: handoffState)))
    if let swapGeometry {
      let pointer = UnsafeMutablePointer<SwapFileGovernor>.allocate(capacity: 1)
      pointer.initialize(to: SwapFileGovernor(device: .laptop, geometry: swapGeometry)!)
      governorPointer = pointer
    }
    let growthLog = self.growthLog
    ownershipPointer = .allocate(capacity: 1)
    ownershipPointer.initialize(
      to: KernelMemoryReclaimOwnership(
        directory: directoryPointer, poolSegment: poolSegment, poolIdentity: poolIdentity,
        backingScratch: backingScratch, state: statePointer,
        director: UnsafePointer(directorPointer),
        swapFileGovernor: governorPointer,
        extendSwapFile: governorPointer == nil ? nil : { [growthLog] slots, bytes in
          growthLog.extend(slots, bytes: bytes)
        },
        swapPublisher: swapPublisher))
  }

  /// The provider accounting edge mirroring the pool's absolute totals into
  /// this ownership's directory, for the host initializer.
  var accounting: CompressedPoolAccounting {
    compressedPoolDirectoryAccounting(
      directory: directoryPointer, directorySegment: poolSegment, segmentIdentity: poolIdentity)
  }

  deinit {
    ownershipPointer.deinitialize(count: 1)
    ownershipPointer.deallocate()
    directorPointer.deinitialize(count: 1)
    directorPointer.deallocate()
    transactionState.deinitialize(count: 1)
    transactionState.deallocate()
    transactionRecords.deinitialize()
    transactionRecords.deallocate()
    handoffState.deinitialize(count: 1)
    handoffState.deallocate()
    handoffRecords.deinitialize()
    handoffRecords.deallocate()
    shareState.deinitialize(count: 1)
    shareState.deallocate()
    shareRecords.deinitialize()
    shareRecords.deallocate()
    statePointer.deinitialize(count: 1)
    statePointer.deallocate()
    if let governorPointer {
      governorPointer.deinitialize(count: 1)
      governorPointer.deallocate()
    }
    directoryPointer.deinitialize(count: 1)
    directoryPointer.deallocate()
    backingScratch.deinitialize()
    backingScratch.deallocate()
    directoryRecords.deinitialize()
    directoryRecords.deallocate()
  }
}

/// The production measured pressure pass wired into the kernel memory space
/// (Tarwin section 13.10.3): one serialized epoch for aging, the ordered
/// ladder and maintenance, with translation revocation through the same
/// director the composition's directed faults publish through.
final class WiredPressurePassTests: XCTestCase {
  private let base: UInt64 = 0x800_0040_0000

  private func directed(
    _ host: Host, _ client: Client, _ address: UInt64, _ access: PageFaultAccess,
    director: borrowing VirtFaultDirector
  ) -> PageFaultDisposition {
    host.memory.pointee.directedPageFault(
      PageFault(address: address, access: access, origin: .user, cause: .translation),
      in: client.process.pointee.initialMap ?? 0, translations: host.translations,
      director: director
    ) { device, pasid, base, size in
      host.machine().invalidateDeviceTranslations(
        device: device, pasid: pasid, base: base, size: size)
    }
  }

  /// A page of compressible bytes: a sparse marker pattern rather than
  /// random words, so the reclaim-path codec always fits the pool.
  private func compressibleWords(_ seed: UInt64) -> [UInt64] {
    var words = [UInt64](repeating: 0, count: 512)
    words[0] = seed
    return words
  }

  /// Cold compressible memory inside a pressure deficit is compressed by the
  /// wired pass itself: the first pass opens the aging epoch before
  /// availability is measured, compression production reaches the service as
  /// the step's reclaim evidence, and the translation the directed fault
  /// published is revoked through the director before backing ownership moves.
  func testWiredPassCompressesColdMemoryAndRevokesDirectedTranslations() {
    guard let ownership = WiredReclaimOwnership(poolBytes: 4096, poolIdentity: 41) else {
      return XCTFail("ownership fixture")
    }
    let host = Host(compressedPoolAccounting: ownership.accounting)
    let watermarks = ReclaimWatermarks(critical: 8, warning: 16, target: 64)!
    let pressure = Pressure(
      host, warning: 1 << 20, critical: 0, relief: 1,
      compressionColdness: 128, recompressionColdness: 0, swapColdness: 0,
      agingWatermarks: watermarks, reclaimOwnership: UnsafePointer(ownership.ownershipPointer),
      productionEntry: true)
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, offset: 0, compressibleWords(0x5150)), 0)
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(directed(host, client, base, .write, director: ownership.directorPointer.pointee), .resume)
    XCTAssertNotNil(host.translation(client.process, base))

    let step = pressure.step()

    XCTAssertEqual(step.pressure.work, .reclaimed(.compress))
    guard let pass = step.measuredPass else { return XCTFail("no measured pass evidence") }
    XCTAssertTrue(pass.ranAgingEpoch)
    XCTAssertEqual(pass.compressed, 1)
    XCTAssertEqual(pass.purged, 0)
    XCTAssertGreaterThan(pass.goal, 0)
    // The consumer translation was revoked before the frame was taken.
    XCTAssertNil(host.translation(client.process, base))
    // The pool directory mirrors exactly one live compressed block.
    XCTAssertEqual(ownership.directoryPointer.pointee.record(ownership.poolSegment)?.pageCount, 1)
    // Restoration through the object space preserves the exact bytes.
    XCTAssertEqual(client.read(object, offset: 0, count: 512), compressibleWords(0x5150))
  }

  /// A pool of segments is not a set of interchangeable stores: the pass's
  /// directory chooses the exact segment that can accept the frame, object
  /// memory records that segment's identity in the compressed reference, and
  /// the backing-transparent read restores through the same owner. The
  /// primary already holds one compressed block and therefore lacks the free
  /// capacity a worst-case untagged frame requires, so best-fit sends this
  /// store to the secondary; a composition that still substituted the
  /// primary could not validate or restore the block.
  func testWiredPassRoutesCompressedBackingAcrossPoolSegments() {
    guard let ownership = WiredReclaimOwnership(
      poolBytes: 4096, poolIdentity: 41, poolSegments: 2)
    else { return XCTFail("ownership fixture") }
    let host = Host(compressedPoolSegments: 2)
    // Fill the primary with one real compressed block. The pressure pass's
    // aging publication will therefore see the primary as unable to accept a
    // worst-case untagged frame while the identical secondary remains empty.
    guard let filler = KernelMemorySpace<HostLock>.createObject(
      UnsafePointer(host.memory), kind: .anonymous, pages: 1) ?? nil
    else { return XCTFail("filler object") }
    var fillerBytes = [UInt8](repeating: 0x5a, count: 64)
    let fillerWritten = fillerBytes.withUnsafeBytes { bytes in
      KernelMemorySpace<HostLock>.writeObject(
        UnsafePointer(host.memory), object: filler, offset: 0, from: bytes,
        machine: host.machine())
    }
    XCTAssertEqual(fillerWritten ?? nil, true)
    let fillerCompressed: Bool?? = host.memory.pointee.serialized {
      guard let providers = unsafe host.composition.pointee.backingProviders else { return false }
      let scratch = UnsafeMutableBufferPointer(
        start: providers.frameScratch.baseAddress,
        count: unsafe host.composition.pointee.objects.pageSize)
      return unsafe host.composition.pointee.objects.compressPage(
        filler, page: 0, tagged: false, scratch: scratch,
        pool: &providers.compressedPool.pointee, table: &providers.matchTable.pointee)
    }
    XCTAssertEqual(fillerCompressed ?? nil, true)
    let watermarks = ReclaimWatermarks(critical: 8, warning: 16, target: 64)!
    let pressure = Pressure(
      host, warning: 1 << 20, critical: 0, relief: 1,
      compressionColdness: 128, recompressionColdness: 0, swapColdness: 0,
      agingWatermarks: watermarks, reclaimOwnership: UnsafePointer(ownership.ownershipPointer),
      productionEntry: true)
    var client = Client(host)
    let object = client.create(pages: 1).first
    let original = compressibleWords(0x5251)
    XCTAssertEqual(client.write(object, offset: 0, original), 0)
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(directed(host, client, base, .write, director: ownership.directorPointer.pointee), .resume)

    let step = pressure.step()

    XCTAssertEqual(step.pressure.work, .reclaimed(.compress))
    guard let pass = step.measuredPass else { return XCTFail("no measured pass evidence") }
    XCTAssertEqual(pass.compressed, 1)
    guard let map = client.process.pointee.initialMap,
      let mapped = host.memory.pointee.mappedPage(at: base, in: map),
      let backing = host.composition.pointee.objects.backingIdentity(
        of: mapped.object, page: mapped.page)
    else { return XCTFail("compressed backing identity") }
    XCTAssertEqual(backing.storage, .compressedBlock)
    XCTAssertEqual(backing.compressed?.segmentIdentity, 42)
    XCTAssertEqual(ownership.directoryPointer.pointee.record(ownership.poolSegment + 1)?.pageCount, 1)
    XCTAssertEqual(client.read(object, offset: 0, count: 512), original)
  }

  /// Volatile memory is the ladder's first means in the wired composition:
  /// the pass discards the object-granular backing before compression, the
  /// directed translation is withdrawn first, and a later read materializes
  /// zeroes rather than the discarded bytes.
  func testWiredPassPurgesVolatileMemoryBeforeCompression() {
    guard let ownership = WiredReclaimOwnership(poolBytes: 4096, poolIdentity: 41) else {
      return XCTFail("ownership fixture")
    }
    let host = Host(compressedPoolAccounting: ownership.accounting)
    let watermarks = ReclaimWatermarks(critical: 8, warning: 16, target: 64)!
    let pressure = Pressure(
      host, warning: 1 << 20, critical: 0, relief: 1,
      compressionColdness: 128, recompressionColdness: 0, swapColdness: 0,
      agingWatermarks: watermarks, reclaimOwnership: UnsafePointer(ownership.ownershipPointer),
      productionEntry: true)
    var client = Client(host)
    let object = client.create(pages: 1, options: MemoryCallConstants.optionDiscardable).first
    XCTAssertEqual(client.write(object, offset: 0, compressibleWords(0x51a0)), 0)
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(directed(host, client, base, .write, director: ownership.directorPointer.pointee), .resume)
    XCTAssertNotNil(host.translation(client.process, base))

    let step = pressure.step()

    XCTAssertEqual(step.pressure.work, .reclaimed(.purgeVolatile))
    guard let pass = step.measuredPass else { return XCTFail("no measured pass evidence") }
    XCTAssertEqual(pass.purged, 1)
    XCTAssertEqual(pass.compressed, 0)
    XCTAssertNil(host.translation(client.process, base))
    XCTAssertEqual(client.read(object, offset: 0, count: 512), [UInt64](repeating: 0, count: 512))
  }

  /// A pass between aging epochs does not scan access evidence at all: the
  /// same step can still purge volatile memory because no aging occurs in it,
  /// and even a machine whose scan would fail is never asked for evidence the
  /// pass cannot use.
  func testBetweenEpochReclaimDoesNotScanAccessEvidence() {
    guard let ownership = WiredReclaimOwnership(poolBytes: 4096, poolIdentity: 41) else {
      return XCTFail("ownership fixture")
    }
    let host = Host(compressedPoolAccounting: ownership.accounting)
    // Relaxed memory ages every fourth pass. The first successful step opens
    // the initial epoch; the second step is between epochs.
    let watermarks = ReclaimWatermarks(critical: 1, warning: 2, target: 64)!
    let pressure = Pressure(
      host, warning: 1 << 20, critical: 0, relief: 1,
      compressionColdness: 128, recompressionColdness: 0, swapColdness: 0,
      agingWatermarks: watermarks, reclaimOwnership: UnsafePointer(ownership.ownershipPointer),
      productionEntry: true)
    XCTAssertEqual(pressure.step().measuredPass?.ranAgingEpoch, true)
    XCTAssertEqual(host.memoryAccessCollections, 1)

    var client = Client(host)
    let object = client.create(pages: 1, options: MemoryCallConstants.optionDiscardable).first
    XCTAssertEqual(client.write(object, offset: 0, compressibleWords(0x51b0)), 0)
    host.memoryAccessCollectionSucceeds = false

    let step = pressure.step()

    guard let pass = step.measuredPass else { return XCTFail("between-epoch pass refused") }
    XCTAssertFalse(pass.ranAgingEpoch)
    XCTAssertEqual(host.memoryAccessCollections, 1)
    XCTAssertEqual(pass.purged, 1)
    XCTAssertEqual(client.read(object, offset: 0, count: 512), [UInt64](repeating: 0, count: 512))
  }

  /// When the clock itself would open an epoch, the same scan refusal stops
  /// the pass before memory ownership changes. The clock does not advance
  /// behind the refused epoch and the next successful collection retries it.
  func testAccessCollectionFailureBlocksAnAgingEpochBeforeMutation() {
    guard let ownership = WiredReclaimOwnership(poolBytes: 4096, poolIdentity: 41) else {
      return XCTFail("ownership fixture")
    }
    let host = Host(compressedPoolAccounting: ownership.accounting)
    let watermarks = ReclaimWatermarks(critical: 1, warning: 2, target: 64)!
    let pressure = Pressure(
      host, warning: 1 << 20, critical: 0, relief: 1,
      compressionColdness: 128, recompressionColdness: 0, swapColdness: 0,
      agingWatermarks: watermarks, reclaimOwnership: UnsafePointer(ownership.ownershipPointer),
      productionEntry: true)
    var client = Client(host)
    let object = client.create(pages: 1, options: MemoryCallConstants.optionDiscardable).first
    let original = compressibleWords(0x51d0)
    XCTAssertEqual(client.write(object, offset: 0, original), 0)
    host.memoryAccessCollectionSucceeds = false

    let refused = pressure.step()

    XCTAssertNil(refused.measuredPass)
    XCTAssertEqual(host.memoryAccessCollections, 1)
    XCTAssertEqual(ownership.statePointer.pointee.clock.epoch, 0)
    XCTAssertEqual(client.read(object, offset: 0, count: 512), original)

    host.memoryAccessCollectionSucceeds = true
    let retried = pressure.step()
    XCTAssertEqual(host.memoryAccessCollections, 2)
    XCTAssertEqual(retried.measuredPass?.ranAgingEpoch, true)
    XCTAssertEqual(retried.measuredPass?.purged, 1)
  }

  /// Compressed memory that keeps cooling reaches the swap rung in victim
  /// order. The aging epochs are the pass clock's own, the ciphertext write
  /// revokes backing before ownership moves, and reading the object later
  /// restores exactly the bytes that were written out.
  func testWiredPassSwapsColdestCompressedMemoryAndRestoresExactBytes() {
    guard let ownership = WiredReclaimOwnership(poolBytes: 4096, poolIdentity: 41) else {
      return XCTFail("ownership fixture")
    }
    let host = Host(compressedPoolAccounting: ownership.accounting)
    // Every pass is critical on this tiny machine, so the pass clock opens an
    // aging epoch every step and the compressed block reaches the coldest
    // threshold deterministically.
    let watermarks = ReclaimWatermarks(critical: 32, warning: 64, target: 128)!
    let pressure = Pressure(
      host, warning: 1 << 20, critical: 0, relief: 1, device: .laptop,
      compressionColdness: 128, recompressionColdness: 3, swapColdness: 3,
      agingWatermarks: watermarks, reclaimOwnership: UnsafePointer(ownership.ownershipPointer),
      productionEntry: true)
    var client = Client(host)
    let object = client.create(pages: 1).first
    let original = compressibleWords(0x51c0)
    XCTAssertEqual(client.write(object, offset: 0, original), 0)

    var compressed = false
    var swapped = false
    for _ in 0..<10 {
      let pass = pressure.step().measuredPass
      compressed = compressed || pass?.compressed == 1
      if pass?.swapped == 1 {
        swapped = true
        break
      }
    }

    XCTAssertTrue(compressed)
    XCTAssertTrue(swapped)
    XCTAssertEqual(client.read(object, offset: 0, count: 512), original)
  }

  /// Governed swap-file growth is part of the production pressure pass, not
  /// a separate rehearsal of ledger policy. The initial one-slot file accepts
  /// the first coldest frame. The next passes exhaust that published window,
  /// ask the backing edge to double the file before publication, adopt the
  /// new slot window only after that durable answer, and eventually reach the
  /// fixed four-slot ceiling without scanning or relocating ciphertext. Every
  /// frame also passes through the backing-specific publisher in that same
  /// governed composition, so the two optional production edges are not
  /// mutually exclusive paths beside one another.
  func testWiredPassGrowsGovernedSwapFileExactlyBeforePublication() {
    let geometry = SwapFileGeometry(stride: 4096, slots: 1, ceiling: 4)!
    let box = PublisherHostBox()
    let publicationLog = SwapPublicationLog()
    guard
      let ownership = WiredReclaimOwnership(
        poolBytes: 4096, poolIdentity: 41,
        swapGeometry: geometry,
        swapPublisher: fixedImageSwapPublisher(box: box, log: publicationLog))
    else { return XCTFail("ownership fixture") }
    let host = Host(
      compressedPoolAccounting: ownership.accounting, publishedSwapSlots: 1)
    box.host = host
    let watermarks = ReclaimWatermarks(critical: 32, warning: 64, target: 128)!
    let pressure = Pressure(
      host, warning: 1 << 20, critical: 0, relief: 1, device: .laptop,
      compressionColdness: 128, recompressionColdness: 3, swapColdness: 3,
      agingWatermarks: watermarks, reclaimOwnership: UnsafePointer(ownership.ownershipPointer),
      productionEntry: true)
    var client = Client(host)
    var objects: [UInt64] = []
    for index: UInt64 in 0..<3 {
      let object = client.create(pages: 1).first
      objects.append(object)
      XCTAssertEqual(client.write(object, offset: 0, compressibleWords(0x5200 + index)), 0)
    }

    var compressed: UInt64 = 0
    var swapped: UInt64 = 0
    for _ in 0..<16 where swapped < 3 {
      guard let pass = pressure.step().measuredPass else { continue }
      compressed += pass.compressed
      swapped += pass.swapped
    }

    XCTAssertEqual(compressed, 3)
    XCTAssertEqual(swapped, 3)
    guard let governor = ownership.governorPointer else { return XCTFail("no governor") }
    XCTAssertEqual(governor.pointee.geometry.slots, 4)
    XCTAssertEqual(ownership.growthLog.requests.count, 2)
    XCTAssertEqual(ownership.growthLog.requests.first?.slots, 2)
    XCTAssertEqual(ownership.growthLog.requests.first?.bytes, 8192)
    XCTAssertEqual(ownership.growthLog.requests.last?.slots, 4)
    XCTAssertEqual(ownership.growthLog.requests.last?.bytes, 16384)
    guard let providers = host.composition.pointee.backingProviders else {
      return XCTFail("host has no backing providers")
    }
    let ledger = providers.swapLedger
    XCTAssertEqual(ledger.pointee.publishedSlotCount(), 4)
    XCTAssertEqual(ledger.pointee.activeSlotCount(), 3)
    XCTAssertEqual(publicationLog.attempts.count, 3)
    XCTAssertEqual(publicationLog.attemptWindows, [1, 2, 4])
    XCTAssertEqual(publicationLog.frames.count, 3)
    // The first frame is written before the shared aging epoch's zstd
    // recompression quantum; the next two are genuinely zstd by the time
    // their later governed write-outs run. The publisher must receive the
    // current frame metadata, not the codec the page originally entered the
    // pool with.
    XCTAssertEqual(
      publicationLog.frames.map(\.codec),
      [.lz4Reclaim, .zstdLevel1Background, .zstdLevel1Background])
    for frame in publicationLog.frames {
      XCTAssertEqual(frame.logicalBytes, 4096)
      XCTAssertEqual(frame.tagged, false)
      XCTAssertGreaterThan(frame.compressedBytes, 0)
      XCTAssertLessThanOrEqual(frame.compressedBytes, 4096)
    }
    for (index, object) in objects.enumerated() {
      XCTAssertEqual(
        client.read(object, offset: 0, count: 512),
        compressibleWords(0x5200 + UInt64(index)))
    }
  }

  /// A refused durable extension changes only capacity: existing published
  /// slots remain usable, the file geometry and ledger window stay exactly at
  /// their pre-refusal state, and compressed memory beyond that capacity is
  /// not silently dropped or rewritten outside the file. Once the backing
  /// edge succeeds, the same pass resumes growth rather than treating the
  /// refusal as sticky failure.
  func testWiredPassGovernedSwapGrowthRefusalPreservesPublishedCapacityExactly() {
    let geometry = SwapFileGeometry(stride: 4096, slots: 1, ceiling: 4)!
    guard
      let ownership = WiredReclaimOwnership(
        poolBytes: 4096, poolIdentity: 41,
        swapGeometry: geometry)
    else { return XCTFail("ownership fixture") }
    ownership.growthLog.refuse = true
    let host = Host(
      compressedPoolAccounting: ownership.accounting, publishedSwapSlots: 1)
    let watermarks = ReclaimWatermarks(critical: 32, warning: 64, target: 128)!
    let pressure = Pressure(
      host, warning: 1 << 20, critical: 0, relief: 1, device: .laptop,
      compressionColdness: 128, recompressionColdness: 3, swapColdness: 3,
      agingWatermarks: watermarks, reclaimOwnership: UnsafePointer(ownership.ownershipPointer),
      productionEntry: true)
    var client = Client(host)
    let first = client.create(pages: 1).first
    let second = client.create(pages: 1).first
    XCTAssertEqual(client.write(first, offset: 0, compressibleWords(0x5280)), 0)
    XCTAssertEqual(client.write(second, offset: 0, compressibleWords(0x5281)), 0)

    var compressed: UInt64 = 0
    var swapped: UInt64 = 0
    for _ in 0..<12 {
      guard let pass = pressure.step().measuredPass else { continue }
      compressed += pass.compressed
      swapped += pass.swapped
      if compressed == 2 && !ownership.growthLog.requests.isEmpty { break }
    }

    XCTAssertEqual(compressed, 2)
    XCTAssertEqual(swapped, 1)
    guard let governor = ownership.governorPointer else { return XCTFail("no governor") }
    XCTAssertEqual(governor.pointee.geometry.slots, 1)
    XCTAssertEqual(ownership.growthLog.requests.count, 1)
    XCTAssertEqual(ownership.growthLog.requests.first?.slots, 2)
    XCTAssertEqual(ownership.growthLog.requests.first?.bytes, 8192)
    guard let providers = host.composition.pointee.backingProviders else {
      return XCTFail("host has no backing providers")
    }
    let ledger = providers.swapLedger
    XCTAssertEqual(ledger.pointee.publishedSlotCount(), 1)
    XCTAssertEqual(ledger.pointee.activeSlotCount(), 1)

    ownership.growthLog.refuse = false
    var recovered = swapped
    for _ in 0..<12 where recovered < 2 {
      recovered += pressure.step().measuredPass?.swapped ?? 0
    }
    XCTAssertEqual(recovered, 2)
    XCTAssertEqual(governor.pointee.geometry.slots, 2)
    XCTAssertEqual(ownership.growthLog.requests.count, 2)
    XCTAssertEqual(ledger.pointee.publishedSlotCount(), 2)
    XCTAssertEqual(client.read(first, offset: 0, count: 512), compressibleWords(0x5280))
    XCTAssertEqual(client.read(second, offset: 0, count: 512), compressibleWords(0x5281))
  }

  /// Ledger/file disagreement is composition corruption evidence, never spare
  /// capacity the victim rung may borrow. With the ledger fully published but
  /// the governor describing a smaller file, the production pass still
  /// compresses cold memory yet writes no ciphertext beside the mismatched
  /// geometry and requests no extension.
  func testWiredPassGovernedGeometryMismatchBlocksSwapWriteOut() {
    let geometry = SwapFileGeometry(stride: 4096, slots: 1, ceiling: 4)!
    guard
      let ownership = WiredReclaimOwnership(
        poolBytes: 4096, poolIdentity: 41,
        swapGeometry: geometry)
    else { return XCTFail("ownership fixture") }
    // Deliberately inconsistent composition: the host ledger publishes the
    // whole four-slot ceiling while the governor says only one slot is in the
    // file. The governor must not treat the other three as writable space.
    let host = Host(compressedPoolAccounting: ownership.accounting)
    let watermarks = ReclaimWatermarks(critical: 32, warning: 64, target: 128)!
    let pressure = Pressure(
      host, warning: 1 << 20, critical: 0, relief: 1, device: .laptop,
      compressionColdness: 128, recompressionColdness: 3, swapColdness: 3,
      agingWatermarks: watermarks, reclaimOwnership: UnsafePointer(ownership.ownershipPointer),
      productionEntry: true)
    var client = Client(host)
    let object = client.create(pages: 1).first
    let original = compressibleWords(0x52a0)
    XCTAssertEqual(client.write(object, offset: 0, original), 0)

    var compressed = false
    var swapped: UInt64 = 0
    for _ in 0..<10 {
      guard let pass = pressure.step().measuredPass else { continue }
      compressed = compressed || pass.compressed == 1
      swapped += pass.swapped
    }

    XCTAssertTrue(compressed)
    XCTAssertEqual(swapped, 0)
    XCTAssertTrue(ownership.growthLog.requests.isEmpty)
    guard let providers = host.composition.pointee.backingProviders else {
      return XCTFail("host has no backing providers")
    }
    XCTAssertEqual(providers.swapLedger.pointee.publishedSlotCount(), 4)
    XCTAssertEqual(providers.swapLedger.pointee.activeSlotCount(), 0)
    XCTAssertEqual(client.read(object, offset: 0, count: 512), original)
  }

  /// A backing-specific publication refusal is capacity or durability
  /// evidence, never permission to drop the compressed backing. The wired
  /// pass may attempt the coldest victim, but when the publisher answers nil
  /// the object remains compressed, no ledger slot becomes active, and the
  /// same bytes fault back exactly. The refusal is also not sticky corruption:
  /// it is retried as an ordinary candidate on a later pass.
  func testWiredPassBackingPublisherRefusalKeepsCompressedOwnershipExactly() {
    let publicationLog = SwapPublicationLog()
    let publisher: SwapSlotPublisher = {
      input, logicalBytes, tagged, codec, writeLedger, _, _ in
      publicationLog.recordAttempt(
        logicalBytes: logicalBytes, tagged: tagged, codec: codec,
        compressedBytes: input.count, publishedSlots: writeLedger.publishedSlotCount())
      return nil
    }
    guard
      let ownership = WiredReclaimOwnership(
        poolBytes: 4096, poolIdentity: 41, swapPublisher: publisher)
    else { return XCTFail("ownership fixture") }
    let host = Host(compressedPoolAccounting: ownership.accounting)
    let watermarks = ReclaimWatermarks(critical: 32, warning: 64, target: 128)!
    let pressure = Pressure(
      host, warning: 1 << 20, critical: 0, relief: 1, device: .laptop,
      compressionColdness: 128, recompressionColdness: 3, swapColdness: 3,
      agingWatermarks: watermarks, reclaimOwnership: UnsafePointer(ownership.ownershipPointer),
      productionEntry: true)
    var client = Client(host)
    let object = client.create(pages: 1).first
    let original = compressibleWords(0x52e0)
    XCTAssertEqual(client.write(object, offset: 0, original), 0)

    var compressed = false
    var swapped: UInt64 = 0
    for _ in 0..<12 {
      guard let pass = pressure.step().measuredPass else { continue }
      compressed = compressed || pass.compressed == 1
      swapped += pass.swapped
      if publicationLog.attempts.count == 2 { break }
    }

    XCTAssertTrue(compressed)
    XCTAssertEqual(swapped, 0)
    XCTAssertEqual(publicationLog.attempts.count, 2)
    XCTAssertEqual(publicationLog.attempts.first?.logicalBytes, 4096)
    XCTAssertEqual(publicationLog.attempts.first?.tagged, false)
    XCTAssertGreaterThan(publicationLog.attempts.first?.compressedBytes ?? 0, 0)
    XCTAssertTrue(publicationLog.frames.isEmpty)
    guard let providers = host.composition.pointee.backingProviders else {
      return XCTFail("host has no backing providers")
    }
    XCTAssertEqual(providers.swapLedger.pointee.activeSlotCount(), 0)
    XCTAssertEqual(client.read(object, offset: 0, count: 512), original)
  }

  /// The kernel composition's optional backing-specific publication edge is
  /// not decoration beside the pass: it replaces the fixed memory-image write
  /// inside victim conversion, receives the exact compressed-frame metadata
  /// before ownership moves, and still leaves restoration reading the same
  /// encrypted bytes through the memory owner's ordinary swap source.
  func testWiredPassThreadsBackingSpecificSwapPublisherThroughVictimConversion() {
    let box = PublisherHostBox()
    let publicationLog = SwapPublicationLog()
    let publisher = fixedImageSwapPublisher(box: box, log: publicationLog)
    guard
      let ownership = WiredReclaimOwnership(
        poolBytes: 4096, poolIdentity: 41, swapPublisher: publisher)
    else { return XCTFail("ownership fixture") }
    let host = Host(compressedPoolAccounting: ownership.accounting)
    box.host = host
    let watermarks = ReclaimWatermarks(critical: 32, warning: 64, target: 128)!
    let pressure = Pressure(
      host, warning: 1 << 20, critical: 0, relief: 1, device: .laptop,
      compressionColdness: 128, recompressionColdness: 3, swapColdness: 3,
      agingWatermarks: watermarks, reclaimOwnership: UnsafePointer(ownership.ownershipPointer),
      productionEntry: true)
    var client = Client(host)
    let object = client.create(pages: 1).first
    let original = compressibleWords(0x52c0)
    XCTAssertEqual(client.write(object, offset: 0, original), 0)

    var compressed = false
    var swapped = false
    for _ in 0..<12 {
      guard let pass = pressure.step().measuredPass else { continue }
      compressed = compressed || pass.compressed == 1
      if pass.swapped == 1 {
        swapped = true
        break
      }
    }

    XCTAssertTrue(compressed)
    XCTAssertTrue(swapped)
    XCTAssertEqual(publicationLog.attempts.count, 1)
    XCTAssertEqual(publicationLog.frames.count, 1)
    XCTAssertEqual(publicationLog.frames.first?.logicalBytes, 4096)
    XCTAssertEqual(publicationLog.frames.first?.tagged, false)
    XCTAssertEqual(publicationLog.frames.first?.codec, .lz4Reclaim)
    XCTAssertGreaterThan(publicationLog.frames.first?.compressedBytes ?? 0, 0)
    XCTAssertLessThanOrEqual(publicationLog.frames.first?.compressedBytes ?? 4097, 4096)
    XCTAssertEqual(client.read(object, offset: 0, count: 512), original)
  }

  /// A machine with no reclaim candidacy at all is genuine exhaustion: the
  /// measured pass produces nothing, the availability re-read finds every
  /// rung empty and the service escalates to jetsam rather than reporting a
  /// blocked mechanism retry.
  func testWiredPassExhaustionEscalatesToJetsamAtCriticalMemory() {
    guard let ownership = WiredReclaimOwnership(poolBytes: 4096, poolIdentity: 41) else {
      return XCTFail("ownership fixture")
    }
    let host = Host(objects: 8, pages: 16, pagesPerObject: 8)
    let watermarks = ReclaimWatermarks(critical: 8, warning: 16, target: 64)!
    let pressure = Pressure(
      host, warning: 1 << 20, critical: 1 << 19, relief: 1,
      compressionColdness: 128, recompressionColdness: 0, swapColdness: 0,
      agingWatermarks: watermarks, reclaimOwnership: UnsafePointer(ownership.ownershipPointer))
    var ended = false
    host.pressureLog.terminate = { koid in
      guard koid == 71, !ended else { return false }
      ended = true
      return true
    }
    _ = pressure.value.admit(koid: 71, band: 2, bytes: 4096)!

    let steps = pressure.settle()

    XCTAssertTrue(
      steps.contains { step in
        if case .terminated(let koid, _) = step.pressure.work { return koid == 71 }
        return false
      }, "no jetsam termination followed honest exhaustion: \(steps.map(\.pressure.work))")
    XCTAssertEqual(host.pressureLog.terminated.map(\.koid), [71])
    XCTAssertEqual(host.pressureLog.terminated.first?.reason, .memoryPressure)
  }


  /// Create a one-page file object bound to a pager object identity.
  private func createFileObject(_ host: Host, object: UInt64 = 77, bytes: [UInt8]) -> MemoryObjectHandle? {
    let created: MemoryObjectHandle?? = host.memory.pointee.serialized {
      host.composition.pointee.objects.create(
        kind: .file, pages: 1, fileObject: object, fileSize: UInt64(bytes.count))
    }
    return created ?? nil
  }

  /// Resolve one file page through the composition's wired pager providers.
  private func commitFileObject(_ host: Host, _ handle: MemoryObjectHandle) -> Bool {
    let committed: Bool?? = host.memory.pointee.serialized {
      host.composition.pointee.commitObject(handle, pageRange: 0..<1)
    }
    return (committed ?? nil) == true
  }

  /// Create and resolve a one-page file object.
  private func commitFilePage(_ host: Host, object: UInt64 = 77, bytes: [UInt8]) -> MemoryObjectHandle? {
    guard let handle = createFileObject(host, object: object, bytes: bytes),
      commitFileObject(host, handle)
    else { return nil }
    return handle
  }

  /// Map one file object directly in the client's address space. The memory
  /// call layer's File-handle acquisition is outside this fixture; the fault,
  /// publication, revocation and reclamation edges below are the memory
  /// kernel's production paths.
  private func mapFileObject(
    _ host: Host, _ client: Client, _ object: MemoryObjectHandle, at address: UInt64
  ) -> Bool {
    guard let name = client.process.pointee.initialMap,
      let slot = host.memory.pointee.slot(ofAddressSpace: name)
    else { return false }
    let placed: UInt64?? = host.memory.pointee.serialized {
      host.memory.pointee.withAddressSpace(slot) {
        $0.map(
          space: host.composition.pointee.objects, object: object, objectOffset: 0,
          size: Host.pageSize, fixedBase: nil, dynamicBase: address, protection: .read,
          writeRight: false, executeRight: false)
      }
    }
    return (placed ?? nil) == address
  }


  /// Read one byte through the memory composition's backing-transparent
  /// object operation.
  private func readObjectByte(_ host: Host, _ object: MemoryObjectHandle, offset: Int) -> UInt8? {
    var byte: UInt8 = 0
    let read: Bool?? = withUnsafeMutableBytes(of: &byte) { buffer in
      host.memory.pointee.serialized {
        host.composition.pointee.readObject(object, offset: offset, into: buffer)
      }
    }
    guard (read ?? nil) == true else { return nil }
    return byte
  }

  /// Clean unified-cache file memory is the second ladder rung in the wired
  /// composition: the pass evicts it before compressing anonymous memory,
  /// releases its pager lease exactly once and reports the rung's production
  /// to the pressure service. Refaulting the object pins the same pager
  /// contents again rather than treating the evicted page as demand-zero.
  func testWiredPassEvictsCleanFileMemoryBeforeCompression() {
    guard let ownership = WiredReclaimOwnership(poolBytes: 4096, poolIdentity: 41) else {
      return XCTFail("ownership fixture")
    }
    var fileBytes = [UInt8](repeating: 0, count: 4096)
    fileBytes[0] = 0x5a
    fileBytes[4095] = 0xa5
    let pager = TestFilePager(object: 77, bytes: fileBytes)
    let host = Host(compressedPoolAccounting: ownership.accounting, filePager: pager)
    let watermarks = ReclaimWatermarks(critical: 8, warning: 16, target: 64)!
    let pressure = Pressure(
      host, warning: 1 << 20, critical: 0, relief: 1,
      compressionColdness: 128, recompressionColdness: 0, swapColdness: 0,
      agingWatermarks: watermarks, reclaimOwnership: UnsafePointer(ownership.ownershipPointer),
      productionEntry: true)
    guard let file = createFileObject(host, bytes: fileBytes) else {
      return XCTFail("file object")
    }
    var client = Client(host)
    XCTAssertTrue(mapFileObject(host, client, file, at: base))
    XCTAssertEqual(directed(host, client, base, .read, director: ownership.directorPointer.pointee), .resume)
    XCTAssertNotNil(host.translation(client.process, base))
    XCTAssertEqual(pager.pins, 1)
    XCTAssertTrue(pager.unpins.isEmpty)

    let step = pressure.step()

    XCTAssertEqual(step.pressure.work, .reclaimed(.evictCleanFile))
    guard let pass = step.measuredPass else { return XCTFail("no measured pass evidence") }
    XCTAssertEqual(pass.evicted, 1)
    XCTAssertEqual(pass.compressed, 0)
    XCTAssertEqual(pager.unpins.count, 1)
    XCTAssertEqual(pager.unpins.first?.dirty, false)
    XCTAssertNil(host.translation(client.process, base))

    // The hole is file content, not anonymous zero memory: a later fault goes
    // back through the pager and publishes a translation again.
    XCTAssertEqual(directed(host, client, base, .read, director: ownership.directorPointer.pointee), .resume)
    XCTAssertNotNil(host.translation(client.process, base))
    XCTAssertEqual(pager.pins, 2)
    XCTAssertEqual(readObjectByte(host, file, offset: 0), 0x5a)
    XCTAssertEqual(readObjectByte(host, file, offset: 4095), 0xa5)
  }

  /// A dirty writable file lease is not clean-cache candidacy. The same
  /// pressure deficit leaves it in place, the eviction rung produces no page
  /// and no writeback is dropped merely because memory is scarce.
  func testWiredPassDoesNotEvictDirtyWritableFileLease() {
    guard let ownership = WiredReclaimOwnership(poolBytes: 4096, poolIdentity: 41) else {
      return XCTFail("ownership fixture")
    }
    let pager = TestFilePager(object: 77, bytes: [UInt8](repeating: 0, count: 4096))
    let host = Host(compressedPoolAccounting: ownership.accounting, filePager: pager)
    let watermarks = ReclaimWatermarks(critical: 8, warning: 16, target: 64)!
    let pressure = Pressure(
      host, warning: 1 << 20, critical: 0, relief: 1,
      compressionColdness: 128, recompressionColdness: 0, swapColdness: 0,
      agingWatermarks: watermarks, reclaimOwnership: UnsafePointer(ownership.ownershipPointer),
      productionEntry: true)
    guard let file = commitFilePage(host, bytes: [UInt8](repeating: 0, count: 4096)) else {
      return XCTFail("file commit")
    }
    // Write fault authority upgrades the read lease atomically through the
    // pager; the backing-transparent object write then dirties that lease.
    let dirtied: Bool?? = host.memory.pointee.serialized {
      guard let providers = unsafe host.composition.pointee.backingProviders else { return false }
      let resolution = unsafe host.composition.pointee.objects.resolveFault(
        file, page: 0, writable: true, frameScratch: providers.frameScratch,
        compressedPool: &providers.compressedPool.pointee,
        ledger: &providers.swapLedger.pointee, key: providers.swapKey.pointee,
        swapInput: providers.swapInput, compressedScratch: providers.compressedScratch,
        nonceScratch: providers.nonceScratch,
        pinFilePage: providers.pinFilePage, unpinFilePage: providers.unpinFilePage,
        upgradeFilePage: providers.upgradeFilePage)
      guard resolution == .mapWritable else { return false }
      let input: [UInt8] = [0x6d]
      return input.withUnsafeBytes {
        unsafe host.composition.pointee.objects.write(file, offset: 0, from: $0)
      }
    }
    XCTAssertEqual(dirtied ?? nil, true)
    XCTAssertEqual(pager.upgrades, 1)

    let step = pressure.step()

    XCTAssertEqual(step.measuredPass?.evicted, 0)
    XCTAssertTrue(pager.unpins.isEmpty)
    XCTAssertTrue(pager.writebacks.isEmpty)

    // When the object really is destroyed the dirty lease is released exactly
    // once and the pager receives the written byte as writeback rather than
    // pressure eviction having discarded or duplicated it.
    let destroyed: Bool?? = host.memory.pointee.serialized {
      host.composition.pointee.destroyObject(file)
    }
    XCTAssertEqual(destroyed ?? nil, true)
    XCTAssertEqual(pager.unpins.count, 1)
    XCTAssertEqual(pager.unpins.first?.dirty, true)
    XCTAssertEqual(pager.writebacks.count, 1)
    XCTAssertEqual(pager.writebacks.first?.object, 77)
    XCTAssertEqual(pager.writebacks.first?.offset, 0)
    XCTAssertEqual(pager.writebacks.first?.bytes, 4096)
    XCTAssertEqual(pager.byte(object: 77, at: 0), 0x6d)
  }

  /// A pinned volatile object is present-but-blocked means, not exhausted
  /// memory. At critical pressure the measured pass reports the purge rung
  /// as a retry rather than production or exhaustion: no process is jetsam
  /// terminated while backing the rung may still reclaim remains pinned.
  func testWiredPassReportsPinnedVolatileMemoryAsBlockedRetry() {
    guard let ownership = WiredReclaimOwnership(poolBytes: 4096, poolIdentity: 41) else {
      return XCTFail("ownership fixture")
    }
    let host = Host(compressedPoolAccounting: ownership.accounting)
    let watermarks = ReclaimWatermarks(critical: 8, warning: 16, target: 64)!
    let pressure = Pressure(
      host, warning: 1 << 20, critical: 1 << 19, relief: 1,
      compressionColdness: 128, recompressionColdness: 0, swapColdness: 0,
      agingWatermarks: watermarks, reclaimOwnership: UnsafePointer(ownership.ownershipPointer),
      productionEntry: true)
    _ = pressure.value.admit(koid: 91, band: 1, bytes: 4096)!
    let created: MemoryObjectHandle?? = host.memory.pointee.serialized {
      host.composition.pointee.objects.create(kind: .anonymous, pages: 1)
    }
    guard let object = created ?? nil else { return XCTFail("anonymous object") }
    let input = [UInt8](repeating: 0x53, count: 4096)
    let prepared: Bool?? = input.withUnsafeBytes { bytes in
      host.memory.pointee.serialized {
        guard host.composition.pointee.objects.markPurgeable(object, volatile: true) == true else {
          return false
        }
        return host.composition.pointee.writeObject(object, offset: 0, from: bytes)
      }
    }
    XCTAssertEqual(prepared ?? nil, true)
    XCTAssertTrue(
      host.memory.pointee.pinObject(
        object, pageRange: 0..<1, translations: host.translations,
        invalidateDevice: { device, pasid, base, size in
          host.machine().invalidateDeviceTranslations(
            device: device, pasid: pasid, base: base, size: size)
        }))

    let step = pressure.step()

    XCTAssertEqual(step.pressure.work, .reclamationRetry(.purgeVolatile))
    guard let pass = step.measuredPass else { return XCTFail("no measured pass evidence") }
    XCTAssertEqual(pass.produced, 0)
    XCTAssertEqual(pass.purged, 0)
    XCTAssertTrue(host.pressureLog.terminated.isEmpty)
    XCTAssertEqual(readObjectByte(host, object, offset: 0), 0x53)
  }

  /// The pass-count aging cadence is the pass clock's own in the wired
  /// composition: the first pass opens an epoch, relaxed memory ages every
  /// fourth pass, and the legacy aging notices cannot inject epochs beside it.
  func testWiredPassAgingCadenceIgnoresExplicitNotices() {
    guard let ownership = WiredReclaimOwnership(poolBytes: 4096, poolIdentity: 41) else {
      return XCTFail("ownership fixture")
    }
    let host = Host(compressedPoolAccounting: ownership.accounting)
    let watermarks = ReclaimWatermarks(critical: 1, warning: 2, target: 64)!
    let pressure = Pressure(
      host, warning: 1 << 20, critical: 0, relief: 1,
      compressionColdness: 128, recompressionColdness: 0, swapColdness: 0,
      agingWatermarks: watermarks, reclaimOwnership: UnsafePointer(ownership.ownershipPointer))

    XCTAssertEqual(pressure.step().measuredPass?.ranAgingEpoch, true)
    // An explicit notice in the wired composition is consumed but cannot
    // open an epoch beside the pass clock, whose relaxed cadence ages every
    // fourth pass.
    pressure.value.kickAgingEpoch()
    XCTAssertEqual(pressure.step().measuredPass?.ranAgingEpoch, false)
    XCTAssertEqual(pressure.step().measuredPass?.ranAgingEpoch, false)
    XCTAssertEqual(pressure.step().measuredPass?.ranAgingEpoch, false)
    XCTAssertEqual(pressure.step().measuredPass?.ranAgingEpoch, true)
  }

  /// The compatibility composition — watermarks without wired ownership —
  /// keeps the legacy mechanism step and hand-rolled maintenance exactly as
  /// before, so a half-wired kernel can never run two aging owners at once.
  func testCompositionWithoutOwnershipKeepsTheLegacyReclaimStep() {
    let host = Host()
    let watermarks = ReclaimWatermarks(critical: 1, warning: 2, target: 4)!
    let pressure = Pressure(
      host, warning: 1 << 20, critical: 0, relief: 1,
      compressionColdness: 128, recompressionColdness: 0, swapColdness: 0,
      agingWatermarks: watermarks)
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, offset: 0, compressibleWords(0x7210)), 0)

    let step = pressure.step()
    XCTAssertNil(step.measuredPass)
    XCTAssertTrue(step.aged)
    XCTAssertEqual(step.pressure.work, .reclaimed(.compress))
  }
}
