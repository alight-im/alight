import TarwinObject
import XCTest

extension ProcessExecution {
  fileprivate mutating func beginCleanup() -> Bool {
    beginCleanup(
      invalidate: { _ in XCTFail("unexpected handle") },
      retire: { _ in XCTFail("unexpected retire") })
  }
}

private func fixture(
  entitlements: UInt64 = 0,
  _ body: (
    inout ProcessExecution, borrowing JobTree, UnsafeMutablePointer<ThreadExecution>,
    UnsafeMutablePointer<ThreadExecution>
  ) -> Void
) {
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 1)
  let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 2)
  let slots = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 2)
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  let headers = UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: 4)
  let records = UnsafeMutableBufferPointer<ThreadExecution>.allocate(capacity: 2)
  jobs.initialize(repeating: JobNode())
  members.initialize(repeating: JobMember())
  slots.initialize(repeating: ThreadSlot())
  defer {
    cells.deinitialize()
    cells.deallocate()
    records.deinitialize()
    records.deallocate()
    headers.deinitialize()
    headers.deallocate()
    slots.deinitialize()
    slots.deallocate()
    members.deinitialize()
    members.deallocate()
    jobs.deinitialize()
    jobs.deallocate()
  }
  let ids = KoidSource()
  let root = headers.baseAddress!
  let parent = root + 1
  root.initialize(
    to: ObjectHeader(source: ids, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)!)
  let ceiling = JobLimits(
    processes: 2, threadsPerProcess: 2, handlesPerProcess: 32, footprint: 8192, cpuShare: 10,
    maxQos: 5, jetsamBand: 3, ioRank: 2, entitlements: .max, denials: 0, killOnClose: false)
  let tree = JobTree(jobs: jobs, members: members, root: root.pointee, limits: ceiling)!
  parent.initialize(
    to: ObjectHeader(
      source: ids, ownerJob: root.pointee.koid, kind: TarwinKind.process,
      maximumRights: TarwinObjectRights.processObjectCeiling)!)
  var p = ProcessExecution(
    header: .init(parent), job: tree.root, tree: tree, slots: slots, cells: cells, salt: 33,
    executableEntitlements: entitlements)!
  for i in 0..<2 {
    let h = parent + 1 + i
    h.initialize(
      to: ObjectHeader(
        source: ids, ownerJob: root.pointee.koid, kind: TarwinKind.thread, maximumRights: 0x700)!)
    (records.baseAddress! + i).initialize(
      to: ThreadExecution(header: .init(h), process: p.member, job: tree.root)!)
    XCTAssertTrue(
      (records.baseAddress! + i).pointee.armLaunch(
        ThreadLaunch(
          entry: 0x10000, argument: 0, stackBase: 0x400000,
          stackSize: 128 * 1024, threadControlBlock: 0x500000)!))
  }
  body(&p, tree, records.baseAddress!, records.baseAddress! + 1)
}
final class ProcessTests: XCTestCase {
  func testPreallocatedThreadAndHandleBackingIsProcessFootprint() {
    fixture { process, tree, _, _ in
      let backing =
        UInt64(2 * MemoryLayout<ThreadSlot>.stride)
        + UInt64(4 * MemoryLayout<HandleCell>.stride)
      XCTAssertEqual(process.member.fixedFootprint, backing)
      XCTAssertEqual(tree.usage(process.job)?.footprint, backing)
    }
  }

  /// A real thread execution object cannot be paired with a header whose
  /// ceiling contains rights outside the thread vocabulary. A narrower
  /// ceiling remains valid for kernel-internal objects, while the exact
  /// caller-created grant is `threadCreated`.
  func testThreadExecutionAdmitsOnlyTheThreadRightsVocabulary() {
    fixture { process, tree, _, _ in
      let ids = KoidSource()
      let ownerJob = tree.root.id
      let member = process.member
      let job = process.job
      let storage = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
      defer { storage.deallocate() }
      func admits(_ rights: UInt64) -> Bool {
        guard
          let object = ObjectHeader(
            source: ids, ownerJob: ownerJob, kind: TarwinKind.thread, maximumRights: rights)
        else { return false }
        storage.initialize(to: object)
        defer { storage.deinitialize(count: 1) }
        if ThreadExecution(header: UnsafePointer(storage), process: member, job: job) != nil {
          return true
        }
        return false
      }

      XCTAssertTrue(admits(TarwinObjectRights.threadCreated))
      XCTAssertTrue(admits(0))
      XCTAssertFalse(admits(TarwinObjectRights.threadCreated | TarwinRights.transfer))
      XCTAssertFalse(admits(TarwinObjectRights.threadCreated | TarwinRights.read))
      XCTAssertFalse(admits(TarwinObjectRights.threadCreated | TarwinRights.write))
      XCTAssertFalse(admits(TarwinObjectRights.threadCreated | TarwinRights.signal))
      XCTAssertFalse(admits(TarwinObjectRights.threadCreated | (UInt64(1) << 16)))
    }
  }

  func testCurrentHandleIsBorrowedAndNamesOnlyThisProcess() {
    fixture { process, tree, _, _ in
      guard case .installed(let name) = process.currentHandle(tree: tree),
        case .installed(let again) = process.currentHandle(tree: tree)
      else { return XCTFail() }
      XCTAssertEqual(name, again)
      guard
        case .found(let grant) = process.handleReader.pinWithinEpoch(
          name, kind: TarwinKind.process, need: 0)
      else { return XCTFail() }
      XCTAssertEqual(grant.rights, TarwinObjectRights.processCurrent)
      XCTAssertEqual(grant.header, process.header)
      XCTAssertEqual(process.header.pointee.handleReferenceCount, 0)
      grant.drop { _ in XCTFail() }
      let kernelMove = process.withHandles(tree: tree) { table in
        [name].withUnsafeBufferPointer { batch in
          table.moveForKernel(batch) { _ in XCTFail("borrowed handle moved") }
        }
      }
      XCTAssertEqual(kernelMove, .invalidHandle)
      let closed = process.withHandles(tree: tree) { table in
        XCTAssertEqual(table.count, 1)
        return table.close(name) { _ in XCTFail() }
      }
      XCTAssertEqual(closed, true)
      XCTAssertEqual(process.header.pointee.handleReferenceCount, 0)
      guard case .installed(let fresh) = process.currentHandle(tree: tree) else { return XCTFail() }
      XCTAssertNotEqual(name, fresh)
      XCTAssertTrue(
        process.requestExit(TaskExit(.exited, code: 0), tree: tree, stop: { _ in XCTFail() }))
      guard case .invalidHandle = process.currentHandle(tree: tree) else { return XCTFail() }
      XCTAssertTrue(
        process.beginCleanup(invalidate: { XCTAssertEqual($0, fresh) }, retire: { _ in XCTFail() }))
      XCTAssertTrue(process.finishCleanup(tree: tree, notify: { _ in }))
    }
  }
  /// A launch's startup handles move together or not at all: a repeated
  /// name, a dead name or one without Transfer leaves every handle in place.
  func testLaunchMoveIsAllOrNothing() {
    fixture { process, tree, _, _ in
      let headers = UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: 2)
      defer { headers.deallocate() }
      let ids = KoidSource()
      for index in headers.indices {
        headers.initializeElement(
          at: index,
          to: ObjectHeader(
            source: ids, ownerJob: 1, kind: TarwinKind.memory, maximumRights: 0x7ff)!)
      }
      let object = UnsafePointer(headers.baseAddress!)
      process.withHandles(tree: tree) { table in
        guard case .installed(let first) = table.install(object, rights: 0x302),
          case .installed(let second) = table.install(object + 1, rights: 0x102),
          case .installed(let fixed) = table.install(object, rights: 0x100)
        else { return XCTFail() }
        let before = table.count
        for (batch, expected): ([UInt64], HandleCheck) in [
          ([first, second, first], .invalidHandle), ([first, 0], .invalidHandle),
          ([first, second ^ 1 << 40], .invalidHandle), ([first, fixed], .accessDenied),
        ] {
          let check = batch.withUnsafeBufferPointer {
            table.moveForLaunch($0) { _, grant in
              XCTFail("moved")
              grant.drop { _ in }
            }
          }
          XCTAssertEqual(check, expected)
          XCTAssertEqual(table.count, before)
        }
        // A refusal at the last step, when every name is proved, moves
        // nothing either.
        var asked = 0
        let refused = [second, first].withUnsafeBufferPointer {
          table.moveForLaunch(
            $0,
            admit: {
              asked += 1
              return false
            }
          ) { _, grant in
            XCTFail("moved")
            grant.drop { _ in }
          }
        }
        XCTAssertEqual(refused, .accessDenied)
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(table.count, before)
        var rights: [UInt64] = [0, 0]
        var gone: [UInt64] = []
        let check = [second, first].withUnsafeBufferPointer {
          table.moveForLaunch($0, invalidate: { gone.append($0) }) { index, grant in
            let narrowed = grant.narrowed(to: 0x202)
            rights[index] = narrowed.rights
            narrowed.drop { _ in XCTFail() }
          }
        }
        XCTAssertEqual(check, .allowed)
        XCTAssertEqual(rights, [0x2, 0x202])
        XCTAssertEqual(gone, [second, first])
        XCTAssertEqual(table.count, before - 2)
        XCTAssertEqual(object.pointee.handleReferenceCount, 1)
        XCTAssertTrue(table.close(fixed) { _ in XCTFail() })
      }
    }
  }
  /// A kernel move of one handle takes it only while the name still names
  /// the object the kernel resolved, with the rights the move needs.
  func testKernelTakeMovesOnlyTheResolvedHandle() {
    fixture { process, tree, a, b in
      let object = a.pointee.header
      let other = b.pointee.header
      process.withHandles(tree: tree) { table in
        guard case .installed(let name) = table.install(object, rights: 0x300),
          case .installed(let weak) = table.install(object, rights: 0x100)
        else { return XCTFail() }
        XCTAssertEqual(object.pointee.handleReferenceCount, 2)
        // Another object, a name that is not live and a handle without the
        // right are refused, and the table keeps what it had.
        if let taken = table.takeForKernel(name, object: other, need: 0x200) {
          XCTFail("moved")
          taken.drop { _ in }
        }
        if let taken = table.takeForKernel(name ^ 1 << 40, object: object, need: 0x200) {
          XCTFail("moved")
          taken.drop { _ in }
        }
        if let taken = table.takeForKernel(weak, object: object, need: 0x200) {
          XCTFail("moved")
          taken.drop { _ in }
        }
        XCTAssertEqual(table.count, 2)
        guard let grant = table.takeForKernel(name, object: object, need: 0x200) else {
          return XCTFail()
        }
        XCTAssertEqual(grant.rights, 0x300)
        XCTAssertEqual(table.count, 1)
        // The handle travels with the grant: installing it elsewhere keeps
        // the count, and the old name is dead.
        XCTAssertEqual(object.pointee.handleReferenceCount, 2)
        if let taken = table.takeForKernel(name, object: object, need: 0) {
          XCTFail("moved")
          taken.drop { _ in }
        }
        guard case .installed(let moved) = table.installMoved(grant) else { return XCTFail() }
        XCTAssertNotEqual(moved, name)
        XCTAssertEqual(object.pointee.handleReferenceCount, 2)
        _ = table.close(moved) { _ in XCTFail() }
        _ = table.close(weak) { _ in XCTFail() }
        XCTAssertEqual(object.pointee.handleReferenceCount, 0)
      }
    }
  }

  func testCurrentThreadHandleIsPermanentPerThread() {
    fixture { process, tree, a, b in
      XCTAssertEqual(process.join(a, qos: 0, realtimeEntitled: false, tree: tree), .added)
      XCTAssertEqual(process.join(b, qos: 0, realtimeEntitled: false, tree: tree), .added)
      let id = a.pointee.header.pointee.koid
      let other = b.pointee.header.pointee.koid
      guard case .installed(let name) = process.currentThreadHandle(id, tree: tree),
        case .installed(let again) = process.currentThreadHandle(id, tree: tree),
        case .installed(let peer) = process.currentThreadHandle(other, tree: tree)
      else { return XCTFail() }
      XCTAssertEqual(name, again)
      XCTAssertNotEqual(name, peer)
      guard case .found(let grant) = process.handleReader.pinWithinEpoch(
        name, kind: TarwinKind.thread, need: 0)
      else { return XCTFail() }
      XCTAssertEqual(grant.header, a.pointee.header)
      XCTAssertEqual(grant.rights, TarwinObjectRights.threadCurrent)
      grant.drop { _ in XCTFail() }
      XCTAssertEqual(process.withHandles(tree: tree) { $0.count }, 2)
      let closed = process.withHandles(tree: tree) { $0.close(name) { _ in XCTFail() } }
      XCTAssertEqual(closed, false)
      guard case .invalidHandle = process.withHandles(tree: tree, {
        $0.derive(name, rights: TarwinObjectRights.threadCurrent, duplicate: false)
      }) else { return XCTFail() }
      let kernelMove = process.withHandles(tree: tree) { table in
        [name].withUnsafeBufferPointer { batch in
          table.moveForKernel(batch) { _ in XCTFail("permanent handle moved") }
        }
      }
      XCTAssertEqual(kernelMove, .invalidHandle)
      guard case .installed(let same) = process.currentThreadHandle(id, tree: tree)
      else { return XCTFail() }
      XCTAssertEqual(name, same)
      XCTAssertEqual(process.withHandles(tree: tree) { $0.count }, 2)
      XCTAssertTrue(
        process.requestExit(TaskExit(.exited, code: 0), tree: tree, stop: { _ in }))
      guard case .invalidHandle = process.currentThreadHandle(id, tree: tree) else {
        return XCTFail()
      }
    }
  }

  func testSuspendAndAncestorFreezeCannotWakeBlockedOrUnstartedThread() {
    fixture { p, tree, a, b in
      let id = a.pointee.header.pointee.koid
      let other = b.pointee.header.pointee.koid
      XCTAssertEqual(p.join(a, qos: 5, realtimeEntitled: false, tree: tree), .denied)
      XCTAssertEqual(p.join(a, qos: 5, realtimeEntitled: true, tree: tree), .added)
      XCTAssertEqual(p.join(a, qos: 5, realtimeEntitled: true, tree: tree), .invalid)
      XCTAssertEqual(a.pointee.requestedQos, 5)
      var policy = tree.policy(tree.root)!
      policy.threadsPerProcess = 1
      XCTAssertTrue(tree.tighten(tree.root, to: policy))
      XCTAssertEqual(p.join(b, qos: 2, realtimeEntitled: false, tree: tree), .quota)
      XCTAssertEqual(p.phase, .created)
      XCTAssertEqual(p.gate(id, tree: tree), .hold)
      XCTAssertTrue(p.setSuspended(true))
      XCTAssertTrue(p.start(id, tree: tree))
      XCTAssertFalse(p.start(id, tree: tree))
      XCTAssertEqual(p.phase, .suspended)
      XCTAssertEqual(p.gate(id, tree: tree), .hold)
      XCTAssertTrue(tree.setFrozen(true, job: tree.root))
      XCTAssertTrue(p.setSuspended(false))
      XCTAssertEqual(p.gate(id, tree: tree), .hold)
      XCTAssertTrue(p.setBlocked(true, id: id))
      XCTAssertTrue(tree.setFrozen(false, job: tree.root))
      XCTAssertEqual(p.gate(id, tree: tree), .hold)
      XCTAssertTrue(p.setBlocked(false, id: id))
      XCTAssertEqual(p.gate(id, tree: tree), .dispatch)
      XCTAssertEqual(p.gate(other, tree: tree), .stop)
      XCTAssertTrue(
        p.stopped(id, code: -7, tree: tree, notify: { _ in }, retire: { _ in XCTFail() }))
      XCTAssertEqual(p.exit, TaskExit(.exited, code: -7))
      XCTAssertTrue(p.beginCleanup())
      XCTAssertTrue(p.finishCleanup(tree: tree, notify: { _ in }))
    }
  }
  /// Tarwin §11.3: a kill is taken once, only by a started thread; the
  /// killed thread is stopped at the gate while the other runs on, and it
  /// takes no scheduling change afterwards.
  func testAKilledThreadStopsAtTheGateAndTheOtherRunsOn() {
    fixture { p, tree, a, b in
      let id = a.pointee.header.pointee.koid
      let other = b.pointee.header.pointee.koid
      XCTAssertEqual(p.join(a, qos: 2, realtimeEntitled: false, tree: tree), .added)
      XCTAssertEqual(p.join(b, qos: 1, realtimeEntitled: false, tree: tree), .added)
      XCTAssertEqual(p.threadQos(other), 1)
      XCTAssertFalse(p.requestStop(id))
      XCTAssertTrue(p.acceptsPolicy(id))
      XCTAssertTrue(p.setRequestedQos(4, id: id))
      XCTAssertEqual(p.threadQos(id), 4)
      XCTAssertTrue(p.start(id, tree: tree))
      XCTAssertTrue(p.start(other, tree: tree))
      XCTAssertTrue(p.requestStop(id))
      XCTAssertFalse(p.requestStop(id))
      XCTAssertEqual(p.gate(id, tree: tree), .stop)
      XCTAssertEqual(p.gate(other, tree: tree), .dispatch)
      XCTAssertFalse(p.acceptsPolicy(id))
      XCTAssertFalse(p.setRequestedQos(1, id: id))
      XCTAssertEqual(p.threadQos(id), 4)
      XCTAssertTrue(p.stopped(id, code: 0, tree: tree, notify: { _ in }, retire: { _ in XCTFail() }))
      XCTAssertFalse(p.requestStop(id))
      XCTAssertNil(p.threadQos(id))
      XCTAssertNil(p.exit)
      XCTAssertEqual(p.gate(other, tree: tree), .dispatch)
      XCTAssertTrue(p.requestExit(TaskExit(.killed, code: 0), tree: tree, stop: { _ in }))
      XCTAssertFalse(p.requestStop(other))
      XCTAssertFalse(p.acceptsPolicy(other))
      XCTAssertTrue(
        p.stopped(other, code: 0, tree: tree, notify: { _ in }, retire: { _ in XCTFail() }))
      XCTAssertTrue(p.beginCleanup())
      XCTAssertTrue(p.finishCleanup(tree: tree, notify: { _ in }))
    }
  }
  func testExitStopsEveryThreadAndSignalsOnlyAfterResourceTeardown() {
    fixture { p, tree, a, b in
      let h = a.pointee.header
      let id = h.pointee.koid
      let other = b.pointee.header.pointee.koid
      XCTAssertEqual(p.join(a, qos: 3, realtimeEntitled: false, tree: tree), .added)
      XCTAssertEqual(p.join(b, qos: 2, realtimeEntitled: false, tree: tree), .added)
      XCTAssertTrue(p.start(id, tree: tree))
      XCTAssertTrue(tree.resizeFootprint(p.member, to: 4096))
      XCTAssertEqual(h.pointee.release(), .stillLive)
      var kicks: [UInt64] = []
      var observed: [UInt64] = []
      var retired: [UInt64] = []
      let notice: (UnsafePointer<ObjectHeader>) -> Void = { h in
        XCTAssertEqual(h.pointee.signals & 16, 16)
        observed.append(h.pointee.koid)
      }
      let retire: (UnsafePointer<ObjectHeader>) -> Void = { h in retired.append(h.pointee.koid) }
      XCTAssertTrue(
        p.requestExit(TaskExit(.killed, code: 9), tree: tree, stop: { kicks.append($0) }))
      XCTAssertEqual(kicks, [id, other])
      XCTAssertEqual(p.gate(id, tree: tree), .stop)
      XCTAssertFalse(
        p.requestExit(TaskExit(.crashed, code: -1), tree: tree, stop: { _ in XCTFail() }))
      XCTAssertFalse(p.beginCleanup())
      XCTAssertFalse(p.setSuspended(false))
      XCTAssertTrue(p.stopped(id, code: 10, tree: tree, notify: notice, retire: retire))
      XCTAssertEqual(retired, [id])
      XCTAssertEqual(a.pointee.exitCode, 10)
      XCTAssertFalse(p.stopped(id, code: 3, tree: tree, notify: notice, retire: retire))
      XCTAssertFalse(p.beginCleanup())
      XCTAssertTrue(p.stopped(other, code: 11, tree: tree, notify: notice, retire: retire))
      XCTAssertEqual(p.exit, TaskExit(.killed, code: 9))
      XCTAssertTrue(p.beginCleanup())
      XCTAssertFalse(p.beginCleanup())
      XCTAssertEqual(tree.usage(tree.root)?.footprint, 4096)
      XCTAssertEqual(p.header.pointee.signals & 16, 0)
      XCTAssertEqual(observed, [id, other])
      XCTAssertTrue(p.finishCleanup(tree: tree, notify: notice))
      XCTAssertEqual(observed, [id, other, p.member.id])
      XCTAssertEqual(tree.usage(tree.root)?.processes, 0)
      XCTAssertEqual(tree.usage(tree.root)?.footprint, 0)
      XCTAssertEqual(p.phase, .terminated)
      XCTAssertFalse(p.finishCleanup(tree: tree, notify: notice))
      XCTAssertFalse(p.beginCleanup())
    }
  }
  func testJobKillWinsBeforeLastExitAndBeforeFirstStart() {
    fixture { p, tree, a, _ in
      XCTAssertEqual(p.join(a, qos: 0, realtimeEntitled: false, tree: tree), .added)
      XCTAssertTrue(tree.kill(tree.root))
      let id = a.pointee.header.pointee.koid
      XCTAssertFalse(p.start(id, tree: tree))
      XCTAssertEqual(p.gate(id, tree: tree), .stop)
      XCTAssertTrue(
        p.stopped(id, code: 14, tree: tree, notify: { _ in }, retire: { _ in XCTFail() }))
      XCTAssertEqual(p.exit, TaskExit(.jobKilled, code: 0))
      XCTAssertTrue(p.beginCleanup())
      var terminalJobs: [UInt64] = []
      XCTAssertTrue(
        p.finishCleanup(
          tree: tree, notify: { _ in }, jobTerminated: { terminalJobs.append($0) }))
      XCTAssertEqual(terminalJobs, [tree.root.id])
      XCTAssertTrue(tree.kill(tree.root, terminationReady: { terminalJobs.append($0) }))
      XCTAssertEqual(terminalJobs, [tree.root.id], "the root job's Dead transition happens once")
    }
  }
  func testTerminalJobDoesNotRewriteAnExplicitDeathClaim() {
    fixture { p, tree, a, _ in
      XCTAssertEqual(p.join(a, qos: 0, realtimeEntitled: false, tree: tree), .added)
      XCTAssertTrue(tree.kill(tree.root))
      XCTAssertTrue(
        p.requestExit(TaskExit(.crashed, code: -11), tree: tree, stop: { _ in }))
      XCTAssertEqual(p.exit, TaskExit(.crashed, code: -11))
      XCTAssertFalse(
        p.requestExit(TaskExit(.jobKilled, code: 0), tree: tree, stop: { _ in XCTFail() }))
    }
  }

  func testJobKillClaimIsExactWhenItWinsTheTerminationRace() {
    fixture { p, tree, a, _ in
      XCTAssertEqual(p.join(a, qos: 0, realtimeEntitled: false, tree: tree), .added)
      XCTAssertTrue(tree.kill(tree.root))
      XCTAssertTrue(
        p.requestExit(TaskExit(.jobKilled, code: 0), tree: tree, stop: { _ in }))
      XCTAssertEqual(p.exit, TaskExit(.jobKilled, code: 0))
      XCTAssertFalse(
        p.requestExit(TaskExit(.exited, code: 0), tree: tree, stop: { _ in XCTFail() }))
    }
  }

  func testTightenedHandleBudgetAndExitDrainInvalidateOutstandingNames() {
    fixture { p, tree, a, _ in
      let header = a.pointee.header
      guard
        case .installed(let first)? = p.withHandles(tree: tree, { $0.install(header, rights: 0) }),
        case .installed(let second)? = p.withHandles(tree: tree, { $0.install(header, rights: 0) })
      else { return XCTFail() }
      var policy = tree.policy(tree.root)!
      policy.handlesPerProcess = 1
      XCTAssertTrue(tree.tighten(tree.root, to: policy))
      guard case .limit? = p.withHandles(tree: tree, { $0.install(header, rights: 0) }),
        case .installed(let replacement)? = p.withHandles(
          tree: tree, { $0.derive(first, rights: 0, duplicate: false) })
      else { return XCTFail("narrowing must not consume headroom") }
      XCTAssertEqual(header.pointee.release(), .stillLive)
      XCTAssertTrue(
        p.requestExit(TaskExit(.outOfMemory, code: 0), tree: tree, stop: { _ in XCTFail() }))
      XCTAssertNil(p.withHandles(tree: tree, { $0.count }))
      var names: [UInt64] = []
      var final: [UInt64] = []
      var lastHandles: [(UInt64, UInt32)] = []
      XCTAssertTrue(
        p.beginCleanup(
          invalidate: { names.append($0) },
          retire: { final.append($0.pointee.koid) },
          lastHandle: { koid, kind in lastHandles.append((koid, kind)) }))
      XCTAssertEqual(Set(names), Set([replacement, second]))
      XCTAssertEqual(final, [header.pointee.koid])
      XCTAssertEqual(lastHandles.count, 1)
      XCTAssertEqual(lastHandles.first?.0, header.pointee.koid)
      XCTAssertEqual(lastHandles.first?.1, TarwinKind.thread)
      if case .invalidHandle = p.handleReader.pinWithinEpoch(second, kind: 0, need: 0) {
      } else {
        XCTFail("exited table is empty")
      }
      XCTAssertEqual(p.header.pointee.signals & 16, 0)
      XCTAssertTrue(p.finishCleanup(tree: tree, notify: { _ in }))
    }
  }

  func testExitDrainAppliesKillOnCloseThroughJobTree() {
    let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 1)
    let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 1)
    let slots = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 1)
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
    let objects = UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: 2)
    jobs.initialize(repeating: JobNode())
    members.initialize(repeating: JobMember())
    slots.initialize(repeating: ThreadSlot())
    defer {
      cells.deinitialize()
      cells.deallocate()
      slots.deinitialize()
      slots.deallocate()
      members.deinitialize()
      members.deallocate()
      jobs.deinitialize()
      jobs.deallocate()
      objects.deinitialize()
      objects.deallocate()
    }
    let ids = KoidSource()
    let root = objects.baseAddress!
    let processObject = root + 1
    root.initialize(
      to: ObjectHeader(source: ids, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)!)
    processObject.initialize(
      to: ObjectHeader(
        source: ids, ownerJob: root.pointee.koid, kind: TarwinKind.process, maximumRights: 0)!)
    defer {
      XCTAssertTrue(processObject.pointee.release() == .destroy)
      XCTAssertTrue(root.pointee.release() == .destroy)
    }
    let limits = JobLimits(
      processes: 1, threadsPerProcess: 1, handlesPerProcess: 2, footprint: 4096,
      cpuShare: 10, maxQos: 5, jetsamBand: 3, ioRank: 2, entitlements: .max,
      denials: 0, killOnClose: true)
    let tree = JobTree(jobs: jobs, members: members, root: root.pointee, limits: limits)!
    var process = ProcessExecution(
      header: .init(processObject), job: tree.root, tree: tree, slots: slots, cells: cells,
      salt: 44)!
    let installed = process.withHandles(tree: tree) {
      $0.install(UnsafePointer(root), rights: 0)
    }
    guard let mutation = installed, case .installed(let jobHandle) = mutation else {
      return XCTFail("root job handle did not install")
    }
    XCTAssertEqual(root.pointee.handleReferenceCount, 1)
    XCTAssertTrue(
      process.requestExit(TaskExit(.exited, code: 0), tree: tree, stop: { _ in XCTFail() }))
    XCTAssertEqual(tree.returnGate(process.member), .run)
    var invalidated: [UInt64] = []
    var kicked: [ProcessKey] = []
    XCTAssertTrue(
      process.beginCleanup(
        tree: tree,
        invalidate: { invalidated.append($0) },
        retire: { _ in XCTFail("the creator reference keeps both objects alive") },
        kick: { kicked.append($0) }))
    XCTAssertEqual(invalidated, [jobHandle])
    XCTAssertEqual(kicked, [process.member])
    XCTAssertEqual(root.pointee.handleReferenceCount, 0)
    XCTAssertEqual(
      tree.returnGate(process.member), .terminate,
      "draining the final job handle must apply kill-on-close even without Handle.close")
    XCTAssertTrue(process.finishCleanup(tree: tree, notify: { _ in }))
  }

  func testProcessEntitlementsAreExecutableIntersectedWithJobCeiling() {
    let wanted = TarwinEntitlement.networkClient | TarwinEntitlement.schedulingRealtime
    fixture(entitlements: wanted) { process, tree, _, _ in
      XCTAssertEqual(process.effectiveEntitlements(tree: tree), wanted)
      XCTAssertTrue(process.permitsEntitlement(TarwinEntitlement.networkClient, tree: tree))
      var narrower = tree.policy(tree.root)!
      narrower.entitlements = TarwinEntitlement.networkClient
      XCTAssertTrue(tree.tighten(tree.root, to: narrower))
      XCTAssertEqual(process.effectiveEntitlements(tree: tree), TarwinEntitlement.networkClient)
      XCTAssertFalse(process.permitsEntitlement(TarwinEntitlement.schedulingRealtime, tree: tree))
      XCTAssertFalse(process.permitsEntitlement(0, tree: tree))
    }
  }

  func testJobDenialsRemoveNetworkAndJitFromEffectiveEntitlementCeiling() {
    let network = TarwinEntitlement.networkMask
    let initial = network | TarwinEntitlement.tirDynamic | TarwinEntitlement.schedulingRealtime
    fixture(entitlements: initial) { process, tree, _, _ in
      XCTAssertEqual(process.effectiveEntitlements(tree: tree), initial)

      var deniedNetwork = tree.policy(tree.root)!
      deniedNetwork.denials = 2
      XCTAssertTrue(tree.tighten(tree.root, to: deniedNetwork))
      XCTAssertEqual(
        process.effectiveEntitlements(tree: tree),
        TarwinEntitlement.tirDynamic | TarwinEntitlement.schedulingRealtime)
      XCTAssertFalse(process.permitsEntitlement(TarwinEntitlement.networkClient, tree: tree))
      XCTAssertFalse(process.permitsEntitlement(TarwinEntitlement.networkRaw, tree: tree))
      XCTAssertTrue(process.permitsEntitlement(TarwinEntitlement.tirDynamic, tree: tree))

      var deniedJit = tree.policy(tree.root)!
      deniedJit.denials = 6
      XCTAssertTrue(tree.tighten(tree.root, to: deniedJit))
      XCTAssertEqual(process.effectiveEntitlements(tree: tree), TarwinEntitlement.schedulingRealtime)
      XCTAssertFalse(process.permitsEntitlement(TarwinEntitlement.tirDynamic, tree: tree))
      XCTAssertTrue(process.permitsEntitlement(TarwinEntitlement.schedulingRealtime, tree: tree))
    }
  }

  /// Tarwin §11.5 commits process termination evidence before job
  /// accounting: a process observer must see TERMINATED while the process's
  /// population and footprint are still part of the job, and a job-death
  /// observer woken by the final detach must already find the process signal
  /// published. Publishing in the opposite order lets a job waiter observe a
  /// dead job whose process never observably terminated first.
  func testFinishCleanupPublishesProcessBeforeJobAccounting() {
    fixture { process, tree, _, _ in
      XCTAssertTrue(tree.kill(tree.root), "observerless kill leaves the Dead edge publishable")
      XCTAssertTrue(
        process.requestExit(TaskExit(.killed, code: 9), tree: tree, stop: { _ in XCTFail() }))
      XCTAssertTrue(process.beginCleanup())

      var events: [String] = []
      let processHeader = process.header
      XCTAssertTrue(
        process.finishCleanup(
          tree: tree,
          notify: { header in
            XCTAssertEqual(header.pointee.signals & TarwinSignal.terminated, TarwinSignal.terminated)
            events.append("process")
          },
          jobTerminated: { job in
            XCTAssertEqual(job, tree.root.id)
            XCTAssertEqual(
              processHeader.pointee.signals & TarwinSignal.terminated, TarwinSignal.terminated,
              "the process signal must already be visible when the job dies")
            events.append("job")
          }))
      XCTAssertEqual(events, ["process", "job"])
      XCTAssertEqual(tree.usage(tree.root)?.processes, 0)
    }
  }

  /// §11.5's cleanup effects commit in order and are fail-stop: handles
  /// first, memory exactly once, then terminal observers, with job accounting
  /// last. A memory refusal leaves every later effect untouched, and a retry
  /// after success cannot issue the release again.
  func testStrictCleanupCommitsMemoryOnceBeforeSignalAndAccounting() {
    fixture { process, tree, _, _ in
      guard case .installed = process.currentHandle(tree: tree) else { return XCTFail() }
      XCTAssertTrue(tree.resizeFootprint(process.member, to: 4096))
      XCTAssertTrue(
        process.requestExit(TaskExit(.killed, code: 9), tree: tree, stop: { _ in XCTFail() }))

      var events: [String] = []
      XCTAssertTrue(
        process.beginCleanup(
          invalidate: { _ in events.append("handles") },
          retire: { _ in XCTFail("the creator reference keeps every object alive") }))
      XCTAssertEqual(events, ["handles"])
      XCTAssertFalse(
        process.finishCleanupAfterMemory(tree: tree, notify: { _ in XCTFail() }),
        "terminal publication is refused while memory release is uncommitted")
      XCTAssertEqual(tree.usage(tree.root)?.processes, 1)
      XCTAssertEqual(process.header.pointee.signals & TarwinSignal.terminated, 0)

      var releaseCalls = 0
      XCTAssertFalse(
        process.commitCleanupMemory {
          releaseCalls += 1
          events.append("memory-refused")
          return false
        })
      XCTAssertFalse(
        process.finishCleanupAfterMemory(tree: tree, notify: { _ in XCTFail() }),
        "a refused memory release does not let later effects run")
      XCTAssertTrue(
        process.commitCleanupMemory {
          releaseCalls += 1
          events.append("memory")
          XCTAssertEqual(tree.usage(tree.root)?.processes, 1)
          XCTAssertEqual(tree.usage(tree.root)?.footprint, 4096)
          return true
        })
      XCTAssertFalse(
        process.commitCleanupMemory {
          releaseCalls += 1
          return true
        }, "the committed memory effect is exactly once")
      XCTAssertEqual(releaseCalls, 2)

      XCTAssertTrue(
        process.finishCleanupAfterMemory(
          tree: tree,
          notify: { header in
            XCTAssertEqual(events, ["handles", "memory-refused", "memory"])
            XCTAssertEqual(header.pointee.signals & TarwinSignal.terminated, TarwinSignal.terminated)
            XCTAssertEqual(tree.usage(tree.root)?.processes, 1)
            events.append("process")
          }))
      XCTAssertEqual(events, ["handles", "memory-refused", "memory", "process"])
      XCTAssertEqual(tree.usage(tree.root)?.processes, 0)
      XCTAssertEqual(tree.usage(tree.root)?.footprint, 0)
      XCTAssertEqual(process.phase, .terminated)
      XCTAssertFalse(process.finishCleanupAfterMemory(tree: tree, notify: { _ in XCTFail() }))
    }
  }

  /// The split memory edge is for a composition that drops its own lifecycle
  /// lock while the memory owner runs. Its in-progress state is still object
  /// cleanup state: neither a nested cleanup retry nor terminal publication
  /// can pass before the sole owner commits the finished edge.
  func testSplitCleanupMemoryClaimExcludesRetriesAcrossOwnerEdge() {
    fixture { process, tree, _, _ in
      guard case .installed = process.currentHandle(tree: tree) else { return XCTFail() }
      XCTAssertTrue(
        process.requestExit(TaskExit(.killed, code: 9), tree: tree, stop: { _ in XCTFail() }))
      XCTAssertTrue(
        process.beginCleanup(
          invalidate: { _ in }, retire: { _ in XCTFail("the creator reference keeps it alive") }))

      XCTAssertTrue(process.beginCleanupMemory())
      XCTAssertFalse(
        process.beginCleanupMemory(), "a retry while the owner runs cannot release memory again")
      XCTAssertFalse(
        process.finishCleanupAfterMemory(tree: tree, notify: { _ in XCTFail() }),
        "terminal publication still waits for the split edge to commit")
      XCTAssertEqual(process.header.pointee.signals & TarwinSignal.terminated, 0)

      XCTAssertTrue(process.commitCleanupMemory())
      XCTAssertFalse(process.beginCleanupMemory(), "a committed memory edge is exactly once")
      XCTAssertFalse(process.commitCleanupMemory(), "the split commit itself is exactly once")
      XCTAssertTrue(process.finishCleanupAfterMemory(tree: tree, notify: { _ in }))
      XCTAssertEqual(process.phase, .terminated)
    }
  }

  func testObjectInfoProductionUsesLiveExecutionState() {
    fixture { process, tree, a, _ in
      let id = a.pointee.header.pointee.koid
      XCTAssertEqual(process.join(a, qos: 3, realtimeEntitled: false, tree: tree), .added)
      XCTAssertTrue(process.start(id, tree: tree))
      guard case .installed = process.currentThreadHandle(id, tree: tree) else { return XCTFail() }
      var bytes = [UInt8](repeating: 0xaa, count: 96)
      XCTAssertTrue(bytes.withUnsafeMutableBytes {
        process.writeInfo(
          version: 1, into: $0, appId: 77, isMain: true, startTime: 10, cpuTime: 20,
          residentBytes: 30, mappedBytes: 40)
      })
      func u32(_ offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
          | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
      }
      func u64(_ offset: Int) -> UInt64 {
        var value: UInt64 = 0
        for i in 0..<8 { value |= UInt64(bytes[offset + i]) << UInt64(i * 8) }
        return value
      }
      XCTAssertEqual(u64(0), process.header.pointee.koid)
      XCTAssertEqual(u64(8), tree.root.id)
      XCTAssertEqual(u64(16), 77)
      XCTAssertEqual(u32(24), 1)
      XCTAssertEqual(bytes[28], 1)
      XCTAssertEqual(u64(40), 10)
      XCTAssertEqual(u64(48), 20)
      XCTAssertEqual(u32(56), 1)
      XCTAssertEqual(u32(60), 1)
      XCTAssertEqual(u64(64), 30)
      XCTAssertEqual(u64(72), 40)

      XCTAssertTrue(process.setBlocked(true, id: id))
      var threadBytes = [UInt8](repeating: 0xaa, count: 48)
      XCTAssertTrue(threadBytes.withUnsafeMutableBytes {
        a.pointee.writeInfo(version: 1, into: $0, cpuTime: 9)
      })
      XCTAssertEqual(threadBytes[16], 2)
      XCTAssertEqual(threadBytes[20], 3)
      XCTAssertFalse(threadBytes.withUnsafeMutableBytes {
        a.pointee.writeInfo(version: 2, into: $0, cpuTime: 9)
      })
    }
  }


}
