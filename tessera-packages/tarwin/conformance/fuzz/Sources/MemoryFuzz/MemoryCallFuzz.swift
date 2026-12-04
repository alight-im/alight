import FuzzCore
import TarwinABI
import TarwinMM
import TarwinMMCalls
import TarwinObject
import TarwinSyscall

/// Coverage-guided malformed-input exercise of the synchronous Memory calls
/// (Tarwin sections 10.3, 13.3 and 13.4). The input decodes to a bounded
/// sequence of object and address-space operations; the oracle is an
/// independent byte model of the objects plus the exact mapping inventory the
/// operations create. Valid operations are normalized so the fixed harness
/// always has the resources they need: a refusal, a lost byte, a nonzero
/// extension, aliasing between a copy-on-write slice and its parent, or a
/// mapping query that disagrees with the operation is then a kernel defect
/// rather than an artifact of the input. Deliberately malformed arity and
/// handles must never succeed.
private final class MemoryFuzzFlatMemory {
  var bytes: [UInt64: UInt8] = [:]
}

private final class MemoryFuzzContext: MemoryCallContext {
  var compositionPtr: UnsafeMutablePointer<MemoryComposition>?
  var spacePtr: UnsafeMutablePointer<UserAddressSpace>?
  let flat = MemoryFuzzFlatMemory()
  var headers: [UnsafeMutablePointer<ObjectHeader>] = []
  var ids = KoidSource()
  var cellStorage: UnsafeMutableBufferPointer<HandleCell>?
  var tablePtr: UnsafeMutablePointer<HandleTable>?
  var objects: [UInt64: UnsafePointer<ObjectHeader>] = [:]
  var koidByHandle: [UInt64: UInt64] = [:]
  var handlesReleased = false

  var memory: MemoryComposition {
    _read { yield compositionPtr!.pointee }
    _modify { yield &compositionPtr!.pointee }
  }

  func setupHandles() {
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 64)
    cellStorage = cells
    guard let table = HandleTable(storage: cells, salt: 0x4d) else { return }
    let pointer = UnsafeMutablePointer<HandleTable>.allocate(capacity: 1)
    pointer.initialize(to: consume table)
    tablePtr = pointer
  }

  func pinCaller(_ visit: (HandleReadView) -> PinResult) -> PinResult {
    guard let table = tablePtr else { return .invalidHandle }
    return visit(table.pointee.reader)
  }

  func callerEntitlements() -> UInt64 { TarwinEntitlement.validMask }

  func copyIn(address: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool {
    for index in output.indices {
      guard let byte = flat.bytes[address + UInt64(index)] else { return false }
      output[index] = byte
    }
    return true
  }

  func copyOut(address: UInt64, from input: UnsafeRawBufferPointer) -> Bool {
    for index in input.indices { flat.bytes[address + UInt64(index)] = input[index] }
    return true
  }

  func installHandle(_ header: UnsafePointer<ObjectHeader>, rights: UInt64) -> UInt64? {
    guard let table = tablePtr,
      case .installed(let name) = table.pointee.install(header, rights: rights)
    else { return nil }
    return name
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

  func discardMintedMemory(_ handle: UInt64) -> Bool {
    guard let table = tablePtr else { return false }
    let closed = table.pointee.close(handle) { self.retire($0) }
    if closed { koidByHandle.removeValue(forKey: handle) }
    return closed
  }

  func acquireFileBacking(_ header: UnsafePointer<ObjectHeader>) -> MemoryFileBacking? { nil }
  func releaseFileBacking(_ backing: MemoryFileBacking) {}
  func cloneMemoryObject(_ object: MemoryObjectHandle) -> MemoryObjectHandle? {
    memory.cloneObject(object)
  }

  func destroyMemoryObject(_ object: MemoryObjectHandle) -> Bool {
    memory.destroyObject(object)
  }

  func retire(_ object: UnsafePointer<ObjectHeader>) {}

  func withCallerSpace<R>(_ body: (borrowing UserAddressSpace) -> R) -> R {
    body(spacePtr!.pointee)
  }

  func objectRangeIsMapped(_ object: MemoryObjectHandle, offset: UInt64, length: UInt64) -> Bool {
    spacePtr!.pointee.objectRangeIsMapped(object, offset: offset, length: length)
  }
}

/// Fixed backing store for one evaluation. Everything is explicit storage,
/// as in the kernel composition, but is released again when one input has
/// been judged so a long fuzz run does not accumulate harness memory.
private final class MemoryFuzzFixture {
  static let objectCapacity = 12
  static let pageCapacity = 4
  static let pageSlots = 80
  static let pageSize = 4096

  let context = MemoryFuzzContext()
  private let objectStorage = UnsafeMutableBufferPointer<MemoryObjectRecord>.allocate(capacity: objectCapacity)
  private let entryStorage = UnsafeMutableBufferPointer<MemoryObjectPage>.allocate(capacity: objectCapacity * pageCapacity)
  private let pageStorage = UnsafeMutableBufferPointer<MemoryPageSlot>.allocate(capacity: pageSlots)
  private let byteStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: pageSlots * pageSize, alignment: pageSize)
  private let mappingStorage = UnsafeMutableBufferPointer<MappingRecord>.allocate(capacity: 16)
  private let reservationStorage = UnsafeMutableBufferPointer<ReservationRecord>.allocate(capacity: 4)
  private let bindingStorage = UnsafeMutableBufferPointer<MemoryComposition.Binding>.allocate(capacity: 24)
  private let internalStorage = UnsafeMutableBufferPointer<MemoryComposition.InternalObject>.allocate(capacity: 12)
  private var compositionPtr: UnsafeMutablePointer<MemoryComposition>?
  private var spacePtr: UnsafeMutablePointer<UserAddressSpace>?
  private var memoryIndexPtr: UnsafeMutablePointer<MemoryObjectSpaceIndex>?
  private var addressIndexPtr: UnsafeMutablePointer<UserAddressSpaceIndex>?
  private(set) var ready = false

  init() {
    objectStorage.initialize(repeating: MemoryObjectRecord())
    entryStorage.initialize(repeating: MemoryObjectPage())
    pageStorage.initialize(repeating: MemoryPageSlot())
    byteStorage.baseAddress?.initializeMemory(as: UInt8.self, repeating: 0, count: byteStorage.count)
    mappingStorage.initialize(repeating: MappingRecord())
    reservationStorage.initialize(repeating: ReservationRecord())
    bindingStorage.initialize(repeating: MemoryComposition.Binding())
    internalStorage.initialize(repeating: MemoryComposition.InternalObject())

    let memoryIndex = UnsafeMutablePointer<MemoryObjectSpaceIndex>.allocate(capacity: 1)
    memoryIndex.initialize(to: MemoryObjectSpaceIndex())
    memoryIndexPtr = memoryIndex
    let addressIndex = UnsafeMutablePointer<UserAddressSpaceIndex>.allocate(capacity: 1)
    addressIndex.initialize(to: UserAddressSpaceIndex())
    addressIndexPtr = addressIndex

    guard let objects = MemoryObjectSpace(
      objects: objectStorage, entries: entryStorage, pages: pageStorage,
      bytes: byteStorage, index: memoryIndex, pageCapacity: Self.pageCapacity,
      pageSize: Self.pageSize),
      let space = UserAddressSpace(
        mappings: mappingStorage, reservations: reservationStorage,
        index: addressIndex, architecture: .x64, userBits: 47)
    else { return }

    let composition = MemoryComposition(
      objects: objects, bindings: bindingStorage, internalObjects: internalStorage)
    let compositionPointer = UnsafeMutablePointer<MemoryComposition>.allocate(capacity: 1)
    compositionPointer.initialize(to: composition)
    compositionPtr = compositionPointer
    let spacePointer = UnsafeMutablePointer<UserAddressSpace>.allocate(capacity: 1)
    spacePointer.initialize(to: consume space)
    spacePtr = spacePointer
    context.compositionPtr = compositionPointer
    context.spacePtr = spacePointer
    context.setupHandles()
    ready = context.tablePtr != nil
  }

  deinit {
    context.compositionPtr = nil
    context.spacePtr = nil
    if let compositionPtr {
      compositionPtr.deinitialize(count: 1)
      compositionPtr.deallocate()
    }
    if let spacePtr {
      spacePtr.deinitialize(count: 1)
      spacePtr.deallocate()
    }
    if let tablePtr = context.tablePtr {
      tablePtr.deinitialize(count: 1)
      tablePtr.deallocate()
    }
    for header in context.headers {
      header.deinitialize(count: 1)
      header.deallocate()
    }
    if let cells = context.cellStorage { cells.deallocate() }
    if let memoryIndexPtr {
      memoryIndexPtr.deinitialize(count: 1)
      memoryIndexPtr.deallocate()
    }
    if let addressIndexPtr {
      addressIndexPtr.deinitialize(count: 1)
      addressIndexPtr.deallocate()
    }
    objectStorage.deallocate()
    entryStorage.deallocate()
    pageStorage.deallocate()
    byteStorage.deallocate()
    mappingStorage.deallocate()
    reservationStorage.deallocate()
    bindingStorage.deallocate()
    internalStorage.deallocate()
  }
}

private struct MemoryFuzzModelObject {
  var handle: UInt64
  var bytes: [UInt8]
  var resizable: Bool
  var sliceConnected: Bool
}

private struct MemoryFuzzMapping {
  var base: UInt64
  var objectIndex: Int
  var objectOffset: UInt64
  var length: UInt64
  var protection: UInt64
}

private struct MemoryFuzzOperation {
  var opcode: UInt8
  var selector: UInt8
  var a: UInt16
  var b: UInt16
  var c: UInt16
  var flags: UInt8
  var mode: UInt8
  var padding: UInt16
}

private func memoryFuzzPattern(seed: UInt16, count: Int) -> [UInt8] {
  var word = UInt32(seed) &* 7477 &+ 0x9e35
  var output = [UInt8]()
  output.reserveCapacity(count)
  for index in 0..<count {
    word = word &* 1_664_525 &+ 1_013_904_223
    output.append(UInt8((word >> 16) & 0xff) ^ UInt8(index & 0x2f))
  }
  return output
}

private func encodeMemoryFuzzOperation(
  _ opcode: UInt8, _ selector: UInt8, _ a: UInt16, _ b: UInt16, _ c: UInt16,
  _ flags: UInt8, _ mode: UInt8, writer: inout FuzzWriter
) {
  writer.u8(opcode)
  writer.u8(selector)
  writer.u16(a)
  writer.u16(b)
  writer.u16(c)
  writer.u8(flags)
  writer.u8(mode)
  writer.u16(0)
}

/// The memory-call malformed-input target. Its operations are deliberately
/// semantic rather than a byte-for-byte private wire encoding: the call
/// provider itself performs the wire validation, while mutation explores the
/// operation lattice (sizes, order, slice/copy-on-write interleavings and
/// malformed handles) that a caller can produce through LibTessera.
public enum MemoryCallFuzz: FuzzTarget {
  public static let name = "memory-calls"
  public static let surface = "memory-system-calls"
  public static let maximumInputBytes = 1 + 32 * 12
  public static let failureVocabulary = [
    "harness-not-ready",
    "valid-create-refused", "created-object-not-zero", "valid-write-refused",
    "valid-read-refused", "read-data-mismatch", "valid-slice-refused",
    "slice-initial-data-mismatch", "slice-write-changed-parent",
    "parent-write-changed-slice", "valid-resize-refused", "resized-data-mismatch",
    "nonresizable-resize-succeeded", "malformed-arity-succeeded",
    "invalid-handle-succeeded", "valid-map-refused", "map-query-refused",
    "map-query-mismatch", "valid-protect-refused", "valid-unmap-refused",
    "unmapped-query-succeeded",
  ]

  private static func seedOperations(_ operations: [(UInt8, UInt8, UInt16, UInt16, UInt16, UInt8, UInt8)]) -> [UInt8] {
    var writer = FuzzWriter()
    writer.u8(UInt8(operations.count))
    for operation in operations {
      encodeMemoryFuzzOperation(
        operation.0, operation.1, operation.2, operation.3, operation.4,
        operation.5, operation.6, writer: &writer)
    }
    return writer.bytes
  }

  public static func seeds() -> [[UInt8]] {
    [
      // Create, verify zeroing, write, read, resize and read again.
      seedOperations([
        (0, 0, 1, 0, 0, 1, 0), (1, 0, 3, 91, 17, 0, 0), (2, 0, 3, 91, 17, 0, 0),
        (3, 0, 2, 0, 0, 0, 0), (2, 0, 3, 91, 17, 0, 0),
      ]),
      // Map shared memory, query it, change its protection and unmap it.
      seedOperations([
        (0, 0, 2, 0, 0, 1, 0), (1, 0, 0, 512, 31, 0, 0),
        (5, 0, 0, 1, 0, 2, 1), (6, 0, 0, 0, 0, 0, 0),
      ]),
      // Snapshot copy-on-write, then write both sides alternately.
      seedOperations([
        (0, 0, 2, 0, 0, 1, 0), (1, 0, 0, 300, 55, 0, 0), (4, 0, 0, 2, 0, 0, 1),
        (1, 0, 0, 80, 71, 0, 0), (1, 1, 0, 90, 72, 0, 0),
        (2, 0, 0, 96, 73, 0, 0), (2, 1, 0, 96, 73, 0, 0),
      ]),
      // Non-resizable refusal and the malformed-input gates.
      seedOperations([
        (0, 0, 1, 0, 0, 0, 0), (3, 0, 2, 0, 0, 0, 0), (7, 0, 0, 0, 0, 0, 0),
        (7, 0, 0, 0, 0, 0, 1),
      ]),
      // Capacity pressure, slices of slices and interleaved reads.
      seedOperations([
        (0, 0, 4, 0, 0, 1, 0), (1, 0, 0, 2048, 91, 0, 0), (4, 0, 0, 4, 0, 0, 1),
        (4, 1, 1, 2, 0, 0, 1), (1, 2, 0, 512, 92, 0, 0), (2, 0, 0, 1024, 93, 0, 0),
        (2, 1, 0, 1024, 93, 0, 0), (2, 2, 0, 1024, 93, 0, 0),
      ]),
    ]
  }

  private static func invoke(
    _ provider: inout MemorySyncCalls<MemoryFuzzContext>, _ number: UInt64, _ words: [UInt64]
  ) -> CallResult {
    words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
  }

  private static func readModelRange(
    provider: inout MemorySyncCalls<MemoryFuzzContext>, context: MemoryFuzzContext,
    objectIndex: Int, objects: [MemoryFuzzModelObject], offset: Int, length: Int,
    operation: Int, evaluation: inout FuzzEvaluation
  ) {
    let object = objects[objectIndex]
    let destination = UInt64(0x3300_0000 + operation * 0x1_0000)
    let result = invoke(
      &provider, TarwinCall.memoryRead,
      [object.handle, UInt64(offset), destination, UInt64(length)])
    guard result.status == 0 else {
      evaluation.fail("valid-read-refused")
      return
    }
    for index in 0..<length {
      let expected = object.bytes[offset + index]
      if context.flat.bytes[destination + UInt64(index)] != expected {
        evaluation.fail("read-data-mismatch")
        return
      }
    }
  }

  private static func verifyMappingQuery(
    provider: inout MemorySyncCalls<MemoryFuzzContext>, context: MemoryFuzzContext,
    mapping: MemoryFuzzMapping, objects: [MemoryFuzzModelObject], operation: Int,
    evaluation: inout FuzzEvaluation
  ) {
    let outputAddress = UInt64(0x5500_0000 + operation * 0x1_0000)
    let result = invoke(
      &provider, TarwinCall.memoryQuery, [mapping.base, outputAddress, 56])
    guard result.status == 0 else {
      evaluation.fail("map-query-refused")
      return
    }
    func wire64(_ offset: UInt64) -> UInt64? {
      var value: UInt64 = 0
      for index in 0..<8 {
        guard let byte = context.flat.bytes[outputAddress + offset + UInt64(index)] else { return nil }
        value |= UInt64(byte) << UInt64(8 * index)
      }
      return value
    }
    guard let base = wire64(0), let size = wire64(8), let protection = wire64(16),
      let koid = wire64(24), let objectOffset = wire64(32),
      base == mapping.base, size == mapping.length,
      protection & 0xffff_ffff == mapping.protection,
      koid == context.koidByHandle[objects[mapping.objectIndex].handle],
      objectOffset == mapping.objectOffset
    else {
      evaluation.fail("map-query-mismatch")
      return
    }
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "completed")
    let fixture = MemoryFuzzFixture()
    guard fixture.ready else {
      evaluation.fail("harness-not-ready")
      return evaluation
    }
    let context = fixture.context
    var provider = MemorySyncCalls(context)
    var objects: [MemoryFuzzModelObject] = []
    var mappings: [MemoryFuzzMapping] = []

    var reader = FuzzBytes(input)
    let count = min(32, Int(reader.u8()) % 33)
    var operations: [MemoryFuzzOperation] = []
    operations.reserveCapacity(count)
    for _ in 0..<count {
      operations.append(
        MemoryFuzzOperation(
          opcode: reader.u8(), selector: reader.u8(), a: reader.u16(), b: reader.u16(),
          c: reader.u16(), flags: reader.u8(), mode: reader.u8(), padding: reader.u16()))
    }

    for (operationIndex, operation) in operations.enumerated() {
      switch operation.opcode % 8 {
      case 0:
        evaluation.edge("create")
        guard objects.count < MemoryFuzzFixture.objectCapacity else {
          evaluation.edge("create:capacity")
          continue
        }
        let pages = 1 + Int(operation.a % UInt16(MemoryFuzzFixture.pageCapacity))
        let resizable = operation.flags & 1 != 0
        let result = invoke(
          &provider, TarwinCall.memoryCreate,
          [UInt64(pages * MemoryFuzzFixture.pageSize), resizable ? MemoryCallConstants.optionResizable : 0])
        guard result.status == 0 else {
          evaluation.fail("valid-create-refused")
          continue
        }
        let object = MemoryFuzzModelObject(
          handle: result.first, bytes: [UInt8](repeating: 0, count: pages * MemoryFuzzFixture.pageSize),
          resizable: resizable, sliceConnected: false)
        objects.append(object)
        // A create is zero-filled before anyone writes it.
        let zeroFillFailures = evaluation.failures.count
        readModelRange(
          provider: &provider, context: context, objectIndex: objects.count - 1,
          objects: objects, offset: 0, length: min(96, object.bytes.count),
          operation: operationIndex, evaluation: &evaluation)
        if evaluation.failures.count != zeroFillFailures {
          evaluation.fail("created-object-not-zero")
          evaluation.edge("create:bad-zero-fill")
        }

      case 1:
        evaluation.edge("write")
        guard !objects.isEmpty else { evaluation.edge("write:no-object"); continue }
        let objectIndex = Int(operation.selector) % objects.count
        var object = objects[objectIndex]
        let offset = Int(operation.a) % object.bytes.count
        let length = min(1 + Int(operation.b % 768), object.bytes.count - offset)
        let payload = memoryFuzzPattern(seed: operation.c, count: length)
        let source = UInt64(0x2200_0000 + operationIndex * 0x1_0000)
        for (index, byte) in payload.enumerated() { context.flat.bytes[source + UInt64(index)] = byte }
        let result = invoke(
          &provider, TarwinCall.memoryWrite,
          [object.handle, UInt64(offset), source, UInt64(length)])
        guard result.status == 0 else {
          evaluation.fail("valid-write-refused")
          continue
        }
        for index in 0..<length { object.bytes[offset + index] = payload[index] }
        objects[objectIndex] = object
        readModelRange(
          provider: &provider, context: context, objectIndex: objectIndex,
          objects: objects, offset: offset, length: length,
          operation: operationIndex, evaluation: &evaluation)

      case 2:
        evaluation.edge("read")
        guard !objects.isEmpty else { evaluation.edge("read:no-object"); continue }
        let objectIndex = Int(operation.selector) % objects.count
        let size = objects[objectIndex].bytes.count
        let offset = Int(operation.a) % size
        let length = min(1 + Int(operation.b % 768), size - offset)
        readModelRange(
          provider: &provider, context: context, objectIndex: objectIndex,
          objects: objects, offset: offset, length: length,
          operation: operationIndex, evaluation: &evaluation)

      case 3:
        evaluation.edge("resize")
        guard !objects.isEmpty else { evaluation.edge("resize:no-object"); continue }
        let candidates = objects.indices.filter { objectIndex in
          !objects[objectIndex].sliceConnected
            && !mappings.contains { mapping in mapping.objectIndex == objectIndex }
        }
        guard !candidates.isEmpty else { evaluation.edge("resize:all-slice-connected"); continue }
        let objectIndex = candidates[Int(operation.selector) % candidates.count]
        var object = objects[objectIndex]
        let pages = 1 + Int(operation.a % UInt16(MemoryFuzzFixture.pageCapacity))
        let newSize = pages * MemoryFuzzFixture.pageSize
        let result = invoke(&provider, TarwinCall.memoryResize, [object.handle, UInt64(newSize)])
        if !object.resizable {
          if result.status == 0 { evaluation.fail("nonresizable-resize-succeeded") }
          evaluation.edge("resize:nonresizable-refused")
          continue
        }
        guard result.status == 0 else {
          evaluation.fail("valid-resize-refused")
          continue
        }
        if newSize < object.bytes.count {
          object.bytes.removeSubrange(newSize...)
        } else if newSize > object.bytes.count {
          object.bytes += [UInt8](repeating: 0, count: newSize - object.bytes.count)
        }
        objects[objectIndex] = object
        let sample = min(256, object.bytes.count)
        let offset = object.bytes.count == sample ? 0 : Int(operation.c) % (object.bytes.count - sample + 1)
        let before = evaluation.failures.count
        readModelRange(
          provider: &provider, context: context, objectIndex: objectIndex,
          objects: objects, offset: offset, length: sample,
          operation: operationIndex, evaluation: &evaluation)
        if evaluation.failures.count != before { evaluation.fail("resized-data-mismatch") }

      case 4:
        evaluation.edge("slice")
        guard !objects.isEmpty, objects.count < MemoryFuzzFixture.objectCapacity else {
          evaluation.edge("slice:unavailable")
          continue
        }
        let parentIndex = Int(operation.selector) % objects.count
        var parent = objects[parentIndex]
        let parentPages = parent.bytes.count / MemoryFuzzFixture.pageSize
        let offsetPages = Int(operation.a) % parentPages
        let lengthPages = 1 + Int(operation.b) % (parentPages - offsetPages)
        let offset = offsetPages * MemoryFuzzFixture.pageSize
        let length = lengthPages * MemoryFuzzFixture.pageSize
        let result = invoke(
          &provider, TarwinCall.memorySlice,
          [parent.handle, UInt64(offset), UInt64(length), 1])
        guard result.status == 0 else {
          evaluation.fail("valid-slice-refused")
          continue
        }
        parent.sliceConnected = true
        objects[parentIndex] = parent
        let childBytes = Array(parent.bytes[offset..<(offset + length)])
        objects.append(
          MemoryFuzzModelObject(
            handle: result.first, bytes: childBytes, resizable: parent.resizable,
            sliceConnected: true))
        let childIndex = objects.count - 1
        let before = evaluation.failures.count
        readModelRange(
          provider: &provider, context: context, objectIndex: childIndex,
          objects: objects, offset: 0, length: min(256, length),
          operation: operationIndex, evaluation: &evaluation)
        if evaluation.failures.count != before { evaluation.fail("slice-initial-data-mismatch") }

        // Write one side and then the other. The model is a snapshot for
        // option 1, so neither write may appear in the other object.
        if length >= 2 {
          let childPayload = memoryFuzzPattern(seed: operation.c &+ 11, count: 2)
          let parentPayload = memoryFuzzPattern(seed: operation.c &+ 23, count: 2)
          let source = UInt64(0x4400_0000 + operationIndex * 0x1_0000)
          for index in 0..<2 {
            context.flat.bytes[source + UInt64(index)] = childPayload[index]
            context.flat.bytes[source + 0x100 + UInt64(index)] = parentPayload[index]
          }
          let childWrite = invoke(
            &provider, TarwinCall.memoryWrite, [result.first, 0, source, 2])
          let parentWrite = invoke(
            &provider, TarwinCall.memoryWrite,
            [parent.handle, UInt64(offset), source + 0x100, 2])
          if childWrite.status == 0 && parentWrite.status == 0 {
            objects[childIndex].bytes[0] = childPayload[0]
            objects[childIndex].bytes[1] = childPayload[1]
            objects[parentIndex].bytes[offset] = parentPayload[0]
            objects[parentIndex].bytes[offset + 1] = parentPayload[1]
            let childBefore = evaluation.failures.count
            readModelRange(
              provider: &provider, context: context, objectIndex: childIndex,
              objects: objects, offset: 0, length: 2,
              operation: operationIndex, evaluation: &evaluation)
            if evaluation.failures.count != childBefore { evaluation.fail("parent-write-changed-slice") }
            let parentBefore = evaluation.failures.count
            readModelRange(
              provider: &provider, context: context, objectIndex: parentIndex,
              objects: objects, offset: offset, length: 2,
              operation: operationIndex, evaluation: &evaluation)
            if evaluation.failures.count != parentBefore { evaluation.fail("slice-write-changed-parent") }
          } else {
            evaluation.fail("valid-write-refused")
          }
        }

      case 5:
        evaluation.edge("map")
        guard !objects.isEmpty, mappings.count < 8 else {
          evaluation.edge("map:unavailable")
          continue
        }
        let objectIndex = Int(operation.selector) % objects.count
        let object = objects[objectIndex]
        let objectPages = object.bytes.count / MemoryFuzzFixture.pageSize
        let offsetPages = Int(operation.a) % objectPages
        let lengthPages = 1 + Int(operation.b) % (objectPages - offsetPages)
        let objectOffset = UInt64(offsetPages * MemoryFuzzFixture.pageSize)
        let length = UInt64(lengthPages * MemoryFuzzFixture.pageSize)
        let protection: UInt64 = operation.mode & 1 == 0 ? 1 : 3
        // A nonzero hint is the lowest address the caller accepts, so this
        // valid operation does not depend on the composition's random draw.
        let result = invoke(
          &provider, TarwinCall.memoryMap,
          [object.handle, objectOffset, length, protection, 0, 0x1_0000_0000])
        guard result.status == 0 else {
          evaluation.fail("valid-map-refused")
          continue
        }
        var mapping = MemoryFuzzMapping(
          base: result.first, objectIndex: objectIndex, objectOffset: objectOffset,
          length: length, protection: protection)
        if operation.flags & 2 != 0 {
          let changedProtection: UInt64 = protection == 3 ? 1 : 3
          let changed = invoke(
            &provider, TarwinCall.memoryProtect,
            [mapping.base, mapping.length, changedProtection])
          guard changed.status == 0 else {
            evaluation.fail("valid-protect-refused")
            mappings.append(mapping)
            continue
          }
          mapping.protection = changedProtection
          evaluation.edge("protect")
        }
        mappings.append(mapping)
        verifyMappingQuery(
          provider: &provider, context: context, mapping: mapping, objects: objects,
          operation: operationIndex, evaluation: &evaluation)

      case 6:
        evaluation.edge("unmap")
        guard !mappings.isEmpty else { evaluation.edge("unmap:no-mapping"); continue }
        let mappingIndex = Int(operation.selector) % mappings.count
        let mapping = mappings[mappingIndex]
        let result = invoke(&provider, TarwinCall.memoryUnmap, [mapping.base, mapping.length])
        guard result.status == 0 else {
          evaluation.fail("valid-unmap-refused")
          continue
        }
        mappings.remove(at: mappingIndex)
        let outputAddress = UInt64(0x6600_0000 + operationIndex * 0x1_0000)
        let query = invoke(
          &provider, TarwinCall.memoryQuery, [mapping.base, outputAddress, 56])
        if query.status == 0 { evaluation.fail("unmapped-query-succeeded") }

      case 7:
        evaluation.edge("malformed")
        if operation.mode & 1 == 0 {
          // memoryRead has four words. Three must never dispatch as a valid call.
          let victim = objects.isEmpty ? UInt64(1) : objects[Int(operation.selector) % objects.count].handle
          let result = invoke(&provider, TarwinCall.memoryRead, [victim, 0, 0x2200_0000])
          if result.status == 0 { evaluation.fail("malformed-arity-succeeded") }
          evaluation.edge("malformed:arity")
        } else {
          // Handle zero is never valid (Tarwin section 9.3), even with a
          // well-formed in-range zero-length read.
          let result = invoke(&provider, TarwinCall.memoryRead, [0, 0, 0x3300_0000, 0])
          if result.status == 0 { evaluation.fail("invalid-handle-succeeded") }
          evaluation.edge("malformed:handle-zero")
        }

      default:
        // Values five and six are reserved in this target's operation lattice:
        // mutation reaches them without making the input meaningless.
        evaluation.edge("reserved-operation")
      }
    }
    return evaluation
  }
}
