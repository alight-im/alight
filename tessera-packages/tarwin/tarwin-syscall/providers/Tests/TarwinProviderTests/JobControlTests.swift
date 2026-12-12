import XCTest
import TarwinABI
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall

private let ceiling = JobLimits(
  processes: 4, threadsPerProcess: 8, handlesPerProcess: 32,
  footprint: 1 << 30, cpuShare: 80, maxQos: 4, jetsamBand: 4, ioRank: 3,
  entitlements: 0b1111, denials: 0, killOnClose: false)

/// Real tree, table and object headers; the registry lookup goes through
/// JobTree.key(ofKoid:) exactly as the kernel's would.
private final class JobFixture: JobControlContext {
  static let policyAddress: UInt64 = 0x4000
  let source = KoidSource()
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 6)
  let members: UnsafeMutableBufferPointer<JobMember>
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 3)
  let slab = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 6)
  let minted = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 6)
  let extra = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 2)
  var tree: JobTree
  var table: HandleTable
  var rootName: UInt64 = 0
  var mintUsed = 0, unminted = 0
  var lastUnmintedKoid: UInt64 = 0
  var stops: [ProcessKey] = []
  var realtimeLocks = 0, realtimeUnlocks = 0
  var memory = [UInt64](repeating: 0, count: 8)
  var fault = false
  let userRange: Range<UInt64> = 0x4000..<0x4040

  init?(denials: UInt32 = 0, limits: JobLimits = ceiling, memberCapacity: Int = 4) {
    let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: memberCapacity)
    self.members = members
    jobs.initialize(repeating: JobNode())
    members.initialize(repeating: JobMember())
    slab.initialize(repeating: 0)
    extra.initialize(
      to: ObjectHeader(source: source, ownerJob: 0, kind: TarwinKind.job, maximumRights: TarwinObjectRights.jobCreated)!)
    var rootLimits = limits
    rootLimits.denials = denials
    guard let tree = JobTree(
      jobs: jobs, members: members, root: extra.pointee, limits: rootLimits)
    else { return nil }
    self.tree = tree
    guard let table = HandleTable(storage: cells, salt: 5) else { return nil }
    self.table = table
    guard case .installed(let name) = self.table.install(
      UnsafePointer(extra), rights: TarwinObjectRights.jobCreated)
    else { return nil }
    rootName = name
    (extra + 1).initialize(
      to: ObjectHeader(source: source, ownerJob: 0, kind: TarwinKind.event, maximumRights: TarwinRights.defaultCreated)!)
  }
  deinit {
    table.drain { _ in }
    for i in 0..<mintUsed { (minted + i).deinitialize(count: 1) }
    extra.deinitialize(count: 2)
    minted.deallocate()
    extra.deallocate()
    jobs.deinitialize()
    jobs.deallocate()
    members.deinitialize()
    members.deallocate()
    slab.deinitialize()
    slab.deallocate()
    cells.deinitialize()
    cells.deallocate()
  }

  func installExtraHandle() -> UInt64 {
    guard case .installed(let name) = table.install(
      UnsafePointer(extra + 1), rights: TarwinRights.defaultCreated)
    else { fatalError() }
    return name
  }

  func mintJob(ownerJob: UInt64) -> UnsafePointer<ObjectHeader>? {
    guard mintUsed < 6 else { return nil }
    (minted + mintUsed).initialize(
      to: ObjectHeader(
        source: source, ownerJob: ownerJob, kind: TarwinKind.job,
        maximumRights: TarwinObjectRights.jobCreated)!)
    mintUsed += 1
    return UnsafePointer(minted + mintUsed - 1)
  }
  func unmint(_ header: UnsafePointer<ObjectHeader>) {
    unminted += 1
    lastUnmintedKoid = header.pointee.koid
    mintUsed -= 1
    UnsafeMutablePointer(mutating: header)!.deinitialize(count: 1)
  }
  func readWords(from address: UInt64, into buffer: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard !fault, address == Self.policyAddress, buffer.count == 8 else { return false }
    for i in 0..<8 { buffer[i] = memory[i] }
    return true
  }
  func withJob<R>(
    named: UInt64, need: UInt64,
    _ body: (JobKey, inout JobTree, inout HandleTable, (ProcessKey) -> Void) -> R
  ) -> ObjectLookup<R> {
    withJobAndRealtimeSerialization(named: named, need: need) { key, tree, table, kick, _ in
      withoutActuallyEscaping(kick) { forwardingKick in
        body(key, &tree, &table, forwardingKick)
      }
    }
  }

  /// Instrumented brackets prove that registration and policy writes are
  /// serialized; the underlying lookup path is the original fixture method.
  func withJobAndRealtimeSerialization<R>(
    named: UInt64, need: UInt64,
    _ body: (
      JobKey, inout JobTree, inout HandleTable, (ProcessKey) -> Void,
      (lock: () -> Void, unlock: () -> Void)
    ) -> R
  ) -> ObjectLookup<R> {
    switch table.reader.pinWithinEpoch(named, kind: TarwinKind.job, need: need) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .found(let grant):
      guard let key = tree.key(ofKoid: grant.header.pointee.koid) else {
        grant.drop { _ in }
        return .invalidHandle
      }
      let value = body(
        key, &tree, &table, { self.stops.append($0) },
        (
          lock: { self.realtimeLocks += 1 },
          unlock: { self.realtimeUnlocks += 1 }))
      grant.drop { _ in }
      return .value(value)
    }
  }

  /// Write the 64-byte JobPolicy wire image for the next call.
  func policy(
    processes: UInt32 = 2, threads: UInt32 = 4, handles: UInt32 = 16,
    memory: UInt64 = 0, cpu: UInt32 = 0, qos: UInt32 = 2, flags: UInt32 = 0
  ) {
    self.memory[0] = UInt64(processes) | UInt64(threads) << 32
    self.memory[1] = UInt64(handles)
    self.memory[2] = memory
    self.memory[3] = UInt64(cpu) | UInt64(qos) << 32
    self.memory[4] = UInt64(flags)
    for i in 5..<8 { self.memory[i] = 0 }
  }
  func rights(of name: UInt64) -> UInt64? {
    switch table.reader.pinWithinEpoch(name, kind: TarwinKind.job, need: 0) {
    case .found(let grant):
      let rights = grant.rights
      grant.drop { _ in }
      return rights
    default: return nil
    }
  }

  func childKey(of name: UInt64) -> JobKey? {
    switch table.reader.pinWithinEpoch(name, kind: TarwinKind.job, need: 0) {
    case .found(let grant):
      let key = tree.key(ofKoid: grant.header.pointee.koid)
      grant.drop { _ in }
      return key
    default: return nil
    }
  }
  func invoke(_ calls: inout JobControlCalls<JobFixture>, _ number: UInt64, _ words: [UInt64])
    -> CallResult
  {
    words.withUnsafeBufferPointer { calls.invoke(number: number, words: $0) }
  }
}

/// A context written before realtime accounting existed: it implements only
/// the original job-control access. This compile-and-route fixture protects
/// the compatibility default used by lifecycle routing compositions.
private final class LegacyJobFixture: JobControlContext {
  let userRange: Range<UInt64> = 0..<0
  func withJob<R>(
    named: UInt64, need: UInt64,
    _ body: (JobKey, inout JobTree, inout HandleTable, (ProcessKey) -> Void) -> R
  ) -> ObjectLookup<R> { .invalidHandle }
  func mintJob(ownerJob: UInt64) -> UnsafePointer<ObjectHeader>? { nil }
  func unmint(_ header: UnsafePointer<ObjectHeader>) {}
  func readWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }
}

final class JobControlTests: XCTestCase {
  func testLegacyJobControlContextStillRoutesThroughCompatibilityDefault() {
    var calls = JobControlCalls(context: LegacyJobFixture())
    let result = [UInt64(1)].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.jobFreeze, words: $0)
    }
    XCTAssertEqual(result.status, syscallStatus(2, 1))
  }

  func testValidationAndAuthority() {
    let f = JobFixture()!
    var calls = JobControlCalls(context: f)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.jobCreate), 2)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.jobSetPolicy), 2)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.jobKill), 1)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.jobFreeze), 1)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.jobThaw), 1)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.jobKill, []).code, 1)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.jobKill, [f.rootName, 0]).code, 1)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.jobFreeze, []).code, 1)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.jobFreeze, [0]).code, 2)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.jobCreate, [0, JobFixture.policyAddress]).code, 2)
    let event = f.installExtraHandle()
    XCTAssertEqual(f.invoke(&calls, TarwinCall.jobThaw, [event]).code, 3)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.jobCreate, [event, JobFixture.policyAddress]).code, 3)
    // The policy bytes are never copied for a handle without Manage.
    f.fault = true
    XCTAssertEqual(f.invoke(&calls, TarwinCall.jobCreate, [event, JobFixture.policyAddress]).code, 3)
    f.fault = false
    // Pointer validation: misaligned, outside the user range, truncated.
    for bad: UInt64 in [0, JobFixture.policyAddress + 4, 0x8000, JobFixture.policyAddress + 1] {
      XCTAssertEqual(f.invoke(&calls, TarwinCall.jobCreate, [f.rootName, bad]).code, 1)
    }
    f.fault = true
    XCTAssertEqual(f.invoke(&calls, TarwinCall.jobCreate, [f.rootName, JobFixture.policyAddress]).code, 1)
    f.fault = false
    // Wire validation: unknown flag bits and out-of-range QoS.
    f.policy(flags: 8)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.jobCreate, [f.rootName, JobFixture.policyAddress]).code, 1)
    f.policy(qos: 6)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.jobCreate, [f.rootName, JobFixture.policyAddress]).code, 1)
    // Architectural limits are malformed input, not per-job quota exhaustion.
    for (processes, threads, handles): (UInt32, UInt32, UInt32) in [
      (1_048_577, 4, 16), (2, 65_537, 16), (2, 4, 1_048_577),
    ] {
      f.policy(processes: processes, threads: threads, handles: handles)
      XCTAssertEqual(f.invoke(&calls, TarwinCall.jobCreate, [f.rootName, JobFixture.policyAddress]).code, 1)
    }
    // Every reserved field in the 64-byte public wire policy is validated.
    for word in [1, 4, 5, 6, 7] {
      f.policy()
      f.memory[word] |= word == 1 || word == 4 ? UInt64(1) << 32 : 1
      XCTAssertEqual(f.invoke(&calls, TarwinCall.jobCreate, [f.rootName, JobFixture.policyAddress]).code, 1)
    }
  }

  func testCreateInheritsTightensAndPublishes() {
    let f = JobFixture()!
    var calls = JobControlCalls(context: f)
    f.policy(processes: 2, threads: 4, handles: 16, memory: 0, cpu: 0, qos: 2)
    let created = f.invoke(&calls, TarwinCall.jobCreate, [f.rootName, JobFixture.policyAddress])
    XCTAssertEqual(created.status, 0)
    XCTAssertNotEqual(created.first, 0)
    XCTAssertEqual(f.rights(of: created.first), TarwinObjectRights.jobCreated)
    guard let key = f.childKey(of: created.first), let policy = f.tree.policy(key) else {
      return XCTFail()
    }
    // Zero memoryLimit and cpuShare inherit; axes absent from the wire too.
    XCTAssertEqual(policy.footprint, ceiling.footprint)
    XCTAssertEqual(policy.cpuShare, ceiling.cpuShare)
    XCTAssertEqual(policy.entitlements, ceiling.entitlements)
    XCTAssertEqual(policy.jetsamBand, ceiling.jetsamBand)
    XCTAssertEqual(policy.processes, 2)
    XCTAssertEqual(policy.threadsPerProcess, 4)
    // The child handle is a first-class job handle: it can parent a grandchild.
    f.policy(processes: 1, threads: 2, handles: 8, memory: 1 << 20, cpu: 40, qos: 1)
    let grand = f.invoke(&calls, TarwinCall.jobCreate, [created.first, JobFixture.policyAddress])
    XCTAssertEqual(grand.status, 0)
    guard let grandKey = f.childKey(of: grand.first), let grandPolicy = f.tree.policy(grandKey)
    else { return XCTFail() }
    XCTAssertEqual(grandPolicy.processes, 1)
    XCTAssertEqual(grandPolicy.footprint, 1 << 20)
  }

  /// The job-control ABI has no realtime field: neither create nor setPolicy
  /// may turn that omission into a reset of an inherited or stored cap.
  func testUnrepresentedRealtimeCapSurvivesCreateAndSetPolicy() {
    var realtime = ceiling
    realtime.realtimeLimitPpb = 400_000_000
    let f = JobFixture(limits: realtime)!
    var calls = JobControlCalls(context: f)
    f.policy()
    let created = f.invoke(&calls, TarwinCall.jobCreate, [f.rootName, JobFixture.policyAddress])
    XCTAssertEqual(created.status, 0)
    XCTAssertEqual(f.realtimeLocks, 1)
    XCTAssertEqual(f.realtimeUnlocks, 1)
    guard let key = f.childKey(of: created.first) else { return XCTFail() }
    XCTAssertEqual(f.tree.policy(key)?.realtimeLimitPpb, 400_000_000)

    f.policy(processes: 1)
    XCTAssertEqual(
      f.invoke(&calls, TarwinCall.jobSetPolicy, [created.first, JobFixture.policyAddress]).status, 0)
    XCTAssertEqual(f.tree.policy(key)?.processes, 1)
    XCTAssertEqual(f.tree.policy(key)?.realtimeLimitPpb, 400_000_000)
    XCTAssertEqual(f.realtimeLocks, 2)
    XCTAssertEqual(f.realtimeUnlocks, 2)
  }

  func testLooseningIsAccessDeniedAndChangesNothing() {
    let f = JobFixture()!
    var calls = JobControlCalls(context: f)
    f.policy(processes: 8)
    XCTAssertEqual(
      f.invoke(&calls, TarwinCall.jobCreate, [f.rootName, JobFixture.policyAddress]).code, 4)
    XCTAssertEqual(f.unminted, 1)
    XCTAssertNil(f.tree.key(ofKoid: f.lastUnmintedKoid))
    f.policy(processes: 2)
    let created = f.invoke(&calls, TarwinCall.jobCreate, [f.rootName, JobFixture.policyAddress])
    XCTAssertEqual(created.status, 0)
    f.policy(processes: 3)
    XCTAssertEqual(
      f.invoke(&calls, TarwinCall.jobSetPolicy, [created.first, JobFixture.policyAddress]).code, 4)
    guard let key = f.childKey(of: created.first) else { return XCTFail() }
    XCTAssertEqual(f.tree.policy(key)?.processes, 2)
    // Tightening applies and survives in the effective policy.
    f.policy(processes: 1, threads: 2, handles: 8, memory: 1 << 20, cpu: 40, qos: 1)
    XCTAssertEqual(
      f.invoke(&calls, TarwinCall.jobSetPolicy, [created.first, JobFixture.policyAddress]).status, 0)
    XCTAssertEqual(f.tree.policy(key)?.processes, 1)
    XCTAssertEqual(f.tree.policy(key)?.footprint, 1 << 20)
  }

  /// §32 and §9.3.3: a job whose policy states no width gets the default; a
  /// policy may state a wider one up to what its parent allows.
  func testUnstatedWidthsGetTheDefaultAndAPolicyMayRaiseThem() {
    var wide = ceiling
    wide.threadsPerProcess = ThreadLayout.maximumPerProcess
    wide.handlesPerProcess = HandleLayout.maximumSlots
    let f = JobFixture(limits: wide)!
    var calls = JobControlCalls(context: f)
    f.policy(threads: 0, handles: 0)
    let plain = f.invoke(&calls, TarwinCall.jobCreate, [f.rootName, JobFixture.policyAddress])
    XCTAssertEqual(plain.status, 0)
    guard let plainKey = f.childKey(of: plain.first), let plainPolicy = f.tree.policy(plainKey)
    else { return XCTFail() }
    XCTAssertEqual(plainPolicy.threadsPerProcess, ThreadLayout.defaultPerProcess)
    XCTAssertEqual(plainPolicy.handlesPerProcess, HandleLayout.defaultSlots)
    XCTAssertLessThan(plainPolicy.threadsPerProcess, wide.threadsPerProcess)
    XCTAssertLessThan(plainPolicy.handlesPerProcess, wide.handlesPerProcess)

    f.policy(threads: wide.threadsPerProcess, handles: wide.handlesPerProcess)
    let raised = f.invoke(&calls, TarwinCall.jobCreate, [f.rootName, JobFixture.policyAddress])
    XCTAssertEqual(raised.status, 0)
    guard let raisedKey = f.childKey(of: raised.first) else { return XCTFail() }
    XCTAssertEqual(f.tree.policy(raisedKey)?.threadsPerProcess, wide.threadsPerProcess)
    XCTAssertEqual(f.tree.policy(raisedKey)?.handlesPerProcess, wide.handlesPerProcess)

    // The default is not a way around the parent: a job beneath the plain
    // one cannot state more than the plain job got.
    f.policy(threads: plainPolicy.threadsPerProcess + 1, handles: 0)
    XCTAssertEqual(
      f.invoke(&calls, TarwinCall.jobCreate, [plain.first, JobFixture.policyAddress]).code, 4)

    // Job.setPolicy with unstated widths keeps what the job has.
    f.policy(processes: 1, threads: 0, handles: 0)
    XCTAssertEqual(
      f.invoke(&calls, TarwinCall.jobSetPolicy, [raised.first, JobFixture.policyAddress]).status, 0)
    XCTAssertEqual(f.tree.policy(raisedKey)?.processes, 1)
    XCTAssertEqual(f.tree.policy(raisedKey)?.threadsPerProcess, wide.threadsPerProcess)
    XCTAssertEqual(f.tree.policy(raisedKey)?.handlesPerProcess, wide.handlesPerProcess)
  }

  func testUnstatedWidthsNeverExceedANarrowerAncestor() {
    let f = JobFixture()!
    var calls = JobControlCalls(context: f)
    f.policy(threads: 0, handles: 0)
    let created = f.invoke(&calls, TarwinCall.jobCreate, [f.rootName, JobFixture.policyAddress])
    XCTAssertEqual(created.status, 0)
    guard let key = f.childKey(of: created.first) else { return XCTFail() }
    XCTAssertEqual(f.tree.policy(key)?.threadsPerProcess, ceiling.threadsPerProcess)
    XCTAssertEqual(f.tree.policy(key)?.handlesPerProcess, ceiling.handlesPerProcess)
  }

  func testDenialsAreUnionedFromTheCeiling() {
    let f = JobFixture(denials: 2)!
    var calls = JobControlCalls(context: f)
    f.policy(flags: 1)
    let created = f.invoke(&calls, TarwinCall.jobCreate, [f.rootName, JobFixture.policyAddress])
    XCTAssertEqual(created.status, 0)
    guard let key = f.childKey(of: created.first) else { return XCTFail() }
    XCTAssertEqual(f.tree.policy(key)?.denials, 3)
  }

  func testTableFullRollsBackRegistrationAndMint() {
    let f = JobFixture()!
    var calls = JobControlCalls(context: f)
    // Capacity 3: root handle plus two fillers leaves no room for the child.
    _ = f.installExtraHandle()
    _ = f.installExtraHandle()
    f.policy()
    let mintedBefore = f.mintUsed
    XCTAssertEqual(
      f.invoke(&calls, TarwinCall.jobCreate, [f.rootName, JobFixture.policyAddress]).code, 33)
    XCTAssertEqual(f.mintUsed, mintedBefore)
    XCTAssertEqual(f.unminted, 1)
    // The rolled-back child is not registered in the tree.
    XCTAssertEqual(f.lastUnmintedKoid != 0, true)
    XCTAssertNil(f.tree.key(ofKoid: f.lastUnmintedKoid))
  }

  func testFreezeAndThawRecheckEveryMemberWithoutKillingThem() {
    let f = JobFixture()!
    var calls = JobControlCalls(context: f)
    f.policy()
    let created = f.invoke(&calls, TarwinCall.jobCreate, [f.rootName, JobFixture.policyAddress])
    XCTAssertEqual(created.status, 0)
    guard let key = f.childKey(of: created.first) else { return XCTFail() }
    let ids = KoidSource()
    let member = ObjectHeader(
      source: ids, ownerJob: key.id, kind: TarwinKind.process, maximumRights: 0)!
    guard let process = f.tree.attach(member, to: key) else { return XCTFail() }
    XCTAssertEqual(f.tree.returnGate(process), .run)

    XCTAssertEqual(f.invoke(&calls, TarwinCall.jobFreeze, [created.first]).status, 0)
    XCTAssertEqual(f.tree.returnGate(process), .frozen)
    XCTAssertEqual(f.stops, [process])
    // Freezing is idempotent at the call surface but never turns into a kill.
    // The repeated call changes no standing, so it must not walk the subtree
    // or kick its members again.
    XCTAssertEqual(f.invoke(&calls, TarwinCall.jobFreeze, [created.first]).status, 0)
    XCTAssertEqual(f.tree.returnGate(process), .frozen)
    XCTAssertEqual(f.stops, [process])

    XCTAssertEqual(f.invoke(&calls, TarwinCall.jobThaw, [created.first]).status, 0)
    XCTAssertEqual(f.tree.returnGate(process), .run)
    XCTAssertEqual(f.stops, [process, process])
    XCTAssertEqual(f.invoke(&calls, TarwinCall.jobThaw, [created.first]).status, 0)
    XCTAssertEqual(f.stops, [process, process])
    _ = consume member
  }

  func testKillStopsMemberProcesses() {
    let f = JobFixture()!
    var calls = JobControlCalls(context: f)
    f.policy()
    let created = f.invoke(&calls, TarwinCall.jobCreate, [f.rootName, JobFixture.policyAddress])
    XCTAssertEqual(created.status, 0)
    guard let key = f.childKey(of: created.first) else { return XCTFail() }
    let ids = KoidSource()
    let member = ObjectHeader(
      source: ids, ownerJob: key.id, kind: TarwinKind.process, maximumRights: 0)!
    guard let process = f.tree.attach(member, to: key) else { return XCTFail() }
    XCTAssertEqual(f.invoke(&calls, TarwinCall.jobKill, [created.first]).status, 0)
    XCTAssertEqual(f.stops, [process])
    XCTAssertEqual(f.tree.returnGate(process), .terminate)
    // A second kill is idempotent at the syscall surface: still success, and
    // because nothing changed it does not walk or kick the subtree again.
    XCTAssertEqual(f.invoke(&calls, TarwinCall.jobKill, [created.first]).status, 0)
    XCTAssertEqual(f.stops, [process])
    _ = consume member
  }

  /// A repeated idempotent control call changes nothing, so its cost must not
  /// grow with the victim job's process population. The first freeze below
  /// does pay that population once; every repeated call must return without
  /// adding a kick. This is the scale regression guard for decision JT-004.
  func testRepeatedFreezeBenchmarkDoesNotWalkMemberPopulation() {
    var wide = ceiling
    wide.processes = 1024
    let f = JobFixture(limits: wide, memberCapacity: 1024)!
    var calls = JobControlCalls(context: f)
    f.policy(processes: 1024)
    let created = f.invoke(&calls, TarwinCall.jobCreate, [f.rootName, JobFixture.policyAddress])
    XCTAssertEqual(created.status, 0)
    guard let key = f.childKey(of: created.first) else { return XCTFail() }
    let ids = KoidSource()
    var attached = 0
    for _ in 0..<512 {
      let member = ObjectHeader(
        source: ids, ownerJob: key.id, kind: TarwinKind.process, maximumRights: 0)!
      if f.tree.attach(member, to: key) != nil { attached += 1 }
      _ = consume member
    }
    XCTAssertEqual(attached, 512)
    XCTAssertEqual(f.invoke(&calls, TarwinCall.jobFreeze, [created.first]).status, 0)
    XCTAssertEqual(f.stops.count, attached)
    var failures = 0
    measure {
      for _ in 0..<1024 {
        if f.invoke(&calls, TarwinCall.jobFreeze, [created.first]).status != 0 { failures += 1 }
      }
    }
    XCTAssertEqual(failures, 0)
    XCTAssertEqual(f.stops.count, attached)
  }
}
