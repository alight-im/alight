import TarwinMemoryKernel
import TarwinMM
import TarwinSecurity
import XCTest

private final class RecordingRoles: ProtectedPhysicalPageRoles {
  var role: PageRole? = .anonymous
  var queries: [(physical: UInt64, bytes: UInt64)] = []

  func pageRole(physicalAddress: UInt64, byteCount: UInt64) -> PageRole? {
    queries.append((physicalAddress, byteCount))
    return role
  }
}

private final class RecordingGate: ProtectedPageTableGate {
  struct Write {
    var word: Int
    var value: UInt64
    var architecture: CpuArchitecture
    var depth: UInt8
    var space: PageTableSpace
  }

  var protectedPageWordCount: Int
  var writeOutcome: GatedWriteOutcome = .written
  var clearOutcome: GatedWriteOutcome = .written
  var writes: [Write] = []
  var clearedPages: [Int] = []

  init(pageWordCount: Int = 512) {
    protectedPageWordCount = pageWordCount
  }

  func writeProtectedPageTableEntry(
    _ word: Int, value: UInt64, architecture: CpuArchitecture, depthFromLeaf: UInt8,
    space: PageTableSpace,
    targetRole: (_ physicalAddress: UInt64, _ byteCount: UInt64) -> PageRole?
  ) -> GatedWriteOutcome {
    writes.append(Write(
      word: word, value: value, architecture: architecture,
      depth: depthFromLeaf, space: space))
    // The writer must hand the gate a live role lookup. The real gate asks
    // it inside the validating window; ask once here so the forwarding is
    // part of the behavior under test.
    _ = targetRole(0x5000, 4096)
    return writeOutcome
  }

  func clearProtectedPageTablePage(_ page: Int) -> GatedWriteOutcome {
    clearedPages.append(page)
    return clearOutcome
  }
}

final class ProtectedTableEntryWriterTests: XCTestCase {
  private let base: UInt64 = 0x20_0000
  private let tableBytes: UInt64 = 4096

  private func tableStorage(_ entries: Int = 512) -> UnsafeMutablePointer<UInt64> {
    UnsafeMutablePointer<UInt64>.allocate(capacity: entries)
  }

  private func makeWriter(
    gate: RecordingGate, roles: RecordingRoles, base: UInt64? = nil,
    architecture: CpuArchitecture = .x64
  ) -> ProtectedTableEntryWriter<RecordingGate, RecordingRoles>? {
    ProtectedTableEntryWriter(
      gate: gate, roles: roles, architecture: architecture,
      regionPhysicalBase: base ?? self.base, space: .user)
  }

  func testClearingATableUsesItsProtectedRegionPage() {
    let gate = RecordingGate()
    let roles = RecordingRoles()
    guard var writer = makeWriter(gate: gate, roles: roles) else {
      return XCTFail("the writer refused exact table geometry")
    }
    let table = tableStorage()
    defer { table.deallocate() }

    XCTAssertTrue(writer.clearTable(physical: base, table: table, entries: 512))
    XCTAssertTrue(writer.clearTable(physical: base + tableBytes, table: table, entries: 512))
    XCTAssertEqual(gate.clearedPages, [0, 1])
  }

  func testClearingRejectsFramesOutsideTheProtectedTableGeometry() {
    let gate = RecordingGate()
    let roles = RecordingRoles()
    guard var writer = makeWriter(gate: gate, roles: roles) else {
      return XCTFail("the writer refused exact table geometry")
    }
    let table = tableStorage()
    defer { table.deallocate() }

    XCTAssertFalse(writer.clearTable(physical: base - tableBytes, table: table, entries: 512))
    XCTAssertFalse(writer.clearTable(physical: base + 8, table: table, entries: 512))
    XCTAssertFalse(writer.clearTable(physical: base, table: table, entries: 511))
    XCTAssertEqual(gate.clearedPages, [])

    gate.clearOutcome = .busy
    XCTAssertFalse(writer.clearTable(physical: base, table: table, entries: 512))
    XCTAssertEqual(gate.clearedPages, [0])
  }

  func testAnEntryStoreIsTranslatedToARegionWordAndForwardedThroughTheGate() {
    let gate = RecordingGate()
    let roles = RecordingRoles()
    guard var writer = makeWriter(gate: gate, roles: roles) else {
      return XCTFail("the writer refused exact table geometry")
    }
    let table = tableStorage()
    defer { table.deallocate() }
    let entry: UInt64 = 0x0000_0000_0000_5103

    XCTAssertTrue(
      writer.storeEntry(
        physical: base + tableBytes, index: 7, depth: 0, entry: entry,
        slot: table.advanced(by: 7)))

    guard let write = gate.writes.first, gate.writes.count == 1 else {
      return XCTFail("the gate did not receive exactly one write")
    }
    XCTAssertEqual(write.word, 512 + 7)
    XCTAssertEqual(write.value, entry)
    XCTAssertEqual(write.architecture, .x64)
    XCTAssertEqual(write.depth, 0)
    XCTAssertEqual(write.space, .user)
    XCTAssertEqual(roles.queries.count, 1)
  }

  func testAKernelTableStoreStatesKernelSpaceExactly() {
    let gate = RecordingGate()
    let roles = RecordingRoles()
    guard var writer = ProtectedTableEntryWriter(
      gate: gate, roles: roles, architecture: .x64,
      regionPhysicalBase: base, space: .kernel)
    else {
      return XCTFail("the kernel writer refused exact table geometry")
    }
    let table = tableStorage()
    defer { table.deallocate() }

    XCTAssertTrue(
      writer.storeEntry(
        physical: base, index: 256, depth: 3, entry: 0x0000_0000_0000_5103,
        slot: table.advanced(by: 256)))
    guard let write = gate.writes.first, gate.writes.count == 1 else {
      return XCTFail("the gate did not receive exactly one kernel write")
    }
    XCTAssertEqual(write.space, .kernel)
    XCTAssertEqual(write.depth, 3)
  }

  func testAStoreRefusesBadGeometryAndPropagatesTheGateRefusal() {
    let gate = RecordingGate()
    let roles = RecordingRoles()
    guard var writer = makeWriter(gate: gate, roles: roles) else {
      return XCTFail("the writer refused exact table geometry")
    }
    let table = tableStorage()
    defer { table.deallocate() }

    XCTAssertFalse(
      writer.storeEntry(physical: base - tableBytes, index: 0, depth: 0, entry: 0, slot: table))
    XCTAssertFalse(
      writer.storeEntry(physical: base + 8, index: 0, depth: 0, entry: 0, slot: table))
    XCTAssertFalse(
      writer.storeEntry(physical: base, index: 512, depth: 0, entry: 0, slot: table))
    XCTAssertEqual(gate.writes.count, 0)

    gate.writeOutcome = .invalid
    XCTAssertFalse(
      writer.storeEntry(physical: base, index: 3, depth: 0, entry: 0, slot: table.advanced(by: 3)))
    XCTAssertEqual(gate.writes.count, 1)
  }

  func testWriterConstructionRequiresOneProtectedPagePerTable() {
    let roles = RecordingRoles()
    let small = RecordingGate(pageWordCount: 511)
    XCTAssertNil(makeWriter(gate: small, roles: roles))

    let exact = RecordingGate(pageWordCount: 512)
    XCTAssertNil(makeWriter(gate: exact, roles: roles, base: base + 8))
    XCTAssertNotNil(makeWriter(gate: exact, roles: roles))

    let aarch64 = RecordingGate(pageWordCount: 2048)
    XCTAssertNotNil(makeWriter(gate: aarch64, roles: roles, architecture: .aarch64))
    XCTAssertNil(makeWriter(gate: exact, roles: roles, architecture: .aarch64))
  }
}


final class PhysicalPageRoleTests: XCTestCase {
  private final class SpaceStorage {
    var objects = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 3)
    var entries = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 12)
    var pages = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 8)
    var index = MemoryObjectSpaceIndex()
    var reserve = [UInt64](repeating: 0, count: 1)
    var physical = [UInt64](repeating: 0, count: 1)
    let bytes: UnsafeMutableRawBufferPointer

    init() {
      bytes = .allocate(byteCount: 8 * 4096, alignment: 4096)
      bytes.initializeMemory(as: UInt8.self, repeating: 0)
      reserve[0] = UInt64(1) << 7
      physical[0] = UInt64(1) << 6
    }

    deinit { bytes.deallocate() }

    func withSpace<R>(_ body: (borrowing MemoryObjectSpace) -> R) -> R? {
      objects.withUnsafeMutableBufferPointer { objectBuffer in
        entries.withUnsafeMutableBufferPointer { entryBuffer in
          pages.withUnsafeMutableBufferPointer { pageBuffer in
            reserve.withUnsafeBufferPointer { reserveBuffer in
              physical.withUnsafeBufferPointer { physicalBuffer in
                guard let space = MemoryObjectSpace(
                  objects: objectBuffer, entries: entryBuffer, pages: pageBuffer,
                  bytes: bytes, index: &index, pageCapacity: 4, pageSize: 4096,
                  contiguousReserve: reserveBuffer, physicalMemory: physicalBuffer)
                else { return nil }
                return body(space)
              }
            }
          }
        }
      }
    }
  }

  func testResidentFrameRolesComeFromOwningMemoryObjects() {
    let storage = SpaceStorage()
    let outcome = storage.withSpace { space -> (Bool, Bool, Bool) in
      guard let anonymous = space.create(kind: .anonymous, pages: 1),
        let code = space.create(kind: .code, pages: 1)
      else { return (false, false, false) }
      var byte: UInt8 = 1
      let wroteAnonymous = withUnsafeBytes(of: &byte) { space.write(anonymous, offset: 0, from: $0) }
      let wroteCode = withUnsafeBytes(of: &byte) { space.write(code, offset: 0, from: $0) }
      guard wroteAnonymous, wroteCode,
        let anonymousFrame = space.translationFrame(anonymous, page: 0),
        case .frame(let anon) = anonymousFrame.location,
        let codeFrame = space.translationFrame(code, page: 0),
        case .frame(let codePage) = codeFrame.location
      else { return (false, false, false) }
      var anonKinds: [MemoryObjectKind] = []
      var codeKinds: [MemoryObjectKind] = []
      let anonValid = space.forEachResidentFrameOwner(anon) { kind, _ in anonKinds.append(kind) }
      let codeValid = space.forEachResidentFrameOwner(codePage) { kind, _ in codeKinds.append(kind) }
      return (
        anonValid && anonKinds == [.anonymous],
        codeValid && codeKinds == [.code],
        !space.forEachResidentFrameOwner(7) { _, _ in })
    }
    XCTAssertEqual(outcome?.0, true)
    XCTAssertEqual(outcome?.1, true)
    XCTAssertEqual(outcome?.2, true)
  }

  func testOracleClassifiesTablesAndUniformlyOwnedLeavesAndFailsClosed() {
    let storage = SpaceStorage()
    let outcome = storage.withSpace { space -> (Bool, Bool, Bool, Bool) in
      guard let object = space.create(kind: .anonymous, pages: 2) else {
        return (false, false, false, false)
      }
      let bytes = [UInt8](repeating: 2, count: 8192)
      let wrote = bytes.withUnsafeBytes { space.write(object, offset: 0, from: $0) }
      guard wrote, let translation = space.translationFrame(object, page: 0),
        case .frame(let first) = translation.location,
        let secondTranslation = space.translationFrame(object, page: 1),
        case .frame(let second) = secondTranslation.location,
        second == first + 1
      else { return (false, false, false, false) }
      return withUnsafePointer(to: space) { pointer in
        guard let roles = MemoryObjectPageRoles(
          objects: pointer, frameBase: 0x1000_0000,
          tableRegionBase: 0x2000_0000, tableRegionBytes: 0x4000)
        else { return (false, false, false, false) }
        let frame = 0x1000_0000 + UInt64(first) * 4096
        return (
          roles.pageRole(physicalAddress: 0x2000_0000, byteCount: 4096) == .pageTable,
          roles.pageRole(physicalAddress: frame, byteCount: 4096) == .anonymous,
          roles.pageRole(physicalAddress: frame, byteCount: 8192) == .anonymous,
          roles.pageRole(physicalAddress: 0x1000_0000, byteCount: 4096) == nil
        )
      }
    }
    XCTAssertEqual(outcome?.0, true)
    XCTAssertEqual(outcome?.1, true)
    XCTAssertEqual(outcome?.2, true)
    XCTAssertEqual(outcome?.3, true)
  }

  func testMemoryErrorUseAdmitsOnlyExactlyUserOwnedBacking() {
    let storage = SpaceStorage()
    let outcome = storage.withSpace { space -> Bool in
      guard let anonymous = space.create(kind: .anonymous, pages: 1),
        let code = space.create(kind: .code, pages: 1)
      else { return false }
      var byte: UInt8 = 3
      guard withUnsafeBytes(of: &byte, { space.write(anonymous, offset: 0, from: $0) }),
        withUnsafeBytes(of: &byte, { space.write(code, offset: 0, from: $0) }),
        let anonymousTranslation = space.translationFrame(anonymous, page: 0),
        case .frame(let anonymousFrame) = anonymousTranslation.location,
        let codeTranslation = space.translationFrame(code, page: 0),
        case .frame(let codeFrame) = codeTranslation.location
      else { return false }
      return withUnsafePointer(to: space) { pointer in
        guard let roles = MemoryObjectPageRoles(
          objects: pointer, frameBase: 0x1000_0000,
          tableRegionBase: 0x2000_0000, tableRegionBytes: 0x1000)
        else { return false }
        let anonymousAddress = 0x1000_0000 + UInt64(anonymousFrame) * 4096
        let codeAddress = 0x1000_0000 + UInt64(codeFrame) * 4096
        return roles.memoryErrorUse(physicalAddress: anonymousAddress) == .userMappingsOnly
          && roles.memoryErrorUse(physicalAddress: codeAddress) == .userMappingsOnly
          && roles.memoryErrorUse(physicalAddress: 0x2000_0000) == .kernelOrUnknown
          && roles.memoryErrorUse(physicalAddress: 0x1800_0000) == .kernelOrUnknown
      }
    }
    XCTAssertEqual(outcome, true)
  }

  func testSharedCodeFrameKeepsCodeRoleThroughCopyOnWriteClone() {
    let storage = SpaceStorage()
    let outcome = storage.withSpace { space -> Bool in
      guard let code = space.create(kind: .code, pages: 1) else { return false }
      var byte: UInt8 = 7
      guard withUnsafeBytes(of: &byte, { space.write(code, offset: 0, from: $0) }),
        space.clone(code) != nil,
        let translation = space.translationFrame(code, page: 0),
        case .frame(let frame) = translation.location
      else { return false }
      var owners: [MemoryObjectKind] = []
      guard space.forEachResidentFrameOwner(frame, { kind, _ in owners.append(kind) }),
        owners.count == 2, owners.contains(.code), owners.contains(.clone)
      else { return false }
      return withUnsafePointer(to: space) { pointer in
        guard let roles = MemoryObjectPageRoles(
          objects: pointer, frameBase: 0x1000_0000,
          tableRegionBase: 0x2000_0000, tableRegionBytes: 0x1000)
        else { return false }
        return roles.pageRole(
          physicalAddress: 0x1000_0000 + UInt64(frame) * 4096, byteCount: 4096)
          == .signedImageCode
      }
    }
    XCTAssertEqual(outcome, true)
  }

  func testFilePagerLeaseRoleFollowsLiveReverseOwnershipAndEviction() {
    let storage = SpaceStorage()
    let outcome = storage.withSpace { space -> Bool in
      guard let file = space.create(kind: .file, pages: 1, fileObject: 7, fileSize: 4096),
        let clone = space.clone(file)
      else { return false }
      let leasePhysical: UInt64 = 0x3000_0000
      var nextToken: UInt64 = 1
      var unpins = 0
      let pin: FilePagePin = { object, offset, validBytes, pageSize, _ in
        guard object == 7, offset == 0, validBytes == 4096, pageSize == 4096
        else { return FilePageLease(token: 0, physical: 0) }
        let token = nextToken
        nextToken += 1
        return FilePageLease(token: token, physical: leasePhysical)
      }
      let unpin: FilePageUnpin = { _, _ in unpins += 1 }
      let upgrade: FilePageUpgrade = { _ in FilePageLease(token: 0, physical: 0) }
      var compressedBytes = [UInt8](repeating: 0, count: 4096)
      var compressedSlots = [CompressedSlot](repeating: .init(), count: 2)
      var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 2)
      let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
      let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
      let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
      let secondScratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
      defer {
        keyMemory.deallocate()
        nonceMemory.deallocate()
        scratchMemory.deallocate()
        secondScratchMemory.deallocate()
      }
      keyMemory.initialize(repeating: 1, count: 32)
      nonceMemory.initialize(repeating: 0, count: 24)
      scratchMemory.initialize(repeating: 0, count: 4096)
      secondScratchMemory.initialize(repeating: 0, count: 4096)
      let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
      let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
      let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
      let secondScratch = UnsafeMutableBufferPointer(start: secondScratchMemory, count: 4096)
      guard let swapKey = BootSwapKey(key: keyBuffer) else { return false }
      return compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
        compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
          swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
            guard var pool = CompressedSegment(identity: 77, storage: poolStorage, slots: slotBuffer)
            else { return false }
            var ledger = SwapLedger(slots: swapSlotBuffer)
            let swapImage = [UInt8](repeating: 0, count: 4096)
            let committed = swapImage.withUnsafeBufferPointer { image in
              space.commit(
                file, pageRange: 0..<1, frameScratch: scratch,
                compressedPool: &pool, ledger: &ledger, key: swapKey,
                swapInput: { _ in UnsafeRawBufferPointer(image) },
                compressedScratch: secondScratch, nonceScratch: nonceScratch,
                pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
                && space.commit(
                  clone, pageRange: 0..<1, frameScratch: scratch,
                  compressedPool: &pool, ledger: &ledger, key: swapKey,
                  swapInput: { _ in UnsafeRawBufferPointer(image) },
                  compressedScratch: secondScratch, nonceScratch: nonceScratch,
                  pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
            }
            guard committed, space.fileLeaseOwnerCount() == 2 else { return false }
            var owners: [MemoryObjectKind] = []
            guard space.forEachFileLeaseOwner(leasePhysical, { kind, _ in owners.append(kind) }),
              owners.count == 2, owners.contains(.file), owners.contains(.clone),
              space.lastFileLeaseOwnerVisitCount() == 2
            else { return false }
            guard let beforeEviction = withUnsafePointer(to: space, { pointer in
              guard let roles = MemoryObjectPageRoles(
                objects: pointer, frameBase: 0x1000_0000,
                tableRegionBase: 0x2000_0000, tableRegionBytes: 0x1000)
              else { return nil as PageRole? }
              return roles.pageRole(physicalAddress: leasePhysical, byteCount: 4096)
            }) else { return false }
            guard beforeEviction == .anonymous,
              space.evictCleanFilePage(unpinFilePage: unpin, revokeTranslations: { _, _ in true }),
              space.evictCleanFilePage(unpinFilePage: unpin, revokeTranslations: { _, _ in true }),
              unpins == 2, space.fileLeaseOwnerCount() == 0,
              !space.forEachFileLeaseOwner(leasePhysical, { _, _ in })
            else { return false }
            return withUnsafePointer(to: space) { pointer in
              guard let roles = MemoryObjectPageRoles(
                objects: pointer, frameBase: 0x1000_0000,
                tableRegionBase: 0x2000_0000, tableRegionBytes: 0x1000)
              else { return false }
              return roles.pageRole(physicalAddress: leasePhysical, byteCount: 4096) == nil
                && roles.pageRole(physicalAddress: leasePhysical + 4096, byteCount: 4096) == nil
            }
          }
        }
      }
    }
    XCTAssertEqual(outcome, true)
  }

  func testOracleRejectsOverlappingGeometryAndUnknownExtents() {
    let storage = SpaceStorage()
    let outcome = storage.withSpace { space -> Bool in
      withUnsafePointer(to: space) { pointer in
        guard MemoryObjectPageRoles(
          objects: pointer, frameBase: 0x1000_0000,
          tableRegionBase: 0x1000_1000, tableRegionBytes: 0x1000) == nil,
          let roles = MemoryObjectPageRoles(
            objects: pointer, frameBase: 0x1000_0000,
            tableRegionBase: 0x2000_0000, tableRegionBytes: 0x1000)
        else { return false }
        return roles.pageRole(physicalAddress: 0x1000_0001, byteCount: 4096) == nil
          && roles.pageRole(physicalAddress: 0x1800_0000, byteCount: 4096) == nil
      }
    }
    XCTAssertEqual(outcome, true)
  }
}
