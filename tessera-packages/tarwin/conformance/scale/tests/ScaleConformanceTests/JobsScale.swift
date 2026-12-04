import TarwinTaskCore
import Testing

// Tarwin §34 massive-scale conformance for the job tree: thousands of jobs
// and processes sustained at once, subtree enumeration and descent exact
// across the whole tree, per-job process accounting exact under removal.
// Host component evidence; the on-target acceptance keys still require
// execution on Tarwin.

private func scalePolicy(processes: UInt32) -> JobPolicy {
  JobPolicy(
    memoryLimit: .max, jetsamBand: 0, qosCeiling: .max, cpuLimitPpb: 1_000_000_000,
    cpuWindowNS: 1, ioCeiling: .max, maximumProcesses: processes,
    maximumThreadsPerProcess: 65_536, maximumHandlesPerProcess: 1_048_576,
    entitlementCeiling: .max, killOnClose: false)!
}

@Test func thousandsOfJobsAndProcessesInOneTreeStayExact() {
  let jobCount = 1_024
  var storage = [JobSlot](repeating: JobSlot(), count: jobCount + 1)
  storage.withUnsafeMutableBufferPointer { buffer in
    var table = JobTable(storage: buffer)
    let rootCreated = table.createRoot(id: 1, policy: scalePolicy(processes: 1_048_576))
    #expect(rootCreated)
    // A flat tree of a thousand jobs under the root, each admitting a small
    // process population of its own.
    var created = 0
    for job in 2...(jobCount + 1) {
      guard table.createJob(parent: 1, id: UInt64(job), policy: scalePolicy(processes: 64))
      else { break }
      created += 1
    }
    #expect(created == jobCount)
    // Populate every job with processes up to its own policy population.
    var populated = 0
    for job in 2...(jobCount + 1) {
      for _ in 0..<64 {
        guard table.addProcess(to: UInt64(job), initialFootprint: 0) else { break }
        populated += 1
      }
      // The 65th process in one job is over its policy and refused.
      let overPolicy = table.addProcess(to: UInt64(job), initialFootprint: 0)
      #expect(!overPolicy)
    }
    #expect(populated == jobCount * 64)
    // Subtree enumeration from the root visits every job exactly once.
    var visited = Set<UInt64>()
    let complete = table.forEachJobInSubtree(1) { visited.insert($0) }
    #expect(complete)
    #expect(visited.count == jobCount + 1)
    #expect(visited.contains(1))
    // Descent is exact across the whole population.
    let descendsFromRoot = table.isDescendant(UInt64(jobCount + 1), of: 1)
    let rootDescendsFromLeaf = table.isDescendant(1, of: UInt64(jobCount + 1))
    let siblingDescent = table.isDescendant(2, of: 3)
    #expect(descendsFromRoot)
    #expect(!rootDescendsFromLeaf)
    #expect(!siblingDescent)
    // Removing jobs must not disturb the accounting of those that stay.
    var removed = 0
    for job in stride(from: 2, through: jobCount + 1, by: 2) {
      // A job still holding processes cannot vanish silently; drain it first
      // as process exit would, then close the creator's handle as the last
      // close would, and only then can the record be destroyed.
      while table.removeProcess(from: UInt64(job), finalFootprint: 0) {}
      #expect(table.closeHandle(to: UInt64(job)) == .closedWithoutKill)
      if table.removeJob(UInt64(job)) { removed += 1 }
    }
    #expect(removed == jobCount / 2)
    var remaining = Set<UInt64>()
    _ = table.forEachJobInSubtree(1) { remaining.insert($0) }
    #expect(remaining.count == jobCount / 2 + 1)
    // The survivors' processes are still exactly accounted.
    for job in stride(from: 3, through: jobCount + 1, by: 2) {
      var count = 0
      while table.removeProcess(from: UInt64(job), finalFootprint: 0) { count += 1 }
      #expect(count == 64)
    }
  }
}

@Test func deepJobChainsAtScaleKeepDescentAndEnumerationExact() {
  // A chain 512 deep: descent along the chain is exact at every depth and
  // enumeration visits all of it.
  let depth = 512
  var storage = [JobSlot](repeating: JobSlot(), count: depth + 1)
  storage.withUnsafeMutableBufferPointer { buffer in
    var table = JobTable(storage: buffer)
    let rootCreated = table.createRoot(id: 1, policy: scalePolicy(processes: 1024))
    #expect(rootCreated)
    var created = 0
    for level in 2...depth {
      guard
        table.createJob(
          parent: UInt64(level - 1), id: UInt64(level), policy: scalePolicy(processes: 1024))
      else { break }
      created += 1
    }
    #expect(created == depth - 1)
    // Every job descends from the root; none descends from its own child.
    let leafFromRoot = table.isDescendant(UInt64(depth), of: 1)
    let leafFromTwo = table.isDescendant(UInt64(depth), of: 2)
    let rootFromLeaf = table.isDescendant(1, of: UInt64(depth))
    let twoFromLeaf = table.isDescendant(2, of: UInt64(depth))
    #expect(leafFromRoot)
    #expect(leafFromTwo)
    #expect(!rootFromLeaf)
    #expect(!twoFromLeaf)
    var visited = 0
    _ = table.forEachJobInSubtree(1) { _ in visited += 1 }
    #expect(visited == depth)
    // A mid-chain subtree holds exactly the jobs below its root.
    var midCount = 0
    _ = table.forEachJobInSubtree(UInt64(depth / 2)) { _ in midCount += 1 }
    #expect(midCount == depth - depth / 2 + 1)
  }
}
