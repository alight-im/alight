import Foundation
import TarwinArchHostedMachine
import TarwinLoader
import TarwinLoaderKernel
import TarwinLoaderMemory
import TarwinLoaderProtected
import TarwinMM
import TarwinSecurity
import TarwinSecurityHosted
import TarwinSecurityKernel
import XCTest

/// What the instance asked of the composition.
final class ImageMachineLog {
  var storage: [UInt8]
  var reads = 0
  var revoked: [(space: UnsafePointer<UserAddressSpace>, base: UInt64, size: UInt64)] = []
  var destroyed = 0
  var dataDestroyed = 0
  init(storage: [UInt8]) { self.storage = storage }
}

struct LoggedImageMachine: ImageMemoryMachine {
  let log: ImageMachineLog
  let objects: UnsafePointer<MemoryObjectSpace>

  mutating func readImagePage(
    fileOffset: UInt64, into frame: UnsafeMutableBufferPointer<UInt8>
  ) -> Bool {
    log.reads += 1
    guard frame.count == log.storage.count else { return false }
    _ = frame.update(fromContentsOf: log.storage)
    return true
  }

  mutating func revokeTranslations(
    space: UnsafePointer<UserAddressSpace>, base: UInt64, size: UInt64
  ) {
    log.revoked.append((space, base, size))
  }

  mutating func destroyCodeObject(_ object: MemoryObjectHandle) {
    if objects.pointee.destroy(object) { log.destroyed += 1 }
  }
}

/// The memory manager's own object space and address spaces, in storage the
/// test owns: what a kernel pins for them.
final class ImageMemoryWorld {
  static let page = 16384
  let objects: UnsafeMutablePointer<MemoryObjectSpace>
  let state = UnsafeMutablePointer<ImageCodeState>.allocate(capacity: 1)
  let attachments: UnsafeMutableBufferPointer<ImageAttachment>
  let frame = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: ImageMemoryWorld.page)
  let log: ImageMachineLog
  /// Mapping records each address space is made with.
  var mappingRecords = 8
  private var releases: [() -> Void] = []

  init(
    storage: [UInt8], processes: Int, objectSlots: Int = 4, frames: Int = 8,
    pagesPerObject: Int = 4
  ) throws {
    let records = UnsafeMutableBufferPointer<MemoryObjectRecord>.allocate(capacity: objectSlots)
    records.initialize(repeating: MemoryObjectRecord())
    let entries = UnsafeMutableBufferPointer<MemoryObjectPage>.allocate(
      capacity: objectSlots * pagesPerObject)
    entries.initialize(repeating: MemoryObjectPage())
    let slots = UnsafeMutableBufferPointer<MemoryPageSlot>.allocate(capacity: frames)
    slots.initialize(repeating: MemoryPageSlot())
    let index = UnsafeMutablePointer<MemoryObjectSpaceIndex>.allocate(capacity: 1)
    index.initialize(to: MemoryObjectSpaceIndex())
    let bytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: frames * Self.page, alignment: Self.page)
    bytes.initializeMemory(as: UInt8.self, repeating: 0)
    objects = UnsafeMutablePointer<MemoryObjectSpace>.allocate(capacity: 1)
    guard
      let made = MemoryObjectSpace(
        objects: records, entries: entries, pages: slots, bytes: bytes, index: index,
        pageCapacity: pagesPerObject, pageSize: Self.page)
    else { throw CancellationError() }
    objects.initialize(to: made)
    attachments = .allocate(capacity: processes)
    attachments.initialize(repeating: ImageAttachment())
    state.initialize(to: ImageCodeState())
    frame.initialize(repeating: 0)
    log = ImageMachineLog(storage: storage)
    releases.append { [objects, state, attachments, frame] in
      objects.deinitialize(count: 1)
      objects.deallocate()
      records.deallocate()
      entries.deallocate()
      slots.deallocate()
      index.deallocate()
      bytes.deallocate()
      state.deallocate()
      attachments.deallocate()
      frame.deallocate()
    }
  }

  deinit { for release in releases.reversed() { release() } }

  /// An address space with the image's reservation at `base`.
  func process(base: UInt64, pages: Int) throws -> UnsafePointer<UserAddressSpace> {
    let mappings = UnsafeMutableBufferPointer<MappingRecord>.allocate(capacity: mappingRecords)
    mappings.initialize(repeating: MappingRecord())
    let reservations = UnsafeMutableBufferPointer<ReservationRecord>.allocate(capacity: 1)
    reservations.initialize(repeating: ReservationRecord())
    let index = UnsafeMutablePointer<UserAddressSpaceIndex>.allocate(capacity: 1)
    index.initialize(to: UserAddressSpaceIndex())
    let space = UnsafeMutablePointer<UserAddressSpace>.allocate(capacity: 1)
    guard
      let made = UserAddressSpace(
        mappings: mappings, reservations: reservations, index: index, architecture: .aarch64,
        userBits: 47)
    else { throw CancellationError() }
    space.initialize(to: made)
    releases.append {
      space.deinitialize(count: 1)
      space.deallocate()
      mappings.deallocate()
      reservations.deallocate()
      index.deallocate()
    }
    XCTAssertTrue(space.pointee.reserve(base: base, size: UInt64(pages * Self.page)))
    return UnsafePointer(space)
  }

  /// The loader's staging: one writable private object over the whole
  /// reservation, as `installImageSegments` fills it.
  func stage(_ space: UnsafePointer<UserAddressSpace>, base: UInt64, pages: Int) throws {
    let data = try XCTUnwrap(objects.pointee.create(kind: .anonymous, pages: pages))
    XCTAssertEqual(
      space.pointee.map(
        space: objects.pointee, object: data, objectOffset: 0, size: UInt64(pages * Self.page),
        fixedBase: base, dynamicBase: 0, protection: .readWrite, writeRight: true,
        executeRight: false), base)
  }

  func mapping(
    _ code: CodeImageFixture, _ space: UnsafePointer<UserAddressSpace>, base: UInt64
  ) throws -> ImageInstanceMapping<LoggedImageMachine> {
    let slot = try XCTUnwrap(
      ImageInstanceAttachments.attach(
        space: space, base: base, state: state, attachments: attachments))
    return try XCTUnwrap(
      ImageInstanceMapping(
        code: code.segment, objects: UnsafePointer(objects), state: state,
        attachments: attachments, attachment: slot, frame: frame,
        machine: LoggedImageMachine(log: log, objects: UnsafePointer(objects))))
  }
}

/// Sections 7.2 step 3, 7.4 and 25.3 over the memory manager itself: an
/// instance's data takes its final protections, its code is one sealed code
/// object every page of which proved, and that object is what each process
/// executes.
final class ImageInstanceMappingTests: XCTestCase {
  private let page = UInt64(ImageMemoryWorld.page)
  private let base: UInt64 = 1 << 40
  /// Page 0 read-only, page 1 the code, page 2 writable data.
  private let plan: [UInt8] = [
    ImagePageProtection([.present, .read]).rawValue,
    ImagePageProtection([.present, .read, .execute]).rawValue,
    ImagePageProtection([.present, .read, .write]).rawValue,
  ]

  private func load(
    _ code: CodeImageFixture, in data: HostedProtectedData,
    memory: inout ImageInstanceMapping<LoggedImageMachine>
  ) -> ImageInstanceLoad {
    plan.withUnsafeBufferPointer {
      data.kernel.makeExecutable(code.segment, train: 26, protections: $0, memory: &memory)
    }
  }

  private func populate(
    _ code: CodeImageFixture, _ image: CodeSigningReference, in data: HostedProtectedData,
    memory: inout ImageInstanceMapping<LoggedImageMachine>, budget: Int = 16
  ) -> ImageCodePopulation {
    var scratch = [UInt8](repeating: 0, count: 4096)
    return code.nodes.withUnsafeBufferPointer { nodes in
      scratch.withUnsafeMutableBytes { bytes in
        data.kernel.populateImageCode(
          code.segment, image: image, nodes: nodes, witnessScratch: bytes, pageBudget: budget,
          memory: &memory)
      }
    }
  }

  private func executable(_ load: ImageInstanceLoad) throws -> CodeSigningReference {
    guard case .executable(let image) = load else {
      XCTFail("\(load)")
      throw CancellationError()
    }
    return image
  }

  func testDataTakesItsFinalProtectionsAndCodeIsTheSealedObjectOfProvedPages() throws {
    let code = try CodeImageFixture()
    let data = try protectedData()
    let world = try ImageMemoryWorld(storage: code.pristine, processes: 2)
    try data.machine.run(cpu: 0) {
      let space = try world.process(base: base, pages: 3)
      try world.stage(space, base: base, pages: 3)
      var memory = try world.mapping(code, space, base: base)
      let image = try executable(load(code, in: data, memory: &memory))

      // Relocated data is read-only, writable data still is, and nothing
      // staged where the code goes survived; no page was read yet.
      XCTAssertNotNil(space.pointee.lookup(base, write: false, execute: false))
      XCTAssertNil(space.pointee.lookup(base, write: true, execute: false))
      XCTAssertNotNil(space.pointee.lookup(base + 2 * page, write: true, execute: false))
      XCTAssertNil(space.pointee.queryMapping(base + page))
      XCTAssertEqual(world.log.reads, 0)
      XCTAssertTrue(world.log.revoked.contains { $0.base == base && $0.size == page })

      XCTAssertEqual(populate(code, image, in: data, memory: &memory), .mapped)
      XCTAssertEqual(world.log.reads, 1)
      let mapped = try XCTUnwrap(space.pointee.lookup(base + page, write: false, execute: true))
      XCTAssertNil(space.pointee.lookup(base + page, write: true, execute: false))
      let info = try XCTUnwrap(world.objects.pointee.info(mapped.object))
      XCTAssertEqual(info.kind, .code)
      XCTAssertTrue(info.sealed)
      // What executes is the proved page, with the bytes past the segment
      // erased, and nobody can write it again.
      var held = [UInt8](repeating: 0xff, count: Int(page))
      XCTAssertTrue(
        held.withUnsafeMutableBytes { world.objects.pointee.read(mapped.object, offset: 0, into: $0) })
      XCTAssertEqual(Array(held[..<0x100]), Array(code.pristine[..<0x100]))
      XCTAssertTrue(held[0x100...].allSatisfy { $0 == 0 })
      XCTAssertFalse(
        held.withUnsafeBytes { world.objects.pointee.write(mapped.object, offset: 0, from: $0) })
    }
  }

  func testASecondProcessExecutesTheSameObjectWithoutReadingStorage() throws {
    let code = try CodeImageFixture()
    let data = try protectedData()
    let world = try ImageMemoryWorld(storage: code.pristine, processes: 2)
    try data.machine.run(cpu: 0) {
      let first = try world.process(base: base, pages: 3)
      try world.stage(first, base: base, pages: 3)
      var memory = try world.mapping(code, first, base: base)
      let image = try executable(load(code, in: data, memory: &memory))
      XCTAssertEqual(populate(code, image, in: data, memory: &memory), .mapped)

      // Storage changes after the instance is complete: the second process
      // gets the frames that proved, not a new read.
      world.log.storage = code.tampered
      let otherBase = base + 64 * page
      let second = try world.process(base: otherBase, pages: 3)
      var other = try world.mapping(code, second, base: otherBase)
      XCTAssertEqual(populate(code, image, in: data, memory: &other), .mapped)
      XCTAssertEqual(world.log.reads, 1)
      let a = try XCTUnwrap(first.pointee.lookup(base + page, write: false, execute: true))
      let b = try XCTUnwrap(second.pointee.lookup(otherBase + page, write: false, execute: true))
      XCTAssertEqual(a.object, b.object)

      // The first process ends: the second keeps executing. The last one's
      // end is what unloads the instance.
      XCTAssertFalse(memory.detach())
      XCTAssertNil(first.pointee.queryMapping(base + page))
      XCTAssertNotNil(second.pointee.lookup(otherBase + page, write: false, execute: true))
      XCTAssertTrue(other.detach())
      XCTAssertEqual(data.kernel.unloadInstance(image, memory: &other), .written)
      XCTAssertEqual(world.log.destroyed, 1)
      XCTAssertNil(world.objects.pointee.info(a.object))
    }
  }

  func testAPageThatDoesNotProveLeavesNoCodeObjectAndNoMapping() throws {
    let code = try CodeImageFixture()
    let data = try protectedData()
    let world = try ImageMemoryWorld(storage: code.tampered, processes: 1)
    try data.machine.run(cpu: 0) {
      let space = try world.process(base: base, pages: 3)
      try world.stage(space, base: base, pages: 3)
      var memory = try world.mapping(code, space, base: base)
      let image = try executable(load(code, in: data, memory: &memory))
      guard case .stopped(.terminate(.codeSignatureInvalid, recorded: true, .written)) =
        populate(code, image, in: data, memory: &memory)
      else { return XCTFail("the page was accepted") }
      XCTAssertEqual(data.record(of: image)?.state, .invalid)
      XCTAssertNil(space.pointee.queryMapping(base + page))
      XCTAssertFalse(world.state.pointee.isSealed)
      // Good storage does not bring the instance back: the record decides.
      world.log.storage = code.pristine
      XCTAssertEqual(populate(code, image, in: data, memory: &memory), .stopped(.notExecutable))
      XCTAssertNil(space.pointee.queryMapping(base + page))
    }
  }

  func testAnInvalidatedInstanceIsNotMappedIntoALaterProcess() throws {
    let code = try CodeImageFixture()
    let data = try protectedData()
    let world = try ImageMemoryWorld(storage: code.pristine, processes: 2)
    try data.machine.run(cpu: 0) {
      let first = try world.process(base: base, pages: 3)
      try world.stage(first, base: base, pages: 3)
      var memory = try world.mapping(code, first, base: base)
      let image = try executable(load(code, in: data, memory: &memory))
      XCTAssertEqual(populate(code, image, in: data, memory: &memory), .mapped)
      XCTAssertEqual(data.kernel.invalidate(image), .written)

      let otherBase = base + 64 * page
      let second = try world.process(base: otherBase, pages: 3)
      var other = try world.mapping(code, second, base: otherBase)
      XCTAssertEqual(populate(code, image, in: data, memory: &other), .notExecutable)
      XCTAssertNil(second.pointee.queryMapping(otherBase + page))
    }
  }

  func testWithdrawingTakesTheCodeFromEveryProcessAndRevokesItsTranslations() throws {
    let code = try CodeImageFixture()
    let data = try protectedData()
    let world = try ImageMemoryWorld(storage: code.pristine, processes: 2)
    try data.machine.run(cpu: 0) {
      let first = try world.process(base: base, pages: 3)
      try world.stage(first, base: base, pages: 3)
      var memory = try world.mapping(code, first, base: base)
      let image = try executable(load(code, in: data, memory: &memory))
      XCTAssertEqual(populate(code, image, in: data, memory: &memory), .mapped)
      let otherBase = base + 64 * page
      let second = try world.process(base: otherBase, pages: 3)
      var other = try world.mapping(code, second, base: otherBase)
      XCTAssertEqual(populate(code, image, in: data, memory: &other), .mapped)

      world.log.revoked = []
      XCTAssertEqual(data.kernel.unloadInstance(image, memory: &other), .written)
      XCTAssertNil(first.pointee.queryMapping(base + page))
      XCTAssertNil(second.pointee.queryMapping(otherBase + page))
      XCTAssertTrue(world.log.revoked.contains { $0.space == first && $0.base == base + page })
      XCTAssertTrue(
        world.log.revoked.contains { $0.space == second && $0.base == otherBase + page })
      XCTAssertEqual(world.log.destroyed, 1)
      // The data mappings are the processes' own and stay.
      XCTAssertNotNil(first.pointee.lookup(base + 2 * page, write: true, execute: false))
    }
  }

  func testAPlanWhoseExecutablePagesAreNotTheSegmentIsRefused() throws {
    let code = try CodeImageFixture()
    let data = try protectedData()
    let world = try ImageMemoryWorld(storage: code.pristine, processes: 1)
    try data.machine.run(cpu: 0) {
      let space = try world.process(base: base, pages: 3)
      try world.stage(space, base: base, pages: 3)
      var memory = try world.mapping(code, space, base: base)
      let readExecute = ImagePageProtection([.present, .read, .execute]).rawValue
      let read = ImagePageProtection([.present, .read]).rawValue
      for wrong in [[read, readExecute, readExecute], [read, read, read], [readExecute, read, read]] {
        let load = wrong.withUnsafeBufferPointer {
          data.kernel.makeExecutable(code.segment, train: 26, protections: $0, memory: &memory)
        }
        XCTAssertEqual(load, .protectionFailed)
        XCTAssertEqual(data.kernel.liveImageCount, 0)
        // Refused before anything changed: the staging is still writable.
        XCTAssertNotNil(space.pointee.lookup(base, write: true, execute: false))
      }
    }
  }

  func testAPresentPageWithNothingMappedFailsTheLoad() throws {
    let code = try CodeImageFixture()
    let data = try protectedData()
    let world = try ImageMemoryWorld(storage: code.pristine, processes: 1)
    try data.machine.run(cpu: 0) {
      let space = try world.process(base: base, pages: 3)
      var memory = try world.mapping(code, space, base: base)
      XCTAssertEqual(load(code, in: data, memory: &memory), .protectionFailed)
      XCTAssertEqual(data.kernel.liveImageCount, 0)
    }
  }
}

/// Loading an instance into one more process, and that process's end, cost
/// the same whatever the number of processes that share it (repository
/// performance rule). Best of several repetitions.
final class ImageInstanceMappingBenchmarks: XCTestCase {
  private func cost(sharing: Int, operations: Int, code: CodeImageFixture) throws -> UInt64 {
    let page = UInt64(ImageMemoryWorld.page)
    let base: UInt64 = 1 << 40
    let data = try protectedData()
    let world = try ImageMemoryWorld(storage: code.pristine, processes: sharing + 2)
    var best = UInt64.max
    try data.machine.run(cpu: 0) {
      let first = try world.process(base: base, pages: 3)
      var memory = try world.mapping(code, first, base: base)
      let plan: [UInt8] = [0, ImagePageProtection([.present, .read, .execute]).rawValue, 0]
      let load = plan.withUnsafeBufferPointer {
        data.kernel.makeExecutable(code.segment, train: 26, protections: $0, memory: &memory)
      }
      guard case .executable(let image) = load else { return XCTFail("\(load)") }
      var scratch = [UInt8](repeating: 0, count: 4096)
      func populate(_ memory: inout ImageInstanceMapping<LoggedImageMachine>) -> ImageCodePopulation {
        code.nodes.withUnsafeBufferPointer { nodes in
          scratch.withUnsafeMutableBytes { bytes in
            data.kernel.populateImageCode(
              code.segment, image: image, nodes: nodes, witnessScratch: bytes, pageBudget: 4,
              memory: &memory)
          }
        }
      }
      XCTAssertEqual(populate(&memory), .mapped)
      for _ in 0..<sharing {
        let space = try world.process(base: base, pages: 3)
        var other = try world.mapping(code, space, base: base)
        XCTAssertEqual(populate(&other), .mapped)
      }
      let space = try world.process(base: base, pages: 3)
      for _ in 0..<3 {
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<operations {
          guard
            let slot = ImageInstanceAttachments.attach(
              space: space, base: base, state: world.state, attachments: world.attachments),
            var one = ImageInstanceMapping(
              code: code.segment, objects: UnsafePointer(world.objects), state: world.state,
              attachments: world.attachments, attachment: slot, frame: world.frame,
              machine: LoggedImageMachine(log: world.log, objects: UnsafePointer(world.objects)))
          else { return XCTFail("attach") }
          XCTAssertEqual(populate(&one), .mapped)
          XCTAssertFalse(one.detach())
        }
        best = min(best, DispatchTime.now().uptimeNanoseconds - start)
      }
      XCTAssertEqual(world.log.reads, 1)
      XCTAssertNotNil(first.pointee.lookup(base + page, write: false, execute: true))
    }
    return best
  }

  func testLoadingIntoOneMoreProcessDoesNotCostMoreWithTheProcessesSharing() throws {
    let code = try CodeImageFixture()
    let operations = 2_000
    _ = try cost(sharing: 16, operations: operations, code: code)
    let small = try cost(sharing: 16, operations: operations, code: code)
    let large = try cost(sharing: 20_000, operations: operations, code: code)
    print(
      "image attach: \(operations) loads beside 16 processes \(small) ns, beside 20000 processes \(large) ns"
    )
    XCTAssertLessThan(large, small * 8 + 1_000_000)
  }
}
