import Foundation
import TarwinABI
import TarwinMM
import TarwinMemoryKernel
import TarwinObject
import TarwinSyscall
import XCTest

/// `KernelMemorySpace.mapFile` is the composition's file-backed mapping
/// operation: the storage owner supplies one stable backing acquisition and
/// memory management owns its object, pager, rollback and release lifetime
/// without a File handle or user Memory call. These tests hold that lifetime
/// exact over the real pager-backed memory composition.
final class DirectFileMapTests: XCTestCase {
  private let base: UInt64 = 0x800_00b0_0000
  private let read = MemoryCallConstants.protectionRead
  private let readWrite = MemoryCallConstants.protectionRead | MemoryCallConstants.protectionWrite

  /// Map file backing through the composition-direct path. A nil answer is
  /// any refusal; ownership of the backing has still been consumed once the
  /// operation executed.
  private func mapFile(
    _ host: Host, _ client: Client, backing: MemoryFileBacking,
    offset: UInt64 = 0, size: UInt64, protection: UInt64,
    rights: UInt64, privateMapping: Bool = false, queryKoid: UInt64 = 0,
    guardBelow: UInt64 = 0, guardAbove: UInt64 = 0, hugePages: Bool = false,
    hint: UInt64 = 0, at address: UInt64? = nil
  ) -> UInt64? {
    guard let map = client.process.pointee.initialMap else { return nil }
    let placed: UInt64?? = KernelMemorySpace<HostLock>.mapFile(
      UnsafePointer(host.memory), backing: backing, offset: offset, size: size,
      protection: protection, rights: rights, privateMapping: privateMapping,
      queryKoid: queryKoid, guardBelow: guardBelow, guardAbove: guardAbove,
      hugePages: hugePages, hint: hint, at: address, in: map, machine: host.machine())
    return placed ?? nil
  }

  /// Reserve one fixed extent so placement is exact rather than random.
  private func reserve(_ host: Host, _ client: Client, base: UInt64, size: UInt64) -> Bool {
    guard let map = client.process.pointee.initialMap else { return false }
    return host.memory.pointee.reserveRange(base: base, size: size, in: map) == true
  }

  private func unmap(_ host: Host, _ client: Client, base: UInt64, size: UInt64) -> Bool {
    guard let map = client.process.pointee.initialMap else { return false }
    return KernelMemorySpace<HostLock>.unmapRange(
      UnsafePointer(host.memory), base: base, size: size,
      in: map, machine: host.machine()) == true
  }

  private func mapping(
    _ host: Host, _ client: Client, _ address: UInt64
  ) -> KernelMemoryMappingQuery? {
    guard let map = client.process.pointee.initialMap,
      case .mapping(let mapping)? = host.memory.pointee.queryRange(at: address, in: map) ?? nil
    else { return nil }
    return mapping
  }

  private func objectKind(_ host: Host, _ object: MemoryObjectHandle) -> MemoryObjectKind? {
    let kind: MemoryObjectKind?? = host.memory.pointee.serialized {
      host.composition.pointee.objects.info(object)?.kind
    }
    return kind ?? nil
  }

  private func translatedByte(
    _ host: Host, _ client: Client, _ address: UInt64, offset: Int
  ) -> UInt8? {
    guard let leaf = host.translation(client.process, address) else { return nil }
    let physical = leaf.physical + UInt64(offset)
    let pointer: UnsafeMutableRawPointer?
    if physical >= Host.frameBase,
      physical < Host.frameBase + UInt64(host.frameBytes.count)
    {
      pointer = host.frameBytes.baseAddress?.advanced(by: Int(physical - Host.frameBase))
    } else {
      // The test pager's lease physical value is the host address of its own
      // cache-page allocation, not a frame inside the fixture's RAM bytes.
      pointer = UnsafeMutableRawPointer(bitPattern: UInt(physical))
    }
    return pointer?.load(as: UInt8.self)
  }

  /// A shared file mapping creates the size-rounded file object, publishes
  /// pager bytes on fault, reports the backing's query identity and object
  /// offset, and releases the backing exactly when the final byte unmaps.
  func testSharedFileMappingPagerFaultQueryAndReleaseLifetime() {
    var bytes = [UInt8](repeating: 0, count: 8192)
    bytes[4096] = 0x61
    bytes[4097] = 0x62
    bytes[8191] = 0x63
    let pager = TestFilePager(object: 77, bytes: bytes)
    let host = Host(filePager: pager)
    let client = Client(host)
    guard let backing = pager.backing(object: 77) else { return XCTFail("file backing") }
    XCTAssertTrue(reserve(host, client, base: base, size: Host.pageSize))

    XCTAssertEqual(
      mapFile(
        host, client, backing: backing, offset: Host.pageSize, size: Host.pageSize,
        protection: read, rights: TarwinRights.read, queryKoid: 1234, at: base),
      base)
    XCTAssertEqual(host.releasedFileBackings, [])
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    XCTAssertEqual(translatedByte(host, client, base, offset: 0), 0x61)
    XCTAssertEqual(translatedByte(host, client, base, offset: 1), 0x62)
    XCTAssertEqual(translatedByte(host, client, base, offset: 4095), 0x63)

    guard let query = mapping(host, client, base + 17) else {
      return XCTFail("file mapping was not queryable")
    }
    XCTAssertEqual(query.base, base)
    XCTAssertEqual(query.size, Host.pageSize)
    XCTAssertEqual(query.objectOffset, Host.pageSize)
    XCTAssertEqual(query.objectKoid, 1234)
    XCTAssertEqual(objectKind(host, query.object), .file)
    XCTAssertTrue(query.readRight)
    XCTAssertFalse(query.writeRight)

    XCTAssertTrue(unmap(host, client, base: base, size: Host.pageSize))
    XCTAssertEqual(host.releasedFileBackings, [backing])
    XCTAssertNil(mapping(host, client, base))
    XCTAssertNil(objectKind(host, query.object))
  }

  /// File-backed guard intervals are the same occupied-address ownership as
  /// an object mapping's: the fixed reservation must cover them, the file
  /// page faults in, and both edges remain exceptions while the query bits
  /// report exactly the installed options.
  func testFileMappingGuardIntervalsAreOwnedAndQueryable() {
    let bytes = [UInt8](repeating: 0x36, count: 4096)
    let pager = TestFilePager(object: 87, bytes: bytes)
    let host = Host(filePager: pager)
    let client = Client(host)
    guard let backing = pager.backing(object: 87) else { return XCTFail("file backing") }
    let guardBytes = Host.pageSize
    XCTAssertTrue(reserve(host, client, base: base - guardBytes, size: 3 * Host.pageSize))

    XCTAssertEqual(
      mapFile(
        host, client, backing: backing, size: Host.pageSize,
        protection: read, rights: TarwinRights.read,
        guardBelow: guardBytes, guardAbove: guardBytes, at: base),
      base)
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    guard case .exception = host.fault(client.process, base - guardBytes, .read) else {
      return XCTFail("the lower file guard faulted in")
    }
    guard case .exception = host.fault(client.process, base + Host.pageSize, .read) else {
      return XCTFail("the upper file guard faulted in")
    }
    guard let query = mapping(host, client, base) else {
      return XCTFail("guarded file mapping was not queryable")
    }
    XCTAssertNotEqual(query.options & UInt32(MemoryCallConstants.mapGuardBelow), 0)
    XCTAssertNotEqual(query.options & UInt32(MemoryCallConstants.mapGuardAbove), 0)
    XCTAssertTrue(unmap(host, client, base: base, size: Host.pageSize))
    XCTAssertEqual(host.releasedFileBackings, [backing])
  }

  /// The composition file map keeps the same advisory large-page preference
  /// Memory.map would have carried: query reports the bit while pager
  /// restoration, backing ownership and the ordinary protection contract are
  /// unchanged.
  func testFileMappingHugePagesPreferenceIsRecordedForQuery() {
    let bytes = [UInt8](repeating: 0x49, count: 4096)
    let pager = TestFilePager(object: 90, bytes: bytes)
    let host = Host(filePager: pager)
    let client = Client(host)
    guard let backing = pager.backing(object: 90) else { return XCTFail("file backing") }
    XCTAssertTrue(reserve(host, client, base: base, size: Host.pageSize))

    XCTAssertEqual(
      mapFile(
        host, client, backing: backing, size: Host.pageSize,
        protection: read, rights: TarwinRights.read, hugePages: true, at: base),
      base)
    guard let query = mapping(host, client, base + 9) else {
      return XCTFail("huge-page file mapping was not queryable")
    }
    XCTAssertNotEqual(query.options & UInt32(MemoryCallConstants.mapHugePages), 0)
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    XCTAssertEqual(host.releasedFileBackings, [])

    XCTAssertTrue(unmap(host, client, base: base, size: Host.pageSize))
    XCTAssertEqual(host.releasedFileBackings, [backing])
  }

  /// A short final file page still faults as one page. The pager receives
  /// the exact valid-byte count and zero-fills the tail; memory management
  /// publishes no invented file bytes beyond EOF.
  func testSharedShortFilePageZeroFillsPastEOF() {
    var bytes = [UInt8](repeating: 0, count: 17)
    for index in bytes.indices { bytes[index] = UInt8(0x40 + index) }
    let pager = TestFilePager(object: 78, bytes: bytes)
    let host = Host(filePager: pager)
    let client = Client(host)
    guard let backing = pager.backing(object: 78) else { return XCTFail("file backing") }
    XCTAssertTrue(reserve(host, client, base: base, size: Host.pageSize))

    XCTAssertEqual(
      mapFile(
        host, client, backing: backing, size: Host.pageSize,
        protection: read, rights: TarwinRights.read, at: base),
      base)
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    XCTAssertEqual(translatedByte(host, client, base, offset: 0), 0x40)
    XCTAssertEqual(translatedByte(host, client, base, offset: 16), 0x50)
    XCTAssertEqual(translatedByte(host, client, base, offset: 17), 0)
    XCTAssertEqual(translatedByte(host, client, base, offset: 4095), 0)
    XCTAssertTrue(unmap(host, client, base: base, size: Host.pageSize))
    XCTAssertEqual(host.releasedFileBackings, [backing])
  }

  /// A private writable mapping needs no write authority because writes are
  /// copies. It is a clone of the whole file object, partial unmaps erode the
  /// internal byte count without releasing the backing, and only the final
  /// unmapped byte ends the acquisition.
  func testPrivateFileMappingNeedsNoWriteRightAndReleasesAtFinalByte() {
    var bytes = [UInt8](repeating: 0, count: 8192)
    bytes[0] = 0x71
    bytes[4096] = 0x72
    let pager = TestFilePager(object: 79, bytes: bytes)
    let host = Host(filePager: pager)
    let client = Client(host)
    guard let backing = pager.backing(object: 79) else { return XCTFail("file backing") }
    XCTAssertTrue(reserve(host, client, base: base, size: 2 * Host.pageSize))

    XCTAssertEqual(
      mapFile(
        host, client, backing: backing, size: 2 * Host.pageSize,
        protection: readWrite, rights: TarwinRights.read,
        privateMapping: true, at: base),
      base)
    guard let query = mapping(host, client, base) else {
      return XCTFail("private file mapping was not queryable")
    }
    XCTAssertEqual(objectKind(host, query.object), .clone)
    XCTAssertTrue(query.writeRight)
    XCTAssertNotEqual(query.options & UInt32(MemoryCallConstants.mapPrivate), 0)
    XCTAssertNotEqual(query.options & UInt32(MemoryCallConstants.mapFixed), 0)

    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    XCTAssertEqual(translatedByte(host, client, base, offset: 0), 0x71)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    XCTAssertEqual(host.translation(client.process, base)?.writable, true)

    XCTAssertTrue(unmap(host, client, base: base, size: Host.pageSize))
    XCTAssertEqual(host.releasedFileBackings, [])
    XCTAssertNotNil(mapping(host, client, base + Host.pageSize))
    XCTAssertTrue(unmap(host, client, base: base + Host.pageSize, size: Host.pageSize))
    XCTAssertEqual(host.releasedFileBackings, [backing])
  }

  /// A private clone always spans the whole file object, so a window at a
  /// nonzero object offset faults the pager hole whose object-relative
  /// address the mapping actually publishes rather than applying the window
  /// offset a second time.
  func testPrivateFileMappingAtOffsetFaultsTheObjectRelativePage() {
    var bytes = [UInt8](repeating: 0, count: 8192)
    bytes[4096] = 0x73
    bytes[4097] = 0x74
    let pager = TestFilePager(object: 86, bytes: bytes)
    let host = Host(filePager: pager)
    let client = Client(host)
    guard let backing = pager.backing(object: 86) else { return XCTFail("file backing") }
    XCTAssertTrue(reserve(host, client, base: base, size: Host.pageSize))

    XCTAssertEqual(
      mapFile(
        host, client, backing: backing, offset: Host.pageSize, size: Host.pageSize,
        protection: readWrite, rights: TarwinRights.read,
        privateMapping: true, at: base),
      base)
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    XCTAssertEqual(translatedByte(host, client, base, offset: 0), 0x73)
    XCTAssertEqual(translatedByte(host, client, base, offset: 1), 0x74)
    XCTAssertTrue(unmap(host, client, base: base, size: Host.pageSize))
    XCTAssertEqual(host.releasedFileBackings, [backing])
  }

  /// Every refusal consumes exactly the acquisition the operation was given:
  /// authority failures, file-extent failures, an empty file, a fixed map
  /// with no composition reservation, unavailable placement entropy and a
  /// collision all release immediately rather than leaving ownerless pager
  /// state. A later valid attempt acquires and releases independently.
  func testFileMapRefusalsConsumeBackingWithoutMapping() {
    let bytes = [UInt8](repeating: 0x2a, count: 8192)
    let pager = TestFilePager(object: 80, bytes: bytes)
    let host = Host(filePager: pager)
    let client = Client(host)
    guard let backing = pager.backing(object: 80),
      let empty = MemoryFileBacking(object: 81, size: 0)
    else { return XCTFail("file backing") }

    XCTAssertEqual(
      mapFile(
        host, client, backing: backing, size: Host.pageSize,
        protection: readWrite, rights: TarwinRights.read, at: base),
      nil)
    XCTAssertEqual(
      mapFile(
        host, client, backing: backing, offset: 2 * Host.pageSize, size: Host.pageSize,
        protection: read, rights: TarwinRights.read, at: base),
      nil)
    XCTAssertEqual(
      mapFile(
        host, client, backing: empty, size: Host.pageSize,
        protection: read, rights: TarwinRights.read, at: base),
      nil)
    XCTAssertEqual(
      mapFile(
        host, client, backing: backing, size: Host.pageSize,
        protection: read, rights: TarwinRights.read, at: base),
      nil)

    host.entropySeeded = false
    XCTAssertEqual(
      mapFile(
        host, client, backing: backing, size: Host.pageSize,
        protection: read, rights: TarwinRights.read),
      nil)
    host.entropySeeded = true
    XCTAssertEqual(host.releasedFileBackings.count, 5)
    XCTAssertEqual(host.releasedFileBackings[0], backing)
    XCTAssertEqual(host.releasedFileBackings[2], empty)

    XCTAssertTrue(reserve(host, client, base: base, size: Host.pageSize))
    XCTAssertEqual(
      mapFile(
        host, client, backing: backing, size: Host.pageSize,
        protection: read, rights: TarwinRights.read, at: base),
      base)
    XCTAssertEqual(
      mapFile(
        host, client, backing: backing, size: Host.pageSize,
        protection: read, rights: TarwinRights.read, at: base),
      nil)
    XCTAssertEqual(host.releasedFileBackings.count, 6)
    XCTAssertTrue(unmap(host, client, base: base, size: Host.pageSize))
    XCTAssertEqual(host.releasedFileBackings.count, 7)
  }

  /// Private file rollback can need both the parent and clone records. When
  /// only one internal slot remains the operation refuses before creating a
  /// file object at all, and the backing acquisition is released rather than
  /// being attached to an object whose rollback could not be represented.
  func testPrivateFileMapRequiresRollbackCapacityForBothObjects() {
    let bytes = [UInt8](repeating: 0x39, count: 4096)
    let pager = TestFilePager(object: 84, bytes: bytes)
    let host = Host(filePager: pager)
    let client = Client(host)
    guard let backing = pager.backing(object: 84) else { return XCTFail("file backing") }

    let filled: Bool? = host.memory.pointee.serialized {
      for index in 0..<7 {
        guard let object = host.composition.pointee.objects.create(kind: .anonymous, pages: 1),
          host.composition.pointee.addInternalObject(
            object, backing: nil,
            queryKoid: UInt64(index + 1), mappedBytes: Host.pageSize)
        else { return false }
      }
      return true
    }
    XCTAssertEqual(filled, true)
    XCTAssertEqual(
      mapFile(
        host, client, backing: backing, size: Host.pageSize,
        protection: readWrite, rights: TarwinRights.read,
        privateMapping: true, at: base),
      nil)
    XCTAssertEqual(host.releasedFileBackings, [backing])
  }

  /// With no fixed address the composition path uses the same
  /// entropy-backed ordinary-region placement as Memory.map, and the result
  /// is rollbackable through the same unmap operation as any other mapping.
  func testDynamicFileMapUsesOrdinaryRegionPlacement() {
    let bytes = [UInt8](repeating: 0x33, count: 4096)
    let pager = TestFilePager(object: 82, bytes: bytes)
    let host = Host(filePager: pager)
    let client = Client(host)
    guard let backing = pager.backing(object: 82) else { return XCTFail("file backing") }

    guard let placed = mapFile(
      host, client, backing: backing, size: Host.pageSize,
      protection: read, rights: TarwinRights.read)
    else { return XCTFail("dynamic file mapping refused") }
    XCTAssertGreaterThanOrEqual(placed, ordinaryMappingRegionBase)
    XCTAssertLessThanOrEqual(placed + Host.pageSize, ordinaryMappingRegionEnd)
    XCTAssertEqual(placed % Host.pageSize, 0)
    XCTAssertEqual(host.fault(client.process, placed, .read), .resume)
    XCTAssertTrue(unmap(host, client, base: placed, size: Host.pageSize))
    XCTAssertEqual(host.releasedFileBackings, [backing])
  }

  /// A nonzero dynamic hint is the lowest byte the mapping accepts, not an
  /// exact address: placement rounds it upward to a page and uses the first
  /// ordinary-region gap at or after that floor without consuming entropy.
  func testDynamicFileMapHintRoundsToFirstPageAtOrAfterFloor() {
    let bytes = [UInt8](repeating: 0x55, count: 4096)
    let pager = TestFilePager(object: 85, bytes: bytes)
    let host = Host(filePager: pager)
    let client = Client(host)
    guard let backing = pager.backing(object: 85) else { return XCTFail("file backing") }
    let hint = ordinaryMappingRegionBase + 8 * Host.pageSize + 17
    let floorPage = ordinaryMappingRegionBase + 9 * Host.pageSize

    guard let placed = mapFile(
      host, client, backing: backing, size: Host.pageSize,
      protection: read, rights: TarwinRights.read, hint: hint)
    else { return XCTFail("hinted dynamic file mapping refused") }
    XCTAssertEqual(placed, floorPage)
    XCTAssertTrue(unmap(host, client, base: placed, size: Host.pageSize))
    XCTAssertEqual(host.releasedFileBackings, [backing])
  }

  /// A dead address-space name is a refusal, but because the operation has
  /// already been entered it still consumes the backing acquisition rather
  /// than making the caller guess whether ownership transferred.
  func testDeadAddressSpaceRefusesAndConsumesBacking() {
    let bytes = [UInt8](repeating: 0x44, count: 4096)
    let pager = TestFilePager(object: 83, bytes: bytes)
    let host = Host(filePager: pager)
    let client = Client(host)
    guard let backing = pager.backing(object: 83) else { return XCTFail("file backing") }
    client.exit()
    host.tick()

    XCTAssertEqual(
      mapFile(
        host, client, backing: backing, size: Host.pageSize,
        protection: read, rights: TarwinRights.read, at: base),
      nil)
    XCTAssertEqual(host.releasedFileBackings, [backing])
  }
}
