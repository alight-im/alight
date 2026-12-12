import TarwinABI
import TarwinObject
import TarwinSyscall
@testable import TarwinMM
@testable import TarwinMMCalls
import XCTest

/// Harness context: real object headers and a real handle table, user
/// memory emulated by a flat byte dictionary, exactly the EndpointCalls
/// test pattern. The provider under test decodes arguments, gates rights
/// and entitlements, and drives the composition state as the kernel will.
final class MockMemoryContext: MemoryCallContext {
  var memory: MemoryComposition {
    _read { yield compositionPtr!.pointee }
    _modify { yield &compositionPtr!.pointee }
  }
  var compositionPtr: UnsafeMutablePointer<MemoryComposition>?
  var spacePtr: UnsafeMutablePointer<UserAddressSpace>?
  var memoryIndexPtr: UnsafeMutablePointer<MemoryObjectSpaceIndex>?
  var addressIndexPtr: UnsafeMutablePointer<UserAddressSpaceIndex>?
  var entitlements: UInt64 = TarwinEntitlement.validMask
  let flatMemoryBox = FlatMemoryBox()
  var headers: [UnsafeMutablePointer<ObjectHeader>] = []
  var ids = KoidSource()
  var cellStorage: UnsafeMutableBufferPointer<HandleCell>?
  var tablePtr: UnsafeMutablePointer<HandleTable>?
  var objects: [UInt64: UnsafePointer<ObjectHeader>] = [:]
  var koidByHandle: [UInt64: UInt64] = [:]
  var fileBackings: [UInt64: MemoryFileBacking] = [:]
  var acquiredBackings: [MemoryFileBacking] = []
  var releasedBackings: [MemoryFileBacking] = []
  var destroyedObjects: [MemoryObjectHandle] = []
  var destroyFailuresRemaining = 0
  var returnInvalidMintedKoid = false
  var pinFilePage: FilePagePin?
  var unpinFilePage: FilePageUnpin?
  var upgradeFilePage: FilePageUpgrade?
  var commitAction: ((MemoryObjectHandle, Range<Int>) -> Bool)?
  var readAction: ((MemoryObjectHandle, Int, UnsafeMutableRawBufferPointer) -> Bool)?
  var writeAction: ((MemoryObjectHandle, Int, UnsafeRawBufferPointer) -> Bool)?
  var sliceAction: ((MemoryObjectHandle, Int, Int) -> MemoryObjectHandle?)?
  var resizeAction: ((MemoryObjectHandle, Int) -> Bool)?
  var decommitAction: ((MemoryObjectHandle, Range<Int>) -> Bool)?
  var revokedTranslationRanges: [(base: UInt64, size: UInt64)] = []
  var revokedTranslationScopes: [(base: UInt64, size: UInt64, revocation: TranslationRevocation)] = []
  var translationRevocationSucceeds = true
  var revokedWritableRanges: [(object: MemoryObjectHandle, offset: UInt64, length: UInt64)] = []
  var revokedObjectRanges:
    [(object: MemoryObjectHandle, offset: UInt64, length: UInt64, revocation: TranslationRevocation)] = []
  var writableRevocationSucceeds = true
  var objectRevocationSucceeds = true
  var translationRevocationAction: ((UInt64, UInt64) -> Bool)?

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

  /// The draws the kernel's generator will return, in order; none means the
  /// composition has no generator.
  var placementDraws: [UInt64] = []
  func drawPlacementEntropy() -> UInt64? {
    placementDraws.isEmpty ? nil : placementDraws.removeFirst()
  }

  /// The host harness stands in for the machine's current-processor topology
  /// evidence. Tests set it directly because channel transfer placement is a
  /// thread observation, not a property of the memory object.
  var firstTouchNode: Int?
  func firstTouchMemoryNode() -> Int? { firstTouchNode }

  func copyIn(address: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool {
    for i in output.indices {
      guard let b = flatMemoryBox.bytes[address + UInt64(i)] else { return false }
      output[i] = b
    }
    return true
  }

  func copyOut(address: UInt64, from input: UnsafeRawBufferPointer) -> Bool {
    for i in input.indices { flatMemoryBox.bytes[address + UInt64(i)] = input[i] }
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
    return (returnInvalidMintedKoid ? 0 : header.pointee.koid, name)
  }

  func discardMintedMemory(_ handle: UInt64) -> Bool {
    guard let table = tablePtr else { return false }
    let closed = table.pointee.close(handle) { self.retire($0) }
    if closed { koidByHandle.removeValue(forKey: handle) }
    return closed
  }

  func mintFile(backing: MemoryFileBacking, rights: UInt64) -> UInt64? {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(
        source: ids, ownerJob: 0, kind: TarwinKind.file,
        maximumRights: TarwinRights.defaultCreated | TarwinRights.map | TarwinRights.execute)!)
    headers.append(header)
    objects[header.pointee.koid] = UnsafePointer(header)
    fileBackings[header.pointee.koid] = backing
    guard let name = installHandle(UnsafePointer(header), rights: rights) else { return nil }
    koidByHandle[name] = header.pointee.koid
    return name
  }

  func acquireFileBacking(_ header: UnsafePointer<ObjectHeader>) -> MemoryFileBacking? {
    guard let backing = fileBackings[header.pointee.koid] else { return nil }
    acquiredBackings.append(backing)
    return backing
  }

  func releaseFileBacking(_ backing: MemoryFileBacking) {
    releasedBackings.append(backing)
  }

  func cloneMemoryObject(_ object: MemoryObjectHandle) -> MemoryObjectHandle? {
    memory.cloneObject(object)
  }

  func sliceMemoryObjectCopyOnWrite(
    _ object: MemoryObjectHandle, offset: Int, count: Int
  ) -> MemoryObjectHandle? {
    if let sliceAction { return sliceAction(object, offset, count) }
    return memory.sliceObjectCopyOnWrite(object, offset: offset, count: count)
  }

  func resizeMemoryObject(_ object: MemoryObjectHandle, pages: Int) -> Bool {
    if let resizeAction { return resizeAction(object, pages) }
    return memory.resizeObject(object, pages: pages)
  }

  func destroyMemoryObject(_ object: MemoryObjectHandle) -> Bool {
    destroyedObjects.append(object)
    if destroyFailuresRemaining != 0 {
      destroyFailuresRemaining -= 1
      return false
    }
    return memory.destroyObject(object)
  }

  func decommitMemoryObject(_ object: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    if let decommitAction { return decommitAction(object, pageRange) }
    if memory.backingProviders == nil, let pinFilePage, let unpinFilePage, let upgradeFilePage {
      return memory.objects.decommit(
        object, pageRange: pageRange, pinFilePage: pinFilePage,
        unpinFilePage: unpinFilePage, upgradeFilePage: upgradeFilePage)
    }
    return memory.decommitObject(object, pageRange: pageRange)
  }

  func commitMemoryObject(_ object: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    if let commitAction { return commitAction(object, pageRange) }
    return memory.commitObject(object, pageRange: pageRange)
  }

  func readMemoryObject(
    _ object: MemoryObjectHandle, offset: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    if let readAction { return readAction(object, offset, output) }
    return memory.readObject(object, offset: offset, into: output)
  }

  func writeMemoryObject(
    _ object: MemoryObjectHandle, offset: Int, from input: UnsafeRawBufferPointer
  ) -> Bool {
    if let writeAction { return writeAction(object, offset, input) }
    return memory.writeObject(object, offset: offset, from: input)
  }

  func retire(_ object: UnsafePointer<ObjectHeader>) {}

  func withCallerSpace<R>(_ body: (borrowing UserAddressSpace) -> R) -> R {
    body(spacePtr!.pointee)
  }

  func objectRangeIsMapped(_ object: MemoryObjectHandle, offset: UInt64, length: UInt64) -> Bool {
    spacePtr!.pointee.objectRangeIsMapped(object, offset: offset, length: length)
  }

  func revokeTranslations(
    _ revocation: TranslationRevocation, of object: MemoryObjectHandle,
    offset: UInt64, length: UInt64
  ) -> Bool {
    revokedObjectRanges.append((object, offset, length, revocation))
    return objectRevocationSucceeds
  }

  func revokeWritableTranslations(
    of object: MemoryObjectHandle, offset: UInt64, length: UInt64
  ) -> Bool {
    revokedWritableRanges.append((object, offset, length))
    return writableRevocationSucceeds
  }

  func revokeCallerTranslations(base: UInt64, size: UInt64) -> Bool {
    revokedTranslationRanges.append((base, size))
    revokedTranslationScopes.append((base, size, .all))
    if let translationRevocationAction { return translationRevocationAction(base, size) }
    return translationRevocationSucceeds
  }

  func revokeCallerTranslations(
    base: UInt64, size: UInt64, revocation: TranslationRevocation
  ) -> Bool {
    if revocation == .all { return revokeCallerTranslations(base: base, size: size) }
    revokedTranslationRanges.append((base, size))
    revokedTranslationScopes.append((base, size, revocation))
    if let translationRevocationAction { return translationRevocationAction(base, size) }
    return translationRevocationSucceeds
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
  let internalObjects = UnsafeMutableBufferPointer<MemoryComposition.InternalObject>.allocate(capacity: 8)
  let reserveWords = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
  let physicalWords = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
  let nodeCPUNode = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 1)
  let nodeDistances = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 4)
  let nodeRanges = UnsafeMutableBufferPointer<MemoryNodeRange>.allocate(capacity: 2)
  let nodeRankings = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 4)
  let nodeCPUs = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: 1)
  let nodeCPUStart = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: 3)

  func makeContext(
    physicalBitmap: UInt64 = 0, backingProviders: MemoryBackingProviders? = nil,
    memoryNodes: Bool = false
  ) -> MockMemoryContext? {
    reserveWords[0] = (UInt64(1) << 6) | (UInt64(1) << 7)
    physicalWords[0] = physicalBitmap
    let reserve = UnsafeBufferPointer(start: reserveWords.baseAddress, count: reserveWords.count)
    let physical: UnsafeBufferPointer<UInt64>? = physicalBitmap == 0
      ? nil : UnsafeBufferPointer(start: physicalWords.baseAddress, count: physicalWords.count)
    let memoryIndex = UnsafeMutablePointer<MemoryObjectSpaceIndex>.allocate(capacity: 1)
    memoryIndex.initialize(to: MemoryObjectSpaceIndex())
    let addressIndex = UnsafeMutablePointer<UserAddressSpaceIndex>.allocate(capacity: 1)
    addressIndex.initialize(to: UserAddressSpaceIndex())
    let frameBase = UInt64(0x100000)
    var topology: MemoryNodeTopology?
    if memoryNodes {
      nodeCPUNode.initialize(repeating: 0)
      nodeDistances.initialize(repeating: 0)
      nodeRanges.initialize(repeating: MemoryNodeRange(base: 0, length: 0, node: 0))
      nodeRankings.initialize(repeating: 0)
      nodeCPUs.initialize(repeating: 0)
      nodeCPUStart.initialize(repeating: 0)
      nodeCPUNode[0] = 0
      nodeDistances[0] = 10
      nodeDistances[1] = 20
      nodeDistances[2] = 20
      nodeDistances[3] = 10
      nodeRanges[0] = MemoryNodeRange(base: frameBase, length: 4 * 4096, node: 0)
      nodeRanges[1] = MemoryNodeRange(base: frameBase + 4 * 4096, length: 4 * 4096, node: 1)
      topology = MemoryNodeTopology(
        nodeCount: 2, cpuCount: 1, cpuNode: nodeCPUNode, distances: nodeDistances,
        ranges: nodeRanges, rankings: nodeRankings, nodeCPUs: nodeCPUs,
        nodeCPUStart: nodeCPUStart)
      guard topology != nil else { return nil }
    }
    guard let objects = MemoryObjectSpace(
      objects: objects, entries: entries, pages: pages, bytes: bytes,
      index: memoryIndex, pageCapacity: 8, pageSize: 4096,
      contiguousReserve: reserve, physicalMemory: physical,
      nodeTopology: topology, frameBase: memoryNodes ? frameBase : 0),
      let space = UserAddressSpace(
        mappings: mappings, reservations: reservations, index: addressIndex,
        architecture: .x64, userBits: 47)
    else { return nil }
    let composition = MemoryComposition(
      objects: objects, bindings: bindings, internalObjects: internalObjects,
      backingProviders: backingProviders)
    let cp = UnsafeMutablePointer<MemoryComposition>.allocate(capacity: 1)
    cp.initialize(to: composition)
    let sp = UnsafeMutablePointer<UserAddressSpace>.allocate(capacity: 1)
    sp.initialize(to: consume space)
    let context = MockMemoryContext()
    context.compositionPtr = cp
    context.spacePtr = sp
    context.memoryIndexPtr = memoryIndex
    context.addressIndexPtr = addressIndex
    context.setup()
    return context
  }
}

private func internalObjectStates(_ memory: borrowing MemoryComposition) -> [(
  object: MemoryObjectHandle, backing: MemoryFileBacking?, mappedBytes: UInt64
)] {
  var result: [(MemoryObjectHandle, MemoryFileBacking?, UInt64)] = []
  memory.forEachInternalObjectState { object, backing, bytes in
    result.append((object, backing, bytes))
  }
  return result
}

private func memoryInfo(_ memory: borrowing MemoryComposition, _ koid: UInt64) -> [UInt8]? {
  var bytes = [UInt8](repeating: 0, count: 48)
  let ok = bytes.withUnsafeMutableBufferPointer { memory.writeMemoryInfo(koid, into: $0) }
  return ok ? bytes : nil
}

final class MemoryCallTests: XCTestCase {
  private func invoke(
    _ provider: inout MemorySyncCalls<MockMemoryContext>, _ number: UInt64, _ args: [UInt64]
  ) -> CallResult {
    args.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
  }

  func testBindingExhaustionDoesNotPublishCreateOrSliceHandles() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext(), let table = context.tablePtr else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let parent = invoke(&provider, TarwinCall.memoryCreate, [4096, 0])
    XCTAssertEqual(parent.status, 0)
    for index in 0..<15 {
      // Capacity filler never dereferences these handles, but each fresh
      // binding still carries a distinct object identity as production does.
      let unusedObject = MemoryObjectHandle(slot: -1 - index, generation: 0)
      XCTAssertTrue(context.memory.bind(
        koid: 1_000 + UInt64(index), object: unusedObject, options: 0))
    }
    for _ in 0..<20 {
      XCTAssertEqual(invoke(&provider, TarwinCall.memoryCreate, [4096, 0]).status, syscallStatus(32, 1))
      XCTAssertEqual(table.pointee.count, 1)
      XCTAssertEqual(
        invoke(&provider, TarwinCall.memorySlice, [parent.first, 0, 4096, 0]).status,
        syscallStatus(32, 1))
      XCTAssertEqual(table.pointee.count, 1)
    }
    // The failed slices never acquired shared-window references.
    guard let parentKoid = context.koidByHandle[parent.first],
      let parentObject = context.memory.object(forKoid: parentKoid)
    else {
      XCTFail("parent")
      return
    }
    XCTAssertTrue(context.memory.objects.destroy(parentObject))
  }

  func testCompositionIndexesStayProbeBoundedAtScale() {
    var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 2)
    var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 2)
    var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 2)
    var bindingSlots = [MemoryComposition.Binding](repeating: MemoryComposition.Binding(), count: 128)
    var internalSlots = [MemoryComposition.InternalObject](
      repeating: MemoryComposition.InternalObject(), count: 96)
    let backing = UnsafeMutableRawPointer.allocate(byteCount: 8192, alignment: 4096)
    defer { backing.deallocate() }
    let memoryIndex = UnsafeMutablePointer<MemoryObjectSpaceIndex>.allocate(capacity: 1)
    memoryIndex.initialize(to: MemoryObjectSpaceIndex())
    defer { memoryIndex.deallocate() }

    objectSlots.withUnsafeMutableBufferPointer { objects in
      entrySlots.withUnsafeMutableBufferPointer { entries in
        pageSlots.withUnsafeMutableBufferPointer { pages in
          bindingSlots.withUnsafeMutableBufferPointer { bindings in
            internalSlots.withUnsafeMutableBufferPointer { internals in
              let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 8192)
              guard let objectSpace = MemoryObjectSpace(
                objects: objects, entries: entries, pages: pages, bytes: bytes,
                index: memoryIndex, pageCapacity: 1, pageSize: 4096)
              else {
                XCTFail("object space")
                return
              }
              var memory = MemoryComposition(
                objects: objectSpace, bindings: bindings, internalObjects: internals)

              var bound: [(UInt64, MemoryObjectHandle)] = []
              for index in 0..<96 {
                let koid = UInt64(0x1000 + index * 17)
                let object = MemoryObjectHandle(slot: -1 - index, generation: UInt64(index + 1))
                XCTAssertTrue(memory.bind(koid: koid, object: object, options: 0))
                bound.append((koid, object))
              }
              var maxKoidProbes = 0
              var maxObjectProbes = 0
              for (koid, object) in bound {
                XCTAssertEqual(memory.object(forKoid: koid), object)
                XCTAssertEqual(memory.koid(forObject: object), koid)
                maxKoidProbes = max(maxKoidProbes, memory.bindingKoidLookupProbeCount(koid))
                maxObjectProbes = max(maxObjectProbes, memory.bindingObjectLookupProbeCount(object))
              }
              XCTAssertLessThanOrEqual(maxKoidProbes, 4)
              XCTAssertLessThanOrEqual(maxObjectProbes, 4)
              XCTAssertFalse(memory.bind(koid: bound[0].0, object: bound[1].1, options: 0))
              XCTAssertFalse(memory.bind(koid: 0x7777, object: bound[0].1, options: 0))

              for (koid, _) in bound { memory.retireBinding(koid) }
              var destroyed = 0
              memory.reclaimRetiredBindings { _ in
                destroyed += 1
                return true
              }
              XCTAssertEqual(destroyed, bound.count)
              for (koid, object) in bound {
                XCTAssertNil(memory.object(forKoid: koid))
                XCTAssertNil(memory.koid(forObject: object))
              }
              // Every reclaimed record returned to the intrusive free list.
              for index in 0..<96 {
                let object = MemoryObjectHandle(slot: -10_000 - index, generation: 1)
                XCTAssertTrue(memory.bind(
                  koid: UInt64(0x20_000 + index), object: object, options: 0))
              }

              var internalHandles: [MemoryObjectHandle] = []
              for index in 0..<72 {
                let object = MemoryObjectHandle(slot: -20_000 - index, generation: UInt64(index + 1))
                XCTAssertTrue(memory.addInternalObject(
                  object, backing: nil, queryKoid: UInt64(index + 1), mappedBytes: 4096))
                internalHandles.append(object)
              }
              XCTAssertEqual(memory.internalObjectCount(), 72)
              var maxInternalProbes = 0
              for object in internalHandles {
                XCTAssertTrue(memory.isInternalObject(object))
                maxInternalProbes = max(maxInternalProbes, memory.internalObjectLookupProbeCount(object))
              }
              XCTAssertLessThanOrEqual(maxInternalProbes, 4)
              XCTAssertFalse(memory.addInternalObject(
                internalHandles[0], backing: nil, queryKoid: 999, mappedBytes: 4096))

              for object in internalHandles.prefix(24) {
                memory.noteInternalUnmapped(object, bytes: 4096)
              }
              var cleanupObjects: [MemoryObjectHandle] = []
              memory.forEachInternalCleanupCandidate { object, _ in
                cleanupObjects.append(object)
              }
              for object in cleanupObjects { memory.clearInternalObject(object) }
              XCTAssertEqual(cleanupObjects.count, 24)
              XCTAssertEqual(memory.internalObjectCount(), 48)
              XCTAssertTrue(memory.hasInternalObjectSlots(48))
              XCTAssertFalse(memory.hasInternalObjectSlots(49))
            }
          }
        }
      }
    }
  }

  func testInvalidMintIdentityRollsBackCreateAndSliceHandles() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext(), let table = context.tablePtr else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let parent = invoke(&provider, TarwinCall.memoryCreate, [4096, 0])
    XCTAssertEqual(parent.status, 0)
    context.returnInvalidMintedKoid = true
    for _ in 0..<20 {
      XCTAssertEqual(invoke(&provider, TarwinCall.memoryCreate, [4096, 0]).status, syscallStatus(90, 1))
      XCTAssertEqual(table.pointee.count, 1)
      XCTAssertEqual(
        invoke(&provider, TarwinCall.memorySlice, [parent.first, 0, 4096, 0]).status,
        syscallStatus(90, 1))
      XCTAssertEqual(table.pointee.count, 1)
    }
    guard let koid = context.koidByHandle[parent.first],
      let object = context.memory.object(forKoid: koid)
    else {
      XCTFail("parent")
      return
    }
    XCTAssertTrue(context.memory.objects.destroy(object))
  }

  func testFailedUnpublishedSliceDestructionIsRetried() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext(), let table = context.tablePtr else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let parent = invoke(&provider, TarwinCall.memoryCreate, [4096, 0])
    XCTAssertEqual(parent.status, 0)
    context.returnInvalidMintedKoid = true
    context.destroyFailuresRemaining = 1
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memorySlice, [parent.first, 0, 4096, 0]).status,
      syscallStatus(90, 1))
    XCTAssertEqual(table.pointee.count, 1)
    guard let child = context.destroyedObjects.last,
      let koid = context.koidByHandle[parent.first],
      let parentObject = context.memory.object(forKoid: koid)
    else {
      XCTFail("objects")
      return
    }
    XCTAssertNotNil(context.memory.objects.info(child))
    XCTAssertFalse(context.memory.objects.destroy(parentObject))
    context.returnInvalidMintedKoid = false
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryCreate, [4096, 0]).status, 0)
    XCTAssertNil(context.memory.objects.info(child))
    XCTAssertTrue(context.memory.objects.destroy(parentObject))
  }

  func testZeroLengthCopiesCheckHandleRightsAndObjectBounds() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext(), let table = context.tablePtr else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let parent = invoke(&provider, TarwinCall.memoryCreate, [4096, 0])
    XCTAssertEqual(parent.status, 0)
    for call in [TarwinCall.memoryRead, TarwinCall.memoryWrite] {
      XCTAssertEqual(invoke(&provider, call, [parent.first, 0, 0, 0]).status, 0)
      XCTAssertEqual(invoke(&provider, call, [parent.first, 4096, UInt64.max, 0]).status, 0)
      XCTAssertEqual(invoke(&provider, call, [parent.first, 4097, 0, 0]).status, syscallStatus(6, 1))
      XCTAssertEqual(invoke(&provider, call, [0, 0, 0, 0]).status, syscallStatus(2, 1))
    }
    guard case .installed(let readOnly) = table.pointee.derive(
      parent.first, rights: TarwinRights.read, duplicate: true)
    else {
      XCTFail("narrowed handle")
      return
    }
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryWrite, [readOnly, 0, 0, 0]).status,
      syscallStatus(4, 1))
    XCTAssertTrue(context.flatMemoryBox.bytes.isEmpty)
  }

  func testSlicesCannotAmplifyParentHandleRights() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext(), let table = context.tablePtr else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let parent = invoke(&provider, TarwinCall.memoryCreate, [4096, 0])
    XCTAssertEqual(parent.status, 0)
    context.flatMemoryBox.bytes[0x100] = 0x5a
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryWrite, [parent.first, 0, 0x100, 1]).status, 0)
    let readRights = TarwinRights.duplicate | TarwinRights.read | TarwinRights.map
    guard case .installed(let readOnly) = table.pointee.derive(
      parent.first, rights: readRights, duplicate: true),
      case .installed(let duplicateOnly) = table.pointee.derive(
        parent.first, rights: TarwinRights.duplicate, duplicate: true)
    else {
      XCTFail("narrowed handles")
      return
    }
    for option: UInt64 in [0, 1] {
      let readable = invoke(&provider, TarwinCall.memorySlice, [readOnly, 0, 4096, option])
      XCTAssertEqual(readable.status, 0)
      XCTAssertEqual(invoke(&provider, TarwinCall.memoryRead, [readable.first, 0, 0x200, 1]).status, 0)
      XCTAssertEqual(context.flatMemoryBox.bytes[0x200], 0x5a)
      XCTAssertEqual(
        invoke(&provider, TarwinCall.memoryWrite, [readable.first, 0, 0x100, 1]).status,
        syscallStatus(4, 1))
      let opaque = invoke(&provider, TarwinCall.memorySlice, [duplicateOnly, 0, 4096, option])
      XCTAssertEqual(opaque.status, 0)
      XCTAssertEqual(
        invoke(&provider, TarwinCall.memoryRead, [opaque.first, 0, 0x200, 1]).status,
        syscallStatus(4, 1))
      XCTAssertEqual(
        invoke(&provider, TarwinCall.memoryMap, [opaque.first, 0, 4096, 0, 0, UInt64(1) << 43]).status,
        syscallStatus(4, 1))
    }
  }

  func testMapValidatesSourceBeforePlacementFailure() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext(), let table = context.tablePtr else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let page: UInt64 = 4096
    let parent = invoke(&provider, TarwinCall.memoryCreate, [page, 0])
    XCTAssertEqual(parent.status, 0)
    guard case .installed(let noMap) = table.pointee.derive(
      parent.first, rights: TarwinRights.read, duplicate: true),
      let backing = MemoryFileBacking(object: 77, size: page),
      let file = context.mintFile(backing: backing, rights: TarwinRights.map | TarwinRights.read)
    else {
      XCTFail("handles")
      return
    }
    let impossibleHint = UInt64.max - (page - 1)
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryMap, [0, 0, page, 1, 0, impossibleHint]).status,
      syscallStatus(2, 1))
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryMap, [noMap, 0, page, 1, 0, impossibleHint]).status,
      syscallStatus(4, 1))
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryMap, [parent.first, page, page, 1, 0, impossibleHint]).status,
      syscallStatus(6, 1))
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryMap, [file, page, page, 1, 0, impossibleHint]).status,
      syscallStatus(6, 1))
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryMap, [file, 0, page, 1, 0, impossibleHint]).status,
      syscallStatus(30, 1))
    XCTAssertEqual(context.acquiredBackings, [backing, backing])
    XCTAssertEqual(context.releasedBackings, [backing, backing])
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
    context.entitlements = TarwinEntitlement.networkClient
    let networkOnlyContiguous = invoke(&provider, TarwinCall.memoryCreate, [4096, 2])
    XCTAssertEqual(networkOnlyContiguous.status, syscallStatus(5, 1))
    context.entitlements = TarwinEntitlement.validMask
    let contiguous = invoke(&provider, TarwinCall.memoryCreate, [8192, 2])
    XCTAssertEqual(contiguous.status, 0)
    XCTAssertNotEqual(contiguous.first, 0)
    let discardableStorage = HarnessStorage()
    guard let discardableContext = discardableStorage.makeContext() else {
      XCTFail("discardable context")
      return
    }
    var discardableProvider = MemorySyncCalls(discardableContext)
    let discardableContiguous = invoke(&discardableProvider, TarwinCall.memoryCreate, [4096, 2 | 8])
    XCTAssertEqual(discardableContiguous.status, 0)
    XCTAssertEqual(invoke(&discardableProvider, TarwinCall.memoryLock, [discardableContiguous.first]).status, 0)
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

  /// A Memory write is the writing thread's first touch of demand-zero
  /// backing. The provider must carry that node evidence through the whole
  /// decoded call, including the object-space allocation several layers below
  /// it, and restore the placement hint when the call returns.
  func testMemoryWriteBackingUsesCallersFirstTouchMemoryNode() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext(memoryNodes: true) else {
      XCTFail("context")
      return
    }
    context.firstTouchNode = 1
    var provider = MemorySyncCalls(context)
    let created = invoke(&provider, TarwinCall.memoryCreate, [4096, 0])
    XCTAssertEqual(created.status, 0)
    context.flatMemoryBox.bytes[0x100] = 0x5a
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryWrite, [created.first, 0, 0x100, 1]).status, 0)
    guard let koid = context.koidByHandle[created.first],
      let object = context.memory.object(forKoid: koid),
      case .frame(let frame)? = context.memory.objects.translationFrame(object, page: 0)?.location
    else {
      XCTFail("written backing is not resident")
      return
    }
    XCTAssertEqual(context.memory.objects.frameMemoryNode(frame), 1)
    XCTAssertEqual(context.memoryIndexPtr!.pointee.allocationNode, -1)
  }

  /// The decoded Memory.commit operation is itself first touch by the
  /// committing thread. Its backing allocation is several layers below the
  /// switch, so this specifically exercises the whole-call scope rather than
  /// an allocation-site parameter.
  func testMemoryCommitBackingUsesCallersFirstTouchMemoryNode() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext(memoryNodes: true) else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let created = invoke(&provider, TarwinCall.memoryCreate, [4096, 0])
    XCTAssertEqual(created.status, 0)
    let base = UInt64(1) << 43
    let mapped = invoke(
      &provider, TarwinCall.memoryMap,
      [created.first, 0, 4096, 3, 0, base])
    XCTAssertEqual(mapped.status, 0)
    XCTAssertEqual(mapped.first, base)
    context.firstTouchNode = 1
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryCommit, [base, 4096]).status, 0)
    guard let koid = context.koidByHandle[created.first],
      let object = context.memory.object(forKoid: koid),
      case .frame(let frame)? = context.memory.objects.translationFrame(object, page: 0)?.location
    else {
      XCTFail("committed backing is not resident")
      return
    }
    XCTAssertEqual(context.memory.objects.frameMemoryNode(frame), 1)
    XCTAssertEqual(context.memoryIndexPtr!.pointee.allocationNode, -1)
  }

  /// Kernel-initiated commit of a live caller range uses the same placement
  /// evidence as the synchronous Memory.commit call: backing is being
  /// materialized for that caller's thread, not for an unrelated kernel
  /// control path.
  func testCommitRangeInCallerBackingUsesCallersFirstTouchMemoryNode() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext(memoryNodes: true) else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let created = invoke(&provider, TarwinCall.memoryCreate, [4096, 0])
    XCTAssertEqual(created.status, 0)
    let base = UInt64(1) << 43
    let mapped = invoke(
      &provider, TarwinCall.memoryMap,
      [created.first, 0, 4096, 3, 0, base])
    XCTAssertEqual(mapped.status, 0)
    XCTAssertEqual(mapped.first, base)
    context.firstTouchNode = 1
    XCTAssertTrue(provider.commitRangeInCaller(base: base, length: 4096))
    guard let koid = context.koidByHandle[created.first],
      let object = context.memory.object(forKoid: koid),
      case .frame(let frame)? = context.memory.objects.translationFrame(object, page: 0)?.location
    else {
      XCTFail("committed backing is not resident")
      return
    }
    XCTAssertEqual(context.memory.objects.frameMemoryNode(frame), 1)
    XCTAssertEqual(context.memoryIndexPtr!.pointee.allocationNode, -1)
  }

  func testLargeObjectCopiesCrossFixedChunksWithoutReshaping() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let created = invoke(&provider, TarwinCall.memoryCreate, [4 * 4096, 0])
    XCTAssertEqual(created.status, 0)
    let handle = created.first
    let source = UInt64(0x10000)
    let destination = UInt64(0x20000)
    let length = UInt64(10253)
    for i in 0..<length {
      context.flatMemoryBox.bytes[source + i] = UInt8((i * 37 + 11) & 0xff)
    }
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryWrite, [handle, 17, source, length]).status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryRead, [handle, 17, destination, length]).status, 0)
    for i in 0..<length {
      XCTAssertEqual(
        context.flatMemoryBox.bytes[destination + i], UInt8((i * 37 + 11) & 0xff),
        "byte \(i)")
    }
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
    // Query the mapping: 56-byte struct copied out. No page is physically
    // backed before commit; committing two pages reports exactly those bytes
    // for the whole mapping, and decommitting one lowers the count again.
    let queried = invoke(&provider, TarwinCall.memoryQuery, [floor, 0x300, 56])
    XCTAssertEqual(queried.status, 0)
    context.flatMemoryBox.bytes[0x438] = 0xa5
    let bigger = invoke(&provider, TarwinCall.memoryQuery, [floor, 0x400, 64])
    XCTAssertEqual(bigger.status, 0)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x438], 0xa5)
    context.flatMemoryBox.bytes[0x500] = 0xa5
    let tooSmall = invoke(&provider, TarwinCall.memoryQuery, [floor, 0x500, 55])
    XCTAssertEqual(tooSmall.status, syscallStatus(7, 1))
    XCTAssertEqual(tooSmall.detail, 56)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x500], 0xa5)
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryQuery, [floor, UInt64.max, 56]).status,
      syscallStatus(1, 1))
    var base: UInt64 = 0
    var committedBytes: UInt64 = 0
    for i in 0..<8 {
      base |= UInt64(context.flatMemoryBox.bytes[0x300 + UInt64(i)] ?? 0) << UInt64(8 * i)
      committedBytes |= UInt64(context.flatMemoryBox.bytes[0x300 + 40 + UInt64(i)] ?? 0) << UInt64(8 * i)
    }
    XCTAssertEqual(base, floor)
    XCTAssertEqual(committedBytes, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryCommit, [floor, 2 * 4096]).status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryQuery, [floor, 0x300, 56]).status, 0)
    committedBytes = 0
    for i in 0..<8 {
      committedBytes |= UInt64(context.flatMemoryBox.bytes[0x300 + 40 + UInt64(i)] ?? 0) << UInt64(8 * i)
    }
    XCTAssertEqual(committedBytes, 8192)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryDecommit, [floor, 4096]).status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryQuery, [floor, 0x300, 56]).status, 0)
    committedBytes = 0
    for i in 0..<8 {
      committedBytes |= UInt64(context.flatMemoryBox.bytes[0x300 + 40 + UInt64(i)] ?? 0) << UInt64(8 * i)
    }
    XCTAssertEqual(committedBytes, 4096)
    // Write+Execute is rejected outright in protect as it is in map.
    let wxProtect = invoke(&provider, TarwinCall.memoryProtect, [floor, 4096, 7])
    XCTAssertEqual(wxProtect.status, syscallStatus(5, 1))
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
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryQuery, [fixedBase, 0x300, 56]).status, 0)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x314], 1)
  }

  /// §13.9 (MM-191): a mapping or reservation the caller gives no address
  /// for is placed by the kernel's draw, inside the ordinary mapping region.
  func testPlacementWithoutAnAddressFollowsTheKernelDraw() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let page = UInt64(context.memory.objects.pageSize)
    let created = invoke(&provider, TarwinCall.memoryCreate, [4 * page, 0])
    XCTAssertEqual(created.status, 0)
    let handle = created.first
    func inOrdinaryRegion(_ base: UInt64, _ length: UInt64) -> Bool {
      userRegion(base, length: length, pageSize: page, userBits: 47) == 2
    }

    // Without a generator the call fails; nothing is placed predictably.
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryMap, [handle, 0, page, 1, 0, 0]).status,
      syscallStatus(30, 1))
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryReserve, [page, page, 0]).status, syscallStatus(30, 1))

    // Two draws place two mappings at two different addresses, each where
    // its draw points; a repeated draw never lands on a live mapping.
    context.placementDraws = [5, 0x1234_5678, 5]
    let first = invoke(&provider, TarwinCall.memoryMap, [handle, 0, page, 1, 0, 0])
    let second = invoke(&provider, TarwinCall.memoryMap, [handle, 0, page, 1, 0, 0])
    let repeated = invoke(&provider, TarwinCall.memoryMap, [handle, 0, page, 1, 0, 0])
    XCTAssertEqual(first.status, 0)
    XCTAssertEqual(second.status, 0)
    XCTAssertEqual(repeated.status, 0)
    XCTAssertTrue(inOrdinaryRegion(first.first, page))
    XCTAssertTrue(inOrdinaryRegion(second.first, page))
    XCTAssertEqual(second.first - first.first, (0x1234_5678 - 5) * page)
    XCTAssertEqual(repeated.first, first.first + page)
    XCTAssertTrue(context.placementDraws.isEmpty)

    // The draw is reduced to the entropy of the region, so every draw lands
    // inside it, and draws that differ only above that entropy coincide.
    context.placementDraws = [UInt64.max]
    let highest = invoke(&provider, TarwinCall.memoryMap, [handle, 0, 4 * page, 1, 0, 0])
    XCTAssertEqual(highest.status, 0)
    XCTAssertTrue(inOrdinaryRegion(highest.first, 4 * page))
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnmap, [highest.first, 4 * page]).status, 0)
    context.placementDraws = [UInt64.max >> 7]
    let again = invoke(&provider, TarwinCall.memoryMap, [handle, 0, 4 * page, 1, 0, 0])
    XCTAssertEqual(again.first, highest.first)

    // Guards are placed with the mapping: the address returned is the
    // mapping's, one guard above the drawn point.
    context.placementDraws = [77]
    let guarded = invoke(
      &provider, TarwinCall.memoryMap,
      [handle, 0, page, 3, MemoryCallConstants.mapGuardBelow | MemoryCallConstants.mapGuardAbove, 0])
    XCTAssertEqual(guarded.status, 0)
    XCTAssertEqual(guarded.first, first.first + (77 - 5) * page + page)

    // A reservation is drawn the same way and keeps its alignment; a map at
    // a fixed address inside it succeeds.
    let alignment = 64 * page
    context.placementDraws = [1000]
    let reserved = invoke(&provider, TarwinCall.memoryReserve, [8 * page, alignment, 0])
    XCTAssertEqual(reserved.status, 0)
    XCTAssertEqual(reserved.first % alignment, 0)
    XCTAssertTrue(inOrdinaryRegion(reserved.first, 8 * page))
    let drawn = first.first + (1000 - 5) * page
    XCTAssertTrue(reserved.first >= drawn && reserved.first - drawn < alignment)
    let fixed = invoke(
      &provider, TarwinCall.memoryMap,
      [handle, 0, page, 1, MemoryCallConstants.mapFixed, reserved.first])
    XCTAssertEqual(fixed.status, 0)
    XCTAssertEqual(fixed.first, reserved.first)

    // An address the caller names is still the floor, and takes no draw.
    context.placementDraws = [9]
    let floor = UInt64(1) << 43
    let hinted = invoke(&provider, TarwinCall.memoryMap, [handle, 0, page, 1, 0, floor])
    XCTAssertEqual(hinted.first, floor)
    XCTAssertEqual(context.placementDraws.count, 1)
  }

  /// A nonzero hint is the lowest address the caller accepts, not permission
  /// to use another class of Appendix A.2 address space: mappings and
  /// reservations still belong to the ordinary region alone.
  func testHintedPlacementStaysInsideTheOrdinaryMappingRegion() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let page = UInt64(context.memory.objects.pageSize)
    let created = invoke(&provider, TarwinCall.memoryCreate, [page, 0])
    XCTAssertEqual(created.status, 0)

    // A floor in the image region can be satisfied by the first ordinary
    // address above it.
    let lowMap = invoke(
      &provider, TarwinCall.memoryMap, [created.first, 0, page, 1, 0, imageRegionBase])
    XCTAssertEqual(lowMap.status, 0)
    XCTAssertEqual(lowMap.first, ordinaryMappingRegionBase)
    XCTAssertEqual(
      userRegion(lowMap.first, length: page, pageSize: page, userBits: 47), 2)

    // The hint is the lowest byte accepted, not itself a required page
    // boundary: the first whole page at or after it is the floor.
    let unalignedMap = invoke(
      &provider, TarwinCall.memoryMap,
      [created.first, 0, page, 1, 0, ordinaryMappingRegionBase + page + 1])
    XCTAssertEqual(unalignedMap.status, 0)
    XCTAssertEqual(unalignedMap.first, ordinaryMappingRegionBase + 2 * page)

    // The GPU reservation and kernel shared pages are not backing store a
    // Memory call can take, whatever the caller's floor.
    let gpuHint = UInt64(1) << 46
    XCTAssertEqual(userRegion(gpuHint, length: page, pageSize: page, userBits: 47), 3)
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryMap, [created.first, 0, page, 1, 0, gpuHint]).status,
      syscallStatus(30, 1))
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryReserve, [page, page, gpuHint]).status,
      syscallStatus(30, 1))
    let sharedHint = (UInt64(1) << 47) - page
    XCTAssertEqual(userRegion(sharedHint, length: page, pageSize: page, userBits: 47), 4)
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryReserve, [page, page, sharedHint]).status,
      syscallStatus(30, 1))

    // The same floor rule applies to reservations below the ordinary region:
    // they are placed in it, at or after the floor, never in the image region.
    let lowReserve = invoke(&provider, TarwinCall.memoryReserve, [page, page, imageRegionBase])
    XCTAssertEqual(lowReserve.status, 0)
    XCTAssertGreaterThanOrEqual(lowReserve.first, ordinaryMappingRegionBase)
    XCTAssertEqual(
      userRegion(lowReserve.first, length: page, pageSize: page, userBits: 47), 2)
  }

  /// When nothing is free from the drawn point to the end of the region the
  /// mapping takes the first gap of the region instead of failing.
  func testPlacementWrapsToTheStartOfTheRegionWhenTheRestIsTaken() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let page = UInt64(context.memory.objects.pageSize)
    let created = invoke(&provider, TarwinCall.memoryCreate, [page, 0])
    XCTAssertEqual(created.status, 0)
    context.placementDraws = [4096]
    let probe = invoke(&provider, TarwinCall.memoryMap, [created.first, 0, page, 1, 0, 0])
    XCTAssertEqual(probe.status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnmap, [probe.first, page]).status, 0)
    // Reserve everything from the drawn point to the end of the region
    // (Appendix A.2).
    let length = ordinaryMappingRegionEnd - probe.first
    XCTAssertEqual(userRegion(probe.first, length: length, pageSize: page, userBits: 47), 2)
    XCTAssertEqual(userRegion(probe.first, length: length + page, pageSize: page, userBits: 47), 0)
    let rest = invoke(&provider, TarwinCall.memoryReserve, [length, page, probe.first])
    XCTAssertEqual(rest.status, 0)
    XCTAssertEqual(rest.first, probe.first)
    context.placementDraws = [4096]
    let wrapped = invoke(&provider, TarwinCall.memoryMap, [created.first, 0, page, 1, 0, 0])
    XCTAssertEqual(wrapped.status, 0)
    XCTAssertEqual(wrapped.first, probe.first - 4096 * page)
  }

  func testMappingInfoOptionsFollowSplitGuardEdges() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let page: UInt64 = 4096
    let floor: UInt64 = 1 << 43
    let memory = invoke(&provider, TarwinCall.memoryCreate, [3 * page, 0])
    XCTAssertEqual(memory.status, 0)
    let mapped = invoke(
      &provider, TarwinCall.memoryMap, [memory.first, 0, 3 * page, 3, 2 | 4 | 8 | 16, floor])
    XCTAssertEqual(mapped.status, 0)
    func queryOptions(_ address: UInt64) -> UInt32? {
      guard invoke(&provider, TarwinCall.memoryQuery, [address, 0x300, 56]).status == 0 else {
        return nil
      }
      var value: UInt32 = 0
      for i in 0..<4 {
        guard let byte = context.flatMemoryBox.bytes[0x314 + UInt64(i)] else { return nil }
        value |= UInt32(byte) << (8 * i)
      }
      return value
    }
    XCTAssertEqual(queryOptions(mapped.first), 30)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryProtect, [mapped.first + page, page, 1]).status, 0)
    XCTAssertEqual(queryOptions(mapped.first), 22)
    XCTAssertEqual(queryOptions(mapped.first + page), 18)
    XCTAssertEqual(queryOptions(mapped.first + 2 * page), 26)
  }

  func testDynamicMappingsPlaceGuardsOutsideMappingsAndReservations() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let page: UInt64 = 4096
    let floor: UInt64 = 1 << 43
    let memory = invoke(&provider, TarwinCall.memoryCreate, [page, 0])
    XCTAssertEqual(memory.status, 0)
    let reserved = invoke(&provider, TarwinCall.memoryReserve, [page, page, floor + 4 * page])
    XCTAssertEqual(reserved.status, 0)
    XCTAssertEqual(reserved.first, floor + 4 * page)
    guard let koid = context.koidByHandle[memory.first],
      let object = context.memory.object(forKoid: koid)
    else {
      XCTFail("memory binding")
      return
    }
    context.withCallerSpace { space in
      let overlappingGuard = space.map(
        space: context.memory.objects, object: object, objectOffset: 0, size: page,
        fixedBase: nil, dynamicBase: floor + 5 * page, protection: .read,
        writeRight: false, executeRight: false, guardBefore: page)
      XCTAssertNil(overlappingGuard)
      let overflow = space.map(
        space: context.memory.objects, object: object, objectOffset: 0, size: page,
        fixedBase: nil, dynamicBase: floor, protection: .read,
        writeRight: false, executeRight: false, guardBefore: UInt64.max - (page - 1))
      XCTAssertNil(overflow)
    }

    let first = invoke(
      &provider, TarwinCall.memoryMap, [memory.first, 0, page, 3, 4 | 8, floor])
    XCTAssertEqual(first.status, 0)
    XCTAssertEqual(first.first, floor + page)
    let second = invoke(
      &provider, TarwinCall.memoryMap, [memory.first, 0, page, 3, 4 | 8, floor])
    XCTAssertEqual(second.status, 0)
    XCTAssertEqual(second.first, floor + 6 * page)
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryQuery, [floor, 0x300, 56]).status,
      syscallStatus(20, 1))
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryQuery, [floor + 4 * page, 0x300, 56]).status, 0)

    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnmap, [first.first, page]).status, 0)
    let reused = invoke(
      &provider, TarwinCall.memoryMap, [memory.first, 0, page, 3, 4 | 8, floor])
    XCTAssertEqual(reused.status, 0)
    XCTAssertEqual(reused.first, first.first)
  }

  func testReserveUsesExactAlignedGaps() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    let page: UInt64 = 4096
    let base = UInt64(1) << 43
    context.withCallerSpace { space in
      XCTAssertTrue(space.reserve(base: base + page, size: page))
      XCTAssertTrue(space.reserve(base: base + 3 * page, size: page))
    }
    var provider = MemorySyncCalls(context)
    let first = invoke(&provider, TarwinCall.memoryReserve, [page, 2 * page, base])
    let second = invoke(&provider, TarwinCall.memoryReserve, [page, 2 * page, base])
    XCTAssertEqual(first.status, 0)
    XCTAssertEqual(first.first, base)
    XCTAssertEqual(second.status, 0)
    XCTAssertEqual(second.first, base + 2 * page)
    context.withCallerSpace { space in
      XCTAssertEqual(space.queryReservation(base)?.size, page)
      XCTAssertEqual(space.queryReservation(base + 2 * page)?.size, page)
      XCTAssertEqual(space.queryReservation(base + 3 * page)?.size, page)
      XCTAssertEqual(
        space.firstFit(
          size: page, floor: base + 4 * page, guardBefore: page, guardAfter: page, alignment: 4 * page),
        base + 8 * page)
    }
  }

  func testUnmapReleasesOnlyCoveredReservationAndCountsMappingsBehindGaps() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let page: UInt64 = 4096
    let source = invoke(&provider, TarwinCall.memoryCreate, [page, 0])
    let reservation = invoke(&provider, TarwinCall.memoryReserve, [6 * page, page, UInt64(1) << 43])
    XCTAssertEqual(source.status, 0)
    XCTAssertEqual(reservation.status, 0)
    let base = reservation.first
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryMap, [source.first, 0, page, 3, 1, base + 2 * page]).status, 0)
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryMap, [source.first, 0, page, 3, 3, base + 3 * page]).status, 0)
    guard let koid = context.koidByHandle[source.first] else {
      XCTFail("source")
      return
    }
    XCTAssertTrue(context.memory.hasMappings(koid))
    XCTAssertEqual(internalObjectStates(context.memory).count, 1)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnmap, [base + page, 3 * page]).status, 0)
    XCTAssertFalse(context.memory.hasMappings(koid))
    XCTAssertTrue(internalObjectStates(context.memory).isEmpty)
    context.withCallerSpace { space in
      let left = space.queryReservation(base)
      let right = space.queryReservation(base + 4 * page)
      XCTAssertEqual(left?.base, base)
      XCTAssertEqual(left?.size, page)
      XCTAssertEqual(right?.base, base + 4 * page)
      XCTAssertEqual(right?.size, 2 * page)
      XCTAssertNil(space.queryReservation(base + page))
      XCTAssertNil(space.queryMapping(base + 2 * page))
      XCTAssertNil(space.queryMapping(base + 3 * page))
    }
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryMap, [source.first, 0, page, 1, 1, base]).status, 0)
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryMap, [source.first, 0, page, 1, 1, base + 4 * page]).status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnmap, [base + 4 * page, page]).status, 0)
    context.withCallerSpace { space in
      XCTAssertNil(space.queryReservation(base + 4 * page))
      XCTAssertEqual(space.queryReservation(base + 5 * page)?.size, page)
    }
    let other = invoke(
      &provider, TarwinCall.memoryReserve, [3 * page, page, base + 16 * page])
    XCTAssertEqual(other.status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnmap, [other.first + 2 * page, page]).status, 0)
    context.withCallerSpace { space in
      XCTAssertEqual(space.queryReservation(other.first)?.size, 2 * page)
      XCTAssertNil(space.queryReservation(other.first + 2 * page))
    }
  }

  func testUnmapReservationSplitExhaustionLeavesEverythingUnchanged() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let page: UInt64 = 4096
    let base = UInt64(1) << 43
    let source = invoke(&provider, TarwinCall.memoryCreate, [page, 0])
    XCTAssertEqual(source.status, 0)
    context.withCallerSpace { space in
      XCTAssertTrue(space.reserve(base: base, size: 4 * page))
      for index in 0..<3 {
        XCTAssertTrue(space.reserve(base: base + UInt64(8 + index) * page, size: page))
      }
    }
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryMap, [source.first, 0, page, 3, 1, base + page]).status, 0)
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryUnmap, [base + page, page]).status,
      syscallStatus(1, 1))
    context.withCallerSpace { space in
      XCTAssertEqual(space.queryReservation(base)?.size, 4 * page)
      XCTAssertNotNil(space.queryMapping(base + page))
    }
    guard let koid = context.koidByHandle[source.first] else {
      XCTFail("source")
      return
    }
    XCTAssertTrue(context.memory.hasMappings(koid))
  }

  func testUnmapMappingSplitExhaustionPreservesReservation() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let page: UInt64 = 4096
    let floor = UInt64(1) << 43
    let source = invoke(&provider, TarwinCall.memoryCreate, [3 * page, 0])
    let reservation = invoke(&provider, TarwinCall.memoryReserve, [3 * page, page, floor])
    XCTAssertEqual(source.status, 0)
    XCTAssertEqual(reservation.status, 0)
    let base = reservation.first
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryMap, [source.first, 0, 3 * page, 1, 1, base]).status, 0)
    var dynamicBases: [UInt64] = []
    for index in 0..<14 {
      let mapping = invoke(
        &provider, TarwinCall.memoryMap,
        [source.first, 0, page, 1, 0, base + UInt64(16 + index) * page])
      XCTAssertEqual(mapping.status, 0)
      dynamicBases.append(mapping.first)
    }
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryProtect, [base + page, page, 3]).status,
      syscallStatus(30, 1))
    XCTAssertEqual(context.withCallerSpace { $0.queryMapping(base + page)?.protection }, .read)
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryUnmap, [base + page, page]).status,
      syscallStatus(1, 1))
    context.withCallerSpace { space in
      XCTAssertEqual(space.queryReservation(base)?.size, 3 * page)
      XCTAssertEqual(space.queryMapping(base + page)?.size, 3 * page)
    }
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnmap, [dynamicBases[0], page]).status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnmap, [base + page, page]).status, 0)
    context.withCallerSpace { space in
      XCTAssertNil(space.queryReservation(base + page))
      XCTAssertNil(space.queryMapping(base + page))
      XCTAssertEqual(space.queryMapping(base)?.size, page)
      XCTAssertEqual(space.queryMapping(base + 2 * page)?.size, page)
    }
  }

  func testOverflowingMemoryRangesAreRejected() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let page: UInt64 = 4096
    let lastPage = UInt64.max - (page - 1)
    for number in [TarwinCall.memoryCommit, TarwinCall.memoryDecommit] {
      XCTAssertEqual(invoke(&provider, number, [lastPage, page]).status, syscallStatus(1, 1))
    }
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryReserve, [page, page, UInt64.max]).status,
      syscallStatus(1, 1))
    // A huge but well-formed alignment cannot be satisfied in the ordinary
    // user region. Rounding the drawn start toward it must fail as resource
    // exhaustion, never trap in overflowing arithmetic.
    context.placementDraws = [0]
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryReserve, [page, UInt64(1) << 63, 0]).status,
      syscallStatus(30, 1))
    XCTAssertTrue(context.placementDraws.isEmpty)
  }

  func testRetiredBindingRetriesAfterPinIsReleased() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let created = invoke(&provider, TarwinCall.memoryCreate, [4096, 0])
    guard let koid = context.koidByHandle[created.first],
      let object = context.memory.object(forKoid: koid)
    else {
      XCTFail("memory binding")
      return
    }
    XCTAssertTrue(context.memory.objects.pin(object, pageRange: 0..<1))
    context.memory.retireBinding(koid)
    context.memory.reclaimRetiredBindings { context.destroyMemoryObject($0) }
    XCTAssertNotNil(context.memory.object(forKoid: koid))
    XCTAssertTrue(context.memory.objects.unpin(object, pageRange: 0..<1))
    context.memory.reclaimRetiredBindings { context.destroyMemoryObject($0) }
    XCTAssertNil(context.memory.object(forKoid: koid))
  }

  func testCommitRestoresDiscardedContiguousBackingAsOneRun() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let page: UInt64 = 4096
    let base = UInt64(1) << 43
    let memory = invoke(&provider, TarwinCall.memoryCreate, [2 * page, 2 | 8])
    XCTAssertEqual(memory.status, 0)
    guard let koid = context.koidByHandle[memory.first],
      let object = context.memory.object(forKoid: koid),
      let snapshot = context.memory.objects.clone(object)
    else {
      XCTFail("contiguous object and snapshot")
      return
    }
    let mapped = invoke(&provider, TarwinCall.memoryMap, [memory.first, 0, 2 * page, 1, 0, base])
    XCTAssertEqual(mapped.status, 0)
    XCTAssertEqual(context.memory.objects.discardVolatile(object), 2)
    // The snapshot still owns the only reserve run, so commit must not use
    // ordinary pages or leave behind partial backing.
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryCommit, [base, page]).status, syscallStatus(30, 1))
    XCTAssertEqual(context.memory.objects.committedBytes(object, pageRange: 0..<2), 0)
    XCTAssertEqual(context.memory.objects.info(object)?.physicalBase, 0)
    XCTAssertTrue(context.memory.objects.destroy(snapshot))
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryCommit, [base, page]).status, 0)
    XCTAssertEqual(context.memory.objects.committedBytes(object, pageRange: 0..<2), 2 * page)
    XCTAssertEqual(context.memory.objects.info(object)?.physicalBase, 6 * page)
  }

  func testDiscardableLockReportsWholeObjectLoss() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let page: UInt64 = 4096
    let memory = invoke(&provider, TarwinCall.memoryCreate, [2 * page, 8])
    XCTAssertEqual(memory.status, 0)
    context.flatMemoryBox.bytes[0x100] = 0x5a
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryWrite, [memory.first, 0, 0x100, 1]).status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryWrite, [memory.first, page, 0x100, 1]).status, 0)
    guard let koid = context.koidByHandle[memory.first],
      let object = context.memory.object(forKoid: koid)
    else {
      XCTFail("object")
      return
    }
    XCTAssertTrue(context.memory.objects.pin(object, pageRange: 0..<1))
    XCTAssertEqual(context.memory.objects.discardVolatile(object), 0)
    let survived = invoke(&provider, TarwinCall.memoryLock, [memory.first])
    XCTAssertEqual(survived.status, 0)
    XCTAssertEqual(survived.first, 1)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryRead, [memory.first, page, 0x200, 1]).status, 0)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x200], 0x5a)
    XCTAssertTrue(context.memory.objects.unpin(object, pageRange: 0..<1))
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnlock, [memory.first]).status, 0)
    XCTAssertEqual(context.memory.objects.discardVolatile(object), 2)
    let lost = invoke(&provider, TarwinCall.memoryLock, [memory.first])
    XCTAssertEqual(lost.status, 0)
    XCTAssertEqual(lost.first, 0)
    for offset in [UInt64(0), page] {
      context.flatMemoryBox.bytes[0x200] = 0xff
      XCTAssertEqual(invoke(&provider, TarwinCall.memoryRead, [memory.first, offset, 0x200, 1]).status, 0)
      XCTAssertEqual(context.flatMemoryBox.bytes[0x200], 0)
    }
  }

  func testSealedDiscardableLockReportsEarlierLoss() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let memory = invoke(&provider, TarwinCall.memoryCreate, [4096, 8])
    XCTAssertEqual(memory.status, 0)
    context.flatMemoryBox.bytes[0x100] = 0x5a
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryWrite, [memory.first, 0, 0x100, 1]).status, 0)
    guard let koid = context.koidByHandle[memory.first],
      let object = context.memory.object(forKoid: koid)
    else {
      XCTFail("object")
      return
    }
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnlock, [memory.first]).status, 0)
    XCTAssertEqual(context.memory.objects.discardVolatile(object), 1)
    XCTAssertTrue(context.memory.objects.seal(object))
    let lost = invoke(&provider, TarwinCall.memoryLock, [memory.first])
    XCTAssertEqual(lost.status, 0)
    XCTAssertEqual(lost.first, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryRead, [memory.first, 0, 0x200, 1]).status, 0)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x200], 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnlock, [memory.first]).status, 0)
    XCTAssertEqual(context.memory.objects.discardVolatile(object), 0)
    let survived = invoke(&provider, TarwinCall.memoryLock, [memory.first])
    XCTAssertEqual(survived.status, 0)
    XCTAssertEqual(survived.first, 1)
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryWrite, [memory.first, 0, 0x100, 1]).status,
      syscallStatus(4, 1))
  }

  func testDecommitRequiresBackingWriteAuthority() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext(), let table = context.tablePtr else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let page: UInt64 = 4096
    let base = UInt64(1) << 43
    let memory = invoke(&provider, TarwinCall.memoryCreate, [page, 0])
    XCTAssertEqual(memory.status, 0)
    context.flatMemoryBox.bytes[0x100] = 0x5a
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryWrite, [memory.first, 0, 0x100, 1]).status, 0)
    guard case .installed(let readOnly) = table.pointee.derive(
      memory.first, rights: TarwinRights.map | TarwinRights.read, duplicate: true)
    else {
      XCTFail("read-only handle")
      return
    }
    let writableGrant = invoke(&provider, TarwinCall.memoryMap, [memory.first, 0, page, 1, 0, base])
    let readGrant = invoke(&provider, TarwinCall.memoryMap, [readOnly, 0, page, 1, 0, base + page])
    XCTAssertEqual(writableGrant.status, 0)
    XCTAssertEqual(readGrant.status, 0)
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryDecommit, [base, 2 * page]).status, syscallStatus(4, 1))
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryRead, [memory.first, 0, 0x200, 1]).status, 0)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x200], 0x5a)
    let privateMap = invoke(&provider, TarwinCall.memoryMap, [readOnly, 0, page, 1, 2, base + 4 * page])
    XCTAssertEqual(privateMap.status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryDecommit, [privateMap.first, page]).status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryRead, [memory.first, 0, 0x200, 1]).status, 0)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x200], 0x5a)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryDecommit, [writableGrant.first, page]).status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryRead, [memory.first, 0, 0x200, 1]).status, 0)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x200], 0)
  }

  func testBackingProvidersHandleMemoryObjectCalls() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let page: UInt64 = 4096
    let memory = invoke(&provider, TarwinCall.memoryCreate, [2 * page, 0])
    let mapping = invoke(
      &provider, TarwinCall.memoryMap, [memory.first, 0, 2 * page, 1, 0, UInt64(1) << 43])
    XCTAssertEqual(memory.status, 0)
    XCTAssertEqual(mapping.status, 0)
    guard let koid = context.koidByHandle[memory.first],
      let object = context.memory.object(forKoid: koid)
    else {
      XCTFail("object")
      return
    }
    let input = [UInt8](repeating: 0x61, count: Int(page))
    let written = input.withUnsafeBytes {
      context.memory.objects.write(object, offset: 0, from: $0)
    }
    XCTAssertTrue(written)
    var poolBytes = [UInt8](repeating: 0, count: Int(page))
    var slots = [CompressedSlot](repeating: CompressedSlot(), count: 4)
    var scratchBytes = [UInt8](repeating: 0, count: Int(page))
    poolBytes.withUnsafeMutableBufferPointer { poolStorage in
      slots.withUnsafeMutableBufferPointer { slotStorage in
        scratchBytes.withUnsafeMutableBufferPointer { scratch in
          guard let pool = CompressedSegment(identity: 99, storage: poolStorage, slots: slotStorage) else {
            XCTFail("pool")
            return
          }
          let poolPointer = UnsafeMutablePointer<CompressedSegment>.allocate(capacity: 1)
          poolPointer.initialize(to: consume pool)
          let swapSlots = UnsafeMutableBufferPointer<SwapSlot>.allocate(capacity: 1)
          swapSlots.initialize(repeating: SwapSlot())
          let ledgerPointer = UnsafeMutablePointer<SwapLedger>.allocate(capacity: 1)
          ledgerPointer.initialize(to: SwapLedger(slots: swapSlots))
          let keyBytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 32)
          let nonce = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 24)
          defer {
            context.commitAction = nil
            keyBytes.deallocate()
            nonce.deallocate()
            ledgerPointer.deinitialize(count: 1)
            ledgerPointer.deallocate()
            swapSlots.deinitialize()
            swapSlots.deallocate()
            poolPointer.deinitialize(count: 1)
            poolPointer.deallocate()
          }
          keyBytes.initialize(repeating: 0)
          guard let key = BootSwapKey(key: keyBytes) else {
            XCTFail("key")
            return
          }
          let keyPointer = UnsafeMutablePointer<BootSwapKey>.allocate(capacity: 1)
          keyPointer.initialize(to: consume key)
          defer {
            context.commitAction = nil
            context.readAction = nil
            context.writeAction = nil
            context.sliceAction = nil
            context.resizeAction = nil
            context.decommitAction = nil
            keyPointer.deinitialize(count: 1)
            keyPointer.deallocate()
          }
          var table = TestTable()
          XCTAssertTrue(context.memory.objects.compressPage(
            object, page: 0, tagged: false, scratch: scratch, pool: &poolPointer.pointee, table: &table))
          XCTAssertEqual(
            invoke(&provider, TarwinCall.memoryCommit, [mapping.first, 2 * page]).status,
            syscallStatus(30, 1))
          XCTAssertEqual(context.memory.objects.committedBytes(object, pageRange: 0..<2), 0)
          let frameScratch = scratch
          XCTAssertEqual(
            invoke(&provider, TarwinCall.memoryRead, [memory.first, 0, 0x200, 1]).status,
            syscallStatus(10, 1))
          context.flatMemoryBox.bytes[0x100] = 0x61
          XCTAssertEqual(
            invoke(&provider, TarwinCall.memoryWrite, [memory.first, 0, 0x100, 1]).status,
            syscallStatus(10, 1))
          context.readAction = { object, offset, output in
            context.memory.objects.read(
              object, offset: offset, into: output, frameScratch: frameScratch,
              compressedPool: &poolPointer.pointee, ledger: &ledgerPointer.pointee,
              key: keyPointer.pointee, swapInput: { _ in nil },
              compressedScratch: frameScratch, nonceScratch: nonce)
          }
          XCTAssertEqual(invoke(&provider, TarwinCall.memoryRead, [memory.first, 0, 0x200, 1]).status, 0)
          XCTAssertEqual(context.flatMemoryBox.bytes[0x200], 0x61)
          XCTAssertTrue(context.memory.objects.compressPage(
            object, page: 0, tagged: false, scratch: scratch, pool: &poolPointer.pointee, table: &table))
          context.writeAction = { object, offset, input in
            context.memory.objects.write(
              object, offset: offset, from: input, frameScratch: frameScratch,
              compressedPool: &poolPointer.pointee, ledger: &ledgerPointer.pointee,
              key: keyPointer.pointee, swapInput: { _ in nil },
              compressedScratch: frameScratch, nonceScratch: nonce)
          }
          context.flatMemoryBox.bytes[0x180] = 0x7e
          XCTAssertEqual(invoke(&provider, TarwinCall.memoryWrite, [memory.first, 0, 0x180, 1]).status, 0)
          XCTAssertTrue(context.memory.objects.compressPage(
            object, page: 0, tagged: false, scratch: scratch, pool: &poolPointer.pointee, table: &table))
          XCTAssertTrue(context.memory.objects.seal(object))
          XCTAssertEqual(
            invoke(&provider, TarwinCall.memoryWrite, [memory.first, 0, 0x180, 1]).status,
            syscallStatus(4, 1))
          XCTAssertEqual(
            invoke(&provider, TarwinCall.memorySlice, [memory.first, 0, page, 1]).status,
            syscallStatus(30, 1))
          context.sliceAction = { object, offset, count in
            context.memory.objects.sliceCopyOnWrite(
              object, offset: offset, count: count,
              compressedPool: &poolPointer.pointee, swapLedger: &ledgerPointer.pointee)
          }
          let slice = invoke(&provider, TarwinCall.memorySlice, [memory.first, 0, page, 1])
          XCTAssertEqual(slice.status, 0)
          XCTAssertEqual(invoke(&provider, TarwinCall.memoryRead, [slice.first, 0, 0x300, 1]).status, 0)
          XCTAssertEqual(context.flatMemoryBox.bytes[0x300], 0x7e)
          XCTAssertEqual(context.memory.objects.pageCompressed(object, page: 0), true)
          context.commitAction = { object, range in
            context.memory.objects.commit(
              object, pageRange: range, frameScratch: frameScratch,
              compressedPool: &poolPointer.pointee, ledger: &ledgerPointer.pointee,
              key: keyPointer.pointee, swapInput: { _ in nil },
              compressedScratch: frameScratch, nonceScratch: nonce)
          }
          XCTAssertEqual(invoke(&provider, TarwinCall.memoryCommit, [mapping.first, 2 * page]).status, 0)
          XCTAssertEqual(context.memory.objects.committedBytes(object, pageRange: 0..<2), 2 * page)
          XCTAssertEqual(invoke(&provider, TarwinCall.memoryRead, [memory.first, 0, 0x200, 1]).status, 0)
          XCTAssertEqual(context.flatMemoryBox.bytes[0x200], 0x7e)

          let resizable = invoke(&provider, TarwinCall.memoryCreate, [2 * page, 1])
          XCTAssertEqual(resizable.status, 0)
          guard let resizableKoid = context.koidByHandle[resizable.first],
            let resizableObject = context.memory.object(forKoid: resizableKoid)
          else {
            XCTFail("resizable object")
            return
          }
          let tailWritten = input.withUnsafeBytes {
            context.memory.objects.write(resizableObject, offset: Int(page), from: $0)
          }
          XCTAssertTrue(tailWritten)
          XCTAssertTrue(context.memory.objects.compressPage(
            resizableObject, page: 1, tagged: false, scratch: scratch,
            pool: &poolPointer.pointee, table: &table))
          XCTAssertEqual(
            invoke(&provider, TarwinCall.memoryResize, [resizable.first, page]).status,
            syscallStatus(30, 1))
          XCTAssertEqual(context.memory.objects.info(resizableObject)?.pages, 2)
          context.resizeAction = { object, count in
            context.memory.objects.resize(
              object, pages: count, compressedPool: &poolPointer.pointee,
              swapLedger: &ledgerPointer.pointee)
          }
          XCTAssertEqual(invoke(&provider, TarwinCall.memoryResize, [resizable.first, page]).status, 0)
          XCTAssertEqual(poolPointer.pointee.usedBytes, 0)
          XCTAssertEqual(invoke(&provider, TarwinCall.memoryResize, [resizable.first, 2 * page]).status, 0)
          XCTAssertEqual(invoke(&provider, TarwinCall.memoryRead, [resizable.first, page, 0x400, 1]).status, 0)
          XCTAssertEqual(context.flatMemoryBox.bytes[0x400], 0)
          let rewrittenTail = input.withUnsafeBytes {
            context.memory.objects.write(resizableObject, offset: Int(page), from: $0)
          }
          XCTAssertTrue(rewrittenTail)
          XCTAssertTrue(context.memory.objects.compressPage(
            resizableObject, page: 1, tagged: false, scratch: scratch,
            pool: &poolPointer.pointee, table: &table))
          let tailMapping = invoke(
            &provider, TarwinCall.memoryMap, [resizable.first, page, page, 1, 0, (UInt64(1) << 43) + 4 * page])
          XCTAssertEqual(tailMapping.status, 0)
          XCTAssertEqual(
            invoke(&provider, TarwinCall.memoryDecommit, [tailMapping.first, page]).status,
            syscallStatus(10, 1))
          context.decommitAction = { object, range in
            context.memory.objects.decommit(
              object, pageRange: range, compressedPool: &poolPointer.pointee,
              swapLedger: &ledgerPointer.pointee)
          }
          XCTAssertEqual(invoke(&provider, TarwinCall.memoryDecommit, [tailMapping.first, page]).status, 0)
          XCTAssertEqual(poolPointer.pointee.usedBytes, 0)
          XCTAssertEqual(invoke(&provider, TarwinCall.memoryRead, [resizable.first, page, 0x400, 1]).status, 0)
          XCTAssertEqual(context.flatMemoryBox.bytes[0x400], 0)
        }
      }
    }
  }

  func testCommitPreflightsCoverageAndBackingDenials() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let page: UInt64 = 4096
    let base = UInt64(1) << 43
    let first = invoke(&provider, TarwinCall.memoryCreate, [page, 0])
    let noCommit = invoke(&provider, TarwinCall.memoryCreate, [page, 16])
    let sealed = invoke(&provider, TarwinCall.memoryCreate, [page, 0])
    XCTAssertEqual(first.status, 0)
    XCTAssertEqual(noCommit.status, 0)
    XCTAssertEqual(sealed.status, 0)
    for (index, handle) in [first.first, noCommit.first, sealed.first].enumerated() {
      XCTAssertEqual(
        invoke(&provider, TarwinCall.memoryMap, [handle, 0, page, 1, 0, base + UInt64(index) * page]).status, 0)
    }
    guard let firstKoid = context.koidByHandle[first.first],
      let sealedKoid = context.koidByHandle[sealed.first],
      let firstObject = context.memory.object(forKoid: firstKoid),
      let sealedObject = context.memory.object(forKoid: sealedKoid)
    else {
      XCTFail("objects")
      return
    }
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryCommit, [base, 2 * page]).status, syscallStatus(23, 1))
    XCTAssertEqual(context.memory.objects.committedBytes(firstObject, pageRange: 0..<1), 0)
    context.flatMemoryBox.bytes[0x100] = 0xa5
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryWrite, [first.first, 0, 0x100, 1]).status, 0)
    XCTAssertTrue(context.memory.objects.seal(sealedObject))
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryCommit, [base + 2 * page, page]).status, 0)
    XCTAssertEqual(context.memory.objects.committedBytes(sealedObject, pageRange: 0..<1), page)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryRead, [sealed.first, 0, 0x201, 1]).status, 0)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x201], 0)
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryDecommit, [base, 3 * page]).status, syscallStatus(4, 1))
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryRead, [first.first, 0, 0x200, 1]).status, 0)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x200], 0xa5)
    let isolated = invoke(&provider, TarwinCall.memoryMap, [first.first, 0, page, 1, 0, base + 8 * page])
    XCTAssertEqual(isolated.status, 0)
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryDecommit, [isolated.first, 2 * page]).status,
      syscallStatus(20, 1))
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryRead, [first.first, 0, 0x200, 1]).status, 0)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x200], 0xa5)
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
    // Lock/unlock are not a way to make an ordinary object purgeable.
    let ordinary = invoke(&provider, TarwinCall.memoryCreate, [4096, 0])
    XCTAssertEqual(ordinary.status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryLock, [ordinary.first]).status, syscallStatus(23, 1))
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnlock, [ordinary.first]).status, syscallStatus(23, 1))
    // Cache policy requires exactly the driver entitlement, not any entitlement.
    context.entitlements = TarwinEntitlement.networkClient
    let networkOnlyPolicy = invoke(&provider, TarwinCall.memorySetCachePolicy, [handle, 1])
    XCTAssertEqual(networkOnlyPolicy.status, syscallStatus(5, 1))
    context.entitlements = TarwinEntitlement.validMask
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memorySetCachePolicy, [ordinary.first, 2]).status,
      syscallStatus(23, 1))
    let policy = invoke(&provider, TarwinCall.memorySetCachePolicy, [handle, 1])
    XCTAssertEqual(policy.status, 0)
    // After mapping the second page, cache-policy change is not a permanent
    // Busy edge: all consumers are revoked first, then the object attribute
    // changes. Resize itself is range-exact: growth and removal of an
    // unmapped tail remain valid, while removing the mapped second page is Busy.
    let floor = UInt64(1) << 43
    let mapped = invoke(&provider, TarwinCall.memoryMap, [handle, 4096, 4096, 3, 0, floor])
    XCTAssertEqual(mapped.status, 0)
    let mappedPolicy = invoke(&provider, TarwinCall.memorySetCachePolicy, [handle, 0])
    XCTAssertEqual(mappedPolicy.status, 0)
    let growWhileMapped = invoke(&provider, TarwinCall.memoryResize, [handle, 3 * 4096])
    XCTAssertEqual(growWhileMapped.status, 0)
    let shrinkUnmappedTail = invoke(&provider, TarwinCall.memoryResize, [handle, 2 * 4096])
    XCTAssertEqual(shrinkUnmappedTail.status, 0)
    let busyResize = invoke(&provider, TarwinCall.memoryResize, [handle, 4096])
    XCTAssertEqual(busyResize.status, syscallStatus(22, 1))
    // Unmapping is irrelevant to the object operation: every later change
    // performs the same consumer revocation rather than consulting mapping
    // history.
    let unmapped = invoke(&provider, TarwinCall.memoryUnmap, [floor, 4096])
    XCTAssertEqual(unmapped.status, 0)
    let freePolicy = invoke(&provider, TarwinCall.memorySetCachePolicy, [handle, 0])
    XCTAssertEqual(freePolicy.status, 0)
    // Shared-window slices use write-through aliasing; CopyOnWrite remains a snapshot.
    let shared = invoke(&provider, TarwinCall.memorySlice, [handle, 0, 4096, 0])
    XCTAssertEqual(shared.status, 0)
  }

  func testUncachedPolicyRequiresDeviceMemoryAcrossSharedViews() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext(physicalBitmap: (1 << 4) | (1 << 5)),
      let device = context.memory.objects.create(
        kind: .physical, pages: 1, physicalBase: 5 * 4096, physicalUse: .mmioRange),
      let firmware = context.memory.objects.create(
        kind: .physical, pages: 1, physicalBase: 4 * 4096, physicalUse: .firmwareTable),
      let deviceHandle = context.mintMemory(rights: TarwinRights.defaultCreated | TarwinRights.map),
      let firmwareHandle = context.mintMemory(rights: TarwinRights.defaultCreated | TarwinRights.map)
    else {
      XCTFail("physical memory setup")
      return
    }
    XCTAssertTrue(context.memory.bind(koid: deviceHandle.koid, object: device, options: 0))
    XCTAssertTrue(context.memory.bind(koid: firmwareHandle.koid, object: firmware, options: 0))
    var provider = MemorySyncCalls(context)
    XCTAssertEqual(context.memory.objects.info(device)?.cachePolicy, .device)
    XCTAssertEqual(memoryInfo(context.memory, deviceHandle.koid)?[20], 3)
    XCTAssertEqual(invoke(&provider, TarwinCall.memorySetCachePolicy, [deviceHandle.handle, 2]).status, 0)
    XCTAssertEqual(context.memory.objects.info(device)?.cachePolicy, .uncached)
    XCTAssertEqual(memoryInfo(context.memory, deviceHandle.koid)?[20], 2)
    XCTAssertEqual(invoke(&provider, TarwinCall.memorySetCachePolicy, [deviceHandle.handle, 3]).status, 0)
    XCTAssertEqual(context.memory.objects.info(device)?.cachePolicy, .device)
    XCTAssertEqual(memoryInfo(context.memory, deviceHandle.koid)?[20], 3)
    XCTAssertEqual(invoke(&provider, TarwinCall.memorySetCachePolicy, [deviceHandle.handle, 4]).status, syscallStatus(1, 1))
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memorySetCachePolicy, [firmwareHandle.handle, 2]).status,
      syscallStatus(23, 1))
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memorySetCachePolicy, [firmwareHandle.handle, 3]).status,
      syscallStatus(23, 1))
    let deviceView = invoke(&provider, TarwinCall.memorySlice, [deviceHandle.handle, 0, 4096, 0])
    let firmwareView = invoke(&provider, TarwinCall.memorySlice, [firmwareHandle.handle, 0, 4096, 0])
    XCTAssertEqual(deviceView.status, 0)
    XCTAssertEqual(firmwareView.status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memorySetCachePolicy, [deviceView.first, 2]).status, 0)
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memorySetCachePolicy, [firmwareView.first, 2]).status,
      syscallStatus(23, 1))
  }

  func testCachePolicyFollowsSharedBackingAndSeparatesCowFrames() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let page: UInt64 = 4096
    let source = invoke(&provider, TarwinCall.memoryCreate, [2 * page, 0])
    context.flatMemoryBox.bytes[0x100] = 0x5a
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryWrite, [source.first, 0, 0x100, 1]).status, 0)
    guard let sourceKoid = context.koidByHandle[source.first],
      let sourceObject = context.memory.object(forKoid: sourceKoid)
    else {
      XCTFail("source object")
      return
    }
    XCTAssertTrue(context.memory.objects.setMemoryTag(sourceObject, page: 0, granule: 0, tag: 5))
    let shared = invoke(&provider, TarwinCall.memorySlice, [source.first, 0, page, 0])
    let copy = invoke(&provider, TarwinCall.memorySlice, [source.first, 0, page, 1])
    XCTAssertEqual(shared.status, 0)
    XCTAssertEqual(copy.status, 0)
    guard let sharedKoid = context.koidByHandle[shared.first],
      let copyKoid = context.koidByHandle[copy.first],
      let sharedObject = context.memory.object(forKoid: sharedKoid),
      let copyObject = context.memory.object(forKoid: copyKoid)
    else {
      XCTFail("objects")
      return
    }
    XCTAssertEqual(context.memory.objects.pageDebugState(sourceObject, page: 0)?.shared, true)
    let copyMap = invoke(&provider, TarwinCall.memoryMap, [copy.first, 0, page, 1, 0, (UInt64(1) << 43) + 8 * page])
    XCTAssertEqual(copyMap.status, 0)
    context.revokedObjectRanges.removeAll()
    XCTAssertEqual(invoke(&provider, TarwinCall.memorySetCachePolicy, [shared.first, 1]).status, 0)
    XCTAssertEqual(context.revokedObjectRanges.count, 1)
    XCTAssertEqual(context.revokedObjectRanges.first?.object, sourceObject)
    XCTAssertEqual(context.revokedObjectRanges.first?.offset, 0)
    XCTAssertEqual(context.revokedObjectRanges.first?.length, 2 * page)
    XCTAssertEqual(context.revokedObjectRanges.first?.revocation, .all)
    XCTAssertEqual(context.memory.objects.info(sourceObject)?.cachePolicy, .writeCombining)
    XCTAssertEqual(context.memory.objects.info(sharedObject)?.cachePolicy, .writeCombining)
    XCTAssertEqual(context.memory.objects.info(copyObject)?.cachePolicy, .writeBack)
    XCTAssertEqual(context.memory.objects.pageDebugState(sourceObject, page: 0)?.shared, false)
    XCTAssertEqual(context.memory.objects.memoryTag(sourceObject, page: 0, granule: 0), 5)
    XCTAssertEqual(context.memory.objects.memoryTag(copyObject, page: 0, granule: 0), 5)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryRead, [copy.first, 0, 0x200, 1]).status, 0)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x200], 0x5a)
    let mapped = invoke(&provider, TarwinCall.memoryMap, [shared.first, 0, page, 1, 0, UInt64(1) << 43])
    XCTAssertEqual(mapped.status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnmap, [mapped.first, page]).status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memorySetCachePolicy, [source.first, 0]).status, 0)
    let later = invoke(&provider, TarwinCall.memorySlice, [source.first, 0, page, 0])
    XCTAssertEqual(later.status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memorySetCachePolicy, [later.first, 0]).status, 0)
  }

  func testPrivateMappingCachePolicyChangeRevokesEveryConsumer() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let memory = invoke(&provider, TarwinCall.memoryCreate, [4096, 0])
    XCTAssertEqual(memory.status, 0)
    let floor: UInt64 = 1 << 43
    let failed = invoke(
      &provider, TarwinCall.memoryMap, [memory.first, 4096, 4096, 3, 2, floor])
    XCTAssertEqual(failed.status, syscallStatus(6, 1))
    XCTAssertEqual(invoke(&provider, TarwinCall.memorySetCachePolicy, [memory.first, 1]).status, 0)
    let mapped = invoke(
      &provider, TarwinCall.memoryMap, [memory.first, 0, 4096, 3, 2, floor])
    XCTAssertEqual(mapped.status, 0)
    context.revokedObjectRanges.removeAll()
    XCTAssertEqual(invoke(&provider, TarwinCall.memorySetCachePolicy, [memory.first, 0]).status, 0)
    guard let koid = context.koidByHandle[memory.first],
      let object = context.memory.object(forKoid: koid)
    else {
      XCTFail("object")
      return
    }
    XCTAssertEqual(context.revokedObjectRanges.count, 1)
    XCTAssertEqual(context.revokedObjectRanges.first?.object, object)
    XCTAssertEqual(context.revokedObjectRanges.first?.offset, 0)
    XCTAssertEqual(context.revokedObjectRanges.first?.length, 4096)
    XCTAssertEqual(context.revokedObjectRanges.first?.revocation, .all)
    XCTAssertEqual(context.memory.objects.info(object)?.cachePolicy, .writeBack)
  }

  func testCachePolicyRevocationRefusalLeavesPolicyUnchanged() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let memory = invoke(&provider, TarwinCall.memoryCreate, [4096, 0])
    XCTAssertEqual(memory.status, 0)
    let mapped = invoke(
      &provider, TarwinCall.memoryMap, [memory.first, 0, 4096, 3, 0, UInt64(1) << 43])
    XCTAssertEqual(mapped.status, 0)
    context.objectRevocationSucceeds = false
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memorySetCachePolicy, [memory.first, 1]).status,
      syscallStatus(30, 1))
    guard let koid = context.koidByHandle[memory.first],
      let object = context.memory.object(forKoid: koid)
    else {
      XCTFail("object")
      return
    }
    XCTAssertEqual(context.memory.objects.info(object)?.cachePolicy, .writeBack)
  }

  func testResizeReportsBusyForSharedSliceInRemovedRange() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let page: UInt64 = 4096
    let parent = invoke(&provider, TarwinCall.memoryCreate, [3 * page, 1])
    let shared = invoke(&provider, TarwinCall.memorySlice, [parent.first, 2 * page, page, 0])
    let snapshot = invoke(&provider, TarwinCall.memorySlice, [parent.first, 2 * page, page, 1])
    XCTAssertEqual(parent.status, 0)
    XCTAssertEqual(shared.status, 0)
    XCTAssertEqual(snapshot.status, 0)
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryResize, [parent.first, 2 * page]).status,
      syscallStatus(22, 1))
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryResize, [parent.first, 4 * page]).status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryResize, [parent.first, 3 * page]).status, 0)
    guard let childKoid = context.koidByHandle[shared.first],
      let child = context.memory.object(forKoid: childKoid)
    else {
      XCTFail("shared slice")
      return
    }
    XCTAssertTrue(context.memory.objects.destroy(child))
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryResize, [parent.first, 2 * page]).status, 0)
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

    let privateBase = floor + 0x30000
    let privateMap = invoke(
      &provider, TarwinCall.memoryMap, [noCommitHandle, 0, 4096, 3, 2, privateBase])
    XCTAssertEqual(privateMap.status, 0)
    guard let sourceKoid = context.koidByHandle[noCommitHandle],
      let sliceKoid = context.koidByHandle[sliced.first]
    else {
      XCTFail("memory binding")
      return
    }
    context.memory.retireBinding(sliceKoid)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnmap, [floor3, 4096]).status, 0)
    context.memory.retireBinding(sourceKoid)
    // The shared mapping above retains the source until it is unmapped.
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnmap, [floor, 8192]).status, 0)
    XCTAssertNil(context.memory.object(forKoid: sourceKoid))
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryCommit, [privateBase, 4096]).status,
      syscallStatus(23, 1))
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryDecommit, [privateBase, 4096]).status, 0)
  }

  func testPrivateMapUsesInternalCopyOnWriteClone() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let created = invoke(&provider, TarwinCall.memoryCreate, [4096, 0])
    XCTAssertEqual(created.status, 0)
    let parent = created.first
    context.flatMemoryBox.bytes[0x100] = 42
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryWrite, [parent, 0, 0x100, 1]).status, 0)

    let floor = UInt64(1) << 43
    let mapped = invoke(&provider, TarwinCall.memoryMap, [parent, 0, 4096, 3, 2, floor])
    XCTAssertEqual(mapped.status, 0)
    XCTAssertEqual(mapped.first, floor)
    guard let state = internalObjectStates(context.memory).first else {
      XCTFail("internal clone")
      return
    }
    XCTAssertNil(state.backing)
    XCTAssertEqual(state.mappedBytes, 4096)

    // The clone is a snapshot. A parent write copy-on-writes instead of
    // dirtying the frame the private view still reads.
    context.flatMemoryBox.bytes[0x108] = 43
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryWrite, [parent, 0, 0x108, 1]).status, 0)
    let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    defer { outputMemory.deallocate() }
    outputMemory[0] = 0
    let output = UnsafeMutableRawBufferPointer(start: outputMemory, count: 1)
    XCTAssertTrue(context.memory.objects.read(state.object, offset: 0, into: output))
    XCTAssertEqual(outputMemory[0], 42)

    // Writes through the private clone never reach the source object.
    let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    defer { inputMemory.deallocate() }
    inputMemory[0] = 99
    XCTAssertTrue(context.memory.objects.write(
      state.object, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 1)))
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryRead, [parent, 0, 0x200, 1]).status, 0)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x200], 43)

    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnmap, [floor, 4096]).status, 0)
    XCTAssertTrue(internalObjectStates(context.memory).isEmpty)
    XCTAssertTrue(context.destroyedObjects.contains(state.object))
  }

  func testFileMapSharedLifecycleAndRights() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    guard let backing = MemoryFileBacking(object: 77, size: 8192) else {
      XCTFail("backing")
      return
    }
    let rights = TarwinRights.defaultCreated | TarwinRights.map
    guard let file = context.mintFile(backing: backing, rights: rights) else {
      XCTFail("file")
      return
    }

    // Beyond the rounded file extent is OutOfRange and releases that failed
    // acquisition immediately.
    let floor = UInt64(1) << 43
    let beyond = invoke(&provider, TarwinCall.memoryMap, [file, 8192, 4096, 1, 0, floor])
    XCTAssertEqual(beyond.status, syscallStatus(6, 1))
    XCTAssertEqual(context.releasedBackings, [backing])

    let mapped = invoke(&provider, TarwinCall.memoryMap, [file, 4096, 4096, 3, 0, floor])
    XCTAssertEqual(mapped.status, 0)
    XCTAssertEqual(mapped.first, floor)
    guard let state = internalObjectStates(context.memory).first else {
      XCTFail("internal file object")
      return
    }
    XCTAssertEqual(state.backing, backing)
    XCTAssertEqual(state.mappedBytes, 4096)
    guard let info = context.memory.objects.info(state.object) else {
      XCTFail("object info")
      return
    }
    XCTAssertEqual(info.kind, .file)
    XCTAssertEqual(info.pages, 2)

    XCTAssertEqual(invoke(&provider, TarwinCall.memoryCommit, [floor, 4096]).status, syscallStatus(30, 1))
    let frame = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
    let poolBytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 4096)
    let poolSlots = UnsafeMutableBufferPointer<CompressedSlot>.allocate(capacity: 1)
    let swapSlots = UnsafeMutableBufferPointer<SwapSlot>.allocate(capacity: 1)
    let keyBytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 32)
    let frameScratch = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 4224)
    let compressedScratch = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 4224)
    let nonceScratch = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 24)
    defer {
      frame.deallocate()
      poolBytes.deallocate()
      poolSlots.deallocate()
      swapSlots.deallocate()
      keyBytes.deallocate()
      frameScratch.deallocate()
      compressedScratch.deallocate()
      nonceScratch.deallocate()
    }
    frame.initializeMemory(as: UInt8.self, repeating: 0x51, count: 4096)
    keyBytes.initialize(repeating: 0)
    guard var pool = CompressedSegment(identity: 99, storage: poolBytes, slots: poolSlots),
      let key = BootSwapKey(key: keyBytes)
    else {
      XCTFail("backing state")
      return
    }
    var ledger = SwapLedger(slots: swapSlots)
    var releasedLeases: [UInt64] = []
    var releasedDirty: [Bool] = []
    let pin: FilePagePin = { object, offset, validBytes, pageSize, write in
      guard object == 77, offset == 4096, validBytes == 4096, pageSize == 4096, !write else {
        return FilePageLease(token: 0, physical: 0)
      }
      return FilePageLease(token: 1, physical: UInt64(UInt(bitPattern: frame)))
    }
    let unpin: FilePageUnpin = { token, dirty in
      releasedLeases.append(token)
      releasedDirty.append(dirty)
    }
    let fault = context.memory.objects.resolveFault(
      state.object, page: 1, writable: false, frameScratch: frameScratch,
      compressedPool: &pool, ledger: &ledger, key: key, swapInput: { _ in nil },
      compressedScratch: compressedScratch, nonceScratch: nonceScratch,
      pinFilePage: pin, unpinFilePage: unpin)
    XCTAssertEqual(fault, .mapReadOnly)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryCommit, [floor, 4096]).status, 0)
    XCTAssertEqual(context.memory.objects.committedBytes(state.object, pageRange: 1..<2), 4096)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryDecommit, [floor, 4096]).status, syscallStatus(10, 1))
    context.pinFilePage = pin
    context.unpinFilePage = unpin
    context.upgradeFilePage = { token in
      FilePageLease(token: token, physical: UInt64(UInt(bitPattern: frame)))
    }
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryDecommit, [floor, 4096]).status, 0)
    XCTAssertEqual(frame.load(as: UInt8.self), 0)
    XCTAssertEqual(releasedLeases, [1])
    XCTAssertEqual(releasedDirty, [true])

    // The mapping offset is the file offset supplied by the caller.
    let queryAddress = floor
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryQuery, [queryAddress, 0x300, 56]).status, 0)
    var objectId: UInt64 = 0
    var objectOffset: UInt64 = 0
    for i in 0..<8 {
      objectId |= UInt64(context.flatMemoryBox.bytes[0x300 + 24 + UInt64(i)] ?? 0) << UInt64(8 * i)
      objectOffset |= UInt64(context.flatMemoryBox.bytes[0x300 + 32 + UInt64(i)] ?? 0) << UInt64(8 * i)
    }
    XCTAssertEqual(objectId, context.koidByHandle[file])
    XCTAssertEqual(objectOffset, 4096)

    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnmap, [floor, 4096]).status, 0)
    XCTAssertTrue(internalObjectStates(context.memory).isEmpty)
    XCTAssertEqual(context.acquiredBackings.count, 2)
    XCTAssertEqual(context.releasedBackings.count, 2)
    XCTAssertEqual(context.releasedBackings.last, backing)
    XCTAssertTrue(context.destroyedObjects.contains(state.object))
  }

  func testPrivateFileMappingDecommitStaysZeroWithoutPager() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext(),
      let backing = MemoryFileBacking(object: 78, size: 4096),
      let file = context.mintFile(backing: backing, rights: TarwinRights.defaultCreated | TarwinRights.map)
    else {
      XCTFail("context or file")
      return
    }
    var provider = MemorySyncCalls(context)
    let floor = UInt64(1) << 43
    let mapped = invoke(&provider, TarwinCall.memoryMap, [file, 0, 4096, 1, 2, floor])
    XCTAssertEqual(mapped.status, 0)
    guard let object = context.withCallerSpace({ $0.queryMapping(floor)?.object }) else {
      XCTFail("private mapping")
      return
    }
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryDecommit, [floor, 4096]).status, 0)
    XCTAssertEqual(context.memory.objects.faultBacking(object, page: 0), .demandZero)
    var byte: UInt8 = 0xff
    let read = withUnsafeMutableBytes(of: &byte) { context.memory.objects.read(object, offset: 0, into: $0) }
    XCTAssertTrue(read)
    XCTAssertEqual(byte, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryCommit, [floor, 4096]).status, 0)
    XCTAssertEqual(context.memory.objects.committedBytes(object, pageRange: 0..<1), 4096)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnmap, [floor, 4096]).status, 0)
    XCTAssertTrue(internalObjectStates(context.memory).isEmpty)
    XCTAssertEqual(context.releasedBackings, [backing])
  }

  func testEmptyFileMapIsOutOfRangeAndReleasesBacking() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    guard let backing = MemoryFileBacking(object: 76, size: 0) else {
      XCTFail("backing")
      return
    }
    let rights = TarwinRights.defaultCreated | TarwinRights.map
    guard let file = context.mintFile(backing: backing, rights: rights) else {
      XCTFail("file")
      return
    }
    let mapped = invoke(
      &provider, TarwinCall.memoryMap, [file, 0, 4096, 1, 0, UInt64(1) << 43])
    XCTAssertEqual(mapped.status, syscallStatus(6, 1))
    XCTAssertEqual(context.acquiredBackings, [backing])
    XCTAssertEqual(context.releasedBackings, [backing])
    XCTAssertTrue(internalObjectStates(context.memory).isEmpty)

    // A one-byte file still owns one rounded object page; the pager owns the
    // zero-filled tail inside that final page.
    guard let partialBacking = MemoryFileBacking(object: 75, size: 1),
      let partialFile = context.mintFile(backing: partialBacking, rights: rights)
    else {
      XCTFail("partial file")
      return
    }
    let partialBase = UInt64(1) << 43
    let partial = invoke(
      &provider, TarwinCall.memoryMap, [partialFile, 0, 4096, 1, 0, partialBase])
    XCTAssertEqual(partial.status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnmap, [partialBase, 4096]).status, 0)
    XCTAssertEqual(context.releasedBackings, [backing, partialBacking])
  }

  func testPrivateFileRollbackRetainsBackingUntilBothObjectsRetire() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext(),
      let backing = MemoryFileBacking(object: 91, size: 4096),
      let file = context.mintFile(backing: backing, rights: TarwinRights.defaultCreated | TarwinRights.map)
    else {
      XCTFail("context or file")
      return
    }
    var provider = MemorySyncCalls(context)
    let floor = UInt64(1) << 43
    context.destroyFailuresRemaining = 2
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryMap, [file, 0, 4096, 1, 2, floor]).status,
      syscallStatus(90, 1))
    XCTAssertEqual(internalObjectStates(context.memory).count, 2)
    XCTAssertTrue(context.releasedBackings.isEmpty)
    context.destroyFailuresRemaining = 1
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnmap, [floor, 4096]).status, 0)
    XCTAssertEqual(internalObjectStates(context.memory).count, 2)
    XCTAssertTrue(context.releasedBackings.isEmpty)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnmap, [floor, 4096]).status, 0)
    XCTAssertTrue(internalObjectStates(context.memory).isEmpty)
    XCTAssertEqual(context.releasedBackings, [backing])
  }

  func testPrivateFileMapRequiresRollbackCapacityForBothObjects() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext(),
      let backing = MemoryFileBacking(object: 92, size: 4096),
      let file = context.mintFile(backing: backing, rights: TarwinRights.defaultCreated | TarwinRights.map)
    else {
      XCTFail("context or file")
      return
    }
    for index in 0..<7 {
      XCTAssertTrue(context.memory.addInternalObject(
        MemoryObjectHandle(slot: -1 - index, generation: 0), backing: nil,
        queryKoid: UInt64(index + 1), mappedBytes: 4096))
    }
    var provider = MemorySyncCalls(context)
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryMap, [file, 0, 4096, 1, 2, UInt64(1) << 43]).status,
      syscallStatus(30, 1))
    XCTAssertEqual(internalObjectStates(context.memory).count, 7)
    XCTAssertTrue(context.destroyedObjects.isEmpty)
    XCTAssertEqual(context.releasedBackings, [backing])
  }

  func testFailedUnpublishedCloneDestroyIsRetriedFromZeroByteRecord() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let created = invoke(&provider, TarwinCall.memoryCreate, [4096, 0])
    XCTAssertEqual(created.status, 0)
    let parent = created.first
    let floor = UInt64(1) << 43
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryMap, [parent, 0, 4096, 3, 0, floor]).status, 0)

    // The fixed private map clones before placement discovers the collision.
    // When destruction of that unpublished clone fails, ownership stays in a
    // zero-byte internal record rather than disappearing with its references.
    context.destroyFailuresRemaining = 1
    let collided = invoke(&provider, TarwinCall.memoryMap, [parent, 0, 4096, 3, 1 | 2, floor])
    XCTAssertEqual(collided.status, syscallStatus(21, 1))
    guard let zombie = internalObjectStates(context.memory).first else {
      XCTFail("zero-byte internal object")
      return
    }
    XCTAssertEqual(zombie.mappedBytes, 0)
    XCTAssertNil(zombie.backing)

    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnmap, [floor + 0x20000, 4096]).status, 0)
    XCTAssertTrue(internalObjectStates(context.memory).isEmpty)
    XCTAssertGreaterThanOrEqual(
      context.destroyedObjects.filter({ $0 == zombie.object }).count, 2)
  }

  func testFileMapPrivateNeedsNoWriteRightAndPartialUnmapReleasesAtZero() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    guard let backing = MemoryFileBacking(object: 78, size: 8192) else {
      XCTFail("backing")
      return
    }
    let noWriteRights = (TarwinRights.defaultCreated & ~TarwinRights.write) | TarwinRights.map
    guard let file = context.mintFile(backing: backing, rights: noWriteRights) else {
      XCTFail("file")
      return
    }
    let floor = UInt64(1) << 43

    // A shared writable mapping requires Write on the File handle.
    let shared = invoke(&provider, TarwinCall.memoryMap, [file, 0, 8192, 3, 0, floor])
    XCTAssertEqual(shared.status, syscallStatus(4, 1))

    // Private omits that right and creates a copy-on-write clone of the whole
    // file object, while the caller's offset still selects the mapped window.
    let mapped = invoke(&provider, TarwinCall.memoryMap, [file, 0, 8192, 3, 2, floor])
    XCTAssertEqual(mapped.status, 0)
    XCTAssertEqual(mapped.first, floor)
    guard let state = internalObjectStates(context.memory).first else {
      XCTFail("private file clone")
      return
    }
    XCTAssertEqual(state.backing, backing)
    XCTAssertEqual(state.mappedBytes, 8192)
    XCTAssertEqual(context.memory.objects.info(state.object)?.kind, .clone)

    // Partial unmaps erode byte ownership. The backing and object survive
    // until the final byte disappears, then are released exactly once.
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnmap, [floor, 4096]).status, 0)
    XCTAssertEqual(context.releasedBackings.count, 0) // the denied shared attempt acquired nothing
    var states = internalObjectStates(context.memory)
    XCTAssertEqual(states.count, 1)
    XCTAssertEqual(states[0].mappedBytes, 4096)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnmap, [floor + 4096, 4096]).status, 0)
    states = internalObjectStates(context.memory)
    XCTAssertTrue(states.isEmpty)
    XCTAssertEqual(context.acquiredBackings.count, 1)
    XCTAssertEqual(context.releasedBackings, [backing])
    XCTAssertTrue(context.destroyedObjects.contains(state.object))
  }


  func testTranslationRevocationPrecedesUnmapAndFailureIsAtomic() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let created = invoke(&provider, TarwinCall.memoryCreate, [4096, 0])
    XCTAssertEqual(created.status, 0)
    let floor = UInt64(1) << 43
    let mapped = invoke(&provider, TarwinCall.memoryMap, [created.first, 0, 4096, 3, 0, floor])
    XCTAssertEqual(mapped.status, 0)

    var mappedDuringRevocation = false
    context.translationRevocationAction = { base, size in
      XCTAssertEqual(base, floor)
      XCTAssertEqual(size, 4096)
      mappedDuringRevocation = context.withCallerSpace { $0.queryMapping(floor) != nil }
      return false
    }
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryUnmap, [floor, 4096]).status,
      syscallStatus(30, 1))
    XCTAssertTrue(mappedDuringRevocation)
    XCTAssertNotNil(context.withCallerSpace { $0.queryMapping(floor) })

    context.translationRevocationAction = { _, _ in true }
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnmap, [floor, 4096]).status, 0)
    XCTAssertNil(context.withCallerSpace { $0.queryMapping(floor) })
    XCTAssertEqual(context.revokedTranslationRanges.count, 2)
  }

  func testTranslationRevocationPrecedesProtectAndDecommitBackingRelease() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let created = invoke(&provider, TarwinCall.memoryCreate, [8192, 0])
    XCTAssertEqual(created.status, 0)
    let floor = UInt64(1) << 43
    let mapped = invoke(&provider, TarwinCall.memoryMap, [created.first, 0, 8192, 3, 0, floor])
    XCTAssertEqual(mapped.status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryCommit, [floor, 8192]).status, 0)
    guard let object = context.withCallerSpace({ $0.queryMapping(floor)?.object }) else {
      XCTFail("mapping object")
      return
    }
    XCTAssertEqual(context.memory.objects.committedBytes(object, pageRange: 0..<2), 8192)

    var protectionsDuringRevocation: [MemoryProtection] = []
    context.translationRevocationAction = { _, _ in
      if let info = context.withCallerSpace({ $0.queryMapping(floor) }) {
        protectionsDuringRevocation.append(info.protection)
      }
      return true
    }
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryProtect, [floor, 8192, 3]).status, 0)
    XCTAssertEqual(protectionsDuringRevocation, [])
    XCTAssertEqual(context.withCallerSpace { $0.queryMapping(floor)?.protection }, .readWrite)

    protectionsDuringRevocation.removeAll()
    let revocationCount = context.revokedTranslationScopes.count
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryProtect, [floor, 8192, 1]).status, 0)
    XCTAssertEqual(protectionsDuringRevocation, [.readWrite])
    XCTAssertEqual(context.revokedTranslationScopes.count, revocationCount + 1)
    XCTAssertEqual(context.revokedTranslationScopes.last?.revocation, .write)
    XCTAssertEqual(context.withCallerSpace { $0.queryMapping(floor)?.protection }, .read)

    let beforeNoneRevocation = context.revokedTranslationScopes.count
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryProtect, [floor, 8192, 0]).status, 0)
    XCTAssertEqual(context.revokedTranslationScopes.count, beforeNoneRevocation + 1)
    XCTAssertEqual(context.revokedTranslationScopes.last?.revocation, .all)
    XCTAssertEqual(context.withCallerSpace { $0.queryMapping(floor)?.protection }, .none)
    let afterNoneRevocation = context.revokedTranslationScopes.count
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryProtect, [floor, 8192, 0]).status, 0)
    XCTAssertEqual(context.revokedTranslationScopes.count, afterNoneRevocation)

    var committedDuringRevocation: UInt64?
    context.translationRevocationAction = { base, size in
      XCTAssertEqual(base, floor)
      XCTAssertEqual(size, 8192)
      committedDuringRevocation = context.memory.objects.committedBytes(object, pageRange: 0..<2)
      return false
    }
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryDecommit, [floor, 8192]).status,
      syscallStatus(30, 1))
    XCTAssertEqual(committedDuringRevocation, 8192)
    XCTAssertEqual(context.memory.objects.committedBytes(object, pageRange: 0..<2), 8192)

    context.translationRevocationAction = { _, _ in true }
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryDecommit, [floor, 8192]).status, 0)
    XCTAssertEqual(context.memory.objects.committedBytes(object, pageRange: 0..<2), 0)
  }

  func testProtectAcrossMappingsInReverseSlotOrder() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let page: UInt64 = 4096
    let floor: UInt64 = 1 << 43
    let memory = invoke(&provider, TarwinCall.memoryCreate, [4 * page, 0])
    XCTAssertEqual(memory.status, 0)
    // The higher mapping occupies the first record, so record order is the
    // opposite of address order. Protect splits both mapping edges.
    let high = invoke(
      &provider, TarwinCall.memoryMap, [memory.first, 2 * page, 2 * page, 3, 0, floor + 2 * page])
    let low = invoke(
      &provider, TarwinCall.memoryMap, [memory.first, 0, 2 * page, 3, 0, floor])
    XCTAssertEqual(high.status, 0)
    XCTAssertEqual(low.status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryProtect, [floor + page, 2 * page, 1]).status, 0)
    context.withCallerSpace { space in
      XCTAssertEqual(space.queryMapping(floor)?.protection, .readWrite)
      XCTAssertEqual(space.queryMapping(floor + page)?.protection, .read)
      XCTAssertEqual(space.queryMapping(floor + 2 * page)?.protection, .read)
      XCTAssertEqual(space.queryMapping(floor + 3 * page)?.protection, .readWrite)
    }
  }

  func testSealedParentCannotBeModifiedThroughSharedSlice() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let page: UInt64 = 4096
    let floor = UInt64(1) << 43
    let parent = invoke(&provider, TarwinCall.memoryCreate, [2 * page, 0])
    let shared = invoke(&provider, TarwinCall.memorySlice, [parent.first, page, page, 0])
    XCTAssertEqual(parent.status, 0)
    XCTAssertEqual(shared.status, 0)
    context.flatMemoryBox.bytes[0x100] = 0xa5
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryWrite, [shared.first, 0, 0x100, 1]).status, 0)
    let mapped = invoke(&provider, TarwinCall.memoryMap, [shared.first, 0, page, 1, 0, floor])
    XCTAssertEqual(mapped.status, 0)
    guard let parentKoid = context.koidByHandle[parent.first],
      let sharedKoid = context.koidByHandle[shared.first],
      let parentObject = context.memory.object(forKoid: parentKoid),
      let sharedObject = context.memory.object(forKoid: sharedKoid)
    else {
      XCTFail("objects")
      return
    }
    XCTAssertTrue(context.memory.objects.pin(sharedObject, pageRange: 0..<1))
    XCTAssertFalse(context.memory.objects.seal(parentObject))
    XCTAssertTrue(context.memory.objects.unpin(sharedObject, pageRange: 0..<1))
    XCTAssertEqual(context.memory.objects.markPurgeable(parentObject, volatile: true), true)
    XCTAssertTrue(context.memory.objects.seal(parentObject))
    XCTAssertFalse(context.memory.objects.pin(sharedObject, pageRange: 0..<1))
    XCTAssertFalse(context.memory.objects.decommit(sharedObject, pageRange: 0..<1))
    XCTAssertNil(context.memory.objects.volatileReclaimCandidate())
    XCTAssertEqual(context.memory.objects.discardVolatile(parentObject), 0)
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryWrite, [shared.first, 0, 0x100, 1]).status,
      syscallStatus(4, 1))
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryMap, [shared.first, 0, page, 3, 0, floor + 4 * page]).status,
      syscallStatus(4, 1))
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryProtect, [mapped.first, page, 3]).status,
      syscallStatus(4, 1))
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryRead, [parent.first, page, 0x200, 1]).status, 0)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x200], 0xa5)
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryMap, [shared.first, 0, page, 3, 2, floor + 8 * page]).status, 0)
  }

  func testSealedObjectProtectionDenialIsNotAnAddressFailure() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let page: UInt64 = 4096
    let floor = UInt64(1) << 43
    let source = invoke(&provider, TarwinCall.memoryCreate, [page, 0])
    let mapped = invoke(&provider, TarwinCall.memoryMap, [source.first, 0, page, 1, 0, floor])
    XCTAssertEqual(source.status, 0)
    XCTAssertEqual(mapped.status, 0)
    guard let koid = context.koidByHandle[source.first],
      let object = context.memory.object(forKoid: koid)
    else {
      XCTFail("source")
      return
    }
    XCTAssertTrue(context.memory.objects.seal(object))
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryProtect, [mapped.first, page, 3]).status,
      syscallStatus(4, 1))
    XCTAssertEqual(context.withCallerSpace { $0.queryMapping(mapped.first)?.protection }, .read)
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryMap, [source.first, 0, page, 3, 0, floor + 8 * page]).status,
      syscallStatus(4, 1))
    let reserved = invoke(&provider, TarwinCall.memoryReserve, [page, page, floor + 16 * page])
    XCTAssertEqual(reserved.status, 0)
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryMap, [source.first, 0, page, 3, 1, reserved.first]).status,
      syscallStatus(4, 1))
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryMap, [source.first, 0, page, 3, 2, floor + 24 * page]).status, 0)
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryProtect, [floor + 40 * page, page, 1]).status,
      syscallStatus(20, 1))
  }

  func testNoAccessMappingsRetainAuthorityForProtectionChanges() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext(),
      let backing = MemoryFileBacking(object: 80, size: 4096),
      let mapOnly = context.mintFile(backing: backing, rights: TarwinRights.map)
    else {
      XCTFail("context or backing")
      return
    }
    var provider = MemorySyncCalls(context)
    let floor: UInt64 = 1 << 43
    let noAccess = invoke(&provider, TarwinCall.memoryMap, [mapOnly, 0, 4096, 0, 0, floor])
    XCTAssertEqual(noAccess.status, 0)
    XCTAssertNil(context.withCallerSpace { $0.lookup(floor, write: false, execute: false) })
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryQuery, [floor, 0x300, 56]).status, 0)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x310], 0)
    XCTAssertEqual(
      invoke(&provider, TarwinCall.memoryProtect, [floor, 4096, 1]).status,
      syscallStatus(4, 1))

    let memory = invoke(&provider, TarwinCall.memoryCreate, [4096, 0])
    let readable = invoke(
      &provider, TarwinCall.memoryMap, [memory.first, 0, 4096, 0, 0, floor + 4096])
    XCTAssertEqual(readable.status, 0)
    XCTAssertNil(context.withCallerSpace { $0.lookup(readable.first, write: false, execute: false) })
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryProtect, [readable.first, 4096, 1]).status, 0)
    XCTAssertNotNil(context.withCallerSpace { $0.lookup(readable.first, write: false, execute: false) })
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryProtect, [readable.first, 4096, 0]).status, 0)
    XCTAssertNil(context.withCallerSpace { $0.lookup(readable.first, write: false, execute: false) })
  }

  func testProtectUsesMappingRightsStoredAtMap() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    guard let backing = MemoryFileBacking(object: 79, size: 4096) else {
      XCTFail("backing")
      return
    }
    let noWriteRights = (TarwinRights.defaultCreated & ~TarwinRights.write) | TarwinRights.map
    guard let file = context.mintFile(backing: backing, rights: noWriteRights) else {
      XCTFail("file")
      return
    }
    let floor = UInt64(1) << 43
    // A read-only shared File mapping is valid without Write, but it must not
    // become writable later: protect applies the same right check as map.
    let mapped = invoke(&provider, TarwinCall.memoryMap, [file, 0, 4096, 1, 0, floor])
    XCTAssertEqual(mapped.status, 0)
    let widened = invoke(&provider, TarwinCall.memoryProtect, [floor, 4096, 3])
    XCTAssertEqual(widened.status, syscallStatus(4, 1))
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnmap, [floor, 4096]).status, 0)
    XCTAssertEqual(context.releasedBackings, [backing])

    // The same File without Write may be mapped writable when Private: those
    // writes never reach the file, so the effective mapping right is present.
    let privateBase = floor + 0x10000
    let privateMapped = invoke(
      &provider, TarwinCall.memoryMap, [file, 0, 4096, 3, 2, privateBase])
    XCTAssertEqual(privateMapped.status, 0)
    let stillWritable = invoke(&provider, TarwinCall.memoryProtect, [privateBase, 4096, 3])
    XCTAssertEqual(stillWritable.status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryUnmap, [privateBase, 4096]).status, 0)
    XCTAssertEqual(context.releasedBackings.count, 2)
  }

  func testMemoryInfoReportsOptionsCommittedAndSliceParent() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let options: UInt64 = 1 | 4 | 8 | 16
    let created = invoke(&provider, TarwinCall.memoryCreate, [8192, options])
    XCTAssertEqual(created.status, 0)
    guard let parentKoid = context.koidByHandle[created.first],
      let info = memoryInfo(context.memory, parentKoid)
    else {
      XCTFail("memory info")
      return
    }
    XCTAssertEqual(info.count, 48)
    XCTAssertEqual(infoU64(info, 0), 8192)
    XCTAssertEqual(infoU64(info, 8), 0)
    XCTAssertEqual(infoU32(info, 16), UInt32(options))
    XCTAssertEqual(infoU32(info, 20), 0)
    XCTAssertEqual(infoU64(info, 24), parentKoid)
    XCTAssertEqual(infoU64(info, 32), 0)
    XCTAssertEqual(infoU64(info, 40), 0)

    XCTAssertEqual(invoke(&provider, TarwinCall.memorySetCachePolicy, [created.first, 1]).status, 0)
    guard let cachedInfo = memoryInfo(context.memory, parentKoid) else {
      XCTFail("cache-policy info")
      return
    }
    XCTAssertEqual(infoU32(cachedInfo, 20), 1)

    context.flatMemoryBox.bytes[0x100] = 77
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryWrite, [created.first, 0, 0x100, 1]).status, 0)
    guard let committedInfo = memoryInfo(context.memory, parentKoid) else {
      XCTFail("committed info")
      return
    }
    XCTAssertEqual(infoU64(committedInfo, 8), 4096)

    let sliced = invoke(&provider, TarwinCall.memorySlice, [created.first, 4096, 4096, 0])
    XCTAssertEqual(sliced.status, 0)
    guard let childKoid = context.koidByHandle[sliced.first],
      let childInfo = memoryInfo(context.memory, childKoid)
    else {
      XCTFail("slice info")
      return
    }
    XCTAssertEqual(infoU64(childInfo, 0), 4096)
    XCTAssertEqual(infoU32(childInfo, 16), 4 | 16)
    XCTAssertEqual(infoU64(childInfo, 24), childKoid)
    XCTAssertEqual(infoU64(childInfo, 32), parentKoid)

    let contiguous = invoke(&provider, TarwinCall.memoryCreate, [8192, 2])
    XCTAssertEqual(contiguous.status, 0)
    let sharedContiguous = invoke(&provider, TarwinCall.memorySlice, [contiguous.first, 0, 4096, 0])
    XCTAssertEqual(sharedContiguous.status, 0)
    guard let sharedKoid = context.koidByHandle[sharedContiguous.first],
      let sharedInfo = memoryInfo(context.memory, sharedKoid)
    else {
      XCTFail("shared contiguous info")
      return
    }
    XCTAssertEqual(infoU32(sharedInfo, 16), 2)
    let cowContiguous = invoke(&provider, TarwinCall.memorySlice, [contiguous.first, 0, 4096, 1])
    XCTAssertEqual(cowContiguous.status, 0)
    guard let cowKoid = context.koidByHandle[cowContiguous.first],
      let cowInfo = memoryInfo(context.memory, cowKoid),
      let contiguousKoid = context.koidByHandle[contiguous.first]
    else {
      XCTFail("copy-on-write contiguous info")
      return
    }
    XCTAssertEqual(infoU32(cowInfo, 16), 0)
    XCTAssertEqual(infoU64(cowInfo, 32), contiguousKoid)
  }

  private func infoU32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
    UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16
      | UInt32(bytes[at + 3]) << 24
  }

  private func infoU64(_ bytes: [UInt8], _ at: Int) -> UInt64 {
    var value: UInt64 = 0
    for i in 0..<8 { value |= UInt64(bytes[at + i]) << UInt64(i * 8) }
    return value
  }

}

/// Fixed backing-provider storage for composition-level syscall tests. The
/// in-memory swap image is only a test backing store; ownership, encryption,
/// compression and ledger behavior are the production components.
private final class BackingProviderHarness {
  let poolBytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
  let compressedSlots = UnsafeMutableBufferPointer<CompressedSlot>.allocate(capacity: 4)
  let swapSlots = UnsafeMutableBufferPointer<SwapSlot>.allocate(capacity: 4)
  let swapImage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 4096, alignment: 16)
  let keyBytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 32)
  let frameScratch = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 4096 + 512)
  let compressedScratch = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 4096)
  let nonceScratch = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 24)
  let tableEntries = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: 4096)
  let poolPointer = UnsafeMutablePointer<CompressedSegment>.allocate(capacity: 1)
  let ledgerPointer = UnsafeMutablePointer<SwapLedger>.allocate(capacity: 1)
  let keyPointer = UnsafeMutablePointer<BootSwapKey>.allocate(capacity: 1)
  let tablePointer = UnsafeMutablePointer<PageMatchTable>.allocate(capacity: 1)
  let workspacePointer = UnsafeMutablePointer<ZstdWorkspace>.allocate(capacity: 1)
  let providers: MemoryBackingProviders

  init?() {
    poolBytes.initializeMemory(as: UInt8.self, repeating: 0)
    compressedSlots.initialize(repeating: CompressedSlot())
    swapSlots.initialize(repeating: SwapSlot())
    swapImage.initializeMemory(as: UInt8.self, repeating: 0)
    keyBytes.initialize(repeating: 0x53)
    frameScratch.initialize(repeating: 0)
    compressedScratch.initialize(repeating: 0)
    nonceScratch.initialize(repeating: 0)
    tableEntries.initialize(repeating: 0)
    let poolStorage = UnsafeMutableBufferPointer(
      start: poolBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), count: poolBytes.count)
    guard let pool = CompressedSegment(
      identity: 41, storage: poolStorage, slots: compressedSlots),
      let key = BootSwapKey(key: keyBytes),
      let table = PageMatchTable(tableEntries)
    else { return nil }
    poolPointer.initialize(to: consume pool)
    ledgerPointer.initialize(to: SwapLedger(slots: swapSlots))
    keyPointer.initialize(to: consume key)
    tablePointer.initialize(to: table)
    workspacePointer.initialize(to: ZstdWorkspace())
    let ledger = ledgerPointer
    let image = swapImage
    let stride = 4096
    providers = MemoryBackingProviders(
      compressedPool: poolPointer, swapLedger: ledgerPointer,
      swapKey: UnsafePointer(keyPointer),
      frameScratch: frameScratch, compressedScratch: compressedScratch,
      nonceScratch: nonceScratch,
      swapInput: { slot in
        guard slot >= 0, slot < 4, let metadata = ledger.pointee.metadata(slot),
          let base = image.baseAddress
        else { return nil }
        return UnsafeRawBufferPointer(
          start: base + slot * stride, count: metadata.compressedBytes)
      },
      swapOutput: { slot in
        guard slot >= 0, slot < 4, let base = image.baseAddress else { return nil }
        return UnsafeMutableBufferPointer(
          start: (base + slot * stride).assumingMemoryBound(to: UInt8.self), count: stride)
      },
      matchTable: tablePointer, zstdWorkspace: workspacePointer)
  }

  deinit {
    workspacePointer.deinitialize(count: 1)
    workspacePointer.deallocate()
    tablePointer.deinitialize(count: 1)
    tablePointer.deallocate()
    keyPointer.deinitialize(count: 1)
    keyPointer.deallocate()
    ledgerPointer.deinitialize(count: 1)
    ledgerPointer.deallocate()
    poolPointer.deinitialize(count: 1)
    poolPointer.deallocate()
    tableEntries.deinitialize()
    tableEntries.deallocate()
    nonceScratch.deinitialize()
    nonceScratch.deallocate()
    compressedScratch.deinitialize()
    compressedScratch.deallocate()
    frameScratch.deinitialize()
    frameScratch.deallocate()
    keyBytes.deinitialize()
    keyBytes.deallocate()
    swapImage.deallocate()
    swapSlots.deinitialize()
    swapSlots.deallocate()
    compressedSlots.deinitialize()
    compressedSlots.deallocate()
    poolBytes.deallocate()
  }
}


extension MemoryCallTests {
  func testCompositionBackingProvidersDriveObjectCalls() {
    guard let backing = BackingProviderHarness() else {
      XCTFail("backing harness")
      return
    }
    let storage = HarnessStorage()
    guard let context = storage.makeContext(backingProviders: backing.providers) else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let page: UInt64 = 4096
    let created = invoke(&provider, TarwinCall.memoryCreate, [2 * page, 0])
    XCTAssertEqual(created.status, 0)
    guard let koid = context.koidByHandle[created.first],
      let object = context.memory.object(forKoid: koid)
    else {
      XCTFail("object")
      return
    }
    let input = [UInt8](repeating: 0x61, count: Int(page))
    XCTAssertTrue(input.withUnsafeBytes {
      context.memory.objects.write(object, offset: 0, from: $0)
    })
    XCTAssertTrue(context.memory.objects.compressPage(
      object, page: 0, tagged: false, scratch: backing.compressedScratch,
      pool: &backing.poolPointer.pointee, table: &backing.tablePointer.pointee))
    XCTAssertEqual(context.memory.objects.pageCompressed(object, page: 0), true)
    XCTAssertEqual(context.memory.backgroundCompactionStep(coldThreshold: 0), .noCandidate)
    XCTAssertTrue(context.memory.ageMemoryColdness())
    XCTAssertEqual(context.memory.zstdRecompressionCandidate(coldThreshold: 127)?.page, 0)
    XCTAssertEqual(context.memory.backgroundCompactionStep(coldThreshold: 127), .recompressed)
    XCTAssertEqual(context.memory.backgroundCompactionStep(coldThreshold: 255), .noCandidate)

    // The syscall provider has no per-operation backing closures in this
    // test: composition-owned providers must be enough to restore compressed
    // contents, copy them into slices, and write through them.
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryRead, [created.first, 0, 0x200, 1]).status, 0)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x200], 0x61)

    let slice = invoke(&provider, TarwinCall.memorySlice, [created.first, 0, page, 1])
    XCTAssertEqual(slice.status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryRead, [slice.first, 0, 0x300, 1]).status, 0)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x300], 0x61)

    context.flatMemoryBox.bytes[0x180] = 0x7e
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryWrite, [created.first, 0, 0x180, 1]).status, 0)
    XCTAssertTrue(context.memory.objects.compressPage(
      object, page: 0, tagged: false, scratch: backing.compressedScratch,
      pool: &backing.poolPointer.pointee, table: &backing.tablePointer.pointee))
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryRead, [created.first, 0, 0x400, 1]).status, 0)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x400], 0x7e)

    let mapping = invoke(
      &provider, TarwinCall.memoryMap, [created.first, 0, 2 * page, 1, 0, UInt64(1) << 43])
    XCTAssertEqual(mapping.status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryCommit, [mapping.first, 2 * page]).status, 0)
    XCTAssertEqual(context.memory.objects.committedBytes(object, pageRange: 0..<2), 2 * page)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryRead, [created.first, 0, 0x500, 1]).status, 0)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x500], 0x7e)
  }

  func testCompositionBackingProvidersResizeDecommitAndReclaim() {
    guard let backing = BackingProviderHarness() else {
      XCTFail("backing harness")
      return
    }
    let storage = HarnessStorage()
    guard let context = storage.makeContext(backingProviders: backing.providers) else {
      XCTFail("context")
      return
    }
    var provider = MemorySyncCalls(context)
    let page: UInt64 = 4096
    let created = invoke(&provider, TarwinCall.memoryCreate, [2 * page, 1])
    XCTAssertEqual(created.status, 0)
    guard let koid = context.koidByHandle[created.first],
      let object = context.memory.object(forKoid: koid)
    else {
      XCTFail("object")
      return
    }
    let input = [UInt8](repeating: 0x62, count: Int(page))
    XCTAssertTrue(input.withUnsafeBytes {
      context.memory.objects.write(object, offset: Int(page), from: $0)
    })
    XCTAssertTrue(context.memory.objects.compressPage(
      object, page: 1, tagged: false, scratch: backing.compressedScratch,
      pool: &backing.poolPointer.pointee, table: &backing.tablePointer.pointee))
    let usedBefore = backing.poolPointer.pointee.usedBytes
    XCTAssertGreaterThan(usedBefore, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryResize, [created.first, page]).status, 0)
    XCTAssertEqual(backing.poolPointer.pointee.usedBytes, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryResize, [created.first, 2 * page]).status, 0)

    XCTAssertTrue(input.withUnsafeBytes {
      context.memory.objects.write(object, offset: Int(page), from: $0)
    })
    XCTAssertTrue(context.memory.objects.compressPage(
      object, page: 1, tagged: false, scratch: backing.compressedScratch,
      pool: &backing.poolPointer.pointee, table: &backing.tablePointer.pointee))
    let mapping = invoke(
      &provider, TarwinCall.memoryMap, [created.first, page, page, 1, 0, (UInt64(1) << 43) + 4 * page])
    XCTAssertEqual(mapping.status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryDecommit, [mapping.first, page]).status, 0)
    XCTAssertEqual(backing.poolPointer.pointee.usedBytes, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryRead, [created.first, page, 0x600, 1]).status, 0)
    XCTAssertEqual(context.flatMemoryBox.bytes[0x600], 0)

    XCTAssertTrue(input.withUnsafeBytes {
      context.memory.objects.write(object, offset: 0, from: $0)
    })
    XCTAssertNotNil(context.memory.reclaimStep(device: .laptop, coldThreshold: 0))
  }
}

private struct TestTable: MatchTable {
  var slots = [UInt16](repeating: 0, count: 4096)
  mutating func clear() { slots = Array(repeating: 0, count: 4096) }
  func previous(_ bucket: UInt16) -> UInt16 { slots[Int(bucket)] }
  mutating func record(_ bucket: UInt16, positionPlusOne: UInt16) {
    slots[Int(bucket)] = positionPlusOne
  }
}

extension MemoryCallTests {
  /// A copy-on-write snapshot shares its parent's frames, so the parent's
  /// writable translations are taken away first; a snapshot whose writers
  /// cannot be stopped is not made.
  func testACopyOnWriteSnapshotFirstStopsTheWritersOfItsParent() {
    let storage = HarnessStorage()
    guard let context = storage.makeContext() else { return XCTFail("context") }
    var provider = MemorySyncCalls(context)
    let parent = invoke(&provider, TarwinCall.memoryCreate, [2 * 4096, 0])
    XCTAssertEqual(parent.status, 0)

    // A shared slice is the same memory: nobody's write permission changes.
    XCTAssertEqual(invoke(&provider, TarwinCall.memorySlice, [parent.first, 0, 4096, 0]).status, 0)
    XCTAssertTrue(context.revokedWritableRanges.isEmpty)

    XCTAssertEqual(
      invoke(&provider, TarwinCall.memorySlice, [parent.first, 4096, 4096, 1]).status, 0)
    XCTAssertEqual(context.revokedWritableRanges.count, 1)
    XCTAssertEqual(context.revokedWritableRanges.last?.offset, 4096)
    XCTAssertEqual(context.revokedWritableRanges.last?.length, 4096)

    let privateMap = [
      parent.first, 0, 4096, MemoryCallConstants.protectionRead, MemoryCallConstants.mapPrivate,
      UInt64(1) << 43,
    ]
    XCTAssertEqual(invoke(&provider, TarwinCall.memoryMap, privateMap).status, 0)
    XCTAssertEqual(context.revokedWritableRanges.count, 2)
    XCTAssertEqual(context.revokedWritableRanges.last?.offset, 0)
    XCTAssertEqual(context.revokedWritableRanges.last?.length, 2 * 4096)

    context.writableRevocationSucceeds = false
    let privateViews = context.memory.internalObjectCount()
    XCTAssertNotEqual(
      invoke(&provider, TarwinCall.memorySlice, [parent.first, 4096, 4096, 1]).status, 0)
    XCTAssertNotEqual(invoke(&provider, TarwinCall.memoryMap, privateMap).status, 0)
    XCTAssertEqual(context.memory.internalObjectCount(), privateViews)
  }
}
