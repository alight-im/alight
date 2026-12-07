import Dispatch
import XCTest
@testable import TarwinObject

private func withLargeJobPopulation(
  _ body: (borrowing JobTree, borrowing KoidSource, JobKey, [JobKey]) -> Void
) {
  let jobCount = 1100
  let memberCount = 1050
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: jobCount)
  let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: memberCount)
  jobs.initialize(repeating: JobNode())
  members.initialize(repeating: JobMember())
  defer {
    jobs.deinitialize()
    members.deinitialize()
    jobs.deallocate()
    members.deallocate()
  }

  let source = KoidSource()
  let rootObject = ObjectHeader(source: source, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)!
  let limits = JobLimits(
    processes: 4096, threadsPerProcess: 64, handlesPerProcess: HandleLayout.maximumSlots,
    footprint: .max, cpuShare: 1_000_000_000, maxQos: 5, jetsamBand: 6, ioRank: 7,
    entitlements: .max, denials: 0, killOnClose: false)
  let tree = JobTree(jobs: jobs, members: members, root: rootObject, limits: limits)!

  func object(_ owner: JobKey, _ kind: UInt32) -> ObjectHeader {
    ObjectHeader(source: source, ownerJob: owner.id, kind: kind, maximumRights: 0)!
  }

  let target = tree.create(object(tree.root, TarwinKind.job), under: tree.root, policy: limits)!
  let targetChild = tree.create(object(target, TarwinKind.job), under: target, policy: limits)!
  let noise = tree.create(object(tree.root, TarwinKind.job), under: tree.root, policy: limits)!
  precondition(tree.attach(object(target, TarwinKind.process), to: target) != nil)
  precondition(tree.attach(object(targetChild, TarwinKind.process), to: targetChild) != nil)

  var branch = noise
  var noiseJobs = [noise]
  noiseJobs.reserveCapacity(1001)
  for _ in 0..<1000 {
    guard let child = tree.create(object(branch, TarwinKind.job), under: branch, policy: limits),
      tree.attach(object(child, TarwinKind.process), to: child) != nil
    else { preconditionFailure("benchmark tree construction failed") }
    noiseJobs.append(child)
    branch = child
  }
  body(tree, source, target, noiseJobs)
}

final class JobTreePerformanceTests: XCTestCase {
  /// A process's standing costs the depth of its job: the same beside a
  /// thousand unrelated jobs and processes as it would alone, and far less
  /// than for a process a thousand jobs deep.
  func testStandingBenchmarkWithLargeUnrelatedPopulation() {
    withLargeJobPopulation { tree, _, target, noise in
      var shallow: ProcessKey?
      tree.visitMembers(of: target) { if shallow == nil { shallow = $0 } }
      var deep: ProcessKey?
      tree.visitMembers(of: noise[noise.count - 1]) { deep = $0 }
      guard let shallow, let deep else { return XCTFail("no member") }
      var best: [UInt64] = [.max, .max]
      var seen = 0
      let rounds = [200_000, 2_000]
      for _ in 0..<5 {
        var start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<rounds[0] where tree.standing(shallow)?.gate == .run { seen += 1 }
        best[0] = min(best[0], DispatchTime.now().uptimeNanoseconds - start)
        start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<rounds[1] where tree.standing(deep)?.gate == .run { seen += 1 }
        best[1] = min(best[1], DispatchTime.now().uptimeNanoseconds - start)
      }
      XCTAssertEqual(seen, (rounds[0] + rounds[1]) * 5)
      let near = Double(best[0]) / Double(rounds[0])
      let far = Double(best[1]) / Double(rounds[1])
      print("JobTree.standing: \(near) ns at depth 1 beside 1000 jobs, \(far) ns at depth 1000")
      XCTAssertLessThan(near * 20, far)
    }
  }

  /// Job freeze/kill must scale with the affected subtree, not with unrelated
  /// system-wide process population. The tree below keeps a two-process target
  /// beside more than a thousand unrelated processes; every measured walk can
  /// publish only those two target members.
  func testSubtreeKickBenchmarkWithLargeUnrelatedPopulation() {
    withLargeJobPopulation { tree, _, target, _ in
      var visited = 0
      var wrongRound = false
      measureKernelOperations {
        for _ in 0..<1024 {
          var round = 0
          tree.visitMembers(of: target) { _ in round &+= 1 }
          wrongRound = wrongRound || round != 2
          visited &+= round
        }
      }
      XCTAssertFalse(wrongRound)
      XCTAssertNotEqual(visited, 0)
      XCTAssertEqual(visited % 2048, 0)
    }
  }

  /// Handle-to-job resolution also sits on the syscall path. With more than
  /// a thousand live jobs, koid lookup must follow the intrusive index rather
  /// than scan the job array. The random order prevents a lucky root-side
  /// lookup from hiding the shape of the index.
  func testJobKoidLookupBenchmarkWithLargeUnrelatedPopulation() {
    withLargeJobPopulation { tree, _, _, noiseJobs in
      var hits = 0
      var wrongLookup = false
      var state: UInt64 = 0x9e37_79b9_7f4a_7c15
      measureKernelOperations {
        for _ in 0..<4096 {
          state ^= state << 13
          state ^= state >> 7
          state ^= state << 17
          let expected = noiseJobs[Int(state % UInt64(noiseJobs.count))]
          if tree.key(ofKoid: expected.id) == expected { hits &+= 1 } else { wrongLookup = true }
        }
      }
      XCTAssertFalse(wrongLookup)
      XCTAssertNotEqual(hits, 0)
      XCTAssertEqual(hits % 4096, 0)
    }
  }

  /// Accounted object creation and terminal memory reclamation resolve the
  /// owning job through the koid index and walk only its ancestry. Beside a
  /// thousand unrelated jobs, repeated object lifetimes must leave accounting
  /// exactly balanced rather than scanning or leaking population state.
  func testAccountedObjectMemoryBenchmarkWithLargeUnrelatedPopulation() {
    withLargeJobPopulation { tree, ids, target, _ in
      let before = tree.usage(target)!.kernelMemory
      var reclaimed = 0
      var wrong = false
      measureKernelOperations {
        for _ in 0..<2048 {
          guard
            let object = ObjectLifetime.createAccountedHeader(
              source: ids, tree: tree, ownerJob: target.id,
              kind: TarwinKind.event, maximumRights: TarwinRights.validMask,
              additionalBytes: 64)
          else {
            wrong = true
            continue
          }
          wrong = wrong || object.release() != .destroy
          if case .released = ObjectLifetime.reclaimMemory(of: object, in: tree) {
            reclaimed &+= 1
          } else {
            wrong = true
          }
        }
      }
      XCTAssertFalse(wrong)
      XCTAssertEqual(reclaimed, 20_480)
      XCTAssertEqual(tree.usage(target)?.kernelMemory, before)
    }
  }
}
