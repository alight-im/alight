import TarwinABI
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

@testable import TarwinTaskLifecycle

private let lifecycleJobCeiling = JobLimits(
  processes: 4, threadsPerProcess: 8, handlesPerProcess: 32,
  footprint: 1 << 30, cpuShare: 80, maxQos: 4, jetsamBand: 4, ioRank: 3,
  entitlements: 0b1111, denials: 0, killOnClose: false)

/// Real tree, table and object headers; the registry lookup goes through
/// JobTree.key(ofKoid:) exactly as the kernel owner's does.
private final class LifecycleJobFixture: JobControlContext {
  static let policyAddress: UInt64 = 0x4000
  let source = KoidSource()
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 8)
  let members: UnsafeMutableBufferPointer<JobMember>
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  let slab = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 8)
  let minted = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 8)
  let extra = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 2)
  var tree: JobTree
  var table: HandleTable
  var rootName: UInt64 = 0
  var mintUsed = 0, unminted = 0
  var lastUnmintedKoid: UInt64 = 0
  var stops: [ProcessKey] = []
  var memory = [UInt64](repeating: 0, count: 8)
  var fault = false
  var reads = 0
  var serializedLookups = 0
  var serializationEvents: [String] = []
  var serializationDepth = 0
  /// Fixed stand-in for the parallel job slot and node-to-slot directory entry
  /// a production task space charges beside the object tree's own registration.
  var additionalOccupiedJobMemory: UInt64 = 96
  let userRange: Range<UInt64> = 0x4000..<0x4040

  init?(denials: UInt32 = 0, limits: JobLimits = lifecycleJobCeiling, memberCapacity: Int = 8) {
    let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: memberCapacity)
    self.members = members
    jobs.initialize(repeating: JobNode())
    members.initialize(repeating: JobMember())
    slab.initialize(repeating: 0)
    extra.initialize(
      to: ObjectHeader(source: source, ownerJob: 0, kind: TarwinKind.job, maximumRights: TarwinRights.defaultCreated)!)
    var rootLimits = limits
    rootLimits.denials = denials
    guard let tree = JobTree(
      jobs: jobs, members: members, root: extra.pointee, limits: rootLimits)
    else { return nil }
    self.tree = tree
    guard let table = HandleTable(storage: cells, salt: 5) else { return nil }
    self.table = table
    guard case .installed(let name) = self.table.install(
      UnsafePointer(extra), rights: TarwinRights.defaultCreated)
    else { return nil }
    rootName = name
    (extra + 1).initialize(
      to: ObjectHeader(source: source, ownerJob: 0, kind: TarwinKind.event, maximumRights: TarwinRights.defaultCreated)!)
  }

  deinit {
    table.drain { _ in }
    for index in 0..<mintUsed { (minted + index).deinitialize(count: 1) }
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

  func mintJob(ownerJob: UInt64) -> UnsafePointer<ObjectHeader>? {
    guard mintUsed < 8 else { return nil }
    (minted + mintUsed).initialize(
      to: ObjectHeader(
        source: source, ownerJob: ownerJob, kind: TarwinKind.job,
        maximumRights: TarwinRights.defaultCreated)!)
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
    reads += 1
    guard !fault, address == Self.policyAddress, buffer.count == 8 else { return false }
    for index in 0..<8 { buffer[index] = memory[index] }
    return true
  }

  private func lookupJob<R>(
    named: UInt64, need: UInt64,
    _ body: (JobKey, inout JobTree, inout HandleTable, (ProcessKey) -> Void) -> R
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
      let value = body(key, &tree, &table) { self.stops.append($0) }
      grant.drop { _ in }
      return .value(value)
    }
  }

  func withJob<R>(
    named: UInt64, need: UInt64,
    _ body: (JobKey, inout JobTree, inout HandleTable, (ProcessKey) -> Void) -> R
  ) -> ObjectLookup<R> {
    lookupJob(named: named, need: need, body)
  }

  func withJobAndRealtimeSerialization<R>(
    named: UInt64, need: UInt64,
    _ body: (
      JobKey, inout JobTree, inout HandleTable, (ProcessKey) -> Void,
      (lock: () -> Void, unlock: () -> Void)
    ) -> R
  ) -> ObjectLookup<R> {
    serializedLookups += 1
    return lookupJob(named: named, need: need) { key, tree, table, kick in
      withoutActuallyEscaping(kick) { forwardingKick in
        body(key, &tree, &table, forwardingKick, (
          lock: {
            self.serializationDepth += 1
            self.serializationEvents.append("lock")
          },
          unlock: {
            self.serializationDepth -= 1
            self.serializationEvents.append("unlock")
          }))
      }
    }
  }

  func rootResidentBytes() -> UInt64? {
    guard let key = tree.key(ofKoid: extra.pointee.koid) else { return nil }
    return tree.infoValues(key, cpuTime: 0)?.residentBytes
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
    for index in 5..<8 { self.memory[index] = 0 }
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

  func invoke(
    _ calls: inout LifecycleJobControlCalls<LifecycleJobFixture>, _ number: UInt64, _ words: [UInt64]
  ) -> CallResult {
    words.withUnsafeBufferPointer { calls.invoke(number: number, words: $0) }
  }
}

final class LifecycleJobControlCallsTests: XCTestCase {
  func testCreateUsesCanonicalPolicyNormalizationAndPublishesChild() {
    let fixture = LifecycleJobFixture()!
    var calls = LifecycleJobControlCalls(context: fixture)
    fixture.policy(processes: 2, threads: 4, handles: 16, memory: 0, cpu: 0, qos: 2, flags: 1)
    let residentBefore = fixture.rootResidentBytes()

    let created = fixture.invoke(&calls, TarwinCall.jobCreate, [fixture.rootName, LifecycleJobFixture.policyAddress])

    XCTAssertEqual(created.status, 0)
    XCTAssertNotEqual(created.first, 0)
    guard let key = fixture.childKey(of: created.first), let policy = fixture.tree.policy(key) else {
      return XCTFail()
    }
    XCTAssertEqual(policy.processes, 2)
    XCTAssertEqual(policy.threadsPerProcess, 4)
    XCTAssertEqual(policy.handlesPerProcess, 16)
    XCTAssertEqual(policy.footprint, lifecycleJobCeiling.footprint)
    XCTAssertEqual(policy.cpuShare, lifecycleJobCeiling.cpuShare)
    XCTAssertEqual(policy.maxQos, 2)
    XCTAssertEqual(policy.entitlements, lifecycleJobCeiling.entitlements)
    XCTAssertEqual(policy.jetsamBand, lifecycleJobCeiling.jetsamBand)
    XCTAssertEqual(policy.ioRank, lifecycleJobCeiling.ioRank)
    XCTAssertEqual(policy.denials, 1)
    XCTAssertEqual(fixture.reads, 1)
    XCTAssertEqual(fixture.serializedLookups, 2)
    XCTAssertEqual(fixture.serializationEvents, ["lock", "unlock"])
    XCTAssertEqual(fixture.serializationDepth, 0)
    let objectRegistration = UInt64(MemoryLayout<JobNode>.stride + MemoryLayout<ObjectHeader>.stride)
    let registrationCharge = objectRegistration + fixture.additionalOccupiedJobMemory
    XCTAssertEqual(
      fixture.rootResidentBytes(),
      residentBefore.map { $0 + registrationCharge })
  }

  func testMalformedPolicyScalarGeometryIsRefusedBeforeObjectProofOrCopy() {
    for offset in [UInt64(1), 8] {
      let fixture = LifecycleJobFixture()!
      var calls = LifecycleJobControlCalls(context: fixture)
      fixture.policy()
      let address = LifecycleJobFixture.policyAddress + offset

      let result = fixture.invoke(&calls, TarwinCall.jobCreate, [fixture.rootName, address])

      XCTAssertEqual(result.code, 1, "options offset \(offset) reached job creation")
      XCTAssertEqual(fixture.serializedLookups, 0)
      XCTAssertEqual(fixture.reads, 0)
      XCTAssertEqual(fixture.mintUsed, 0)
      XCTAssertEqual(fixture.unminted, 0)
    }
  }

  func testReservedWireBytesAreMalformedBeforeJobMutation() {
    let fixture = LifecycleJobFixture()!
    var calls = LifecycleJobControlCalls(context: fixture)
    fixture.policy()
    fixture.memory[5] = 1
    let mintedBefore = fixture.mintUsed

    let result = fixture.invoke(&calls, TarwinCall.jobCreate, [fixture.rootName, LifecycleJobFixture.policyAddress])

    XCTAssertEqual(result.code, 1)
    XCTAssertEqual(fixture.mintUsed, mintedBefore)
    XCTAssertEqual(fixture.unminted, 0)
  }

  func testUnknownDenialBitsAreMalformedBeforeJobMutation() {
    let fixture = LifecycleJobFixture()!
    var calls = LifecycleJobControlCalls(context: fixture)
    fixture.policy(flags: 8)

    let result = fixture.invoke(&calls, TarwinCall.jobCreate, [fixture.rootName, LifecycleJobFixture.policyAddress])

    XCTAssertEqual(result.code, 1)
    XCTAssertEqual(fixture.unminted, 0)
  }

  func testReplacementCannotOmitAnInheritedDenial() {
    let fixture = LifecycleJobFixture(denials: 2)!
    var calls = LifecycleJobControlCalls(context: fixture)
    fixture.policy(flags: 1)
    let created = fixture.invoke(&calls, TarwinCall.jobCreate, [fixture.rootName, LifecycleJobFixture.policyAddress])
    XCTAssertEqual(created.status, 0)
    guard let key = fixture.childKey(of: created.first) else { return XCTFail() }
    XCTAssertEqual(fixture.tree.policy(key)?.denials, 3)

    fixture.policy(flags: 1)
    let replaced = fixture.invoke(&calls, TarwinCall.jobSetPolicy, [created.first, LifecycleJobFixture.policyAddress])

    XCTAssertEqual(replaced.code, 4)
    XCTAssertEqual(fixture.tree.policy(key)?.denials, 3)
  }

  func testReplacementRepeatingInheritedDenialsTightensAtomically() {
    let fixture = LifecycleJobFixture(denials: 2)!
    var calls = LifecycleJobControlCalls(context: fixture)
    fixture.policy(processes: 2, threads: 4, handles: 16, flags: 3)
    let created = fixture.invoke(&calls, TarwinCall.jobCreate, [fixture.rootName, LifecycleJobFixture.policyAddress])
    XCTAssertEqual(created.status, 0)
    guard let key = fixture.childKey(of: created.first) else { return XCTFail() }

    fixture.policy(processes: 1, threads: 2, handles: 8, memory: 1 << 20, cpu: 40, qos: 1, flags: 3)
    fixture.serializationEvents.removeAll()
    fixture.serializationDepth = 0
    fixture.serializedLookups = 0
    let replaced = fixture.invoke(&calls, TarwinCall.jobSetPolicy, [created.first, LifecycleJobFixture.policyAddress])

    XCTAssertEqual(replaced.status, 0)
    XCTAssertEqual(fixture.tree.policy(key)?.processes, 1)
    XCTAssertEqual(fixture.tree.policy(key)?.footprint, 1 << 20)
    XCTAssertEqual(fixture.tree.policy(key)?.cpuShare, 40)
    XCTAssertEqual(fixture.tree.policy(key)?.maxQos, 1)
    XCTAssertEqual(fixture.tree.policy(key)?.denials, 3)
    XCTAssertEqual(fixture.serializedLookups, 2)
    XCTAssertEqual(fixture.serializationEvents, ["lock", "unlock"])
    XCTAssertEqual(fixture.serializationDepth, 0)
  }

  func testZeroMaximumProcessesIsAValidStrictCeiling() {
    let fixture = LifecycleJobFixture()!
    var calls = LifecycleJobControlCalls(context: fixture)
    fixture.policy(processes: 0, threads: 4, handles: 16)

    let created = fixture.invoke(&calls, TarwinCall.jobCreate, [fixture.rootName, LifecycleJobFixture.policyAddress])

    XCTAssertEqual(created.status, 0)
    guard let key = fixture.childKey(of: created.first) else { return XCTFail() }
    XCTAssertEqual(fixture.tree.policy(key)?.processes, 0)
  }

  func testDefaultWidthsResolveAgainstSystemDefaultsAndNarrowerAncestors() {
    var wide = lifecycleJobCeiling
    wide.threadsPerProcess = ThreadLayout.maximumPerProcess
    wide.handlesPerProcess = HandleLayout.maximumSlots
    let fixture = LifecycleJobFixture(limits: wide)!
    var calls = LifecycleJobControlCalls(context: fixture)
    fixture.policy(threads: 0, handles: 0)

    let created = fixture.invoke(&calls, TarwinCall.jobCreate, [fixture.rootName, LifecycleJobFixture.policyAddress])

    XCTAssertEqual(created.status, 0)
    guard let key = fixture.childKey(of: created.first), let policy = fixture.tree.policy(key) else {
      return XCTFail()
    }
    XCTAssertEqual(policy.threadsPerProcess, ThreadLayout.defaultPerProcess)
    XCTAssertEqual(policy.handlesPerProcess, HandleLayout.defaultSlots)

    fixture.policy(processes: 1, threads: 0, handles: 0)
    XCTAssertEqual(
      fixture.invoke(&calls, TarwinCall.jobSetPolicy, [created.first, LifecycleJobFixture.policyAddress]).status, 0)
    XCTAssertEqual(fixture.tree.policy(key)?.threadsPerProcess, ThreadLayout.defaultPerProcess)
    XCTAssertEqual(fixture.tree.policy(key)?.handlesPerProcess, HandleLayout.defaultSlots)
  }

  func testDefaultWidthsAreLoweredToANarrowAncestor() {
    let fixture = LifecycleJobFixture()!
    var calls = LifecycleJobControlCalls(context: fixture)
    fixture.policy(threads: 0, handles: 0)

    let created = fixture.invoke(&calls, TarwinCall.jobCreate, [fixture.rootName, LifecycleJobFixture.policyAddress])

    XCTAssertEqual(created.status, 0)
    guard let key = fixture.childKey(of: created.first) else { return XCTFail() }
    XCTAssertEqual(fixture.tree.policy(key)?.threadsPerProcess, lifecycleJobCeiling.threadsPerProcess)
    XCTAssertEqual(fixture.tree.policy(key)?.handlesPerProcess, lifecycleJobCeiling.handlesPerProcess)
  }

  func testLooseningRemainsAccessDeniedAndRollsBackTheMint() {
    let fixture = LifecycleJobFixture()!
    var calls = LifecycleJobControlCalls(context: fixture)
    fixture.policy(processes: 8)

    let result = fixture.invoke(&calls, TarwinCall.jobCreate, [fixture.rootName, LifecycleJobFixture.policyAddress])

    XCTAssertEqual(result.code, 4)
    XCTAssertEqual(fixture.unminted, 1)
    XCTAssertNil(fixture.tree.key(ofKoid: fixture.lastUnmintedKoid))
  }

  func testParallelJobRegistrationBytesCountAgainstTheOwnerMemoryCeiling() {
    let objectRegistration = UInt64(MemoryLayout<JobNode>.stride + MemoryLayout<ObjectHeader>.stride)
    var limits = lifecycleJobCeiling
    limits.footprint = objectRegistration + 95
    let fixture = LifecycleJobFixture(limits: limits)!
    var calls = LifecycleJobControlCalls(context: fixture)
    fixture.policy(processes: 1, threads: 2, handles: 8)
    let residentBefore = fixture.rootResidentBytes()

    let refused = fixture.invoke(&calls, TarwinCall.jobCreate, [fixture.rootName, LifecycleJobFixture.policyAddress])

    XCTAssertEqual(refused.code, 33)
    XCTAssertEqual(fixture.unminted, 1)
    XCTAssertEqual(fixture.rootResidentBytes(), residentBefore)
    XCTAssertEqual(fixture.serializationEvents, ["lock", "unlock"])
    XCTAssertEqual(fixture.serializationDepth, 0)
  }

  func testHandleInstallationRollbackReleasesParallelJobRegistrationCharge() {
    let fixture = LifecycleJobFixture()!
    var calls = LifecycleJobControlCalls(context: fixture)
    fixture.policy(processes: 1, threads: 2, handles: 8)

    var installed: [UInt64] = []
    for _ in 0..<3 {
      let created = fixture.invoke(&calls, TarwinCall.jobCreate, [fixture.rootName, LifecycleJobFixture.policyAddress])
      XCTAssertEqual(created.status, 0)
      installed.append(created.first)
    }
    XCTAssertEqual(installed.count, 3)
    let residentBeforeFailure = fixture.rootResidentBytes()
    fixture.serializationEvents.removeAll()
    fixture.serializationDepth = 0

    let failed = fixture.invoke(&calls, TarwinCall.jobCreate, [fixture.rootName, LifecycleJobFixture.policyAddress])

    XCTAssertEqual(failed.code, 33)
    XCTAssertEqual(fixture.unminted, 1)
    XCTAssertEqual(fixture.rootResidentBytes(), residentBeforeFailure)
    XCTAssertEqual(fixture.serializationEvents, ["lock", "unlock", "lock", "unlock"])
    XCTAssertEqual(fixture.serializationDepth, 0)
  }

  func testReplacementPreservesExplicitOwnerOnlyRealtimeEvidence() {
    var limits = lifecycleJobCeiling
    limits.realtimeLimitPpb = .max
    let fixture = LifecycleJobFixture(limits: limits)!
    var calls = LifecycleJobControlCalls(context: fixture)
    fixture.policy(processes: 2, threads: 4, handles: 16)
    let created = fixture.invoke(&calls, TarwinCall.jobCreate, [fixture.rootName, LifecycleJobFixture.policyAddress])
    XCTAssertEqual(created.status, 0)
    guard let key = fixture.childKey(of: created.first) else { return XCTFail() }
    XCTAssertEqual(fixture.tree.policy(key)?.realtimeLimitPpb, UInt64.max)

    fixture.policy(processes: 1, threads: 2, handles: 8)
    let replaced = fixture.invoke(&calls, TarwinCall.jobSetPolicy, [created.first, LifecycleJobFixture.policyAddress])

    XCTAssertEqual(replaced.status, 0)
    XCTAssertEqual(fixture.tree.policy(key)?.realtimeLimitPpb, UInt64.max)
  }

  func testKillFreezeAndThawMalformedScalarWidthsAreRefusedBeforeObjectProof() {
    for number in [TarwinCall.jobKill, TarwinCall.jobFreeze, TarwinCall.jobThaw] {
      for words in [[], [1, 1]] as [[UInt64]] {
        let fixture = LifecycleJobFixture()!
        var calls = LifecycleJobControlCalls(context: fixture)

        let result = fixture.invoke(&calls, number, words)

        XCTAssertEqual(result.code, 1, "call \(number) width \(words.count) reached object proof")
        XCTAssertEqual(fixture.serializedLookups, 0)
        XCTAssertTrue(fixture.stops.isEmpty)
      }
    }
  }

  func testKillFreezeAndThawZeroHandlesRemainObjectOwnerEvidence() {
    for number in [TarwinCall.jobKill, TarwinCall.jobFreeze, TarwinCall.jobThaw] {
      let fixture = LifecycleJobFixture()!
      var calls = LifecycleJobControlCalls(context: fixture)

      let result = fixture.invoke(&calls, number, [0])

      XCTAssertEqual(result.code, 2, "call \(number) changed zero-handle error ownership")
    }
  }

  func testKillFreezeAndThawOwnershipBehaviorIsPreserved() {
    let fixture = LifecycleJobFixture()!
    var calls = LifecycleJobControlCalls(context: fixture)
    fixture.policy()
    let created = fixture.invoke(&calls, TarwinCall.jobCreate, [fixture.rootName, LifecycleJobFixture.policyAddress])
    XCTAssertEqual(created.status, 0)
    guard let key = fixture.childKey(of: created.first) else { return XCTFail() }
    let ids = KoidSource()
    let member = ObjectHeader(
      source: ids, ownerJob: key.id, kind: TarwinKind.process, maximumRights: 0)!
    guard let process = fixture.tree.attach(member, to: key) else { return XCTFail() }

    XCTAssertEqual(fixture.invoke(&calls, TarwinCall.jobFreeze, [created.first]).status, 0)
    XCTAssertEqual(fixture.tree.returnGate(process), .frozen)
    XCTAssertEqual(fixture.stops, [process])
    XCTAssertEqual(fixture.invoke(&calls, TarwinCall.jobThaw, [created.first]).status, 0)
    XCTAssertEqual(fixture.tree.returnGate(process), .run)
    XCTAssertEqual(fixture.stops, [process, process])
    XCTAssertEqual(fixture.invoke(&calls, TarwinCall.jobKill, [created.first]).status, 0)
    XCTAssertEqual(fixture.tree.returnGate(process), .terminate)
    XCTAssertEqual(fixture.stops, [process, process, process])
    _ = consume member
  }
}
