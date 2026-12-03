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

/// A process of the image with a thread-local template, and what
/// its main thread's area is made from.
struct ThreadAreaProcess {
  let world: ImageLaunchWorld
  let space: UnsafePointer<UserAddressSpace>
  let target: ImageProcessTarget
  let imageBase: UInt64
  let area = UnsafeMutablePointer<ProcessThreadArea>.allocate(capacity: 1)

  init(
    _ world: ImageLaunchWorld, in protected: HostedProtectedData, word: UInt64 = 1 << 20,
    launch: Bool = true
  ) throws {
    self.world = world
    let placement = try world.placement(word)
    imageBase = placement.range.lowerBound
    space = try world.load.data.world.process(base: imageBase, pages: 4)
    target = world.load.target(space, base: imageBase)
    area.initialize(to: ProcessThreadArea())
    if launch {
      guard case .loaded = try world.bind(target, in: protected, placement: placement) else {
        XCTFail("not bound")
        throw CancellationError()
      }
    }
  }

  /// The layout of a process whose one initial image is the fixture.
  func layout(surplus: Bool = true) throws -> StaticTLSLayout {
    var layout = try XCTUnwrap(world.tlsLayout)
    if surplus { XCTAssertTrue(layout.reserveSurplus()) }
    return layout
  }

  func make(
    at base: UInt64, layout: StaticTLSLayout, reservation: ImageTLSReservation? = nil,
    plan: [UInt8]? = nil, area: UnsafeMutablePointer<ProcessThreadArea>? = nil
  ) throws -> ProcessThreadAreaResult {
    let area = area ?? self.area
    let reservation = try reservation ?? XCTUnwrap(world.tlsReservation)
    var scratch = [UInt8](repeating: 0, count: 24)
    return (plan ?? Array(world.plan)).withUnsafeBufferPointer { protections in
      let images = [
        ProcessTLSImage(
          reservation: reservation, data: UnsafePointer(target.data), protections: protections)
      ]
      return images.withUnsafeBufferPointer { images in
        scratch.withUnsafeMutableBytes {
          ProcessMainThreadArea.make(
            layout: layout, images: images, space: space, base: base,
            objects: world.load.data.objects, area: area, scratch: $0)
        }
      }
    }
  }

  func discard() -> Bool {
    var machine = world.load.data.machine
    return ProcessMainThreadArea.discard(space: space, area: area, machine: &machine)
  }

  func bytes(_ address: UInt64, _ count: Int) throws -> [UInt8] {
    try world.load.data.bytes(space, at: address, count: count)
  }
}

/// Section 7.2 step 3 ("lays out static TLS") and TVISA.md section 19 for
/// the thread the kernel makes: the main thread starts with a control block
/// and every initial image's block, filled from the process's own relocated
/// template.
final class MainThreadAreaTests: XCTestCase {
  private let page = UInt64(ImageMemoryWorld.page)
  private let areaBase: UInt64 = 1 << 41

  private func world() throws -> ImageLaunchWorld {
    try ImageLaunchWorld(objectSlots: 10, frames: 32, tls: true, pagesPerObject: 8)
  }

  /// What the block of the fixture's image holds in a thread of a process
  /// that has the image at `base`.
  private func expectedBlock(_ world: ImageLaunchWorld, base: UInt64) -> [UInt8] {
    var block = Array(world.code.file[0x10000..<0x10000 + CodeImageFixture.tlsFileBytes])
    func put(_ value: UInt64, _ at: Int) {
      for i in 0..<8 { block[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    put(base + CodeImageFixture.relativeTargetRVA, 0)
    put((base + CodeImageFixture.authenticatedTargetRVA) | LaunchSigner.mark, 8)
    return block
      + [UInt8](
        repeating: 0, count: CodeImageFixture.tlsMemoryBytes - CodeImageFixture.tlsFileBytes)
  }

  func testTheMainThreadHasAControlBlockAndItsImagesRelocatedTemplate() throws {
    let world = try world()
    let protected = try protectedData()
    try protected.machine.run(cpu: 0) {
      let process = try ThreadAreaProcess(world, in: protected)
      let layout = try process.layout()
      let reservation = try XCTUnwrap(world.tlsReservation)
      XCTAssertTrue(reservation.hasTemplate)
      guard case .made(let pointer) = try process.make(at: areaBase, layout: layout) else {
        return XCTFail("no area")
      }
      XCTAssertEqual(pointer, process.area.pointee.threadPointer)
      XCTAssertEqual(pointer % layout.threadPointerAlignment, 0)
      XCTAssertTrue(process.area.pointee.range.contains(pointer))

      // The control block names itself and is otherwise zero.
      let control = try process.bytes(pointer, 64)
      XCTAssertEqual(control.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }, pointer)
      XCTAssertTrue(control[8...].allSatisfy { $0 == 0 })

      // The image's block is where its code was bound to find it, and holds
      // the template as this process relocated it.
      let block = UInt64(Int64(pointer) + reservation.blockOffset)
      XCTAssertEqual(
        try process.bytes(block, CodeImageFixture.tlsMemoryBytes),
        expectedBlock(world, base: process.imageBase))
      // The surplus for later images is there, zero.
      let after = block + UInt64(CodeImageFixture.tlsMemoryBytes)
      XCTAssertTrue(try process.bytes(after, 65536).allSatisfy { $0 == 0 })

      // Data, never code, with nothing mapped against either side, and not
      // the image's own pages.
      let range = process.area.pointee.range
      XCTAssertNotNil(process.space.pointee.lookup(range.lowerBound, write: true, execute: false))
      XCTAssertNil(process.space.pointee.lookup(range.lowerBound, write: false, execute: true))
      XCTAssertNil(process.space.pointee.queryMapping(range.lowerBound - page))
      XCTAssertNil(process.space.pointee.queryMapping(range.upperBound))
      XCTAssertNotEqual(
        process.space.pointee.lookup(pointer, write: false, execute: false)?.object,
        process.space.pointee.lookup(
          process.imageBase + UInt64(CodeImageFixture.tlsRVA), write: false, execute: false)?
          .object)
      XCTAssertEqual(try process.make(at: areaBase + (1 << 30), layout: layout), .alreadyMade)
    }
  }

  func testBlocksLieBelowTheControlBlockWhereTheMachinePutsThemThere() throws {
    let world = try world()
    world.tlsMachine = ElfMachine.x64
    let protected = try protectedData()
    try protected.machine.run(cpu: 0) {
      let process = try ThreadAreaProcess(world, in: protected)
      let layout = try process.layout()
      let reservation = try XCTUnwrap(world.tlsReservation)
      XCTAssertLessThan(reservation.blockOffset, 0)
      guard case .made(let pointer) = try process.make(at: areaBase, layout: layout) else {
        return XCTFail("no area")
      }
      let range = process.area.pointee.range
      XCTAssertEqual(pointer % layout.threadPointerAlignment, 0)
      XCTAssertGreaterThanOrEqual(pointer - range.lowerBound, layout.bytesBelowThreadPointer)
      XCTAssertLessThanOrEqual(pointer + 64, range.upperBound)
      let control = try process.bytes(pointer, 64)
      XCTAssertEqual(control.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }, pointer)
      XCTAssertTrue(control[8...].allSatisfy { $0 == 0 })
      let block = UInt64(Int64(pointer) + reservation.blockOffset)
      XCTAssertEqual(
        try process.bytes(block, CodeImageFixture.tlsMemoryBytes),
        expectedBlock(world, base: process.imageBase))
      // Everything below the block down to the area's start is surplus.
      XCTAssertTrue(
        try process.bytes(range.lowerBound, Int(block - range.lowerBound)).allSatisfy { $0 == 0 })
    }
  }

  func testEachProcessHasItsOwnRelocatedBlock() throws {
    let world = try ImageLaunchWorld(objectSlots: 14, frames: 48, tls: true, pagesPerObject: 8)
    let protected = try protectedData()
    try protected.machine.run(cpu: 0) {
      let one = try ThreadAreaProcess(world, in: protected, word: 1 << 20)
      let layout = try one.layout()
      let two = try ThreadAreaProcess(world, in: protected, word: 1 << 21)
      guard case .made(let first) = try one.make(at: areaBase, layout: layout),
        case .made(let second) = try two.make(at: areaBase, layout: layout)
      else { return XCTFail("no area") }
      let offset = try XCTUnwrap(world.tlsReservation).blockOffset
      XCTAssertEqual(
        try one.bytes(UInt64(Int64(first) + offset), CodeImageFixture.tlsMemoryBytes),
        expectedBlock(world, base: one.imageBase))
      XCTAssertEqual(
        try two.bytes(UInt64(Int64(second) + offset), CodeImageFixture.tlsMemoryBytes),
        expectedBlock(world, base: two.imageBase))
      XCTAssertNotEqual(one.imageBase, two.imageBase)
    }
  }

  func testARefusedAreaLeavesNothingAndADiscardedOneGivesItsMemoryBack() throws {
    let world = try world()
    let protected = try protectedData()
    try protected.machine.run(cpu: 0) {
      let process = try ThreadAreaProcess(world, in: protected)
      let objects = world.load.data.objects
      let free = objects.pointee.freeOrdinaryPages()
      let layout = try process.layout()

      // A layout later images could not be added to, and a thread pointer
      // that would not have the layout's alignment.
      XCTAssertEqual(
        try process.make(at: areaBase, layout: process.layout(surplus: false)), .layoutRefused)
      XCTAssertEqual(try process.make(at: areaBase + 8, layout: layout), .layoutRefused)

      // A block that is not in this layout: reserved after an image this
      // process does not have.
      let far = try world.code.file.withUnsafeBytes { file in
        var other = try XCTUnwrap(
          StaticTLSLayout(machine: ElfMachine.aarch64, threadPointerAlignment: 64))
        for _ in 0..<2048 {
          _ = try XCTUnwrap(reserveInitialImageTLS(world.code.inspected, file: file, layout: &other))
        }
        return try XCTUnwrap(reserveInitialImageTLS(world.code.inspected, file: file, layout: &other))
      }
      XCTAssertEqual(
        try process.make(at: areaBase, layout: layout, reservation: far), .imageRefused)

      // A template in pages the process does not hold as data.
      var plan = Array(world.plan)
      plan[CodeImageFixture.tlsRVA / Int(page)] =
        ImagePageProtection([.present, .read, .execute]).rawValue
      XCTAssertEqual(try process.make(at: areaBase, layout: layout, plan: plan), .imageRefused)

      // An address the process already uses.
      XCTAssertEqual(try process.make(at: process.imageBase, layout: layout), .mapFailed)

      XCTAssertFalse(process.area.pointee.isMade)
      XCTAssertNil(process.space.pointee.queryMapping(areaBase))
      XCTAssertEqual(objects.pointee.freeOrdinaryPages(), free)

      guard case .made(let pointer) = try process.make(at: areaBase, layout: layout) else {
        return XCTFail("no area")
      }
      XCTAssertLessThan(objects.pointee.freeOrdinaryPages(), free)
      XCTAssertTrue(process.discard())
      XCTAssertFalse(process.area.pointee.isMade)
      XCTAssertNil(process.space.pointee.queryMapping(pointer))
      XCTAssertEqual(objects.pointee.freeOrdinaryPages(), free)
      XCTAssertTrue(process.discard())
      guard case .made = try process.make(at: areaBase, layout: layout) else {
        return XCTFail("no area after a discard")
      }
    }
  }

  func testAnImageWhoseDataIsNotWrittenHasNoTemplateToCopy() throws {
    let world = try world()
    let protected = try protectedData()
    try protected.machine.run(cpu: 0) {
      // Bound once so the layout and reservation exist; this process has
      // no data of the image at all.
      _ = try ThreadAreaProcess(world, in: protected)
      let bare = try ThreadAreaProcess(world, in: protected, word: 1 << 21, launch: false)
      XCTAssertEqual(try bare.make(at: areaBase, layout: bare.layout()), .imageRefused)
      XCTAssertFalse(bare.area.pointee.isMade)
    }
  }
}

/// Making and discarding a main thread's area costs its own pages, however
/// many other processes have theirs (repository performance rule).
final class MainThreadAreaBenchmarks: XCTestCase {
  private func cost(live: Int, operations: Int) throws -> UInt64 {
    let world = try ImageLaunchWorld(
      processes: 2, objectSlots: live + 10, frames: live + 32, tls: true, pagesPerObject: 8)
    let protected = try protectedData()
    var best = UInt64.max
    try protected.machine.run(cpu: 0) {
      world.load.data.world.mappingRecords = live + 8
      let process = try ThreadAreaProcess(world, in: protected)
      let layout = try process.layout()
      let base: UInt64 = 1 << 41
      // Other areas in the same object space and address space.
      var others: [UnsafeMutablePointer<ProcessThreadArea>] = []
      for n in 1...live {
        let other = UnsafeMutablePointer<ProcessThreadArea>.allocate(capacity: 1)
        other.initialize(to: ProcessThreadArea())
        others.append(other)
        guard case .made = try process.make(at: base + UInt64(n) << 24, layout: layout, area: other)
        else { return XCTFail("no area") }
      }
      for _ in 0..<5 {
        let start = DispatchTime.now().uptimeNanoseconds
        var done = 0
        for _ in 0..<operations {
          if case .made = try process.make(at: base, layout: layout), process.discard() {
            done += 1
          }
        }
        best = min(best, DispatchTime.now().uptimeNanoseconds - start)
        XCTAssertEqual(done, operations)
      }
      for other in others { other.deallocate() }
    }
    return best
  }

  func testMakingAMainThreadAreaCostDoesNotGrowWithTheAreasThatExist() throws {
    let operations = 500
    _ = try cost(live: 8, operations: operations)
    let small = try cost(live: 8, operations: operations)
    let large = try cost(live: 1024, operations: operations)
    print(
      "main thread area make+discard: \(small / UInt64(operations)) ns beside 8 areas, "
        + "\(large / UInt64(operations)) ns beside 1024")
    XCTAssertLessThan(large, small * 4, "the cost grew with the areas that exist")
  }
}
