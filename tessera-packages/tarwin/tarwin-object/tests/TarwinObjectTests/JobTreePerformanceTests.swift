import XCTest
@testable import TarwinObject

private func withLargeJobPopulation(
  _ body: (borrowing JobTree, JobKey, [JobKey]) -> Void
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
  body(tree, target, noiseJobs)
}

final class JobTreePerformanceTests: XCTestCase {
  /// Job freeze/kill must scale with the affected subtree, not with unrelated
  /// system-wide process population. The tree below keeps a two-process target
  /// beside more than a thousand unrelated processes; every measured walk can
  /// publish only those two target members.
  func testSubtreeKickBenchmarkWithLargeUnrelatedPopulation() {
    withLargeJobPopulation { tree, target, _ in
      var visited = 0
      var wrongRound = false
      measure {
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
    withLargeJobPopulation { tree, _, noiseJobs in
      var hits = 0
      var wrongLookup = false
      var state: UInt64 = 0x9e37_79b9_7f4a_7c15
      measure {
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
}
