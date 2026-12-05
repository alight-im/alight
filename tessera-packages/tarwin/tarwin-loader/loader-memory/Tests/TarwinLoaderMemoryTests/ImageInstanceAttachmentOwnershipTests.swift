import XCTest
@testable import TarwinLoaderMemory
import TarwinLoader
import TarwinMM
import TarwinSecurity

private struct OwnershipMachine: ImageMemoryMachine {
  mutating func readImagePage(
    fileOffset: UInt64, into frame: UnsafeMutableBufferPointer<UInt8>
  ) -> Bool { false }
  mutating func revokeTranslations(
    space: UnsafePointer<UserAddressSpace>, base: UInt64, size: UInt64)
  {}
  mutating func destroyCodeObject(_ object: MemoryObjectHandle) {}
}

/// The memory manager storage `ImageInstanceMapping` needs, in memory the
/// test owns. No object is created: only the object space's page geometry is
/// part of this test.
private final class OwnershipMemoryWorld {
  static let page = 16384
  let objects: UnsafeMutablePointer<MemoryObjectSpace>
  private var releases: [() -> Void] = []

  init() throws {
    let records = UnsafeMutableBufferPointer<MemoryObjectRecord>.allocate(capacity: 1)
    records.initialize(repeating: MemoryObjectRecord())
    let entries = UnsafeMutableBufferPointer<MemoryObjectPage>.allocate(capacity: 1)
    entries.initialize(repeating: MemoryObjectPage())
    let slots = UnsafeMutableBufferPointer<MemoryPageSlot>.allocate(capacity: 1)
    slots.initialize(repeating: MemoryPageSlot())
    let index = UnsafeMutablePointer<MemoryObjectSpaceIndex>.allocate(capacity: 1)
    index.initialize(to: MemoryObjectSpaceIndex())
    let bytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Self.page, alignment: Self.page)
    bytes.initializeMemory(as: UInt8.self, repeating: 0)
    objects = UnsafeMutablePointer<MemoryObjectSpace>.allocate(capacity: 1)
    guard
      let made = MemoryObjectSpace(
        objects: records, entries: entries, pages: slots, bytes: bytes, index: index,
        pageCapacity: 1, pageSize: Self.page)
    else { throw CancellationError() }
    objects.initialize(to: made)
    releases.append { [objects] in
      objects.deinitialize(count: 1)
      objects.deallocate()
      records.deallocate()
      entries.deallocate()
      slots.deallocate()
      index.deallocate()
      bytes.deallocate()
    }
  }

  deinit { for release in releases.reversed() { release() } }

  func process() throws -> UnsafePointer<UserAddressSpace> {
    let mappings = UnsafeMutableBufferPointer<MappingRecord>.allocate(capacity: 1)
    mappings.initialize(repeating: MappingRecord())
    let reservations = UnsafeMutableBufferPointer<ReservationRecord>.allocate(capacity: 1)
    reservations.initialize(repeating: ReservationRecord())
    let index = UnsafeMutablePointer<UserAddressSpaceIndex>.allocate(capacity: 1)
    index.initialize(to: UserAddressSpaceIndex())
    let space = UnsafeMutablePointer<UserAddressSpace>.allocate(capacity: 1)
    guard
      let made = UserAddressSpace(
        mappings: mappings, reservations: reservations, index: index,
        architecture: .aarch64, userBits: 47)
    else { throw CancellationError() }
    space.initialize(to: made)
    releases.append {
      space.deinitialize(count: 1)
      space.deallocate()
      mappings.deallocate()
      reservations.deallocate()
      index.deallocate()
    }
    return UnsafePointer(space)
  }
}

/// One signed image with one AArch64 code page. Only its executable segment
/// is needed; the signature structure is what `NativeExecutableSegment`
/// inspects and verifies.
private func codeSegment() throws -> NativeExecutableSegment {
  var file = [UInt8](repeating: 0, count: 0x9000)
  func put(_ value: UInt64, _ at: Int, _ bytes: Int) {
    for i in 0..<bytes { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
  }
  put(0x464c_457f, 0, 4)
  file[4...6] = [2, 1, 1]
  put(3, 16, 2)
  put(UInt64(ElfMachine.aarch64), 18, 2)
  put(1, 20, 4)
  put(0x4000, 24, 8)
  put(64, 32, 8)
  put(64, 52, 2)
  put(56, 54, 2)
  put(2, 56, 2)
  func program(_ index: Int, _ type: UInt64, _ flags: UInt64, _ offset: UInt64,
    _ address: UInt64, _ bytes: UInt64)
  {
    let at = 64 + index * 56
    put(type, at, 4)
    put(flags, at + 4, 4)
    put(offset, at + 8, 8)
    put(address, at + 16, 8)
    put(bytes, at + 32, 8)
    put(bytes, at + 40, 8)
    put(type == 1 ? 0x4000 : 1, at + 48, 8)
  }
  program(0, 1, 5, 0x4000, 0x4000, 0x100)
  let noteStart = 0x8000
  var notePosition = noteStart
  func note(_ type: UInt64, _ desc: [UInt8], _ patch: ((Int) -> Void)? = nil) {
    let at = notePosition
    put(8, at, 4)
    put(UInt64(desc.count), at + 4, 4)
    put(type, at + 8, 4)
    file[at + 12..<at + 20] = Array("Tessera\0".utf8)[...]
    file[at + 20..<at + 20 + desc.count] = desc[...]
    patch?(at + 20)
    notePosition += 20 + ((desc.count + 3) & ~3)
  }
  var buildIDAt = 0
  note(1, [UInt8](repeating: 0, count: 32)) { buildIDAt = $0 }
  let chain = Array(#"{"ed25519":["AQ==","Ag=="],"mldsa65":["Aw==","Ag=="]}"#.utf8)
  var signature = [UInt8](repeating: 0, count: 8 + chain.count + 64 + 3309)
  signature[0] = 0x54; signature[1] = 0x53; signature[2] = 0x47; signature[3] = 0x31
  for i in 0..<4 { signature[4 + i] = UInt8(truncatingIfNeeded: chain.count >> (8 * i)) }
  signature[8..<8 + chain.count] = chain[...]
  note(2, signature)
  note(3, Array("[]".utf8))
  note(4, [26, 11, 1, 26, 11, 1, 26, 11, 1])
  func field(_ name: String) -> [UInt8] { [UInt8(name.utf8.count), 0] + Array(name.utf8) }
  let features =
    "crc lse lse2 rdm rcpc rcpc2 jscvt fcma dotprod frintts flagm flagm2 sb ssbs bti pauth fp16"
    .split(separator: " ").map(String.init).sorted()
  note(5, field("aarch64.base") + [UInt8(features.count), 0] + features.flatMap(field) + [1, 1])
  note(7, [0, 0])
  program(1, 4, 4, UInt64(noteStart), 0, UInt64(notePosition - noteStart))
  for i in 0x100..<0x180 { file[0x4000 + i] = UInt8(truncatingIfNeeded: i) }

  let zero = BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0)
  let root = try file.withUnsafeBytes { bytes in
    let image = try XCTUnwrap(inspectELF(
      bytes, target: ElfMachine.aarch64, addressLimit: 1 << 32,
      finalized: false, requiresEntry: true))
    var stack = [BlakeCv](repeating: zero, count: 54)
    return try stack.withUnsafeMutableBufferPointer {
      try XCTUnwrap(nativeSigningID(bytes, image: image, scratch: $0))
    }
  }
  let words = [root.w0, root.w1, root.w2, root.w3, root.w4, root.w5, root.w6, root.w7]
  for word in 0..<8 {
    for byte in 0..<4 {
      file[buildIDAt + word * 4 + byte] = UInt8(truncatingIfNeeded: words[word] >> (byte * 8))
    }
  }
  return try file.withUnsafeBytes { fileBytes in
    let image = try XCTUnwrap(
      inspectELF(
        fileBytes, target: ElfMachine.aarch64, addressLimit: 1 << 32,
        finalized: false, requiresEntry: true))
    var nodes = [BlakeCv](
      repeating: zero, count: try XCTUnwrap(NativePageIndex.capacity(fileBytes: file.count)))
    let index = try nodes.withUnsafeMutableBufferPointer {
      try XCTUnwrap(NativePageIndex(file: fileBytes, image: image, storage: $0))
    }
    return try XCTUnwrap(
      NativeExecutableSegment(file: fileBytes, image: image, programHeader: 64, index: index))
  }
}

// An attachment index is reusable across instances whose tables are shared.
// A mapping made for one cached instance must not accept another instance's
// live attachment merely because the element index is valid in the shared
// table.
final class ImageInstanceAttachmentOwnershipTests: XCTestCase {
  func testAMappingRefusesAnAttachmentOwnedByAnotherCachedInstance() throws {
    let segment = try codeSegment()
    let world = try OwnershipMemoryWorld()
    let space = try world.process()
    let nodes = UnsafeMutableBufferPointer<ImageSharingCacheNode>.allocate(capacity: 2)
    nodes.initialize(repeating: ImageSharingCacheNode())
    let codes = UnsafeMutableBufferPointer<ImageCodeState>.allocate(capacity: 2)
    codes.initialize(repeating: ImageCodeState())
    let datas = UnsafeMutableBufferPointer<ImageDataState>.allocate(capacity: 2)
    datas.initialize(repeating: ImageDataState())
    let records = UnsafeMutableBufferPointer<ImageInstanceRecord>.allocate(capacity: 2)
    records.initialize(repeating: ImageInstanceRecord())
    let attachments = UnsafeMutableBufferPointer<ImageAttachment>.allocate(capacity: 2)
    attachments.initialize(repeating: ImageAttachment())
    let frame = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: OwnershipMemoryWorld.page)
    frame.initialize(repeating: 0)
    defer {
      frame.deallocate()
      attachments.deallocate()
      records.deallocate()
      datas.deallocate()
      codes.deallocate()
      nodes.deallocate()
    }
    guard
      let madeCache = ImageInstanceCache(
        nodes: nodes, codes: codes, datas: datas, records: records, attachments: attachments)
    else {
      XCTFail("the cache fixture refused its storage")
      return
    }
    var cache = madeCache
    func hold(_ week: UInt8) throws -> ImageInstanceHold {
      let train = try XCTUnwrap(LoaderTrainVersion(year: 26, month: 11, week: week))
      guard case .held(let hold) = cache.acquire(segment, runningTrain: train) else {
        XCTFail("the cache fixture refused an instance")
        throw CancellationError()
      }
      return hold
    }
    let first = try hold(1)
    let second = try hold(2)
    let slot = try XCTUnwrap(ImageInstanceAttachments.attach(
      space: space, base: 0, state: first.storage.code,
      attachments: first.storage.attachments, reserved: first.storage.reservedAttachment))

    var mapping = try XCTUnwrap(ImageInstanceMapping(
      code: segment, objects: UnsafePointer(world.objects), state: first.storage.code,
      attachments: first.storage.attachments, attachment: slot, frame: frame,
      machine: OwnershipMachine()))
    XCTAssertNil(ImageInstanceMapping(
      code: segment, objects: UnsafePointer(world.objects), state: second.storage.code,
      attachments: first.storage.attachments, attachment: slot, frame: frame,
      machine: OwnershipMachine()))

    _ = mapping.detach()
    _ = cache.release(first)
    _ = cache.release(second)
  }

  // A process token names one attachment generation, not only a slot. When a
  // detached cache element is reserved by a later load of the same instance,
  // the older token must not map or detach that newer attachment.
  func testAReusedCachedAttachmentRejectsAStaleProcessToken() throws {
    let segment = try codeSegment()
    let world = try OwnershipMemoryWorld()
    let space = try world.process()
    let nodes = UnsafeMutableBufferPointer<ImageSharingCacheNode>.allocate(capacity: 1)
    nodes.initialize(repeating: ImageSharingCacheNode())
    let codes = UnsafeMutableBufferPointer<ImageCodeState>.allocate(capacity: 1)
    codes.initialize(repeating: ImageCodeState())
    let datas = UnsafeMutableBufferPointer<ImageDataState>.allocate(capacity: 1)
    datas.initialize(repeating: ImageDataState())
    let records = UnsafeMutableBufferPointer<ImageInstanceRecord>.allocate(capacity: 1)
    records.initialize(repeating: ImageInstanceRecord())
    let attachments = UnsafeMutableBufferPointer<ImageAttachment>.allocate(capacity: 3)
    attachments.initialize(repeating: ImageAttachment())
    let frame = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: OwnershipMemoryWorld.page)
    frame.initialize(repeating: 0)
    defer {
      frame.deallocate()
      attachments.deallocate()
      records.deallocate()
      datas.deallocate()
      codes.deallocate()
      nodes.deallocate()
    }
    guard
      let madeCache = ImageInstanceCache(
        nodes: nodes, codes: codes, datas: datas, records: records, attachments: attachments)
    else {
      XCTFail("the cache fixture refused its storage")
      return
    }
    var cache = madeCache
    func hold() throws -> ImageInstanceHold {
      let train = try XCTUnwrap(LoaderTrainVersion(year: 26, month: 11, week: 1))
      guard case .held(let hold) = cache.acquire(segment, runningTrain: train) else {
        XCTFail("the cache fixture refused an instance")
        throw CancellationError()
      }
      return hold
    }

    let oldHold = try hold()
    let survivingHold = try hold()
    let slot = try XCTUnwrap(oldHold.storage.reservedAttachment)
    _ = try XCTUnwrap(ImageInstanceAttachments.attach(
      space: space, base: 0, state: oldHold.storage.code,
      attachments: oldHold.storage.attachments, reserved: slot))
    let oldSerial = attachments[slot].reservation
    var oldMapping = try XCTUnwrap(ImageInstanceMapping(
      code: segment, objects: UnsafePointer(world.objects), state: oldHold.storage.code,
      attachments: oldHold.storage.attachments, attachment: slot, frame: frame,
      attachmentSerial: oldSerial, machine: OwnershipMachine()))
    _ = oldMapping.detach()
    _ = cache.release(oldHold)

    let reusedHold = try hold()
    XCTAssertEqual(reusedHold.storage.reservedAttachment, Optional(slot))
    _ = try XCTUnwrap(ImageInstanceAttachments.attach(
      space: space, base: 0, state: reusedHold.storage.code,
      attachments: reusedHold.storage.attachments, reserved: slot))
    let reusedSerial = attachments[slot].reservation
    XCTAssertNotEqual(reusedSerial, oldSerial)
    let reference = CodeSigningReference(slot: 0, generation: 0)
    let stale = ImageProcessInstance(
      image: reference, attachment: slot, attachmentSerial: oldSerial)
    let current = ImageProcessInstance(
      image: reference, attachment: slot, attachmentSerial: reusedSerial)
    XCTAssertNil(ImageInstanceMapping(
      of: stale, code: segment, objects: UnsafePointer(world.objects),
      storage: reusedHold.storage, frame: frame, machine: OwnershipMachine()))
    var currentMapping = try XCTUnwrap(ImageInstanceMapping(
      of: current, code: segment, objects: UnsafePointer(world.objects),
      storage: reusedHold.storage, frame: frame, machine: OwnershipMachine()))

    _ = currentMapping.detach()
    _ = cache.release(reusedHold)
    _ = cache.release(survivingHold)
  }

  // An instance-owned table has no cache serials. It still gives each reuse
  // of an attachment a fresh serial, so the same stale-token confusion is
  // closed outside the cache composition too.
  func testAReusedInstanceOwnedAttachmentRejectsAStaleSerial() throws {
    let segment = try codeSegment()
    let world = try OwnershipMemoryWorld()
    let space = try world.process()
    let state = UnsafeMutablePointer<ImageCodeState>.allocate(capacity: 1)
    state.initialize(to: ImageCodeState())
    let attachments = UnsafeMutableBufferPointer<ImageAttachment>.allocate(capacity: 1)
    attachments.initialize(repeating: ImageAttachment())
    let frame = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: OwnershipMemoryWorld.page)
    frame.initialize(repeating: 0)
    defer {
      frame.deallocate()
      attachments.deallocate()
      state.deallocate()
    }

    let firstSlot = try XCTUnwrap(ImageInstanceAttachments.attach(
      space: space, base: 0, state: state, attachments: attachments))
    let firstSerial = attachments[firstSlot].reservation
    _ = ImageInstanceAttachments.release(firstSlot, state: state, attachments: attachments)
    let slot = try XCTUnwrap(ImageInstanceAttachments.attach(
      space: space, base: 0, state: state, attachments: attachments))
    let serial = attachments[slot].reservation
    XCTAssertNotEqual(serial, firstSerial)
    XCTAssertNil(ImageInstanceMapping(
      code: segment, objects: UnsafePointer(world.objects), state: state,
      attachments: attachments, attachment: slot, frame: frame,
      attachmentSerial: firstSerial, machine: OwnershipMachine()))
    var mapping = try XCTUnwrap(ImageInstanceMapping(
      code: segment, objects: UnsafePointer(world.objects), state: state,
      attachments: attachments, attachment: slot, frame: frame,
      attachmentSerial: serial, machine: OwnershipMachine()))
    _ = mapping.detach()
  }

  // A mapping is ownership of one attachment generation for as long as the
  // value exists, not only a check at construction. Once that attachment is
  // released and its element is attached again, the stale mapping must not
  // publish through, clear scratch of, withdraw, or detach the newer
  // generation.
  func testAStaleMappingCannotActOnAReusedAttachmentGeneration() throws {
    let segment = try codeSegment()
    let world = try OwnershipMemoryWorld()
    let space = try world.process()
    let state = UnsafeMutablePointer<ImageCodeState>.allocate(capacity: 1)
    state.initialize(to: ImageCodeState())
    let attachments = UnsafeMutableBufferPointer<ImageAttachment>.allocate(capacity: 1)
    attachments.initialize(repeating: ImageAttachment())
    let frame = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: OwnershipMemoryWorld.page)
    frame.initialize(repeating: 0)
    defer {
      frame.deallocate()
      attachments.deallocate()
      state.deallocate()
    }

    let firstSlot = try XCTUnwrap(ImageInstanceAttachments.attach(
      space: space, base: 0, state: state, attachments: attachments))
    var stale = try XCTUnwrap(ImageInstanceMapping(
      code: segment, objects: UnsafePointer(world.objects), state: state,
      attachments: attachments, attachment: firstSlot, frame: frame,
      machine: OwnershipMachine()))
    _ = ImageInstanceAttachments.release(firstSlot, state: state, attachments: attachments)
    let slot = try XCTUnwrap(ImageInstanceAttachments.attach(
      space: space, base: 0, state: state, attachments: attachments))
    XCTAssertEqual(slot, firstSlot)

    frame[0] = 0x5a
    XCTAssertFalse(stale.publishCodePage(pageRVA: segment.rva, frame: frame))
    XCTAssertNil(state.pointee.object)
    XCTAssertEqual(stale.populatedPages, 0)
    stale.discardCodePage(frame)
    XCTAssertEqual(frame[0], 0x5a)
    XCTAssertFalse(stale.detach())
    XCTAssertNotNil(attachments[slot].space)

    var current = try XCTUnwrap(ImageInstanceMapping(
      code: segment, objects: UnsafePointer(world.objects), state: state,
      attachments: attachments, attachment: slot, frame: frame,
      attachmentSerial: attachments[slot].reservation, machine: OwnershipMachine()))
    XCTAssertTrue(current.publishCodePage(pageRVA: segment.rva, frame: frame))
    XCTAssertNotNil(state.pointee.object)
    stale.withdraw()
    XCTAssertNotNil(state.pointee.object)
    XCTAssertEqual(state.pointee.populatedPages, 1)

    // The normal lifecycle is narrower: the last process's mapping detaches
    // its attachment, then unloads the instance before the cache hold or
    // attachment element can be reused.
    XCTAssertTrue(current.detach())
    current.withdraw()
    XCTAssertNil(state.pointee.object)
    XCTAssertEqual(state.pointee.populatedPages, 0)
  }

  // Withdrawal after detach belongs only to the detach that removed the
  // instance's last process. A process that left while another remained must
  // not keep instance-wide rollback authority in its stale mapping value.
  func testANonLastDetachedMappingCannotWithdrawSharedCode() throws {
    let segment = try codeSegment()
    let world = try OwnershipMemoryWorld()
    let space = try world.process()
    let state = UnsafeMutablePointer<ImageCodeState>.allocate(capacity: 1)
    state.initialize(to: ImageCodeState())
    let attachments = UnsafeMutableBufferPointer<ImageAttachment>.allocate(capacity: 2)
    attachments.initialize(repeating: ImageAttachment())
    let frame = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: OwnershipMemoryWorld.page)
    frame.initialize(repeating: 0)
    defer {
      frame.deallocate()
      attachments.deallocate()
      state.deallocate()
    }

    let firstSlot = try XCTUnwrap(ImageInstanceAttachments.attach(
      space: space, base: 0, state: state, attachments: attachments))
    let secondSlot = try XCTUnwrap(ImageInstanceAttachments.attach(
      space: space, base: 0, state: state, attachments: attachments))
    var first = try XCTUnwrap(ImageInstanceMapping(
      code: segment, objects: UnsafePointer(world.objects), state: state,
      attachments: attachments, attachment: firstSlot, frame: frame,
      machine: OwnershipMachine()))
    var second = try XCTUnwrap(ImageInstanceMapping(
      code: segment, objects: UnsafePointer(world.objects), state: state,
      attachments: attachments, attachment: secondSlot, frame: frame,
      machine: OwnershipMachine()))

    XCTAssertTrue(first.publishCodePage(pageRVA: segment.rva, frame: frame))
    XCTAssertFalse(first.detach())
    first.withdraw()
    XCTAssertNotNil(state.pointee.object)
    XCTAssertEqual(state.pointee.populatedPages, 1)

    XCTAssertTrue(second.detach())
    second.withdraw()
    XCTAssertNil(state.pointee.object)
    XCTAssertEqual(state.pointee.populatedPages, 0)
  }

  // The frame that verification proved is the only frame publication may
  // write into the code object. A same-sized foreign frame is neither
  // published nor cleared as rollback scratch.
  func testCodePublicationAcceptsOnlyThePinnedPageInFrame() throws {
    let segment = try codeSegment()
    let world = try OwnershipMemoryWorld()
    let space = try world.process()
    let state = UnsafeMutablePointer<ImageCodeState>.allocate(capacity: 1)
    state.initialize(to: ImageCodeState())
    let attachments = UnsafeMutableBufferPointer<ImageAttachment>.allocate(capacity: 1)
    attachments.initialize(repeating: ImageAttachment())
    let frame = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: OwnershipMemoryWorld.page)
    frame.initialize(repeating: 0)
    let foreign = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: OwnershipMemoryWorld.page)
    foreign.initialize(repeating: 0)
    defer {
      foreign.deallocate()
      frame.deallocate()
      attachments.deallocate()
      state.deallocate()
    }

    let slot = try XCTUnwrap(ImageInstanceAttachments.attach(
      space: space, base: 0, state: state, attachments: attachments))
    var mapping = try XCTUnwrap(ImageInstanceMapping(
      code: segment, objects: UnsafePointer(world.objects), state: state,
      attachments: attachments, attachment: slot, frame: frame,
      machine: OwnershipMachine()))

    XCTAssertFalse(mapping.publishCodePage(pageRVA: segment.rva, frame: foreign))
    XCTAssertEqual(mapping.populatedPages, 0)
    foreign[0] = 0x5a
    mapping.discardCodePage(foreign)
    XCTAssertEqual(foreign[0], 0x5a)

    XCTAssertTrue(mapping.publishCodePage(pageRVA: segment.rva, frame: frame))
    XCTAssertEqual(mapping.populatedPages, 1)
    _ = mapping.detach()
  }

  // The attachment base is part of the mapping's page-in geometry. A base
  // so high that the code object's end wraps is not a mapping failure after
  // pages are published: the mapping itself is never made.
  func testAMappingRefusesAnAttachmentWhoseCodeExtentWraps() throws {
    let segment = try codeSegment()
    let world = try OwnershipMemoryWorld()
    let space = try world.process()
    let state = UnsafeMutablePointer<ImageCodeState>.allocate(capacity: 1)
    state.initialize(to: ImageCodeState())
    let attachments = UnsafeMutableBufferPointer<ImageAttachment>.allocate(capacity: 1)
    attachments.initialize(repeating: ImageAttachment())
    let frame = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: OwnershipMemoryWorld.page)
    frame.initialize(repeating: 0)
    defer {
      frame.deallocate()
      attachments.deallocate()
      state.deallocate()
    }

    let page = UInt64(OwnershipMemoryWorld.page)
    let highBase = UInt64.max - (UInt64.max % page)
    let slot = try XCTUnwrap(ImageInstanceAttachments.attach(
      space: space, base: highBase, state: state, attachments: attachments))
    XCTAssertEqual(attachments[slot].base, highBase)
    XCTAssertNil(ImageInstanceMapping(
      code: segment, objects: UnsafePointer(world.objects), state: state,
      attachments: attachments, attachment: slot, frame: frame,
      machine: OwnershipMachine()))
    _ = ImageInstanceAttachments.release(slot, state: state, attachments: attachments)
  }

  // Page-in ownership is a three-way separation proof: the page frame,
  // witness output and immutable chaining-value input. Each overlapping pair
  // is refused before any population read or write.
  func testPageInMemoryOwnershipRejectsEveryOverlappingPair() throws {
    let frame = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 4096)
    frame.initialize(repeating: 0)
    let witness = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
    witness.initializeMemory(as: UInt8.self, repeating: 0)
    let nodes = UnsafeMutableBufferPointer<BlakeCv>.allocate(capacity: 1)
    nodes.initialize(repeating: BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0))
    defer {
      nodes.deallocate()
      witness.deallocate()
      frame.deallocate()
    }

    XCTAssertTrue(imagePageInMemoryOwnership(
      frame: frame, witnessScratch: witness, nodes: UnsafeBufferPointer(nodes)))
    XCTAssertFalse(imagePageInMemoryOwnership(
      frame: frame,
      witnessScratch: UnsafeMutableRawBufferPointer(start: frame.baseAddress, count: 32),
      nodes: UnsafeBufferPointer(nodes)))

    let nodeInFrame = UnsafeBufferPointer(
      start: UnsafeRawPointer(frame.baseAddress)?.bindMemory(to: BlakeCv.self, capacity: 1),
      count: 1)
    XCTAssertFalse(imagePageInMemoryOwnership(
      frame: frame, witnessScratch: witness, nodes: nodeInFrame))

    let witnessAtNodes = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(nodes.baseAddress), count: 32)
    XCTAssertFalse(imagePageInMemoryOwnership(
      frame: frame, witnessScratch: witnessAtNodes, nodes: UnsafeBufferPointer(nodes)))

    let image = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
    image.initializeMemory(as: UInt8.self, repeating: 0)
    defer { image.deallocate() }
    XCTAssertTrue(imageCodePageInMemoryOwnership(
      file: UnsafeRawBufferPointer(image), frame: frame, witnessScratch: witness,
      nodes: UnsafeBufferPointer(nodes)))
    let frameInImage = UnsafeMutableBufferPointer<UInt8>(
      start: image.baseAddress?.assumingMemoryBound(to: UInt8.self), count: 4096)
    XCTAssertFalse(imageCodePageInMemoryOwnership(
      file: UnsafeRawBufferPointer(image), frame: frameInImage, witnessScratch: witness,
      nodes: UnsafeBufferPointer(nodes)))
    let witnessInImage = UnsafeMutableRawBufferPointer(
      start: image.baseAddress, count: 64)
    XCTAssertFalse(imageCodePageInMemoryOwnership(
      file: UnsafeRawBufferPointer(image), frame: frame, witnessScratch: witnessInImage,
      nodes: UnsafeBufferPointer(nodes)))
  }

  // Page-in scratch is also outside the mutable instance bookkeeping the
  // population itself advances: a frame, witness output or chaining-value
  // input inside the code state or attachment table is refused before the
  // first witness or storage byte is produced.
  func testPageInMemoryOwnershipRejectsPinnedInstanceStateAliases() throws {
    let frame = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 4096)
    frame.initialize(repeating: 0)
    let witness = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
    witness.initializeMemory(as: UInt8.self, repeating: 0)
    let nodes = UnsafeMutableBufferPointer<BlakeCv>.allocate(capacity: 1)
    nodes.initialize(repeating: BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0))
    let state = UnsafeMutablePointer<ImageCodeState>.allocate(capacity: 1)
    state.initialize(to: ImageCodeState())
    let attachments = UnsafeMutableBufferPointer<ImageAttachment>.allocate(capacity: 1)
    attachments.initialize(repeating: ImageAttachment())
    defer {
      attachments.deallocate()
      state.deallocate()
      nodes.deallocate()
      witness.deallocate()
      frame.deallocate()
    }

    XCTAssertTrue(imageInstancePageInMemoryOwnership(
      frame: frame, witnessScratch: witness, nodes: UnsafeBufferPointer(nodes),
      state: state, attachments: attachments))

    let frameOverState = UnsafeMutableBufferPointer<UInt8>(
      start: UnsafeMutableRawPointer(state).assumingMemoryBound(to: UInt8.self), count: 16)
    XCTAssertFalse(imageInstancePageInMemoryOwnership(
      frame: frameOverState, witnessScratch: witness, nodes: UnsafeBufferPointer(nodes),
      state: state, attachments: attachments))

    let witnessOverAttachments = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(try XCTUnwrap(attachments.baseAddress)), count: 16)
    XCTAssertFalse(imageInstancePageInMemoryOwnership(
      frame: frame, witnessScratch: witnessOverAttachments, nodes: UnsafeBufferPointer(nodes),
      state: state, attachments: attachments))

    let nodesOverState = UnsafeBufferPointer<BlakeCv>(
      start: UnsafeRawPointer(state).bindMemory(to: BlakeCv.self, capacity: 1), count: 1)
    XCTAssertFalse(imageInstancePageInMemoryOwnership(
      frame: frame, witnessScratch: witness, nodes: nodesOverState,
      state: state, attachments: attachments))
  }

  // Loader-write staging and the page-in frame are outputs. Neither may
  // overlap the immutable image, the protection plan read across sealing
  // and rollback, or each other.
  func testLoadMemoryOwnershipRejectsEveryWritableOverlap() throws {
    let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 1024, alignment: 16)
    backing.initializeMemory(as: UInt8.self, repeating: 0)
    defer { backing.deallocate() }
    func raw(_ offset: Int, _ count: Int) -> UnsafeRawBufferPointer {
      UnsafeRawBufferPointer(start: backing.baseAddress! + offset, count: count)
    }
    func mutableRaw(_ offset: Int, _ count: Int) -> UnsafeMutableRawBufferPointer {
      UnsafeMutableRawBufferPointer(start: backing.baseAddress! + offset, count: count)
    }
    func typed(_ offset: Int, _ count: Int) -> UnsafeMutableBufferPointer<UInt8> {
      UnsafeMutableBufferPointer(
        start: (backing.baseAddress! + offset).assumingMemoryBound(to: UInt8.self), count: count)
    }
    let file = raw(0, 256)
    let staging = mutableRaw(256, 128)
    let frame = typed(512, 128)
    let planStorage = typed(768, 128)
    let protections = UnsafeBufferPointer(planStorage)

    XCTAssertTrue(imageProcessLoadMemoryOwnership(
      file: file, protections: protections, staging: staging, frame: frame))
    XCTAssertTrue(imageDataWriteMemoryOwnership(file: file, staging: staging))

    let stagingOverFile = mutableRaw(128, 128)
    XCTAssertFalse(imageDataWriteMemoryOwnership(file: file, staging: stagingOverFile))
    XCTAssertFalse(imageProcessLoadMemoryOwnership(
      file: file, protections: protections, staging: stagingOverFile, frame: frame))
    XCTAssertFalse(imageProcessLoadMemoryOwnership(
      file: file, protections: protections, staging: mutableRaw(704, 128), frame: frame))
    XCTAssertFalse(imageProcessLoadMemoryOwnership(
      file: file, protections: protections, staging: staging, frame: typed(128, 64)))
    XCTAssertFalse(imageProcessLoadMemoryOwnership(
      file: file, protections: protections, staging: staging, frame: typed(832, 64)))
    XCTAssertFalse(imageProcessLoadMemoryOwnership(
      file: file, protections: protections, staging: staging, frame: typed(320, 64)))
  }

  // Instance loading also owns pinned state, not only byte buffers: the two
  // instance states, protected record, process data and shared attachment
  // table must be disjoint from one another and from file, plan, staging and
  // frame memory for both the load and its rollback.
  func testPinnedInstanceAndProcessStateOwnershipIsExact() throws {
    let world = try OwnershipMemoryWorld()
    let space = try world.process()
    let code = UnsafeMutablePointer<ImageCodeState>.allocate(capacity: 1)
    code.initialize(to: ImageCodeState())
    let data = UnsafeMutablePointer<ImageDataState>.allocate(capacity: 1)
    data.initialize(to: ImageDataState())
    let record = UnsafeMutablePointer<ImageInstanceRecord>.allocate(capacity: 1)
    record.initialize(to: ImageInstanceRecord())
    let process = UnsafeMutablePointer<ImageProcessData>.allocate(capacity: 1)
    process.initialize(to: ImageProcessData())
    let attachments = UnsafeMutableBufferPointer<ImageAttachment>.allocate(capacity: 2)
    attachments.initialize(repeating: ImageAttachment())
    defer {
      attachments.deallocate()
      process.deinitialize(count: 1)
      process.deallocate()
      record.deinitialize(count: 1)
      record.deallocate()
      data.deinitialize(count: 1)
      data.deallocate()
      code.deinitialize(count: 1)
      code.deallocate()
    }
    let storage = ImageInstanceStorage(
      code: code, data: data, attachments: attachments, record: record, reservedAttachment: 0)
    let target = ImageProcessTarget(space: space, base: 0, data: process)

    let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 1024, alignment: 16)
    backing.initializeMemory(as: UInt8.self, repeating: 0)
    defer { backing.deallocate() }
    let file = UnsafeRawBufferPointer(start: backing.baseAddress!, count: 256)
    let staging = UnsafeMutableRawBufferPointer(start: backing.baseAddress! + 256, count: 256)
    let frameStart = (backing.baseAddress! + 512).assumingMemoryBound(to: UInt8.self)
    let frame = UnsafeMutableBufferPointer(start: frameStart, count: 128)
    let planStart = (backing.baseAddress! + 768).assumingMemoryBound(to: UInt8.self)
    let protections = UnsafeBufferPointer(start: planStart, count: 128)

    XCTAssertTrue(imageInstancePinnedMemoryOwnership(storage: storage, target: target))
    XCTAssertTrue(imageProcessLoadPinnedMemoryOwnership(
      file: file, protections: protections, staging: staging, frame: frame,
      storage: storage, target: target))
    XCTAssertTrue(imageProcessUnloadPinnedMemoryOwnership(
      protections: protections, frame: frame, storage: storage, target: target))

    // Staging inside the protected instance record would let the binder's
    // input memory rewrite the exact state rollback later reads.
    let stagingOverRecord = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(record), count: 32)
    XCTAssertFalse(imageProcessLoadPinnedMemoryOwnership(
      file: file, protections: protections, staging: stagingOverRecord, frame: frame,
      storage: storage, target: target))

    // A page frame inside the attachment table would make page-in bookkeeping
    // overwrite the generation-checked ownership token of another process.
    let frameOverAttachments = UnsafeMutableBufferPointer<UInt8>(
      start: UnsafeMutableRawPointer(attachments.baseAddress)?.assumingMemoryBound(to: UInt8.self),
      count: 16)
    XCTAssertFalse(imageProcessUnloadPinnedMemoryOwnership(
      protections: protections, frame: frameOverAttachments,
      storage: storage, target: target))
  }

  // The state extents themselves are pairwise exclusive: even with all byte
  // inputs valid, instance state overlapping process state is not a load.
  func testOverlappingPinnedInstanceStateIsRefused() {
    func align(_ value: Int, _ alignment: Int) -> Int {
      (value + alignment - 1) & ~(alignment - 1)
    }
    let codeAt = 0
    let dataAt = align(
      MemoryLayout<ImageCodeState>.stride, MemoryLayout<ImageDataState>.alignment)
    // The process record starts inside the data state rather than after it.
    let processAt = dataAt + 8
    var end = dataAt + MemoryLayout<ImageDataState>.stride
    end = max(end, processAt + MemoryLayout<ImageProcessData>.stride)
    let recordAt = align(end, MemoryLayout<ImageInstanceRecord>.alignment)
    end = recordAt + MemoryLayout<ImageInstanceRecord>.stride
    let attachmentAt = align(end, MemoryLayout<ImageAttachment>.alignment)
    end = attachmentAt + MemoryLayout<ImageAttachment>.stride

    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: end, alignment: 64)
    defer { raw.deallocate() }
    func pointer<T>(_ type: T.Type, at offset: Int) -> UnsafeMutablePointer<T> {
      (raw.baseAddress! + offset).assumingMemoryBound(to: T.self)
    }
    let code = pointer(ImageCodeState.self, at: codeAt)
    let data = pointer(ImageDataState.self, at: dataAt)
    let record = pointer(ImageInstanceRecord.self, at: recordAt)
    let process = pointer(ImageProcessData.self, at: processAt)
    let attachments = UnsafeMutableBufferPointer<ImageAttachment>(
      start: pointer(ImageAttachment.self, at: attachmentAt), count: 1)

    // Only address extents are inspected here; the space pointer itself is
    // not dereferenced by the ownership proof.
    let space = UnsafeRawPointer(raw.baseAddress!).assumingMemoryBound(to: UserAddressSpace.self)
    let storage = ImageInstanceStorage(
      code: code, data: data, attachments: attachments, record: record, reservedAttachment: 0)
    let target = ImageProcessTarget(space: space, base: 0, data: process)
    XCTAssertFalse(imageInstancePinnedMemoryOwnership(storage: storage, target: target))
  }

}
