import TarwinTaskCore
import Testing

// Tarwin §34 massive-scale conformance over §32's system process population:
// 1,048,576 processes accounted at once across a wide job tree, per-job and
// system-wide admission exact at the boundary, teardown accounting exact.
// Host component evidence; the on-target acceptance keys still require
// execution on Tarwin.

private func populationPolicy(processes: UInt32) -> JobPolicy {
  JobPolicy(
    memoryLimit: .max, jetsamBand: 0, qosCeiling: .max, cpuLimitPpb: 1_000_000_000,
    cpuWindowNS: 1, ioCeiling: .max, maximumProcesses: processes,
    maximumThreadsPerProcess: 65_536, maximumHandlesPerProcess: 1_048_576,
    entitlementCeiling: .max, killOnClose: false)!
}

@Test func systemProcessPopulationAccountingStaysExactAtTheMaximum() {
  // §32's system-wide process population of 1,048,576: 1,024 jobs each at
  // 1,024 processes. Admission charges the whole ancestor chain, so the root
  // ceiling is the system population itself.
  let jobCount = 1_024
  let perJob = 1_024
  var storage = [JobSlot](repeating: JobSlot(), count: jobCount + 1)
  storage.withUnsafeMutableBufferPointer { buffer in
    var table = JobTable(storage: buffer)
    let rootCreated = table.createRoot(id: 1, policy: populationPolicy(processes: 1_048_576))
    #expect(rootCreated)
    var created = 0
    for job in 2...(jobCount + 1) {
      guard table.createJob(parent: 1, id: UInt64(job), policy: populationPolicy(processes: 1_024))
      else { break }
      created += 1
    }
    #expect(created == jobCount)
    // Fill the system population exactly.
    var populated = 0
    for job in 2...(jobCount + 1) {
      for _ in 0..<perJob {
        guard table.addProcess(to: UInt64(job), initialFootprint: 0) else { break }
        populated += 1
      }
    }
    #expect(populated == jobCount * perJob)
    #expect(populated == 1_048_576)
    // At the exact system population every further admission is refused:
    // the job ceiling in the first job and the root ceiling everywhere,
    // even in a job that has room of its own — no job has room here, so
    // probe the refusals per job and confirm nothing is partially charged.
    for job in 2...9 {
      let overSystem = table.addProcess(to: UInt64(job), initialFootprint: 0)
      #expect(!overSystem)
    }
    // Remove one process from one job: exactly one admission opens up in
    // that job, never two, and the rest of the tree is undisturbed.
    let oneOut = table.removeProcess(from: 2, finalFootprint: 0)
    #expect(oneOut)
    let oneBack = table.addProcess(to: 2, initialFootprint: 0)
    #expect(oneBack)
    let secondIn = table.addProcess(to: 2, initialFootprint: 0)
    #expect(!secondIn)
    let intoNeighbor = table.addProcess(to: 3, initialFootprint: 0)
    #expect(!intoNeighbor)
    // Drain the whole population: every removal succeeds exactly once and
    // one extra removal per job fails — the accounting never goes negative.
    var drained = 0
    for job in 2...(jobCount + 1) {
      while table.removeProcess(from: UInt64(job), finalFootprint: 0) { drained += 1 }
      let overDrain = table.removeProcess(from: UInt64(job), finalFootprint: 0)
      #expect(!overDrain)
    }
    #expect(drained == 1_048_576)
    // The drained tree admits a fresh population again: counters returned
    // exactly to zero rather than leaking charge.
    var repopulated = 0
    for job in 2...33 {
      for _ in 0..<perJob {
        guard table.addProcess(to: UInt64(job), initialFootprint: 0) else { break }
        repopulated += 1
      }
    }
    #expect(repopulated == 32 * perJob)
  }
}

@Test func deepTreeAdmissionChainsStayExactAcrossThePopulation() {
  // A chain 256 deep with fans at every level: admission cost and exactness
  // must hold along the whole ancestor chain at population scale.
  let depth = 256
  var storage = [JobSlot](repeating: JobSlot(), count: depth + 1)
  storage.withUnsafeMutableBufferPointer { buffer in
    var table = JobTable(storage: buffer)
    let rootCreated = table.createRoot(id: 1, policy: populationPolicy(processes: 1_048_576))
    #expect(rootCreated)
    var created = 0
    for level in 2...depth {
      guard
        table.createJob(
          parent: UInt64(level - 1), id: UInt64(level), policy: populationPolicy(processes: 4_096))
      else { break }
      created += 1
    }
    #expect(created == depth - 1)
    // The leaf admits exactly its own ceiling; every ancestor's accounting
    // rises with it, and admission stops at the leaf's exact boundary.
    var populated = 0
    while table.addProcess(to: UInt64(depth), initialFootprint: 0) { populated += 1 }
    #expect(populated == 4_096)
    // Draining half reopens exactly half the leaf's admissions.
    var drained = 0
    while drained < 2_048 {
      guard table.removeProcess(from: UInt64(depth), finalFootprint: 0) else { break }
      drained += 1
    }
    #expect(drained == 2_048)
    var readmitted = 0
    while table.addProcess(to: UInt64(depth), initialFootprint: 0) { readmitted += 1 }
    #expect(readmitted == 2_048)
  }
}
