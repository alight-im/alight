import XCTest
@testable import TarwinObject

private struct ScriptedEntropy: HandleSaltEntropySource {
  var words: [UInt64?]
  var draws = 0

  mutating func nextHandleSaltEntropy() -> UInt64? {
    draws += 1
    guard !words.isEmpty else { return nil }
    return words.removeFirst()
  }
}


private func didConstruct<T: ~Copyable>(_ value: consuming T?) -> Bool {
  switch consume value {
  case .some(let instance):
    _ = consume instance
    return true
  case .none:
    return false
  }
}

private func withProcessBacking(
  slotCount: Int = 2,
  cellCount: Int = 4,
  processLimit: UInt32 = 1,
  _ body: (
    borrowing JobTree, UnsafeMutablePointer<ObjectHeader>,
    UnsafeMutableBufferPointer<ThreadSlot>, UnsafeMutableBufferPointer<HandleCell>
  ) -> Bool
) {
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 1)
  let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 1)
  let slots = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: slotCount)
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: cellCount)
  let headers = UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: 2)
  jobs.initialize(repeating: JobNode())
  members.initialize(repeating: JobMember())
  slots.initialize(repeating: ThreadSlot())
  var cellsInitialized = false
  defer {
    if cellsInitialized { cells.deinitialize() }
    cells.deallocate()
    slots.deinitialize()
    slots.deallocate()
    headers.deinitialize()
    headers.deallocate()
    members.deinitialize()
    members.deallocate()
    jobs.deinitialize()
    jobs.deallocate()
  }
  let ids = KoidSource()
  let root = headers.baseAddress!
  let processObject = root + 1
  root.initialize(
    to: ObjectHeader(source: ids, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)!)
  processObject.initialize(
    to: ObjectHeader(
      source: ids, ownerJob: root.pointee.koid, kind: TarwinKind.process,
      maximumRights: TarwinObjectRights.processObjectCeiling)!)
  let limits = JobLimits(
    processes: processLimit, threadsPerProcess: 2, handlesPerProcess: 32, footprint: 8192,
    cpuShare: 10, maxQos: 5, jetsamBand: 3, ioRank: 2, entitlements: .max,
    denials: 0, killOnClose: false)
  guard let tree = JobTree(jobs: jobs, members: members, root: root.pointee, limits: limits)
  else {
    XCTFail("test job tree construction failed")
    return
  }
  cellsInitialized = body(tree, processObject, slots, cells)
}

final class HandleNamespaceTests: XCTestCase {
  func testProcessCreationDrawsFreshEntropyOnceAndEncodesItsLowByte() {
    withProcessBacking { tree, processObject, slots, cells in
      var entropy = ScriptedEntropy(words: [0x9c24_81b7_0034_56ef])
      guard var process = ProcessExecution(
        header: .init(processObject), job: tree.root, tree: tree,
        slots: slots, cells: cells, entropy: &entropy)
      else {
        XCTFail("entropy-backed process construction failed")
        return false
      }
      XCTAssertEqual(entropy.draws, 1)
      guard case .installed(let name) = process.currentHandle(tree: tree) else {
        XCTFail("the process current handle did not install")
        return true
      }
      XCTAssertEqual(UInt8(truncatingIfNeeded: name >> 56), 0xef)
      XCTAssertEqual(tree.usage(tree.root)?.processes, 1)
      return true
    }
  }

  func testUnavailableEntropyFailsClosedBeforeProcessAttachment() {
    withProcessBacking { tree, processObject, slots, cells in
      var entropy = ScriptedEntropy(words: [nil])
      let constructed = didConstruct(ProcessExecution(
        header: .init(processObject), job: tree.root, tree: tree,
        slots: slots, cells: cells, entropy: &entropy))
      XCTAssertFalse(constructed)
      XCTAssertEqual(entropy.draws, 1)
      XCTAssertEqual(tree.usage(tree.root)?.processes, 0)
      XCTAssertEqual(tree.usage(tree.root)?.footprint, 0)
      return false
    }
  }

  func testMalformedProcessBackingConsumesNoEntropy() {
    withProcessBacking(slotCount: 0) { tree, processObject, slots, cells in
      var entropy = ScriptedEntropy(words: [0xffff_ffff_ffff_ff77])
      let constructed = didConstruct(ProcessExecution(
        header: .init(processObject), job: tree.root, tree: tree,
        slots: slots, cells: cells, entropy: &entropy))
      XCTAssertFalse(constructed)
      XCTAssertEqual(entropy.draws, 0)
      XCTAssertEqual(tree.usage(tree.root)?.processes, 0)
      return false
    }
  }

  func testAttachmentRefusalAfterEntropyDrawPublishesNoProcess() {
    withProcessBacking(processLimit: 0) { tree, processObject, slots, cells in
      var entropy = ScriptedEntropy(words: [0x1200_0000_0000_0093])
      let constructed = didConstruct(ProcessExecution(
        header: .init(processObject), job: tree.root, tree: tree,
        slots: slots, cells: cells, entropy: &entropy))
      XCTAssertFalse(constructed)
      XCTAssertEqual(entropy.draws, 1)
      XCTAssertEqual(tree.usage(tree.root)?.processes, 0)
      XCTAssertEqual(tree.usage(tree.root)?.footprint, 0)
      return false
    }
  }

  func testNilBackedPositiveStorageConsumesNoEntropy() {
    withProcessBacking { tree, processObject, slots, _ in
      var entropy = ScriptedEntropy(words: [0xffff_ffff_ffff_ff77])
      // A nil start with a positive count cannot be written through the
      // checked buffer initializer, but the kernel's unchecked builds can
      // receive exactly that shape from a broken composition; the preflight
      // must reject it before any entropy is drawn. The bitcast reuses the
      // buffer's two-word (optional pointer, count) value layout.
      let nilCells = unsafeBitCast(
        (UnsafeMutablePointer<HandleCell>?.none, 4),
        to: UnsafeMutableBufferPointer<HandleCell>.self)
      let constructed = didConstruct(ProcessExecution(
        header: .init(processObject), job: tree.root, tree: tree,
        slots: slots, cells: nilCells, entropy: &entropy))
      XCTAssertFalse(constructed)
      XCTAssertEqual(entropy.draws, 0)
      XCTAssertEqual(tree.usage(tree.root)?.processes, 0)
      return false
    }
  }

  func testPolicyOversizedHandleBackingConsumesNoEntropy() {
    withProcessBacking(cellCount: 33) { tree, processObject, slots, cells in
      var entropy = ScriptedEntropy(words: [0xffff_ffff_ffff_ff77])
      let constructed = didConstruct(ProcessExecution(
        header: .init(processObject), job: tree.root, tree: tree,
        slots: slots, cells: cells, entropy: &entropy))
      XCTAssertFalse(constructed)
      XCTAssertEqual(entropy.draws, 0)
      XCTAssertEqual(tree.usage(tree.root)?.processes, 0)
      return false
    }
  }

  func testTableHelperPreflightsStorageAndFailsClosedWithoutEntropy() {
    let unmade = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    defer { unmade.deallocate() }
    let empty = UnsafeMutableBufferPointer<HandleCell>(start: nil, count: 0)
    var entropy = ScriptedEntropy(words: [0x1234])
    XCTAssertFalse(didConstruct(HandleNamespaceRandomness.makeTable(storage: empty, entropy: &entropy)))
    XCTAssertEqual(entropy.draws, 0)
    entropy.words = [nil]
    XCTAssertFalse(didConstruct(HandleNamespaceRandomness.makeTable(storage: unmade, entropy: &entropy)))
    XCTAssertEqual(entropy.draws, 1)

    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
    entropy.words = [0x1200_0000_0000_00a5]
    guard var table = HandleNamespaceRandomness.makeTable(storage: cells, entropy: &entropy)
    else {
      cells.deallocate()
      return XCTFail("the entropy-made table was refused")
    }
    defer {
      cells.deinitialize()
      cells.deallocate()
    }
    XCTAssertEqual(entropy.draws, 2)

    let object = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    object.initialize(
      to: ObjectHeader(
        source: KoidSource(), ownerJob: 1, kind: TarwinKind.event,
        maximumRights: TarwinRights.defaultCreated)!)
    defer {
      table.drain { _ in }
      XCTAssertEqual(object.pointee.release(), .destroy)
      object.deinitialize(count: 1)
      object.deallocate()
    }
    guard case .installed(let name) = table.install(
      UnsafePointer(object), rights: TarwinRights.defaultCreated)
    else { return XCTFail("the entropy-made table did not install") }
    XCTAssertEqual(UInt8(truncatingIfNeeded: name >> 56), 0xa5)
  }
}
