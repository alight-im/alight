import TarwinDevice
import TarwinPower
import TarwinPowerDevices
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

// The kernel's request to the DeviceKit manager on a system power
// transition (Tarwin §26.3) against the real device registry and the real
// shutdown and sleep controllers, with a model manager on the other end.

private struct Teardown: GroupTeardown {
  mutating func maskInterrupts(group: UInt64) -> Bool { true }
  mutating func revokeMaps(group: UInt64) -> Bool { true }
  mutating func retireDma(group: UInt64) -> Bool { true }
  mutating func reset(group: UInt64) -> Bool { true }
}

private func hardware(_ id: UInt16, parent: UInt16? = nil, wake: Bool = false) -> HardwareDevice {
  HardwareDevice(
    location: .pci(segment: 0, requester: id),
    parent: parent.map { .pci(segment: 0, requester: $0) },
    stable: StableDeviceID(high: 7, low: UInt64(id)), identity: UInt64(id), deviceClass: 0,
    group: UInt64(id),
    mmio: [MmioAperture(range: DeviceRange(base: UInt64(id) << 12, length: 4096), frameBuffer: false)],
    wiredInterrupts: 1, powerStates: DevicePowerState.d0.bit, wakeCapable: wake)
}

/// How the model manager's driver for one device behaves.
private enum Behaviour {
  /// Answers done this long after the request.
  case after(UInt64)
  case refuses
  case silent
}

/// A manager that answers each request according to its device's behaviour,
/// on a clock that only moves while the kernel waits.
private final class Manager: DeviceManagerLink {
  var now: UInt64 = 1_000
  var reading = true
  var behaviour: [UInt64: Behaviour] = [:]
  /// How a device answers a resume, where that differs from its suspend.
  var resumeBehaviour: [UInt64: Behaviour] = [:]
  var posted: [DeviceSleepRequest] = []
  var unansweredRequests: [DeviceSleepRequest] = []
  /// Answers on their way, with the time each arrives.
  var inFlight: [(at: UInt64, reply: DeviceSleepReply)] = []

  func bootNow() -> UInt64 { now }
  func post(_ request: DeviceSleepRequest) -> Bool {
    guard reading else { return false }
    posted.append(request)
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
      now = max(now, deadline)
      return nil
    }
    now = max(now, inFlight[first].at)
    return inFlight.remove(at: first).reply
  }
  func unanswered(_ request: DeviceSleepRequest) { unansweredRequests.append(request) }
}

/// A registry, its plane and the driver over them, with the storage each
/// needs kept alive for the test.
private final class Machine {
  var registry: HardwareRegistry
  let devices: UnsafeMutableBufferPointer<UInt64>
  let edges: UnsafeMutableBufferPointer<PowerEdge>
  let index: UnsafeMutableBufferPointer<Int32>
  let slots: UnsafeMutableBufferPointer<DeviceSleepSlot>
  let scratch: UnsafeMutableBufferPointer<Int>
  let order: UnsafeMutableBufferPointer<Int>
  let extra: UnsafeMutableBufferPointer<DevicePowerDependency>
  let count: Int

  init(_ snapshot: [HardwareDevice], extra: [DevicePowerDependency] = []) {
    var staged = HardwareRegistry(limit: min(snapshot.count + 8, HardwareRegistry.maximumLimit))!
    var teardown = Teardown()
    precondition(staged.stage(snapshot, reason: .orderly))
    precondition(staged.commit(&teardown))
    registry = staged
    count = snapshot.count
    devices = .allocate(capacity: count)
    edges = .allocate(capacity: count + extra.count)
    index = .allocate(capacity: DevicePowerPlane.indexSlots(nodes: count)!)
    slots = .allocate(capacity: count)
    slots.initialize(repeating: DeviceSleepSlot())
    scratch = .allocate(capacity: suspendScratchCount(nodes: count, edges: count + extra.count)!)
    scratch.initialize(repeating: 0)
    order = .allocate(capacity: count)
    order.initialize(repeating: 0)
    self.extra = .allocate(capacity: extra.count)
    _ = self.extra.initialize(from: extra)
  }
  deinit {
    extra.deallocate()
    devices.deallocate()
    edges.deallocate()
    index.deallocate()
    slots.deallocate()
    scratch.deallocate()
    order.deallocate()
  }

  func plane() -> DevicePowerPlane? {
    DevicePowerPlane(
      registry: registry, extra: UnsafeBufferPointer(extra), devices: devices, edges: edges,
      index: index)
  }

  func id(_ requester: UInt16) -> UInt64 {
    for at in 0..<count {
      if let node = registry.snapshotNode(at: at),
        node.device.location == .pci(segment: 0, requester: requester)
      {
        return node.id
      }
    }
    return 0
  }

  func driver(suspend: UInt64 = 1_000, resume: UInt64 = 1_000) -> DeviceSleepDriver {
    let plane = plane()!
    return DeviceSleepDriver(
      requests: DeviceSleepRequests(plane: plane, slots: slots)!,
      budget: DeviceSleepBudget(suspend: suspend, resume: resume)!)
  }

  func shutdown() -> SystemShutdown? {
    let plane = plane()!
    return SystemShutdown(
      nodes: plane.nodes, dependencies: plane.dependencies, scratch: scratch, order: order)
  }
}

/// A controller with its two parents and a function behind a bridge:
///   1 ── 2 ── 3
///   └─── 4
private func tree() -> [HardwareDevice] {
  [hardware(1), hardware(2, parent: 1), hardware(3, parent: 2), hardware(4, parent: 1)]
}

final class DeviceSleepTests: XCTestCase {
  private func run(
    _ machine: Machine, _ driver: inout DeviceSleepDriver, _ manager: Manager,
    kind: ShutdownKind = .powerOff, platformAccepts: Bool
  ) -> ShutdownResult {
    var shutdown = machine.shutdown()!
    var link = manager
    return withUnsafeMutablePointer(to: &driver) { driver in
      shutdown.shutdown(
        kind,
        sleep: { driver.pointee.suspend(node: $0, reason: .powerOff, link: &link) },
        platform: { _ in platformAccepts },
        resume: { driver.pointee.resume(node: $0, reason: .powerOff, link: &link) })
    }
  }

  func testEveryDeviceIsAskedAfterItsDependentsAndResumedBeforeThem() {
    let machine = Machine(tree())
    var driver = machine.driver()
    let manager = Manager()
    XCTAssertEqual(
      run(machine, &driver, manager, platformAccepts: false), .finished(.platformRefused))
    let suspends = manager.posted.filter { $0.kind == .suspend }.map(\.device)
    let resumes = manager.posted.filter { $0.kind == .resume }.map(\.device)
    XCTAssertEqual(Set(suspends), Set((1...4).map { machine.id($0) }))
    func before(_ a: UInt16, _ b: UInt16, in list: [UInt64]) -> Bool {
      list.firstIndex(of: machine.id(a))! < list.firstIndex(of: machine.id(b))!
    }
    XCTAssertTrue(before(3, 2, in: suspends))
    XCTAssertTrue(before(2, 1, in: suspends))
    XCTAssertTrue(before(4, 1, in: suspends))
    XCTAssertEqual(resumes, suspends.reversed())
    // No request went out before the previous one was answered.
    for node in 0..<4 { XCTAssertEqual(driver.requests.state(of: node), .running) }
    XCTAssertEqual(driver.requests.down, 0)
    XCTAssertTrue(manager.unansweredRequests.isEmpty)
  }

  func testASuppliedDependencyOrdersDevicesTheTreeDoesNotRelate() {
    // 4 is powered through 3's domain although they are siblings' children.
    let machine = Machine(tree())
    let extra = [DevicePowerDependency(dependent: machine.id(4), provider: machine.id(3))]
    let ordered = Machine(tree(), extra: extra)
    var driver = ordered.driver()
    let manager = Manager()
    XCTAssertEqual(
      run(ordered, &driver, manager, platformAccepts: true), .finished(.accepted(.powerOff)))
    let suspends = manager.posted.map(\.device)
    XCTAssertEqual(suspends.count, 4)
    XCTAssertLessThan(
      suspends.firstIndex(of: ordered.id(4))!, suspends.firstIndex(of: ordered.id(3))!)
    // Powered off: nothing is resumed.
    XCTAssertEqual(driver.requests.down, 4)
  }

  func testAPlaneWithADependencyOnAnAbsentDeviceOrACycleIsRefused() {
    let probe = Machine(tree())
    let unknown = Machine(
      tree(), extra: [DevicePowerDependency(dependent: probe.id(4), provider: 9_999)])
    XCTAssertTrue(unknown.plane() == nil)
    let selfEdge = Machine(
      tree(), extra: [DevicePowerDependency(dependent: probe.id(4), provider: probe.id(4))])
    XCTAssertTrue(selfEdge.plane() == nil)
    // 1 cannot depend on its own grandchild.
    let cycle = Machine(
      tree(), extra: [DevicePowerDependency(dependent: probe.id(1), provider: probe.id(3))])
    XCTAssertTrue(cycle.plane() != nil)
    XCTAssertTrue(cycle.shutdown() == nil)
  }

  func testAPlaneIsStaleOnceTheRegistryChanges() {
    let machine = Machine(tree())
    let plane = machine.plane()!
    XCTAssertTrue(plane.isCurrent(machine.registry))
    for requester in UInt16(1)...4 {
      XCTAssertEqual(plane.device(at: plane.node(of: machine.id(requester))!), machine.id(requester))
    }
    XCTAssertNil(plane.node(of: 9_999))
    // A hot-plug notification freezes the registry: no plane can be built
    // and the old one no longer describes the machine.
    XCTAssertTrue(machine.registry.stage(tree() + [hardware(5, parent: 1)], reason: .orderly))
    XCTAssertFalse(plane.isCurrent(machine.registry))
    XCTAssertTrue(machine.plane() == nil)
    var teardown = Teardown()
    XCTAssertTrue(machine.registry.commit(&teardown))
    XCTAssertFalse(plane.isCurrent(machine.registry))
  }

  func testARefusalResumesWhatWasSuspendedAndLeavesEveryDeviceRunning() {
    let machine = Machine(tree())
    var driver = machine.driver()
    let manager = Manager()
    manager.behaviour[machine.id(1)] = .refuses
    XCTAssertEqual(
      run(machine, &driver, manager, platformAccepts: true), .finished(.deviceRefused))
    XCTAssertEqual(driver.requests.down, 0)
    let resumed = manager.posted.filter { $0.kind == .resume }.map(\.device)
    XCTAssertEqual(Set(resumed), Set([2, 3, 4].map { machine.id($0) }))
    XCTAssertFalse(resumed.contains(machine.id(1)))
  }

  func testAnUnansweredSuspendIsWithdrawnAndItsLateAnswerIsNotBelieved() {
    let machine = Machine([hardware(1), hardware(2, parent: 1)])
    var driver = machine.driver(suspend: 100, resume: 100)
    let manager = Manager()
    var link = manager
    let child = machine.plane()!.node(of: machine.id(2))!
    // The driver answers the suspend far too late, and the withdrawal at once.
    manager.behaviour[machine.id(2)] = .after(150)
    manager.resumeBehaviour[machine.id(2)] = .after(60)
    XCTAssertFalse(driver.suspend(node: child, reason: .suspendToIdle, link: &link))
    XCTAssertEqual(manager.unansweredRequests.map(\.kind), [.suspend])
    XCTAssertEqual(manager.posted.map(\.kind), [.suspend, .resume])
    // The withdrawal's answer arrives after the late suspend answer; only it counts.
    XCTAssertEqual(driver.requests.state(of: child), .running)
    XCTAssertEqual(driver.requests.down, 0)
    // The device can be asked again.
    manager.behaviour[machine.id(2)] = .after(10)
    XCTAssertTrue(driver.suspend(node: child, reason: .suspendToIdle, link: &link))
    XCTAssertEqual(driver.requests.state(of: child), .suspended)
  }

  func testADeviceThatAnswersNothingIsLostUntilReinstated() {
    let machine = Machine([hardware(1), hardware(2, parent: 1)])
    var driver = machine.driver(suspend: 100, resume: 100)
    let manager = Manager()
    var link = manager
    let child = machine.plane()!.node(of: machine.id(2))!
    manager.behaviour[machine.id(2)] = .silent
    XCTAssertFalse(driver.suspend(node: child, reason: .suspendToIdle, link: &link))
    XCTAssertEqual(driver.requests.state(of: child), .lost)
    XCTAssertEqual(manager.unansweredRequests.map(\.kind), [.suspend, .resume])
    // A lost device is not asked again, so no sleep can start over it.
    let sent = manager.posted.count
    manager.behaviour[machine.id(2)] = .after(1)
    XCTAssertFalse(driver.suspend(node: child, reason: .suspendToIdle, link: &link))
    XCTAssertEqual(manager.posted.count, sent)
    XCTAssertFalse(driver.reinstate(node: 1 - child))
    XCTAssertTrue(driver.reinstate(node: child))
    XCTAssertEqual(driver.requests.down, 0)
    XCTAssertTrue(driver.suspend(node: child, reason: .suspendToIdle, link: &link))
  }

  func testAWithdrawalTheManagerRefusesLosesTheDevice() {
    let machine = Machine([hardware(1)])
    var driver = machine.driver(suspend: 100, resume: 100)
    let manager = Manager()
    manager.behaviour[machine.id(1)] = .silent
    // The suspend is never answered; by then the driver refuses everything.
    final class Flip: DeviceManagerLink {
      let base: Manager
      let device: UInt64
      init(_ base: Manager, _ device: UInt64) {
        self.base = base
        self.device = device
      }
      func bootNow() -> UInt64 { base.bootNow() }
      func post(_ request: DeviceSleepRequest) -> Bool {
        if request.kind == .resume { base.behaviour[device] = .refuses }
        return base.post(request)
      }
      func nextReply(until deadline: UInt64) -> DeviceSleepReply? { base.nextReply(until: deadline) }
      func unanswered(_ request: DeviceSleepRequest) { base.unanswered(request) }
    }
    var flip = Flip(manager, machine.id(1))
    XCTAssertFalse(driver.suspend(node: 0, reason: .suspendToIdle, link: &flip))
    XCTAssertEqual(driver.requests.state(of: 0), .lost)
    // Only the suspend went unanswered: the withdrawal was answered.
    XCTAssertEqual(manager.unansweredRequests.map(\.kind), [.suspend])
  }

  func testNoManagerReadingRefusesTheSuspendAndChangesNothing() {
    let machine = Machine([hardware(1)])
    var driver = machine.driver()
    let manager = Manager()
    var link = manager
    manager.reading = false
    XCTAssertFalse(driver.suspend(node: 0, reason: .restart, link: &link))
    XCTAssertEqual(driver.requests.state(of: 0), .running)
    XCTAssertEqual(driver.requests.down, 0)
    manager.reading = true
    XCTAssertTrue(driver.suspend(node: 0, reason: .restart, link: &link))
    XCTAssertEqual(manager.posted.last?.reason, .restart)
  }

  func testAResumeNotAnsweredInTimeIsWaitedForAgainWithoutAskingTwice() {
    let machine = Machine(tree())
    var driver = machine.driver(suspend: 1_000, resume: 50)
    let manager = Manager()
    var shutdown = machine.shutdown()!
    // Devices suspend at once; one resumes slower than one wait allows.
    let slow = machine.id(2)
    final class SlowResume: DeviceManagerLink {
      let base: Manager
      let slow: UInt64
      init(_ base: Manager, _ slow: UInt64) {
        self.base = base
        self.slow = slow
      }
      func bootNow() -> UInt64 { base.bootNow() }
      func post(_ request: DeviceSleepRequest) -> Bool {
        base.behaviour[slow] = request.kind == .resume ? .after(120) : .after(1)
        return base.post(request)
      }
      func nextReply(until deadline: UInt64) -> DeviceSleepReply? { base.nextReply(until: deadline) }
      func unanswered(_ request: DeviceSleepRequest) { base.unanswered(request) }
    }
    var slowLink = SlowResume(manager, slow)
    var result = withUnsafeMutablePointer(to: &driver) { driver in
      shutdown.shutdown(
        .powerOff,
        sleep: { driver.pointee.suspend(node: $0, reason: .powerOff, link: &slowLink) },
        platform: { _ in false },
        resume: { driver.pointee.resume(node: $0, reason: .powerOff, link: &slowLink) })
    }
    XCTAssertEqual(result, .recovering)
    var attempts = 0
    while result == .recovering, attempts < 8 {
      attempts += 1
      result = withUnsafeMutablePointer(to: &driver) { driver in
        shutdown.recover(
          resume: { driver.pointee.resume(node: $0, reason: .powerOff, link: &slowLink) })
      }
    }
    XCTAssertEqual(result, .finished(.platformRefused))
    XCTAssertGreaterThan(attempts, 0)
    XCTAssertEqual(manager.posted.filter { $0.kind == .resume && $0.device == slow }.count, 1)
    XCTAssertEqual(manager.unansweredRequests.map(\.device), [slow])
    XCTAssertEqual(driver.requests.down, 0)
  }

  func testARefusedResumeIsAskedAfresh() {
    let machine = Machine([hardware(1)])
    var driver = machine.driver()
    let manager = Manager()
    var link = manager
    XCTAssertTrue(driver.suspend(node: 0, reason: .suspendToIdle, link: &link))
    manager.behaviour[machine.id(1)] = .refuses
    XCTAssertFalse(driver.resume(node: 0, reason: .suspendToIdle, link: &link))
    XCTAssertEqual(driver.requests.state(of: 0), .suspended)
    manager.behaviour[machine.id(1)] = .after(5)
    XCTAssertTrue(driver.resume(node: 0, reason: .suspendToIdle, link: &link))
    let resumes = manager.posted.filter { $0.kind == .resume }
    XCTAssertEqual(resumes.count, 2)
    XCTAssertNotEqual(resumes[0].id, resumes[1].id)
  }

  func testDevicesThatTogetherOutlastTheSuspendBoundRefuseTheTransition() {
    let machine = Machine(tree())
    var driver = machine.driver(suspend: 100, resume: 1_000)
    let manager = Manager()
    for requester in UInt16(1)...4 { manager.behaviour[machine.id(requester)] = .after(40) }
    XCTAssertEqual(
      run(machine, &driver, manager, platformAccepts: true), .finished(.deviceRefused))
    XCTAssertEqual(driver.requests.down, 0)
    XCTAssertEqual(driver.requests.lost, 0)
    XCTAssertLessThan(manager.posted.filter { $0.kind == .suspend }.count, 4)
  }

  func testThePhaseTimesAreWhatTheDevicesTook() {
    let machine = Machine(tree())
    var driver = machine.driver(suspend: 10_000, resume: 10_000)
    let manager = Manager()
    for requester in UInt16(1)...4 { manager.behaviour[machine.id(requester)] = .after(25) }
    XCTAssertEqual(
      run(machine, &driver, manager, platformAccepts: false), .finished(.platformRefused))
    XCTAssertEqual(driver.times.lastSuspend, 100)
    XCTAssertEqual(driver.times.lastResume, 100)
    for requester in UInt16(1)...4 { manager.behaviour[machine.id(requester)] = .after(5) }
    XCTAssertEqual(
      run(machine, &driver, manager, platformAccepts: false), .finished(.platformRefused))
    XCTAssertEqual(driver.times.lastSuspend, 20)
    XCTAssertEqual(driver.times.worstSuspend, 100)
    XCTAssertEqual(driver.times.lastResume, 20)
    XCTAssertEqual(driver.times.worstResume, 100)
  }

  func testOnlyAWakeCapableRegisteredDeviceGetsAWakeSource() {
    let machine = Machine([hardware(1), hardware(2, parent: 1, wake: true)])
    let slots = UnsafeMutableBufferPointer<WakeSourceSlot>.allocate(capacity: 4)
    let buckets = UnsafeMutableBufferPointer<Int>.allocate(capacity: 4)
    let devices = UnsafeMutableBufferPointer<Int>.allocate(capacity: 4)
    defer {
      slots.deallocate()
      buckets.deallocate()
      devices.deallocate()
    }
    slots.initialize(repeating: WakeSourceSlot())
    buckets.initialize(repeating: -1)
    devices.initialize(repeating: -1)
    var sources = WakeSourceRegistry(slots: slots, ownerBuckets: buckets, deviceBuckets: devices)!
    let plain = machine.id(1)
    let capable = machine.id(2)
    XCTAssertEqual(
      sources.registerDeviceSource(
        registry: machine.registry, owner: 7, device: plain, kind: .interrupt, pattern: nil), 0)
    XCTAssertEqual(
      sources.registerDeviceSource(
        registry: machine.registry, owner: 7, device: 9_999, kind: .interrupt, pattern: nil), 0)
    XCTAssertEqual(
      sources.registerDeviceSource(
        registry: machine.registry, owner: 7, device: capable, kind: .timer, pattern: nil), 0)
    let id = sources.registerDeviceSource(
      registry: machine.registry, owner: 7, device: capable, kind: .interrupt, pattern: nil)
    XCTAssertNotEqual(id, 0)
    XCTAssertTrue(sources.unregister(owner: 7, id: id))
  }

  // MARK: Scale

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// A link that answers every request at once and keeps nothing.
  private struct Instant: DeviceManagerLink {
    var pending: DeviceSleepReply?
    mutating func bootNow() -> UInt64 { 1 }
    mutating func post(_ request: DeviceSleepRequest) -> Bool {
      pending = DeviceSleepReply(id: request.id, status: .done)
      return true
    }
    mutating func nextReply(until deadline: UInt64) -> DeviceSleepReply? {
      defer { pending = nil }
      return pending
    }
    mutating func unanswered(_ request: DeviceSleepRequest) {}
  }

  /// One device's suspend and resume, and finding a device's node, touch one
  /// slot and one probe run: a machine with 4,096 devices pays what one with
  /// 64 pays, and the cost does not grow with completed requests.
  func testDeviceRequestCostDoesNotGrowWithThePlaneOrWithHistory() {
    func measure(_ count: UInt16) -> (first: UInt64, last: UInt64) {
      let machine = Machine((1...count).map { hardware($0, parent: $0 == 1 ? nil : 1) })
      let plane = machine.plane()!
      var driver = machine.driver()
      var link = Instant()
      let target = machine.id(count)
      var batches: [UInt64] = []
      var failures = 0
      for _ in 0..<8 {
        let start = Self.nanoseconds()
        for _ in 0..<20_000 {
          guard let node = plane.node(of: target),
            driver.suspend(node: node, reason: .suspendToIdle, link: &link),
            driver.resume(node: node, reason: .suspendToIdle, link: &link)
          else {
            failures += 1
            continue
          }
        }
        batches.append(Self.nanoseconds() - start)
      }
      XCTAssertEqual(failures, 0)
      return (batches[..<4].min()!, batches[4...].min()!)
    }
    let small = measure(64)
    let large = measure(4_096)
    print("device suspend+resume: \(Double(large.last) / 20_000) ns at 4096 devices, \(Double(small.last) / 20_000) ns at 64")
    XCTAssertLessThanOrEqual(large.last, small.last * 3 + 1_000_000)
    XCTAssertLessThanOrEqual(large.last, large.first * 3)
  }

  /// Building the plane is one pass over the registry: sixteen times the
  /// devices cost about sixteen times as much, not two hundred and fifty-six.
  func testPlaneConstructionIsLinearInTheDevices() {
    func measure(_ count: UInt16) -> UInt64 {
      let machine = Machine((1...count).map { hardware($0, parent: $0 == 1 ? nil : $0 - 1) })
      var best = UInt64.max
      for _ in 0..<12 {
        let start = Self.nanoseconds()
        guard let plane = machine.plane() else { return 0 }
        best = min(best, Self.nanoseconds() - start)
        let nodes = plane.nodes
        let edges = plane.dependencies.count
        XCTAssertEqual(nodes, Int(count))
        XCTAssertEqual(edges, Int(count) - 1)
      }
      return best
    }
    let small = measure(256)
    let large = measure(4_096)
    print("plane build: \(small) ns for 256 devices, \(large) ns for 4096")
    XCTAssertGreaterThan(small, 0)
    XCTAssertLessThanOrEqual(large, small * 64 + 1_000_000)
  }
}
