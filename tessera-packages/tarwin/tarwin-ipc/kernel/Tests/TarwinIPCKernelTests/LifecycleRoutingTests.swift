import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIPCKernel
import TarwinIPCObservers
import TarwinIPCServices
import TarwinObject
import TarwinSync
import TarwinSyscall
import XCTest

/// The production object-lifecycle routing (`KernelObjectLifecycle`): the
/// fan-out a kernel machine performs from its `CallMachine` and
/// `PortCallMachine` hooks to the IPC object spaces. The whole kernel test
/// suite exercises it positively because the host machine routes through
/// it; these tests pin the discriminations and the termination half that
/// the suites do not isolate.
final class LifecycleRoutingTests: XCTestCase {
  private struct AllowAll: RingPollingPolicy {
    func allowsDedicatedPolling(process: UInt64, cpu: UInt32) -> Bool { true }
  }

  private func machine(_ host: Host) -> Host.Machine {
    Host.Machine(host: host, threadSlot: 0, cpuSlot: 0, objectWait: false)
  }

  /// `destroy` routing claims exactly the objects the IPC spaces own: a
  /// header no slab holds is foreign, so the machine would send it to the
  /// rest of the kernel.
  func testDestroyRefusesObjectsNoIpcSpaceOwns() {
    let host = Host(channels: 1)
    let foreign = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    foreign.initialize(
      to: ObjectHeader(
        source: host.koids.pointee, ownerJob: 0, kind: TarwinKind.memory,
        maximumRights: TarwinRights.defaultCreated)!)
    XCTAssertFalse(host.lifecycle.destroyedObject(UnsafePointer(foreign)))
    foreign.deallocate()
  }

  /// A channel end's or a port's destruction is claimed through the
  /// routing, so the machine never asks the rest of the kernel to tear an
  /// IPC object down. Timer objects reach the same routing through the
  /// close tests of `TimerSpaceTests`, whose host machine forwards here.
  func testDestroyClaimsChannelAndPortObjects() {
    let host = Host(channels: 2, ports: 2)

    guard let channelSlot = host.channels.pointee.create(ownerJob: 0) else {
      return XCTFail("the channel pool is empty at boot")
    }
    let ends = host.channels.pointee.ends(of: channelSlot)
    XCTAssertTrue(host.lifecycle.destroyedObject(ends.a))
    XCTAssertTrue(host.lifecycle.destroyedObject(ends.b))

    guard let portSlot = host.ports.pointee.create(ownerJob: 0) else {
      return XCTFail("the port pool is empty at boot")
    }
    XCTAssertTrue(host.lifecycle.destroyedObject(host.ports.pointee.header(of: portSlot)))
  }

  /// `Port.cancel` routing reaches exactly the operation's owner: cancelling
  /// the observer's key leaves the timer armed on the same port, and
  /// cancelling the timer's key leaves the observer armed.
  func testCancelDiscriminatesObserverAndTimerOperations() {
    let host = Host(channels: 1)
    host.manualClock.store(1000, ordering: .relaxed)
    var kernel = NameKernel(host, host.process(handles: 16))
    let port = kernel.port()
    let event = kernel.event()
    let timer = kernel.timers.timer()
    XCTAssertEqual(
      kernel.observers.observe(event, TarwinSignal.user0, .repeating, port: port, key: 5), 0)
    XCTAssertEqual(kernel.timers.set(timer, at: 5000, port: port, key: 6), 0)

    // Cancelling the observer's key ends only the observer.
    XCTAssertEqual(kernel.observers.call(TarwinCall.portCancel, [port, 5]).status, 0)
    let cancelledObserver = kernel.take(port)
    XCTAssertEqual(cancelledObserver.map(\.key), [5])
    XCTAssertNotEqual(cancelledObserver.first?.error, 0)
    XCTAssertEqual(host.observers.pointee.observedCount, 0)
    host.manualClock.store(4999, ordering: .relaxed)
    kernel.timers.fire()
    XCTAssertEqual(kernel.take(port), [])
    host.manualClock.store(5000, ordering: .relaxed)
    kernel.timers.fire()
    XCTAssertEqual(kernel.take(port).map(\.key), [6])

    // Cancelling the timer's key ends only the timer.
    host.manualClock.store(1000, ordering: .relaxed)
    XCTAssertEqual(kernel.timers.set(timer, at: 5000, port: port, key: 7), 0)
    XCTAssertEqual(
      kernel.observers.observe(event, TarwinSignal.user0, .once, port: port, key: 8), 0)
    XCTAssertEqual(kernel.observers.call(TarwinCall.portCancel, [port, 7]).status, 0)
    let cancelledTimer = kernel.take(port)
    XCTAssertEqual(cancelledTimer.map(\.key), [7])
    XCTAssertNotEqual(cancelledTimer.first?.error, 0)
    kernel.signal(event)
    XCTAssertEqual(
      kernel.take(port), [Taken(key: 8, error: 0, signals: UInt64(TarwinSignal.user0))])
    host.manualClock.store(9000, ordering: .relaxed)
    kernel.timers.fire()
    XCTAssertEqual(kernel.take(port), [])
  }

  /// Termination routing revokes the dead service's polling grant (Tarwin
  /// §10.5 rule 2): the CPU leaves the directory and a second termination
  /// of the same process has nothing to revoke.
  func testTerminationRevokesThePollingGrant() {
    let host = Host(channels: 1, pollCPUs: 1)
    let process = host.process(handles: 8)
    let space = host.polling!
    XCTAssertEqual(
      space.pointee.grant(
        process: process.pointee.header, cpu: 0, policy: AllowAll(), machine: machine(host)),
      .admitted(.granted))
    XCTAssertEqual(space.pointee.pollingCPU(of: process.pointee.koid), 0)
    XCTAssertEqual(
      host.lifecycle.processTerminated(process: process.pointee.koid, machine: machine(host)),
      .released(cpu: 0))
    XCTAssertNil(space.pointee.pollingCPU(of: process.pointee.koid))
    XCTAssertEqual(
      host.lifecycle.processTerminated(process: process.pointee.koid, machine: machine(host)),
      .notGranted)
  }

  /// A kernel without dedicated polling has nothing to revoke; the routing
  /// answers nil rather than inventing a space.
  func testTerminationWithoutPollingAnswersNil() {
    let host = Host(channels: 1)
    let process = host.process(handles: 8)
    XCTAssertNil(host.lifecycle.processTerminated(process: process.pointee.koid, machine: machine(host)))
  }

  /// While the kernel-owned boot window is live, process termination is also
  /// boot-service death attribution: the exact registration is withdrawn in
  /// the same lifecycle edge, its name reaches pinned report storage, and a
  /// repeated termination cannot kill the service twice.
  func testTerminationAttributesAndWithdrawsBootServiceExactlyOnce() {
    let slots = UnsafeMutableBufferPointer<BootServiceSlot>.allocate(capacity: 2)
    slots.initialize(repeating: BootServiceSlot())
    let nameBuckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 2)
    nameBuckets.initialize(repeating: -1)
    let endpointBuckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 2)
    endpointBuckets.initialize(repeating: -1)
    let processBuckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 2)
    processBuckets.initialize(repeating: -1)
    let registry = UnsafeMutablePointer<BootServiceTable>.allocate(capacity: 1)
    registry.initialize(
      to: BootServiceTable(
        slots: slots, nameBuckets: nameBuckets, endpointBuckets: endpointBuckets,
        processBuckets: processBuckets)!)
    let reportStorage = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 64)
    reportStorage.initialize(repeating: 0)
    let bootLock = UnsafeMutablePointer<KernelSpinLock>.allocate(capacity: 1)
    bootLock.initialize(to: KernelSpinLock())
    defer {
      bootLock.deinitialize(count: 1)
      bootLock.deallocate()
      reportStorage.deallocate()
      registry.deinitialize(count: 1)
      registry.deallocate()
      processBuckets.deallocate()
      endpointBuckets.deallocate()
      nameBuckets.deallocate()
      slots.deallocate()
    }

    let host = Host(channels: 1)
    let process = host.process(handles: 8)
    let endpoint = UInt64(0x51e5e5)
    let serviceName = Array("tessera.storage".utf8)
    let registration = serviceName.withUnsafeBytes { name -> BootServiceRegistration? in
      guard case .registered(let registration) = registry.pointee.register(
        name: name, process: process.pointee.koid, endpoint: endpoint)
      else { return nil }
      return registration
    }
    guard let registration else { return XCTFail("boot service registration failed") }
    let lifecycle = KernelObjectLifecycle(
      channels: UnsafePointer(host.channels), ports: UnsafePointer(host.ports),
      observers: UnsafePointer(host.observers), timers: UnsafePointer(host.timers),
      bootServices: registry, bootServicesLock: UnsafePointer(bootLock))

    var outcome = BootServiceDeathOutcome.notBootService
    withUnsafeMutablePointer(to: &outcome) { outcomePointer in
      XCTAssertNil(
        lifecycle.processTerminated(
          process: process.pointee.koid, machine: machine(host),
          bootDeathReport: reportStorage, bootServiceDeath: outcomePointer))
    }
    guard case .bootService(let dead, nameLength: let length) = outcome,
      length == serviceName.count
    else {
      return XCTFail("boot-service death was not attributed exactly")
    }
    XCTAssertEqual(dead, registration)
    XCTAssertEqual(Array(reportStorage.prefix(serviceName.count)), serviceName)
    XCTAssertNil(registry.pointee.lookupProcess(process.pointee.koid))

    withUnsafeMutablePointer(to: &outcome) { outcomePointer in
      _ = lifecycle.processTerminated(
        process: process.pointee.koid, machine: machine(host),
        bootServiceDeath: outcomePointer)
    }
    XCTAssertEqual(outcome, .notBootService)
  }

  /// The endpoint half of boot-service death attribution is wired into object
  /// destruction: a kernel-held bootstrap peer end still discoverable through
  /// the registry is named and withdrawn exactly once when its object dies.
  func testDestroyingRegisteredBootEndpointAttributesItExactlyOnce() {
    let slots = UnsafeMutableBufferPointer<BootServiceSlot>.allocate(capacity: 2)
    slots.initialize(repeating: BootServiceSlot())
    let nameBuckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 2)
    nameBuckets.initialize(repeating: -1)
    let endpointBuckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 2)
    endpointBuckets.initialize(repeating: -1)
    let processBuckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 2)
    processBuckets.initialize(repeating: -1)
    let registry = UnsafeMutablePointer<BootServiceTable>.allocate(capacity: 1)
    registry.initialize(
      to: BootServiceTable(
        slots: slots, nameBuckets: nameBuckets, endpointBuckets: endpointBuckets,
        processBuckets: processBuckets)!)
    let reportStorage = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 64)
    reportStorage.initialize(repeating: 0)
    let bootLock = UnsafeMutablePointer<KernelSpinLock>.allocate(capacity: 1)
    bootLock.initialize(to: KernelSpinLock())
    defer {
      bootLock.deinitialize(count: 1)
      bootLock.deallocate()
      reportStorage.deallocate()
      registry.deinitialize(count: 1)
      registry.deallocate()
      processBuckets.deallocate()
      endpointBuckets.deallocate()
      nameBuckets.deallocate()
      slots.deallocate()
    }

    let host = Host(channels: 1)
    guard let channelSlot = host.channels.pointee.create(ownerJob: 0) else {
      return XCTFail("the channel pool is empty at boot")
    }
    let ends = host.channels.pointee.ends(of: channelSlot)
    let endpoint = ends.a.pointee.koid
    let serviceName = Array("tessera.time".utf8)
    let registration = serviceName.withUnsafeBytes { name -> BootServiceRegistration? in
      guard case .registered(let registration) = registry.pointee.register(
        name: name, process: 991, endpoint: endpoint)
      else { return nil }
      return registration
    }
    guard let registration else { return XCTFail("boot service registration failed") }
    let lifecycle = KernelObjectLifecycle(
      channels: UnsafePointer(host.channels), ports: UnsafePointer(host.ports),
      observers: UnsafePointer(host.observers), timers: UnsafePointer(host.timers),
      bootServices: registry, bootServicesLock: UnsafePointer(bootLock))

    var outcome = BootServiceDeathOutcome.notBootService
    withUnsafeMutablePointer(to: &outcome) { outcomePointer in
      XCTAssertTrue(
        lifecycle.destroyedObject(
          ends.a, bootDeathReport: reportStorage, bootServiceDeath: outcomePointer))
    }
    guard case .bootService(let dead, nameLength: let length) = outcome,
      length == serviceName.count
    else {
      return XCTFail("boot endpoint destruction was not attributed exactly")
    }
    XCTAssertEqual(dead, registration)
    XCTAssertEqual(Array(reportStorage.prefix(serviceName.count)), serviceName)
    XCTAssertNil(registry.pointee.lookupEndpoint(endpoint))
    XCTAssertEqual(registry.pointee.count, 0)

    withUnsafeMutablePointer(to: &outcome) { outcomePointer in
      XCTAssertTrue(
        lifecycle.destroyedObject(ends.a, bootServiceDeath: outcomePointer))
    }
    XCTAssertEqual(outcome, .notBootService)
  }

  /// Consumption, not object destruction, is the ownership handoff. Once the
  /// boot wiring has published the peer end in a startup message, destroying
  /// that object later is the consumer's ordinary channel lifecycle and must
  /// not withdraw the still-live service registration.
  func testDestroyingConsumedBootEndpointIsNotAttributed() {
    let slots = UnsafeMutableBufferPointer<BootServiceSlot>.allocate(capacity: 2)
    slots.initialize(repeating: BootServiceSlot())
    let nameBuckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 2)
    nameBuckets.initialize(repeating: -1)
    let endpointBuckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 2)
    endpointBuckets.initialize(repeating: -1)
    let processBuckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 2)
    processBuckets.initialize(repeating: -1)
    let registry = UnsafeMutablePointer<BootServiceTable>.allocate(capacity: 1)
    registry.initialize(
      to: BootServiceTable(
        slots: slots, nameBuckets: nameBuckets, endpointBuckets: endpointBuckets,
        processBuckets: processBuckets)!)
    let bootLock = UnsafeMutablePointer<KernelSpinLock>.allocate(capacity: 1)
    bootLock.initialize(to: KernelSpinLock())
    defer {
      bootLock.deinitialize(count: 1)
      bootLock.deallocate()
      registry.deinitialize(count: 1)
      registry.deallocate()
      processBuckets.deallocate()
      endpointBuckets.deallocate()
      nameBuckets.deallocate()
      slots.deallocate()
    }

    let host = Host(channels: 1)
    guard let channelSlot = host.channels.pointee.create(ownerJob: 0) else {
      return XCTFail("the channel pool is empty at boot")
    }
    let ends = host.channels.pointee.ends(of: channelSlot)
    let endpoint = ends.a.pointee.koid
    let serviceName = Array("tessera.storage".utf8)
    let registration = serviceName.withUnsafeBytes { name -> BootServiceRegistration? in
      guard case .registered(let registration) = registry.pointee.register(
        name: name, process: 992, endpoint: endpoint)
      else { return nil }
      return registration
    }
    guard let registration else { return XCTFail("boot service registration failed") }
    XCTAssertTrue(registry.pointee.consumeEndpoint(token: registration.token))
    let lifecycle = KernelObjectLifecycle(
      channels: UnsafePointer(host.channels), ports: UnsafePointer(host.ports),
      observers: UnsafePointer(host.observers), timers: UnsafePointer(host.timers),
      bootServices: registry, bootServicesLock: UnsafePointer(bootLock))

    var outcome = BootServiceDeathOutcome.bootService(registration, nameLength: 0)
    withUnsafeMutablePointer(to: &outcome) { outcomePointer in
      XCTAssertTrue(lifecycle.destroyedObject(ends.a, bootServiceDeath: outcomePointer))
    }
    XCTAssertEqual(outcome, .notBootService)
    XCTAssertEqual(registry.pointee.count, 1)
    XCTAssertNotNil(registry.pointee.lookupProcess(992))
  }
}
