import TarwinKMetal
import XCTest

private let read = KMetalBufferAccess.deviceRead
private let write = KMetalBufferAccess.deviceWrite

private func withSparse(
  regions: UInt32 = 8, regionBytes: UInt64 = 0x1000,
  unbackedRead: KMetalSparseUnbackedRead = .fault,
  operations: UInt64 = KMetalOperation.render,
  _ body: (
    inout KMetalSparseResidency, inout KMetalBufferTable, inout KMetalAddressAllocator,
    inout KMetalContext
  ) -> Void
) {
  var bufferSlots = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: 16)
  var addressSlots = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: 20)
  var regionRecords = [KMetalSparseRegionRecord](
    repeating: KMetalSparseRegionRecord(), count: Int(regions))
  bufferSlots.withUnsafeMutableBufferPointer { bufferSlots in
    addressSlots.withUnsafeMutableBufferPointer { addressSlots in
      regionRecords.withUnsafeMutableBufferPointer { regionRecords in
        guard var buffers = KMetalBufferTable(slots: bufferSlots),
          var space = KMetalAddressAllocator(
            base: 0x4000_0000_0000, bytes: 1 << 24, granuleBytes: 0x1000, slots: addressSlots),
          var context = KMetalContext(
            process: 5, adapter: 31, id: 44, epoch: 7, operations: operations),
          let geometry = KMetalSparseGeometry(
            regionBytes: regionBytes, regionCount: regions, unbackedRead: unbackedRead),
          var residency = KMetalSparseResidency(
            context: context, resource: 77, geometry: geometry, storage: regionRecords)
        else { return XCTFail("setup refused") }
        body(&residency, &buffers, &space, &context)
      }
    }
  }
}

/// Make a backing buffer of whole regions, at the space's base or above it,
/// so every region-sized piece sits at a granule-aligned GPU address.
private func makeBacking(
  context: borrowing KMetalContext, buffers: inout KMetalBufferTable,
  space: inout KMetalAddressAllocator, regions: UInt64 = 4, access: UInt64
) -> KMetalBuffer? {
  buffers.create(
    context: context, space: &space, binding: 9, bytes: regions * 0x1000, access: access)
}

private func sparseResidencyAdmitted(
  _ value: consuming KMetalSparseResidency?
) -> Bool {
  if case .some = value { return true }
  return false
}

/// Sparse resources of the KMetal driver contract (Tarwin.md section 22.7
/// rules 4 and 5).
final class KMetalSparseTests: XCTestCase {
  func testBindPublishesTheExactCompositionAfterAnAtomicInstall() {
    withSparse { residency, buffers, space, context in
      guard let buffer = makeBacking(
        context: context, buffers: &buffers, space: &space, access: read | write)
      else { return XCTFail() }
      var installed: KMetalSparseBinding?
      guard
        let binding = residency.bind(
          region: 3, context: context, buffer: buffer, buffers: &buffers,
          offset: 0x1000, access: read | write,
          installAtomically: { installed = $0; return true })
      else { return XCTFail() }
      XCTAssertEqual(binding, installed)
      XCTAssertEqual(binding.region, 3)
      XCTAssertEqual(binding.offset, 0x1000)
      XCTAssertEqual(binding.address % 0x1000, 0)
      XCTAssertEqual(binding.access, read | write)
      XCTAssertEqual(residency.count, 1)
      XCTAssertEqual(residency.binding(region: 3), binding)
      // The backing buffer's memory is held for the binding's life.
      XCTAssertTrue(buffers.inUse(buffer))
    }
  }

  func testUnbackedReadsFollowTheNegotiationAndUnbackedWritesAlwaysFault() {
    withSparse(unbackedRead: .zero) { residency, buffers, space, context in
      guard let buffer = makeBacking(
        context: context, buffers: &buffers, space: &space, access: read | write)
      else { return XCTFail() }
      XCTAssertEqual(residency.access(region: 0, write: false), .zero)
      XCTAssertEqual(residency.access(region: 0, write: true), .fault)
      guard
        residency.bind(
          region: 0, context: context, buffer: buffer, buffers: &buffers,
          offset: 0, access: read | write, installAtomically: { _ in true }) != nil
      else { return XCTFail() }
      guard case .backed = residency.access(region: 0, write: false) else {
        return XCTFail()
      }
      guard case .backed = residency.access(region: 0, write: true) else {
        return XCTFail()
      }
      XCTAssertNil(residency.access(region: 8, write: false))
    }
  }

  func testAFaultNegotiatedResourceNeverReadsZero() {
    withSparse(unbackedRead: .fault) { residency, _, _, _ in
      XCTAssertEqual(residency.access(region: 2, write: false), .fault)
      XCTAssertEqual(residency.access(region: 2, write: true), .fault)
    }
  }

  func testARegionMustBeUnboundBeforeRebinding() {
    withSparse { residency, buffers, space, context in
      guard let buffer = makeBacking(
        context: context, buffers: &buffers, space: &space, access: read | write)
      else { return XCTFail() }
      XCTAssertNotNil(
        residency.bind(
          region: 1, context: context, buffer: buffer, buffers: &buffers,
          offset: 0, access: read, installAtomically: { _ in true }))
      // A direct rebind is refused even with valid backing: an old and a
      // replacement page must never mix inside one region while
      // invalidation is uncertain.
      XCTAssertNil(
        residency.bind(
          region: 1, context: context, buffer: buffer, buffers: &buffers,
          offset: 0x1000, access: read, installAtomically: { _ in true }))
      XCTAssertTrue(
        residency.unbind(region: 1, buffers: &buffers, invalidateAtomically: { _ in true }))
      XCTAssertNotNil(
        residency.bind(
          region: 1, context: context, buffer: buffer, buffers: &buffers,
          offset: 0x1000, access: read, installAtomically: { _ in true }))
    }
  }

  func testBackingValidationIsExact() {
    withSparse { residency, buffers, space, context in
      guard let buffer = makeBacking(
        context: context, buffers: &buffers, space: &space, access: read | write)
      else { return XCTFail() }
      func bind(_ region: UInt32, _ offset: UInt64, _ access: UInt64) -> Bool {
        residency.bind(
          region: region, context: context, buffer: buffer, buffers: &buffers,
          offset: offset, access: access, installAtomically: { _ in true }) != nil
      }
      // A region out of range, an empty or executing access and a range
      // leaving the buffer are all refused before anything is installed.
      XCTAssertFalse(bind(8, 0, read))
      XCTAssertFalse(bind(0, 0, 0))
      XCTAssertFalse(bind(0, 0, KMetalBufferAccess.deviceExecute))
      XCTAssertFalse(bind(0, 0x3001, read))
      XCTAssertTrue(bind(0, 0, read))
    }
  }

  func testAWriteBindingNeedsAWritableBufferAndBackingStaysRegionAligned() {
    withSparse { residency, buffers, space, context in
      guard let readOnly = makeBacking(
        context: context, buffers: &buffers, space: &space, access: read)
      else { return XCTFail() }
      XCTAssertNil(
        residency.bind(
          region: 0, context: context, buffer: readOnly, buffers: &buffers,
          offset: 0, access: write, installAtomically: { _ in true }))
      // With a coarser region granularity than the allocator's granule, a
      // backing that starts one granule into the buffer is never aligned to
      // the region granularity at the GPU address the device translates.
      var coarseRecords = [KMetalSparseRegionRecord](
        repeating: KMetalSparseRegionRecord(), count: 2)
      coarseRecords.withUnsafeMutableBufferPointer { coarseRecords in
        guard
          let coarseGeometry = KMetalSparseGeometry(
            regionBytes: 0x4000, regionCount: 2, unbackedRead: .fault),
          var coarse = KMetalSparseResidency(
            context: context, resource: 78, geometry: coarseGeometry,
            storage: coarseRecords),
          let backing = buffers.create(
            context: context, space: &space, binding: 10, bytes: 0x8000, access: read | write),
          let description = buffers.resolve(backing, context: context)
        else { return XCTFail("coarse setup refused") }
        XCTAssertEqual(description.address % 0x1000, 0)
        XCTAssertNil(
          coarse.bind(
            region: 0, context: context, buffer: backing, buffers: &buffers,
            offset: 0x1000, access: read, installAtomically: { _ in true }))
        if description.address % 0x4000 == 0 {
          XCTAssertNotNil(
            coarse.bind(
              region: 0, context: context, buffer: backing, buffers: &buffers,
              offset: 0, access: read, installAtomically: { _ in true }))
        }
      }
    }
  }

  func testForeignAndEndedContextsBindNothing() {
    withSparse { residency, buffers, space, context in
      guard let buffer = makeBacking(
        context: context, buffers: &buffers, space: &space, access: read | write),
        let foreign = KMetalContext(
          process: 5, adapter: 31, id: 45, epoch: 7, operations: KMetalOperation.render)
      else { return XCTFail() }
      XCTAssertNil(
        residency.bind(
          region: 0, context: foreign, buffer: buffer, buffers: &buffers,
          offset: 0, access: read, installAtomically: { _ in true }))
      context.indicate(.reset)
      XCTAssertNil(
        residency.bind(
          region: 0, context: context, buffer: buffer, buffers: &buffers,
          offset: 0, access: read, installAtomically: { _ in true }))
    }
  }

  func testAFailedInstallPublishesNothingAndHoldsNothing() {
    withSparse { residency, buffers, space, context in
      guard let buffer = makeBacking(
        context: context, buffers: &buffers, space: &space, access: read | write)
      else { return XCTFail() }
      XCTAssertNil(
        residency.bind(
          region: 0, context: context, buffer: buffer, buffers: &buffers,
          offset: 0, access: read, installAtomically: { _ in false }))
      XCTAssertEqual(residency.count, 0)
      XCTAssertNil(residency.binding(region: 0))
      XCTAssertFalse(buffers.inUse(buffer))
      // The region is still bindable: nothing half-installed stands.
      XCTAssertNotNil(
        residency.bind(
          region: 0, context: context, buffer: buffer, buffers: &buffers,
          offset: 0, access: read, installAtomically: { _ in true }))
    }
  }

  func testAFailedInvalidationPreservesTheBindingAndItsHold() {
    withSparse { residency, buffers, space, context in
      guard let buffer = makeBacking(
        context: context, buffers: &buffers, space: &space, access: read | write)
      else { return XCTFail() }
      guard
        let binding = residency.bind(
          region: 2, context: context, buffer: buffer, buffers: &buffers,
          offset: 0, access: read, installAtomically: { _ in true })
      else { return XCTFail() }
      XCTAssertFalse(
        residency.unbind(region: 2, buffers: &buffers, invalidateAtomically: { _ in false }))
      XCTAssertEqual(residency.binding(region: 2), binding)
      XCTAssertTrue(buffers.inUse(buffer))
      XCTAssertTrue(
        residency.unbind(region: 2, buffers: &buffers, invalidateAtomically: { _ in true }))
      XCTAssertNil(residency.binding(region: 2))
      XCTAssertFalse(buffers.inUse(buffer))
    }
  }

  func testABoundBufferCannotReleaseItsMemory() {
    withSparse { residency, buffers, space, context in
      guard let buffer = makeBacking(
        context: context, buffers: &buffers, space: &space, access: read | write)
      else { return XCTFail() }
      guard
        residency.bind(
          region: 0, context: context, buffer: buffer, buffers: &buffers,
          offset: 0, access: read, installAtomically: { _ in true }) != nil
      else { return XCTFail() }
      // Closing the client reference leaves the memory in place: the sparse
      // binding still names it.
      XCTAssertEqual(
        buffers.close(buffer, space: &space, drained: { true }, invalidated: { true }),
        .draining)
      XCTAssertTrue(
        residency.unbind(region: 0, buffers: &buffers, invalidateAtomically: { _ in true }))
      XCTAssertEqual(
        buffers.close(buffer, space: &space, drained: { true }, invalidated: { true }),
        .released)
    }
  }

  func testDisconnectRefusesNewBindingsAndDrainVisitsLiveRegionsInReverseOrder() {
    withSparse { residency, buffers, space, context in
      guard let buffer = makeBacking(
        context: context, buffers: &buffers, space: &space, regions: 8, access: read | write)
      else { return XCTFail() }
      for region: UInt32 in [1, 4, 2] {
        XCTAssertNotNil(
          residency.bind(
            region: region, context: context, buffer: buffer, buffers: &buffers,
            offset: UInt64(region) * 0x1000, access: read, installAtomically: { _ in true }))
      }
      residency.disconnect()
      XCTAssertNil(
        residency.bind(
          region: 0, context: context, buffer: buffer, buffers: &buffers,
          offset: 0, access: read, installAtomically: { _ in true }))
      var order: [UInt32] = []
      XCTAssertTrue(
        residency.drain(buffers: &buffers, invalidateAtomically: {
          order.append($0.region)
          return true
        }))
      XCTAssertEqual(order, [2, 4, 1])
      XCTAssertEqual(residency.count, 0)
      XCTAssertFalse(buffers.inUse(buffer))
    }
  }

  func testAFailedDrainPreservesTheRemainder() {
    withSparse { residency, buffers, space, context in
      guard let buffer = makeBacking(
        context: context, buffers: &buffers, space: &space, access: read | write)
      else { return XCTFail() }
      for region: UInt32 in [0, 1, 2] {
        XCTAssertNotNil(
          residency.bind(
            region: region, context: context, buffer: buffer, buffers: &buffers,
            offset: UInt64(region) * 0x1000, access: read, installAtomically: { _ in true }))
      }
      // Region 2 was published last and drains first; refusing it keeps all
      // three bindings in force, and a retry that succeeds drains all.
      var attempts = 0
      XCTAssertFalse(
        residency.drain(buffers: &buffers, invalidateAtomically: { _ in
          attempts += 1
          return false
        }))
      XCTAssertEqual(attempts, 1)
      XCTAssertEqual(residency.count, 3)
      XCTAssertTrue(
        residency.drain(buffers: &buffers, invalidateAtomically: { _ in true }))
      XCTAssertEqual(residency.count, 0)
    }
  }

  func testResidencyConstructionIsExact() {
    guard var context = KMetalContext(
      process: 5, adapter: 31, id: 44, epoch: 7, operations: KMetalOperation.render)
    else { return XCTFail() }
    XCTAssertNil(KMetalSparseGeometry(regionBytes: 0, regionCount: 4, unbackedRead: .fault))
    XCTAssertNil(KMetalSparseGeometry(regionBytes: 0x1000, regionCount: 0, unbackedRead: .fault))
    guard
      let geometry = KMetalSparseGeometry(regionBytes: 0x1000, regionCount: 2, unbackedRead: .fault)
    else { return XCTFail() }
    var wrongCount = [KMetalSparseRegionRecord](repeating: KMetalSparseRegionRecord(), count: 3)
    wrongCount.withUnsafeMutableBufferPointer { wrongStorage in
      XCTAssertFalse(sparseResidencyAdmitted(KMetalSparseResidency(
        context: context, resource: 77, geometry: geometry, storage: wrongStorage)))
    }
    var records = [KMetalSparseRegionRecord](repeating: KMetalSparseRegionRecord(), count: 2)
    records.withUnsafeMutableBufferPointer { recordStorage in
      XCTAssertFalse(sparseResidencyAdmitted(KMetalSparseResidency(
        context: context, resource: 0, geometry: geometry, storage: recordStorage)))
      // Storage one residency already published into is not pristine and
      // cannot seed another.
      do {
        guard
          var first = KMetalSparseResidency(
            context: context, resource: 77, geometry: geometry, storage: recordStorage)
        else { return XCTFail("first residency refused") }
        var bufferSlots = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: 4)
        var addressSlots = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: 6)
        bufferSlots.withUnsafeMutableBufferPointer { bufferStorage in
          addressSlots.withUnsafeMutableBufferPointer { addressStorage in
            guard var buffers = KMetalBufferTable(slots: bufferStorage),
              var space = KMetalAddressAllocator(
                base: 0x4000_0000_0000, bytes: 1 << 24, granuleBytes: 0x1000,
                slots: addressStorage),
              let buffer = buffers.create(
                context: context, space: &space, binding: 9, bytes: 0x1000,
                access: read | write)
            else { return XCTFail() }
            XCTAssertNotNil(
              first.bind(
                region: 0, context: context, buffer: buffer, buffers: &buffers,
                offset: 0, access: read, installAtomically: { _ in true }))
          }
        }
      }
      XCTAssertFalse(sparseResidencyAdmitted(
        KMetalSparseResidency(context: context, resource: 78, geometry: geometry, storage: recordStorage)))
      context.indicate(.deviceLost)
      var fresh = [KMetalSparseRegionRecord](repeating: KMetalSparseRegionRecord(), count: 2)
      fresh.withUnsafeMutableBufferPointer { freshStorage in
        XCTAssertFalse(sparseResidencyAdmitted(
          KMetalSparseResidency(context: context, resource: 77, geometry: geometry, storage: freshStorage)))
      }
    }
  }
}

/// Sparse binding cost sits in every sparse texture's memory management.
/// Neither bind nor unbind may cost more with the number of regions in the
/// resource or with binding history.
final class KMetalSparseScaleBenchmarkTests: XCTestCase {
  func testBindUnbindCostDoesNotGrowWithRegionsOrHistory() {
    let regionCount: UInt32 = 4096
    var bufferSlots = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: 8)
    var addressSlots = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: 12)
    var regionRecords = [KMetalSparseRegionRecord](
      repeating: KMetalSparseRegionRecord(), count: Int(regionCount))
    bufferSlots.withUnsafeMutableBufferPointer { bufferSlots in
      addressSlots.withUnsafeMutableBufferPointer { addressSlots in
        regionRecords.withUnsafeMutableBufferPointer { regionRecords in
          guard var buffers = KMetalBufferTable(slots: bufferSlots),
            var space = KMetalAddressAllocator(
              base: 0x4000_0000_0000, bytes: 1 << 26, granuleBytes: 0x1000, slots: addressSlots),
            var context = KMetalContext(
              process: 5, adapter: 31, id: 44, epoch: 7, operations: KMetalOperation.render),
            let geometry = KMetalSparseGeometry(
              regionBytes: 0x1000, regionCount: regionCount, unbackedRead: .fault),
            var residency = KMetalSparseResidency(
              context: context, resource: 77, geometry: geometry, storage: regionRecords),
            let buffer = buffers.create(
              context: context, space: &space, binding: 9,
              bytes: UInt64(regionCount) * 0x1000, access: read | write)
          else { return XCTFail("setup refused") }
          flat("kmetal sparse bind+unbind", iterations: 40_000, batch: 4000) { iteration in
            let region = UInt32(iteration % Int(regionCount))
            guard
              residency.bind(
                region: region, context: context, buffer: buffer, buffers: &buffers,
                offset: UInt64(region) * 0x1000, access: read,
                installAtomically: { _ in true }) != nil,
              residency.unbind(region: region, buffers: &buffers, invalidateAtomically: { _ in true })
            else { return false }
            return true
          }
        }
      }
    }
  }
}
