import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

/// A Launcher: a process that holds the registered `Launch` resource, the
/// root job, an executable's node and the child end of a bootstrap channel.
struct LauncherFixture {
  let host: Host
  let launcher: UnsafeMutablePointer<ProcessCallState>
  let launch, root, node, channel: UInt64
  let channelObject, nodeObject: UnsafePointer<ObjectHeader>

  init(host: Host, handles: Int = 16) {
    self.host = host
    launcher = host.process(handles: handles)
    let slots = UnsafeMutableBufferPointer<ResourceSlot>.allocate(capacity: TarwinResourceKind.kindCount)
    slots.initialize(repeating: ResourceSlot())
    let directory = UnsafeMutablePointer<ResourceDirectory>.allocate(capacity: 1)
    directory.initialize(to: ResourceDirectory(slots: slots)!)
    let resource = host.make(TarwinKind.resource, rights: ResourceDirectory.maximumRights)
    precondition(directory.pointee.register(resource.pointee, kind: .launch) == .created)
    directory.pointee.seal()
    host.tasks.pointee.bind(resources: UnsafePointer(directory))
    launch = host.install(resource, rights: ResourceDirectory.maximumRights, in: launcher)
    root = host.install(host.tasks.pointee.rootJob, in: launcher)
    nodeObject = host.make(TarwinKind.node, rights: TarwinRights.genericMask)
    node = host.install(nodeObject, rights: TarwinRights.read | TarwinRights.execute, in: launcher)
    channelObject = host.make(TarwinKind.channel, rights: TarwinRights.genericMask)
    channel = host.install(
      channelObject, rights: TarwinRights.read | TarwinRights.write | TarwinRights.transfer,
      in: launcher)
  }

  var calls: ProcessCreationCalls<Tasks> {
    ProcessCreationCalls(context: host.taskContext(launcher))
  }

  /// Write the options record and return the call's arguments.
  func arguments(
    launch: UInt64? = nil, job: UInt64? = nil, executable: UInt64? = nil, bootstrap: UInt64? = nil,
    appId: UInt64 = 0xA11, team: UInt64 = 0x7EA, entitlements: UInt64 = 0, stack: UInt64 = 0,
    source: UInt32 = 3, flags: UInt32 = 2, reserved: UInt64 = 0
  ) -> [UInt64] {
    let at = 16
    host.words[at] = executable ?? node
    host.words[at + 1] = bootstrap ?? channel
    host.words[at + 2] = appId
    host.words[at + 3] = team
    host.words[at + 4] = entitlements
    host.words[at + 5] = stack
    host.words[at + 6] = UInt64(flags) << 32 | UInt64(source)
    host.words[at + 7] = reserved
    return [launch ?? self.launch, job ?? root, Host.userBase + UInt64(at * 8)]
  }

  func child(_ handle: UInt64) -> UnsafeMutablePointer<ProcessCallState> {
    host.tasks.pointee.process(of: host.object(handle, of: launcher))!
  }
}

extension Host {
  func make(_ kind: UInt32, rights: UInt64) -> UnsafePointer<ObjectHeader> {
    let object = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    object.initialize(
      to: ObjectHeader(source: koids.pointee, ownerJob: 1, kind: kind, maximumRights: rights)!)
    return UnsafePointer(object)
  }

  func install(
    _ object: UnsafePointer<ObjectHeader>, rights: UInt64,
    in process: UnsafeMutablePointer<ProcessCallState>
  ) -> UInt64 {
    process.pointee.withTable(space: UnsafePointer(space), machine: machine(0)) { table, _ in
      guard case .installed(let name) = table.install(object, rights: rights) else { return 0 }
      return name
    }
  }

  /// Whether `name` is a handle of `process`.
  func holds(_ name: UInt64, _ process: UnsafeMutablePointer<ProcessCallState>) -> Bool {
    var context = self.context(process, thread: 0)
    if case .value = context.withObject(named: name, need: 0, { _ in 0 }) { return true }
    return false
  }
}

final class ProcessCreationTests: XCTestCase {
  /// Tarwin §11.2: the Launcher's Process.create makes a process with its
  /// identity recorded, a main thread that does not run, and the bootstrap
  /// channel as the child's handle and no longer the Launcher's;
  /// Process.start runs the main thread, once.
  func testTheLauncherCreatesASuspendedProcessAroundItsBootstrapChannel() {
    let host = Host(events: 4)
    let fixture = LauncherFixture(host: host)
    var kernel = fixture.calls

    let made = kernel.call(TarwinCall.processCreate, fixture.arguments(stack: 1 << 21))
    XCTAssertEqual(made.status, 0)
    let child = fixture.child(made.first)
    XCTAssertEqual(made.second, child.pointee.koid)
    let processObject = host.object(made.first, of: fixture.launcher)
    XCTAssertEqual(processObject.pointee.kind, TarwinKind.process)
    XCTAssertEqual(processObject.pointee.maximumRights, TarwinObjectRights.processObjectCeiling)
    let launcherRights = fixture.launcher.pointee.withTable(
      space: UnsafePointer(host.space), machine: host.machine(0)
    ) { table, lifecycle -> UInt64? in
      switch table.reader.pinWithinEpoch(made.first, kind: TarwinKind.process, need: 0) {
      case .found(let grant):
        let rights = grant.rights
        _ = grant.drop { lifecycle.retire($0) }
        return rights
      default: return nil
      }
    }
    XCTAssertEqual(launcherRights, TarwinObjectRights.processCreated)
    XCTAssertEqual(
      child.pointee.identity,
      ProcessIdentity(appId: 0xA11, team: 0x7EA, signingSource: 3, developerMode: false, isMain: true))
    let image = host.imageEvents().made.last
    XCTAssertEqual(image?.executable, fixture.nodeObject.pointee.koid)
    XCTAssertEqual(image?.stack, 1 << 21)
    XCTAssertEqual(child.pointee.initialMap, image?.map)
    // Tarwin §10.1: the loader's LibTessera range travels with the process.
    XCTAssertEqual(child.pointee.systemCallRange, 0x40_0000..<0x41_0000)

    // The main thread exists and is held.
    let main = child.pointee.mainThread
    XCTAssertEqual(host.threadEvents().prepared.last?.thread, main)
    XCTAssertEqual(host.tasks.pointee.gate(thread: main, of: child), .hold)
    XCTAssertTrue(host.threadEvents().started.isEmpty)

    // The channel moved: the Launcher's name is dead and the object lives on
    // in the child's table.
    XCTAssertFalse(host.holds(fixture.channel, fixture.launcher))
    XCTAssertFalse(host.counts().lastClosed.contains(fixture.channelObject.pointee.koid))

    XCTAssertEqual(code(kernel.call(TarwinCall.processStart, [made.first])), 0)
    XCTAssertEqual(host.threadEvents().started, [main])
    XCTAssertEqual(host.tasks.pointee.gate(thread: main, of: child), .dispatch)
    XCTAssertEqual(code(kernel.call(TarwinCall.processStart, [made.first])), 23)
    XCTAssertEqual(host.threadEvents().started, [main])

    // When the child ends, its one handle closes the channel for good and
    // its address space is released.
    var control = taskCalls(host, fixture.launcher)
    XCTAssertEqual(control.call(TarwinCall.processKill, [made.first]).status, 0)
    XCTAssertTrue(host.tasks.pointee.threadStopped(main, of: child, code: 0, machine: host.machine(0)))
    XCTAssertTrue(host.terminated(child.pointee.header))
    XCTAssertTrue(host.counts().lastClosed.contains(fixture.channelObject.pointee.koid))
    XCTAssertEqual(host.mapsReleased(), [image!.map])
  }

  /// Tarwin §10.1: a process whose image recorded no LibTessera range keeps
  /// none — the trap entry of its composition treats that as an empty range,
  /// so no system-call instruction of such a process can pass the origin
  /// check. An image that records one hands the exact interval to the
  /// process, whatever it is.
  func testTheSystemCallRangeIsTheImagesAndNoMore() {
    let host = Host(events: 4)
    host.imageSystemCallRange = nil
    let fixture = LauncherFixture(host: host)
    var kernel = fixture.calls

    // Each creation moves its bootstrap channel out of the Launcher's
    // table, so each names a fresh handle of another channel.
    func channel() -> UInt64 {
      host.install(
        host.make(TarwinKind.channel, rights: TarwinRights.genericMask),
        rights: TarwinRights.read | TarwinRights.write | TarwinRights.transfer,
        in: fixture.launcher)
    }

    let made = kernel.call(TarwinCall.processCreate, fixture.arguments(bootstrap: channel()))
    XCTAssertEqual(made.status, 0)
    XCTAssertNil(fixture.child(made.first).pointee.systemCallRange)

    host.imageSystemCallRange = 0x1_0000..<0x1_0000
    let empty = kernel.call(TarwinCall.processCreate, fixture.arguments(bootstrap: channel()))
    XCTAssertEqual(empty.status, 0)
    XCTAssertEqual(fixture.child(empty.first).pointee.systemCallRange, 0x1_0000..<0x1_0000)

    host.imageSystemCallRange = 0x6000_0000_0000..<0x6000_0001_0000
    let high = kernel.call(TarwinCall.processCreate, fixture.arguments(bootstrap: channel()))
    XCTAssertEqual(high.status, 0)
    XCTAssertEqual(
      fixture.child(high.first).pointee.systemCallRange, 0x6000_0000_0000..<0x6000_0001_0000)
  }

  /// Tarwin §10.1: the range is write-once. `Process.create` records the
  /// image's, after which a composition's own recording is refused and the
  /// first stands; a process created without one (the boot process's shape)
  /// takes the composition's recording exactly once.
  func testTheSystemCallRangeIsRecordedOnce() {
    let host = Host(events: 4)
    let fixture = LauncherFixture(host: host)
    var kernel = fixture.calls

    let made = kernel.call(
      TarwinCall.processCreate,
      fixture.arguments(bootstrap: host.install(
        host.make(TarwinKind.channel, rights: TarwinRights.genericMask),
        rights: TarwinRights.read | TarwinRights.write | TarwinRights.transfer,
        in: fixture.launcher)))
    XCTAssertEqual(made.status, 0)
    let child = fixture.child(made.first)
    XCTAssertEqual(child.pointee.systemCallRange, 0x40_0000..<0x41_0000)
    XCTAssertFalse(child.pointee.recordSystemCallRange(0x1000..<0x2000))
    XCTAssertEqual(child.pointee.systemCallRange, 0x40_0000..<0x41_0000)

    // A kernel-made process (no Launcher call, no image) records the
    // composition's range once, before its first trap.
    let boot = host.process(handles: 4)
    XCTAssertNil(boot.pointee.systemCallRange)
    XCTAssertTrue(boot.pointee.recordSystemCallRange(0x6000..<0x7000))
    XCTAssertEqual(boot.pointee.systemCallRange, 0x6000..<0x7000)
    XCTAssertFalse(boot.pointee.recordSystemCallRange(0x1000..<0x2000))
    XCTAssertEqual(boot.pointee.systemCallRange, 0x6000..<0x7000)
  }

  /// Tarwin §9.4: only the registered Launch resource authorizes creation;
  /// the job needs Manage, the executable Read | Execute and the bootstrap
  /// channel Transfer. A refused call builds nothing.
  func testOnlyTheLaunchResourceCreatesProcesses() {
    let host = Host(events: 4)
    let fixture = LauncherFixture(host: host)
    var kernel = fixture.calls

    let other = host.install(
      host.make(TarwinKind.resource, rights: ResourceDirectory.maximumRights),
      rights: ResourceDirectory.maximumRights, in: fixture.launcher)
    XCTAssertEqual(code(kernel.call(TarwinCall.processCreate, fixture.arguments(launch: other))), 4)
    XCTAssertEqual(
      code(kernel.call(TarwinCall.processCreate, fixture.arguments(launch: fixture.root))), 3)
    XCTAssertEqual(code(kernel.call(TarwinCall.processCreate, fixture.arguments(launch: 0))), 2)

    let weakJob = host.install(
      host.tasks.pointee.rootJob, rights: TarwinRights.inspect, in: fixture.launcher)
    XCTAssertEqual(code(kernel.call(TarwinCall.processCreate, fixture.arguments(job: weakJob))), 4)
    XCTAssertEqual(
      code(kernel.call(TarwinCall.processCreate, fixture.arguments(job: fixture.node))), 3)

    let unreadable = host.install(fixture.nodeObject, rights: TarwinRights.read, in: fixture.launcher)
    XCTAssertEqual(
      code(kernel.call(TarwinCall.processCreate, fixture.arguments(executable: unreadable))), 4)
    let pinnedChannel = host.install(
      fixture.channelObject, rights: TarwinRights.read | TarwinRights.write, in: fixture.launcher)
    XCTAssertEqual(
      code(kernel.call(TarwinCall.processCreate, fixture.arguments(bootstrap: pinnedChannel))), 4)
    XCTAssertEqual(
      code(kernel.call(TarwinCall.processCreate, fixture.arguments(bootstrap: fixture.node))), 3)

    // Malformed options are refused before anything is resolved from them.
    XCTAssertEqual(code(kernel.call(TarwinCall.processCreate, fixture.arguments(flags: 4))), 1)
    XCTAssertEqual(code(kernel.call(TarwinCall.processCreate, fixture.arguments(reserved: 1))), 1)
    XCTAssertEqual(code(kernel.call(TarwinCall.processCreate, fixture.arguments(source: 4))), 1)
    XCTAssertEqual(code(kernel.call(TarwinCall.processCreate, fixture.arguments(source: 0x100))), 1)
    XCTAssertEqual(
      code(kernel.call(TarwinCall.processCreate, fixture.arguments(source: 2, flags: 2))), 1)
    XCTAssertEqual(
      code(kernel.call(TarwinCall.processCreate, fixture.arguments(executable: 0))), 1)
    XCTAssertEqual(
      code(kernel.call(TarwinCall.processCreate, fixture.arguments(bootstrap: 0))), 1)
    var outside = fixture.arguments()
    outside[2] = 8
    XCTAssertEqual(code(kernel.call(TarwinCall.processCreate, outside)), 1)

    XCTAssertTrue(host.imageEvents().made.isEmpty)
    XCTAssertTrue(host.holds(fixture.channel, fixture.launcher))

    // Before the registry is bound nothing is the Launch resource.
    let unbound = Host(events: 4)
    let process = unbound.process(handles: 8)
    let resource = unbound.install(
      unbound.make(TarwinKind.resource, rights: ResourceDirectory.maximumRights),
      rights: ResourceDirectory.maximumRights, in: process)
    let root = unbound.install(unbound.tasks.pointee.rootJob, in: process)
    var bare = ProcessCreationCalls(context: unbound.taskContext(process))
    XCTAssertEqual(code(bare.call(TarwinCall.processCreate, [resource, root, Host.userBase])), 4)
  }

  /// A creation that fails leaves nothing behind: the image or the process
  /// made for it is released and the bootstrap channel is still the
  /// Launcher's.
  func testAFailedCreationLeavesTheLauncherAsItWas() {
    var limits = Host.wide
    limits.processes = 2
    let host = Host(events: 4, rootLimits: limits)
    // The Launcher's table is full with its four handles.
    let fixture = LauncherFixture(host: host, handles: 4)
    var kernel = fixture.calls

    // The loader refuses the node.
    host.imageRefusal = .notFound
    XCTAssertEqual(code(kernel.call(TarwinCall.processCreate, fixture.arguments())), 20)
    host.imageRefusal = nil

    // No room in the Launcher's table for the process handle: the process
    // that was made is ended and its address space released.
    XCTAssertEqual(code(kernel.call(TarwinCall.processCreate, fixture.arguments())), 32)
    let first = host.imageEvents().made[0].map
    XCTAssertEqual(host.mapsReleased(), [first])
    XCTAssertTrue(host.imageEvents().discarded.isEmpty)
    XCTAssertEqual(host.threadEvents().discarded.count, 1)
    XCTAssertTrue(host.holds(fixture.channel, fixture.launcher))
    XCTAssertFalse(host.counts().lastClosed.contains(fixture.channelObject.pointee.koid))

    // No stack for the main thread.
    host.stacksExhausted = true
    XCTAssertEqual(code(kernel.call(TarwinCall.processCreate, fixture.arguments())), 30)
    host.stacksExhausted = false
    XCTAssertEqual(host.mapsReleased().count, 2)

    // The job is full: the image goes back unused.
    let filler = host.process(handles: 2)
    XCTAssertEqual(code(kernel.call(TarwinCall.processCreate, fixture.arguments())), 32)
    XCTAssertEqual(host.imageEvents().discarded, [host.imageEvents().made.last!.map])
    XCTAssertEqual(host.mapsReleased().count, 2)
    XCTAssertTrue(host.holds(fixture.channel, fixture.launcher))
    _ = filler
  }

  /// Tarwin §11.2: the process holds the entitlements the Launcher derived
  /// that its executable declares, and no others.
  func testAProcessHoldsOnlyEntitlementsItsExecutableDeclares() {
    let host = Host(events: 4)
    let fixture = LauncherFixture(host: host)
    var kernel = fixture.calls
    let realtime = [UInt64(10_000), 1_000, 5_000]

    host.imageEntitlements = TarwinEntitlement.schedulingRealtime
    let declared = kernel.call(
      TarwinCall.processCreate,
      fixture.arguments(entitlements: TarwinEntitlement.schedulingRealtime))
    XCTAssertEqual(declared.status, 0)
    var entitled = threadCalls(host, fixture.child(declared.first))
    let thread = entitled.call(TarwinCall.threadCreate, launchWords())
    XCTAssertEqual(code(entitled.call(TarwinCall.threadSetRealtime, [thread.first] + realtime)), 0)

    // The Launcher did not derive it for this one.
    let second = host.install(
      host.make(TarwinKind.channel, rights: TarwinRights.genericMask),
      rights: TarwinRights.read | TarwinRights.transfer, in: fixture.launcher)
    let underived = kernel.call(TarwinCall.processCreate, fixture.arguments(bootstrap: second))
    XCTAssertEqual(underived.status, 0)
    var plain = threadCalls(host, fixture.child(underived.first))
    let other = plain.call(TarwinCall.threadCreate, launchWords())
    XCTAssertEqual(code(plain.call(TarwinCall.threadSetRealtime, [other.first] + realtime)), 5)

    // The executable does not declare it for this one.
    host.imageEntitlements = 0
    let third = host.install(
      host.make(TarwinKind.channel, rights: TarwinRights.genericMask),
      rights: TarwinRights.read | TarwinRights.transfer, in: fixture.launcher)
    let undeclared = kernel.call(
      TarwinCall.processCreate,
      fixture.arguments(bootstrap: third, entitlements: TarwinEntitlement.schedulingRealtime))
    XCTAssertEqual(undeclared.status, 0)
    var bare = threadCalls(host, fixture.child(undeclared.first))
    let last = bare.call(TarwinCall.threadCreate, launchWords())
    XCTAssertEqual(code(bare.call(TarwinCall.threadSetRealtime, [last.first] + realtime)), 5)
  }

  /// Process.start is for a process the Launcher created: one the kernel
  /// made without a main thread is not started, and the handle is checked.
  func testStartChecksTheHandleAndTheProcess() {
    let host = Host(events: 4)
    let fixture = LauncherFixture(host: host)
    var kernel = fixture.calls
    let made = host.process(handles: 4)
    let name = host.install(made.pointee.header, in: fixture.launcher)
    XCTAssertEqual(code(kernel.call(TarwinCall.processStart, [name])), 23)
    XCTAssertEqual(code(kernel.call(TarwinCall.processStart, [fixture.root])), 3)
    XCTAssertEqual(code(kernel.call(TarwinCall.processStart, [0])), 2)
    let weak = host.install(made.pointee.header, rights: TarwinRights.inspect, in: fixture.launcher)
    XCTAssertEqual(code(kernel.call(TarwinCall.processStart, [weak])), 4)
  }
}

/// Process creation at scale: making, starting and ending a process must not
/// cost more as the number of other processes in the kernel grows.
final class ProcessCreationBenchmarks: XCTestCase {
  private func cpuNanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Process.create, Process.start, Process.kill, the main thread's stop,
  /// the close of the process handle and the return of the storage.
  func testProcessCreateLifeBesideManyProcessesBenchmark() {
    var costs: [Double] = []
    for live in [100, 20_000] {
      let host = Host(events: 4, threads: 2, processes: live + 16)
      let fixture = LauncherFixture(host: host)
      for _ in 0..<live { _ = host.thread(in: host.process(handles: 2, threads: 1)) }
      var kernel = fixture.calls
      var control = taskCalls(host, fixture.launcher)
      var objects = calls(host, fixture.launcher)
      let machine = host.machine(0)
      let rounds = 5_000
      let rights = TarwinRights.read | TarwinRights.transfer
      var best = UInt64.max
      for _ in 0..<5 {
        let start = cpuNanoseconds()
        for _ in 0..<rounds {
          let channel = host.install(fixture.channelObject, rights: rights, in: fixture.launcher)
          let made = kernel.call(TarwinCall.processCreate, fixture.arguments(bootstrap: channel))
          let child = fixture.child(made.first)
          let main = child.pointee.mainThread
          _ = kernel.call(TarwinCall.processStart, [made.first])
          _ = control.call(TarwinCall.processKill, [made.first])
          host.tasks.pointee.threadStopped(main, of: child, code: 0, machine: machine)
          _ = objects.call(TarwinCall.handleClose, [made.first])
          host.space.pointee.reclaim(limit: 4)
          while let storage = host.tasks.pointee.takeReleased() {
            storage.threads.deallocate()
            storage.cells.deallocate()
          }
        }
        best = min(best, cpuNanoseconds() - start)
      }
      XCTAssertEqual(host.mapsReleased().count, rounds * 5)
      costs.append(Double(best) / Double(rounds))
      print("ProcessCreationBenchmarks.createLife beside \(live) processes: \(costs.last!) ns per cycle")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }
}
