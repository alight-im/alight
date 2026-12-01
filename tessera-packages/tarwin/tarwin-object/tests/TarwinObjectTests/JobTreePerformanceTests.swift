import XCTest
@testable import TarwinObject

final class JobTreePerformanceTests: XCTestCase {
  /// Job freeze/kill must scale with the affected subtree, not with unrelated
  /// system-wide process population. The tree below keeps a two-process target
  /// beside more than a thousand unrelated processes; every measured walk can
  /// publish only those two target members.
  func testSubtreeKickBenchmarkWithLargeUnrelatedPopulation() {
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
    XCTAssertNotNil(tree.attach(object(target, TarwinKind.process), to: target))
    XCTAssertNotNil(tree.attach(object(targetChild, TarwinKind.process), to: targetChild))

    var branch = noise
    for _ in 0..<1000 {
      guard let child = tree.create(object(branch, TarwinKind.job), under: branch, policy: limits),
        tree.attach(object(child, TarwinKind.process), to: child) != nil
      else { return XCTFail("benchmark tree construction failed") }
      branch = child
    }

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
