import TarwinABI
import TarwinObject
import TarwinSyscall
@testable import TarwinMM
import XCTest

/// Harness context: real object headers and a real handle table, user
/// memory emulated by a flat byte dictionary, exactly the EndpointCalls
/// test pattern. The provider under test decodes arguments, gates rights
/// and entitlements, and drives the composition state as the kernel will.
private final class MockMemoryContext: MemoryCallContext {
  var memory: MemoryComposition { compositionPtr!.pointee }
  var compositionPtr: UnsafeMutablePointer<MemoryComposition>?
  var spacePtr: UnsafeMutablePointer<UserAddressSpace>?
  var entitlements: UInt64 = 0xff
  let flatMemoryBox = FlatMemoryBox()
  var headers: [UnsafeMutablePointer<ObjectHeader>] = []
  var ids = KoidSource()
  var cellStorage: UnsafeMutableBufferPointer<HandleCell>?
  var tablePtr: UnsafeMutablePointer<HandleTable>?
  var objects: [UInt64: UnsafePointer<ObjectHeader>] = [:]
  var koidByHandle: [UInt64: UInt64] = [:]

  func setup() {
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 16)
    cellStorage = cells
    guard let table = HandleTable(storage: cells, salt: 11) else { return }
    let p = UnsafeMutablePointer<HandleTable>.allocate(capacity: 1)
    p.initialize(to: consume table)
    tablePtr = p
  }

  func pinCaller(_ visit: (HandleReadView) -> PinResult) -> PinResult {
    guard let table = tablePtr else { fatalError("no table") }
    return visit(table.pointee.reader)
  }

  func installHandle(_ header: UnsafePointer<ObjectHeader>, rights: UInt64) -> UInt64? {
    guard let table = tablePtr,
      case .installed(let name) = table.pointee.install(header, rights: rights)
    else { return nil }
    return name
  }

  func callerEntitlements() -> UInt64 { entitlements }

  func copyIn(address: UInt64, bytes: Int) -> [UInt8]? {
    var out: [UInt8] = []
    for i in 0..<UInt64(bytes) {
      guard let b = flatMemoryBox.bytes[address + i] else { return nil }
      out.append(b)
    }
    return out
  }

  func copyOut(address: UInt64, bytes: [UInt8]) -> Bool {
    for (i, b) in bytes.enumerated() { flatMemoryBox.bytes[address + UInt64(i)] = b }
    return true
  }

  func mintMemory(rights: UInt64) -> (koid: UInt64, handle: UInt64)? {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(
        source: ids, ownerJob: 0, kind: TarwinKind.memory,
        maximumRights: TarwinRights.defaultCreated | TarwinRights.map)!)
    headers.append(header)
    objects[header.pointee.koid] = UnsafePointer(header)
    guard let name = installHandle(UnsafePointer(header), rights: rights) else { return nil }
    koidByHandle[name] = header.pointee.koid
    return (header.pointee.koid, name)
  }

  func retire(_ object: UnsafePointer<ObjectHeader>) {}

  func withCallerSpace<R>(_ body: (borrowing UserAddressSpace) -> R) -> R {
    body(spacePtr!.pointee)
  }
}

final class FlatMemoryBox {
  var bytes: [UInt64: UInt8] = [:]
}

/// Fixed harness storage: every caller-owned buffer heap-allocated for the
/// test lifetime.
private struct HarnessStorage {
  let objects = UnsafeMutableBufferPointer<MemoryObjectRecord>.allocate(capacity: 8)
  let entries = UnsafeMutableBufferPointer<MemoryObjectPage>.allocate(capacity: 64)
  let pages = UnsafeMutableBufferPointer<MemoryPageSlot>.allocate(capacity: 8)
  let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 4096)
  let mappings = UnsafeMutableBufferPointer<MappingRecord>.allocate(capacity: 16)
  let reservations = UnsafeMutableBufferPointer<ReservationRecord>.allocate(capacity: 4)
  let bindings = UnsafeMutableBufferPointer<MemoryComposition.Binding>.allocate(capacity: 16)
  let reserveWords = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)

  func makeContext() -> MockMemoryContext? {
    reserveWords[0] = (UInt64(1) << 6) | (UInt64(1) << 7)
    let reserve = UnsafeBufferPointer(start: reserveWords.baseAddress, count: reserveWords.count)
    guard let objects = MemoryObjectSpace(
      objects: objects, entries: entries, pages: pages, bytes: bytes,
      pageCapacity: 8, pageSize: 4096, contiguousReserve: reserve),
      let space = UserAddressSpace(
        mappings: mappings, reservations: reservations, architecture: .x64, userBits: 47)
    else { return nil }
    let composition = MemoryComposition(objects: objects, bindings: bindings)
    let cp = UnsafeMutablePointer<MemoryComposition>.allocate(capacity: 1)
    cp.initialize(to: composition)
    let sp = UnsafeMutablePointer<UserAddressSpace>.allocate(capacity: 1)
    sp.initialize(to: consume space)
    let context = MockMemoryContext()
    context.compositionPtr = cp
    context.spacePtr = sp
    context.setup()
    return context
  }
}

final class MemoryCallTests: XCTestCase {
  private func invoke(
    _ provider: inout MemorySyncCalls<MockMemoryContext>, _ number: UInt64, _ args: [UInt64]
  ) -> CallResult {
    args.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
  }

  func testCreateValidatesAndMints() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let created = invoke(&provider, TarwinCall.memoryCreate, [4096, 1])
    XCTAssertEqual(created.status, 0)
    XCTAssertNotEqual(created.first, 0)
    let zero = invoke(&provider, TarwinCall.memoryCreate, [0, 0])
    XCTAssertEqual(zero.status, syscallStatus(1, 1))
    let misaligned = invoke(&provider, TarwinCall.memoryCreate, [4097, 0])
    XCTAssertEqual(misaligned.status, syscallStatus(1, 1))
    let unknownOption = invoke(&provider, TarwinCall.memoryCreate, [4096, 1 << 12])
    XCTAssertEqual(unknownOption.status, syscallStatus(1, 1))
    context.entitlements = 0
    let unentitledContiguous = invoke(&provider, TarwinCall.memoryCreate, [4096, 2])
    XCTAssertEqual(unentitledContiguous.status, syscallStatus(5, 1))
    context.entitlements = 0xff
    let contiguous = invoke(&provider, TarwinCall.memoryCreate, [8192, 2])
    XCTAssertEqual(contiguous.status, 0)
    XCTAssertNotEqual(contiguous.first, 0)
    if let koid = context.koidByHandle[contiguous.first],
      let object = context.memory.object(forKoid: koid),
      let info = context.memory.objects.info(object)
    {
      XCTAssertEqual(info.kind, .contiguous)
      XCTAssertEqual(info.physicalBase, 6 * 4096)
    } else {
      XCTFail("contiguous object binding")
    }
    let reserveExhausted = invoke(&provider, TarwinCall.memoryCreate, [4096, 2])
    XCTAssertEqual(reserveExhausted.status, syscallStatus(30, 1))
  }

  func testWriteReadRoundTripThroughHandleRights() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let created = invoke(&provider, TarwinCall.memoryCreate, [4096, 0])
    XCTAssertEqual(created.status, 0)
    let handle = created.first
    // Write four bytes at object offset 8 through user memory at 0x100.
    for (i, b) in [UInt8]([1, 2, 3, 4]).enumerated() {
      context.flatMemoryBox.bytes[0x100 + UInt64(i)] = b
    }
    let written = invoke(&provider, TarwinCall.memoryWrite, [handle, 8, 0x100, 4])
    XCTAssertEqual(written.status, 0)
    let read = invoke(&provider, TarwinCall.memoryRead, [handle, 8, 0x200, 4])
    XCTAssertEqual(read.status, 0)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x200], 1)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x203], 4)
    // Out-of-range offsets are rejected.
    let beyond = invoke(&provider, TarwinCall.memoryRead, [handle, 4096, 0x200, 4])
    XCTAssertEqual(beyond.status, syscallStatus(6, 1))
    let wrongType = invoke(&provider, TarwinCall.memoryRead, [handle + 999, 0, 0x200, 4])
    XCTAssertEqual(wrongType.status, syscallStatus(2, 1))
  }

  func testMapUnmapProtectQueryAndReserve() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let created = invoke(&provider, TarwinCall.memoryCreate, [4 * 4096, 0])
    XCTAssertEqual(created.status, 0)
    let handle = created.first
    let floor = UInt64(1) << 43
    let mapped = invoke(
      &provider, TarwinCall.memoryMap, [handle, 0, 4 * 4096, 3, 0, floor])
    XCTAssertEqual(mapped.status, 0)
    XCTAssertEqual(mapped.first, floor)
    // Query the mapping: 56-byte struct copied out.
    let queried = invoke(&provider, TarwinCall.memoryQuery, [floor, 0x300, 56])
    XCTAssertEqual(queried.status, 0)
    var base: UInt64 = 0
    for i in 0..<8 { base |= UInt64(context.flatMemoryBox.bytes[0x300 + UInt64(i)] ?? 0) << UInt64(8 * i) }
    XCTAssertEqual(base, floor)
    // Protect the middle two pages read-only.
    let narrowed = invoke(&provider, TarwinCall.memoryProtect, [floor + 4096, 2 * 4096, 1])
    XCTAssertEqual(narrowed.status, 0)
    // Unmap one page; the mapping splits.
    let unmapped = invoke(&provider, TarwinCall.memoryUnmap, [floor + 4096, 4096])
    XCTAssertEqual(unmapped.status, 0)
    let hole = invoke(&provider, TarwinCall.memoryQuery, [floor + 4096, 0x300, 56])
    XCTAssertEqual(hole.status, syscallStatus(20, 1))
    // Write+Execute is rejected outright: no JIT entitlement path exists.
    let wx = invoke(&provider, TarwinCall.memoryMap, [handle, 0, 4096, 7, 0, floor + 0x8000])
    XCTAssertEqual(wx.status, syscallStatus(5, 1))
    // Reserve then map fixed inside it.
    let reserved = invoke(&provider, TarwinCall.memoryReserve, [8192, 4096, floor + 0x10000])
    XCTAssertEqual(reserved.status, 0)
    let fixedBase = reserved.first
    let fixed = invoke(
      &provider, TarwinCall.memoryMap, [handle, 0, 4096, 1, 1, fixedBase])
    XCTAssertEqual(fixed.status, 0)
    XCTAssertEqual(fixed.first, fixedBase)
  }

  func testResizeLockUnlockAndCachePolicyGates() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let created = invoke(&provider, TarwinCall.memoryCreate, [4096, 1 | 8])
    XCTAssertEqual(created.status, 0)
    let handle = created.first
    // Resizable object grows.
    let grown = invoke(&provider, TarwinCall.memoryResize, [handle, 2 * 4096])
    XCTAssertEqual(grown.status, 0)
    // Discardable object locks with contents surviving (never discarded).
    let locked = invoke(&provider, TarwinCall.memoryLock, [handle])
    XCTAssertEqual(locked.status, 0)
    XCTAssertEqual(locked.first, 1)
    let unlocked = invoke(&provider, TarwinCall.memoryUnlock, [handle])
    XCTAssertEqual(unlocked.status, 0)
    // Cache policy change succeeds before any mapping.
    let policy = invoke(&provider, TarwinCall.memorySetCachePolicy, [handle, 1])
    XCTAssertEqual(policy.status, 0)
    // After mapping, both resize-shrink and cache-policy change are Busy.
    let floor = UInt64(1) << 43
    let mapped = invoke(&provider, TarwinCall.memoryMap, [handle, 0, 4096, 3, 0, floor])
    XCTAssertEqual(mapped.status, 0)
    let busyPolicy = invoke(&provider, TarwinCall.memorySetCachePolicy, [handle, 0])
    XCTAssertEqual(busyPolicy.status, syscallStatus(22, 1))
    let busyResize = invoke(&provider, TarwinCall.memoryResize, [handle, 4096])
    XCTAssertEqual(busyResize.status, syscallStatus(22, 1))
    // Unmapping releases the gate.
    let unmapped = invoke(&provider, TarwinCall.memoryUnmap, [floor, 4096])
    XCTAssertEqual(unmapped.status, 0)
    let freePolicy = invoke(&provider, TarwinCall.memorySetCachePolicy, [handle, 0])
    XCTAssertEqual(freePolicy.status, 0)
    // Shared-window slices use write-through aliasing; CopyOnWrite remains a snapshot.
    let shared = invoke(&provider, TarwinCall.memorySlice, [handle, 0, 4096, 0])
    XCTAssertEqual(shared.status, 0)
  }

  func testSharedSliceAliasesParentWindow() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let created = invoke(&provider, TarwinCall.memoryCreate, [4 * 4096, 0])
    XCTAssertEqual(created.status, 0)
    let parent = created.first
    let sliced = invoke(&provider, TarwinCall.memorySlice, [parent, 4096, 2 * 4096, 0])
    XCTAssertEqual(sliced.status, 0)
    let child = sliced.first
    XCTAssertNotEqual(child, parent)

    // Writes through the shared child are writes through the parent window.
    context.flatMemoryBox.bytes[0x100] = 42
    let childWrite = invoke(&provider, TarwinCall.memoryWrite, [child, 0, 0x100, 1])
    XCTAssertEqual(childWrite.status, 0)
    let parentRead = invoke(&provider, TarwinCall.memoryRead, [parent, 4096, 0x200, 1])
    XCTAssertEqual(parentRead.status, 0)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x200], 42)

    // Writes through the parent are visible in the child.
    context.flatMemoryBox.bytes[0x108] = 99
    let parentWrite = invoke(&provider, TarwinCall.memoryWrite, [parent, 2 * 4096, 0x108, 1])
    XCTAssertEqual(parentWrite.status, 0)
    let childRead = invoke(&provider, TarwinCall.memoryRead, [child, 4096, 0x208, 1])
    XCTAssertEqual(childRead.status, 0)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x208], 99)

    // Address-range commit/decommit through a mapping of the child writes
    // through to the parent window as well.
    let floor = UInt64(1) << 43
    let mapped = invoke(&provider, TarwinCall.memoryMap, [child, 0, 2 * 4096, 3, 0, floor])
    XCTAssertEqual(mapped.status, 0)
    let committed = invoke(&provider, TarwinCall.memoryCommit, [floor, 2 * 4096])
    XCTAssertEqual(committed.status, 0)
    let decommitted = invoke(&provider, TarwinCall.memoryDecommit, [floor, 4096])
    XCTAssertEqual(decommitted.status, 0)
    let parentReadZero = invoke(&provider, TarwinCall.memoryRead, [parent, 4096, 0x210, 1])
    XCTAssertEqual(parentReadZero.status, 0)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x210], 0)
  }

  func testCopyOnWriteSliceSnapshotsWindow() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let created = invoke(&provider, TarwinCall.memoryCreate, [4 * 4096, 0])
    XCTAssertEqual(created.status, 0)
    let parent = created.first
    // Write distinct bytes into parent page 1.
    context.flatMemoryBox.bytes[0x100] = 42
    let written = invoke(&provider, TarwinCall.memoryWrite, [parent, 4096, 0x100, 1])
    XCTAssertEqual(written.status, 0)
    // Slice pages 1...3 copy-on-write.
    let sliced = invoke(&provider, TarwinCall.memorySlice, [parent, 4096, 2 * 4096, 1])
    XCTAssertEqual(sliced.status, 0)
    let child = sliced.first
    XCTAssertNotEqual(child, parent)
    // The child reads the parent's content at slice time.
    let read = invoke(&provider, TarwinCall.memoryRead, [child, 0, 0x200, 1])
    XCTAssertEqual(read.status, 0)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x200], 42)
    // Writing the child does not dirty the parent.
    context.flatMemoryBox.bytes[0x108] = 99
    let childWrite = invoke(&provider, TarwinCall.memoryWrite, [child, 0, 0x108, 1])
    XCTAssertEqual(childWrite.status, 0)
    let parentRead = invoke(&provider, TarwinCall.memoryRead, [parent, 4096, 0x208, 1])
    XCTAssertEqual(parentRead.status, 0)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x208], 42)
    // Out-of-range windows are rejected.
    let beyond = invoke(&provider, TarwinCall.memorySlice, [parent, 3 * 4096, 2 * 4096, 1])
    XCTAssertEqual(beyond.status, syscallStatus(6, 1))
    let misaligned = invoke(&provider, TarwinCall.memorySlice, [parent, 1, 4096, 1])
    XCTAssertEqual(misaligned.status, syscallStatus(1, 1))
  }

  func testCommitDecommitAndNoCommitGate() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let created = invoke(&provider, TarwinCall.memoryCreate, [2 * 4096, 16])
    XCTAssertEqual(created.status, 0)
    let noCommitHandle = created.first
    let floor = UInt64(1) << 43
    let mapped = invoke(&provider, TarwinCall.memoryMap, [noCommitHandle, 0, 8192, 3, 0, floor])
    XCTAssertEqual(mapped.status, 0)
    // NoCommit forbids pre-commit; decommit remains valid.
    let rejected = invoke(&provider, TarwinCall.memoryCommit, [floor, 4096])
    XCTAssertEqual(rejected.status, syscallStatus(23, 1))
    let decommitted = invoke(&provider, TarwinCall.memoryDecommit, [floor, 4096])
    XCTAssertEqual(decommitted.status, 0)
    // An ordinary object commits fine.
    let ordinary = invoke(&provider, TarwinCall.memoryCreate, [4096, 0])
    XCTAssertEqual(ordinary.status, 0)
    let floor2 = floor + 0x10000
    let mapped2 = invoke(&provider, TarwinCall.memoryMap, [ordinary.first, 0, 4096, 3, 0, floor2])
    XCTAssertEqual(mapped2.status, 0)
    let committed = invoke(&provider, TarwinCall.memoryCommit, [floor2, 4096])
    XCTAssertEqual(committed.status, 0)
    // A hole in coverage is NotFound.
    let hole = invoke(&provider, TarwinCall.memoryCommit, [floor2 + 0x8000, 4096])
    XCTAssertEqual(hole.status, syscallStatus(20, 1))

    // A slice inherits the parent's NoCommit contract; the new handle is not
    // a way to pre-commit memory the parent reserved for first-touch use.
    let sliced = invoke(&provider, TarwinCall.memorySlice, [noCommitHandle, 0, 4096, 0])
    XCTAssertEqual(sliced.status, 0)
    let floor3 = floor + 0x20000
    let mappedSlice = invoke(&provider, TarwinCall.memoryMap, [sliced.first, 0, 4096, 3, 0, floor3])
    XCTAssertEqual(mappedSlice.status, 0)
    let sliceCommit = invoke(&provider, TarwinCall.memoryCommit, [floor3, 4096])
    XCTAssertEqual(sliceCommit.status, syscallStatus(23, 1))
  }
}
