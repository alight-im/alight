import TarwinGPU
import TarwinObject

// The GPU suite (Tarwin.md sections 22 and 34.1) executed on a hosted
// virtual CPU. The cases drive TarwinGPU's production objects through
// TarwinObject's real job-tree accounting and handle enforcement; nothing in
// the harness stands in for the charging decision, the owner identity or the
// drain rule. As everywhere in this package the capture remains hosted
// development evidence under HS-017, never native acceptance.

private struct HostedGpuChecks {
  var failureCount = 0
  var failures: [String] = []

  mutating func expect(_ condition: Bool, _ observation: String) {
    if !condition {
      failureCount += 1
      failures.append(observation)
    }
  }
}

private func gpuObjectHeader(
  _ ids: borrowing KoidSource, job: UInt64, kind: UInt32, rights: UInt64
) -> UnsafeMutablePointer<ObjectHeader>? {
  guard let value = ObjectHeader(source: ids, ownerJob: job, kind: kind, maximumRights: rights)
  else { return nil }
  let pointer = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  pointer.initialize(to: value)
  return pointer
}

private func destroyGpuObject(_ pointer: UnsafeMutablePointer<ObjectHeader>) -> Bool {
  let destroyed = pointer.pointee.release() == .destroy
  pointer.deinitialize(count: 1)
  pointer.deallocate()
  return destroyed
}

private func installedGpuHandle(_ result: HandleMutation) -> UInt64? {
  if case .installed(let name) = result { return name }
  return nil
}

/// The production accounting fixture of section 22.1: a root job, one child
/// job owning the client process, a sibling process in the root job and the
/// driver handle table through which DeviceKit names the client. The body is
/// invoked only after the production JobTree, ProcessExecution and
/// HandleTable have all constructed; teardown observes stray final
/// references rather than assuming them away.
private func withHostedGpuAccounting(
  footprint: UInt64 = 16_384,
  _ body: (
    inout ProcessExecution, inout HandleTable, inout JobTree, JobKey, ProcessKey,
    UnsafePointer<ObjectHeader>, inout HostedGpuChecks
  ) -> Void,
  checks: inout HostedGpuChecks
) -> Bool {
  let ids = KoidSource()
  let policy = JobLimits(
    processes: 4, threadsPerProcess: 2, handlesPerProcess: 8,
    footprint: footprint, cpuShare: 50, maxQos: 3, jetsamBand: 3, ioRank: 2,
    entitlements: 0, denials: 0, killOnClose: false)
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 2)
  let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 2)
  let threads = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 1)
  let clientCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
  let driverCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  jobs.initialize(repeating: JobNode())
  members.initialize(repeating: JobMember())
  threads.initialize(repeating: ThreadSlot())
  defer {
    clientCells.deinitialize()
    clientCells.deallocate()
    driverCells.deinitialize()
    driverCells.deallocate()
    jobs.deinitialize()
    jobs.deallocate()
    members.deinitialize()
    members.deallocate()
    threads.deinitialize()
    threads.deallocate()
  }

  guard let root = ObjectHeader(
    source: ids, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0),
    var tree = JobTree(jobs: jobs, members: members, root: root, limits: policy),
    let childHeader = ObjectHeader(
      source: ids, ownerJob: tree.root.id, kind: TarwinKind.job, maximumRights: 0),
    let child = tree.create(childHeader, under: tree.root, policy: policy)
  else {
    checks.expect(false, "the production job tree could not be constructed")
    return false
  }

  guard let process = gpuObjectHeader(
    ids, job: child.id, kind: TarwinKind.process, rights: 0x300)
  else {
    checks.expect(false, "the client process object could not be constructed")
    return false
  }
  guard let sibling = gpuObjectHeader(
    ids, job: tree.root.id, kind: TarwinKind.process, rights: 0x300)
  else {
    checks.expect(false, "the sibling process object could not be constructed")
    if !destroyGpuObject(process) {
      checks.expect(false, "the unconstructed fixture's client object was already shared")
    }
    return false
  }

  guard
    var client = ProcessExecution(
      header: UnsafePointer(process), job: child, tree: tree, slots: threads,
      cells: clientCells, salt: 1, executableEntitlements: 0),
    let siblingKey = tree.attach(sibling.pointee, to: tree.root),
    var driver = HandleTable(storage: driverCells, salt: 2)
  else {
    checks.expect(false, "the client process or driver table could not be constructed")
    if !destroyGpuObject(process) {
      checks.expect(false, "the unconstructed fixture's client object was already shared")
    }
    if !destroyGpuObject(sibling) {
      checks.expect(false, "the unconstructed fixture's sibling object was already shared")
    }
    return false
  }

  body(&client, &driver, &tree, child, siblingKey, UnsafePointer(sibling), &checks)

  var holds = true
  var stray = false
  driver.drain { _ in stray = true }
  if stray {
    checks.expect(false, "the driver's handles held a final object reference")
    holds = false
  }
  _ = tree.detach(client.member)
  _ = tree.detach(siblingKey)
  if !destroyGpuObject(process) {
    checks.expect(false, "the client process object had an unaccounted reference")
    holds = false
  }
  if !destroyGpuObject(sibling) {
    checks.expect(false, "the sibling process object had an unaccounted reference")
    holds = false
  }
  return holds
}

// MARK: gpu.memory-charging

/// The finite memory-charging sequence: handles name owners rather than
/// rights, every allocation is charged at most once, system and device-local
/// memory both accumulate at ancestors, object and byte limits refuse whole,
/// closing the driver's handle does not retire memory, only drained mappings
/// uncharge, and a second release neither asks nor accounts again.
private func gpuMemoryCharging(
  _ client: inout ProcessExecution, _ driver: inout HandleTable, _ tree: inout JobTree,
  _ child: JobKey, _ sibling: ProcessKey, _ siblingHeader: UnsafePointer<ObjectHeader>,
  _ checks: inout HostedGpuChecks
) -> Bool {
  guard let name = installedGpuHandle(driver.install(client.header, rights: 0)),
    let wrong = installedGpuHandle(driver.install(siblingHeader, rights: 0x300)),
    var system = GpuAllocation(id: 7, bytes: 4_096, backing: .system),
    var local = GpuAllocation(id: 8, bytes: 8_192, backing: .deviceLocal),
    var extra = GpuAllocation(id: 9, bytes: 1, backing: .deviceLocal)
  else {
    checks.expect(false, "the driver's handles and allocations could not be installed")
    return false
  }

  var retired = false
  let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in retired = true }
  var gpu = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
  checks.expect(
    tree.resizeFootprint(client.member, to: 2_048), "the client holds private memory")
  checks.expect(
    tree.resizeFootprint(sibling, to: 8_192), "a sibling holds private memory")

  checks.expect(
    !gpu.charge(
      &system, client: client, name: wrong, driver: driver.reader, nonGpu: 2_048,
      tree: tree, retire: retire),
    "a handle to another process does not charge the client")
  checks.expect(
    tree.usage(child)?.footprint == 2_048, "a refused charge changes no footprint")

  checks.expect(
    gpu.charge(
      &system, client: client, name: name, driver: driver.reader, nonGpu: 2_048,
      tree: tree, retire: retire),
    "a handle with no rights charges system GPU memory to the client")
  checks.expect(
    !gpu.charge(
      &system, client: client, name: name, driver: driver.reader, nonGpu: 2_048,
      tree: tree, retire: retire),
    "one allocation alias is charged once")
  checks.expect(
    !gpu.charge(
      &local, client: client, name: name, driver: driver.reader, nonGpu: 2_048,
      tree: tree, retire: retire),
    "a charge that would pass an ancestor's limit is refused")
  checks.expect(gpu.used == 4_096 && gpu.count == 1, "the ledger holds exactly one charge")
  checks.expect(
    tree.usage(child)?.footprint == 6_144,
    "the client's job carries private plus GPU memory")
  checks.expect(
    tree.usage(tree.root)?.footprint == 14_336,
    "the root job carries every descendant's memory")

  checks.expect(tree.resizeFootprint(sibling, to: 0), "the sibling gives its memory back")
  checks.expect(
    gpu.charge(
      &local, client: client, name: name, driver: driver.reader, nonGpu: 2_048,
      tree: tree, retire: retire),
    "device-local memory is charged like system memory")
  checks.expect(
    !gpu.charge(
      &extra, client: client, name: name, driver: driver.reader, nonGpu: 2_048,
      tree: tree, retire: retire),
    "the ledger's object limit holds")
  checks.expect(
    system.chargedProcess == client.member, "the allocation names who paid for it")

  checks.expect(driver.close(name, retire: retire), "the driver closes its process handle")
  checks.expect(
    !gpu.release(&system, nonGpu: 2_048, tree: tree, isRetired: { _ in false }),
    "memory with live references stays charged")
  checks.expect(
    tree.usage(child)?.footprint == 14_336, "an undrained release changes nothing")
  checks.expect(
    tree.resizeFootprint(client.member, to: 15_360),
    "the client's private memory grows meanwhile")
  checks.expect(
    gpu.release(&system, nonGpu: 3_072, tree: tree, isRetired: { $0 == 7 }),
    "drained memory is uncharged")

  var asked = false
  checks.expect(
    !gpu.release(
      &system, nonGpu: 3_072, tree: tree,
      isRetired: { _ in
        asked = true
        return true
      }) && !asked,
    "one allocation alias is uncharged once")
  checks.expect(
    tree.usage(child)?.footprint == 11_264,
    "uncharging keeps the private memory's charge")
  checks.expect(
    gpu.release(&local, nonGpu: 3_072, tree: tree, isRetired: { $0 == 8 }),
    "the device-local allocation is uncharged")
  checks.expect(
    tree.usage(tree.root)?.footprint == 3_072 && gpu.used == 0,
    "every GPU charge is gone from every ancestor")
  checks.expect(driver.close(wrong, retire: retire), "the driver closes the sibling handle")
  checks.expect(!retired, "no process object was retired under a live process")
  return true
}

/// `gpu.memory-charging`: memory charging and aliasing through the
/// production TarwinGPU ledger and TarwinObject accounting hierarchy on the
/// hosted machine's CPU.
func makeGpuMemoryChargingCase() -> HostedCase {
  HostedCase(
    key: "gpu.memory-charging", suite: HostedSuiteName.gpu,
    title: "memory charging and aliasing"
  ) { context in
    guard let result = context.onCPU(0, {
      var checks = HostedGpuChecks()
      var completed = false
      let fixtureHolds = withHostedGpuAccounting(
        { client, driver, tree, child, sibling, siblingHeader, checks in
          completed = gpuMemoryCharging(
            &client, &driver, &tree, child, sibling, siblingHeader, &checks)
        }, checks: &checks)
      return (completed, fixtureHolds, checks.failureCount, checks.failures)
    }) else {
      return .notVerified("the hosted machine refused the GPU case CPU")
    }
    let (completed, fixtureHolds, failureCount, failures) = result
    let machineFaults = context.machine.frameFaultCount
    let outcome: String
    if completed {
      outcome = failureCount == 0 && fixtureHolds && machineFaults == 0
        ? "completed-passed" : "completed-failed"
    } else {
      outcome = failureCount == 0 && machineFaults == 0 ? "incomplete" : "failed-incomplete"
    }
    var rows = ["gpu-behavior\tmemory-charging-and-aliasing\t\(outcome)"]
      + failures.map { "gpu-observation\t" + $0 }
    if machineFaults != 0 {
      rows.append("gpu-observation\tmachine-frame-faults-\(machineFaults)")
    }
    return outcome == "completed-passed"
      ? .passed("the production GPU charging behavior held on the hosted CPU", rows: rows)
      : .failed("the production GPU charging behavior did not complete exactly", rows: rows)
  }
}
