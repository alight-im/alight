import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
import TarwinArmBootstrap
import TarwinIPCChannels
import TarwinObject
import TarwinRvBootstrap
import TarwinX64Bootstrap
import XCTest

/// Exercises the composition edge over real object, channel and architecture
/// validation types. The fixture is deliberately explicit about its pinned
/// storage: first-entry construction is meaningful only while the child,
/// channel, tables and backing frames are privately owned.
final class FirstEntryTests: XCTestCase {
  func testControlStackProofsBindTheExactChildStackAndSerializeEntryState() {
    let ids = KoidSource()
    let heads = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 4)
    heads.initialize(
      to: ObjectHeader(source: ids, ownerJob: 0, kind: TarwinKind.job, maximumRights: 258)!)
    for (index, kind) in [TarwinKind.process, TarwinKind.channel, TarwinKind.channel].enumerated() {
      let maximumRights: UInt64 =
        kind == TarwinKind.process ? TarwinObjectRights.processObjectCeiling : 7
      (heads + index + 1).initialize(
        to: ObjectHeader(
          source: ids, ownerJob: heads.pointee.koid, kind: kind, maximumRights: maximumRights)!)
    }
    let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 1)
    let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 1)
    let slots = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 1)
    let cells = UnsafeMutablePointer<HandleCell>.allocate(capacity: 5)
    let messages = UnsafeMutablePointer<ChannelSize>.allocate(capacity: 2)
    let grants = UnsafeMutablePointer<ObjectGrant>.allocate(capacity: 128)
    let bytes = UnsafeMutableRawPointer.allocate(byteCount: 128, alignment: 8)
    jobs.initialize(repeating: JobNode())
    members.initialize(repeating: JobMember())
    slots.initialize(repeating: ThreadSlot())
    messages.initialize(repeating: ChannelSize(), count: 2)
    let limits = JobLimits(
      processes: 1, threadsPerProcess: 1, handlesPerProcess: 3,
      footprint: 8192, cpuShare: 1, maxQos: 1, jetsamBand: 0, ioRank: 0, entitlements: 0,
      denials: 0, killOnClose: false)
    guard let tree = JobTree(jobs: jobs, members: members, root: heads.pointee, limits: limits),
      var process = ProcessExecution(
        header: .init(heads + 1), job: tree.root, tree: tree,
        slots: .init(start: slots.baseAddress, count: 1),
        cells: .init(start: cells, count: 3), salt: 19, initialMap: 0x100000),
      var staging = HandleTable(storage: .init(start: cells + 3, count: 2), salt: 3)
    else {
      XCTFail("fixture construction failed")
      return
    }
    func queue(_ index: Int) -> ChannelQueue {
      ChannelQueue(
        lengths: .init(start: messages + index, count: 1),
        bytes: .init(start: bytes + 64 * index, count: 64),
        grants: .init(start: grants + 64 * index, count: 64))!
    }
    var pair = ChannelPair(a: .init(heads + 2), b: .init(heads + 3), toA: queue(0), toB: queue(1))!
    defer {
      pair.close(.a, retire: { _ in XCTFail() }, notify: { _ in })
      pair.close(.b, retire: { _ in XCTFail() }, notify: { _ in })
      staging.drain { _ in XCTFail() }
      _ = process.withHandles(tree: tree) { $0.drain { _ in XCTFail() } }
      for index in 0..<4 { XCTAssertEqual((heads + index).pointee.release(), .destroy) }
      heads.deinitialize(count: 4)
      heads.deallocate()
      jobs.deinitialize()
      jobs.deallocate()
      members.deinitialize()
      members.deallocate()
      slots.deinitialize()
      slots.deallocate()
      cells.deinitialize(count: 5)
      cells.deallocate()
      messages.deinitialize(count: 2)
      messages.deallocate()
      bytes.deallocate()
      grants.deallocate()
    }

    guard case .installed(let startupHandle) = staging.install(.init(heads), rights: 258)
    else {
      XCTFail("startup capability installation failed")
      return
    }
    var tag: UInt32 = 13
    var startupName = startupHandle
    var startupScratch = [UInt8](repeating: 0, count: 64)
    let token = withUnsafePointer(to: &tag) { tags in
      withUnsafePointer(to: &startupName) { names in
        startupScratch.withUnsafeMutableBytes { scratch in
          pair.preloadStartup(
            child: &process, tree: tree, app: 1, flags: 0,
            tags: .init(start: tags, count: 1), names: .init(start: names, count: 1),
            staging: &staging, scratch: scratch,
            invalidate: { _ in }, retire: { _ in XCTFail() })
        }
      }
    }
    guard let token else {
      XCTFail("startup preload failed")
      return
    }

    // x64: two ordinary stack pages, one minimum shadow-stack page and a
    // separate TCB page. The control proof records the exact sizing input.
    do {
      let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 4096, alignment: 4096)
      defer { storage.deallocate() }
      guard var tables = X64UserTranslation(backing: storage, physical: 0x100000, paBits: 48)
      else {
        XCTFail("x64 translation construction failed")
        return
      }
      let entry = UInt64(0x1_0000_0010)
      let image = UInt64(0x1_0000_0000)..<UInt64(0x1_0000_1000)
      let stack = UInt64(0x1_0002_0000)..<UInt64(0x1_0002_2000)
      let shadow = UInt64(0x1_0004_0000)..<UInt64(0x1_0004_4000)
      let tcb = UInt64(0x1_0000_8040)
      XCTAssertTrue(tables.insert(virtual: image.lowerBound, physical: 0x200000, write: false, execute: true))
      XCTAssertTrue(tables.insert(virtual: 0x1_0000_8000, physical: 0x201000, write: true, execute: false))
      XCTAssertTrue(tables.insert(virtual: stack.lowerBound, physical: 0x202000, write: true, execute: false))
      XCTAssertTrue(tables.insert(virtual: stack.lowerBound + 4096, physical: 0x203000, write: true, execute: false))
      XCTAssertTrue(tables.insertShadow(virtual: shadow.lowerBound, physical: 0x300000))
      XCTAssertTrue(tables.insertShadow(virtual: shadow.lowerBound + 4096, physical: 0x301000))
      XCTAssertTrue(tables.insertShadow(virtual: shadow.lowerBound + 8192, physical: 0x302000))
      XCTAssertTrue(tables.insertShadow(virtual: shadow.lowerBound + 12288, physical: 0x303000))
      guard
        let control = X64ChildControlStack(
          tables: tables, shadow: shadow, physical: 0x300000,
          stackBytes: stack.upperBound - stack.lowerBound),
        let wrongSized = X64ChildControlStack(
          tables: tables, shadow: shadow, physical: 0x300000, stackBytes: 4096)
      else {
        XCTFail("x64 control proof construction failed")
        return
      }
      XCTAssertNil(initialX64ChildFrame(
        token, child: process, tree: tree, channel: pair, tables: tables,
        entry: entry, imageRX: image, stack: stack, tcb: tcb, controlStack: wrongSized))
      let otherStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 4096, alignment: 4096)
      defer { otherStorage.deallocate() }
      guard var otherTables = X64UserTranslation(backing: otherStorage, physical: 0x110000, paBits: 48),
        otherTables.insertShadow(virtual: shadow.lowerBound, physical: 0x310000),
        otherTables.insertShadow(virtual: shadow.lowerBound + 4096, physical: 0x311000),
        otherTables.insertShadow(virtual: shadow.lowerBound + 8192, physical: 0x312000),
        otherTables.insertShadow(virtual: shadow.lowerBound + 12288, physical: 0x313000),
        let otherControl = X64ChildControlStack(
          tables: otherTables, shadow: shadow, physical: 0x310000,
          stackBytes: stack.upperBound - stack.lowerBound)
      else {
        XCTFail("alternate x64 control proof construction failed")
        return
      }
      XCTAssertNil(initialX64ChildFrame(
        token, child: process, tree: tree, channel: pair, tables: tables,
        entry: entry, imageRX: image, stack: stack, tcb: tcb, controlStack: otherControl))
      guard let first = initialX64ChildFrame(
        token, child: process, tree: tree, channel: pair, tables: tables,
        entry: entry, imageRX: image, stack: stack, tcb: tcb, controlStack: control)
      else {
        XCTFail("valid x64 first-entry frame rejected")
        return
      }
      XCTAssertEqual(first.state.rip, entry)
      XCTAssertEqual(first.controlStack.architectural.pointer, shadow.upperBound)
      let frame = UnsafeMutableRawBufferPointer.allocate(
        byteCount: X64TrapLayout.allocationSize + 64, alignment: X64TrapLayout.alignment)
      defer { frame.deallocate() }
      XCTAssertTrue(unsafe first.writeTrapFrame(into: frame))
      let misaligned = UnsafeMutableRawBufferPointer(
        start: frame.baseAddress!.advanced(by: 1), count: X64TrapLayout.allocationSize)
      XCTAssertFalse(unsafe first.writeTrapFrame(into: misaligned))
      func x64Word(_ offset: Int) -> UInt64 {
        frame.baseAddress!.load(fromByteOffset: offset, as: UInt64.self)
      }
      XCTAssertEqual(x64Word(X64TrapLayout.rip), entry)
      XCTAssertEqual(x64Word(X64TrapLayout.userCET), X64UserCET.tarwinUser)
      XCTAssertEqual(x64Word(X64TrapLayout.userSSP), shadow.upperBound)
    }

    // aarch64: the control proof is optional because FEAT_GCS is optional,
    // but when present it is bound to the same root and exact stack size.
    do {
      let page = UInt64(16384)
      let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * Int(page), alignment: Int(page))
      defer { storage.deallocate() }
      guard var tables = ArmUserTranslation(
        backing: storage, physical: 0x100000, layout: .guarded)
      else {
        XCTFail("aarch64 translation construction failed")
        return
      }
      let ordinary = UInt64(1) << 43
      let entry = UInt64(1) << 32
      let image = entry..<(entry + 32)
      let stack = (ordinary + 8 * page)..<(ordinary + 9 * page)
      let shadow = (ordinary + 12 * page)..<(ordinary + 13 * page)
      let tcb = ordinary + 10 * page + 64
      XCTAssertTrue(tables.insert(virtual: entry, physical: 0x200000, write: false, execute: true))
      XCTAssertTrue(tables.insert(virtual: stack.lowerBound, physical: 0x210000, write: true, execute: false))
      XCTAssertTrue(tables.insert(virtual: tcb & ~(page - 1), physical: 0x220000, write: true, execute: false))
      XCTAssertTrue(tables.insertControlPage(virtual: shadow.lowerBound, physical: 0x300000))
      guard
        let control = ArmChildControlStack(
          tables: tables, shadow: shadow, physical: 0x300000,
          stackBytes: stack.upperBound - stack.lowerBound),
        let wrongSized = ArmChildControlStack(
          tables: tables, shadow: shadow, physical: 0x300000, stackBytes: page * 2)
      else {
        XCTFail("aarch64 control proof construction failed")
        return
      }
      XCTAssertNil(initialArmChildFrame(
        token, child: process, tree: tree, channel: pair, tables: tables,
        entry: entry + 16, imageRX: image, stack: stack, tcb: tcb, controlStack: wrongSized))
      guard let first = initialArmChildFrame(
        token, child: process, tree: tree, channel: pair, tables: tables,
        entry: entry + 16, imageRX: image, stack: stack, tcb: tcb, controlStack: control)
      else {
        XCTFail("valid aarch64 first-entry frame rejected")
        return
      }
      XCTAssertEqual(first.elr, entry + 16)
      XCTAssertEqual(first.userGCSPointer, shadow.upperBound - 8)
    }

    // rv64 carries its exact extent and sizing input in the architecture
    // proof itself; the composition binder must preserve that behavior.
    do {
      let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 4096, alignment: 4096)
      defer { storage.deallocate() }
      guard var tables = RvUserTranslation(backing: storage, physical: 0x100000) else {
        XCTFail("rv64 translation construction failed")
        return
      }
      let entry = UInt64(0x1_0000_0010)
      let image = UInt64(0x1_0000_0000)..<UInt64(0x1_0000_1000)
      let stack = UInt64(0x1_0002_0000)..<UInt64(0x1_0002_2000)
      let shadow = UInt64(0x1_0004_0000)..<UInt64(0x1_0004_4000)
      let tcb = UInt64(0x1_0000_8040)
      XCTAssertTrue(tables.insert(virtual: image.lowerBound, physical: 0x200000, write: false, execute: true))
      XCTAssertTrue(tables.insert(virtual: 0x1_0000_8000, physical: 0x201000, write: true, execute: false))
      XCTAssertTrue(tables.insert(virtual: stack.lowerBound, physical: 0x202000, write: true, execute: false))
      XCTAssertTrue(tables.insert(virtual: stack.lowerBound + 4096, physical: 0x203000, write: true, execute: false))
      XCTAssertTrue(tables.insertShadow(virtual: shadow.lowerBound, physical: 0x300000))
      XCTAssertTrue(tables.insertShadow(virtual: shadow.lowerBound + 4096, physical: 0x301000))
      XCTAssertTrue(tables.insertShadow(virtual: shadow.lowerBound + 8192, physical: 0x302000))
      XCTAssertTrue(tables.insertShadow(virtual: shadow.lowerBound + 12288, physical: 0x303000))
      guard
        let control = RvInitialControlStack(
          tables: tables, shadow: shadow, physical: 0x300000,
          stackBytes: stack.upperBound - stack.lowerBound),
        let wrongSized = RvInitialControlStack(
          tables: tables, shadow: shadow, physical: 0x300000, stackBytes: 4096)
      else {
        XCTFail("rv64 control proof construction failed")
        return
      }
      XCTAssertNil(initialRvChildFrame(
        token, child: process, tree: tree, channel: pair, tables: tables,
        entry: entry, imageRX: image, stack: stack, tcb: tcb, controlStack: wrongSized))
      guard let first = initialRvChildFrame(
        token, child: process, tree: tree, channel: pair, tables: tables,
        entry: entry, imageRX: image, stack: stack, tcb: tcb, controlStack: control)
      else {
        XCTFail("valid rv64 first-entry frame rejected")
        return
      }
      XCTAssertEqual(first.sepc, entry)
      XCTAssertEqual(first.userSSP, shadow.upperBound)
    }
  }
}
