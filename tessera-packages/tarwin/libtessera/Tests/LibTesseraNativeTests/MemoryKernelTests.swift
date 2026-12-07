import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import TarwinMM
import TarwinMMCalls
import TarwinObject
import TarwinSyscall
import Testing

// Section 31 row "Memory" against the kernel's memory manager: the object
// space, the address space, the composition and the call handlers are the
// kernel's (`TarwinMM`, `MemorySyncCalls`), reached through the entry
// dispatcher. The test supplies the handle table's owner and the process's
// memory for the copies, which is the test's own.

private let pageSize: UInt64 = 4096
/// Where this process asks for its mappings: the handlers search upward from
/// the caller's hint.
private let mappingFloor: UInt64 = 1 << 43

final class MemoryKernel: MemoryCallContext {
  private let composition: UnsafeMutablePointer<MemoryComposition>
  private let space: UnsafeMutablePointer<UserAddressSpace>
  private let table: UnsafeMutablePointer<HandleTable>
  private let koids = KoidSource()
  private var headers: [UnsafeMutablePointer<ObjectHeader>] = []
  private var names: [UInt64: UInt64] = [:]
  private var storage: [UnsafeMutableRawPointer] = []
  /// Stable pager snapshots the harness has lent to the memory composition,
  /// keyed by the koid of the File kernel object that named them. A real
  /// composition keeps mount and epoch ownership here; the test keeps exact
  /// acquisition and release counts instead.
  private var fileBackings: [UInt64: MemoryFileBacking] = [:]
  private var nextFileBackingObject: UInt64 = 1
  private(set) var acquiredFileBackings = 0
  private(set) var releasedFileBackings = 0
  /// Entries the gate has made, so a locally refused helper proves it did not trap.
  var entries = 0

  var memory: MemoryComposition {
    _read { yield composition.pointee }
    _modify { yield &composition.pointee }
  }

  /// The kernel's generator for the placement of a mapping or reservation
  /// the caller named no address for (section 13.9).
  private var generator = SystemRandomNumberGenerator()
  func drawPlacementEntropy() -> UInt64? { generator.next() }

  /// The machine page size the memory object space is modeling. Most tests
  /// use the 4 KiB x64/rv64 granule; the validation-boundary test uses 16
  /// KiB so a 4 KiB request must reach the kernel to be refused.
  let memoryPageBytes: UInt64

  init(memoryPageBytes: UInt64 = pageSize) {
    self.memoryPageBytes = memoryPageBytes
    var held: [UnsafeMutableRawPointer] = []
    func slab<T>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
      let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
      held.append(UnsafeMutableRawPointer(buffer.baseAddress!))
      return buffer
    }
    let pages = 16
    let bytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: pages * Int(memoryPageBytes), alignment: Int(memoryPageBytes))
    held.append(bytes.baseAddress!)
    let memoryIndex = UnsafeMutablePointer<MemoryObjectSpaceIndex>.allocate(capacity: 1)
    memoryIndex.initialize(to: MemoryObjectSpaceIndex())
    held.append(UnsafeMutableRawPointer(memoryIndex))
    let addressIndex = UnsafeMutablePointer<UserAddressSpaceIndex>.allocate(capacity: 1)
    addressIndex.initialize(to: UserAddressSpaceIndex())
    held.append(UnsafeMutableRawPointer(addressIndex))
    // Page frame 5 is the harness's device MMIO frame. The bitmap is real
    // object-space state: only frames marked physical can back a physical
    // Memory object.
    let physicalWord = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
    physicalWord.initialize(to: 1 << 5)
    held.append(UnsafeMutableRawPointer(physicalWord))
    let physicalMemory = UnsafeBufferPointer(start: physicalWord, count: 1)
    let objects = MemoryObjectSpace(
      objects: slab(MemoryObjectRecord.self, 8), entries: slab(MemoryObjectPage.self, 8 * pages),
      pages: slab(MemoryPageSlot.self, pages), bytes: bytes, index: memoryIndex,
      pageCapacity: pages, pageSize: Int(memoryPageBytes), physicalMemory: physicalMemory)!
    let address = UserAddressSpace(
      mappings: slab(MappingRecord.self, 16), reservations: slab(ReservationRecord.self, 4),
      index: addressIndex, architecture: .x64, userBits: 47)!
    composition = .allocate(capacity: 1)
    composition.initialize(
      to: MemoryComposition(
        objects: objects, bindings: slab(MemoryComposition.Binding.self, 16),
        internalObjects: slab(MemoryComposition.InternalObject.self, 8), backingProviders: nil))
    space = .allocate(capacity: 1)
    space.initialize(to: address)
    table = .allocate(capacity: 1)
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 16)
    held.append(UnsafeMutableRawPointer(cells.baseAddress!))
    table.initialize(to: HandleTable(storage: cells, salt: 11)!)
    storage = held
  }

  deinit {
    for header in headers { header.deallocate() }
    table.deallocate()
    space.deallocate()
    composition.deallocate()
    for pointer in storage { pointer.deallocate() }
  }

  func tessera(isa: CallISA) -> LibTessera<MemoryGate> {
    LibTessera(gate: MemoryGate(kernel: self, isa: isa))
  }

  /// The kernel object identifier behind a memory handle.
  func koid(_ handle: Handle) -> UInt64 { names[handle.raw] ?? 0 }

  /// The same object under a second handle that carries only `rights`.
  func narrowed(_ handle: Handle, to rights: Rights) -> Handle {
    guard let header = headers.first(where: { $0.pointee.koid == koid(handle) }),
      case .installed(let name) = table.pointee.install(.init(header), rights: rights.rawValue)
    else {
      Issue.record("no such memory object")
      return .invalid
    }
    names[name] = header.pointee.koid
    return Handle(raw: name)
  }

  /// A File kernel object with a stable pager snapshot behind it. This is
  /// not a file-system model: it is exactly the boundary the memory manager
  /// consumes, so the public `memoryMap` path proves how LibTessera's File
  /// handle is distinguished from a Memory handle by the production decoder.
  func makeFile(
    size: UInt64, rights: UInt64 = TarwinRights.defaultCreated | TarwinRights.map
  ) -> Handle? {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(
        source: koids, ownerJob: 0, kind: TarwinKind.file,
        maximumRights: TarwinRights.defaultCreated | TarwinRights.map)!)
    headers.append(header)
    guard case .installed(let name) = table.pointee.install(.init(header), rights: rights),
      let backing = MemoryFileBacking(object: nextFileBackingObject, size: size)
    else { return nil }
    nextFileBackingObject += 1
    names[name] = header.pointee.koid
    fileBackings[header.pointee.koid] = backing
    return Handle(raw: name)
  }

  /// A device-backed Memory object and its object-space identity. Drivers do
  /// not create MMIO through `memoryCreate`; the device service hands them an
  /// object the kernel has already bound to physical memory. The harness
  /// installs that same kernel state directly so the public cache-policy call
  /// can be exercised through the production decoder.
  func makeDeviceMemory() -> (handle: Handle, object: MemoryObjectHandle)? {
    guard let object = memory.objects.create(
      kind: .physical, pages: 1, physicalBase: 5 * memoryPageBytes, physicalUse: .mmioRange),
      let minted = mintMemory(rights: TarwinRights.defaultCreated | TarwinRights.map),
      memory.bind(koid: minted.koid, object: object, options: 0)
    else { return nil }
    return (Handle(raw: minted.handle), object)
  }

  /// The kernel's own `Object.info` record for a memory object.
  func info(_ handle: Handle) -> MemoryInfo? {
    var bytes = [UInt8](repeating: 0, count: MemoryInfo.byteCount)
    let written = bytes.withUnsafeMutableBufferPointer {
      memory.writeMemoryInfo(koid(handle), into: $0)
    }
    return written ? bytes.withUnsafeBytes { MemoryInfo(wire: $0) } : nil
  }

  /// The same record as the object owner writes it for the generic
  /// `Object.info` call of the process-facing helpers.
  func writeInfo(_ handle: Handle, into output: UnsafeMutableBufferPointer<UInt8>) -> Bool {
    guard koid(handle) != 0 else { return false }
    return memory.writeMemoryInfo(koid(handle), into: output)
  }

  func pinCaller(_ visit: (HandleReadView) -> PinResult) -> PinResult {
    visit(table.pointee.reader)
  }
  /// What the calling process is entitled to.
  var entitlements: UInt64 = 0
  func callerEntitlements() -> UInt64 { entitlements }

  func copyIn(address: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool {
    guard address >= pageSize, let from = UnsafeRawPointer(bitPattern: UInt(address)) else {
      return output.isEmpty
    }
    output.copyMemory(from: UnsafeRawBufferPointer(start: from, count: output.count))
    return true
  }
  func copyOut(address: UInt64, from input: UnsafeRawBufferPointer) -> Bool {
    guard address >= pageSize, let to = UnsafeMutableRawPointer(bitPattern: UInt(address)) else {
      return input.isEmpty
    }
    UnsafeMutableRawBufferPointer(start: to, count: input.count).copyMemory(from: input)
    return true
  }

  func mintMemory(rights: UInt64) -> (koid: UInt64, handle: UInt64)? {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(
        source: koids, ownerJob: 0, kind: TarwinKind.memory,
        maximumRights: TarwinRights.defaultCreated | TarwinRights.map)!)
    headers.append(header)
    guard case .installed(let name) = table.pointee.install(.init(header), rights: rights) else {
      return nil
    }
    names[name] = header.pointee.koid
    return (header.pointee.koid, name)
  }
  func discardMintedMemory(_ handle: UInt64) -> Bool {
    names[handle] = nil
    return table.pointee.close(handle) { _ in }
  }
  func acquireFileBacking(_ header: UnsafePointer<ObjectHeader>) -> MemoryFileBacking? {
    guard let backing = fileBackings[header.pointee.koid] else { return nil }
    acquiredFileBackings += 1
    return backing
  }
  func releaseFileBacking(_ backing: MemoryFileBacking) {
    releasedFileBackings += 1
  }
  func cloneMemoryObject(_ object: MemoryObjectHandle) -> MemoryObjectHandle? {
    memory.cloneObject(object)
  }
  func destroyMemoryObject(_ object: MemoryObjectHandle) -> Bool { memory.destroyObject(object) }
  func retire(_ object: UnsafePointer<ObjectHeader>) {}
  func withCallerSpace<R>(_ body: (borrowing UserAddressSpace) -> R) -> R { body(space.pointee) }
  func objectRangeIsMapped(_ object: MemoryObjectHandle, offset: UInt64, length: UInt64) -> Bool {
    space.pointee.objectRangeIsMapped(object, offset: offset, length: length)
  }
}

/// The trap: the entry dispatcher in front of the memory manager's calls.
struct MemoryGate: NativeGate {
  let kernel: MemoryKernel
  let isa: CallISA

  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    kernel.entries += 1
    // The process-facing startup helpers read a Memory object's size through
    // the generic Object.info call. In the kernel composition that call is
    // answered by the object owner; here the memory composition is that owner.
    if number == TarwinCall.objectInfo {
      guard registers.a1 == UInt64(MemoryInfo.topic), registers.a2 == 1 else {
        return CallResult(status: 10 | 1 << 32)
      }
      var record = [UInt8](repeating: 0, count: MemoryInfo.byteCount)
      let written = record.withUnsafeMutableBufferPointer {
        kernel.writeInfo(Handle(raw: registers.a0), into: $0)
      }
      guard written else { return CallResult(status: 2 | 1 << 32) }
      guard registers.a4 >= UInt64(MemoryInfo.byteCount) else {
        return CallResult(status: 7 | 1 << 32, detail: UInt64(MemoryInfo.byteCount))
      }
      let copied = record.withUnsafeBytes { kernel.copyOut(address: registers.a3, from: $0) }
      guard copied else { return CallResult(status: 1 | 1 << 32) }
      return CallResult(first: UInt64(MemoryInfo.byteCount))
    }
    var provider = MemorySyncCalls(kernel)
    var scratch = [UInt64](repeating: 0, count: 16)
    let outcome = scratch.withUnsafeMutableBufferPointer { scratch in
      dispatchCall(
        isa: isa, savedPC: 0x1010, libraryCode: 0x1000..<0x2000, userRange: pageSize..<(1 << 47),
        number: number, registers: registers, scratch: scratch, provider: &provider)
    }
    guard case .returned(let result) = outcome else { return CallResult(status: 90 | 1 << 32) }
    return result
  }
}

private var everyISA: [CallISA] { [.aarch64, .x64, .rv64] }

private func failure<T>(
  _ body: () throws -> T, sourceLocation: SourceLocation = #_sourceLocation
) -> TesseraError? {
  do {
    _ = try body()
    Issue.record("the kernel accepted the call", sourceLocation: sourceLocation)
  } catch let error as TesseraError {
    return error
  } catch {
    Issue.record("not a Tessera error: \(error)", sourceLocation: sourceLocation)
  }
  return nil
}

/// A startup message in stable storage, so the borrowing view is valid for
/// the whole test that uses it.
private final class StartupFixture {
  let bytes: UnsafeMutableRawBufferPointer
  let handles: UnsafeMutableBufferPointer<Handle>
  let startup: StartupMessage

  init(entries: [(StartupTag, Handle)]) throws {
    let byteStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: StartupMessage.headerByteCount + entries.count * 8, alignment: 8)
    let handleStorage = UnsafeMutableBufferPointer<Handle>.allocate(capacity: entries.count)
    do {
      for index in 0..<byteStorage.count { byteStorage[index] = 0 }
      Wire.put(StartupMessage.magic, byteStorage, 0)
      Wire.put(StartupMessage.version, byteStorage, 4)
      Wire.put(UInt32(entries.count), byteStorage, 8)
      handleStorage.initialize(repeating: .invalid)
      for index in entries.indices {
        let at = StartupMessage.headerByteCount + index * 8
        Wire.put(entries[index].0.rawValue, byteStorage, at)
        Wire.put(UInt32(index), byteStorage, at + 4)
        handleStorage[index] = entries[index].1
      }
      let parsed = try StartupMessage(
        bytes: UnsafeRawBufferPointer(byteStorage),
        handles: UnsafeBufferPointer(handleStorage))
      bytes = byteStorage
      handles = handleStorage
      startup = parsed
    } catch {
      byteStorage.deallocate()
      handleStorage.deallocate()
      throw error
    }
  }

  deinit {
    bytes.deallocate()
    handles.deallocate()
  }
}

@Test func memoryObjectsKeepWhatIsWrittenThroughTheKernel() throws {
  for isa in everyISA {
    let kernel = MemoryKernel()
    var tessera = kernel.tessera(isa: isa)
    let memory = try tessera.memoryCreate(size: 2 * pageSize)
    let info = try #require(kernel.info(memory))
    #expect(info.size == 2 * pageSize && info.objectId == kernel.koid(memory))
    #expect(info.options.isEmpty && info.parentId == 0)
    // The typed convenience asks the generic object service for exactly the
    // same version-1 record and decodes all of it.
    #expect(try tessera.memoryInfo(memory) == info)

    // New memory reads as zero; a write that crosses the page boundary
    // comes back exactly.
    var seen = [UInt8](repeating: 0xAA, count: 32)
    try seen.withUnsafeMutableBytes { try tessera.memoryRead(memory, offset: pageSize - 16, out: $0) }
    #expect(seen.allSatisfy { $0 == 0 })
    let pattern = (0..<32).map { UInt8($0 &* 7 &+ 1) }
    try pattern.withUnsafeBytes { try tessera.memoryWrite(memory, offset: pageSize - 16, in: $0) }
    try seen.withUnsafeMutableBytes { try tessera.memoryRead(memory, offset: pageSize - 16, out: $0) }
    #expect(seen == pattern)

    // Past the end nothing is read or written.
    #expect(
      seen.withUnsafeMutableBytes { raw in
        failure { try tessera.memoryRead(memory, offset: 2 * pageSize - 8, out: raw) }
      } != nil)
    #expect(
      pattern.withUnsafeBytes { raw in
        failure { try tessera.memoryWrite(memory, offset: 2 * pageSize - 8, in: raw) }
      } != nil)
    // A size that is not whole pages is not a memory object. It cannot be
    // one on any Tarwin target, so the refusal is local.
    let entries = kernel.entries
    #expect(failure { try tessera.memoryCreate(size: pageSize + 1) }?.code == .invalidArgument)
    #expect(kernel.entries == entries)
  }
}

@Test func impossibleMemoryShapesAreRefusedBeforeEnteringTheKernel() throws {
  for isa in everyISA {
    let kernel = MemoryKernel()
    var tessera = kernel.tessera(isa: isa)
    let entries = kernel.entries
    let invalid = Handle.invalid

    #expect(failure { try tessera.memoryCreate(size: 1) }?.code == .invalidArgument)
    #expect(
      failure { try tessera.memoryCreate(size: pageSize, options: MemoryOptions(rawValue: 1 << 15)) }?
        .code == .invalidArgument)
    #expect(failure { try tessera.memoryResize(invalid, size: 1) }?.code == .invalidArgument)
    #expect(
      failure { try tessera.memorySlice(invalid, offset: 1, length: pageSize) }?.code
        == .invalidArgument)
    #expect(
      failure { try tessera.memorySlice(invalid, offset: 0, length: 0) }?.code == .invalidArgument)
    #expect(
      failure { try tessera.memorySlice(invalid, offset: 0, length: 1) }?.code == .invalidArgument)

    for protection in [Protection(rawValue: 2), Protection(rawValue: 4), Protection(rawValue: 8)] {
      #expect(
        failure {
          try tessera.memoryMap(
            invalid, offset: 0, length: pageSize, protection: protection, hint: mappingFloor)
        }?.code == .invalidArgument)
      #expect(
        failure { try tessera.memoryProtect(base: mappingFloor, length: pageSize, protection: protection) }?
          .code == .invalidArgument)
    }
    #expect(
      failure {
        try tessera.memoryMap(
          invalid, offset: 1, length: pageSize, protection: .read, hint: mappingFloor)
      }?.code == .invalidArgument)
    #expect(
      failure {
        try tessera.memoryMap(
          invalid, offset: 0, length: pageSize + 1, protection: .read, hint: mappingFloor)
      }?.code == .invalidArgument)
    #expect(
      failure {
        try tessera.memoryMap(
          invalid, offset: 0, length: pageSize, protection: .read,
          options: MapOptions(rawValue: 1 << 15), hint: mappingFloor)
      }?.code == .invalidArgument)
    // A fixed mapping cannot start half-way through a page. A dynamic hint is
    // different: it is only the lowest byte the caller accepts, so the kernel
    // rounds the search floor up to a page.
    #expect(
      failure {
        try tessera.memoryMap(
          invalid, offset: 0, length: pageSize, protection: .read,
          options: .fixed, hint: mappingFloor + 1)
      }?.code == .invalidArgument)
    #expect(
      failure {
        try tessera.memoryMap(
          invalid, offset: 0, length: pageSize, protection: .read,
          options: .fixed, hint: UInt64.max - pageSize + 1)
      }?.code == .invalidArgument)

    #expect(failure { try tessera.memoryUnmap(base: 1, length: pageSize) }?.code == .invalidArgument)
    #expect(failure { try tessera.memoryUnmap(base: 0, length: 0) }?.code == .invalidArgument)
    #expect(failure { try tessera.memoryCommit(base: 1, length: pageSize) }?.code == .invalidArgument)
    #expect(failure { try tessera.memoryDecommit(base: 0, length: pageSize + 1) }?.code == .invalidArgument)
    #expect(failure { try tessera.memoryReserve(length: 1, alignment: pageSize) }?.code == .invalidArgument)
    #expect(
      failure { try tessera.memoryReserve(length: pageSize, alignment: 2048) }?.code
        == .invalidArgument)
    #expect(
      failure { try tessera.memoryReserve(length: pageSize, alignment: 3 * pageSize) }?.code
        == .invalidArgument)
    #expect(
      failure { try tessera.memoryReserve(length: pageSize, alignment: pageSize, hint: UInt64.max) }?
        .code == .invalidArgument)

    #expect(kernel.entries == entries)

    // Writable-executable requests are not part of that local shape check:
    // the kernel owns the entitlement refusal and its audit reference even
    // when the handle is invalid. The entry count moving here is the LT-069
    // boundary being preserved.
    #expect(
      failure {
        try tessera.memoryMap(
          invalid, offset: 0, length: pageSize, protection: [.read, .write, .execute],
          hint: mappingFloor)
      }?.code == .notEntitled)
    #expect(
      failure {
        try tessera.memoryProtect(
          base: mappingFloor, length: pageSize, protection: [.read, .write, .execute])
      }?.code == .notEntitled)
    #expect(kernel.entries == entries + 2)
  }
}

@Test func machinePageGranularityRemainsTheKernelsJudgment() throws {
  for isa in everyISA {
    let kernel = MemoryKernel(memoryPageBytes: 4 * pageSize)
    var tessera = kernel.tessera(isa: isa)
    let entries = kernel.entries
    // Four KiB is a whole x64/rv64 page but only a quarter of an aarch64
    // page. LibTessera cannot refuse it locally as impossible on every
    // target; the 16 KiB object space must be the authority that rejects it.
    #expect(failure { try tessera.memoryCreate(size: pageSize) }?.code == .invalidArgument)
    #expect(kernel.entries == entries + 1)
  }
}

@Test func theKernelHoldsMemoryCallsToTheHandlesRights() throws {
  for isa in everyISA {
    let kernel = MemoryKernel()
    var tessera = kernel.tessera(isa: isa)
    let memory = try tessera.memoryCreate(size: pageSize)
    let readOnly = kernel.narrowed(memory, to: .read)
    var word: UInt64 = 9
    #expect(
      withUnsafeBytes(of: &word) { raw in
        failure { try tessera.memoryWrite(readOnly, offset: 0, in: raw) }
      }?.code == .accessDenied)
    try withUnsafeMutableBytes(of: &word) { try tessera.memoryRead(readOnly, offset: 0, out: $0) }
    #expect(word == 0)
    // Read without Map cannot be mapped at all.
    #expect(
      failure { try tessera.memoryMap(readOnly, offset: 0, length: pageSize, protection: .read, hint: mappingFloor) }?
        .code == .accessDenied)
    // Map and Read without Write cannot be mapped writable.
    let mappable = kernel.narrowed(memory, to: [.read, .map])
    #expect(
      failure {
        try tessera.memoryMap(mappable, offset: 0, length: pageSize, protection: [.read, .write], hint: mappingFloor)
      }?.code == .accessDenied)
    _ = try tessera.memoryMap(mappable, offset: 0, length: pageSize, protection: .read, hint: mappingFloor)
    #expect(
      failure { try tessera.memoryMap(Handle(raw: 0x5555_0001), offset: 0, length: pageSize, protection: .read, hint: mappingFloor) }?
        .code == .invalidHandle)
  }
}

@Test func fileHandlesMapAsFileBackedMemoryThroughTheKernel() throws {
  for isa in everyISA {
    let kernel = MemoryKernel()
    var tessera = kernel.tessera(isa: isa)
    let file = try #require(kernel.makeFile(size: 3 * pageSize - 1))

    // A File handle is not mistaken for a Memory handle: the production
    // memory decoder acquires the pager backing of the file and makes the
    // file object itself. Querying the result names the caller-visible file
    // koid and the exact offset within that file.
    let shared = try tessera.memoryMap(
      file, offset: pageSize, length: pageSize, protection: .read, hint: mappingFloor)
    let found = try tessera.memoryQuery(address: shared + 17)
    #expect(found.base == shared && found.length == pageSize)
    #expect(found.objectId == kernel.koid(file) && found.objectOffset == pageSize)
    #expect(found.protection == .read && !found.options.contains(.private))

    // The byte size is rounded to whole object pages only for occupancy;
    // there is still no page after the rounded end.
    _ = try tessera.memoryMap(
      file, offset: 2 * pageSize, length: pageSize, protection: .read, hint: mappingFloor)
    #expect(
      failure {
        try tessera.memoryMap(
          file, offset: 3 * pageSize, length: pageSize, protection: .read, hint: mappingFloor)
      }?.code == .outOfRange)

    // Shared writable mappings require the file's Write right. A private
    // mapping does not: its writes belong to the copy-on-write clone, never
    // to the file, so Read plus Map is sufficient authority for the same
    // protection request.
    let readOnlyFile = try #require(
      kernel.makeFile(size: pageSize, rights: TarwinRights.read | TarwinRights.map))
    #expect(
      failure {
        try tessera.memoryMap(
          readOnlyFile, offset: 0, length: pageSize, protection: [.read, .write],
          hint: mappingFloor)
      }?.code == .accessDenied)
    let privateBase = try tessera.memoryMap(
      readOnlyFile, offset: 0, length: pageSize, protection: [.read, .write],
      options: .private, hint: mappingFloor)
    let privateQuery = try tessera.memoryQuery(address: privateBase)
    #expect(privateQuery.objectId == kernel.koid(readOnlyFile))
    #expect(privateQuery.options.contains(.private))
    #expect(privateQuery.protection == [.read, .write])

    // A file without Map never enters the backing-acquisition path, whether
    // the requested mapping would otherwise have been readable or not.
    let unmappedFile = try #require(
      kernel.makeFile(size: pageSize, rights: TarwinRights.read))
    let acquisitions = kernel.acquiredFileBackings
    #expect(
      failure {
        try tessera.memoryMap(
          unmappedFile, offset: 0, length: pageSize, protection: .read, hint: mappingFloor)
      }?.code == .accessDenied)
    #expect(kernel.acquiredFileBackings == acquisitions)
  }
}

@Test func mappingsAreMadeChangedFoundAndRemovedByTheKernel() throws {
  for isa in everyISA {
    let kernel = MemoryKernel()
    var tessera = kernel.tessera(isa: isa)
    let memory = try tessera.memoryCreate(size: 4 * pageSize)
    let base = try tessera.memoryMap(
      memory, offset: pageSize, length: 2 * pageSize, protection: [.read, .write], hint: mappingFloor)
    #expect(base != 0 && base % pageSize == 0)

    // Any address inside the mapping finds it.
    let found = try tessera.memoryQuery(address: base + pageSize + 12)
    #expect(found.base == base && found.length == 2 * pageSize)
    #expect(found.protection == [.read, .write])
    #expect(found.objectId == kernel.koid(memory) && found.objectOffset == pageSize)

    try tessera.memoryProtect(base: base, length: 2 * pageSize, protection: .read)
    #expect(try tessera.memoryQuery(address: base).protection == .read)

    // A second mapping of the same object lands elsewhere.
    let second = try tessera.memoryMap(memory, offset: 0, length: pageSize, protection: .read, hint: mappingFloor)
    #expect(second + pageSize <= base || second >= base + 2 * pageSize)

    try tessera.memoryUnmap(base: base, length: 2 * pageSize)
    #expect(failure { try tessera.memoryQuery(address: base) }?.code == .notFound)
    #expect(try tessera.memoryQuery(address: second).base == second)
    // Beyond the object's end there is nothing to map.
    #expect(
      failure {
        try tessera.memoryMap(memory, offset: 3 * pageSize, length: 2 * pageSize, protection: .read, hint: mappingFloor)
      } != nil)
  }
}

/// LibTessera names no address unless its caller does; the kernel then
/// draws the place (section 13.9, TW-034), which is how a thread's stack is
/// reserved.
@Test func aMappingAndAReservationWithoutAnAddressArePlacedByTheKernel() throws {
  for isa in everyISA {
    let kernel = MemoryKernel()
    var tessera = kernel.tessera(isa: isa)
    let memory = try tessera.memoryCreate(size: pageSize)
    let mapped = try tessera.memoryMap(memory, offset: 0, length: pageSize, protection: .read)
    let reserved = try tessera.memoryReserve(length: 4 * pageSize, alignment: pageSize)
    #expect(mapped + pageSize <= reserved || reserved + 4 * pageSize <= mapped)
    #expect(try tessera.memoryQuery(address: mapped).length == pageSize)
    let hole = try tessera.memoryQuery(address: reserved + pageSize)
    #expect(hole.base == reserved && hole.length == 4 * pageSize)
    let inside = try tessera.memoryMap(
      memory, offset: 0, length: pageSize, protection: .read, options: .fixed,
      hint: reserved + pageSize)
    #expect(inside == reserved + pageSize)
  }
}

@Test func aReservationHoldsAddressesForFixedMappings() throws {
  for isa in everyISA {
    let kernel = MemoryKernel()
    var tessera = kernel.tessera(isa: isa)
    let alignment: UInt64 = 1 << 16
    let reserved = try tessera.memoryReserve(
      length: 4 * pageSize, alignment: alignment, hint: mappingFloor)
    #expect(reserved != 0 && reserved % alignment == 0)
    let hole = try tessera.memoryQuery(address: reserved + pageSize)
    #expect(hole.base == reserved && hole.length == 4 * pageSize)
    #expect(hole.protection.isEmpty && hole.objectId == 0)

    // The smallest alignment is one page; "none" is not an alignment.
    #expect(
      failure { try tessera.memoryReserve(length: pageSize, alignment: 0, hint: mappingFloor) }?.code
        == .invalidArgument)
    #expect(
      failure { try tessera.memoryReserve(length: pageSize, alignment: 3 * pageSize, hint: mappingFloor) }?
        .code == .invalidArgument)

    // The kernel never places another mapping inside it.
    let memory = try tessera.memoryCreate(size: pageSize)
    let elsewhere = try tessera.memoryMap(memory, offset: 0, length: pageSize, protection: .read, hint: mappingFloor)
    #expect(elsewhere + pageSize <= reserved || elsewhere >= reserved + 4 * pageSize)

    // A fixed mapping goes exactly where the reservation's owner puts it.
    let placed = try tessera.memoryMap(
      memory, offset: 0, length: pageSize, protection: [.read, .write], options: .fixed,
      hint: reserved + pageSize)
    #expect(placed == reserved + pageSize)
    let inside = try tessera.memoryQuery(address: placed)
    #expect(inside.base == placed && inside.length == pageSize)
    #expect(inside.objectId == kernel.koid(memory))
  }
}

@Test func launchInfoCreateWritesTheContractEncodingIntoKernelMemory() throws {
  for isa in everyISA {
    let kernel = MemoryKernel()
    var tessera = kernel.tessera(isa: isa)
    var memory = Handle.invalid
    let tool = bytes("tool")
    let verbose = bytes("--verbose")
    let input = bytes("input.txt")
    tool.withUnsafeBytes { toolRaw in
      verbose.withUnsafeBytes { verboseRaw in
        input.withUnsafeBytes { inputRaw in
          let list = [
            UnsafeRawBufferPointer(toolRaw), UnsafeRawBufferPointer(verboseRaw),
            UnsafeRawBufferPointer(inputRaw),
          ]
          list.withUnsafeBufferPointer { arguments in
            memory = try! tessera.launchInfoCreate(reason: .helper, arguments: arguments)
          }
        }
      }
    }
    #expect(memory.isValid)

    var stored = [UInt8](repeating: 0, count: 128)
    try stored.withUnsafeMutableBytes { try tessera.memoryRead(memory, offset: 0, out: $0) }
    let info = try stored.withUnsafeBytes { try LaunchInfo(bytes: $0) }
    #expect(info.reason == LaunchInfo.Reason.helper.rawValue)
    var arguments: [String] = []
    info.forEachArgument { arguments.append(string($0)) }
    #expect(arguments == ["tool", "--verbose", "input.txt"])
    #expect(info.url == nil && info.intent == nil && info.workingDirectoryHint == nil)
    #expect(info.locale.isEmpty)
  }
}

@Test func processArgumentsReadsTheStartupLaunchMemoryThroughTheKernel() throws {
  for isa in everyISA {
    let kernel = MemoryKernel()
    var tessera = kernel.tessera(isa: isa)
    var memory = Handle.invalid
    let tool = bytes("tool")
    let verbose = bytes("--verbose")
    tool.withUnsafeBytes { toolRaw in
      verbose.withUnsafeBytes { verboseRaw in
        let list = [UnsafeRawBufferPointer(toolRaw), UnsafeRawBufferPointer(verboseRaw)]
        list.withUnsafeBufferPointer { arguments in
          memory = try! tessera.launchInfoCreate(reason: .helper, arguments: arguments)
        }
      }
    }
    let fixture = try StartupFixture(entries: [(.launch, memory)])
    var scratch = [UInt8](repeating: 0, count: Int(LaunchInfo.maximumEncodedBytes))
    try scratch.withUnsafeMutableBytes { raw in
      let arguments = try tessera.processArguments(startup: fixture.startup, bytes: raw)
      #expect(arguments.count == 2)
      #expect(arguments.launch.reason == LaunchInfo.Reason.helper.rawValue)
      var seen: [String] = []
      arguments.forEachArgument { seen.append(string($0)) }
      #expect(seen == ["tool", "--verbose"])
    }
    var short = [UInt8](repeating: 0, count: 128)
    try short.withUnsafeMutableBytes { raw in
      let refused = failure { try tessera.processArguments(startup: fixture.startup, bytes: raw) }
      #expect(refused?.code == .bufferTooSmall)
      #expect(refused?.detail == LaunchInfo.maximumEncodedBytes)
    }

    // LaunchInfo is optional in a launch. Without the startup entry the
    // answer is the empty vector, locally, with no memory call.
    let emptyFixture = try StartupFixture(entries: [])
    let entries = kernel.entries
    var emptyScratch = [UInt8](repeating: 1, count: 48)
    try emptyScratch.withUnsafeMutableBytes { raw in
      let arguments = try tessera.processArguments(startup: emptyFixture.startup, bytes: raw)
      #expect(arguments.count == 0)
      #expect(arguments.launch.reason == LaunchInfo.Reason.cold.rawValue)
    }
    #expect(kernel.entries == entries)
  }
}

@Test func entitlementSetReadsTheStartupMemoryThroughTheKernel() throws {
  for isa in everyISA {
    let kernel = MemoryKernel()
    var tessera = kernel.tessera(isa: isa)
    let memory = try tessera.memoryCreate(size: pageSize)

    // Encode the bare section 11.6 body through the wire encoder, dropping
    // only the message header it does not have.
    var message = [UInt8](repeating: 0, count: 1024)
    let bodyLength = try message.withUnsafeMutableBytes { raw -> Int in
      var encoder = MessageEncoder(bytes: raw, header: MessageHeader(ordinal: 0, version: 0))
      encoder.beginVector(count: 2)
      bytes("tessera.network.client").withUnsafeBytes { encoder.put(bytes: $0) }
      encoder.putPresence(true)
      bytes("outbound").withUnsafeBytes { encoder.put(bytes: $0) }
      bytes("tessera.power.wakelock").withUnsafeBytes { encoder.put(bytes: $0) }
      encoder.putPresence(false)
      return try encoder.finish() - MessageHeader.byteCount
    }
    let body = Array(message[MessageHeader.byteCount..<MessageHeader.byteCount + bodyLength])
    try body.withUnsafeBytes { try tessera.memoryWrite(memory, offset: 0, in: $0) }

    let fixture = try StartupFixture(entries: [(.entitlements, memory)])
    var scratch = [UInt8](repeating: 0, count: Int(pageSize))
    var offsets = [UInt32](repeating: 0, count: 4)
    try scratch.withUnsafeMutableBytes { raw in
      try offsets.withUnsafeMutableBufferPointer { offsets in
        let set = try tessera.entitlementSet(
          startup: fixture.startup, bytes: raw, offsets: offsets)
        #expect(bytes("tessera.network.client").withUnsafeBytes { set.contains($0) })
        #expect(bytes("tessera.power.wakelock").withUnsafeBytes { set.contains($0) })
        #expect(!bytes("tessera.power.wake").withUnsafeBytes { set.contains($0) })
        #expect(
          bytes("tessera.network.client").withUnsafeBytes { set.value($0) }.map(string) == "outbound")
      }
    }
    // Runtime revocation delivers a replacement Memory rather than mutating
    // the startup object. The same primitive reads that object into separate
    // caller storage, leaving the first decoded snapshot untouched.
    let replacement = try tessera.memoryCreate(size: pageSize)
    var replacementMessage = [UInt8](repeating: 0, count: 512)
    let replacementLength = try replacementMessage.withUnsafeMutableBytes { raw -> Int in
      var encoder = MessageEncoder(bytes: raw, header: MessageHeader(ordinal: 0, version: 0))
      encoder.beginVector(count: 1)
      bytes("tessera.power.wakelock").withUnsafeBytes { encoder.put(bytes: $0) }
      encoder.putPresence(false)
      return try encoder.finish() - MessageHeader.byteCount
    }
    let replacementBody = Array(
      replacementMessage[MessageHeader.byteCount..<MessageHeader.byteCount + replacementLength])
    try replacementBody.withUnsafeBytes { try tessera.memoryWrite(replacement, offset: 0, in: $0) }
    var replacementScratch = [UInt8](repeating: 0, count: Int(pageSize))
    var replacementOffsets = [UInt32](repeating: 0, count: 2)
    try replacementScratch.withUnsafeMutableBytes { raw in
      try replacementOffsets.withUnsafeMutableBufferPointer { offsets in
        let set = try tessera.entitlementSet(memory: replacement, bytes: raw, offsets: offsets)
        #expect(set.count == 1)
        #expect(bytes("tessera.power.wakelock").withUnsafeBytes { set.contains($0) })
        #expect(!bytes("tessera.network.client").withUnsafeBytes { set.contains($0) })
      }
    }

    var short = [UInt8](repeating: 0, count: 16)
    try short.withUnsafeMutableBytes { raw in
      try offsets.withUnsafeMutableBufferPointer { offsets in
        let refused = failure {
          try tessera.entitlementSet(startup: fixture.startup, bytes: raw, offsets: offsets)
        }
        #expect(refused?.code == .bufferTooSmall && refused?.detail == pageSize)
      }
    }
  }
}

@Test func launchInfoCreateURLWritesTheTypedURLIntoKernelMemory() throws {
  for isa in everyISA {
    let kernel = MemoryKernel()
    var tessera = kernel.tessera(isa: isa)
    var memory = Handle.invalid
    let tool = bytes("tool")
    let address = bytes("tessera://documents/π?x=1")
    tool.withUnsafeBytes { toolRaw in
      address.withUnsafeBytes { addressRaw in
        let list = [UnsafeRawBufferPointer(toolRaw)]
        list.withUnsafeBufferPointer { arguments in
          memory = try! tessera.launchInfoCreateURL(address: addressRaw, arguments: arguments)
        }
      }
    }
    #expect(memory.isValid)

    var stored = [UInt8](repeating: 0, count: 192)
    try stored.withUnsafeMutableBytes { try tessera.memoryRead(memory, offset: 0, out: $0) }
    let info = try stored.withUnsafeBytes { try LaunchInfo(bytes: $0) }
    #expect(info.reason == LaunchInfo.Reason.url.rawValue)
    var arguments: [String] = []
    info.forEachArgument { arguments.append(string($0)) }
    #expect(arguments == ["tool"])
    #expect(info.url.map(string) == "tessera://documents/π?x=1")
    #expect(info.intent == nil && info.workingDirectoryHint == nil)
    #expect(info.locale.isEmpty)
  }
}

@Test func launchInfoCreateURLRefusesMalformedInputBeforeEnteringTheKernel() throws {
  for isa in everyISA {
    let kernel = MemoryKernel()
    var tessera = kernel.tessera(isa: isa)
    let entries = kernel.entries
    let noArguments = [UnsafeRawBufferPointer]()
    noArguments.withUnsafeBufferPointer { arguments in
      for invalid in [
        [UInt8](),
        bytes("tessera://has space"),
        bytes("tessera://has\ttab"),
        [0x74, 0xC0, 0x80],
        [UInt8](repeating: 120, count: LaunchInfo.maximumArgumentBytes + 1),
      ] {
        invalid.withUnsafeBytes { raw in
          #expect(
            failure { try tessera.launchInfoCreateURL(address: raw, arguments: arguments) }?.code
              == .invalidArgument)
        }
      }
      let malformedArgument = [UInt8](repeating: 0xFF, count: 1)
      malformedArgument.withUnsafeBytes { raw in
        let list = [raw]
        list.withUnsafeBufferPointer { badArguments in
          #expect(
            failure { try tessera.launchInfoCreate(reason: .helper, arguments: badArguments) }?.code
              == .invalidArgument)
        }
      }
    }
    #expect(kernel.entries == entries)
  }
}

@Test func launchInfoCreateRefusesOversizeBeforeEnteringTheKernel() throws {
  for isa in everyISA {
    let kernel = MemoryKernel()
    var tessera = kernel.tessera(isa: isa)
    let entries = kernel.entries
    let empty = UnsafeRawBufferPointer(start: nil, count: 0)
    let tooMany = [UnsafeRawBufferPointer](repeating: empty, count: LaunchInfo.maximumArguments + 1)
    tooMany.withUnsafeBufferPointer { arguments in
      #expect(
        failure { try tessera.launchInfoCreate(reason: .cold, arguments: arguments) }?.code
          == .invalidArgument)
    }

    let long = [UInt8](repeating: 1, count: LaunchInfo.maximumArgumentBytes + 1)
    long.withUnsafeBytes { raw in
      let list = [raw]
      list.withUnsafeBufferPointer { arguments in
        #expect(
          failure { try tessera.launchInfoCreate(reason: .cold, arguments: arguments) }?.code
            == .invalidArgument)
      }
    }

    // Sixteen maximum-length arguments exceed the bounded record even though
    // each argument and the argument count are individually valid.
    let backing = [UInt8](repeating: 1, count: 16 * LaunchInfo.maximumArgumentBytes)
    backing.withUnsafeBytes { raw in
      var list: [UnsafeRawBufferPointer] = []
      for index in 0..<16 {
        list.append(
          UnsafeRawBufferPointer(
            start: raw.baseAddress! + index * LaunchInfo.maximumArgumentBytes,
            count: LaunchInfo.maximumArgumentBytes))
      }
      list.withUnsafeBufferPointer { arguments in
        #expect(
          failure { try tessera.launchInfoCreate(reason: .cold, arguments: arguments) }?.code
            == .invalidArgument)
      }
    }
    #expect(kernel.entries == entries)

    // Fifteen is the largest all-maximum vector that fits the 64 KiB object.
    backing.withUnsafeBytes { raw in
      var list: [UnsafeRawBufferPointer] = []
      for index in 0..<15 {
        list.append(
          UnsafeRawBufferPointer(
            start: raw.baseAddress! + index * LaunchInfo.maximumArgumentBytes,
            count: LaunchInfo.maximumArgumentBytes))
      }
      list.withUnsafeBufferPointer { arguments in
        #expect((try? tessera.launchInfoCreate(reason: .helper, arguments: arguments)) != nil)
      }
    }
  }
}

@Test func slicesShareOrSnapshotTheirParent() throws {
  for isa in everyISA {
    let kernel = MemoryKernel()
    var tessera = kernel.tessera(isa: isa)
    let parent = try tessera.memoryCreate(size: 2 * pageSize)
    var word: UInt64 = 0x1111
    try withUnsafeBytes(of: &word) { try tessera.memoryWrite(parent, offset: pageSize, in: $0) }

    let shared = try tessera.memorySlice(parent, offset: pageSize, length: pageSize)
    let snapshot = try tessera.memorySlice(
      parent, offset: pageSize, length: pageSize, options: .copyOnWrite)
    let sharedInfo = try #require(kernel.info(shared))
    #expect(sharedInfo.size == pageSize && sharedInfo.parentId == kernel.koid(parent))

    word = 0x2222
    try withUnsafeBytes(of: &word) { try tessera.memoryWrite(parent, offset: pageSize, in: $0) }
    var got: UInt64 = 0
    try withUnsafeMutableBytes(of: &got) { try tessera.memoryRead(shared, offset: 0, out: $0) }
    #expect(got == 0x2222)
    try withUnsafeMutableBytes(of: &got) { try tessera.memoryRead(snapshot, offset: 0, out: $0) }
    #expect(got == 0x1111)
  }
}

@Test func resizingAndLockingFollowTheOptionsAnObjectWasCreatedWith() throws {
  for isa in everyISA {
    let kernel = MemoryKernel()
    var tessera = kernel.tessera(isa: isa)
    let fixed = try tessera.memoryCreate(size: pageSize)
    #expect(failure { try tessera.memoryResize(fixed, size: 2 * pageSize) } != nil)
    #expect(failure { try tessera.memoryLock(fixed) } != nil)

    let growing = try tessera.memoryCreate(size: pageSize, options: .resizable)
    try tessera.memoryResize(growing, size: 3 * pageSize)
    let grown = try #require(kernel.info(growing))
    #expect(grown.size == 3 * pageSize && grown.options == .resizable)
    var word: UInt64 = 0xABCD
    try withUnsafeBytes(of: &word) { try tessera.memoryWrite(growing, offset: 2 * pageSize, in: $0) }

    // Discardable memory that was never reclaimed survives a lock.
    let cache = try tessera.memoryCreate(size: pageSize, options: .discardable)
    #expect(kernel.info(cache)?.options == .discardable)
    #expect(try tessera.memoryLock(cache))
    try withUnsafeBytes(of: &word) { try tessera.memoryWrite(cache, offset: 0, in: $0) }
    try tessera.memoryUnlock(cache)
    #expect(try tessera.memoryLock(cache))
    var got: UInt64 = 0
    try withUnsafeMutableBytes(of: &got) { try tessera.memoryRead(cache, offset: 0, out: $0) }
    #expect(got == 0xABCD)

    // Cache policy is a driver's operation. Ordinary memory may use the
    // write-back and write-combining policies; the two device-memory forms
    // remain the kernel's object-kind judgment rather than a client-side
    // pre-refusal.
    #expect(failure { try tessera.memorySetCachePolicy(growing, policy: .cached) }?.code == .notEntitled)
    kernel.entitlements = TarwinEntitlement.driver
    try tessera.memorySetCachePolicy(growing, policy: .cached)
    try tessera.memorySetCachePolicy(growing, policy: .writeCombining)
    #expect(
      failure { try tessera.memorySetCachePolicy(growing, policy: .uncached) }?.code == .badState)
    #expect(
      failure { try tessera.memorySetCachePolicy(growing, policy: .device) }?.code == .badState)

    let device = try #require(kernel.makeDeviceMemory())
    try tessera.memorySetCachePolicy(device.handle, policy: .uncached)
    #expect(kernel.memory.objects.info(device.object)?.cachePolicy == .uncached)
    try tessera.memorySetCachePolicy(device.handle, policy: .device)
    #expect(kernel.memory.objects.info(device.object)?.cachePolicy == .device)
  }
}
