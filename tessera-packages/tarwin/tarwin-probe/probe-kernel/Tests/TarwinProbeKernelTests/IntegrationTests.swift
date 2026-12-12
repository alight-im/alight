import TarwinABI
import TarwinCallKernel
import TarwinObject
import TarwinObjectCalls
import TarwinProbe
import TarwinProbeKernel
import TarwinSyscall
import XCTest

/// A client composed as production integrates the probe space: the machine
/// routes Probe destruction, and lifecycle maintenance is part of the object
/// provider rather than a test-only manual tick.
private struct IntegratedProbeClient {
  typealias Machine = ProbeKernelMachine<Host.Machine>

  let host: Host
  let process: UnsafeMutablePointer<ProcessCallState>
  let machine: Machine
  var calls: KernelCallContext<Machine>
  var attach: ProbeAttachCalls<KernelProbeContext<Machine>>
  var handles: ProbeLifecycleProvider<HandleCalls<KernelCallContext<Machine>>, Machine>

  init(_ host: Host, handles count: Int = 96) {
    self.host = host
    process = host.process(handles: count)
    machine = ProbeKernelMachine(
      base: host.machine(routesProbes: false), probes: UnsafePointer(host.probes))
    calls = KernelCallContext(
      space: UnsafePointer(host.space), process: process, machine: machine)
    attach = ProbeAttachCalls(
      context: KernelProbeContext(calls: calls, space: UnsafePointer(host.probes)))
    handles = ProbeLifecycleProvider(
      wrapped: HandleCalls(context: calls), machine: machine,
      probes: UnsafePointer(host.probes))
  }

  mutating func install(_ header: UnsafePointer<ObjectHeader>, rights: UInt64) -> UInt64 {
    calls.withWriter { table, _ in
      guard case .installed(let name) = table.install(header, rights: rights) else { return 0 }
      return name
    }
  }

  mutating func attachProbe(point: UInt64, image: [UInt8]) -> CallResult {
    let imageAt = Host.userBase + 64 * 8
    let user = UnsafeMutableRawPointer(host.words)
    precondition(64 * 8 + image.count <= host.wordCount * 8)
    image.withUnsafeBytes {
      user.advanced(by: 64 * 8).copyMemory(from: $0.baseAddress!, byteCount: $0.count)
    }
    return attach.call(
      TarwinCall.probeAttach,
      [install(host.probe, rights: TarwinRights.transfer | TarwinRights.inspect), 1, point, imageAt,
        UInt64(image.count), Host.userBase, 0, 0])
  }

  mutating func close(_ name: UInt64) -> CallResult {
    handles.call(TarwinCall.handleClose, [name])
  }
}

/// A client whose entire system-call surface is the reusable integration's
/// one-call composition: Probe-aware machine, attach decoder, router and
/// lifecycle wrapper. The test still uses the handle provider as the wrapped
/// half because closing the object is the lifetime edge under test.
private struct FullyComposedProbeClient {
  typealias Machine = ProbeKernelMachine<Host.Machine>
  typealias Calls = KernelCallContext<Machine>
  typealias Handles = HandleCalls<Calls>
  typealias Attach = ProbeAttachCalls<KernelProbeContext<Machine>>
  typealias Provider = ProbeLifecycleProvider<CallProviderRouter<Attach, Handles>, Machine>

  let host: Host
  let process: UnsafeMutablePointer<ProcessCallState>
  var setupCalls: Calls
  var provider: Provider

  init(_ host: Host, handles count: Int = 96) {
    let processPointer = host.process(handles: count)
    let space = UnsafePointer(host.space)
    let probes = UnsafePointer(host.probes)
    self.host = host
    process = processPointer
    let setupMachine = ProbeKernelMachine(
      base: host.machine(routesProbes: false), probes: probes)
    setupCalls = KernelCallContext(
      space: space, process: processPointer, machine: setupMachine)
    provider = ProbeKernelIntegration(probes: probes).callProvider(
      base: host.machine(routesProbes: false)
    ) { machine in
      let calls = KernelCallContext(
        space: space, process: processPointer, machine: machine)
      return (calls, HandleCalls(context: calls))
    }
  }

  mutating func install(_ header: UnsafePointer<ObjectHeader>, rights: UInt64) -> UInt64 {
    setupCalls.withWriter { table, _ in
      guard case .installed(let name) = table.install(header, rights: rights) else { return 0 }
      return name
    }
  }

  mutating func attachProbe(point: UInt64, image: [UInt8]) -> CallResult {
    let imageAt = Host.userBase + 64 * 8
    let user = UnsafeMutableRawPointer(host.words)
    precondition(64 * 8 + image.count <= host.wordCount * 8)
    image.withUnsafeBytes {
      user.advanced(by: 64 * 8).copyMemory(from: $0.baseAddress!, byteCount: $0.count)
    }
    return provider.call(
      TarwinCall.probeAttach,
      [install(host.probe, rights: TarwinRights.transfer | TarwinRights.inspect), 1, point, imageAt,
        UInt64(image.count), Host.userBase, 0, 0])
  }

  mutating func close(_ name: UInt64) -> CallResult {
    provider.call(TarwinCall.handleClose, [name])
  }
}

final class ProbeKernelIntegrationTests: XCTestCase {
  func testMachineRoutesProbeDestructionAndProviderMaintenanceDetachesAfterClose() {
    let host = Host()
    let point = host.hooks.pointee.register(.tracepoint)!
    var client = IntegratedProbeClient(host)
    let made = client.attachProbe(
      point: point, image: signedImage(host, hook: .tracepoint, point: point))
    XCTAssertEqual(made.status, 0)
    XCTAssertEqual(host.probes.pointee.probeCount, 1)
    XCTAssertEqual(host.sealed.count, 1)
    XCTAssertTrue(host.hooks.pointee.point(point)!.pointee.armed)

    XCTAssertEqual(client.close(made.first).status, 0)
    // The close destroyed the object through ProbeKernelMachine, and the
    // provider wrapper's post-call maintenance detached it before returning
    // control to the caller: no test-only tick is involved.
    XCTAssertEqual(host.probes.pointee.pendingCount, 0)
    XCTAssertEqual(host.probes.pointee.probeCount, 0)
    XCTAssertTrue(host.sealed.isEmpty)
    XCTAssertEqual(host.destroyedElsewhere, 0)
  }

  func testHandleInstallationFailureReleasesTheNeverVisibleClaim() {
    let host = Host()
    let point = host.hooks.pointee.register(.tracepoint)!
    // One table slot is consumed by the Probe resource name that
    // `attachProbe` installs as part of the call. The new Probe object then
    // has no handle slot, exercising the transaction's failure step after
    // verification and the exclusive hook claim have already succeeded.
    var client = IntegratedProbeClient(host, handles: 1)

    let refused = client.attachProbe(
      point: point, image: signedImage(host, hook: .tracepoint, point: point))
    XCTAssertEqual(refused.status, status(33))
    XCTAssertFalse(host.hooks.pointee.point(point)!.pointee.armed)
    XCTAssertFalse(host.hooks.pointee.point(point)!.pointee.owned)
    XCTAssertEqual(host.probes.pointee.probeCount, 0)
    XCTAssertEqual(host.probes.pointee.pendingCount, 0)
    XCTAssertTrue(host.sealed.isEmpty)
  }

  func testCompleteCallProviderRoutesAttachAndCloseThroughOneMachineGeneration() {
    let host = Host()
    let point = host.hooks.pointee.register(.tracepoint)!
    var client = FullyComposedProbeClient(host)

    XCTAssertEqual(client.provider.argumentCount(for: TarwinCall.probeAttach), 8)
    XCTAssertEqual(client.provider.argumentCount(for: TarwinCall.handleClose), 1)
    XCTAssertNil(client.provider.argumentCount(for: TarwinCall.processExit))

    let made = client.attachProbe(
      point: point, image: signedImage(host, hook: .tracepoint, point: point))
    XCTAssertEqual(made.status, 0)
    XCTAssertEqual(host.probes.pointee.probeCount, 1)
    XCTAssertEqual(host.sealed.count, 1)
    XCTAssertTrue(host.hooks.pointee.point(point)!.pointee.armed)

    XCTAssertEqual(client.close(made.first).status, 0)
    // The one provider decoded attach, routed close to the wrapped handle
    // provider, ran destruction through the same Probe-aware machine and
    // settled it after that invocation. No hand-assembled adapter or tick is
    // involved in this client.
    XCTAssertEqual(host.probes.pointee.pendingCount, 0)
    XCTAssertEqual(host.probes.pointee.probeCount, 0)
    XCTAssertTrue(host.sealed.isEmpty)
    XCTAssertEqual(host.destroyedElsewhere, 0)
  }

  func testMachineForwardsNonProbeDestructionAndTimerMaintenanceDrainsProbes() {
    let host = Host()
    let point = host.hooks.pointee.register(.tracepoint)!
    var client = IntegratedProbeClient(host)

    // A non-Probe object still belongs to the base machine's owner.
    let foreign = host.object(TarwinKind.memory)
    client.machine.destroy(foreign)
    XCTAssertEqual(host.destroyedElsewhere, 1)

    let made = client.attachProbe(
      point: point, image: signedImage(host, hook: .tracepoint, point: point))
    XCTAssertEqual(made.status, 0)

    // Bypass the lifecycle provider with the underlying close path so the
    // machine has queued destruction but nobody has settled it yet.
    var directHandles = HandleCalls(context: client.calls)
    XCTAssertEqual(directHandles.call(TarwinCall.handleClose, [made.first]).status, 0)
    XCTAssertEqual(host.probes.pointee.pendingCount, 1)
    XCTAssertEqual(host.sealed.count, 1)

    let maintenance = ProbeKernelMaintenance(
      machine: client.machine, probes: UnsafePointer(host.probes))
    _ = maintenance.tick()
    XCTAssertEqual(host.probes.pointee.pendingCount, 0)
    XCTAssertEqual(host.probes.pointee.probeCount, 0)
    XCTAssertTrue(host.sealed.isEmpty)
  }

  func testLifecycleProviderPreservesUnknownCallAndCopyBehavior() {
    let host = Host()
    var client = IntegratedProbeClient(host)
    XCTAssertNil(client.handles.argumentCount(for: TarwinCall.probeAttach))
    XCTAssertEqual(client.handles.argumentCount(for: TarwinCall.handleClose), 1)
    XCTAssertEqual(client.handles.call(TarwinCall.probeAttach, []).status, status(10))

    // Number-aware user copying is delegated unchanged. A tail address outside
    // the host's user memory fails before invocation.
    var words = InlineArray<1, UInt64>(repeating: 0)
    let copied = withUnsafeMutableBytes(of: &words) { bytes in
      client.handles.copyUserWords(
        number: TarwinCall.handleClose, from: 16,
        into: UnsafeMutableBufferPointer<UInt64>(
          start: bytes.baseAddress?.assumingMemoryBound(to: UInt64.self), count: 1))
    }
    XCTAssertFalse(copied)
  }
}
