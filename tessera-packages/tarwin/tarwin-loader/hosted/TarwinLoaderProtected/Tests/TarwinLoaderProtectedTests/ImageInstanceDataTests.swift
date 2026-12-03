import Foundation
import TarwinLoader
import TarwinLoaderKernel
import TarwinLoaderMemory
import TarwinMM
import TarwinSecurity
import XCTest

extension LoggedImageMachine: ImageDataMachine {
  mutating func destroyDataObject(_ object: MemoryObjectHandle) {
    if objects.pointee.destroy(object) { log.dataDestroyed += 1 }
  }
}

/// One instance's data and the scratch its loads use, beside the world's
/// object space.
final class ImageDataWorld {
  static let pages = 4
  let world: ImageMemoryWorld
  let code: CodeImageFixture
  let state = UnsafeMutablePointer<ImageDataState>.allocate(capacity: 1)
  let staging = UnsafeMutableRawBufferPointer.allocate(
    byteCount: ImageDataWorld.pages * ImageMemoryWorld.page, alignment: 16)
  private var records: [UnsafeMutablePointer<ImageProcessData>] = []
  /// A hole, the code, read-only data, writable data: the fixture's layout.
  let plan: [UInt8] = [
    0,
    ImagePageProtection([.present, .read, .execute]).rawValue,
    ImagePageProtection([.present, .read]).rawValue,
    ImagePageProtection([.present, .read, .write]).rawValue,
  ]

  init(
    processes: Int = 4, objectSlots: Int = 6, frames: Int = 16, records: Bool = false,
    tls: Bool = false, pagesPerObject: Int = 4
  ) throws {
    code = try CodeImageFixture(data: true, records: records, tls: tls)
    world = try ImageMemoryWorld(
      storage: code.pristine, processes: processes, objectSlots: objectSlots, frames: frames,
      pagesPerObject: pagesPerObject)
    state.initialize(to: ImageDataState())
    staging.initializeMemory(as: UInt8.self, repeating: 0)
  }

  deinit {
    state.deallocate()
    staging.deallocate()
    for record in records { record.deallocate() }
  }

  var objects: UnsafePointer<MemoryObjectSpace> { UnsafePointer(world.objects) }
  var machine: LoggedImageMachine { LoggedImageMachine(log: world.log, objects: objects) }

  func record() -> UnsafeMutablePointer<ImageProcessData> {
    let record = UnsafeMutablePointer<ImageProcessData>.allocate(capacity: 1)
    record.initialize(to: ImageProcessData())
    records.append(record)
    return record
  }

  func makeTemplate(reservationPages: Int = ImageDataWorld.pages) -> Bool {
    code.file.withUnsafeBytes {
      ImageInstanceData.makeTemplate(
        code.inspected, file: $0, code: code.segment,
        reservationBytes: UInt64(reservationPages * ImageMemoryWorld.page), objects: objects,
        state: state)
    }
  }

  func attach(
    _ space: UnsafePointer<UserAddressSpace>, base: UInt64,
    _ process: UnsafeMutablePointer<ImageProcessData>, plan: [UInt8]? = nil
  ) -> ImageDataAttachment {
    var machine = machine
    return (plan ?? self.plan).withUnsafeBufferPointer {
      ImageInstanceData.attach(
        protections: $0, space: space, base: base, objects: objects, state: state,
        process: process, machine: &machine)
    }
  }

  func write(
    _ process: UnsafeMutablePointer<ImageProcessData>,
    _ body: (UnsafeMutableRawBufferPointer, UInt64) -> Bool
  ) -> ImageDataWrites {
    code.file.withUnsafeBytes {
      ImageInstanceData.write(
        code.inspected, file: $0, objects: objects, state: UnsafePointer(state), process: process,
        staging: staging, body: body)
    }
  }

  func detach(
    _ space: UnsafePointer<UserAddressSpace>, _ process: UnsafeMutablePointer<ImageProcessData>
  ) -> Bool {
    var machine = machine
    return plan.withUnsafeBufferPointer {
      ImageInstanceData.detach(
        protections: $0, space: space, objects: objects, state: state, process: process,
        machine: &machine)
    }
  }

  /// What the process would read at `address`: the bytes of the object its
  /// mapping names there.
  func bytes(
    _ space: UnsafePointer<UserAddressSpace>, at address: UInt64, count: Int
  ) throws -> [UInt8] {
    let found = try XCTUnwrap(space.pointee.lookup(address, write: false, execute: false))
    var held = [UInt8](repeating: 0xee, count: count)
    XCTAssertTrue(
      held.withUnsafeMutableBytes {
        objects.pointee.read(found.object, offset: Int(found.objectOffset), into: $0)
      })
    return held
  }
}

/// Section 7.2 step 3 over the memory manager: an instance's data is held
/// once, each process gets it copy-on-write, and the loader's writes are
/// that process's alone.
final class ImageInstanceDataTests: XCTestCase {
  private let page = UInt64(ImageMemoryWorld.page)
  private let base: UInt64 = 1 << 40
  private let readOnly = UInt64(CodeImageFixture.readOnlyDataRVA)
  private let writable = UInt64(CodeImageFixture.writableDataRVA)
  private let fileBytes = CodeImageFixture.dataFileBytes

  private func slot(_ memory: UnsafeMutableRawBufferPointer, _ at: Int) -> UInt64 {
    memory.loadUnaligned(fromByteOffset: at, as: UInt64.self)
  }

  func testEachProcessSeesTheFilesDataAndNoFrameIsCopiedUntilAWrite() throws {
    let data = try ImageDataWorld()
    XCTAssertTrue(data.makeTemplate())
    let framesForTemplate = data.objects.pointee.freeOrdinaryPages()
    let first = try data.world.process(base: base, pages: 4)
    let otherBase = base + 64 * page
    let second = try data.world.process(base: otherBase, pages: 4)
    let a = data.record()
    let b = data.record()
    XCTAssertEqual(data.attach(first, base: base, a), .attached)
    XCTAssertEqual(data.attach(second, base: otherBase, b), .attached)
    XCTAssertEqual(data.objects.pointee.freeOrdinaryPages(), framesForTemplate)
    XCTAssertEqual(data.state.pointee.processes, 2)

    // Both read what the file holds, zeros after it, and nothing is mapped
    // where the code and the hole are.
    for (space, at) in [(first, base), (second, otherBase)] {
      let ro = try data.bytes(space, at: at + readOnly, count: Int(page))
      XCTAssertEqual(Array(ro[..<fileBytes]), Array(data.code.file[0xc000..<0xc000 + fileBytes]))
      XCTAssertTrue(ro[fileBytes...].allSatisfy { $0 == 0 })
      let rw = try data.bytes(space, at: at + writable, count: Int(page))
      XCTAssertEqual(Array(rw[..<fileBytes]), Array(data.code.file[0x10000..<0x10000 + fileBytes]))
      XCTAssertNil(space.pointee.queryMapping(at))
      XCTAssertNil(space.pointee.queryMapping(at + page))
      XCTAssertNotNil(space.pointee.lookup(at + writable, write: true, execute: false))
    }
  }

  func testTheLoadersWritesAreRebasedPerProcessAndPrivateToIt() throws {
    let data = try ImageDataWorld()
    XCTAssertTrue(data.makeTemplate())
    let first = try data.world.process(base: base, pages: 4)
    let otherBase = base + 64 * page
    let second = try data.world.process(base: otherBase, pages: 4)
    let a = data.record()
    let b = data.record()
    XCTAssertEqual(data.attach(first, base: base, a), .attached)
    XCTAssertEqual(data.attach(second, base: otherBase, b), .attached)
    let free = data.objects.pointee.freeOrdinaryPages()

    // A relative relocation of the slot at the start of the writable data:
    // the loader sees the file's value there and adds the process's base.
    let at = Int(writable)
    var seen: [UInt64] = []
    let relocate: (UnsafeMutableRawBufferPointer, UInt64) -> Bool = { memory, imageBase in
      let value = self.slot(memory, at)
      seen.append(value)
      memory.storeBytes(of: value &+ imageBase, toByteOffset: at, as: UInt64.self)
      return true
    }
    XCTAssertEqual(data.write(a, relocate), .written)
    XCTAssertEqual(data.objects.pointee.freeOrdinaryPages(), free - 1, "one page became the process's own")
    XCTAssertEqual(data.write(b, relocate), .written)
    XCTAssertEqual(seen.count, 2)
    XCTAssertEqual(seen[0], seen[1], "the second process starts from the file, not the first's")
    XCTAssertTrue(data.staging.allSatisfy { $0 == 0 })

    func word(_ space: UnsafePointer<UserAddressSpace>, _ address: UInt64) throws -> UInt64 {
      var bytes = try data.bytes(space, at: address, count: 8)
      return bytes.withUnsafeMutableBytes { slot($0, 0) }
    }
    XCTAssertEqual(try word(first, base + writable), seen[0] &+ base)
    XCTAssertEqual(try word(second, otherBase + writable), seen[0] &+ otherBase)
    // The rest of the page is the file's still, and a second pass is refused.
    let rest = try data.bytes(first, at: base + writable, count: fileBytes)
    XCTAssertEqual(Array(rest[8...]), Array(data.code.file[0x10008..<0x10000 + fileBytes]))
    XCTAssertEqual(data.write(a, relocate), .refused)
    XCTAssertEqual(try word(first, base + writable), seen[0] &+ base)
  }

  /// The loader core's own relative-relocation applier, through the staging
  /// buffer: what it relocates is what the process maps.
  func testTheLoaderCoresRelocationsReachTheProcesssPages() throws {
    let data = try ImageDataWorld()
    XCTAssertTrue(data.makeTemplate())
    let space = try data.world.process(base: base, pages: 4)
    let record = data.record()
    XCTAssertEqual(data.attach(space, base: base, record), .attached)

    // A records section whose relative table names the first slot of the
    // writable data and, by bitmap, the two after it.
    func le(_ value: UInt64, _ bytes: Int) -> [UInt8] {
      (0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
    }
    let tables: [[UInt8]] = [le(writable, 8) + le(7, 8), [], [], [], [], [], le(0, 4), []]
    let counts: [UInt64] = [2, 0, 0, 0, 0, 0, 1, 0]
    var position = 16 + 16 * tables.count
    let total = position + tables.reduce(0) { $0 + $1.count }
    var section: [UInt8] = [84, 76, 68, 49, 1, 0, UInt8(tables.count), 0]
    section += le(UInt64(total), 4) + [0, 0, 0, 0]
    for (table, count) in zip(tables, counts) {
      section += le(UInt64(position), 4) + le(UInt64(table.count), 4) + le(count, 4) + [0, 0, 0, 0]
      position += table.count
    }
    for table in tables { section += table }
    let directory = try XCTUnwrap(
      section.withUnsafeBytes { inspectLoaderRecords($0, addressLimit: 4 * page) })

    let applied = section.withUnsafeBytes { bytes in
      data.write(record) { memory, imageBase in
        applyRelativeRelocations(
          directory, section: bytes, memory: UnsafeMutableRawBufferPointer(memory),
          imageBase: imageBase)
      }
    }
    XCTAssertEqual(applied, .written)
    var held = try data.bytes(space, at: base + writable, count: 32)
    let file = data.code.file
    for index in 0..<3 {
      var original: UInt64 = 0
      for byte in 0..<8 { original |= UInt64(file[0x10000 + index * 8 + byte]) << UInt64(8 * byte) }
      let now = held.withUnsafeMutableBytes { slot($0, index * 8) }
      XCTAssertEqual(now, original &+ base)
    }
    XCTAssertEqual(Array(held[24...]), Array(file[0x10018..<0x10020]), "the next slot is the file's")
  }

  func testWritesThatChangeNothingAndRefusedLoadsCopyNoFrame() throws {
    let data = try ImageDataWorld()
    XCTAssertTrue(data.makeTemplate())
    let space = try data.world.process(base: base, pages: 4)
    let record = data.record()
    XCTAssertEqual(data.attach(space, base: base, record), .attached)
    let free = data.objects.pointee.freeOrdinaryPages()
    let at = Int(writable)

    // The loader refuses after writing: nothing of it reaches the process.
    XCTAssertEqual(
      data.write(record) { memory, _ in
        memory.storeBytes(of: 0xdead_beef, toByteOffset: at, as: UInt64.self)
        return false
      }, .loaderRefused)
    XCTAssertTrue(data.staging.allSatisfy { $0 == 0 })
    XCTAssertEqual(data.objects.pointee.freeOrdinaryPages(), free)
    let held = try data.bytes(space, at: base + writable, count: fileBytes)
    XCTAssertEqual(held, Array(data.code.file[0x10000..<0x10000 + fileBytes]))

    // An image with nothing to relocate keeps every page shared.
    XCTAssertEqual(data.write(record) { _, _ in true }, .written)
    XCTAssertEqual(data.objects.pointee.freeOrdinaryPages(), free)
    XCTAssertTrue(record.pointee.isWritten)
  }

  func testTheStagedDataTakesItsFinalProtectionsFromTheInstanceMapping() throws {
    let data = try ImageDataWorld()
    XCTAssertTrue(data.makeTemplate())
    let space = try data.world.process(base: base, pages: 4)
    let record = data.record()
    XCTAssertEqual(data.attach(space, base: base, record), .attached)
    XCTAssertEqual(data.write(record) { _, _ in true }, .written)
    var memory = try data.world.mapping(data.code, space, base: base)
    XCTAssertTrue(data.plan.withUnsafeBufferPointer { memory.sealData(protections: $0) })
    XCTAssertNotNil(space.pointee.lookup(base + readOnly, write: false, execute: false))
    XCTAssertNil(space.pointee.lookup(base + readOnly, write: true, execute: false))
    XCTAssertNotNil(space.pointee.lookup(base + writable, write: true, execute: false))
    XCTAssertNil(space.pointee.queryMapping(base + page))
  }

  func testDetachingEndsTheProcesssCopyAndTheLastOneFreesTheTemplate() throws {
    let data = try ImageDataWorld()
    let empty = data.objects.pointee.freeOrdinaryPages()
    XCTAssertTrue(data.makeTemplate())
    let first = try data.world.process(base: base, pages: 4)
    let otherBase = base + 64 * page
    let second = try data.world.process(base: otherBase, pages: 4)
    let a = data.record()
    let b = data.record()
    XCTAssertEqual(data.attach(first, base: base, a), .attached)
    XCTAssertEqual(data.attach(second, base: otherBase, b), .attached)
    XCTAssertEqual(data.attach(first, base: base, a), .alreadyAttached)
    let at = Int(writable)
    XCTAssertEqual(
      data.write(a) { memory, _ in
        memory.storeBytes(of: 1, toByteOffset: at, as: UInt8.self)
        return true
      }, .written)

    var machine = data.machine
    XCTAssertFalse(ImageInstanceData.discardTemplate(state: data.state, machine: &machine))
    XCTAssertFalse(data.detach(first, a))
    XCTAssertNil(first.pointee.queryMapping(base + writable))
    XCTAssertNil(first.pointee.queryMapping(base + readOnly))
    XCTAssertTrue(
      data.world.log.revoked.contains {
        $0.space == first && $0.base == base + readOnly && $0.size == 2 * page
      })
    // The other process still reads the file's data.
    let held = try data.bytes(second, at: otherBase + writable, count: fileBytes)
    XCTAssertEqual(held, Array(data.code.file[0x10000..<0x10000 + fileBytes]))
    XCTAssertTrue(data.detach(second, b))
    XCTAssertTrue(ImageInstanceData.discardTemplate(state: data.state, machine: &machine))
    XCTAssertFalse(data.state.pointee.hasTemplate)
    XCTAssertEqual(data.objects.pointee.freeOrdinaryPages(), empty, "every frame is back")
    XCTAssertEqual(data.attach(first, base: base, a), .noTemplate)
  }

  func testATemplateIsOnlyMadeFromTheFileTheCodeWasSignedAs() throws {
    let data = try ImageDataWorld()
    let other = try CodeImageFixture(variant: 1, data: true)
    let made = other.file.withUnsafeBytes {
      ImageInstanceData.makeTemplate(
        other.inspected, file: $0, code: data.code.segment, reservationBytes: 4 * page,
        objects: data.objects, state: data.state)
    }
    XCTAssertFalse(made, "another image's file under this instance's code")
    XCTAssertFalse(data.state.pointee.hasTemplate)
    XCTAssertFalse(data.makeTemplate(reservationPages: 3), "a segment outside the reservation")
    XCTAssertFalse(data.state.pointee.hasTemplate)
    XCTAssertTrue(data.makeTemplate())
    XCTAssertTrue(data.makeTemplate(), "the second process's load finds it made")

    // The loader's writes start from the template's file and no other.
    let space = try data.world.process(base: base, pages: 4)
    let record = data.record()
    XCTAssertEqual(data.attach(space, base: base, record), .attached)
    var ran = false
    let outcome = other.file.withUnsafeBytes {
      ImageInstanceData.write(
        other.inspected, file: $0, objects: data.objects, state: UnsafePointer(data.state),
        process: record, staging: data.staging
      ) { _, _ in
        ran = true
        return true
      }
    }
    XCTAssertEqual(outcome, .refused)
    XCTAssertFalse(ran)
    XCTAssertFalse(record.pointee.isWritten)
  }

  func testFailuresLeaveNothingMappedAndNoObject() throws {
    // No object slot for a clone.
    let tight = try ImageDataWorld(objectSlots: 1)
    XCTAssertTrue(tight.makeTemplate())
    let space = try tight.world.process(base: base, pages: 4)
    let record = tight.record()
    XCTAssertEqual(tight.attach(space, base: base, record), .outOfMemory)
    XCTAssertFalse(record.pointee.isAttached)
    XCTAssertEqual(tight.state.pointee.processes, 0)

    // One mapping record for two runs of data (a page before the code and
    // the two after it): the first run does not stay.
    let data = try ImageDataWorld()
    XCTAssertTrue(data.makeTemplate())
    data.world.mappingRecords = 1
    let small = try data.world.process(base: base, pages: 4)
    let free = data.objects.pointee.freeOrdinaryPages()
    let other = data.record()
    var split = data.plan
    split[0] = split[2]
    XCTAssertEqual(data.attach(small, base: base, other, plan: split), .mapFailed)
    XCTAssertNil(small.pointee.queryMapping(base))
    XCTAssertNil(small.pointee.queryMapping(base + readOnly))
    XCTAssertNil(small.pointee.queryMapping(base + writable))
    XCTAssertEqual(data.world.log.dataDestroyed, 1)
    XCTAssertEqual(data.objects.pointee.freeOrdinaryPages(), free)
    XCTAssertEqual(data.state.pointee.processes, 0)
  }
}
