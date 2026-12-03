import Foundation
import TarwinLoader
import TarwinLoaderKernel
import TarwinLoaderMemory
import TarwinMM
import TarwinSecurity
import TarwinSecurityHosted
import TarwinSecurityKernel
import XCTest

/// The kernel's image cache over storage the test pins, beside one object
/// space, with two images to load through it.
final class ImageCacheWorld {
  let data: ImageDataWorld
  /// A second image: another build identifier.
  let other: CodeImageFixture
  let otherLog: ImageMachineLog
  var cache: ImageInstanceCache
  private let release: () -> Void

  init(instances: Int = 4, loads: Int = 8, objectSlots: Int = 16, frames: Int = 48) throws {
    data = try ImageDataWorld(processes: 1, objectSlots: objectSlots, frames: frames)
    other = try CodeImageFixture(variant: 1, data: true)
    otherLog = ImageMachineLog(storage: other.pristine)
    let nodes = UnsafeMutableBufferPointer<ImageSharingCacheNode>.allocate(capacity: instances)
    nodes.initialize(repeating: ImageSharingCacheNode())
    let codes = UnsafeMutableBufferPointer<ImageCodeState>.allocate(capacity: instances)
    codes.initialize(repeating: ImageCodeState())
    let datas = UnsafeMutableBufferPointer<ImageDataState>.allocate(capacity: instances)
    datas.initialize(repeating: ImageDataState())
    let records = UnsafeMutableBufferPointer<ImageInstanceRecord>.allocate(capacity: instances)
    records.initialize(repeating: ImageInstanceRecord())
    let attachments = UnsafeMutableBufferPointer<ImageAttachment>.allocate(capacity: loads)
    attachments.initialize(repeating: ImageAttachment())
    release = {
      nodes.deallocate()
      codes.deallocate()
      datas.deallocate()
      records.deallocate()
      attachments.deallocate()
    }
    guard
      let made = ImageInstanceCache(
        nodes: nodes, codes: codes, datas: datas, records: records, attachments: attachments)
    else {
      release()
      throw CancellationError()
    }
    cache = made
  }

  deinit { release() }

  var image: CodeImageFixture { data.code }

  static func train(_ year: UInt8 = 26, _ month: UInt8 = 11, _ week: UInt8 = 1) throws
    -> LoaderTrainVersion
  {
    try XCTUnwrap(LoaderTrainVersion(year: year, month: month, week: week))
  }

  func hold(_ image: CodeImageFixture, _ train: LoaderTrainVersion) throws -> ImageInstanceHold {
    guard case .held(let hold) = cache.acquire(image.segment, runningTrain: train) else {
      XCTFail("no hold")
      throw CancellationError()
    }
    return hold
  }

  private func machine(_ image: CodeImageFixture) -> LoggedImageMachine {
    LoggedImageMachine(
      log: image.segment.codeSigningIdentity == other.segment.codeSigningIdentity
        ? otherLog : data.world.log, objects: data.objects)
  }

  func target(_ space: UnsafePointer<UserAddressSpace>, base: UInt64) -> ImageProcessTarget {
    ImageProcessTarget(space: space, base: base, data: data.record())
  }

  func load(
    _ image: CodeImageFixture, _ hold: ImageInstanceHold, _ target: ImageProcessTarget,
    in protected: HostedProtectedData
  ) -> ImageProcessLoad {
    var machine = machine(image)
    return image.file.withUnsafeBytes { bytes in
      data.plan.withUnsafeBufferPointer { protections in
        protected.kernel.loadProcess(
          image.inspected, file: bytes, code: image.segment, train: hold.train,
          protections: protections, objects: data.objects, storage: hold.storage, target: target,
          staging: data.staging, frame: data.world.frame, machine: &machine,
          writes: ImageLoadWorld.rebase)
      }
    }
  }

  func unload(
    _ image: CodeImageFixture, _ instance: ImageProcessInstance, _ hold: ImageInstanceHold,
    _ target: ImageProcessTarget, in protected: HostedProtectedData
  ) -> Bool {
    var machine = machine(image)
    return data.plan.withUnsafeBufferPointer {
      protected.kernel.unloadProcess(
        instance, code: image.segment, protections: $0, objects: data.objects,
        storage: hold.storage, target: target, frame: data.world.frame, machine: &machine)
    }
  }

  func populate(
    _ image: CodeImageFixture, _ instance: ImageProcessInstance, _ hold: ImageInstanceHold,
    in protected: HostedProtectedData
  ) throws -> ImageCodePopulation {
    var memory = try XCTUnwrap(
      ImageInstanceMapping(
        of: instance, code: image.segment, objects: data.objects, storage: hold.storage,
        frame: data.world.frame, machine: machine(image)))
    var scratch = [UInt8](repeating: 0, count: 4096)
    return image.nodes.withUnsafeBufferPointer { nodes in
      scratch.withUnsafeMutableBytes { bytes in
        protected.kernel.populateImageCode(
          image.segment, image: instance.image, nodes: nodes, witnessScratch: bytes,
          pageBudget: 16, memory: &memory)
      }
    }
  }
}

/// Section 7.2, last paragraph: images are cached per train, and a process
/// that loads an image another process has loaded gets the same instance.
final class ImageInstanceCacheTests: XCTestCase {
  private let page = UInt64(ImageMemoryWorld.page)
  private let base: UInt64 = 1 << 40

  func testProcessesLoadingOneImageUnderOneTrainShareItsInstance() throws {
    let world = try ImageCacheWorld()
    let protected = try protectedData()
    let train = try ImageCacheWorld.train()
    try protected.machine.run(cpu: 0) {
      let firstSpace = try world.data.world.process(base: base, pages: 4)
      let first = world.target(firstSpace, base: base)
      let holdOne = try world.hold(world.image, train)
      let one = try loaded(world.load(world.image, holdOne, first, in: protected))
      XCTAssertEqual(try world.populate(world.image, one, holdOne, in: protected), .mapped)

      let otherBase = base + 64 * page
      let secondSpace = try world.data.world.process(base: otherBase, pages: 4)
      let second = world.target(secondSpace, base: otherBase)
      let holdTwo = try world.hold(world.image, train)
      let two = try loaded(world.load(world.image, holdTwo, second, in: protected))
      XCTAssertEqual(try world.populate(world.image, two, holdTwo, in: protected), .mapped)

      XCTAssertEqual(world.cache.count, 1)
      XCTAssertEqual(holdTwo.slot, holdOne.slot)
      XCTAssertEqual(two.image, one.image, "one code-signing record")
      XCTAssertNotEqual(two.attachment, one.attachment)
      let mine = try XCTUnwrap(firstSpace.pointee.lookup(base + page, write: false, execute: true))
      let theirs = try XCTUnwrap(
        secondSpace.pointee.lookup(otherBase + page, write: false, execute: true))
      XCTAssertEqual(mine.object, theirs.object, "the same code pages")
      XCTAssertEqual(world.data.world.log.reads, 1, "storage was read for the first only")
      XCTAssertEqual(protected.record(of: one.image)?.train, holdOne.train)
      XCTAssertTrue(world.cache.validate())
    }
  }

  func testAnotherImageAndAnotherTrainAreOtherInstances() throws {
    let world = try ImageCacheWorld()
    let protected = try protectedData()
    let train = try ImageCacheWorld.train()
    let later = try ImageCacheWorld.train(26, 11, 2)
    try protected.machine.run(cpu: 0) {
      var instances: [(CodeImageFixture, ImageProcessInstance, ImageInstanceHold)] = []
      for (n, entry) in [(world.image, train), (world.other, train), (world.image, later)]
        .enumerated()
      {
        let at = base + UInt64(n) * 64 * page
        let space = try world.data.world.process(base: at, pages: 4)
        let hold = try world.hold(entry.0, entry.1)
        let instance = try loaded(
          world.load(entry.0, hold, world.target(space, base: at), in: protected))
        XCTAssertEqual(try world.populate(entry.0, instance, hold, in: protected), .mapped)
        instances.append((entry.0, instance, hold))
      }
      XCTAssertEqual(world.cache.count, 3)
      XCTAssertEqual(Set(instances.map { $0.2.slot }).count, 3)
      XCTAssertNotEqual(instances[0].1.image, instances[1].1.image)
      XCTAssertNotEqual(instances[0].1.image, instances[2].1.image)
      XCTAssertNotEqual(instances[0].2.train, instances[2].2.train)
      XCTAssertEqual(protected.record(of: instances[2].1.image)?.train, instances[2].2.train)
      // Each instance proved its own code from its own storage.
      XCTAssertEqual(world.data.world.log.reads, 2)
      XCTAssertEqual(world.otherLog.reads, 1)
      XCTAssertTrue(world.cache.validate())
    }
  }

  func testTheLastUnloadTakesTheInstanceOutOfTheCacheAndAnEarlierOneLeavesIt() throws {
    let world = try ImageCacheWorld()
    let protected = try protectedData()
    let train = try ImageCacheWorld.train()
    try protected.machine.run(cpu: 0) {
      let firstSpace = try world.data.world.process(base: base, pages: 4)
      let first = world.target(firstSpace, base: base)
      let holdOne = try world.hold(world.image, train)
      let one = try loaded(world.load(world.image, holdOne, first, in: protected))
      let otherBase = base + 64 * page
      let secondSpace = try world.data.world.process(base: otherBase, pages: 4)
      let second = world.target(secondSpace, base: otherBase)
      let holdTwo = try world.hold(world.image, train)
      let two = try loaded(world.load(world.image, holdTwo, second, in: protected))
      XCTAssertEqual(try world.populate(world.image, two, holdTwo, in: protected), .mapped)

      // A process that still has the instance keeps its hold.
      XCTAssertEqual(world.cache.release(holdOne), .refused)
      XCTAssertFalse(world.unload(world.image, one, holdOne, first, in: protected))
      XCTAssertEqual(world.cache.release(holdOne), .released)
      XCTAssertEqual(world.cache.release(holdOne), .refused, "a hold is given back once")
      XCTAssertEqual(world.cache.count, 1)
      XCTAssertEqual(protected.record(of: two.image)?.state, .executable)
      XCTAssertNotNil(secondSpace.pointee.lookup(otherBase + page, write: false, execute: true))

      XCTAssertTrue(world.unload(world.image, two, holdTwo, second, in: protected))
      XCTAssertEqual(world.cache.release(holdTwo), .evicted)
      XCTAssertEqual(world.cache.count, 0)
      XCTAssertEqual(world.cache.holds, 0)
      XCTAssertEqual(world.cache.release(holdTwo), .refused)
      XCTAssertTrue(world.cache.validate())

      // The image loads again as a new instance, proved again.
      let again = try world.hold(world.image, train)
      let three = try loaded(world.load(world.image, again, first, in: protected))
      XCTAssertEqual(try world.populate(world.image, three, again, in: protected), .mapped)
      XCTAssertEqual(world.data.world.log.reads, 2)
      XCTAssertEqual(world.cache.release(holdTwo), .refused, "a hold of the evicted instance")
      XCTAssertEqual(world.cache.count, 1)
    }
  }

  func testARefusedLoadGivesItsHoldBackAndLeavesNoInstance() throws {
    let world = try ImageCacheWorld()
    let protected = try protectedData()
    let train = try ImageCacheWorld.train()
    try protected.machine.run(cpu: 0) {
      let space = try world.data.world.process(base: base, pages: 4)
      let target = world.target(space, base: base)
      let hold = try world.hold(world.image, train)
      var machine = LoggedImageMachine(log: world.data.world.log, objects: world.data.objects)
      let refused = world.image.file.withUnsafeBytes { bytes in
        world.data.plan.withUnsafeBufferPointer { protections in
          protected.kernel.loadProcess(
            world.image.inspected, file: bytes, code: world.image.segment, train: hold.train,
            protections: protections, objects: world.data.objects, storage: hold.storage,
            target: target, staging: world.data.staging, frame: world.data.world.frame,
            machine: &machine, writes: { _, _ in false })
        }
      }
      XCTAssertEqual(refused, .writesFailed(.loaderRefused))
      XCTAssertEqual(world.cache.release(hold), .evicted)
      XCTAssertEqual(world.cache.count, 0)
      XCTAssertEqual(protected.liveImageCount, 0)
      XCTAssertTrue(world.cache.validate())
    }
  }

  func testAFullCacheRefusesANewInstanceAndAFullTableANewLoad() throws {
    let world = try ImageCacheWorld(instances: 2, loads: 3)
    let train = try ImageCacheWorld.train()
    let later = try ImageCacheWorld.train(26, 11, 2)
    let a = try world.hold(world.image, train)
    let b = try world.hold(world.other, train)
    guard case .noInstance = world.cache.acquire(world.image.segment, runningTrain: later) else {
      return XCTFail("a third instance in two slots")
    }
    XCTAssertEqual(world.cache.holds, 2, "the refused load reserved nothing")
    // A cached image is still found, until the loads are spent.
    let c = try world.hold(world.image, train)
    XCTAssertEqual(c.slot, a.slot)
    guard case .noAttachment = world.cache.acquire(world.other.segment, runningTrain: train) else {
      return XCTFail("a fourth load in three attachments")
    }
    XCTAssertEqual(world.cache.release(b), .evicted)
    let d = try world.hold(world.image, later)
    XCTAssertNotEqual(d.slot, a.slot)
    XCTAssertEqual(world.cache.release(a), .released)
    XCTAssertEqual(world.cache.release(c), .evicted)
    XCTAssertEqual(world.cache.release(d), .evicted)
    XCTAssertEqual(world.cache.count, 0)
    XCTAssertTrue(world.cache.validate())
  }
}
