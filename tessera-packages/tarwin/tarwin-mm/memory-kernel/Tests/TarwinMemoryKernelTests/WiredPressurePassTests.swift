import Foundation
import KCore
import TarwinMM
import TarwinMMReclaim
import TarwinMMVirt
import TarwinMMVirtReclaim
import XCTest

@testable import TarwinMemoryKernel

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

  private let directoryRecords: UnsafeMutableBufferPointer<SegmentRecord>
  private let backingScratch: UnsafeMutableBufferPointer<MemoryBackingIdentity?>
  private let shareRecords: UnsafeMutableBufferPointer<VirtShareRecord>
  private let shareState: UnsafeMutablePointer<VirtShareIndexState>
  private let handoffRecords: UnsafeMutableBufferPointer<VirtHandoffRecord>
  private let handoffState: UnsafeMutablePointer<VirtHandoffIndexState>
  private let transactionRecords: UnsafeMutableBufferPointer<VirtFaultTransactionRecord>
  private let transactionState: UnsafeMutablePointer<VirtFaultTransactionIndexState>

  init?(poolBytes: Int, poolIdentity: UInt64) {
    directoryRecords = .allocate(capacity: 1)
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

    var directory = CompressedPoolDirectory(records: directoryRecords)
    guard let segment = directory.register(capacity: UInt32(poolBytes)) else { return nil }
    poolSegment = segment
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
    ownershipPointer = .allocate(capacity: 1)
    ownershipPointer.initialize(
      to: KernelMemoryReclaimOwnership(
        directory: directoryPointer, poolSegment: poolSegment, poolIdentity: poolIdentity,
        backingScratch: backingScratch, state: statePointer,
        director: UnsafePointer(directorPointer)))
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
