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

  func stop(refusing: Set<UInt64> = []) -> SoftRebootJobStop<Scheduler> {
    SoftRebootJobStop(
      jobs: jobs, threads: threads, root: 1, scheduler: Scheduler(refuses: refusing))!
  }

  /// A system call by `thread`: whether it ran user code again afterwards.
  func call(_ thread: UInt64) -> Bool {
    guard threads.pointee.enterKernel(thread, in: jobs.pointee) else { return false }
    return threads.pointee.returnToUser(thread, in: jobs.pointee) == .resumed
  }

  func location(_ thread: UInt64) -> JobThreadLocation? { threads.pointee.location(of: thread) }
}

/// The scheduler of a resume: it takes back every thread but the ones it
/// `refuses`, and notes each it took.
private struct Scheduler: SoftRebootThreadRelease {
  var refuses: Set<UInt64> = []
  var released: [UInt64] = []
  mutating func releaseStop(thread: UInt64) -> Bool {
    guard !refuses.contains(thread) else { return false }
    released.append(thread)
    return true
  }
}

/// The model platform of the sequence with the kernel's process stop in it.
private struct KernelPlatform: SoftRebootPlatform, ~Copyable {
  var model: ModelRebootPlatform
  var processes: SoftRebootJobStop<Scheduler>
  let kernel: Kernel
  /// Whether the DeviceKit manager's driver host could still run while it
  /// was asked to quiesce devices.
  var driverHostRanDuringQuiesce = false
  var stoppedWhenInterruptsWereMasked = false
  var threadsOnParkedCPUs: [UInt64] = []

  func now() -> UInt64 { model.now() }
  mutating func deliverTermination(deadline: UInt64) { model.deliverTermination(deadline: deadline) }
  func applicationsPending() -> Bool { model.applicationsPending() }
  mutating func waitForApplications(until deadline: UInt64) {
    model.waitForApplications(until: deadline)
  }
  mutating func loadBootSet(slot: BootSlot) -> BootSetObjects? { model.loadBootSet(slot: slot) }
  mutating func admitKernelImage(
    bootSet: BootSetObjects, train: TarwinTrainVersion,
    signed: (_ kernel: UnsafeRawBufferPointer) -> Bool
  ) -> Bool { model.admitKernelImage(bootSet: bootSet, train: train, signed: signed) }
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
  mutating func parkSecondaryCPUs() -> Bool {
    // A parked CPU's thread came into the kernel, where the stop holds it.
    for thread in threadsOnParkedCPUs { _ = kernel.call(thread) }
    return model.parkSecondaryCPUs()
  }
  mutating func prepareHandoff(bootSet: UnsafeRawBufferPointer, options: UInt64) -> SoftRebootHandoff? {
    model.prepareHandoff(bootSet: bootSet, options: options)
  }
  mutating func enterKernel(blockAddress: UInt64, quiesceStarted: UInt64) {
    model.enterKernel(blockAddress: blockAddress, quiesceStarted: quiesceStarted)
  }
  mutating func releaseSecondaryCPUs() { model.releaseSecondaryCPUs() }
  mutating func unmaskInterrupts() { model.unmaskInterrupts() }
  mutating func resumeProcesses() -> Bool { processes.resumeProcesses() }
  mutating func resumeDevices() -> Bool {
    // The DeviceKit manager's driver host answers only if it runs again.
    kernel.call(30) && model.resumeDevices()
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

    let resume = stop.resume()
    #expect(resume == .running(released: 3))
    #expect(stop.scheduler.released.sorted() == [10, 30, 41])
    let observed4 = stop.stopped
    #expect(!observed4)
    for (thread, _) in Kernel.all { #expect(kernel.call(thread)) }
    // Nothing is left to release.
    let observed5 = stop.resume()
    #expect(observed5 == .running(released: 0))
  }

  @Test func aThreadTheSchedulerDidNotTakeBackIsReleasedByAskingAgain() {
    let kernel = Kernel()
    var stop = kernel.stop(refusing: [40])
    stop.stopProcesses()
    for thread in [UInt64(20), 40] { #expect(!kernel.call(thread)) }

    let observed6 = stop.resume()
    #expect(observed6 == .pending(released: 1, unreleased: 1))
    #expect(kernel.location(40) == .stoppedAtUserReturn)
    #expect(kernel.location(20) == .outsideKernel)
    stop.scheduler.refuses = []
    let observed7 = stop.resume()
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
    let observed9 = stop.resume()
    #expect(observed9 == .heldByAnother)
    let observed10 = stop.stopped
    #expect(observed10)
    #expect(kernel.location(40) == .stoppedAtUserReturn)
  }

  @Test func aResumeWithoutAStopChangesNothing() {
    let kernel = Kernel()
    var stop = kernel.stop()
    let observed11 = stop.resume()
    #expect(observed11 == .running(released: 0))
    #expect(kernel.call(40))
  }

  @Test func aJobTheTreeDoesNotHoldIsNotARoot() {
    let kernel = Kernel()
    let made =
      SoftRebootJobStop(
        jobs: kernel.jobs, threads: kernel.threads, root: 9, scheduler: Scheduler()) != nil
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

  /// UP-048: the sequence itself lets processes run again, and the devices'
  /// manager with them, before it asks for the reboot through firmware.
  @Test func aSoftRebootThatFailsAfterTheStopLetsProcessesRunForTheShutdown() {
    let world = RebootWorld()
    let kernel = Kernel()
    var slots = world.slots
    var model = world.platform
    model.failPark = true
    var platform = KernelPlatform(model: model, processes: kernel.stop(), kernel: kernel)
    platform.threadsOnParkedCPUs = [20, 30]
    let outcome = softReboot(
      manifest: world.fixture.decoded, path: world.path, target: .b,
      running: world.fixture.running, carried: carriedBootInfo(world.fixture.running.train),
      terminationBudget: world.budget, authority: world.authority, slots: &slots,
      platform: &platform)
    #expect(outcome == .fullRebootRequired(.parking))
    let observed15 = platform.processes.stopped
    #expect(!observed15)
    let released = platform.processes.scheduler.released
    #expect(released.sorted() == [20, 30])
    for (thread, _) in Kernel.all { #expect(kernel.call(thread)) }
  }

  @Test func aThreadTheSchedulerKeepsStoppedMakesTheFailureAResetOfTheMachine() {
    let world = RebootWorld()
    let kernel = Kernel()
    var slots = world.slots
    var model = world.platform
    model.failPlacement = true
    var platform = KernelPlatform(
      model: model, processes: kernel.stop(refusing: [30]), kernel: kernel)
    platform.threadsOnParkedCPUs = [30]
    let outcome = softReboot(
      manifest: world.fixture.decoded, path: world.path, target: .b,
      running: world.fixture.running, carried: carriedBootInfo(world.fixture.running.train),
      terminationBudget: world.budget, authority: world.authority, slots: &slots,
      platform: &platform)
    // The driver host stays stopped: it was in the kernel when the stop
    // came, the scheduler does not take it back, and devices stay down.
    #expect(outcome == .resetRequired(.placement))
  }
}
