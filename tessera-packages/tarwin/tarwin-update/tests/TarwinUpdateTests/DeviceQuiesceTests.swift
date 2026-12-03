import Foundation
import TarwinArchHostedMachine
import TarwinBoot
import TarwinDevice
import TarwinPower
import TarwinPowerDevices
import TarwinUpdate
import TarwinUpdateDevices
import TarwinUpdateHosted
import Testing

// §29.3 step 3, "DeviceKit quiesces every device", against the real device
// registry and the real restart transition of the power plane, with a model
// DeviceKit manager on the other end of the kernel's link.

private struct Teardown: GroupTeardown {
  mutating func maskInterrupts(group: UInt64) -> Bool { true }
  mutating func revokeMaps(group: UInt64) -> Bool { true }
  mutating func retireDma(group: UInt64) -> Bool { true }
  mutating func reset(group: UInt64) -> Bool { true }
}

private func hardware(_ id: UInt16, parent: UInt16? = nil) -> HardwareDevice {
  HardwareDevice(
    location: .pci(segment: 0, requester: id),
    parent: parent.map { .pci(segment: 0, requester: $0) },
    stable: StableDeviceID(high: 7, low: UInt64(id)), identity: UInt64(id), deviceClass: 0,
    group: UInt64(id),
    mmio: [
      MmioAperture(range: DeviceRange(base: UInt64(id) << 12, length: 4096), frameBuffer: false)
    ],
    wiredInterrupts: 1, powerStates: DevicePowerState.d0.bit, wakeCapable: false)
}

/// A controller, a bridge below it with one function, and a second function:
///   1 ── 2 ── 3
///   └─── 4
private func tree() -> [HardwareDevice] {
  [hardware(1), hardware(2, parent: 1), hardware(3, parent: 2), hardware(4, parent: 1)]
}

private enum Behaviour {
  /// Answers done this long after the request.
  case after(UInt64)
  case refuses
  case silent
}

/// The kernel's registry at an address that does not move, and the memory
/// a quiesce works in.
private final class Kernel {
  let registry: UnsafeMutablePointer<HardwareRegistry>
  let memory: UnsafeMutableRawBufferPointer
  let storage: SoftRebootQuiesceStorage
  private(set) var snapshot: [HardwareDevice]

  init(_ snapshot: [HardwareDevice], room: Int? = nil) {
    registry = .allocate(capacity: 1)
    registry.initialize(to: HardwareRegistry(limit: 64)!)
    let room = room ?? 64
    memory = .allocate(
      byteCount: SoftRebootQuiesceStorage.bytes(devices: room, dependencies: 4)!, alignment: 8)
    storage = SoftRebootQuiesceStorage(devices: room, dependencies: 4, memory: memory)!
    self.snapshot = []
    precondition(plug(snapshot))
  }
  deinit {
    registry.deinitialize(count: 1)
    registry.deallocate()
    memory.deallocate()
  }

  /// A hot-plug: the registry holds `devices` beside what it held.
  func stage(_ devices: [HardwareDevice]) -> Bool {
    snapshot += devices
    return registry.pointee.stage(snapshot, reason: .orderly)
  }
  func commit() -> Bool {
    var teardown = Teardown()
    return registry.pointee.commit(&teardown)
  }
  func plug(_ devices: [HardwareDevice]) -> Bool { stage(devices) && commit() }

  func id(_ requester: UInt16) -> UInt64 {
    var at = 0
    while let node = registry.pointee.snapshotNode(at: at) {
      if node.device.location == .pci(segment: 0, requester: requester) { return node.id }
      at += 1
    }
    return 0
  }

  func deviceKit(
    _ manager: Manager, suspend: UInt64 = 1_000, resume: UInt64 = 1_000
  ) -> SoftRebootDeviceKit<Manager>? {
    SoftRebootDeviceKit(
      registry: registry, extra: UnsafeBufferPointer(start: nil, count: 0), storage: storage,
      budget: DeviceSleepBudget(suspend: suspend, resume: resume)!, link: manager)
  }
}

/// The device step where a test can ask it questions.
private final class Step {
  var kit: SoftRebootDeviceKit<Manager>
  init(_ kit: consuming SoftRebootDeviceKit<Manager>) { self.kit = kit }
  func quiesce() -> Bool { kit.quiesceDevices() }
  func restore() -> Bool { kit.resumeDevices() }
  var end: SoftRebootQuiesceEnd? { kit.end }
  var devicesDown: Int { kit.devicesDown }
  var devicesAsked: Int { kit.devicesAsked }
}

extension Kernel {
  fileprivate func step(
    _ manager: Manager, suspend: UInt64 = 1_000, resume: UInt64 = 1_000
  ) -> Step? {
    guard let kit = deviceKit(manager, suspend: suspend, resume: resume) else { return nil }
    return Step(kit)
  }
}

/// A DeviceKit manager that answers each request as its device behaves, on
/// a clock that moves only while the kernel waits: its own, or a hosted
/// machine's counter.
private final class Manager: DeviceManagerLink {
  var machine: HostedMachine?
  private var clock: UInt64 = 1_000
  var behaviour: [UInt64: Behaviour] = [:]
  /// How a device answers a resume, where that differs from its suspend.
  var resumeBehaviour: [UInt64: Behaviour] = [:]
  var posted: [DeviceSleepRequest] = []
  var unansweredRequests: [DeviceSleepRequest] = []
  /// Runs as each request arrives.
  var arrived: ((DeviceSleepRequest) -> Void)?
  private var inFlight: [(at: UInt64, reply: DeviceSleepReply)] = []

  var now: UInt64 { machine?.counter() ?? clock }
  private func wait(until instant: UInt64) {
    guard instant > now else { return }
    if let machine { _ = machine.advanceCounter(by: instant - now) } else { clock = instant }
  }

  func bootNow() -> UInt64 { now }
  func post(_ request: DeviceSleepRequest) -> Bool {
    posted.append(request)
    arrived?(request)
    let resume = request.kind == .resume ? resumeBehaviour[request.device] : nil
    switch resume ?? behaviour[request.device] ?? .after(10) {
    case .after(let delay):
      inFlight.append((now + delay, DeviceSleepReply(id: request.id, status: .done)))
    case .refuses:
      inFlight.append((now + 1, DeviceSleepReply(id: request.id, status: .refused)))
    case .silent:
      break
    }
    return true
  }
  func nextReply(until deadline: UInt64) -> DeviceSleepReply? {
    guard let first = inFlight.indices.min(by: { inFlight[$0].at < inFlight[$1].at }),
      inFlight[first].at <= deadline
    else {
      wait(until: deadline)
      return nil
    }
    wait(until: inFlight[first].at)
    return inFlight.remove(at: first).reply
  }
  func unanswered(_ request: DeviceSleepRequest) { unansweredRequests.append(request) }

  func devices(_ kind: DeviceSleepKind) -> [UInt64] {
    posted.filter { $0.kind == kind }.map(\.device)
  }
}

@Suite struct DeviceQuiesceTests {
  @Test func everyDeviceIsStoppedForARestartAfterTheDevicesThatDependOnIt() throws {
    let kernel = Kernel(tree())
    let manager = Manager()
    let devices = try #require(kernel.step(manager))
    #expect(devices.end == nil)
    #expect(devices.quiesce())
    #expect(devices.end == .quiesced && devices.devicesAsked == 4 && devices.devicesDown == 4)
    let stopped = manager.devices(.suspend)
    #expect(Set(stopped) == Set((1...4).map { kernel.id($0) }) && stopped.count == 4)
    #expect(manager.posted.allSatisfy { $0.kind == .suspend && $0.reason == .restart })
    func before(_ a: UInt16, _ b: UInt16) -> Bool {
      stopped.firstIndex(of: kernel.id(a))! < stopped.firstIndex(of: kernel.id(b))!
    }
    #expect(before(3, 2) && before(2, 1) && before(4, 1))
    #expect(manager.unansweredRequests.isEmpty)
    // Stopped devices are not asked to stop again.
    #expect(!devices.quiesce())
    #expect(manager.posted.count == 4 && devices.end == .quiesced)
  }

  /// UP-048: a soft reboot that fails after the quiesce runs the devices
  /// again for the shutdown in order.
  @Test func devicesStoppedForAJumpThatWasNotMadeRunAgainProvidersFirst() throws {
    let kernel = Kernel(tree())
    let manager = Manager()
    let devices = try #require(kernel.step(manager))
    #expect(devices.quiesce())
    // A device that does not come back holds its dependents back with it.
    manager.resumeBehaviour[kernel.id(2)] = .refuses
    #expect(!devices.restore())
    #expect(devices.end == .quiesced && devices.devicesDown >= 2)
    #expect(!manager.devices(.resume).contains(kernel.id(3)))
    manager.resumeBehaviour = [:]
    #expect(devices.restore())
    #expect(devices.end == .resumed && devices.devicesDown == 0)
    let resumed = manager.devices(.resume)
    #expect(Set(resumed) == Set((1...4).map { kernel.id($0) }))
    func before(_ a: UInt16, _ b: UInt16) -> Bool {
      resumed.firstIndex(of: kernel.id(a))! < resumed.lastIndex(of: kernel.id(b))!
    }
    #expect(before(1, 2) && before(2, 3) && before(1, 4))
    #expect(manager.posted.allSatisfy { $0.reason == .restart })
    // Nothing more is asked of running devices, and they can stop again.
    let asked = manager.posted.count
    #expect(devices.restore() && manager.posted.count == asked)
    #expect(devices.quiesce() && devices.end == .quiesced)
  }

  @Test func aDeviceThatRefusesLeavesEveryDeviceRunningAgain() throws {
    let kernel = Kernel(tree())
    let manager = Manager()
    manager.behaviour[kernel.id(2)] = .refuses
    let devices = try #require(kernel.step(manager))
    #expect(!devices.quiesce())
    #expect(devices.end == .refused(device: kernel.id(2)) && devices.devicesDown == 0)
    // Whatever stopped before the refusal was started again, last first,
    // and the device everything depends on was never asked.
    let stopped = manager.devices(.suspend).filter { $0 != kernel.id(2) }
    #expect(stopped.contains(kernel.id(3)) && !stopped.contains(kernel.id(1)))
    #expect(manager.devices(.resume) == stopped.reversed())
    #expect(devices.restore())

    // The same devices stop once the driver lets its device go.
    manager.behaviour[kernel.id(2)] = nil
    manager.posted = []
    #expect(devices.quiesce())
    #expect(devices.end == .quiesced && Set(manager.devices(.suspend)).count == 4)
  }

  @Test func aDeviceThatArrivesWhileOthersStopIsNotLeftRunningUnderTheNextKernel() throws {
    let kernel = Kernel(tree())
    let manager = Manager()
    var plugged = false
    manager.arrived = { request in
      guard request.kind == .suspend, !plugged, manager.posted.count == 2 else { return }
      plugged = kernel.plug([hardware(5, parent: 1)])
    }
    let devices = try #require(kernel.step(manager))
    #expect(!devices.quiesce())
    #expect(plugged && devices.end == .registryChanged && devices.devicesDown == 0)
    #expect(manager.devices(.resume) == manager.devices(.suspend).reversed())
    #expect(!manager.devices(.suspend).contains(kernel.id(5)))

    // The next quiesce is of the devices the registry holds now.
    manager.posted = []
    #expect(devices.quiesce())
    #expect(devices.devicesAsked == 5 && manager.devices(.suspend).contains(kernel.id(5)))
  }

  @Test func noDeviceIsAskedWhileTheRegistryCannotSayWhichDevicesThereAre() throws {
    // A hot-plug that is being reconciled.
    do {
      let kernel = Kernel(tree())
      let manager = Manager()
      let devices = try #require(kernel.step(manager))
      #expect(kernel.stage([hardware(5, parent: 1)]))
      #expect(!devices.quiesce())
      #expect(devices.end == .noPlane && manager.posted.isEmpty)
      #expect(kernel.commit())
      #expect(devices.quiesce() && devices.devicesAsked == 5)
    }

    // More devices than the memory kept for the quiesce is for.
    do {
      let kernel = Kernel(tree(), room: 3)
      let manager = Manager()
      let devices = try #require(kernel.step(manager))
      #expect(!devices.quiesce())
      #expect(devices.end == .noPlane && manager.posted.isEmpty)
    }

    // Memory that cannot hold the tables is refused when it is offered.
    let bytes = try #require(SoftRebootQuiesceStorage.bytes(devices: 8, dependencies: 2))
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
    defer { memory.deallocate() }
    #expect(SoftRebootQuiesceStorage(devices: 8, dependencies: 2, memory: memory) != nil)
    #expect(
      SoftRebootQuiesceStorage(
        devices: 8, dependencies: 2,
        memory: UnsafeMutableRawBufferPointer(rebasing: memory[0..<(bytes - 1)])) == nil)
    #expect(
      SoftRebootQuiesceStorage(
        devices: 8, dependencies: 2,
        memory: UnsafeMutableRawBufferPointer(rebasing: memory[1...])) == nil)
  }

  @Test func aDeviceThatNeverAnswersCostsNoMoreThanTheBudgets() throws {
    let kernel = Kernel(tree())
    let manager = Manager()
    manager.behaviour[kernel.id(4)] = .silent
    let devices = try #require(kernel.step(manager, suspend: 500, resume: 200))
    let started = manager.now
    #expect(!devices.quiesce())
    #expect(devices.end == .refused(device: kernel.id(4)))
    // All devices' stop within one budget, then one bounded wait for the
    // withdrawal and one for each device brought back.
    #expect(manager.now - started <= 500 + 200 * 4)
    #expect(manager.unansweredRequests.contains { $0.device == kernel.id(4) })
    // Only the device that said nothing is not known to be running.
    #expect(devices.devicesDown == 1 && devices.restore())
  }

  @Test func aDeviceThatDoesNotComeBackIsAskedAgainUntilItDoes() throws {
    let kernel = Kernel(tree())
    let manager = Manager()
    manager.behaviour[kernel.id(2)] = .refuses
    manager.resumeBehaviour[kernel.id(3)] = .refuses
    let devices = try #require(kernel.step(manager))
    #expect(!devices.quiesce())
    #expect(devices.end == .refused(device: kernel.id(2)) && devices.devicesDown >= 1)
    // Nothing else starts while a quiesce's devices are not back.
    let asked = manager.posted.count
    #expect(!devices.quiesce() && manager.posted.count == asked)
    #expect(!devices.restore() && devices.devicesDown >= 1)
    manager.resumeBehaviour[kernel.id(3)] = nil
    #expect(devices.restore() && devices.devicesDown == 0)
    #expect(devices.restore())
  }

  // The whole sequence on the hosted machine with this device step.

  @Test func aSoftRebootStopsTheRegistrysDevicesBeforeItEntersTheNextKernel() throws {
    let system = try HostedSystem()
    defer { system.shutDown() }
    let kernel = Kernel(tree())
    let manager = Manager()
    manager.machine = system.machine
    var cpusRunningAtLastStop = 0
    manager.arrived = { _ in
      cpusRunningAtLastStop = (1...3).filter { !system.machine.isStopped($0) }.count
    }
    var end: SoftRebootQuiesceEnd?
    var took: UInt64?
    let outcome = try system.reboot(devices: { kernel.deviceKit(manager, suspend: 1_000_000_000) }) {
      end = $0.end
      took = $0.times?.lastSuspend
    }
    #expect(outcome == .entered && end == .quiesced)
    #expect(Set(manager.devices(.suspend)) == Set((1...4).map { kernel.id($0) }))
    #expect(manager.devices(.resume).isEmpty)
    // Devices stop while the other processors still run (step 3's order).
    #expect(cpusRunningAtLastStop == 3)
    guard case .accepted(let arrival) = system.arrive() else {
      Issue.record("the entered kernel refused its entry")
      return
    }
    // Step 4's interval starts before the first device is asked, so the
    // time devices take is part of the three seconds.
    let jumped = system.machine.counter()
    #expect(took == 40 && jumped - arrival.entry.quiesceStarted >= 40)
    #expect(arrival.withinTarget(servicesRunning: jumped + 400_000_000))
  }

  @Test func slowDevicesCountAgainstTheThreeSeconds() throws {
    let system = try HostedSystem()
    defer { system.shutDown() }
    let kernel = Kernel(tree())
    let manager = Manager()
    manager.machine = system.machine
    for id in 1...4 { manager.behaviour[kernel.id(UInt16(id))] = .after(700_000_000) }
    let outcome = try system.reboot(
      devices: { kernel.deviceKit(manager, suspend: 3_000_000_000) }
    ) { _ in }
    #expect(outcome == .entered)
    guard case .accepted(let arrival) = system.arrive() else {
      Issue.record("the entered kernel refused its entry")
      return
    }
    let jumped = system.machine.counter()
    #expect(arrival.withinTarget(servicesRunning: jumped + 100_000_000))
    #expect(!arrival.withinTarget(servicesRunning: jumped + 400_000_000))
  }

  @Test func aDriverThatWillNotLetGoEndsInARebootThroughFirmwareWithDevicesRunning() throws {
    let system = try HostedSystem()
    defer { system.shutDown() }
    let kernel = Kernel(tree())
    let manager = Manager()
    manager.machine = system.machine
    manager.behaviour[kernel.id(1)] = .refuses
    var end: SoftRebootQuiesceEnd?
    var down = -1
    let outcome = try system.reboot(devices: { kernel.deviceKit(manager, suspend: 1_000_000) }) {
      end = $0.end
      down = $0.devicesDown
    }
    #expect(outcome == .fullRebootRequired(.quiesce))
    #expect(end == .refused(device: kernel.id(1)) && down == 0)
    #expect(manager.devices(.resume).count == 3)
    #expect(!system.machine.hasEnteredNextKernel && system.domain.kernelEntryCount == 0)
    // The slot stays armed for the boot through firmware.
    #expect(selectProtectedBootSlot(&system.world.slots, recoveryRequested: false) == .slot(.b))
  }

  // UP-050: the restart through firmware on the hosted machine, with this
  // device step.

  private func switchThroughFirmware(
    _ system: HostedSystem, _ kernel: Kernel, _ manager: Manager,
    finished: (borrowing SoftRebootDeviceKit<Manager>) -> Void
  ) throws -> TrainSwitch {
    let fixture = system.device.fixture
    let carried = system.carried
    return try system.run(
      devices: { kernel.deviceKit(manager, suspend: 1_000_000) }, finished: finished
    ) { authority, slots, platform in
      switchToInstalledTrain(
        .installed(slot: .b, path: .fullReboot), manifest: fixture.decoded,
        running: fixture.running, carried: carried, terminationBudget: 100_000_000,
        authority: authority, slots: &slots, platform: &platform)
    }
  }

  @Test func aRestartThroughFirmwareStopsEveryDeviceInOrderAndResetsTheMachine() throws {
    let system = try HostedSystem()
    defer { system.shutDown() }
    let kernel = Kernel(tree())
    let manager = Manager()
    manager.machine = system.machine
    var resetWhenAsked = false
    manager.arrived = { _ in resetWhenAsked = resetWhenAsked || system.machine.isReset }
    var end: SoftRebootQuiesceEnd?
    #expect(try switchThroughFirmware(system, kernel, manager) { end = $0.end } == .restarting(.train))
    #expect(end == .quiesced && !resetWhenAsked)
    let stopped = manager.devices(.suspend)
    #expect(Set(stopped) == Set((1...4).map { kernel.id($0) }) && stopped.count == 4)
    #expect(stopped.firstIndex(of: kernel.id(3))! < stopped.firstIndex(of: kernel.id(1))!)
    #expect(manager.posted.allSatisfy { $0.kind == .suspend && $0.reason == .restart })
    // Applications saved state and every process was stopped first.
    #expect(system.lifecycle?.pending == 0 && system.lifecycle?.stopped == true)
    // The machine went through firmware, not into the next kernel, and
    // `tarboot` finds the slot armed with every try.
    #expect(system.machine.isReset && !system.machine.hasEnteredNextKernel)
    #expect(system.domain.kernelEntryCount == 0)
    let reset = try #require(system.domain.takeResetIndication())
    #expect(reset.kind == .warm && reset.cause == .software && reset.cpu == 0)
    #expect(system.tpm.pcrs[12] == [UInt8](repeating: 0, count: 32))
    let slots = try #require(system.world.slots.configuration)
    #expect(slots.active == BootSlot.b.rawValue && slots.b.tries == 3)
    guard case .refused(.noEntry) = system.arrive() else {
      Issue.record("a boot through firmware was taken for a soft reboot")
      return
    }
  }

  @Test func aDriverThatWillNotLetGoRefusesTheRestartAndTheSystemGoesOn() throws {
    let system = try HostedSystem()
    defer { system.shutDown() }
    let kernel = Kernel(tree())
    let manager = Manager()
    manager.machine = system.machine
    manager.behaviour[kernel.id(1)] = .refuses
    var down = -1
    #expect(
      try switchThroughFirmware(system, kernel, manager) { down = $0.devicesDown }
        == .stayed(.restartRefused))
    #expect(down == 0 && manager.devices(.resume).count == 3)
    #expect(!system.machine.isReset && system.domain.takeResetIndication() == nil)
    #expect(system.lifecycle?.stopped == false)
    #expect(selectProtectedBootSlot(&system.world.slots, recoveryRequested: false) == .slot(.b))
  }
}
