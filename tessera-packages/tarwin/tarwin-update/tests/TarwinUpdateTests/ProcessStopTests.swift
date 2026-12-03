import TarwinBoot
import TarwinTaskCore
import TarwinUpdate
import TarwinUpdateProcesses
import Testing

// §29.3 step 3, "the kernel stops every process", against the kernel's real
// job tree and its stop-at-user-return rule.

private func policy() -> JobPolicy {
  JobPolicy(
    memoryLimit: 1 << 30, jetsamBand: 3, qosCeiling: 5, cpuLimitPpb: 1_000_000_000,
    cpuWindowNS: 1_000, ioCeiling: 5, maximumProcesses: 64, maximumThreadsPerProcess: 64,
    maximumHandlesPerProcess: 64, entitlementCeiling: .max, killOnClose: false,
    realtimeLimitPpb: .max)!
}

/// The kernel's job tree and thread stops at addresses that do not move:
/// a root job (1), system services (2) with a driver host below (3), and
/// applications (4).
private final class Kernel {
  let jobSlots = UnsafeMutableBufferPointer<JobSlot>.allocate(capacity: 16)
  let threadSlots = UnsafeMutableBufferPointer<JobFreezeSlot>.allocate(capacity: 16)
  let jobs = UnsafeMutablePointer<JobTable>.allocate(capacity: 1)
  let threads = UnsafeMutablePointer<JobFreezeController>.allocate(capacity: 1)
  static let all: [(thread: UInt64, job: UInt64)] = [(10, 1), (20, 2), (30, 3), (40, 4), (41, 4)]

  init() {
    jobSlots.initialize(repeating: JobSlot())
    threadSlots.initialize(repeating: JobFreezeSlot())
    jobs.initialize(to: JobTable(storage: jobSlots))
    threads.initialize(to: JobFreezeController(storage: threadSlots))
    precondition(jobs.pointee.createRoot(id: 1, policy: policy()))
    for (job, parent) in [(UInt64(2), UInt64(1)), (3, 2), (4, 1)] {
      precondition(jobs.pointee.createJob(parent: parent, id: job, policy: policy()))
    }
    for (thread, job) in Self.all {
      precondition(threads.pointee.addThread(thread, to: job, in: jobs.pointee))
    }
  }

  deinit {
    threads.deinitialize(count: 1)
    jobs.deinitialize(count: 1)
    threads.deallocate()
    jobs.deallocate()
    jobSlots.deallocate()
    threadSlots.deallocate()
  }

  func stop() -> SoftRebootJobStop { SoftRebootJobStop(jobs: jobs, threads: threads, root: 1)! }

  /// A system call by `thread`: whether it ran user code again afterwards.
  func call(_ thread: UInt64) -> Bool {
    guard threads.pointee.enterKernel(thread, in: jobs.pointee) else { return false }
    return threads.pointee.returnToUser(thread, in: jobs.pointee) == .resumed
  }

  func location(_ thread: UInt64) -> JobThreadLocation? { threads.pointee.location(of: thread) }
}

/// The model platform of the sequence with the kernel's process stop in it.
private struct KernelPlatform: SoftRebootPlatform, ~Copyable {
  var model: ModelRebootPlatform
  var processes: SoftRebootJobStop
  let kernel: Kernel
  /// Whether the DeviceKit manager's driver host could still run while it
  /// was asked to quiesce devices.
  var driverHostRanDuringQuiesce = false
  var stoppedWhenInterruptsWereMasked = false

  func now() -> UInt64 { model.now() }
  mutating func deliverTermination(deadline: UInt64) { model.deliverTermination(deadline: deadline) }
  func applicationsPending() -> Bool { model.applicationsPending() }
  mutating func waitForApplications(until deadline: UInt64) {
    model.waitForApplications(until: deadline)
  }
  mutating func loadBootSet(slot: BootSlot) -> BootSetObjects? { model.loadBootSet(slot: slot) }
  mutating func unloadBootSet() { model.unloadBootSet() }
  mutating func extendPCR12(bootSet: UnsafeRawBufferPointer, digest: Digest256) -> Bool {
    model.extendPCR12(bootSet: bootSet, digest: digest)
  }
  mutating func quiesceDevices() -> Bool {
    driverHostRanDuringQuiesce = kernel.call(30)
    return model.quiesceDevices()
  }
  mutating func stopProcesses() { processes.stopProcesses() }
  mutating func maskInterrupts() {
    stoppedWhenInterruptsWereMasked = processes.stopped
    model.maskInterrupts()
  }
  mutating func parkSecondaryCPUs() -> Bool { model.parkSecondaryCPUs() }
  mutating func prepareHandoff(bootSet: UnsafeRawBufferPointer) -> SoftRebootHandoff? {
    model.prepareHandoff(bootSet: bootSet)
  }
  mutating func enterKernel(blockAddress: UInt64, quiesceStarted: UInt64) {
    model.enterKernel(blockAddress: blockAddress, quiesceStarted: quiesceStarted)
  }
}

@Suite struct ProcessStopTests {
  @Test func noThreadOfAnyJobRunsUserCodeAfterTheStop() {
    let kernel = Kernel()
    var stop = kernel.stop()
    let observed1 = stop.stopped
    #expect(!observed1)
    for (thread, _) in Kernel.all { #expect(kernel.call(thread)) }

    stop.stopProcesses()
    let observed2 = stop.stopped
    #expect(observed2)
    for (thread, _) in Kernel.all {
      #expect(!kernel.call(thread))
      #expect(kernel.location(thread) == .stoppedAtUserReturn)
    }
  }

  @Test func aThreadCreatedAfterTheStopNeverReachesUserCode() {
    let kernel = Kernel()
    var stop = kernel.stop()
    stop.stopProcesses()
    let added = kernel.threads.pointee.addThread(50, to: 4, in: kernel.jobs.pointee)
    #expect(added)
    // Its first entry to user space is a return to it.
    let first = kernel.threads.pointee.returnToUser(50, in: kernel.jobs.pointee)
    #expect(first == .stoppedByFreeze)
  }

  @Test func thawingAJobBelowTheRootReleasesNothing() {
    let kernel = Kernel()
    var stop = kernel.stop()
    stop.stopProcesses()
    #expect(!kernel.call(40))
    let thawed = kernel.threads.pointee.thaw(4, in: &kernel.jobs.pointee) { _ in true }
    #expect(thawed == .complete(released: 0))
    #expect(kernel.location(40) == .stoppedAtUserReturn)
    #expect(!kernel.call(41))
    let observed3 = stop.stopped
    #expect(observed3)
  }

  @Test func aResumeReleasesEveryStoppedThreadAndProcessesRunAgain() {
    let kernel = Kernel()
    var stop = kernel.stop()
    stop.stopProcesses()
    for thread in [UInt64(10), 30, 41] { #expect(!kernel.call(thread)) }

    var released: [UInt64] = []
    let resume = stop.resumeProcesses {
      released.append($0)
      return true
    }
    #expect(resume == .running(released: 3))
    #expect(released.sorted() == [10, 30, 41])
    let observed4 = stop.stopped
    #expect(!observed4)
    for (thread, _) in Kernel.all { #expect(kernel.call(thread)) }
    // Nothing is left to release.
    let observed5 = stop.resumeProcesses { _ in true }
    #expect(observed5 == .running(released: 0))
  }

  @Test func aThreadTheSchedulerDidNotTakeBackIsReleasedByAskingAgain() {
    let kernel = Kernel()
    var stop = kernel.stop()
    stop.stopProcesses()
    for thread in [UInt64(20), 40] { #expect(!kernel.call(thread)) }

    let observed6 = stop.resumeProcesses { $0 != 40 }
    #expect(observed6 == .pending(released: 1, unreleased: 1))
    #expect(kernel.location(40) == .stoppedAtUserReturn)
    #expect(kernel.location(20) == .outsideKernel)
    let observed7 = stop.resumeProcesses { _ in true }
    #expect(observed7 == .running(released: 1))
    #expect(kernel.call(40))
  }

  @Test func aRootJobFrozenByAnotherStaysFrozen() {
    let kernel = Kernel()
    let frozen = kernel.threads.pointee.freeze(1, in: &kernel.jobs.pointee)
    #expect(frozen)
    var stop = kernel.stop()
    let observed8 = stop.stopped
    #expect(observed8)
    stop.stopProcesses()
    #expect(!kernel.call(40))
    let observed9 = stop.resumeProcesses { _ in true }
    #expect(observed9 == .heldByAnother)
    let observed10 = stop.stopped
    #expect(observed10)
    #expect(kernel.location(40) == .stoppedAtUserReturn)
  }

  @Test func aResumeWithoutAStopChangesNothing() {
    let kernel = Kernel()
    var stop = kernel.stop()
    let observed11 = stop.resumeProcesses { _ in true }
    #expect(observed11 == .running(released: 0))
    #expect(kernel.call(40))
  }

  @Test func aJobTheTreeDoesNotHoldIsNotARoot() {
    let kernel = Kernel()
    let made = SoftRebootJobStop(jobs: kernel.jobs, threads: kernel.threads, root: 9) != nil
    #expect(!made)
  }

  @Test func theSequenceStopsProcessesAfterDevicesAndBeforeInterruptsAreMasked() {
    let world = RebootWorld()
    let kernel = Kernel()
    var slots = world.slots
    var platform = KernelPlatform(model: world.platform, processes: kernel.stop(), kernel: kernel)
    let outcome = softReboot(
      manifest: world.fixture.decoded, path: world.path, target: .b,
      running: world.fixture.running, carried: carriedBootInfo(world.fixture.running.train),
      terminationBudget: world.budget, authority: world.authority, slots: &slots,
      platform: &platform)
    #expect(outcome == .entered)
    // The drivers' processes answered the quiesce; then nothing ran.
    let observed12 = platform.driverHostRanDuringQuiesce
    #expect(observed12)
    let observed13 = platform.stoppedWhenInterruptsWereMasked
    #expect(observed13)
    for (thread, _) in Kernel.all { #expect(!kernel.call(thread)) }
  }

  @Test func aSoftRebootThatEndsBeforeStepThreeLeavesProcessesRunning() {
    let world = RebootWorld()
    let kernel = Kernel()
    var slots = world.slots
    var model = world.platform
    model.failQuiesce = true
    var platform = KernelPlatform(model: model, processes: kernel.stop(), kernel: kernel)
    let outcome = softReboot(
      manifest: world.fixture.decoded, path: world.path, target: .b,
      running: world.fixture.running, carried: carriedBootInfo(world.fixture.running.train),
      terminationBudget: world.budget, authority: world.authority, slots: &slots,
      platform: &platform)
    #expect(outcome == .fullRebootRequired(.quiesce))
    let observed14 = platform.processes.stopped
    #expect(!observed14)
    for (thread, _) in Kernel.all { #expect(kernel.call(thread)) }
  }

  @Test func aSoftRebootThatFailsAfterTheStopCanLetProcessesShutDown() {
    let world = RebootWorld()
    let kernel = Kernel()
    var slots = world.slots
    var model = world.platform
    model.failPark = true
    var platform = KernelPlatform(model: model, processes: kernel.stop(), kernel: kernel)
    let outcome = softReboot(
      manifest: world.fixture.decoded, path: world.path, target: .b,
      running: world.fixture.running, carried: carriedBootInfo(world.fixture.running.train),
      terminationBudget: world.budget, authority: world.authority, slots: &slots,
      platform: &platform)
    #expect(outcome == .fullRebootRequired(.parking))
    let observed15 = platform.processes.stopped
    #expect(observed15)
    #expect(!kernel.call(20))
    let observed16 = platform.processes.resumeProcesses { _ in true }
    #expect(observed16 == .running(released: 1))
    for (thread, _) in Kernel.all { #expect(kernel.call(thread)) }
  }
}
