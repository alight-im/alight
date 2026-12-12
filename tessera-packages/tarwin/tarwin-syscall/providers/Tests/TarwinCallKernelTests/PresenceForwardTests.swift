import Foundation
import TarwinABI
@testable import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

private let invalidArgument = syscallStatus(1, 1)
private let invalidHandle = syscallStatus(2, 1)
private let wrongType = syscallStatus(3, 1)
private let accessDenied = syscallStatus(4, 1)
private let notFound = syscallStatus(20, 1)
private let notMainProcess = syscallStatus(52, 1)

/// An application's main process with its Presence, a document it can read,
/// a port, and a helper process it launched into a job of its own.
struct PresenceWorld {
  let host: Host
  let app: UnsafeMutablePointer<ProcessCallState>
  let presenceObject: UnsafePointer<ObjectHeader>
  let nodeObject: UnsafePointer<ObjectHeader>
  let portObject: UnsafePointer<ObjectHeader>
  let helperState: UnsafeMutablePointer<ProcessCallState>
  let presence, node, port, helper: UInt64
  /// Where the token, the picker options and the names are in user memory.
  let token = Host.userBase + 64 * 8
  let options = Host.userBase + 80 * 8
  let text = Host.userBase + 128 * 8

  init(jobs: Int = 16, processes: Int = 16, nesting: Int = 1) {
    host = Host(events: 4, jobs: jobs, processes: processes, lanes: 0)
    app = host.process(handles: 64)
    app.pointee.identity = ProcessIdentity(appId: 0xA99, isMain: true)
    presenceObject = host.make(
      TarwinKind.presence, rights: TarwinRights.grant | TarwinRights.inspect)
    presence = host.install(
      presenceObject, rights: TarwinRights.grant | TarwinRights.inspect, in: app)
    nodeObject = host.make(TarwinKind.node, rights: TarwinRights.genericMask)
    node = host.install(nodeObject, rights: TarwinRights.read, in: app)
    portObject = host.make(TarwinKind.port, rights: TarwinRights.defaultCreated)
    port = host.install(portObject, rights: TarwinRights.write, in: app)
    // The helper: `nesting` jobs below the application's.
    var parent = host.install(host.tasks.pointee.rootJob, in: app)
    var kernel = taskCalls(host, app)
    var job = host.tasks.pointee.rootJob
    for _ in 0..<nesting {
      let made = kernel.call(TarwinCall.jobCreate, [parent, host.policy()])
      XCTAssertEqual(made.status, 0)
      parent = made.first
      job = host.object(made.first, of: app)
    }
    helperState = host.process(handles: 4, in: job)
    helper = host.install(helperState.pointee.header, rights: TarwinRights.manage, in: app)
    for index in 0..<4 { host.words[64 + index] = 0x1111 * UInt64(index + 1) }
  }

  func call(
    _ number: UInt64, _ arguments: [UInt64], from process: UnsafeMutablePointer<ProcessCallState>? = nil
  ) -> CallResult {
    var calls = PresenceCalls(context: host.taskContext(process ?? app))
    return calls.call(number, arguments)
  }

  func grantRequest(
    presence: UInt64? = nil, target: UInt64? = nil,
    rights: UInt64 = TarwinRights.read | TarwinRights.write, forProcess: UInt64 = 0,
    token: UInt64? = nil, port: UInt64? = nil,
    from process: UnsafeMutablePointer<ProcessCallState>? = nil
  ) -> CallResult {
    call(
      TarwinCall.grantRequest,
      [
        presence ?? self.presence, target ?? node, rights, 1, forProcess, token ?? self.token,
        port ?? self.port, 77,
      ], from: process)
  }

  /// Write picker options and return the call's arguments.
  func picker(
    rights: UInt64 = TarwinRights.read, lifetime: UInt32 = 1, flags: UInt32 = 0,
    forProcess: UInt64 = 0, start: UInt64 = 0, name: (UInt64, UInt64) = (0, 0),
    title: (UInt64, UInt64) = (0, 0), reserved: UInt64 = 0
  ) -> [UInt64] {
    let at = 80
    host.words[at] = rights
    host.words[at + 1] = UInt64(flags) << 32 | UInt64(lifetime)
    host.words[at + 2] = forProcess
    host.words[at + 3] = start
    host.words[at + 4] = name.0
    host.words[at + 5] = name.1
    host.words[at + 6] = 0
    host.words[at + 7] = 0
    host.words[at + 8] = title.0
    host.words[at + 9] = title.1
    host.words[at + 10] = reserved
    host.words[at + 11] = 0
    return [presence, 4, options, token, port, 78]
  }
}

/// LibTessera §14 over the kernel's task space: what the kernel proves about
/// a grant, picker or authorization call before the Presence service sees it.
final class PresenceForwardTests: XCTestCase {
  /// The service receives the objects by identity, the rights the caller's
  /// handle carries, and the token as the caller's memory held it.
  func testAGrantRequestReachesTheServiceWithTheObjectsItNamed() {
    let world = PresenceWorld()
    XCTAssertEqual(world.grantRequest().status, 0)

    let forwarded = world.host.forwardedPresence()
    XCTAssertEqual(forwarded.count, 1)
    let request = forwarded[0].request
    XCTAssertEqual(request.number, TarwinCall.grantRequest)
    XCTAssertEqual(request.process, world.app.pointee.koid)
    XCTAssertEqual(request.appId, 0xA99)
    XCTAssertEqual(request.presence, world.presenceObject.pointee.koid)
    XCTAssertEqual(request.target, world.nodeObject.pointee.koid)
    XCTAssertEqual(request.targetRights, TarwinRights.read)
    XCTAssertEqual(request.port, world.portObject.pointee.koid)
    XCTAssertEqual(request.child, 0)
    XCTAssertEqual((0..<4).map { request.token[$0] }, (0..<4).map { world.host.words[64 + $0] })
    XCTAssertEqual(forwarded[0].words.last, 77)
  }

  /// A request that would drop a right the handle already carries widens
  /// nothing (LibTessera §14.3: rights not a superset of the current ones).
  func testAGrantRequestMustAskForAtLeastWhatTheHandleCarries() {
    let world = PresenceWorld()
    XCTAssertEqual(world.grantRequest(rights: TarwinRights.write).status, invalidArgument)
    XCTAssertTrue(world.host.forwardedPresence().isEmpty)
  }

  /// Only an application's main process raises authority through the user:
  /// any other process is refused whatever it passes as its Presence.
  func testAProcessThatIsNotMainIsRefused() {
    let world = PresenceWorld()
    let helperPort = world.host.install(world.portObject, rights: TarwinRights.write, in: world.helperState)
    for name in [0, 0x1234, helperPort] as [UInt64] {
      XCTAssertEqual(
        world.grantRequest(presence: name, port: helperPort, from: world.helperState).status,
        notMainProcess)
    }
    XCTAssertTrue(world.host.forwardedPresence().isEmpty)
  }

  /// The Presence, the target and the port are each proved by type and
  /// rights before anything is forwarded.
  func testHandlesAreProvedBeforeTheServiceIsAsked() {
    let world = PresenceWorld()
    XCTAssertEqual(world.grantRequest(presence: 0x7777).status, invalidHandle)
    XCTAssertEqual(world.grantRequest(presence: world.node).status, wrongType)
    XCTAssertEqual(world.grantRequest(target: world.port).status, wrongType)
    XCTAssertEqual(world.grantRequest(port: world.node).status, wrongType)
    // A Presence without Grant lists but does not ask.
    let listing = world.host.install(world.presenceObject, rights: TarwinRights.inspect, in: world.app)
    XCTAssertEqual(world.grantRequest(presence: listing).status, accessDenied)
    // A port the caller cannot post to.
    let readOnly = world.host.install(world.portObject, rights: TarwinRights.read, in: world.app)
    XCTAssertEqual(world.grantRequest(port: readOnly).status, accessDenied)
    XCTAssertTrue(world.host.forwardedPresence().isEmpty)

    XCTAssertEqual(
      world.call(TarwinCall.grantList, [listing, world.text, 256, world.port, 5]).status, 0)
    XCTAssertEqual(world.host.forwardedPresence().count, 1)
  }

  /// Fixed trap input is answered before mutable handle evidence can be
  /// probed. These are the same malformed words the independent edge oracle
  /// puts in its first phase, here through the production task context.
  func testFixedInputIsRefusedBeforeHandleEvidence() {
    let world = PresenceWorld()
    XCTAssertEqual(world.grantRequest(presence: 0x7777, rights: 0).status, invalidArgument)

    var picker = world.picker()
    picker[0] = 0x7777
    picker[1] = 6
    XCTAssertEqual(world.call(TarwinCall.pickerPresent, picker).status, invalidArgument)

    XCTAssertEqual(
      world.call(TarwinCall.grantList, [0x7777, world.text, UInt64(UInt32.max) + 1, world.port, 5])
        .status,
      invalidArgument)
    XCTAssertEqual(
      world.call(
        TarwinCall.authorizationRequest,
        [0x7777, world.text, 0, world.text + 32, 8, 0, world.token, world.port, 9]
      ).status,
      invalidArgument)
    XCTAssertTrue(world.host.forwardedPresence().isEmpty)
  }

  /// A token outside the caller's memory is refused; one inside the range
  /// that cannot be read is refused as well.
  func testATokenThatCannotBeReadIsRefused() {
    let world = PresenceWorld()
    XCTAssertEqual(world.grantRequest(token: 0x10).status, invalidArgument)
    XCTAssertEqual(world.grantRequest(token: 0x4000_0000).status, invalidArgument)
    XCTAssertTrue(world.host.forwardedPresence().isEmpty)
  }

  /// A main process brokers for a process it manages in its job tree, at
  /// any depth, and the service learns which process that is.
  func testAManagedProcessInTheJobTreeIsBrokeredFor() {
    for nesting in [0, 1, 5] {
      let world = PresenceWorld(nesting: nesting)
      XCTAssertEqual(world.grantRequest(forProcess: world.helper).status, 0)
      XCTAssertEqual(
        world.host.forwardedPresence().map(\.request.child), [world.helperState.pointee.koid])
    }
  }

  /// A process outside the caller's job tree is not brokered for, even with
  /// Manage on it; nor is one inside it without Manage, nor a handle that
  /// is not a process.
  func testAProcessOutsideTheJobTreeIsNotBrokeredFor() {
    let world = PresenceWorld()
    // An application in a job beside the root's processes asks for one of
    // the root's.
    let rootHandle = world.host.install(world.host.tasks.pointee.rootJob, in: world.app)
    var kernel = taskCalls(world.host, world.app)
    let side = kernel.call(TarwinCall.jobCreate, [rootHandle, world.host.policy()])
    let other = world.host.process(handles: 16, in: world.host.object(side.first, of: world.app))
    other.pointee.identity = ProcessIdentity(appId: 0xB00, isMain: true)
    let presence = world.host.install(
      world.presenceObject, rights: TarwinRights.grant | TarwinRights.inspect, in: other)
    let node = world.host.install(world.nodeObject, rights: TarwinRights.read, in: other)
    let port = world.host.install(world.portObject, rights: TarwinRights.write, in: other)
    let outside = world.host.install(world.app.pointee.header, rights: TarwinRights.manage, in: other)
    XCTAssertEqual(
      world.grantRequest(
        presence: presence, target: node, forProcess: outside, port: port, from: other
      ).status, accessDenied)

    let unmanaged = world.host.install(
      world.helperState.pointee.header, rights: TarwinRights.inspect, in: world.app)
    XCTAssertEqual(world.grantRequest(forProcess: unmanaged).status, accessDenied)
    XCTAssertEqual(world.grantRequest(forProcess: world.node).status, wrongType)
    XCTAssertEqual(world.grantRequest(forProcess: 0x9999).status, invalidHandle)
    XCTAssertTrue(world.host.forwardedPresence().isEmpty)
  }

  /// The picker's options are copied once and validated: the service gets
  /// the copy, with the process and the start location by identity.
  func testAPickerReachesTheServiceWithItsOptions() {
    let world = PresenceWorld()
    let arguments = world.picker(
      flags: 1, forProcess: world.helper, start: world.node, name: (world.text, 12),
      title: (world.text + 64, 20))
    XCTAssertEqual(world.call(TarwinCall.pickerPresent, arguments).status, 0)

    let request = world.host.forwardedPresence()[0].request
    XCTAssertEqual(request.child, world.helperState.pointee.koid)
    XCTAssertEqual(request.start, world.nodeObject.pointee.koid)
    XCTAssertEqual(request.options[0], TarwinRights.read)
    XCTAssertEqual(request.options[4], world.text)
    XCTAssertEqual(request.options[5], 12)
    XCTAssertEqual(request.options[9], 20)
    // Handle names mean nothing to the service.
    XCTAssertEqual(request.options[2], 0)
    XCTAssertEqual(request.options[3], 0)
  }

  /// Options the kernel can see are wrong never reach the service.
  func testPickerOptionsAreValidated() {
    let world = PresenceWorld()
    for index in 0..<6 {
      // Each case writes the options again: they share the user words.
      let arguments: [UInt64]
      switch index {
      case 0: arguments = world.picker(rights: 0)
      case 1: arguments = world.picker(lifetime: 3)
      case 2: arguments = world.picker(flags: 4)
      case 3: arguments = world.picker(reserved: 1)
      case 4: arguments = world.picker(name: (0x10, 8))
      default: arguments = world.picker(title: (world.text, 1 << 20))
      }
      XCTAssertEqual(world.call(TarwinCall.pickerPresent, arguments).status, invalidArgument, "\(index)")
    }
    XCTAssertEqual(
      world.call(TarwinCall.pickerPresent, world.picker(start: world.port)).status, wrongType)
    XCTAssertEqual(
      world.call(TarwinCall.pickerPresent, world.picker(forProcess: world.node)).status, wrongType)
    XCTAssertTrue(world.host.forwardedPresence().isEmpty)
  }

  /// The calls that name a grant and no Presence are open to any process;
  /// the others carry the session and, where they have one, the token.
  func testEveryCallIsForwardedWithWhatItNames() {
    let world = PresenceWorld()
    let helperPort = world.host.install(world.portObject, rights: TarwinRights.write, in: world.helperState)
    XCTAssertEqual(
      world.call(TarwinCall.grantRelease, [1, 2, helperPort, 9], from: world.helperState).status, 0)
    XCTAssertEqual(
      world.call(TarwinCall.grantInfo, [1, 2, world.text, 128, helperPort, 9], from: world.helperState)
        .status, 0)
    XCTAssertEqual(world.call(TarwinCall.grantRestore, [world.presence, 1, 2, world.port, 9]).status, 0)
    XCTAssertEqual(
      world.call(
        TarwinCall.authorizationRequest,
        [world.presence, world.text, 16, world.text + 32, 8, world.helper, world.token, world.port, 9]
      ).status, 0)
    XCTAssertEqual(
      world.call(
        TarwinCall.settingsRedirect, [world.presence, world.text, 16, world.token, world.port, 9]
      ).status, 0)

    let requests = world.host.forwardedPresence().map(\.request)
    XCTAssertEqual(
      requests.map(\.number),
      [
        TarwinCall.grantRelease, TarwinCall.grantInfo, TarwinCall.grantRestore,
        TarwinCall.authorizationRequest, TarwinCall.settingsRedirect,
      ])
    let session = world.presenceObject.pointee.koid
    XCTAssertEqual(requests.map(\.presence), [0, 0, session, session, session])
    XCTAssertEqual(requests.map(\.process)[0], world.helperState.pointee.koid)
    XCTAssertEqual(requests[3].child, world.helperState.pointee.koid)
    XCTAssertEqual(requests.map { $0.token[0] != 0 }, [false, false, false, true, true])
  }

  /// x64 passes five of Grant.request's eight words in registers and the
  /// other three in its Appendix A.3 block. The production task context copies
  /// that block through the machine's fault-recoverable user access before the
  /// provider proves or forwards anything.
  func testGrantRequestDispatchesItsX64TailThroughTheMachineCopy() {
    let world = PresenceWorld()
    let words: [UInt64] = [
      world.presence, world.node, TarwinRights.read | TarwinRights.write, 1, 0,
      world.token, world.port, 77,
    ]
    let tailIndex = 160
    let tailAt = Host.userBase + UInt64(tailIndex * 8)
    for index in 0..<3 { world.host.words[tailIndex + index] = words[5 + index] }
    var calls = PresenceCalls(context: world.host.taskContext(world.app))
    var scratch = [UInt64](repeating: 0, count: words.count)
    let registers = CallRegisters(words[0], words[1], words[2], words[3], words[4], tailAt)
    let dispatched = scratch.withUnsafeMutableBufferPointer { storage in
      dispatchCall(
        isa: .x64, savedPC: 0x1002, libraryCode: 0x1000..<0x2000,
        userRange: 0x1000..<0x1_0000_0000, number: TarwinCall.grantRequest,
        registers: registers, scratch: storage, provider: &calls)
    }
    guard case .returned(let result) = dispatched else {
      return XCTFail("the x64 grant request returns")
    }
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(world.host.forwardedPresence().count, 1)
    XCTAssertEqual(world.host.forwardedPresence()[0].words, words)

    // Inside the architectural user range but outside the harness memory is
    // still a user fault: the call is refused and nothing is forwarded.
    let faultAt = Host.userBase + UInt64(world.host.wordCount * 8)
    let faulted = scratch.withUnsafeMutableBufferPointer { storage in
      dispatchCall(
        isa: .x64, savedPC: 0x1002, libraryCode: 0x1000..<0x2000,
        userRange: 0x1000..<0x1_0000_0000, number: TarwinCall.grantRequest,
        registers: CallRegisters(words[0], words[1], words[2], words[3], words[4], faultAt),
        scratch: storage, provider: &calls)
    }
    guard case .returned(let refusal) = faulted else {
      return XCTFail("the faulting x64 grant request returns")
    }
    XCTAssertEqual(refusal.status, invalidArgument)
    XCTAssertEqual(world.host.forwardedPresence().count, 1)
  }

  /// With no Presence service connected, the service's answer is the
  /// caller's.
  func testTheServicesRefusalIsTheCallers() {
    let world = PresenceWorld()
    world.host.presenceAnswer = .notFound
    XCTAssertEqual(world.grantRequest().status, notFound)
  }

  /// A Presence closed by another thread between the provider's proof and
  /// the forwarding is not forwarded for.
  func testAHandleIsProvedAgainWhenItsIdentityIsTaken() {
    let world = PresenceWorld()
    var context = world.host.taskContext(world.app)
    XCTAssertNil(
      context.preflight(
        handle: world.presence, kind: TarwinKind.presence, need: TarwinRights.grant, port: world.port))
    var objects = calls(world.host, world.app)
    XCTAssertEqual(objects.call(TarwinCall.handleClose, [world.presence]).status, 0)
    let words: [UInt64] = [world.presence, world.node, TarwinRights.read, 1, 0, world.token, world.port, 1]
    let outcome = words.withUnsafeBufferPointer {
      context.forward(number: TarwinCall.grantRequest, words: $0)
    }
    XCTAssertEqual(outcome, .invalidHandle)
    XCTAssertTrue(world.host.forwardedPresence().isEmpty)
  }
}
