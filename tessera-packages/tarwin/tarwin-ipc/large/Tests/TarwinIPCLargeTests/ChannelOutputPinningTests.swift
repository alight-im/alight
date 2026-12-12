import Foundation
import TarwinABI
import TarwinChannelCalls
import TarwinIPCLarge
import TarwinMM
import XCTest

let outputPinPageBytes = Int(getpagesize())

enum OutputMappingEvent: Equatable {
  case map(position: Int, frame: Int)
  case unmap(position: Int, count: Int)
  case settle
}

/// A host memory composition whose frames are file-backed shared memory and
/// whose window pages are fixed aliases of those frames. The physical frame
/// numbers handed to the primitive are fake kernel numbers, but every alias
/// is byte-identical with the object space's frame memory, so writes through
/// the window exercise the same ordering the production primitive requires.
final class OutputPinningHarness {
  static let frameBase: UInt64 = 0x0000_0002_0000_0000

  let frameCount: Int
  let windowPages: Int
  let bytes: UnsafeMutableRawBufferPointer
  let window: UnsafeMutableRawBufferPointer
  let composition = UnsafeMutablePointer<MemoryComposition>.allocate(capacity: 1)
  let addressSpace = UnsafeMutablePointer<UserAddressSpace>.allocate(capacity: 1)
  var mapping: LargeChannelOutputWindowMapping
  private let file: Int32
  private(set) var events: [OutputMappingEvent] = []
  var mapsLeft: Int? = nil

  init(objects: Int = 4, frames: Int = 32, windowPages: Int = 8) {
    self.frameCount = frames
    self.windowPages = windowPages
    var template = Array("/tmp/tarwin-output-pinning-XXXXXX".utf8CString)
    file = mkstemp(&template)
    precondition(file >= 0)
    unlink(template)
    precondition(ftruncate(file, off_t(frames * outputPinPageBytes)) == 0)
    let frameMemory = mmap(
      nil, frames * outputPinPageBytes, PROT_READ | PROT_WRITE, MAP_SHARED, file, 0)!
    precondition(frameMemory != MAP_FAILED)
    bytes = UnsafeMutableRawBufferPointer(start: frameMemory, count: frames * outputPinPageBytes)
    let reserved = mmap(
      nil, windowPages * outputPinPageBytes, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0)!
    precondition(reserved != MAP_FAILED)
    window = UnsafeMutableRawBufferPointer(start: reserved, count: windowPages * outputPinPageBytes)
    mapping = LargeChannelOutputWindowMapping(
      context: nil,
      map: { _, _, _ in false },
      unmap: { _, _, _ in },
      settle: { _ in })

    let objectPages = 8
    let records = UnsafeMutableBufferPointer<MemoryObjectRecord>.allocate(capacity: objects)
    let entries = UnsafeMutableBufferPointer<MemoryObjectPage>.allocate(
      capacity: objects * objectPages)
    let slots = UnsafeMutableBufferPointer<MemoryPageSlot>.allocate(capacity: frames)
    let objectIndex = UnsafeMutablePointer<MemoryObjectSpaceIndex>.allocate(capacity: 1)
    objectIndex.initialize(to: MemoryObjectSpaceIndex())
    let objectSpace = MemoryObjectSpace(
      objects: records, entries: entries, pages: slots, bytes: bytes, index: objectIndex,
      pageCapacity: objectPages, pageSize: outputPinPageBytes)!
    composition.initialize(
      to: MemoryComposition(
        objects: objectSpace,
        bindings: UnsafeMutableBufferPointer<MemoryComposition.Binding>.allocate(capacity: objects),
        internalObjects: UnsafeMutableBufferPointer<MemoryComposition.InternalObject>.allocate(
          capacity: 4)))

    let architecture: MemoryArchitecture = outputPinPageBytes == 16_384 ? .aarch64 : .x64
    let mappings = UnsafeMutableBufferPointer<MappingRecord>.allocate(capacity: 16)
    let reservations = UnsafeMutableBufferPointer<ReservationRecord>.allocate(capacity: 4)
    let userIndex = UnsafeMutablePointer<UserAddressSpaceIndex>.allocate(capacity: 1)
    addressSpace.initialize(
      to: UserAddressSpace(
        mappings: mappings, reservations: reservations, index: userIndex,
        architecture: architecture, userBits: 47)!)

    mapping = LargeChannelOutputWindowMapping(
      context: UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque()),
      map: { context, address, physical in
        Unmanaged<OutputPinningHarness>.fromOpaque(context!).takeUnretainedValue()
          .mapWindow(address, physical: physical)
      },
      unmap: { context, address, length in
        Unmanaged<OutputPinningHarness>.fromOpaque(context!).takeUnretainedValue()
          .unmapWindow(address, length: Int(length))
      },
      settle: { context in
        Unmanaged<OutputPinningHarness>.fromOpaque(context!).takeUnretainedValue()
          .events.append(.settle)
      })
  }

  deinit {
    munmap(window.baseAddress, window.count)
    munmap(bytes.baseAddress, bytes.count)
    close(file)
  }

  private func mapWindow(_ address: UInt, physical: UInt64) -> Bool {
    if let left = mapsLeft {
      guard left > 0 else { return false }
      mapsLeft = left - 1
    }
    let position = Int(address - UInt(bitPattern: window.baseAddress!)) / outputPinPageBytes
    let frame = Int((physical - Self.frameBase) / UInt64(outputPinPageBytes))
    precondition(position >= 0 && position < windowPages && frame >= 0 && frame < frameCount)
    let mapped = mmap(
      UnsafeMutableRawPointer(bitPattern: address), outputPinPageBytes, PROT_READ | PROT_WRITE,
      MAP_SHARED | MAP_FIXED, file, off_t(frame * outputPinPageBytes))
    precondition(mapped == UnsafeMutableRawPointer(bitPattern: address))
    events.append(.map(position: position, frame: frame))
    return true
  }

  private func unmapWindow(_ address: UInt, length: Int) {
    let position = Int(address - UInt(bitPattern: window.baseAddress!)) / outputPinPageBytes
    let count = length / outputPinPageBytes
    let unmapped = mmap(
      UnsafeMutableRawPointer(bitPattern: address), length, PROT_NONE,
      MAP_PRIVATE | MAP_ANON | MAP_FIXED, -1, 0)
    precondition(unmapped == UnsafeMutableRawPointer(bitPattern: address))
    events.append(.unmap(position: position, count: count))
  }

  var memory: MemoryComposition {
    _read { yield composition.pointee }
    _modify { yield &composition.pointee }
  }

  var userSpace: UserAddressSpace {
    _read { yield addressSpace.pointee }
  }

  func makeObject(pages: Int = 8) -> MemoryObjectHandle {
    memory.objects.create(kind: .anonymous, pages: pages)!
  }

  func map(
    _ object: MemoryObjectHandle, at base: UInt64, pages: Int,
    protection: MemoryProtection = .readWrite
  ) {
    XCTAssertNotNil(
      userSpace.map(
        space: memory.objects, object: object, objectOffset: 0,
        size: UInt64(pages * outputPinPageBytes), fixedBase: nil, dynamicBase: base,
        protection: protection, writeRight: protection == .readWrite, executeRight: false))
  }

  func mapObjectRange(
    _ object: MemoryObjectHandle, objectPage: Int, at base: UInt64, pages: Int,
    protection: MemoryProtection
  ) {
    XCTAssertNotNil(
      userSpace.map(
        space: memory.objects, object: object, objectOffset: UInt64(objectPage * outputPinPageBytes),
        size: UInt64(pages * outputPinPageBytes), fixedBase: nil, dynamicBase: base,
        protection: protection, writeRight: protection == .readWrite, executeRight: false))
  }

  func readByte(_ object: MemoryObjectHandle, offset: Int) -> UInt8? {
    var value: UInt8 = 0
    return withUnsafeMutableBytes(of: &value) { memory.readObject(object, offset: offset, into: $0) }
      ? value : nil
  }

  func writeByte(_ object: MemoryObjectHandle, offset: Int, value: UInt8) {
    var byte = value
    XCTAssertTrue(withUnsafeBytes(of: &byte) { memory.writeObject(object, offset: offset, from: $0) })
  }

  func pagePinned(_ object: MemoryObjectHandle, page: Int) -> Bool? {
    memory.objects.pageDebugState(object, page: page)?.pinned
  }
}

struct HarnessOutputMemory: LargeChannelOutputMemory {
  let memory: UnsafePointer<MemoryComposition>
  let addressSpace: UnsafePointer<UserAddressSpace>

  func withOutputMemory<R>(
    _ body: (borrowing MemoryComposition, borrowing UserAddressSpace) -> R
  ) -> R? {
    unsafe body(memory.pointee, addressSpace.pointee)
  }

  func userCopyTagsValid(pointer: UInt64, length: Int, write: Bool) -> Bool { true }
}

private struct RefusingOutputMemory: LargeChannelOutputMemory {
  func withOutputMemory<R>(
    _ body: (borrowing MemoryComposition, borrowing UserAddressSpace) -> R
  ) -> R? {
    nil
  }

  func userCopyTagsValid(pointer: UInt64, length: Int, write: Bool) -> Bool { false }
}

private final class OutputTagValidationBox {
  var pointers: [UInt64] = []
  var lengths: [Int] = []
  var writes: [Bool] = []
  var allow = true
}

private struct TagRecordingOutputMemory: LargeChannelOutputMemory {
  let base: HarnessOutputMemory
  let box: OutputTagValidationBox

  func withOutputMemory<R>(
    _ body: (borrowing MemoryComposition, borrowing UserAddressSpace) -> R
  ) -> R? {
    base.withOutputMemory(body)
  }

  func userCopyTagsValid(pointer: UInt64, length: Int, write: Bool) -> Bool {
    box.pointers.append(pointer)
    box.lengths.append(length)
    box.writes.append(write)
    return box.allow
  }
}

func makePinning(
  harness: OutputPinningHarness,
  records: UnsafeMutableBufferPointer<LargeChannelOutputPinFrame>
) -> LargeChannelOutputPinning<HarnessOutputMemory> {
  for index in records.indices {
    records.initializeElement(at: index, to: LargeChannelOutputPinFrame())
  }
  return LargeChannelOutputPinning(
    memory: HarnessOutputMemory(
      memory: UnsafePointer(harness.composition), addressSpace: UnsafePointer(harness.addressSpace)),
    frameBytes: UInt64(outputPinPageBytes), frameBase: OutputPinningHarness.frameBase,
    frames: records, mapping: harness.mapping)!
}

final class ChannelOutputPinningTests: XCTestCase {

  func testPinningSpaceInitializesAndDividesFixedSlotStorage() {
    let harness = OutputPinningHarness()
    let storage = UnsafeMutableBufferPointer<LargeChannelOutputPinFrame>.allocate(capacity: 6)
    let space = LargeChannelOutputPinningSpace(frames: storage, slots: 2, framesPerSlot: 3)!

    XCTAssertEqual(space.slots, 2)
    XCTAssertEqual(space.framesPerSlot, 3)
    XCTAssertNil(space.records(slot: -1))
    XCTAssertNil(space.records(slot: 2))
    let first = space.records(slot: 0)
    let second = space.records(slot: 1)
    XCTAssertEqual(first?.count, 3)
    XCTAssertEqual(second?.count, 3)
    if let firstBase = first?.baseAddress, let secondBase = second?.baseAddress {
      XCTAssertEqual(
        UInt(bitPattern: secondBase) - UInt(bitPattern: firstBase),
        UInt(3 * MemoryLayout<LargeChannelOutputPinFrame>.stride))
    } else {
      XCTFail("pinning slots have no storage")
    }

    let pinning = space.pinning(
      slot: 1,
      memory: HarnessOutputMemory(
        memory: UnsafePointer(harness.composition), addressSpace: UnsafePointer(harness.addressSpace)),
      frameBytes: UInt64(outputPinPageBytes), frameBase: OutputPinningHarness.frameBase,
      mapping: harness.mapping)
    XCTAssertNotNil(pinning)

    let wrong = UnsafeMutableBufferPointer<LargeChannelOutputPinFrame>.allocate(capacity: 5)
    if case .some = LargeChannelOutputPinningSpace(frames: wrong, slots: 2, framesPerSlot: 3) {
      XCTFail("pinning storage accepted the wrong fixed capacity")
    }

    let geometry = ChannelOutputGeometry(
      slots: 2, frameBytes: outputPinPageBytes,
      byteCapacityPerSlot: 2 * outputPinPageBytes, nameCapacityPerSlot: 8)!
    let geometricStorage = UnsafeMutableBufferPointer<LargeChannelOutputPinFrame>.allocate(
      capacity: geometry.frameWords)
    guard let geometric = LargeChannelOutputPinningSpace(frames: geometricStorage, geometry: geometry)
    else {
      XCTFail("geometry-shaped pinning storage was refused")
      return
    }
    XCTAssertEqual(geometric.slots, 2)
    XCTAssertEqual(
      geometric.framesPerSlot, geometry.byteFramesPerSlot + geometry.nameFramesPerSlot)
  }

  func testPinWritableResolvesBackingPublishesFramesAndReversesExactly() {
    let harness = OutputPinningHarness()
    let object = harness.makeObject()
    let userBase: UInt64 = 0x1_0000_0000
    harness.map(object, at: userBase, pages: 4)
    let records = UnsafeMutableBufferPointer<LargeChannelOutputPinFrame>.allocate(capacity: 4)
    var pinning = makePinning(harness: harness, records: records)
    let numbers = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 4)
    numbers.initialize(repeating: 0)

    let first = userBase + UInt64(outputPinPageBytes - 13)
    let span = first..<(first + 50)
    let count = pinning.pinWritable(
      span: span, window: harness.window, frameNumbers: numbers)

    XCTAssertEqual(count, 2)
    XCTAssertEqual(harness.events.count, 2)
    if case .map(let firstPosition, let firstFrame) = harness.events[0],
      case .map(let secondPosition, let secondFrame) = harness.events[1]
    {
      XCTAssertEqual(firstPosition, 0)
      XCTAssertEqual(secondPosition, 1)
      XCTAssertNotEqual(firstFrame, secondFrame)
    } else {
      XCTFail("pin did not publish two contiguous frames")
    }
    XCTAssertNotEqual(numbers[0], numbers[1])
    XCTAssertEqual(harness.pagePinned(object, page: 0), true)
    XCTAssertEqual(harness.pagePinned(object, page: 1), true)

    harness.window[outputPinPageBytes - 13] = 0x5a
    harness.window[outputPinPageBytes] = 0xa5
    XCTAssertEqual(harness.readByte(object, offset: outputPinPageBytes - 13), 0x5a)
    XCTAssertEqual(harness.readByte(object, offset: outputPinPageBytes), 0xa5)

    pinning.unpinWritable(
      window: harness.window,
      frameNumbers: UnsafeBufferPointer(start: numbers.baseAddress, count: 2))
    XCTAssertEqual(
      Array(harness.events.dropFirst(2)),
      [.unmap(position: 0, count: 2), .settle])
    XCTAssertEqual(harness.pagePinned(object, page: 0), false)
    XCTAssertEqual(harness.pagePinned(object, page: 1), false)
  }


  func testPinWritableResolvesCopyOnWriteIntoPrivateWritableBacking() {
    let harness = OutputPinningHarness()
    let parent = harness.makeObject()
    harness.writeByte(parent, offset: 17, value: 0x31)
    let clone = harness.memory.objects.clone(parent)!
    let userBase: UInt64 = 0x1_4000_0000
    harness.map(clone, at: userBase, pages: 1)
    let records = UnsafeMutableBufferPointer<LargeChannelOutputPinFrame>.allocate(capacity: 1)
    var pinning = makePinning(harness: harness, records: records)
    let numbers = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    numbers.initialize(repeating: 0)

    let count = pinning.pinWritable(
      span: userBase..<(userBase + UInt64(outputPinPageBytes)),
      window: harness.window, frameNumbers: numbers)

    XCTAssertEqual(count, 1)
    harness.window[17] = 0x32
    XCTAssertEqual(harness.readByte(clone, offset: 17), 0x32)
    XCTAssertEqual(harness.readByte(parent, offset: 17), 0x31)

    pinning.unpinWritable(
      window: harness.window,
      frameNumbers: UnsafeBufferPointer(start: numbers.baseAddress, count: 1))
    XCTAssertEqual(harness.pagePinned(clone, page: 0), false)
  }



  func testSerializationRefusalPublishesNothing() {
    let harness = OutputPinningHarness()
    let records = UnsafeMutableBufferPointer<LargeChannelOutputPinFrame>.allocate(capacity: 1)
    for index in records.indices {
      records.initializeElement(at: index, to: LargeChannelOutputPinFrame())
    }
    var pinning = LargeChannelOutputPinning(
      memory: RefusingOutputMemory(), frameBytes: UInt64(outputPinPageBytes),
      frameBase: OutputPinningHarness.frameBase, frames: records, mapping: harness.mapping)!
    let numbers = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    numbers.initialize(repeating: 0)

    XCTAssertNil(pinning.pinWritable(
      span: 0..<UInt64(outputPinPageBytes), window: harness.window, frameNumbers: numbers))
    XCTAssertTrue(harness.events.isEmpty)
  }

  func testPinWritableValidatesWriteTagsAndCanonicalizesTheTaggedSpan() {
    let harness = OutputPinningHarness()
    let object = harness.makeObject()
    let userBase: UInt64 = 0x1_6000_0000
    harness.map(object, at: userBase, pages: 1)
    let box = OutputTagValidationBox()
    let memory = TagRecordingOutputMemory(
      base: HarnessOutputMemory(
        memory: UnsafePointer(harness.composition), addressSpace: UnsafePointer(harness.addressSpace)),
      box: box)
    let records = UnsafeMutableBufferPointer<LargeChannelOutputPinFrame>.allocate(capacity: 1)
    for index in records.indices {
      records.initializeElement(at: index, to: LargeChannelOutputPinFrame())
    }
    var pinning = LargeChannelOutputPinning(
      memory: memory, frameBytes: UInt64(outputPinPageBytes),
      frameBase: OutputPinningHarness.frameBase, frames: records, mapping: harness.mapping)!
    let numbers = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    numbers.initialize(repeating: 0)
    let tagged = userBase | (UInt64(5) << 56)

    let count = pinning.pinWritable(
      span: tagged..<(tagged + 24), window: harness.window, frameNumbers: numbers)

    XCTAssertEqual(count, 1)
    XCTAssertEqual(box.pointers, [tagged])
    XCTAssertEqual(box.lengths, [24])
    XCTAssertEqual(box.writes, [true])
    harness.window[3] = 0x63
    XCTAssertEqual(harness.readByte(object, offset: 3), 0x63)
    pinning.unpinWritable(
      window: harness.window,
      frameNumbers: UnsafeBufferPointer(start: numbers.baseAddress, count: 1))
  }

  func testPinWritableTagRefusalPublishesNothing() {
    let harness = OutputPinningHarness()
    let object = harness.makeObject()
    let userBase: UInt64 = 0x1_7000_0000
    harness.map(object, at: userBase, pages: 1)
    let box = OutputTagValidationBox()
    box.allow = false
    let memory = TagRecordingOutputMemory(
      base: HarnessOutputMemory(
        memory: UnsafePointer(harness.composition), addressSpace: UnsafePointer(harness.addressSpace)),
      box: box)
    let records = UnsafeMutableBufferPointer<LargeChannelOutputPinFrame>.allocate(capacity: 1)
    for index in records.indices {
      records.initializeElement(at: index, to: LargeChannelOutputPinFrame())
    }
    var pinning = LargeChannelOutputPinning(
      memory: memory, frameBytes: UInt64(outputPinPageBytes),
      frameBase: OutputPinningHarness.frameBase, frames: records, mapping: harness.mapping)!
    let numbers = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    numbers.initialize(repeating: 0)

    XCTAssertNil(pinning.pinWritable(
      span: userBase..<(userBase + 24), window: harness.window, frameNumbers: numbers))
    XCTAssertEqual(box.pointers, [userBase])
    XCTAssertEqual(box.lengths, [24])
    XCTAssertEqual(box.writes, [true])
    XCTAssertTrue(harness.events.isEmpty)
    XCTAssertEqual(harness.pagePinned(object, page: 0), false)
  }

  func testChannelPinningOutputUsesPrimitiveAliasesAndReleasesThem() {
    let harness = OutputPinningHarness()
    let object = harness.makeObject()
    let userBase: UInt64 = 0x1_5000_0000
    harness.map(object, at: userBase, pages: 4)
    let geometry = ChannelOutputGeometry(
      slots: 1, frameBytes: outputPinPageBytes,
      byteCapacityPerSlot: 2 * outputPinPageBytes, nameCapacityPerSlot: 8)!
    let frameNumbers = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: geometry.frameWords)
    let leases = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: geometry.slots)
    let outputSpace = ChannelOutputSpace(
      geometry: geometry, windows: harness.window, frames: frameNumbers, leases: leases)!
    let pinRecords = UnsafeMutableBufferPointer<LargeChannelOutputPinFrame>.allocate(
      capacity: geometry.byteFramesPerSlot + geometry.nameFramesPerSlot)
    let pinning = makePinning(harness: harness, records: pinRecords)
    let first = userBase + UInt64(outputPinPageBytes - 13)
    let span = first..<(first + 50)
    var wrote = false

    let answer: CallResult?? = outputSpace.withOutput(
      slot: 0, pinning: pinning, userRange: 0..<(UInt64(1) << 47)
    ) { output in
      output.withWritable(bytes: span, names: 0..<0) { bytes, names in
        XCTAssertEqual(bytes.count, 50)
        XCTAssertEqual(names.count, 0)
        bytes[0] = 0x5a
        bytes[13] = 0xa5
        wrote = true
        return CallResult()
      }
    }

    guard let pinnedAnswer = answer, let result = pinnedAnswer else {
      XCTFail("channel pinning output refused a writable span")
      return
    }
    XCTAssertEqual(result.status, 0)
    XCTAssertTrue(wrote)
    XCTAssertEqual(harness.readByte(object, offset: outputPinPageBytes - 13), 0x5a)
    XCTAssertEqual(harness.readByte(object, offset: outputPinPageBytes), 0xa5)
    XCTAssertEqual(harness.events.count, 4)
    XCTAssertEqual(harness.events[2], .unmap(position: 0, count: 2))
    XCTAssertEqual(harness.events[3], .settle)
    XCTAssertEqual(harness.pagePinned(object, page: 0), false)
    XCTAssertEqual(harness.pagePinned(object, page: 1), false)
  }

  func testReadOnlyLaterFrameReversesThePinnedPrefixBeforeRefusing() {
    let harness = OutputPinningHarness()
    let object = harness.makeObject()
    let userBase: UInt64 = 0x1_1000_0000
    harness.mapObjectRange(object, objectPage: 0, at: userBase, pages: 1, protection: .readWrite)
    harness.mapObjectRange(
      object, objectPage: 1, at: userBase + UInt64(outputPinPageBytes), pages: 1,
      protection: .read)
    let records = UnsafeMutableBufferPointer<LargeChannelOutputPinFrame>.allocate(capacity: 4)
    var pinning = makePinning(harness: harness, records: records)
    let numbers = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
    numbers.initialize(repeating: 0)

    let first = userBase + UInt64(outputPinPageBytes - 7)
    let count = pinning.pinWritable(
      span: first..<(first + 16), window: harness.window, frameNumbers: numbers)

    XCTAssertNil(count)
    let firstFrame = Int(numbers[0] - OutputPinningHarness.frameBase / UInt64(outputPinPageBytes))
    XCTAssertEqual(harness.events, [
      .map(position: 0, frame: firstFrame),
      .unmap(position: 0, count: 1),
      .settle,
    ])
    XCTAssertEqual(harness.pagePinned(object, page: 0), false)
  }

  func testWindowPublicationFailureReversesEveryBackingPin() {
    let harness = OutputPinningHarness()
    harness.mapsLeft = 1
    let object = harness.makeObject()
    let userBase: UInt64 = 0x1_2000_0000
    harness.map(object, at: userBase, pages: 2)
    let records = UnsafeMutableBufferPointer<LargeChannelOutputPinFrame>.allocate(capacity: 4)
    var pinning = makePinning(harness: harness, records: records)
    let numbers = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
    numbers.initialize(repeating: 0)

    let count = pinning.pinWritable(
      span: userBase..<(userBase + UInt64(2 * outputPinPageBytes)),
      window: harness.window, frameNumbers: numbers)

    XCTAssertNil(count)
    XCTAssertEqual(harness.events.count, 3)
    XCTAssertEqual(harness.events[1], .unmap(position: 0, count: 1))
    XCTAssertEqual(harness.events[2], .settle)
    XCTAssertEqual(harness.pagePinned(object, page: 0), false)
    XCTAssertEqual(harness.pagePinned(object, page: 1), false)
  }

  func testFixedRecordCapacityRefusalLeavesNoPinBehind() {
    let harness = OutputPinningHarness()
    let object = harness.makeObject()
    let userBase: UInt64 = 0x1_3000_0000
    harness.map(object, at: userBase, pages: 2)
    let records = UnsafeMutableBufferPointer<LargeChannelOutputPinFrame>.allocate(capacity: 1)
    var pinning = makePinning(harness: harness, records: records)
    let numbers = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
    numbers.initialize(repeating: 0)

    let count = pinning.pinWritable(
      span: userBase..<(userBase + UInt64(2 * outputPinPageBytes)),
      window: harness.window, frameNumbers: numbers)

    XCTAssertNil(count)
    let firstFrame = Int(numbers[0] - OutputPinningHarness.frameBase / UInt64(outputPinPageBytes))
    XCTAssertEqual(harness.events, [
      .map(position: 0, frame: firstFrame),
      .unmap(position: 0, count: 1),
      .settle,
    ])
    XCTAssertEqual(harness.pagePinned(object, page: 0), false)
    XCTAssertEqual(harness.pagePinned(object, page: 1), false)
  }
}
