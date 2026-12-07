import TarwinSched
import TarwinSchedPorts
import XCTest

/// Pinned-enough hosted storage for one unit's composition input. The raw
/// backing and array storage stay alive in the fixture for exactly the same
/// reason kernel boot memory stays pinned: the composed banks borrow them.
private final class CompositionUnitFixture {
  let bytes: Int
  let alignment: Int
  let slots: Int
  let backing: UnsafeMutableRawBufferPointer
  var descriptors: [LazyVectorArea]
  var records: [LazyVectorAreaRecord]
  var bankState = LazyVectorAreaBankState()

  init(bytes: Int, alignment: Int, slots: Int) {
    self.bytes = bytes
    self.alignment = alignment
    self.slots = slots
    let plan = LazyVectorAreaPlan(bytes: bytes, alignment: alignment, slots: slots)!
    backing = UnsafeMutableRawBufferPointer.allocate(
      byteCount: plan.totalBytes, alignment: alignment)
    backing.initializeMemory(as: UInt8.self, repeating: 0xcc)
    descriptors = [LazyVectorArea](repeating: LazyVectorArea(address: 0, count: 0), count: slots)
    records = [LazyVectorAreaRecord](repeating: LazyVectorAreaRecord(), count: slots)
  }

  deinit { backing.deallocate() }

  var backingBase: UInt64 { UInt64(UInt(bitPattern: backing.baseAddress!)) }

  func input(
    unit: ExtendedVectorUnit, backingBase: UInt64? = nil,
    descriptorCount: Int? = nil, recordCount: Int? = nil
  ) -> LazyVectorUnitBootStorage {
    descriptors.withUnsafeMutableBufferPointer { areas in
      records.withUnsafeMutableBufferPointer { records in
        withUnsafeMutablePointer(to: &bankState) { state in
          let areaSlice = UnsafeMutableBufferPointer(
            start: areas.baseAddress, count: descriptorCount ?? slots)
          let recordSlice = UnsafeMutableBufferPointer(
            start: records.baseAddress, count: recordCount ?? slots)
          return unsafe LazyVectorUnitBootStorage(
            unit: unit, bytes: bytes, alignment: alignment, slots: slots,
            backingBase: backingBase ?? self.backingBase,
            areas: areaSlice, records: recordSlice, state: state)
        }
      }
    }
  }
}

private func compose(
  _ inputs: [LazyVectorUnitBootStorage]
) -> LazyVectorComposition.Outcome {
  inputs.withUnsafeBufferPointer { unsafe LazyVectorComposition.build(units: $0) }
}

private func refused(
  _ outcome: LazyVectorComposition.Outcome, as expected: LazyVectorCompositionFailure
) -> Bool {
  guard case let .failure(error) = outcome else { return false }
  return error == expected
}

/// Boot composition of section 12.10's fixed lazy-unit memory. These tests
/// exercise the machine-composition boundary itself: exact disjoint memory,
/// no allocation in the composition implementation and no partially trusted
/// geometry.
final class LazyVectorCompositionTests: XCTestCase {
  func testComposesIndependentMachineWideBanksForPresentUnits() {
    let sve = CompositionUnitFixture(bytes: 128, alignment: 16, slots: 2)
    let sme = CompositionUnitFixture(bytes: 640, alignment: 16, slots: 1)
    let amx = CompositionUnitFixture(bytes: 8_192, alignment: 64, slots: 3)

    let result = compose([
      sve.input(unit: .sve), sme.input(unit: .sme), amx.input(unit: .amx),
    ])
    guard case let .success(composition) = result else {
      XCTFail("valid disjoint pinned memory was refused: \(result)")
      return
    }
    XCTAssertEqual(composition.sveSlots, 2)
    XCTAssertEqual(composition.smeSlots, 1)
    XCTAssertEqual(composition.amxSlots, 3)

    var areas = composition.areas
    let sveArea = areas.prepareArea(of: .sve, thread: 11)
    let smeArea = areas.prepareArea(of: .sme, thread: 11)
    let amxArea = areas.prepareArea(of: .amx, thread: 11)
    XCTAssertEqual(sveArea?.count, 128)
    XCTAssertEqual(smeArea?.count, 640)
    XCTAssertEqual(amxArea?.count, 8_192)
    XCTAssertEqual((sveArea?.address ?? 1) & 15, 0)
    XCTAssertEqual((amxArea?.address ?? 1) & 63, 0)
    XCTAssertNotEqual(sveArea?.address, smeArea?.address)
    XCTAssertNotEqual(sveArea?.address, amxArea?.address)
    XCTAssertEqual(
      areas.ownedUnitMask(thread: 11),
      ExtendedVectorUnit.sve.bit | ExtendedVectorUnit.sme.bit | ExtendedVectorUnit.amx.bit)
  }

  func testEmptyInputComposesAMachineWithNoLazyUnits() {
    guard case let .success(composition) = compose([]) else {
      XCTFail("a machine without lazy units was refused")
      return
    }
    var areas = composition.areas
    XCTAssertEqual(composition.sveSlots, 0)
    XCTAssertEqual(composition.smeSlots, 0)
    XCTAssertEqual(composition.amxSlots, 0)
    XCTAssertNil(areas.prepareArea(of: .sve, thread: 1))
    XCTAssertNil(areas.prepareArea(of: .sme, thread: 1))
    XCTAssertNil(areas.prepareArea(of: .amx, thread: 1))
  }

  func testOmittedUnitsAreAbsentRatherThanZeroCapacityBanks() {
    let amx = CompositionUnitFixture(bytes: 1_024, alignment: 64, slots: 1)
    guard case let .success(composition) = compose([amx.input(unit: .amx)]) else {
      XCTFail("a machine with AMX alone was refused")
      return
    }
    var areas = composition.areas
    XCTAssertNil(areas.prepareArea(of: .sve, thread: 7))
    XCTAssertNil(areas.prepareArea(of: .sme, thread: 7))
    XCTAssertNotNil(areas.prepareArea(of: .amx, thread: 7))
    XCTAssertEqual(areas.ownedUnitMask(thread: 7), ExtendedVectorUnit.amx.bit)
  }

  func testDuplicateUnitAndMalformedGeometryRejectTheWholeGeneration() {
    let first = CompositionUnitFixture(bytes: 128, alignment: 16, slots: 1)
    let second = CompositionUnitFixture(bytes: 128, alignment: 16, slots: 1)
    XCTAssertTrue(refused(
      compose([first.input(unit: .sve), second.input(unit: .sve)]),
      as: .duplicateUnit(.sve)))

    XCTAssertTrue(refused(
      compose([first.input(unit: .sve, descriptorCount: 0)]),
      as: .invalidGeometry(.sve)))
    XCTAssertTrue(refused(
      compose([first.input(unit: .sve, recordCount: 0)]),
      as: .invalidGeometry(.sve)))
    XCTAssertTrue(refused(
      compose([first.input(unit: .sve, backingBase: first.backingBase + 1)]),
      as: .populationRefused(.sve)))
  }

  func testOverlappingBackingMemoryIsRejectedBeforeDescriptorsAreTrusted() {
    let sve = CompositionUnitFixture(bytes: 128, alignment: 16, slots: 1)
    let sme = CompositionUnitFixture(bytes: 128, alignment: 16, slots: 1)
    let result = compose([
      sve.input(unit: .sve),
      sme.input(unit: .sme, backingBase: sve.backingBase),
    ])
    XCTAssertTrue(refused(result, as: .overlappingMemory(.sme)))

    // The overlapping generation was rejected before initialization, so the
    // second unit's caller-owned descriptor still contains only its initial
    // invalid sentinel rather than a partially published area.
    XCTAssertEqual(sme.descriptors[0], LazyVectorArea(address: 0, count: 0))
  }

  func testOverlappingBookkeepingMemoryIsRejectedEvenWhenBackingIsDisjoint() {
    let sve = CompositionUnitFixture(bytes: 128, alignment: 16, slots: 1)
    let sme = CompositionUnitFixture(bytes: 128, alignment: 16, slots: 1)
    let outcome = sve.descriptors.withUnsafeMutableBufferPointer { sharedAreas in
      sve.records.withUnsafeMutableBufferPointer { sveRecords in
        sme.records.withUnsafeMutableBufferPointer { smeRecords in
          withUnsafeMutablePointer(to: &sve.bankState) { sveState in
            withUnsafeMutablePointer(to: &sme.bankState) { smeState in
              let first = unsafe LazyVectorUnitBootStorage(
                unit: .sve, bytes: sve.bytes, alignment: sve.alignment, slots: sve.slots,
                backingBase: sve.backingBase,
                areas: sharedAreas, records: sveRecords, state: sveState)
              let second = unsafe LazyVectorUnitBootStorage(
                unit: .sme, bytes: sme.bytes, alignment: sme.alignment, slots: sme.slots,
                backingBase: sme.backingBase,
                areas: sharedAreas, records: smeRecords, state: smeState)
              return compose([first, second])
            }
          }
        }
      }
    }
    XCTAssertTrue(refused(outcome, as: .overlappingMemory(.sme)))
  }

  func testAdjacentButDisjointMemoryIsAccepted() {
    let sve = CompositionUnitFixture(bytes: 128, alignment: 16, slots: 1)
    let sme = CompositionUnitFixture(bytes: 128, alignment: 16, slots: 1)
    let svePlan = LazyVectorAreaPlan(bytes: 128, alignment: 16, slots: 1)!
    let smePlan = LazyVectorAreaPlan(bytes: 128, alignment: 16, slots: 1)!
    let slab = UnsafeMutableRawBufferPointer.allocate(
      byteCount: svePlan.totalBytes + smePlan.totalBytes, alignment: 16)
    defer { slab.deallocate() }
    let firstBase = UInt64(UInt(bitPattern: slab.baseAddress!))
    let adjacent = firstBase + UInt64(svePlan.totalBytes)
    guard case .success = compose([
      sve.input(unit: .sve, backingBase: firstBase),
      sme.input(unit: .sme, backingBase: adjacent),
    ]) else {
      XCTFail("exactly adjacent disjoint backing was mistaken for overlap")
      return
    }
  }

  /// Composition is boot-time linear in pinned slot capacity because each
  /// descriptor and free-list node must be initialized once. This benchmark
  /// keeps that operation visible without turning it into a per-thread or
  /// per-CPU cost.
  func testCompositionBenchmarkScalesWithPinnedSlotsOnly() {
    measureOperations {
      for slots in [256, 1_024] {
        let sve = CompositionUnitFixture(bytes: 128, alignment: 16, slots: slots)
        let sme = CompositionUnitFixture(bytes: 256, alignment: 16, slots: slots)
        let amx = CompositionUnitFixture(bytes: 1_024, alignment: 64, slots: slots)
        guard case let .success(composition) = compose([
          sve.input(unit: .sve), sme.input(unit: .sme), amx.input(unit: .amx),
        ]) else {
          XCTFail("scale composition was refused")
          return
        }
        XCTAssertEqual(composition.sveSlots, slots)
        XCTAssertEqual(composition.smeSlots, slots)
        XCTAssertEqual(composition.amxSlots, slots)
      }
    }
  }
}
