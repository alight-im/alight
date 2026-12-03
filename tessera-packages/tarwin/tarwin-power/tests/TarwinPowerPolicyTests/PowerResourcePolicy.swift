import TarwinABI
import TarwinIPC
import TarwinIPCObservers
import TarwinObject
import TarwinPower
import TarwinPowerPolicy
import TarwinSyscall
import TarwinTime
import XCTest

// The Power resource's policy (Tarwin §9.4, §10.5 rule 2) against the real
// polling directory of tarwin-ipc and the real sleep and shutdown
// controllers.

private struct NoWork: PortRingWork {
  mutating func capture(
    process: UInt64, port: UInt64, record: borrowing RingRecord,
    table: inout HandleTable, at now: UInt64, queue: inout CompletionPort
  ) -> Bool { true }
  mutating func portEvent(_ event: PortQueueEvent) {}
  mutating func wakeOne(port: UInt64) {}
  mutating func scheduleCancel(port: UInt64, source: UInt64, operation: PortOperation) {}
}

/// The polling directory alone: ports are enrolled by number and no turn
/// finds a live port, which is all the grant and revocation paths need.
private final class Poller: RingPollMachine {
  let processSlots: UnsafeMutableBufferPointer<RingPollProcessSlot>
  let portSlots: UnsafeMutableBufferPointer<RingPollPortSlot>
  let cpus: UnsafeMutableBufferPointer<Int32>
  var directory: RingPollDirectory

  init(cpus count: Int) {
    processSlots = .allocate(capacity: 16)
    portSlots = .allocate(capacity: 16)
    cpus = .allocate(capacity: count)
    processSlots.initialize(repeating: RingPollProcessSlot())
    portSlots.initialize(repeating: RingPollPortSlot())
    cpus.initialize(repeating: 0)
    directory = RingPollDirectory(processes: processSlots, ports: portSlots, cpus: cpus)!
  }
  deinit {
    processSlots.deallocate()
    portSlots.deallocate()
    cpus.deallocate()
  }
  func withDirectory<R>(_ body: (inout RingPollDirectory) -> R) -> R { body(&directory) }
  func withPolledPort(
    _ port: UInt64, process: UInt64,
    _ body: (inout PortObject, inout HandleTable, inout NoWork, UInt64) -> RingPollTurn
  ) -> RingPollTurn? { nil }
}

/// Wakes by its own timer as soon as the boot CPU parks.
private struct Board: SuspendPlatform {
  let gate: UnsafeMutablePointer<WakeGate>
  var down: [Int] = []
  var parks = 0
  var stuck = false
  mutating func bootNow() -> UInt64 { 1_000 }
  mutating func armWakeSources(_ mode: SleepMode, token: UInt64) -> Bool { true }
  mutating func suspendDevice(_ node: Int) -> Bool {
    down.append(node)
    return true
  }
  mutating func resumeDevice(_ node: Int) -> Bool {
    guard !stuck else { return false }
    down.removeAll { $0 == node }
    return true
  }
  mutating func disarmAndDrain(token: UInt64) -> Bool { true }
  mutating func parkSecondaryCPUs(_ mode: SleepMode, token: UInt64) -> Bool { true }
  mutating func prepareMemorySelfRefresh() -> Bool { true }
  mutating func parkBootCPU(_ mode: SleepMode, token: UInt64, wake: TimerWakePlan) {
    parks += 1
    _ = gate.pointee.signal(token, cause: .timer) {}
  }
  mutating func finishMemorySelfRefresh() {}
  mutating func resumeSecondaryCPUs() {}
}

/// Everything one machine pins: the resource directory with its Power
/// resource, the policy, a two-device power plane and its controllers.
private final class Machine {
  let cpuCount: Int
  let resourceSlots = UnsafeMutableBufferPointer<ResourceSlot>.allocate(
    capacity: TarwinResourceKind.kindCount)
  let allowanceSlots: UnsafeMutableBufferPointer<PollingAllowanceSlot>
  let buckets: UnsafeMutableBufferPointer<Int32>
  let policy = UnsafeMutablePointer<PowerResourcePolicy>.allocate(capacity: 1)
  let gate = UnsafeMutablePointer<WakeGate>.allocate(capacity: 1)
  let edges = UnsafeMutableBufferPointer<PowerEdge>.allocate(capacity: 1)
  let scratch = UnsafeMutableBufferPointer<Int>.allocate(capacity: 5)
  let sleepOrder = UnsafeMutableBufferPointer<Int>.allocate(capacity: 2)
  let offOrder = UnsafeMutableBufferPointer<Int>.allocate(capacity: 2)
  let alarmSlots = UnsafeMutableBufferPointer<WakeAlarmSlot>.allocate(capacity: 4)
  let lockSlots = UnsafeMutableBufferPointer<WakeLockSlot>.allocate(capacity: 4)
  let lockBuckets = UnsafeMutableBufferPointer<Int>.allocate(capacity: 4)
  let source = KoidSource()
  var directory: ResourceDirectory
  let power: ObjectHeader
  let network: ObjectHeader
  var sleep: SystemSleep
  var off: SystemShutdown
  var alarms: WakeAlarms
  var locks: WakeLocks
  var board: Board

  init(cpus: Int = 4, bucketCount: Int? = nil) {
    cpuCount = cpus
    resourceSlots.initialize(repeating: ResourceSlot())
    directory = ResourceDirectory(slots: resourceSlots)!
    power = ObjectHeader(
      source: source, ownerJob: 1, kind: TarwinKind.resource,
      maximumRights: ResourceDirectory.maximumRights)!
    network = ObjectHeader(
      source: source, ownerJob: 1, kind: TarwinKind.resource,
      maximumRights: ResourceDirectory.maximumRights)!
    _ = directory.register(power, kind: .power)
    _ = directory.register(network, kind: .network)
    allowanceSlots = .allocate(capacity: cpus)
    allowanceSlots.initialize(repeating: PollingAllowanceSlot())
    var wanted = 1
    while wanted < cpus { wanted <<= 1 }
    buckets = .allocate(capacity: bucketCount ?? wanted)
    buckets.initialize(repeating: 0)
    policy.initialize(to: PowerResourcePolicy(slots: allowanceSlots, buckets: buckets)!)
    gate.initialize(to: WakeGate())
    edges.initialize(repeating: PowerEdge(dependent: 0, provider: 1))
    scratch.initialize(repeating: 0)
    sleepOrder.initialize(repeating: 0)
    offOrder.initialize(repeating: 0)
    alarmSlots.initialize(repeating: WakeAlarmSlot())
    lockSlots.initialize(repeating: WakeLockSlot())
    lockBuckets.initialize(repeating: -1)
    sleep = SystemSleep(
      nodes: 2, dependencies: UnsafeBufferPointer(edges), scratch: scratch, order: sleepOrder,
      gate: gate)!
    off = SystemShutdown(
      nodes: 2, dependencies: UnsafeBufferPointer(edges), scratch: scratch, order: offOrder)!
    alarms = WakeAlarms(slots: alarmSlots)!
    locks = WakeLocks(slots: lockSlots, deviceBuckets: lockBuckets)!
    board = Board(gate: gate)
  }
  deinit {
    policy.deinitialize(count: 1)
    policy.deallocate()
    gate.deinitialize(count: 1)
    gate.deallocate()
    for buffer in [scratch, sleepOrder, offOrder, lockBuckets] { buffer.deallocate() }
    resourceSlots.deallocate()
    allowanceSlots.deallocate()
    buckets.deallocate()
    edges.deallocate()
    alarmSlots.deallocate()
    lockSlots.deallocate()
  }

  var authority: PowerAuthority { PowerAuthority(resource: power, directory: directory)! }

  func admit() -> SleepAdmission {
    policy.pointee.admitSleep(
      authority, .suspendToIdle, sleep: &sleep, locks: &locks, alarms: alarms,
      timerWake: .none, timerSleepAdmission: .admissible, now: 1_000, expired: { _ in })
  }
  func suspend(_ token: UInt64) -> SuspendResult {
    policy.pointee.suspend(token, sleep: &sleep, on: &board)
  }
  func shutdown(_ kind: ShutdownKind, platform: Bool) -> ShutdownResult {
    policy.pointee.shutdown(
      authority, kind, using: &off,
      sleep: { self.board.suspendDevice($0) }, platform: { _ in platform },
      resume: { self.board.resumeDevice($0) })
  }
}

final class PowerResourcePolicyTests: XCTestCase {
  func testOnlyTheRegisteredPowerResourceGivesAuthority() {
    let machine = Machine()
    XCTAssertNotNil(PowerAuthority(resource: machine.power, directory: machine.directory))
    XCTAssertNil(PowerAuthority(resource: machine.network, directory: machine.directory))
    let stray = ObjectHeader(
      source: machine.source, ownerJob: 1, kind: TarwinKind.resource,
      maximumRights: ResourceDirectory.maximumRights)!
    XCTAssertNil(PowerAuthority(resource: stray, directory: machine.directory))
    let port = ObjectHeader(
      source: machine.source, ownerJob: 1, kind: TarwinKind.port,
      maximumRights: ResourceDirectory.maximumRights)!
    XCTAssertNil(PowerAuthority(resource: port, directory: machine.directory))
  }

  func testACpuIsDedicatedOnlyToAnAllowedSystemService() {
    let machine = Machine()
    let poller = Poller(cpus: machine.cpuCount)
    let view = DedicatedPollingPolicy(pinned: machine.policy)
    var m = poller
    // Nothing is allowed before the power service says so.
    XCTAssertEqual(grantRingPolling(process: 22, cpu: 1, policy: view, machine: &m), .refused)
    // An application is refused whatever the power service asks.
    XCTAssertEqual(
      machine.policy.pointee.allowPolling(
        machine.authority, process: 30, isSystemService: false, cpu: 1), .notSystemService)
    XCTAssertEqual(grantRingPolling(process: 30, cpu: 1, policy: view, machine: &m), .refused)

    XCTAssertEqual(
      machine.policy.pointee.allowPolling(
        machine.authority, process: 22, isSystemService: true, cpu: 1), .allowed)
    XCTAssertEqual(
      machine.policy.pointee.allowPolling(
        machine.authority, process: 22, isSystemService: true, cpu: 1), .unchanged)
    // The allowance names one CPU: the service gets that one and no other.
    XCTAssertEqual(grantRingPolling(process: 22, cpu: 2, policy: view, machine: &m), .refused)
    XCTAssertEqual(
      grantRingPolling(process: 22, cpu: 1, policy: view, machine: &m), .admitted(.granted))
    XCTAssertEqual(poller.directory.pollingCPU(of: 22), 1)

    // One CPU serves one process and one process holds one CPU.
    XCTAssertEqual(
      machine.policy.pointee.allowPolling(
        machine.authority, process: 23, isSystemService: true, cpu: 1), .cpuTaken(by: 22))
    XCTAssertEqual(
      machine.policy.pointee.allowPolling(
        machine.authority, process: 22, isSystemService: true, cpu: 3), .processHolds(cpu: 1))
    XCTAssertEqual(
      machine.policy.pointee.allowPolling(
        machine.authority, process: 23, isSystemService: true, cpu: 99), .invalid)
    XCTAssertEqual(
      machine.policy.pointee.allowPolling(
        machine.authority, process: 0, isSystemService: true, cpu: 0), .invalid)

    // Withdrawal names the CPU to revoke and ends the allowance.
    XCTAssertEqual(machine.policy.pointee.withdrawPolling(machine.authority, process: 22), 1)
    XCTAssertEqual(poller.directory.revoke(process: 22), .released(cpu: 1))
    XCTAssertEqual(grantRingPolling(process: 22, cpu: 1, policy: view, machine: &m), .refused)
    XCTAssertNil(machine.policy.pointee.withdrawPolling(machine.authority, process: 22))
    XCTAssertEqual(
      machine.policy.pointee.allowPolling(
        machine.authority, process: 23, isSystemService: true, cpu: 1), .allowed)
  }

  func testProcessExitAndCpuOfflineEndAnAllowance() {
    let machine = Machine()
    for (process, cpu) in [(UInt64(40), UInt32(0)), (41, 2), (42, 3)] {
      XCTAssertEqual(
        machine.policy.pointee.allowPolling(
          machine.authority, process: process, isSystemService: true, cpu: cpu), .allowed)
    }
    XCTAssertEqual(machine.policy.pointee.processExited(41), 2)
    XCTAssertNil(machine.policy.pointee.processExited(41))
    XCTAssertEqual(machine.policy.pointee.cpuOffline(3), 42)
    XCTAssertNil(machine.policy.pointee.cpuOffline(3))
    XCTAssertNil(machine.policy.pointee.cpuOffline(1))
    XCTAssertFalse(machine.policy.pointee.allowsDedicatedPolling(process: 41, cpu: 2))
    XCTAssertFalse(machine.policy.pointee.allowsDedicatedPolling(process: 42, cpu: 3))
    XCTAssertTrue(machine.policy.pointee.allowsDedicatedPolling(process: 40, cpu: 0))
    var seen: [UInt64: UInt32] = [:]
    machine.policy.pointee.forEachAllowance { seen[$0] = $1 }
    XCTAssertEqual(seen, [40: 0])
    XCTAssertEqual(machine.policy.pointee.allowanceCount, 1)
  }

  /// A long random run of allowances, withdrawals, exits and offlinings
  /// agrees with a dictionary. With as many buckets as CPUs and every CPU
  /// in use, processes share hash chains, so entries are removed from the
  /// head, the middle and the tail of one.
  func testAllowancesAgreeWithAModelThroughRandomChurn() {
    let cpus = 64
    let machine = Machine(cpus: cpus, bucketCount: cpus)
    var generator = SystemRandomNumberGenerator()
    var byProcess: [UInt64: UInt32] = [:]
    var byCpu: [UInt32: UInt64] = [:]
    for _ in 0..<20_000 {
      let process = UInt64.random(in: 1...96, using: &generator)
      let cpu = UInt32.random(in: 0..<UInt32(cpus), using: &generator)
      switch Int.random(in: 0..<4, using: &generator) {
      case 0, 1:
        let expected: PollingAllowance
        if let held = byProcess[process] {
          expected = held == cpu ? .unchanged : .processHolds(cpu: held)
        } else if let holder = byCpu[cpu] {
          expected = .cpuTaken(by: holder)
        } else {
          expected = .allowed
          byProcess[process] = cpu
          byCpu[cpu] = process
        }
        XCTAssertEqual(
          machine.policy.pointee.allowPolling(
            machine.authority, process: process, isSystemService: true, cpu: cpu), expected)
      case 2:
        let held = byProcess.removeValue(forKey: process)
        if let held { byCpu[held] = nil }
        XCTAssertEqual(machine.policy.pointee.processExited(process), held)
      default:
        let holder = byCpu.removeValue(forKey: cpu)
        if let holder { byProcess[holder] = nil }
        XCTAssertEqual(machine.policy.pointee.cpuOffline(cpu), holder)
      }
      XCTAssertEqual(machine.policy.pointee.allowanceCount, byProcess.count)
      XCTAssertEqual(machine.policy.pointee.pollingCPU(of: process), byProcess[process])
    }
    var seen: [UInt64: UInt32] = [:]
    machine.policy.pointee.forEachAllowance { seen[$0] = $1 }
    XCTAssertEqual(seen, byProcess)
    for process in UInt64(1)...96 {
      XCTAssertEqual(machine.policy.pointee.pollingCPU(of: process), byProcess[process])
    }
  }

  func testStorageThatCannotIndexEveryCpuIsRefused() {
    let slots = UnsafeMutableBufferPointer<PollingAllowanceSlot>.allocate(capacity: 4)
    let buckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 8)
    slots.initialize(repeating: PollingAllowanceSlot())
    buckets.initialize(repeating: 0)
    defer {
      slots.deallocate()
      buckets.deallocate()
    }
    let two = UnsafeMutableBufferPointer(rebasing: buckets[0..<2])
    let six = UnsafeMutableBufferPointer(rebasing: buckets[0..<6])
    let none = UnsafeMutableBufferPointer(rebasing: slots[0..<0])
    XCTAssertTrue(PowerResourcePolicy(slots: slots, buckets: two) == nil)
    XCTAssertTrue(PowerResourcePolicy(slots: slots, buckets: six) == nil)
    XCTAssertTrue(PowerResourcePolicy(slots: none, buckets: buckets) == nil)
    XCTAssertTrue(PowerResourcePolicy(slots: slots, buckets: buckets) != nil)
  }

  func testNoCpuPollsFromSleepAdmissionUntilTheCycleFinishes() {
    let machine = Machine()
    let poller = Poller(cpus: machine.cpuCount)
    var m = poller
    let view = DedicatedPollingPolicy(pinned: machine.policy)
    XCTAssertEqual(
      machine.policy.pointee.allowPolling(
        machine.authority, process: 22, isSystemService: true, cpu: 1), .allowed)
    XCTAssertEqual(
      machine.policy.pointee.allowPolling(
        machine.authority, process: 23, isSystemService: true, cpu: 2), .allowed)
    // Process 22 has a ring its CPU is polling; 23 has none yet.
    XCTAssertEqual(poller.directory.enroll(port: 500, process: 22), .enrolled)
    XCTAssertEqual(resumeRingPolling(machine.policy, machine: &m), 2)
    XCTAssertEqual(poller.directory.step(cpu: 1), .poll(port: 500, process: 22))
    XCTAssertTrue(poller.directory.isPolled(port: 500))

    guard case .admitted(let token) = machine.admit() else { return XCTFail("not admitted") }
    XCTAssertEqual(machine.policy.pointee.transition, .sleeping(token: token))
    // A grant asked for during the cycle is refused, and the existing ones
    // are taken back: the CPU with a polled ring first hands it back.
    XCTAssertEqual(grantRingPolling(process: 23, cpu: 2, policy: view, machine: &m), .refused)
    XCTAssertEqual(suspendRingPolling(machine.policy.pointee, machine: &m), 1)
    XCTAssertEqual(poller.directory.grantCount, 1)
    _ = ringPollPass(cpu: 1, budget: 4, machine: &m)
    XCTAssertEqual(suspendRingPolling(machine.policy.pointee, machine: &m), 0)
    XCTAssertEqual(poller.directory.grantCount, 0)
    XCTAssertFalse(poller.directory.isPolled(port: 500))
    XCTAssertEqual(resumeRingPolling(machine.policy, machine: &m), 0)

    XCTAssertEqual(machine.suspend(token), .finished(.wake(.timer)))
    XCTAssertEqual(machine.board.parks, 1)
    XCTAssertEqual(machine.policy.pointee.transition, .running)
    // The allowances outlive the sleep: both CPUs poll again.
    XCTAssertEqual(resumeRingPolling(machine.policy, machine: &m), 2)
    XCTAssertEqual(poller.directory.pollingCPU(of: 22), 1)
    XCTAssertEqual(poller.directory.pollingCPU(of: 23), 2)
  }

  func testSleepAndShutdownExcludeEachOther() {
    let machine = Machine()
    guard case .admitted(let token) = machine.admit() else { return XCTFail("not admitted") }
    XCTAssertEqual(machine.admit(), .busy)
    XCTAssertEqual(machine.shutdown(.restart, platform: true), .busy)
    XCTAssertTrue(machine.board.down.isEmpty)
    // A token this policy did not admit runs nothing.
    XCTAssertEqual(machine.suspend(token &+ 1), .busy)
    XCTAssertEqual(machine.board.parks, 0)
    XCTAssertEqual(machine.suspend(token), .finished(.wake(.timer)))
    XCTAssertEqual(machine.suspend(token), .busy)

    // A shutdown the platform refuses rolls back and leaves the machine
    // able to sleep again.
    XCTAssertEqual(machine.shutdown(.powerOff, platform: false), .finished(.platformRefused))
    XCTAssertTrue(machine.board.down.isEmpty)
    XCTAssertEqual(machine.policy.pointee.transition, .running)
    guard case .admitted(let second) = machine.admit() else { return XCTFail("not admitted") }
    XCTAssertEqual(machine.suspend(second), .finished(.wake(.timer)))
  }

  func testARollbackThatIsStuckKeepsTheTransitionUntilItRecovers() {
    let machine = Machine()
    XCTAssertEqual(
      machine.policy.pointee.allowPolling(
        machine.authority, process: 22, isSystemService: true, cpu: 1), .allowed)
    machine.board.stuck = true
    XCTAssertEqual(machine.shutdown(.restart, platform: false), .recovering)
    XCTAssertEqual(machine.policy.pointee.transition, .shuttingDown(.restart))
    XCTAssertEqual(machine.admit(), .busy)
    XCTAssertFalse(machine.policy.pointee.allowsDedicatedPolling(process: 22, cpu: 1))
    XCTAssertEqual(
      machine.policy.pointee.recoverShutdown(
        using: &machine.off, resume: { machine.board.resumeDevice($0) }), .recovering)
    machine.board.stuck = false
    XCTAssertEqual(
      machine.policy.pointee.recoverShutdown(
        using: &machine.off, resume: { machine.board.resumeDevice($0) }),
      .finished(.platformRefused))
    XCTAssertEqual(machine.policy.pointee.transition, .running)
    XCTAssertTrue(machine.policy.pointee.allowsDedicatedPolling(process: 22, cpu: 1))
    XCTAssertEqual(
      machine.policy.pointee.recoverShutdown(using: &machine.off, resume: { _ in true }), .busy)

    // The same for a sleep whose resume is stuck.
    guard case .admitted(let token) = machine.admit() else { return XCTFail("not admitted") }
    machine.board.stuck = true
    XCTAssertEqual(machine.suspend(token), .recovering)
    XCTAssertEqual(machine.shutdown(.powerOff, platform: true), .busy)
    XCTAssertFalse(machine.policy.pointee.allowsDedicatedPolling(process: 22, cpu: 1))
    machine.board.stuck = false
    XCTAssertEqual(
      machine.policy.pointee.recoverSleep(sleep: &machine.sleep, on: &machine.board),
      .finished(.wake(.timer)))
    XCTAssertTrue(machine.policy.pointee.allowsDedicatedPolling(process: 22, cpu: 1))
  }

  func testNothingFollowsAnAcceptedShutdown() {
    let machine = Machine()
    let poller = Poller(cpus: machine.cpuCount)
    var m = poller
    XCTAssertEqual(
      machine.policy.pointee.allowPolling(
        machine.authority, process: 22, isSystemService: true, cpu: 1), .allowed)
    XCTAssertEqual(machine.shutdown(.restart, platform: true), .finished(.accepted(.restart)))
    XCTAssertEqual(machine.policy.pointee.transition, .off(.restart))
    XCTAssertEqual(machine.board.down, [0, 1])
    XCTAssertEqual(machine.admit(), .busy)
    XCTAssertEqual(machine.shutdown(.powerOff, platform: true), .busy)
    XCTAssertEqual(resumeRingPolling(machine.policy, machine: &m), 0)
    XCTAssertEqual(machine.board.down, [0, 1])
  }

  func testWakeSelectionIsIndependentOfTheOwnersEnable() {
    let machine = Machine()
    var slots = [WakeSourceSlot](repeating: WakeSourceSlot(), count: 4)
    var owners = [Int](repeating: -1, count: 4)
    let devices = UnsafeMutableBufferPointer<Int>.allocate(capacity: 4)
    devices.initialize(repeating: -1)
    defer { devices.deallocate() }
    var scratch = [UInt64](repeating: 0, count: 4)
    slots.withUnsafeMutableBufferPointer { slots in
      owners.withUnsafeMutableBufferPointer { owners in
        scratch.withUnsafeMutableBufferPointer { scratch in
          var registry = WakeSourceRegistry(
            slots: slots, ownerBuckets: owners, deviceBuckets: devices)!
          let keyboard = registry.register(owner: 7, device: 70, kind: .interrupt, pattern: nil)
          let lid = registry.register(owner: 8, device: 80, kind: .interrupt, pattern: nil)
          func armed(_ token: UInt64) -> Set<UInt64> {
            var devices: Set<UInt64> = []
            XCTAssertTrue(
              registry.armForSleep(
                token: token, scratch: scratch,
                arm: { source, _ in
                  devices.insert(source.device)
                  return true
                }, disarm: { _, _ in }))
            return devices
          }
          func disarm(_ token: UInt64) {
            XCTAssertTrue(
              registry.disarmForSleep(token: token) { _, _ in true })
          }
          XCTAssertEqual(armed(1), [70, 80])
          // An armed source is part of the sleep in progress.
          XCTAssertFalse(
            machine.policy.pointee.selectWakeSource(
              machine.authority, in: &registry, id: keyboard, selected: false))
          disarm(1)
          XCTAssertTrue(
            machine.policy.pointee.selectWakeSource(
              machine.authority, in: &registry, id: keyboard, selected: false))
          XCTAssertEqual(armed(2), [80])
          XCTAssertNil(registry.activate(id: keyboard))
          disarm(2)
          // The owner cannot turn on what the power service deselected, and
          // selecting does not turn on what the owner disabled.
          XCTAssertTrue(registry.setEnabled(owner: 7, id: keyboard, enabled: true))
          XCTAssertTrue(registry.setEnabled(owner: 8, id: lid, enabled: false))
          XCTAssertTrue(
            machine.policy.pointee.selectWakeSource(
              machine.authority, in: &registry, id: lid, selected: true))
          XCTAssertEqual(armed(3), [])
          disarm(3)
          XCTAssertTrue(
            machine.policy.pointee.selectWakeSource(
              machine.authority, in: &registry, id: keyboard, selected: true))
          XCTAssertEqual(armed(4), [70])
          disarm(4)
          XCTAssertFalse(
            machine.policy.pointee.selectWakeSource(
              machine.authority, in: &registry, id: keyboard &+ 1_000_000, selected: true))
        }
      }
    }
  }

  func testAPolicyRevokedWakeLockNoLongerBlocksSleep() {
    let machine = Machine()
    let lock = machine.locks.acquire(9, .system, true, kind: .cpu, deadline: 1_000_000)
    XCTAssertNotEqual(lock, 0)
    XCTAssertEqual(machine.admit(), .blocked)
    XCTAssertEqual(machine.policy.pointee.transition, .running)
    let holder = machine.policy.pointee.revokeWakeLock(
      machine.authority, in: &machine.locks, id: lock)
    XCTAssertEqual(holder?.process, 9)
    XCTAssertNil(
      machine.policy.pointee.revokeWakeLock(machine.authority, in: &machine.locks, id: lock))
    guard case .admitted(let token) = machine.admit() else { return XCTFail("not admitted") }
    XCTAssertEqual(machine.suspend(token), .finished(.wake(.timer)))
  }

  func testTheFrequencyCeilingLowersTheThermalMaximumAndNeverRaisesIt() {
    let machine = Machine()
    let limits = ClusterThermalLimits(
      nominalHz: 3_000, fairHz: 2_500, seriousHz: 1_800, criticalHz: 1_000, windowNs: 100,
      utilityBackgroundNs: 20, userInitiatedNs: 45)!
    var governor = ClusterGovernor(limits: limits, now: 0)
    var programmed: [UInt64] = []
    let program: (UInt64) -> Bool = {
      programmed.append($0)
      return true
    }
    func zone(_ t: Int) -> [ThermalZone] {
      [ThermalZone(millidegrees: t, fair: 50, serious: 65, critical: 80)]
    }
    XCTAssertTrue(
      governor.refresh(zones: zone(40), skin: nil, handheld: false, fresh: true,
        programMaximum: program))
    let cool = governor.maximumHz
    // Low-power mode: the ceiling takes effect at once, without a new sample.
    XCTAssertTrue(
      machine.policy.pointee.setFrequencyCeiling(
        machine.authority, of: &governor, hertz: cool - 800, programMaximum: program))
    XCTAssertEqual(governor.maximumHz, cool - 800)
    XCTAssertEqual(programmed.last, cool - 800)
    // A hot zone lowers the maximum below the ceiling; the ceiling does not
    // hold it up.
    XCTAssertTrue(
      governor.refresh(zones: zone(90), skin: nil, handheld: false, fresh: true,
        programMaximum: program))
    let hot = governor.maximumHz
    XCTAssertLessThan(hot, cool - 800)
    // A ceiling above what the band allows changes nothing.
    XCTAssertTrue(
      machine.policy.pointee.setFrequencyCeiling(
        machine.authority, of: &governor, hertz: cool * 2, programMaximum: program))
    XCTAssertEqual(governor.maximumHz, hot)
    // Cooling down restores up to the ceiling, and clearing it restores the
    // thermal maximum.
    XCTAssertTrue(
      machine.policy.pointee.setFrequencyCeiling(
        machine.authority, of: &governor, hertz: cool - 800, programMaximum: program))
    XCTAssertTrue(
      governor.refresh(zones: zone(40), skin: nil, handheld: false, fresh: true,
        programMaximum: program))
    XCTAssertEqual(governor.maximumHz, cool - 800)
    XCTAssertTrue(
      machine.policy.pointee.setFrequencyCeiling(
        machine.authority, of: &governor, hertz: 0, programMaximum: program))
    XCTAssertEqual(governor.maximumHz, cool)
    // An actuator that refuses the ceiling denies dispatch, as for a band.
    XCTAssertFalse(
      machine.policy.pointee.setFrequencyCeiling(
        machine.authority, of: &governor, hertz: cool - 1, programMaximum: { _ in false }))
    XCTAssertEqual(governor.reserve(.interactive, now: 1, wanted: 10), 0)
  }

  /// §10.5 rule 2 is asked on every grant and the transitions on every
  /// request: neither may cost more on a larger machine.
  func testPollingPolicyCostDoesNotGrowWithTheNumberOfCpus() {
    func cost(cpus: Int) -> Double {
      let machine = Machine(cpus: cpus)
      for cpu in 0..<cpus {
        XCTAssertEqual(
          machine.policy.pointee.allowPolling(
            machine.authority, process: UInt64(10_000 + cpu), isSystemService: true,
            cpu: UInt32(cpu)), .allowed)
      }
      let rounds = 200_000
      var best = Double.infinity
      for _ in 0..<5 {
        let start = DispatchTime.now().uptimeNanoseconds
        var hits = 0
        for round in 0..<rounds {
          let cpu = UInt32(round % cpus)
          let process = UInt64(10_000 + Int(cpu))
          if machine.policy.pointee.allowsDedicatedPolling(process: process, cpu: cpu) {
            hits += 1
          }
          XCTAssertEqual(machine.policy.pointee.processExited(process), cpu)
          _ = machine.policy.pointee.allowPolling(
            machine.authority, process: process, isSystemService: true, cpu: cpu)
          if machine.policy.pointee.pollingCPU(of: process) == cpu { hits += 1 }
        }
        XCTAssertEqual(hits, rounds * 2)
        best = min(best, Double(DispatchTime.now().uptimeNanoseconds - start) / Double(rounds))
      }
      return best
    }
    let small = cost(cpus: 16)
    let large = cost(cpus: 4_096)
    print("polling policy: \(small) ns per round on 16 CPUs, \(large) ns on 4,096")
    XCTAssertLessThan(large, small * 4 + 200)
  }
}
