import Foundation
import TarwinSecurity
import XCTest

@testable import TarwinSecurityKernel

/// Section 25.2's handle-table roots: the root that binds a process table's
/// storage, capacity, salt, chain heads, population and ceiling is protected
/// state, changed only through the gate and read only as a complete snapshot.
final class ProtectedHandleTableRootTests: XCTestCase {
  private let owner = UInt64(77)
  private let base = UInt64(0x1000_0000)

  private func shape(
    capacity: Int = 8, salt: UInt8 = 0x5A, limit: Int = 6
  ) -> ProtectedHandleTableRootShape {
    ProtectedHandleTableRootShape(
      storageBase: base, storageByteCount: capacity * 8, capacity: capacity, salt: salt,
      initialLimit: limit)
  }

  private func occupiedMutation(
    firstFree: Int = 1, liveHead: Int = 0, unused: Int = 7, count: Int = 1,
    limit: Int = 6
  ) -> ProtectedHandleTableRootMutation {
    ProtectedHandleTableRootMutation(
      firstFree: firstFree, liveHead: liveHead, unused: unused, count: count,
      limit: limit)
  }

  private func emptyMutation(
    capacity: Int = 8, limit: Int = 6
  ) -> ProtectedHandleTableRootMutation {
    ProtectedHandleTableRootMutation(
      firstFree: 0, liveHead: -1, unused: capacity, count: 0, limit: limit)
  }

  private func installEntitlement(
    in data: KernelProtectedData<ModelPort>, owner: UInt64
  ) -> UInt32? {
    guard
      case .installed(let slot) = data.installEntitlements(
        owner: owner, signed: KernelEntitlements(mask: 0), jobCeiling: 0)
    else { return nil }
    return slot
  }

  func testLayoutReservesWholeHandleRootPagesBeforeResources() throws {
    let layout = try XCTUnwrap(
      ProtectedDataLayout(imageCapacity: 4, processCapacity: 4, pageWordCount: 512))
    XCTAssertEqual(layout.handleRootFirstWord % 512, 0)
    XCTAssertEqual(layout.resourceFirstWord % 512, 0)
    XCTAssertEqual(layout.handleRootWordCount % 512, 0)
    XCTAssertGreaterThanOrEqual(
      layout.handleRootWordCount, 5 * ProtectedHandleTableRootLayout.recordWordCount)
    XCTAssertEqual(
      layout.resourceFirstWord, layout.handleRootFirstWord + layout.handleRootWordCount)
  }

  func testInstallReadUpdateAndRemoveRootExactly() throws {
    let fixture = try XCTUnwrap(Fixture())
    let data = fixture.data
    try fixture.port.run(cpu: 0) {
      XCTAssertEqual(installEntitlement(in: data, owner: owner), 1)
      XCTAssertEqual(
        data.installHandleTableRoot(slot: 1, owner: owner, storage: shape()), .written)
      let installed = try XCTUnwrap(data.handleTableRoot(slot: 1, owner: owner))
      XCTAssertEqual(installed.generation, 1)
      XCTAssertEqual(installed.owner, owner)
      XCTAssertEqual(installed.storageBase, base)
      XCTAssertEqual(installed.capacity, 8)
      XCTAssertEqual(installed.salt, 0x5A)
      XCTAssertEqual(installed.mutation, emptyMutation())
      XCTAssertNil(data.handleTableRoot(slot: 1, owner: owner + 1))
      XCTAssertNil(data.handleTableRoot(slot: 2, owner: owner))

      let occupied = occupiedMutation()
      XCTAssertEqual(
        data.updateHandleTableRoot(slot: 1, owner: owner, mutation: occupied), .written)
      XCTAssertEqual(
        try XCTUnwrap(data.handleTableRoot(slot: 1, owner: owner)).mutation, occupied)

      // Removal is invalid while the root still names a live entry. Once the
      // table drain returns the root to empty shape, removal clears the live
      // sequence and a later installation advances the slot generation.
      XCTAssertEqual(data.removeHandleTableRoot(slot: 1, owner: owner), .invalid)
      // Tightening the ceiling below the live population is exact handle
      // table behavior: existing handles remain live while no new allocation
      // is admitted. The ceiling still never widens afterward.
      let tightenedBelowPopulation = ProtectedHandleTableRootMutation(
        firstFree: 1, liveHead: 0, unused: 7, count: 1, limit: 0)
      XCTAssertEqual(
        data.updateHandleTableRoot(
          slot: 1, owner: owner, mutation: tightenedBelowPopulation), .written)
      XCTAssertEqual(
        try XCTUnwrap(data.handleTableRoot(slot: 1, owner: owner)).mutation,
        tightenedBelowPopulation)
      XCTAssertEqual(
        data.updateHandleTableRoot(slot: 1, owner: owner, mutation: occupied), .invalid)
      let drainedBelowCeiling = ProtectedHandleTableRootMutation(
        firstFree: 0, liveHead: -1, unused: 8, count: 0, limit: 0)
      XCTAssertEqual(
        data.updateHandleTableRoot(
          slot: 1, owner: owner, mutation: drainedBelowCeiling), .written)
      XCTAssertEqual(data.removeHandleTableRoot(slot: 1, owner: owner), .written)
      XCTAssertNil(data.handleTableRoot(slot: 1, owner: owner))
      XCTAssertEqual(
        data.installHandleTableRoot(slot: 1, owner: owner, storage: shape()), .written)
      XCTAssertEqual(
        try XCTUnwrap(data.handleTableRoot(slot: 1, owner: owner)).generation, 5)
      XCTAssertFalse(fixture.port.interruptsMasked)
      XCTAssertFalse(fixture.port.aliasOpen)
    }
    XCTAssertEqual(fixture.port.refusedStores, 0)
  }

  /// The sequence number of a later incarnation may be the same small even
  /// value as an earlier one. The mutation generation is therefore a second
  /// publication edge, written only after the data words it summarizes.
  func testMutationGenerationPublicationOrderAndAdvancement() throws {
    let fixture = try XCTUnwrap(Fixture())
    let data = fixture.data
    try fixture.port.run(cpu: 0) {
      XCTAssertEqual(installEntitlement(in: data, owner: owner), 1)
      let first = data.layout.handleRootFirstWord
        + ProtectedHandleTableRootLayout.recordWordCount
      var stores: [(word: Int, value: UInt64)] = []
      fixture.port.whileStoring = { word, value in stores.append((word, value)) }
      XCTAssertEqual(
        data.installHandleTableRoot(slot: 1, owner: owner, storage: shape()), .written)
      fixture.port.whileStoring = nil
      var words = stores.filter { $0.word >= first && $0.word < first + 16 }
        .map { $0.word }
      XCTAssertEqual(
        words,
        [first + 2, first + 3, first + 4, first + 5, first + 6, first + 7, first + 8,
          first + 9, first + 1, first])
      XCTAssertEqual(
        try XCTUnwrap(data.handleTableRoot(slot: 1, owner: owner)).generation, 1)

      stores.removeAll()
      fixture.port.whileStoring = { word, value in stores.append((word, value)) }
      XCTAssertEqual(
        data.updateHandleTableRoot(slot: 1, owner: owner, mutation: occupiedMutation()),
        .written)
      fixture.port.whileStoring = nil
      let rootStores = stores.filter { $0.word >= first && $0.word < first + 16 }
      words = rootStores.map { $0.word }
      XCTAssertEqual(
        words,
        [first, first + 5, first + 6, first + 7, first + 8, first + 9, first + 1, first])
      XCTAssertEqual(rootStores.map { $0.value }, [3, 2, 1, 7, 1, 6, 2, 4])
      let updated = try XCTUnwrap(data.handleTableRoot(slot: 1, owner: owner))
      XCTAssertEqual(updated.generation, 2)
      XCTAssertEqual(updated.mutation, occupiedMutation())
    }
  }

  func testMalformedStaticAndMutableShapesWriteNothing() throws {
    let fixture = try XCTUnwrap(Fixture())
    let data = fixture.data
    try fixture.port.run(cpu: 0) {
      // A root cannot exist without the entitlement record that makes the
      // slot a process, even when the root's own shape is valid.
      XCTAssertEqual(
        data.installHandleTableRoot(slot: 1, owner: owner, storage: shape()), .invalid)
      XCTAssertEqual(installEntitlement(in: data, owner: owner), 1)
      XCTAssertEqual(
        data.installHandleTableRoot(
          slot: 0, owner: owner, storage: shape()), .invalid)
      XCTAssertEqual(
        data.installHandleTableRoot(
          slot: 1, owner: 0, storage: shape()), .invalid)
      XCTAssertEqual(
        data.installHandleTableRoot(
          slot: 1, owner: owner,
          storage: ProtectedHandleTableRootShape(
            storageBase: 0, storageByteCount: 64, capacity: 8, salt: 0, initialLimit: 8)),
        .invalid)
      XCTAssertEqual(
        data.installHandleTableRoot(
          slot: 1, owner: owner,
          storage: ProtectedHandleTableRootShape(
            storageBase: base + 1, storageByteCount: 64, capacity: 8, salt: 0, initialLimit: 8)),
        .invalid)
      XCTAssertEqual(
        data.installHandleTableRoot(
          slot: 1, owner: owner,
          storage: ProtectedHandleTableRootShape(
            storageBase: base, storageByteCount: 0, capacity: 0, salt: 0, initialLimit: 0)),
        .invalid)
      XCTAssertEqual(
        data.installHandleTableRoot(
          slot: 1, owner: owner,
          storage: ProtectedHandleTableRootShape(
            storageBase: base, storageByteCount: 64, capacity: 8, salt: 0, initialLimit: 9)),
        .invalid)
      // A byte extent below one word per entry, an unaligned extent or an
      // interval that leaves the address space is malformed input, proved
      // before any write exactly like the static shape refusals above.
      XCTAssertEqual(
        data.installHandleTableRoot(
          slot: 1, owner: owner,
          storage: ProtectedHandleTableRootShape(
            storageBase: base, storageByteCount: 56, capacity: 8, salt: 0, initialLimit: 8)),
        .invalid)
      XCTAssertEqual(
        data.installHandleTableRoot(
          slot: 1, owner: owner,
          storage: ProtectedHandleTableRootShape(
            storageBase: base, storageByteCount: 68, capacity: 8, salt: 0, initialLimit: 8)),
        .invalid)
      XCTAssertEqual(
        data.installHandleTableRoot(
          slot: 1, owner: owner,
          storage: ProtectedHandleTableRootShape(
            storageBase: UInt64.max - 32, storageByteCount: 64, capacity: 8, salt: 0,
            initialLimit: 8)),
        .invalid)
      XCTAssertNil(data.handleTableRoot(slot: 1, owner: owner))

      XCTAssertEqual(
        data.installHandleTableRoot(slot: 1, owner: owner, storage: shape()), .written)
      let before = try XCTUnwrap(data.handleTableRoot(slot: 1, owner: owner))
      let badPairs = [
        occupiedMutation(firstFree: -1, unused: 7),
        occupiedMutation(firstFree: 8),
        occupiedMutation(firstFree: 0, liveHead: 0),
        occupiedMutation(liveHead: -1),
        occupiedMutation(count: 7),
        occupiedMutation(unused: 8),
        occupiedMutation(limit: 7),
      ]
      for bad in badPairs {
        XCTAssertEqual(
          data.updateHandleTableRoot(slot: 1, owner: owner, mutation: bad), .invalid)
      }
      XCTAssertEqual(
        try XCTUnwrap(data.handleTableRoot(slot: 1, owner: owner)), before)
      XCTAssertEqual(fixture.port.refusedStores, 0)
    }
  }

  func testCorruptOrOpenSequenceFailsClosed() throws {
    let fixture = try XCTUnwrap(Fixture())
    let (port, data) = (fixture.port, fixture.data)
    port.run(cpu: 0) {
      XCTAssertEqual(installEntitlement(in: data, owner: owner), 1)
      XCTAssertEqual(
        data.installHandleTableRoot(slot: 1, owner: owner, storage: shape()), .written)
      let first = data.layout.handleRootFirstWord
        + ProtectedHandleTableRootLayout.recordWordCount

      // A nonzero reserved word is corruption: no lookup, update or second
      // installation may use the record.
      port.forceStore(first + 10, 1)
      XCTAssertNil(data.handleTableRoot(slot: 1, owner: owner))
      XCTAssertEqual(
        data.updateHandleTableRoot(
          slot: 1, owner: owner, mutation: occupiedMutation()), .corruptStore)
      port.forceStore(first + 10, 0)

      // An odd sequence is an open or torn mutation. Readers use their
      // bounded retry and then fail closed; writers treat it as corrupt
      // rather than publishing beside unknown state.
      port.forceStore(first, 3)
      XCTAssertNil(data.handleTableRoot(slot: 1, owner: owner))
      XCTAssertEqual(data.removeHandleTableRoot(slot: 1, owner: owner), .corruptStore)
      port.forceStore(first, 2)
      XCTAssertNotNil(data.handleTableRoot(slot: 1, owner: owner))

      // Generation exhaustion is terminal rather than an ABA wrap. The root
      // remains readable evidence, but no mutation may reuse its namespace.
      port.forceStore(first + 1, UInt64.max)
      XCTAssertEqual(
        data.updateHandleTableRoot(
          slot: 1, owner: owner, mutation: occupiedMutation()), .invalid)
      port.forceStore(first + 1, 1)
      XCTAssertEqual(
        data.updateHandleTableRoot(
          slot: 1, owner: owner, mutation: occupiedMutation()), .written)
      XCTAssertEqual(port.refusedStores, 0)
    }
  }

  func testProcessSecurityInstallsEntitlementsAndRootInOneTransition() throws {
    let fixture = try XCTUnwrap(Fixture(processes: 2))
    let data = fixture.data
    try fixture.port.run(cpu: 0) {
      guard
        case .installed(let slot) = data.installProcessSecurityState(
          owner: owner, signed: KernelEntitlements(mask: 0b101), jobCeiling: 0b111,
          handleTable: shape())
      else { return XCTFail("process security state was not installed") }
      XCTAssertEqual(data.entitlements(slot: slot, owner: owner).mask, 0b101)
      let root = try XCTUnwrap(data.handleTableRoot(slot: slot, owner: owner))
      XCTAssertEqual(root.mutation, emptyMutation())
      XCTAssertEqual(root.storageBase, base)

      // Invalid root input is proved before allocation: it consumes no
      // entitlement slot.
      XCTAssertEqual(
        data.installProcessSecurityState(
          owner: owner + 1, signed: KernelEntitlements(mask: 1), jobCeiling: 1,
          handleTable: ProtectedHandleTableRootShape(
            storageBase: 0, storageByteCount: 64, capacity: 8, salt: 0, initialLimit: 8)),
        .invalidHandleTable)
      XCTAssertEqual(data.liveProcessCount, 1)

      guard
        case .installed(let second) = data.installProcessSecurityState(
          owner: owner + 2, signed: KernelEntitlements(mask: 1), jobCeiling: 1,
          handleTable: shape())
      else { return XCTFail("second process security state was not installed") }
      XCTAssertNotEqual(second, slot)
      XCTAssertEqual(
        data.installProcessSecurityState(
          owner: owner + 3, signed: KernelEntitlements(mask: 1), jobCeiling: 1,
          handleTable: shape()),
        .full)

      // A table that still has a live entry is not torn down. Draining the
      // root back to empty shape lets the paired transition withdraw both
      // protected records and return the process slot.
      XCTAssertEqual(
        data.updateHandleTableRoot(
          slot: second, owner: owner + 2, mutation: occupiedMutation()), .written)
      XCTAssertEqual(
        data.removeProcessSecurityState(slot: second, owner: owner + 2), .invalid)
      XCTAssertNotNil(data.handleTableRoot(slot: second, owner: owner + 2))
      XCTAssertEqual(data.entitlements(slot: second, owner: owner + 2).mask, 1)
      XCTAssertEqual(
        data.updateHandleTableRoot(
          slot: second, owner: owner + 2, mutation: emptyMutation()), .written)
      XCTAssertEqual(
        data.removeProcessSecurityState(slot: second, owner: owner + 2), .removed)
      XCTAssertNil(data.handleTableRoot(slot: second, owner: owner + 2))
      XCTAssertEqual(data.entitlements(slot: second, owner: owner + 2).mask, 0)
      XCTAssertEqual(data.liveProcessCount, 1)
    }
    XCTAssertEqual(fixture.port.refusedStores, 0)
  }

  /// Section 25.2 memory shape: the storage a root names is ordinary
  /// pinned memory, proved disjoint from the protected run and every byte
  /// of protected-data control memory before the first write. Either
  /// overlap is a write-nothing refusal, and in the composed installation
  /// it consumes no entitlement slot.
  func testStorageOverlappingProtectedMemoryIsRefusedBeforeAnyWrite() throws {
    let fixture = try XCTUnwrap(Fixture())
    let (port, data) = (fixture.port, fixture.data)
    try fixture.port.run(cpu: 0) {
      XCTAssertEqual(installEntitlement(in: data, owner: owner), 1)
      let run = try XCTUnwrap(port.protectedRunBytes)
      let runBase = UInt64(UInt(bitPattern: run.baseAddress))
      let runEnd = runBase + UInt64(run.count)

      // Storage anywhere inside the protected run, or straddling either
      // edge of it, names bytes the gated writer owns.
      for base2 in [runBase, runBase + 4096, runEnd - 64, runEnd - 8] {
        let overlapping = ProtectedHandleTableRootShape(
          storageBase: base2, storageByteCount: 64, capacity: 8, salt: 0x5A, initialLimit: 6)
        XCTAssertEqual(
          data.installHandleTableRoot(slot: 1, owner: owner, storage: overlapping),
          .storageOverlapsProtectedRun)
        XCTAssertEqual(
          data.installProcessSecurityState(
            owner: owner + 1, signed: KernelEntitlements(mask: 0), jobCeiling: 0,
            handleTable: overlapping),
          .storageOverlapsProtectedRun)
      }
      XCTAssertNil(data.handleTableRoot(slot: 1, owner: owner))
      XCTAssertEqual(data.liveProcessCount, 1)

      // Protected-data control memory is equally condemned: the lock state,
      // the per-CPU writers and the slot-chain backing are pinned mutable
      // evidence ordinary cell writes must never reach.
      for condemned in fixture.controlMemoryBases {
        let overlapping = ProtectedHandleTableRootShape(
          storageBase: condemned, storageByteCount: 64, capacity: 8, salt: 0x5A,
          initialLimit: 6)
        XCTAssertEqual(
          data.installHandleTableRoot(slot: 1, owner: owner, storage: overlapping),
          .storageOverlapsControlMemory)
        XCTAssertEqual(
          data.installProcessSecurityState(
            owner: owner + 1, signed: KernelEntitlements(mask: 0), jobCeiling: 0,
            handleTable: overlapping),
          .storageOverlapsControlMemory)
      }
      XCTAssertNil(data.handleTableRoot(slot: 1, owner: owner))
      XCTAssertEqual(data.liveProcessCount, 1)

      // Ordinary storage adjacent to either side of the protected run is
      // exactly the admitted shape: the proof is an interval comparison,
      // not a conservative exclusion zone.
      for adjacentBase in [runBase - 64, runEnd] {
        let adjacent = ProtectedHandleTableRootShape(
          storageBase: adjacentBase, storageByteCount: 64, capacity: 8, salt: 0x5A,
          initialLimit: 6)
        XCTAssertEqual(
          data.installHandleTableRoot(slot: 1, owner: owner, storage: adjacent), .written)
        XCTAssertEqual(
          try XCTUnwrap(data.handleTableRoot(slot: 1, owner: owner)).storageBase, adjacentBase)
        XCTAssertEqual(data.removeHandleTableRoot(slot: 1, owner: owner), .written)
      }
      XCTAssertEqual(fixture.port.refusedStores, 0)
    }
  }

  /// A port that cannot prove its protected run's byte interval makes the
  /// storage memory-shape proof impossible: installation fails closed with
  /// the exact unprovable case and writes nothing, rather than guessing
  /// whether the named storage aliases protected memory.
  func testUnprovableProtectedRunFailsInstallationClosed() throws {
    let model = ModelPort(cpuCount: 1, pageWordCount: 512, pageCount: 8)
    let port = RunlessPort(base: model)
    let state: UnsafeMutablePointer<ProtectedDataState> = .allocate(capacity: 1)
    let imageLinks: UnsafeMutableBufferPointer<UInt32> = .allocate(capacity: 5)
    let processLinks: UnsafeMutableBufferPointer<UInt32> = .allocate(capacity: 5)
    let writers: UnsafeMutableBufferPointer<GatedWriter> = .allocate(capacity: 1)
    defer {
      state.deinitialize(count: 1)
      state.deallocate()
      imageLinks.deallocate()
      processLinks.deallocate()
      writers.deallocate()
    }
    let data = try XCTUnwrap(
      KernelProtectedData(
        port: port, resources: resourceLayout, state: state, imageLinks: imageLinks,
        processLinks: processLinks, writers: writers))
    model.run(cpu: 0) {
      guard
        case .installed(let slot) = data.installEntitlements(
          owner: owner, signed: KernelEntitlements(mask: 0), jobCeiling: 0)
      else { return XCTFail("entitlement record was not installed") }
      XCTAssertEqual(
        data.installHandleTableRoot(slot: slot, owner: owner, storage: shape()),
        .protectedRunUnprovable)
      XCTAssertEqual(
        data.installProcessSecurityState(
          owner: owner + 1, signed: KernelEntitlements(mask: 0), jobCeiling: 0,
          handleTable: shape()),
        .protectedRunUnprovable)
      XCTAssertNil(data.handleTableRoot(slot: slot, owner: owner))
      XCTAssertEqual(data.liveProcessCount, 1)
      XCTAssertEqual(model.refusedStores, 0)
    }
  }
}
