import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import XCTest

typealias Tasks = KernelTaskContext<Host.Machine>
typealias TaskCalls = CallProviderRouter<
  JobControlCalls<Tasks>,
  CallProviderRouter<
    ProcessControlCalls<Tasks>,
    CallProviderRouter<
      ProcessCurrentCalls<Tasks>,
      CallProviderRouter<
        ProcessExitCalls<Tasks>, CallProviderRouter<ThreadCurrentCalls<Tasks>, ThreadExitCalls<Tasks>>
      >
    >
  >
>

/// The task providers composed over the kernel task context, for one call.
func taskCalls(
  _ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>, thread: UInt64 = 0, slot: Int = 0
) -> TaskCalls {
  let context = host.taskContext(process, thread: thread, slot: slot)
  return CallProviderRouter(
    first: JobControlCalls(context: context),
    second: CallProviderRouter(
      first: ProcessControlCalls(context: context),
      second: CallProviderRouter(
        first: ProcessCurrentCalls(context: context),
        second: CallProviderRouter(
          first: ProcessExitCalls(context: context),
          second: CallProviderRouter(
            first: ThreadCurrentCalls(context: context),
            second: ThreadExitCalls(context: context))))))
}

extension Host {
  /// Give `process` a handle to `object`, as a launch path installs the
  /// first handles.
  func install(_ object: UnsafePointer<ObjectHeader>, in process: UnsafeMutablePointer<ProcessCallState>)
    -> UInt64
  {
    process.pointee.withTable(space: UnsafePointer(space), machine: machine(0)) { table, _ in
      guard case .installed(let name) = table.install(object, rights: TarwinRights.defaultCreated)
      else { return 0 }
      return name
    }
  }

  /// The object a handle of `process` names.
  func object(_ name: UInt64, of process: UnsafeMutablePointer<ProcessCallState>)
    -> UnsafePointer<ObjectHeader>
  {
    var context = self.context(process, thread: 0)
    guard case .value(let header) = context.withObject(named: name, need: 0, { $0 }) else {
      preconditionFailure("the handle names nothing")
    }
    return header
  }

  /// Write a job policy that states only what is given; the rest inherits.
  func policy(
    processes: UInt32 = 64, handles: UInt32 = 0, maxQos: UInt32 = 5, footprint: UInt64 = 0,
    cpuShare: UInt32 = 0
  ) -> UInt64 {
    words[0] = UInt64(processes)
    words[1] = UInt64(handles)
    words[2] = footprint
    words[3] = UInt64(maxQos) << 32 | UInt64(cpuShare)
    for index in 4..<8 { words[index] = 0 }
    return Host.userBase
  }

  func settleEpoch() {
    while space.pointee.reclaimer.outstandingCount != 0 { space.pointee.reclaim(limit: 8) }
  }

  func terminated(_ object: UnsafePointer<ObjectHeader>) -> Bool {
    object.pointee.signals & TarwinSignal.terminated != 0
  }
}

final class TaskTests: XCTestCase {
  /// Tarwin §11.1: a job made by Job.create holds processes; killing it
  /// reaches every process below it and no other, each of their threads is
  /// stopped at its next return to user mode, and once they have stopped the
  /// processes and the job signal TERMINATED.
  func testKillingAJobTerminatesTheProcessesBelowIt() {
    let host = Host(events: 4)
    let launcher = host.process(handles: 16)
    let root = host.install(host.tasks.pointee.rootJob, in: launcher)
    var kernel = taskCalls(host, launcher)

    let job = kernel.call(TarwinCall.jobCreate, [root, host.policy()])
    XCTAssertEqual(job.status, 0)
    let inner = kernel.call(TarwinCall.jobCreate, [job.first, host.policy()])
    XCTAssertEqual(inner.status, 0)
    let outside = host.process(handles: 4)
    let outsideThread = host.thread(in: outside)
    let direct = host.process(handles: 4, in: host.object(job.first, of: launcher))
    let nested = host.process(handles: 4, in: host.object(inner.first, of: launcher))
    let directThread = host.thread(in: direct)
    let nestedThread = host.thread(in: nested)
    XCTAssertEqual(host.tasks.pointee.gate(thread: directThread, of: direct), .dispatch)

    XCTAssertEqual(kernel.call(TarwinCall.jobKill, [job.first]).status, 0)
    XCTAssertEqual(Set(host.taskEvents().kicked), [direct.pointee.koid, nested.pointee.koid])
    XCTAssertEqual(host.tasks.pointee.gate(thread: directThread, of: direct), .stop)
    XCTAssertEqual(host.tasks.pointee.gate(thread: nestedThread, of: nested), .stop)
    XCTAssertEqual(host.tasks.pointee.gate(thread: outsideThread, of: outside), .dispatch)
    // A killed job admits no new process.
    let slots = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 1)
    slots.initialize(repeating: ThreadSlot())
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
    XCTAssertNil(
      host.tasks.pointee.createProcess(
        in: host.object(job.first, of: launcher), threads: slots, cells: cells, salt: 1,
        machine: host.machine(0)))
    slots.deallocate()
    cells.deallocate()

    let jobObject = host.object(job.first, of: launcher)
    let innerObject = host.object(inner.first, of: launcher)
    XCTAssertFalse(host.terminated(jobObject))
    XCTAssertTrue(host.tasks.pointee.threadStopped(nestedThread, of: nested, code: 0, machine: host.machine(0)))
    XCTAssertTrue(host.terminated(nested.pointee.header))
    XCTAssertTrue(host.terminated(innerObject))
    XCTAssertFalse(host.terminated(jobObject))
    XCTAssertTrue(host.tasks.pointee.threadStopped(directThread, of: direct, code: 0, machine: host.machine(0)))
    XCTAssertTrue(host.terminated(jobObject))
    XCTAssertFalse(host.terminated(outside.pointee.header))
  }

  /// Tarwin §11.1: what the work queued by a kick reads. A frozen job's
  /// processes stand frozen (first in line for reclamation) until the thaw,
  /// a narrowed policy kicks the processes beneath the job and is what they
  /// then stand under, and a process outside the job is neither kicked nor
  /// changed.
  func testAKickedProcessReadsItsStanding() {
    let host = Host(events: 4)
    let launcher = host.process(handles: 16)
    let root = host.install(host.tasks.pointee.rootJob, in: launcher)
    var kernel = taskCalls(host, launcher)
    let job = kernel.call(TarwinCall.jobCreate, [root, host.policy()])
    let inner = kernel.call(TarwinCall.jobCreate, [job.first, host.policy()])
    let member = host.process(handles: 4, in: host.object(inner.first, of: launcher))
    let outside = host.process(handles: 4)
    let tasks = host.tasks
    let wide = tasks.pointee.standing(of: outside)!
    XCTAssertEqual(tasks.pointee.standing(of: member), wide)
    XCTAssertEqual(wide.gate, .run)

    XCTAssertEqual(kernel.call(TarwinCall.jobFreeze, [job.first]).status, 0)
    XCTAssertEqual(host.taskEvents().kicked, [member.pointee.koid])
    XCTAssertEqual(tasks.pointee.standing(of: member)?.gate, .frozen)
    XCTAssertEqual(tasks.pointee.standing(of: outside)?.gate, .run)
    XCTAssertEqual(kernel.call(TarwinCall.jobThaw, [job.first]).status, 0)
    XCTAssertEqual(tasks.pointee.standing(of: member)?.gate, .run)
    XCTAssertEqual(host.taskEvents().kicked.count, 2)

    // A narrower policy on an ancestor: the member is kicked and stands
    // under it; what the call did not state is as it was.
    let narrow = host.policy(maxQos: 2, footprint: 1 << 30, cpuShare: wide.cpuShare / 2)
    XCTAssertEqual(kernel.call(TarwinCall.jobSetPolicy, [job.first, narrow]).status, 0)
    XCTAssertEqual(host.taskEvents().kicked.count, 3)
    XCTAssertEqual(host.taskEvents().kicked.last, member.pointee.koid)
    let narrowed = tasks.pointee.standing(of: member)!
    XCTAssertEqual(narrowed.maxQos, 2)
    XCTAssertEqual(narrowed.footprint, 1 << 30)
    XCTAssertEqual(narrowed.cpuShare, wide.cpuShare / 2)
    XCTAssertEqual(narrowed.jetsamBand, wide.jetsamBand)
    XCTAssertEqual(narrowed.ioRank, wide.ioRank)
    XCTAssertEqual(tasks.pointee.standing(of: outside), wide)
    // Stating the policy the job already has changes no standing and kicks
    // nobody.
    XCTAssertEqual(kernel.call(TarwinCall.jobSetPolicy, [job.first, narrow]).status, 0)
    XCTAssertEqual(host.taskEvents().kicked.count, 3)

    // A killed job's processes are to terminate; one that has terminated
    // has no standing.
    let thread = host.thread(in: member)
    XCTAssertEqual(kernel.call(TarwinCall.jobKill, [job.first]).status, 0)
    XCTAssertEqual(tasks.pointee.standing(of: member)?.gate, .terminate)
    XCTAssertTrue(tasks.pointee.threadStopped(thread, of: member, code: 0, machine: host.machine(0)))
    XCTAssertNil(tasks.pointee.standing(of: member))
  }

  /// Tarwin §11.1: freezing a job holds its threads at the gate and kicks
  /// its processes; thawing lets them run again.
  func testFreezingAJobHoldsItsThreadsUntilThaw() {
    let host = Host(events: 4)
    let launcher = host.process(handles: 16)
    let root = host.install(host.tasks.pointee.rootJob, in: launcher)
    var kernel = taskCalls(host, launcher)
    let job = kernel.call(TarwinCall.jobCreate, [root, host.policy()])
    let member = host.process(handles: 4, in: host.object(job.first, of: launcher))
    let thread = host.thread(in: member)

    XCTAssertEqual(kernel.call(TarwinCall.jobFreeze, [job.first]).status, 0)
    XCTAssertEqual(host.tasks.pointee.gate(thread: thread, of: member), .hold)
    XCTAssertEqual(host.taskEvents().kicked, [member.pointee.koid])
    XCTAssertEqual(kernel.call(TarwinCall.jobThaw, [job.first]).status, 0)
    XCTAssertEqual(host.tasks.pointee.gate(thread: thread, of: member), .dispatch)
    XCTAssertEqual(host.taskEvents().kicked.count, 2)
  }

  /// Tarwin §11.5: Process.exit stops every thread of the caller; when the
  /// last has stopped, its handles are closed (their objects die, a job it
  /// alone held leaves the tree), its object signals TERMINATED, the job's
  /// accounting admits a new process, and its storage comes back.
  func testAnExitingProcessReleasesEverythingItHeld() {
    var limits = Host.wide
    limits.processes = 2
    let host = Host(events: 4, rootLimits: limits)
    let launcher = host.process(handles: 16)
    let process = host.process(handles: 8)
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 8)
    let slots = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 2)
    slots.initialize(repeating: ThreadSlot())
    // The root job admits two processes: a third waits for one to terminate.
    XCTAssertNil(
      host.tasks.pointee.createProcess(
        in: host.tasks.pointee.rootJob, threads: slots, cells: cells, salt: 9, machine: host.machine(0)))
    let watching = host.install(process.pointee.header, in: launcher)
    let first = host.thread(in: process)
    let second = host.thread(in: process)
    var objects = calls(host, process)
    XCTAssertEqual(objects.call(TarwinCall.eventCreate, [0]).status, 0)
    let root = host.install(host.tasks.pointee.rootJob, in: process)
    var kernel = taskCalls(host, process, thread: first)
    XCTAssertEqual(kernel.call(TarwinCall.jobCreate, [root, host.policy(processes: 1)]).status, 0)
    XCTAssertEqual(host.tasks.pointee.jobCount, 2)

    XCTAssertEqual(kernel.call(TarwinCall.processExit, [7]).status, 0)
    XCTAssertEqual(Set(host.taskEvents().stops.map(\.thread)), [first, second])
    XCTAssertEqual(host.tasks.pointee.gate(thread: second, of: process), .stop)
    host.tasks.pointee.threadStopped(first, of: process, code: 7, machine: host.machine(0))
    XCTAssertFalse(host.terminated(process.pointee.header))
    XCTAssertEqual(host.space.pointee.eventCount, 1)
    host.tasks.pointee.threadStopped(second, of: process, code: 7, machine: host.machine(0))
    XCTAssertTrue(host.terminated(process.pointee.header))
    XCTAssertEqual(process.pointee.withTable(space: UnsafePointer(host.space), machine: host.machine(0)) { table, _ in
      table.count
    }, 0)
    host.settleEpoch()
    XCTAssertEqual(host.space.pointee.eventCount, 0)
    XCTAssertEqual(host.tasks.pointee.jobCount, 1)

    // Its place in the job is free again, while a handle still names it.
    let next = host.tasks.pointee.createProcess(
      in: host.tasks.pointee.rootJob, threads: slots, cells: cells, salt: 9, machine: host.machine(0))
    XCTAssertNotNil(next)
    XCTAssertNil(host.tasks.pointee.takeReleased())
    var watcher = calls(host, launcher)
    XCTAssertEqual(watcher.call(TarwinCall.handleClose, [watching]).status, 0)
    host.settleEpoch()
    XCTAssertNotNil(host.tasks.pointee.takeReleased())
    XCTAssertNil(host.tasks.pointee.takeReleased())
  }

  /// Tarwin §11.5 orders process cleanup as handles, memory, terminal
  /// publication and job accounting. The production settlement edge releases
  /// the machine's address-space ownership before observers can see
  /// TERMINATED, and a repeated settlement cannot release it again.
  func testProcessMemoryReleasePrecedesTerminalPublicationExactlyOnce() {
    let host = Host(events: 4)
    let process = host.process(handles: 4, initialMap: 0x5200)
    host.probeTerminationTableAccess = true
    let thread = host.thread(in: process)
    var kernel = taskCalls(host, process, thread: thread)

    XCTAssertEqual(kernel.call(TarwinCall.processExit, [3]).status, 0)
    host.tasks.pointee.threadStopped(thread, of: process, code: 3, machine: host.machine(0))

    let koid = process.pointee.koid
    XCTAssertEqual(host.terminationOrder.map { $0.memoryRelease }, [true, false])
    XCTAssertEqual(host.terminationOrder.map { $0.koid }, [koid, koid])
    XCTAssertEqual(host.mapsReleased(), [0x5200])
    XCTAssertEqual(host.terminationTableEmpty, [true])
    XCTAssertTrue(host.terminated(process.pointee.header))

    // A losing termination claimant still enters settlement, but the object
    // layer's committed memory edge makes the machine hook exactly once.
    XCTAssertFalse(
      host.tasks.pointee.terminate(
        process, cause: TaskExit(.killed, code: 0), machine: host.machine(0)))
    XCTAssertEqual(host.terminationOrder.map { $0.memoryRelease }, [true, false])
    XCTAssertEqual(host.mapsReleased(), [0x5200])
  }

  /// Tarwin §11.5: Process.kill through a handle stops another process;
  /// Process.suspend holds its threads and Process.resume releases them.
  func testAProcessHandleControlsAnotherProcess() {
    let host = Host(events: 4)
    let launcher = host.process(handles: 16)
    let target = host.process(handles: 4)
    let idle = host.process(handles: 4)
    let thread = host.thread(in: target)
    let name = host.install(target.pointee.header, in: launcher)
    let idleName = host.install(idle.pointee.header, in: launcher)
    let rootName = host.install(host.tasks.pointee.rootJob, in: launcher)
    var kernel = taskCalls(host, launcher)

    XCTAssertEqual(kernel.call(TarwinCall.processSuspend, [name]).status, 0)
    XCTAssertEqual(host.tasks.pointee.gate(thread: thread, of: target), .hold)
    XCTAssertEqual(kernel.call(TarwinCall.processResume, [name]).status, 0)
    XCTAssertEqual(host.tasks.pointee.gate(thread: thread, of: target), .dispatch)
    XCTAssertEqual(host.taskEvents().kicked, [target.pointee.koid, target.pointee.koid])

    XCTAssertEqual(kernel.call(TarwinCall.processKill, [name]).status, 0)
    XCTAssertEqual(host.taskEvents().stops.map(\.thread), [thread])
    XCTAssertEqual(host.tasks.pointee.gate(thread: thread, of: target), .stop)
    XCTAssertFalse(host.terminated(target.pointee.header))
    host.tasks.pointee.threadStopped(thread, of: target, code: 0, machine: host.machine(0))
    XCTAssertTrue(host.terminated(target.pointee.header))
    // A process with no thread terminates at once.
    XCTAssertEqual(kernel.call(TarwinCall.processKill, [idleName]).status, 0)
    XCTAssertTrue(host.terminated(idle.pointee.header))
    // A job handle is not a process.
    XCTAssertNotEqual(kernel.call(TarwinCall.processKill, [rootName]).status, 0)
    XCTAssertNotEqual(kernel.call(TarwinCall.jobKill, [name]).status, 0)
  }

  /// Tarwin §11.1: a job whose policy kills on close is killed when its last
  /// handle goes, and its processes are kicked.
  func testClosingTheLastHandleKillsAKillOnCloseJob() {
    var limits = Host.wide
    limits.killOnClose = true
    let host = Host(events: 4, rootLimits: limits)
    let launcher = host.process(handles: 16)
    let root = host.install(host.tasks.pointee.rootJob, in: launcher)
    var kernel = taskCalls(host, launcher)
    let job = kernel.call(TarwinCall.jobCreate, [root, host.policy()])
    let member = host.process(handles: 4, in: host.object(job.first, of: launcher))
    let thread = host.thread(in: member)
    XCTAssertEqual(host.tasks.pointee.gate(thread: thread, of: member), .dispatch)

    var objects = calls(host, launcher)
    XCTAssertEqual(objects.call(TarwinCall.handleClose, [job.first]).status, 0)
    XCTAssertEqual(host.taskEvents().kicked, [member.pointee.koid])
    XCTAssertEqual(host.tasks.pointee.gate(thread: thread, of: member), .stop)
    // The job outlives its handle while a process is in it, then goes.
    XCTAssertEqual(host.tasks.pointee.jobCount, 2)
    host.tasks.pointee.threadStopped(thread, of: member, code: 0, machine: host.machine(0))
    host.settleEpoch()
    XCTAssertEqual(host.tasks.pointee.jobCount, 1)
  }

  /// Tarwin §9.1: a job object lives while a handle, a child job or a
  /// process needs it, and its storage is reused after it is destroyed.
  func testJobObjectsAreDestroyedAndTheirStorageReused() {
    let host = Host(events: 4, jobs: 4)
    let launcher = host.process(handles: 16)
    let root = host.install(host.tasks.pointee.rootJob, in: launcher)
    var kernel = taskCalls(host, launcher)
    var objects = calls(host, launcher)

    let outer = kernel.call(TarwinCall.jobCreate, [root, host.policy()])
    let inner = kernel.call(TarwinCall.jobCreate, [outer.first, host.policy()])
    XCTAssertEqual(inner.status, 0)
    XCTAssertEqual(objects.call(TarwinCall.handleClose, [outer.first]).status, 0)
    host.settleEpoch()
    XCTAssertEqual(host.tasks.pointee.jobCount, 3)
    XCTAssertEqual(objects.call(TarwinCall.handleClose, [inner.first]).status, 0)
    host.settleEpoch()
    XCTAssertEqual(host.tasks.pointee.jobCount, 1)

    // Many more jobs than the pool holds, one after another.
    for _ in 0..<64 {
      let made = kernel.call(TarwinCall.jobCreate, [root, host.policy()])
      XCTAssertEqual(made.status, 0)
      XCTAssertEqual(objects.call(TarwinCall.handleClose, [made.first]).status, 0)
    }
    host.settleEpoch()
    // And the pool is finite: creation fails cleanly when every job is held.
    var held: [UInt64] = []
    while true {
      let made = kernel.call(TarwinCall.jobCreate, [root, host.policy()])
      guard made.status == 0 else { break }
      held.append(made.first)
      XCTAssertLessThan(held.count, 64)
    }
    XCTAssertFalse(held.isEmpty)
    XCTAssertEqual(host.tasks.pointee.jobCount, held.count + 1)
    for name in held { XCTAssertEqual(objects.call(TarwinCall.handleClose, [name]).status, 0) }
    XCTAssertEqual(kernel.call(TarwinCall.jobCreate, [root, host.policy()]).status, 0)
  }

  /// Tarwin §11.1: tightening a job's handle limit narrows the tables of the
  /// processes already in it.
  func testATightenedHandleLimitReachesRunningProcesses() {
    let host = Host(events: 64)
    let launcher = host.process(handles: 16)
    let root = host.install(host.tasks.pointee.rootJob, in: launcher)
    var kernel = taskCalls(host, launcher)
    let job = kernel.call(TarwinCall.jobCreate, [root, host.policy(handles: 32)])
    XCTAssertEqual(job.status, 0)
    let member = host.process(handles: 32, in: host.object(job.first, of: launcher))
    var objects = calls(host, member)
    XCTAssertEqual(objects.call(TarwinCall.eventCreate, [0]).status, 0)

    XCTAssertEqual(kernel.call(TarwinCall.jobSetPolicy, [job.first, host.policy(handles: 4)]).status, 0)
    var made = 1
    while objects.call(TarwinCall.eventCreate, [0]).status == 0 {
      made += 1
      XCTAssertLessThan(made, 32)
    }
    let unbounded = host.process(handles: 32)
    var free = calls(host, unbounded)
    for _ in 0...made { XCTAssertEqual(free.call(TarwinCall.eventCreate, [0]).status, 0) }
  }

  /// Tarwin §11.3: Process.current and Thread.current name the caller, the
  /// same name each time; Thread.exit ends the caller, and the exit of the
  /// last thread terminates the process.
  func testTheCallerNamesItselfAndExits() {
    let host = Host(events: 4)
    let process = host.process(handles: 8)
    let thread = host.thread(in: process)
    var kernel = taskCalls(host, process, thread: thread)

    let me = kernel.call(TarwinCall.processCurrent, [])
    XCTAssertEqual(me.status, 0)
    XCTAssertEqual(kernel.call(TarwinCall.processCurrent, []).first, me.first)
    XCTAssertEqual(host.object(me.first, of: process), process.pointee.header)
    let myThread = kernel.call(TarwinCall.threadCurrent, [])
    XCTAssertEqual(myThread.status, 0)
    XCTAssertEqual(host.object(myThread.first, of: process).pointee.koid, thread)

    XCTAssertEqual(kernel.call(TarwinCall.threadExit, [3]).status, 0)
    XCTAssertEqual(host.taskEvents().exits, [3])
    XCTAssertFalse(host.terminated(process.pointee.header))
    host.tasks.pointee.threadStopped(thread, of: process, code: 3, machine: host.machine(0))
    XCTAssertTrue(host.terminated(process.pointee.header))
    XCTAssertFalse(host.tasks.pointee.threadStopped(thread, of: process, code: 3, machine: host.machine(0)))
  }

  /// Tarwin §11.4, §11.5: the kernel ends a process itself, once.
  func testTheKernelTerminatesAProcess() {
    let host = Host(events: 4)
    let slots = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 2)
    slots.initialize(repeating: ThreadSlot())
    let process = host.tasks.pointee.createProcess(
      in: host.tasks.pointee.rootJob, threads: slots,
      cells: UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4), salt: 3,
      initialMap: 0x5000, machine: host.machine(0))!
    let thread = host.thread(in: process)
    XCTAssertTrue(host.tasks.pointee.terminate(process, cause: TaskExit(.crashed, code: 11), machine: host.machine(0)))
    XCTAssertFalse(host.tasks.pointee.terminate(process, cause: TaskExit(.killed, code: 0), machine: host.machine(0)))
    XCTAssertEqual(host.taskEvents().stops.map(\.thread), [thread])
    XCTAssertTrue(host.mapsReleased().isEmpty)
    host.tasks.pointee.threadStopped(thread, of: process, code: 0, machine: host.machine(0))
    XCTAssertTrue(host.terminated(process.pointee.header))
    // Its address space is released with it, once.
    XCTAssertEqual(host.mapsReleased(), [0x5000])
    host.tasks.pointee.terminate(process, cause: TaskExit(.killed, code: 0), machine: host.machine(0))
    XCTAssertEqual(host.mapsReleased(), [0x5000])
  }

  /// Tarwin §11.5, §15: jobs and processes are made, killed, stopped and
  /// destroyed from several CPUs at once, each also suspending a process the
  /// others share; nothing deadlocks, and every object is returned.
  func testTaskCallsFromManyThreadsLeaveNothingBehind() {
    let workers = 4
    let host = Host(events: 4, threads: workers + 1, cpus: workers + 1, jobs: 64, processes: 64)
    let shared = host.process(handles: 4)
    let sharedThread = host.thread(in: shared)
    let rounds = 400
    let running = (1...workers).map { worker in
      Running<Int> {
        let machine = host.machine(worker)
        let launcher = host.process(handles: 16)
        let root = host.install(host.tasks.pointee.rootJob, in: launcher)
        let target = host.install(shared.pointee.header, in: launcher)
        var kernel = taskCalls(host, launcher, slot: worker)
        var objects = calls(host, launcher, thread: worker)
        var done = 0
        for round in 0..<rounds {
          let job = kernel.call(TarwinCall.jobCreate, [root, host.policy()])
          guard job.status == 0 else { continue }
          let slots = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 2)
          slots.initialize(repeating: ThreadSlot())
          let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
          let member = host.tasks.pointee.createProcess(
            in: host.object(job.first, of: launcher), threads: slots, cells: cells,
            salt: UInt8(truncatingIfNeeded: round), machine: machine)
          _ = kernel.call(round & 1 == 0 ? TarwinCall.processSuspend : TarwinCall.processResume, [target])
          if let member {
            let thread = host.thread(in: member)
            if round & 2 == 0 {
              _ = kernel.call(TarwinCall.jobKill, [job.first])
            } else {
              host.tasks.pointee.terminate(member, cause: TaskExit(.killed, code: 0), machine: machine)
            }
            if host.tasks.pointee.threadStopped(thread, of: member, code: 0, machine: machine) {
              done += 1
            }
          } else {
            slots.deallocate()
            cells.deallocate()
          }
          _ = objects.call(TarwinCall.handleClose, [job.first])
          host.space.pointee.reclaim(limit: 4)
          while let storage = host.tasks.pointee.takeReleased() {
            storage.threads.deallocate()
            storage.cells.deallocate()
          }
        }
        return done
      }
    }
    var finished = 0
    for worker in running { finished += worker.result() ?? 0 }
    XCTAssertGreaterThan(finished, 0)
    host.settleEpoch()
    while let storage = host.tasks.pointee.takeReleased() {
      storage.threads.deallocate()
      storage.cells.deallocate()
    }
    XCTAssertEqual(host.tasks.pointee.jobCount, 1)
    XCTAssertEqual(host.tasks.pointee.processCount, workers + 1)
    var kernel = taskCalls(host, shared, thread: sharedThread)
    XCTAssertEqual(kernel.call(TarwinCall.processCurrent, []).status, 0)
  }
}
