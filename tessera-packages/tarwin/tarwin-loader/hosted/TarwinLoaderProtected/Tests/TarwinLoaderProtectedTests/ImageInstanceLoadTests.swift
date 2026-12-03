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

/// One instance as the image cache pins it, and the processes that load it.
final class ImageLoadWorld {
  let data: ImageDataWorld
  let record = UnsafeMutablePointer<ImageInstanceRecord>.allocate(capacity: 1)
  let page = UInt64(ImageMemoryWorld.page)

  init(
    processes: Int = 4, objectSlots: Int = 8, frames: Int = 24, records: Bool = false,
    tls: Bool = false, pagesPerObject: Int = 4
  ) throws {
    data = try ImageDataWorld(
      processes: processes, objectSlots: objectSlots, frames: frames, records: records, tls: tls,
      pagesPerObject: pagesPerObject)
    record.initialize(to: ImageInstanceRecord())
  }

  deinit { record.deallocate() }

  var storage: ImageInstanceStorage {
    ImageInstanceStorage(
      code: data.world.state, data: data.state, attachments: data.world.attachments,
      record: record)
  }

  func target(_ space: UnsafePointer<UserAddressSpace>, base: UInt64) -> ImageProcessTarget {
    ImageProcessTarget(space: space, base: base, data: data.record())
  }

  /// The loader's writes of these tests: the slot at the start of the
  /// writable data is rebased, as a relative relocation does.
  static func rebase(_ memory: UnsafeMutableRawBufferPointer, _ base: UInt64) -> Bool {
    let at = CodeImageFixture.writableDataRVA
    let value = memory.loadUnaligned(fromByteOffset: at, as: UInt64.self)
    memory.storeBytes(of: value &+ base, toByteOffset: at, as: UInt64.self)
    return true
  }

  func load(
    _ target: ImageProcessTarget, in protected: HostedProtectedData, plan: [UInt8]? = nil,
    file: CodeImageFixture? = nil,
    writes: (UnsafeMutableRawBufferPointer, UInt64) -> Bool = ImageLoadWorld.rebase
  ) -> ImageProcessLoad {
    var machine = data.machine
    let source = file ?? data.code
    return source.file.withUnsafeBytes { bytes in
      (plan ?? data.plan).withUnsafeBufferPointer { protections in
        protected.kernel.loadProcess(
          source.inspected, file: bytes, code: data.code.segment, train: 26,
          protections: protections, objects: data.objects, storage: storage, target: target,
          staging: data.staging, frame: data.world.frame, machine: &machine, writes: writes)
      }
    }
  }

  func unload(
    _ instance: ImageProcessInstance, _ target: ImageProcessTarget,
    in protected: HostedProtectedData
  ) -> Bool {
    var machine = data.machine
    return data.plan.withUnsafeBufferPointer {
      protected.kernel.unloadProcess(
        instance, code: data.code.segment, protections: $0, objects: data.objects,
        storage: storage, target: target, frame: data.world.frame, machine: &machine)
    }
  }

  func populate(
    _ instance: ImageProcessInstance, in protected: HostedProtectedData
  ) throws -> ImageCodePopulation {
    var memory = try XCTUnwrap(
      ImageInstanceMapping(
        of: instance, code: data.code.segment, objects: data.objects, storage: storage,
        frame: data.world.frame, machine: data.machine))
    var scratch = [UInt8](repeating: 0, count: 4096)
    return data.code.nodes.withUnsafeBufferPointer { nodes in
      scratch.withUnsafeMutableBytes { bytes in
        protected.kernel.populateImageCode(
          data.code.segment, image: instance.image, nodes: nodes, witnessScratch: bytes,
          pageBudget: 16, memory: &memory)
      }
    }
  }

  func word(_ space: UnsafePointer<UserAddressSpace>, _ address: UInt64) throws -> UInt64 {
    let bytes = try data.bytes(space, at: address, count: 8)
    return bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
  }

  var fileWord: UInt64 {
    data.code.file.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0x10000, as: UInt64.self) }
  }
}

func loaded(_ load: ImageProcessLoad) throws -> ImageProcessInstance {
  guard case .loaded(let instance) = load else {
    XCTFail("\(load)")
    throw CancellationError()
  }
  return instance
}

/// Sections 7.2 step 3, 7.4 and 25.3 as one load: a process gets an
/// instance's data, the loader's writes, the final protections and the
/// instance's code in the one order, and a load that stops leaves nothing.
final class ImageInstanceLoadTests: XCTestCase {
  private let page = UInt64(ImageMemoryWorld.page)
  private let base: UInt64 = 1 << 40
  private let readOnly = UInt64(CodeImageFixture.readOnlyDataRVA)
  private let writable = UInt64(CodeImageFixture.writableDataRVA)

  func testALoadedProcessHasRelocatedSealedDataAndExecutesTheProvedCode() throws {
    let world = try ImageLoadWorld()
    let protected = try protectedData()
    try protected.machine.run(cpu: 0) {
      let space = try world.data.world.process(base: base, pages: 4)
      let target = world.target(space, base: base)
      let instance = try loaded(world.load(target, in: protected))

      XCTAssertEqual(world.record.pointee.reference, instance.image)
      XCTAssertEqual(protected.record(of: instance.image)?.state, .executable)
      XCTAssertEqual(try world.word(space, base + writable), world.fileWord &+ base)
      XCTAssertNotNil(space.pointee.lookup(base + readOnly, write: false, execute: false))
      XCTAssertNil(space.pointee.lookup(base + readOnly, write: true, execute: false))
      XCTAssertNotNil(space.pointee.lookup(base + writable, write: true, execute: false))
      XCTAssertNil(space.pointee.lookup(base + writable, write: false, execute: true))
      XCTAssertNil(space.pointee.queryMapping(base + page), "no code before a page proved")
      XCTAssertEqual(world.data.world.log.reads, 0)
      XCTAssertTrue(world.data.staging.allSatisfy { $0 == 0 })

      XCTAssertEqual(try world.populate(instance, in: protected), .mapped)
      let code = try XCTUnwrap(space.pointee.lookup(base + page, write: false, execute: true))
      XCTAssertEqual(world.data.objects.pointee.info(code.object)?.kind, .code)
      XCTAssertNil(space.pointee.lookup(base + page, write: true, execute: false))
    }
  }

  func testALaterProcessSharesTheCodeAndRecordAndGetsItsOwnRelocatedData() throws {
    let world = try ImageLoadWorld()
    let protected = try protectedData()
    try protected.machine.run(cpu: 0) {
      let first = try world.data.world.process(base: base, pages: 4)
      let a = world.target(first, base: base)
      let one = try loaded(world.load(a, in: protected))
      XCTAssertEqual(try world.populate(one, in: protected), .mapped)

      let otherBase = base + 64 * page
      let second = try world.data.world.process(base: otherBase, pages: 4)
      let b = world.target(second, base: otherBase)
      let two = try loaded(world.load(b, in: protected))
      XCTAssertEqual(two.image, one.image, "one record for the instance")
      XCTAssertNotEqual(two.attachment, one.attachment)
      // The first process's code stayed mapped through the second's load.
      let mine = try XCTUnwrap(first.pointee.lookup(base + page, write: false, execute: true))
      XCTAssertEqual(try world.populate(two, in: protected), .mapped)
      let theirs = try XCTUnwrap(
        second.pointee.lookup(otherBase + page, write: false, execute: true))
      XCTAssertEqual(mine.object, theirs.object)
      XCTAssertEqual(world.data.world.log.reads, 1, "storage was read for the first only")

      XCTAssertEqual(try world.word(first, base + writable), world.fileWord &+ base)
      XCTAssertEqual(try world.word(second, otherBase + writable), world.fileWord &+ otherBase)
      XCTAssertNil(second.pointee.lookup(otherBase + readOnly, write: true, execute: false))
    }
  }

  func testTheLastUnloadTakesTheInstanceAwayAndAnEarlierOneOnlyItsProcess() throws {
    let world = try ImageLoadWorld()
    let protected = try protectedData()
    let empty = world.data.objects.pointee.freeOrdinaryPages()
    try protected.machine.run(cpu: 0) {
      let first = try world.data.world.process(base: base, pages: 4)
      let a = world.target(first, base: base)
      let one = try loaded(world.load(a, in: protected))
      XCTAssertEqual(try world.populate(one, in: protected), .mapped)
      let otherBase = base + 64 * page
      let second = try world.data.world.process(base: otherBase, pages: 4)
      let b = world.target(second, base: otherBase)
      let two = try loaded(world.load(b, in: protected))
      XCTAssertEqual(try world.populate(two, in: protected), .mapped)

      XCTAssertFalse(world.unload(one, a, in: protected))
      for rva in [page, readOnly, writable] {
        XCTAssertNil(first.pointee.queryMapping(base + rva))
      }
      XCTAssertNotNil(second.pointee.lookup(otherBase + page, write: false, execute: true))
      XCTAssertEqual(try world.word(second, otherBase + writable), world.fileWord &+ otherBase)
      XCTAssertEqual(protected.record(of: two.image)?.state, .executable)

      XCTAssertTrue(world.unload(two, b, in: protected))
      XCTAssertTrue(world.storage.isUnloaded)
      XCTAssertNil(protected.record(of: two.image))
      for rva in [page, readOnly, writable] {
        XCTAssertNil(second.pointee.queryMapping(otherBase + rva))
      }
      XCTAssertEqual(world.data.objects.pointee.freeOrdinaryPages(), empty, "every frame is back")

      // The instance loads again from nothing.
      let again = try loaded(world.load(a, in: protected))
      XCTAssertEqual(try world.populate(again, in: protected), .mapped)
      XCTAssertEqual(try world.word(first, base + writable), world.fileWord &+ base)
    }
  }

  func testARefusedLoadLeavesTheProcessAndTheInstanceWithNothing() throws {
    let protected = try protectedData()
    try protected.machine.run(cpu: 0) {
      // The loader refuses its writes.
      let world = try ImageLoadWorld()
      let empty = world.data.objects.pointee.freeOrdinaryPages()
      let space = try world.data.world.process(base: base, pages: 4)
      let target = world.target(space, base: base)
      XCTAssertEqual(
        world.load(target, in: protected) { _, _ in false }, .writesFailed(.loaderRefused))
      XCTAssertTrue(world.storage.isUnloaded)
      XCTAssertFalse(target.data.pointee.isAttached)
      XCTAssertNil(space.pointee.queryMapping(base + writable))
      XCTAssertEqual(world.data.objects.pointee.freeOrdinaryPages(), empty)

      // A plan with a page both writable and executable: never executable.
      var plan = world.data.plan
      plan[3] = ImagePageProtection([.present, .read, .write, .execute]).rawValue
      guard case .notExecutable = world.load(target, in: protected, plan: plan) else {
        return XCTFail("a writable executable page was accepted")
      }
      XCTAssertTrue(world.storage.isUnloaded)
      XCTAssertFalse(target.data.pointee.isAttached)
      XCTAssertNil(space.pointee.queryMapping(base + writable))
      XCTAssertNil(space.pointee.queryMapping(base + readOnly))
      XCTAssertEqual(world.data.objects.pointee.freeOrdinaryPages(), empty)

      // Another image's file under this instance's code.
      let other = try CodeImageFixture(variant: 1, data: true)
      XCTAssertEqual(world.load(target, in: protected, file: other), .templateFailed)
      XCTAssertTrue(world.storage.isUnloaded)

      // And the same process then loads the right image.
      let instance = try loaded(world.load(target, in: protected))
      XCTAssertEqual(try world.populate(instance, in: protected), .mapped)
    }
  }

  func testARefusedLaterLoadLeavesTheOtherProcessesTheirs() throws {
    let world = try ImageLoadWorld(processes: 1)
    let protected = try protectedData()
    try protected.machine.run(cpu: 0) {
      let first = try world.data.world.process(base: base, pages: 4)
      let a = world.target(first, base: base)
      let one = try loaded(world.load(a, in: protected))
      XCTAssertEqual(try world.populate(one, in: protected), .mapped)
      let free = world.data.objects.pointee.freeOrdinaryPages()

      // The attachment table has room for one process.
      let otherBase = base + 64 * page
      let second = try world.data.world.process(base: otherBase, pages: 4)
      let b = world.target(second, base: otherBase)
      XCTAssertEqual(world.load(b, in: protected), .attachmentFailed)
      XCTAssertFalse(b.data.pointee.isAttached)
      XCTAssertNil(second.pointee.queryMapping(otherBase + writable))
      XCTAssertEqual(world.data.objects.pointee.freeOrdinaryPages(), free)

      // A process that already holds the instance keeps what it has.
      XCTAssertEqual(world.load(a, in: protected), .dataFailed(.alreadyAttached))
      XCTAssertEqual(world.data.state.pointee.processes, 1)
      XCTAssertEqual(protected.record(of: one.image)?.state, .executable)
      XCTAssertNotNil(first.pointee.lookup(base + page, write: false, execute: true))
      XCTAssertEqual(try world.word(first, base + writable), world.fileWord &+ base)
    }
  }

  func testAnInvalidatedInstanceLoadsIntoNoNewProcessUntilItsLastOneEnds() throws {
    let world = try ImageLoadWorld()
    let protected = try protectedData()
    try protected.machine.run(cpu: 0) {
      let first = try world.data.world.process(base: base, pages: 4)
      let a = world.target(first, base: base)
      let one = try loaded(world.load(a, in: protected))
      XCTAssertEqual(protected.kernel.invalidate(one.image), .written)

      let otherBase = base + 64 * page
      let second = try world.data.world.process(base: otherBase, pages: 4)
      let b = world.target(second, base: otherBase)
      XCTAssertEqual(world.load(b, in: protected), .instanceInvalid)
      XCTAssertFalse(b.data.pointee.isAttached)
      XCTAssertEqual(world.data.state.pointee.processes, 1)

      XCTAssertTrue(world.unload(one, a, in: protected))
      let fresh = try loaded(world.load(b, in: protected))
      XCTAssertEqual(protected.record(of: fresh.image)?.state, .executable)
      XCTAssertEqual(try world.populate(fresh, in: protected), .mapped)
    }
  }
}
