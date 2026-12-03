import Foundation
import TVMM
import TarwinHV
import TarwinObject
import Testing

// tvmm's machine owner with one thread per vCPU, against the kernel's own
// call path: who gets to run, who sleeps where, and how a machine ends.

private final class ConditionLane: TvmmMachineLane {
  private let condition = NSCondition()
  func serialized<T>(_ body: () -> T) -> T {
    condition.lock()
    defer { condition.unlock() }
    return body()
  }
  func sleep() { condition.wait() }
  func wakeAll() { condition.broadcast() }
}

private var hvc: ExitRecord {
  ExitRecord(
  reason: .hypercall, address: 0, width: 0, write: false, data: 0, registerIndex: 0,
    hypercall: HypercallInfo(kind: .hvc, immediate: 0, aarch32: false))
}
private var idle: ExitRecord {
  ExitRecord(
    reason: .wait, address: 0, width: 0, write: false, data: 0, registerIndex: 0)
}

private let cpuOn: UInt64 = 0xc400_0003
private let systemOff: UInt64 = 0x8400_0008
private let entry: UInt64 = 0x4000_0000

/// A machine of `count` arm64 vCPUs, each made and run by its own thread:
/// CPU 0 is the boot CPU, powered on at `entry` with x0 = `context`; the
/// rest are present and powered off.
private final class ThreadedMachine: @unchecked Sendable {
  let kernel = HostedKernel(handles: 512)
  let machine: TvmmNativeMachine
  let count: Int
  private let go = DispatchSemaphore(value: 0)
  private let done = DispatchSemaphore(value: 0)
  private let resultLock = NSLock()
  private var results: [TvmmCpuEnd?]

  init?(count: Int, context: UInt64) {
    self.count = count
    results = [TvmmCpuEnd?](repeating: nil, count: count)
    kernel.world.hostCpuCount = UInt64(count)
    kernel.world.threadIdentity = {
      UInt64(UInt(bitPattern: ObjectIdentifier(Thread.current).hashValue))
    }
    let hypervisor = TvmmNativeHypervisor(gate: kernel)
    guard
      let geometry = MachineCpuGeometry(sockets: 1, coresPerSocket: count, threadsPerCore: 1),
      let topology = MachineCpuTopology(
        architecture: .aarch64, hostCount: count, hostGeometry: geometry,
        hostCommonFeatures: 0xff, geometry: geometry, bootCount: 1, selectedFeatures: 0xff),
      case .success(let vm) = hypervisor.createMachine(
        TvmmMachineConfiguration(architecture: .aarch64, addressBits: 40, cpuFeatures: 0))
    else { return nil }
    machine = TvmmNativeMachine(
      hypervisor: hypervisor, handle: vm, topology: topology, lane: ConditionLane())

    // Each thread makes its own vCPU, in index order, then waits to run it.
    let made = DispatchSemaphore(value: 0)
    for index in 0..<count {
      let thread = Thread { [self] in
        let created: Bool
        if case .success = machine.makeCpu(index: index) { created = true } else { created = false }
        made.signal()
        guard created else { return }
        go.wait()
        let end = machine.runCpu(index: index)
        resultLock.lock()
        results[index] = end
        resultLock.unlock()
        done.signal()
      }
      thread.stackSize = 256 << 10
      thread.start()
      made.wait()
    }
    let ram = GuestAperture(base: entry, length: 0x200_0000)
    guard let boot = machine.bootCpus(),
      let bridge = VirtioPCIBridge(aperture: GuestAperture(base: 0xc000_0000, length: 1 << 24)),
      let runtime = TvmmMachineRuntime(
        topology: topology, ram: ram, ecam: GuestAperture(base: 0x1000_0000, length: 1 << 20),
        pciMemory: GuestAperture(base: 0xc000_0000, length: 1 << 24),
        executable: [ram], bridge: bridge, bootCpus: boot),
      machine.attach(runtime), boot[0].start(entry: entry, context: context)
    else {
      machine.stop()
      for _ in 0..<count { go.signal() }
      return nil
    }
  }

  func start() { for _ in 0..<count { go.signal() } }

  /// Every vCPU thread's end, nil if one has not returned in time.
  func join() -> [TvmmCpuEnd]? {
    for _ in 0..<count {
      guard done.wait(timeout: .now() + 60) == .success else { return nil }
    }
    resultLock.lock()
    defer { resultLock.unlock() }
    return results.compactMap { $0 }
  }

  func kernelState<T>(_ body: (HostedWorld) -> T) -> T {
    kernel.world.lock.lock()
    defer { kernel.world.lock.unlock() }
    return body(kernel.world)
  }

  func waitUntil(_ condition: (HostedWorld) -> Bool) -> Bool {
    let deadline = ContinuousClock.now + .seconds(60)
    while ContinuousClock.now < deadline {
      if kernelState(condition) { return true }
      Thread.sleep(forTimeInterval: 0.001)
    }
    return false
  }
}

@Test func aSecondaryRunsOnceTheGuestPowersItOnAndAStopReturnsEveryIdleCpu() throws {
  let rig = try #require(ThreadedMachine(count: 2, context: cpuOn))
  let boot = try #require(rig.machine.bootCpus())
  // CPU 0: CPU_ON(cpu 1, entry + 0x1000, context 7), then idle.
  #expect(boot[0].writeIntegerRegister(1, value: 0x100))
  #expect(boot[0].writeIntegerRegister(2, value: entry + 0x1000))
  #expect(boot[0].writeIntegerRegister(3, value: 7))
  rig.kernelState {
    $0.cpus[0].script = [hvc, idle]
    $0.cpus[1].script = [idle]
  }
  rig.start()

  // Both guests idle: both threads are asleep in the kernel.
  #expect(rig.waitUntil { $0.sleeps == 2 })
  let (secondaryPc, secondaryArgument, entries) = rig.kernelState {
    ($0.cpus[1].pc, $0.cpus[1].integers()[0], $0.cpus.map(\.entries))
  }
  #expect(secondaryPc == entry + 0x1000 && secondaryArgument == 7)
  #expect(entries == [2, 1])
  #expect(rig.machine.ended == nil)

  #expect(rig.machine.stop() == .stopped)
  #expect(rig.join() == [.machine(.stopped), .machine(.stopped)])
  // Stopping did not run either guest again.
  #expect(rig.kernelState { $0.cpus.map(\.entries) } == [2, 1])
  // Ended is final: the machine cannot be run or grown again.
  #expect(rig.machine.stop() == .stopped)
}

@Test func aGuestShutdownOnOneCpuKicksTheOthersOutOfTheGuest() throws {
  let rig = try #require(ThreadedMachine(count: 3, context: cpuOn))
  let boot = try #require(rig.machine.bootCpus())
  // CPU 0 powers CPU 1 on with SYSTEM_OFF as its first call, then computes
  // without ever exiting. CPU 2 is never powered on.
  #expect(boot[0].writeIntegerRegister(1, value: 0x100))
  #expect(boot[0].writeIntegerRegister(2, value: entry + 0x1000))
  #expect(boot[0].writeIntegerRegister(3, value: systemOff))
  rig.kernelState {
    $0.cpus[0].script = [hvc]
    $0.cpus[0].computesWhenScriptEnds = true
    $0.cpus[1].script = [hvc]
  }
  rig.start()
  #expect(rig.join() == [.machine(.shutdown), .machine(.shutdown), .machine(.shutdown)])
  #expect(rig.machine.ended == .shutdown)
  #expect(rig.kernelState { $0.cpus.map(\.entries) } == [2, 1, 0])
}

@Test func aFailingRunEndsTheMachineForEveryCpu() throws {
  let rig = try #require(ThreadedMachine(count: 2, context: cpuOn))
  let boot = try #require(rig.machine.bootCpus())
  #expect(boot[0].writeIntegerRegister(1, value: 0x100))
  #expect(boot[0].writeIntegerRegister(2, value: entry + 0x1000))
  // CPU 1 leaves a read unanswered: the kernel refuses its next run. CPU 0
  // is idle by then.
  rig.kernelState {
    $0.cpus[0].script = [hvc, idle]
    $0.cpus[1].script = [
      ExitRecord(
        reason: .mmio, address: 0x7000_0000, width: 4, write: false, data: 0, registerIndex: 3)
    ]
  }
  rig.start()
  let ends = try #require(rig.join())
  // An access outside every device is the machine's fault, whichever CPU
  // reports first; both threads agree on it.
  #expect(ends.count == 2 && ends[0] == ends[1])
  if case .machine(.stopped) = ends[0] { Issue.record("no fault reported") }
  #expect(rig.machine.ended != nil)
}

@Test func exitCostDoesNotGrowWithTheNumberOfSleepingCpus() throws {
  // One busy vCPU taking hypercall exits, alone and beside 63 powered-off
  // siblings whose threads sleep on the lane.
  func measure(count: Int, exits: Int) throws -> Duration {
    let rig = try #require(ThreadedMachine(count: count, context: 0x8400_ffff))
    rig.kernelState {
      $0.cpus[0].script = [ExitRecord](repeating: hvc, count: exits)
      $0.cpus[0].computesWhenScriptEnds = true
    }
    let clock = ContinuousClock()
    let begin = clock.now
    rig.start()
    #expect(rig.waitUntil { $0.cpus[0].entries == exits + 1 })
    let elapsed = clock.now - begin
    #expect(rig.machine.stop() == .stopped)
    #expect(rig.join()?.count == count)
    return elapsed
  }
  let exits = 100_000
  let alone = try measure(count: 1, exits: exits)
  let crowded = try measure(count: 64, exits: exits)
  #expect(crowded < alone * 3 + .milliseconds(200))
  #expect(crowded < .seconds(30))
}
