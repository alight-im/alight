import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

/// `Object.info` for jobs, processes and threads (Tarwin §9.5, LibTessera
/// sections 7.2 and 11.2), read back through the records' wire layout.
final class TaskInfoTests: XCTestCase {
  private let out = Host.userBase + 1024

  private func info(_ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>)
    -> ObjectPropertyCalls<KernelCallContext<Host.Machine>>
  {
    ObjectPropertyCalls(context: host.context(process, thread: 0))
  }

  private func word(_ host: Host, _ offset: Int) -> UInt64 {
    UnsafeRawPointer(host.words).loadUnaligned(
      fromByteOffset: Int(out - Host.userBase) + offset, as: UInt64.self)
  }

  private func half(_ host: Host, _ offset: Int) -> UInt32 {
    UnsafeRawPointer(host.words).loadUnaligned(
      fromByteOffset: Int(out - Host.userBase) + offset, as: UInt32.self)
  }

  private func clear(_ host: Host) {
    for index in 128..<160 { host.words[index] = 0 }
  }

  /// A process's record follows the process: who it is, where it runs, how
  /// many threads and handles it has, what the scheduler and the memory
  /// package report for it, and how it ended.
  func testAProcessRecordFollowsTheProcess() {
    let host = Host(events: 4)
    let launcher = host.process(handles: 16)
    let root = host.install(host.tasks.pointee.rootJob, in: launcher)
    var tasks = taskCalls(host, launcher)
    let job = tasks.call(TarwinCall.jobCreate, [root, host.policy()])
    XCTAssertEqual(job.status, 0)
    let jobObject = host.object(job.first, of: launcher)
    let child = host.process(handles: 8, in: jobObject)
    let name = host.install(child.pointee.header, in: launcher)
    var kernel = info(host, launcher)
    let topic = UInt64(TarwinKind.process)

    let created = kernel.call(TarwinCall.objectInfo, [name, topic, 1, out, 256])
    XCTAssertEqual(created.status, 0)
    XCTAssertEqual(word(host, 0), child.pointee.koid)
    XCTAssertEqual(word(host, 8), jobObject.pointee.koid)
    let createdState = half(host, 24)
    let noThreads = half(host, 56)
    let noHandles = half(host, 60)

    let thread = host.thread(in: child)
    _ = host.install(host.tasks.pointee.rootJob, in: child)
    host.report(
      usage: ProcessUsage(startTime: 41, cpuTime: 4200, residentBytes: 3 << 20, mappedBytes: 9 << 20),
      ofProcess: child.pointee.koid)
    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [name, topic, 1, out, 256]).first, created.first)
    let runningState = half(host, 24)
    XCTAssertNotEqual(runningState, createdState)
    XCTAssertEqual(half(host, 56), noThreads + 1)
    XCTAssertEqual(half(host, 60), noHandles + 1)
    XCTAssertEqual(word(host, 40), 41)
    XCTAssertEqual(word(host, 48), 4200)
    XCTAssertEqual(word(host, 64), 3 << 20)
    XCTAssertEqual(word(host, 72), 9 << 20)

    // Another process's record is its own.
    let own = host.install(launcher.pointee.header, in: launcher)
    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [own, topic, 1, out, 256]).status, 0)
    XCTAssertEqual(word(host, 0), launcher.pointee.koid)
    XCTAssertEqual(word(host, 8), host.tasks.pointee.rootJob.pointee.koid)
    XCTAssertEqual(word(host, 48), 0)

    var inside = taskCalls(host, child, thread: thread)
    XCTAssertEqual(inside.call(TarwinCall.processExit, [7]).status, 0)
    XCTAssertTrue(host.tasks.pointee.threadStopped(thread, of: child, code: 7, machine: host.machine(0)))
    XCTAssertTrue(host.terminated(child.pointee.header))
    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [name, topic, 1, out, 256]).status, 0)
    XCTAssertEqual(word(host, 0), child.pointee.koid)
    XCTAssertNotEqual(half(host, 24), runningState)
    XCTAssertNotEqual(half(host, 24), createdState)
    XCTAssertEqual(Int64(bitPattern: word(host, 32)), 7)
    XCTAssertEqual(half(host, 56), noThreads)
    XCTAssertEqual(half(host, 60), 0)
    let exitedReason = half(host, 80)

    // A killed process reports a different end than one that exited.
    let victim = host.process(handles: 8, in: jobObject)
    let victimName = host.install(victim.pointee.header, in: launcher)
    let victimThread = host.thread(in: victim)
    XCTAssertEqual(tasks.call(TarwinCall.processKill, [victimName]).status, 0)
    XCTAssertTrue(
      host.tasks.pointee.threadStopped(victimThread, of: victim, code: 0, machine: host.machine(0)))
    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [victimName, topic, 1, out, 256]).status, 0)
    XCTAssertEqual(word(host, 0), victim.pointee.koid)
    XCTAssertNotEqual(half(host, 80), exitedReason)
  }

  /// A job's record counts what is directly in it, names its parent, and
  /// carries the footprint the memory package charged to the processes
  /// beneath it; a charge past a job's memory limit is refused.
  func testAJobRecordCountsWhatIsBeneathIt() {
    let host = Host(events: 4)
    let launcher = host.process(handles: 16)
    let root = host.install(host.tasks.pointee.rootJob, in: launcher)
    var tasks = taskCalls(host, launcher)
    var kernel = info(host, launcher)
    let topic = UInt64(TarwinKind.job)
    // The record's resident bytes are the footprint plus the kernel memory
    // the tree charges for what a job owns (Tarwin §§9.1, 13.13): one member
    // slot per process beneath it, and one job slot with its header per
    // child job for as long as the child job's object exists. The root's
    // baseline is the launcher's backing and member slot, which no call in
    // this test resizes away.
    let memberBytes = UInt64(MemoryLayout<JobMember>.stride)
    let jobBytes = UInt64(
      MemoryLayout<JobNode>.stride + MemoryLayout<ObjectHeader>.stride
        + MemoryLayout<JobSlot>.stride + MemoryLayout<Int>.stride)
    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [root, topic, 1, out, 256]).status, 0)
    let rootBaseline = word(host, 32)
    let outer = tasks.call(TarwinCall.jobCreate, [root, host.policy(footprint: 64 << 20)])
    XCTAssertEqual(outer.status, 0)
    let inner = tasks.call(TarwinCall.jobCreate, [outer.first, host.policy()])
    XCTAssertEqual(inner.status, 0)
    let outerObject = host.object(outer.first, of: launcher)
    let innerObject = host.object(inner.first, of: launcher)
    let direct = host.process(handles: 4, in: outerObject)
    let nested = host.process(handles: 4, in: innerObject)
    let nestedThread = host.thread(in: nested)
    let directThread = host.thread(in: direct)

    // Before any memory-manager resize, admission itself has charged the
    // complete fixed process registration: header, task-space slot/state,
    // member-directory entry and the exact preallocated thread/handle arrays.
    let registrationBytes = UInt64(
      MemoryLayout<ObjectHeader>.stride + MemoryLayout<ProcessSlot>.stride
        + MemoryLayout<ProcessCallState>.stride + MemoryLayout<Int>.stride)
    let backingBytes = UInt64(
      4 * MemoryLayout<ThreadSlot>.stride + 4 * MemoryLayout<HandleCell>.stride)
    let initialProcessBytes = registrationBytes + backingBytes
    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [outer.first, topic, 1, out, 256]).status, 0)
    XCTAssertEqual(word(host, 32), 2 * initialProcessBytes + 2 * memberBytes + jobBytes)

    XCTAssertTrue(host.tasks.pointee.setFootprint(of: direct, to: 10 << 20))
    XCTAssertTrue(host.tasks.pointee.setFootprint(of: nested, to: 30 << 20))
    // Past the outer job's limit: refused, with nothing charged.
    XCTAssertFalse(host.tasks.pointee.setFootprint(of: nested, to: 60 << 20))
    host.report(cpuTime: 777, of: outerObject.pointee.koid)

    let written = kernel.call(TarwinCall.objectInfo, [outer.first, topic, 1, out, 256])
    XCTAssertEqual(written.status, 0)
    XCTAssertEqual(word(host, 0), outerObject.pointee.koid)
    XCTAssertEqual(word(host, 8), host.tasks.pointee.rootJob.pointee.koid)
    XCTAssertEqual(half(host, 16), 1)
    XCTAssertEqual(half(host, 20), 1)
    XCTAssertEqual(word(host, 32), UInt64(40 << 20) + 2 * memberBytes + jobBytes)
    XCTAssertEqual(word(host, 40), 777)
    let active = half(host, 24)

    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [inner.first, topic, 1, out, 256]).status, 0)
    XCTAssertEqual(word(host, 0), innerObject.pointee.koid)
    XCTAssertEqual(word(host, 8), outerObject.pointee.koid)
    XCTAssertEqual(half(host, 16), 1)
    XCTAssertEqual(half(host, 20), 0)
    XCTAssertEqual(word(host, 32), UInt64(30 << 20) + memberBytes)
    XCTAssertEqual(word(host, 40), 0)

    // The root has no parent and holds everything.
    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [root, topic, 1, out, 256]).status, 0)
    XCTAssertEqual(word(host, 8), 0)
    XCTAssertEqual(word(host, 32), rootBaseline + UInt64(40 << 20) + 2 * memberBytes + 2 * jobBytes)

    // A killed job is no longer active; once its processes have stopped it
    // holds nothing but the child job object the launcher still names, and
    // is in its last state.
    XCTAssertEqual(tasks.call(TarwinCall.jobKill, [outer.first]).status, 0)
    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [outer.first, topic, 1, out, 256]).status, 0)
    let killing = half(host, 24)
    XCTAssertNotEqual(killing, active)
    XCTAssertTrue(
      host.tasks.pointee.threadStopped(nestedThread, of: nested, code: 0, machine: host.machine(0)))
    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [outer.first, topic, 1, out, 256]).status, 0)
    XCTAssertEqual(word(host, 32), UInt64(10 << 20) + memberBytes + jobBytes)
    XCTAssertFalse(host.tasks.pointee.setFootprint(of: nested, to: 1 << 20))
    XCTAssertTrue(
      host.tasks.pointee.threadStopped(directThread, of: direct, code: 0, machine: host.machine(0)))
    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [outer.first, topic, 1, out, 256]).status, 0)
    XCTAssertEqual(half(host, 16), 0)
    XCTAssertEqual(word(host, 32), jobBytes)
    XCTAssertNotEqual(half(host, 24), active)
    XCTAssertNotEqual(half(host, 24), killing)
  }

  /// Event and event-pair registration storage is charged to the owning job
  /// as one occupied slot for the pair's whole lifetime. Closing one end does
  /// not release shared storage early, final close does not release it before
  /// handle-read epochs drain, and post-epoch reclamation reverses exactly the
  /// admitted charge once (Tarwin §§9.1, 9.2, 9.3, 13.13).
  func testEventObjectMemoryIsChargedAndReclaimedExactly() {
    let host = Host(events: 4)
    let process = host.process(handles: 16)
    let root = host.install(host.tasks.pointee.rootJob, in: process)
    var kernel = info(host, process)
    var objects = calls(host, process)
    let topic = UInt64(TarwinKind.job)
    let sharedBytes = UInt64(MemoryLayout<EventSlot>.stride + MemoryLayout<EventEndpoints>.stride)
    let headerBytes = UInt64(MemoryLayout<ObjectHeader>.stride)
    let eventBytes = sharedBytes + headerBytes
    let pairBytes = sharedBytes + 2 * headerBytes

    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [root, topic, 1, out, 256]).status, 0)
    let baseline = word(host, 32)
    let event = objects.call(TarwinCall.eventCreate, [0])
    XCTAssertEqual(event.status, 0)
    let pair = objects.call(TarwinCall.eventPairCreate, [])
    XCTAssertEqual(pair.status, 0)
    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [root, topic, 1, out, 256]).status, 0)
    XCTAssertEqual(word(host, 32), baseline + eventBytes + pairBytes)

    XCTAssertEqual(objects.call(TarwinCall.handleClose, [event.first]).status, 0)
    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [root, topic, 1, out, 256]).status, 0)
    XCTAssertEqual(word(host, 32), baseline + eventBytes + pairBytes)
    host.settleEpoch()
    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [root, topic, 1, out, 256]).status, 0)
    XCTAssertEqual(word(host, 32), baseline + pairBytes)

    // The first end of a pair is only half the object population: the shared
    // slot, record and remaining header are still occupied, so nothing is
    // released. The second end retires the slot, but reuse is still epoch-
    // gated; reclamation is the exact release edge.
    XCTAssertEqual(objects.call(TarwinCall.handleClose, [pair.first]).status, 0)
    host.settleEpoch()
    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [root, topic, 1, out, 256]).status, 0)
    XCTAssertEqual(word(host, 32), baseline + pairBytes)
    XCTAssertEqual(objects.call(TarwinCall.handleClose, [pair.second]).status, 0)
    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [root, topic, 1, out, 256]).status, 0)
    XCTAssertEqual(word(host, 32), baseline + pairBytes)
    host.settleEpoch()
    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [root, topic, 1, out, 256]).status, 0)
    XCTAssertEqual(word(host, 32), baseline)
  }

  /// Event registration consumes the same job memory ceiling as process
  /// footprint. One missing byte refuses creation before pool occupancy,
  /// while the exact byte admits the event and charges its occupied slot,
  /// endpoint record and object header atomically.
  func testEventObjectMemoryConsumesTheJobMemoryCeilingExactly() {
    let registrationBytes = UInt64(
      MemoryLayout<ObjectHeader>.stride + MemoryLayout<ProcessSlot>.stride
        + MemoryLayout<ProcessCallState>.stride + MemoryLayout<Int>.stride)
    let processFootprint = registrationBytes + UInt64(
      4 * MemoryLayout<ThreadSlot>.stride + 16 * MemoryLayout<HandleCell>.stride)
    let memberBytes = UInt64(MemoryLayout<JobMember>.stride)
    let eventBytes = UInt64(
      MemoryLayout<EventSlot>.stride + MemoryLayout<EventEndpoints>.stride
        + MemoryLayout<ObjectHeader>.stride)
    let residentWithoutEvent = processFootprint + memberBytes

    var narrow = Host.wide
    narrow.footprint = residentWithoutEvent + eventBytes - 1
    let refusedHost = Host(events: 2, rootLimits: narrow)
    let refusedProcess = refusedHost.process(handles: 16)
    var refusedCalls = calls(refusedHost, refusedProcess)
    XCTAssertEqual(code(refusedCalls.call(TarwinCall.eventCreate, [0])), 30)
    XCTAssertEqual(refusedHost.space.pointee.eventCount, 0)

    var exact = Host.wide
    exact.footprint = residentWithoutEvent + eventBytes
    let exactHost = Host(events: 2, rootLimits: exact)
    let exactProcess = exactHost.process(handles: 16)
    var exactCalls = calls(exactHost, exactProcess)
    XCTAssertEqual(code(exactCalls.call(TarwinCall.eventCreate, [0])), 0)
    XCTAssertEqual(exactHost.space.pointee.eventCount, 1)
  }

  /// A central thread object charges its exact fixed storage — header, pool
  /// slot and execution record — to the owning job while it exists, and the
  /// storage-reclamation edge after the final close returns exactly that
  /// charge once (Tarwin §§9.1, 9.3, 11.3, 13.13).
  func testThreadObjectMemoryIsChargedAndReclaimedExactly() {
    let host = Host(events: 4)
    let process = host.process(handles: 16)
    let root = host.install(host.tasks.pointee.rootJob, in: process)
    var kernel = info(host, process)
    let topic = UInt64(TarwinKind.job)
    var threads = threadCalls(host, process)
    var objects = calls(host, process)
    // A second thread keeps the process alive after the measured thread has
    // stopped, so the measured handle can be closed explicitly rather than by
    // process termination. Its object is part of the baseline.
    let keeper = threads.call(TarwinCall.threadCreate, launchWords())
    XCTAssertEqual(keeper.status, 0)
    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [root, topic, 1, out, 256]).status, 0)
    let baseline = word(host, 32)
    let threadObjectBytes = UInt64(
      MemoryLayout<ObjectHeader>.stride + MemoryLayout<ThreadPoolSlot>.stride
        + MemoryLayout<ThreadExecution>.stride)

    let made = threads.call(TarwinCall.threadCreate, launchWords())
    XCTAssertEqual(made.status, 0)
    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [root, topic, 1, out, 256]).status, 0)
    XCTAssertEqual(word(host, 32), baseline + threadObjectBytes)

    // A refusal after minting but before publication reverses the object
    // charge immediately: nothing was ever visible to a handle reader.
    host.stacksExhausted = true
    XCTAssertEqual(code(threads.call(TarwinCall.threadCreate, launchWords())), 30)
    host.stacksExhausted = false
    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [root, topic, 1, out, 256]).status, 0)
    XCTAssertEqual(word(host, 32), baseline + threadObjectBytes)

    let thread = host.object(made.first, of: process).pointee.koid
    XCTAssertEqual(code(threads.call(TarwinCall.threadStart, [made.first])), 0)
    XCTAssertTrue(
      host.tasks.pointee.threadStopped(thread, of: process, code: 0, machine: host.machine(0)))
    XCTAssertEqual(code(objects.call(TarwinCall.handleClose, [made.first])), 0)
    // Final close retires the object, but charged storage remains owned until
    // handle-read epochs drain; only storage reclamation reverses it.
    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [root, topic, 1, out, 256]).status, 0)
    XCTAssertEqual(word(host, 32), baseline + threadObjectBytes)
    host.settleEpoch()
    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [root, topic, 1, out, 256]).status, 0)
    XCTAssertEqual(word(host, 32), baseline)
  }

  /// The same fixed thread-object charge consumes the job memory ceiling
  /// exactly: one byte of insufficient combined resident memory refuses
  /// creation before machine stack preparation, while the exact byte admits
  /// the object. The process's fixed registration and backing footprint are
  /// part of that combined ceiling evidence.
  func testThreadObjectMemoryConsumesTheJobMemoryCeilingExactly() {
    let registrationBytes = UInt64(
      MemoryLayout<ObjectHeader>.stride + MemoryLayout<ProcessSlot>.stride
        + MemoryLayout<ProcessCallState>.stride + MemoryLayout<Int>.stride)
    let processFootprint = registrationBytes + UInt64(
      4 * MemoryLayout<ThreadSlot>.stride + 16 * MemoryLayout<HandleCell>.stride)
    let memberBytes = UInt64(MemoryLayout<JobMember>.stride)
    let threadObjectBytes = UInt64(
      MemoryLayout<ObjectHeader>.stride + MemoryLayout<ThreadPoolSlot>.stride
        + MemoryLayout<ThreadExecution>.stride)
    let residentWithoutThread = processFootprint + memberBytes

    var narrow = Host.wide
    narrow.footprint = residentWithoutThread + threadObjectBytes - 1
    let refusedHost = Host(events: 4, rootLimits: narrow)
    let refusedProcess = refusedHost.process(handles: 16)
    var refusedCalls = threadCalls(refusedHost, refusedProcess)
    XCTAssertEqual(code(refusedCalls.call(TarwinCall.threadCreate, launchWords())), 30)
    XCTAssertTrue(refusedHost.threadEvents().prepared.isEmpty)
    XCTAssertEqual(refusedHost.threadSpace.pointee.threadCount, 0)

    var exact = Host.wide
    exact.footprint = residentWithoutThread + threadObjectBytes
    let exactHost = Host(events: 4, rootLimits: exact)
    let exactProcess = exactHost.process(handles: 16)
    var exactCalls = threadCalls(exactHost, exactProcess)
    XCTAssertEqual(code(exactCalls.call(TarwinCall.threadCreate, launchWords())), 0)
    XCTAssertEqual(exactHost.threadSpace.pointee.threadCount, 1)
  }

  /// A thread's record names the thread and its process, follows its state
  /// and its quality of service, and carries the scheduler's CPU time; a
  /// thread of another process is not answered.
  func testAThreadRecordFollowsTheThread() {
    let host = Host(events: 4)
    let process = host.process(handles: 16)
    var threads = threadCalls(host, process)
    let made = threads.call(TarwinCall.threadCreate, launchWords())
    XCTAssertEqual(made.status, 0)
    let object = host.object(made.first, of: process)
    var kernel = info(host, process)
    let topic = UInt64(TarwinKind.thread)

    let written = kernel.call(TarwinCall.objectInfo, [made.first, topic, 1, out, 256])
    XCTAssertEqual(written.status, 0)
    XCTAssertEqual(word(host, 0), object.pointee.koid)
    XCTAssertEqual(word(host, 8), process.pointee.koid)
    XCTAssertEqual(word(host, 32), 0)
    let created = half(host, 16)
    let qos = half(host, 20)

    XCTAssertEqual(code(threads.call(TarwinCall.threadStart, [made.first])), 0)
    host.report(cpuTime: 12_345, of: object.pointee.koid)
    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [made.first, topic, 1, out, 256]).status, 0)
    let running = half(host, 16)
    XCTAssertNotEqual(running, created)
    XCTAssertEqual(word(host, 32), 12_345)

    let lower: UInt64 = qos == 1 ? 2 : 1
    XCTAssertEqual(code(threads.call(TarwinCall.threadSetQos, [made.first, lower])), 0)
    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [made.first, topic, 1, out, 256]).status, 0)
    XCTAssertEqual(UInt64(half(host, 20)), lower)

    // A second thread keeps the process alive while the first stops.
    let other = threads.call(TarwinCall.threadCreate, launchWords())
    XCTAssertEqual(code(threads.call(TarwinCall.threadStart, [other.first])), 0)
    XCTAssertEqual(code(threads.call(TarwinCall.threadKill, [made.first])), 0)
    XCTAssertTrue(
      host.tasks.pointee.threadStopped(
        object.pointee.koid, of: process, code: -3, machine: host.machine(0)))
    XCTAssertEqual(kernel.call(TarwinCall.objectInfo, [made.first, topic, 1, out, 256]).status, 0)
    XCTAssertNotEqual(half(host, 16), running)
    XCTAssertNotEqual(half(host, 16), created)
    XCTAssertEqual(word(host, 0), object.pointee.koid)

    // The thread's handle in another process's table names a thread whose
    // record that process's lock does not guard.
    clear(host)
    let stranger = host.process(handles: 8)
    let foreign = host.install(object, in: stranger)
    var outside = info(host, stranger)
    let refused = outside.call(TarwinCall.objectInfo, [foreign, topic, 1, out, 256])
    XCTAssertNotEqual(refused.status, 0)
    XCTAssertEqual(word(host, 0), 0)
  }

  /// Each record has its own size, which a short buffer learns and a long
  /// one is told; a version nobody defines, a buffer outside the caller's
  /// memory and a handle without Inspect write nothing.
  func testEachRecordStatesItsSizeAndRefusesWhatItCannotAnswer() {
    let host = Host(events: 4)
    let process = host.process(handles: 16)
    var threads = threadCalls(host, process)
    let thread = threads.call(TarwinCall.threadCreate, launchWords())
    XCTAssertEqual(thread.status, 0)
    let names: [(UInt64, UInt32)] = [
      (host.install(process.pointee.header, in: process), TarwinKind.process),
      (host.install(host.tasks.pointee.rootJob, in: process), TarwinKind.job),
      (thread.first, TarwinKind.thread),
    ]
    var kernel = info(host, process)
    var handles = calls(host, process)
    for (name, kind) in names {
      let topic = UInt64(kind)
      clear(host)
      let written = kernel.call(TarwinCall.objectInfo, [name, topic, 1, out, 256])
      XCTAssertEqual(written.status, 0)
      XCTAssertNotEqual(word(host, 0), 0)
      // Nothing is written past the record.
      XCTAssertEqual(word(host, Int(written.first)), 0)
      let exact = kernel.call(TarwinCall.objectInfo, [name, topic, 1, out, written.first])
      XCTAssertEqual(exact.status, 0)

      clear(host)
      let short = kernel.call(TarwinCall.objectInfo, [name, topic, 1, out, written.first - 1])
      XCTAssertNotEqual(short.status, 0)
      XCTAssertEqual(short.detail, written.first)
      let none = kernel.call(TarwinCall.objectInfo, [name, topic, 1, out, 0])
      XCTAssertEqual(none.status, short.status)
      XCTAssertEqual(none.detail, written.first)

      let version = kernel.call(TarwinCall.objectInfo, [name, topic, 2, out, 256])
      XCTAssertNotEqual(version.status, 0)
      XCTAssertNotEqual(version.status, short.status)
      let unmapped = kernel.call(TarwinCall.objectInfo, [name, topic, 1, 0x10, 256])
      XCTAssertNotEqual(unmapped.status, 0)
      XCTAssertNotEqual(unmapped.status, version.status)
      XCTAssertNotEqual(unmapped.status, short.status)
      // A buffer that starts inside the caller's memory and ends outside it.
      let end = Host.userBase + UInt64(host.wordCount * 8)
      let straddling = kernel.call(TarwinCall.objectInfo, [name, topic, 1, end - 8, 256])
      XCTAssertEqual(straddling.status, unmapped.status)

      let opaque = handles.call(TarwinCall.handleDuplicate, [name, TarwinRights.wait])
      XCTAssertEqual(opaque.status, 0)
      let denied = kernel.call(TarwinCall.objectInfo, [opaque.first, topic, 1, out, 256])
      XCTAssertNotEqual(denied.status, 0)
      XCTAssertNotEqual(denied.status, version.status)
      XCTAssertNotEqual(denied.status, unmapped.status)
      XCTAssertEqual(word(host, 0), 0)
    }
  }

  private func cpuNanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }

  /// Object.info of a job, a process and a thread costs the same beside a
  /// hundred times as many jobs, processes, threads and handles.
  func testTaskInfoBesideManyTasksBenchmark() {
    var costs: [UInt64] = []
    for live in [100, 10_000] {
      let host = Host(
        events: 4, jobs: live + 16, processes: live + 16, threadObjects: live + 16)
      let process = host.process(handles: live + 64, threads: 8)
      let root = host.install(host.tasks.pointee.rootJob, in: process)
      var tasks = taskCalls(host, process)
      var threads = threadCalls(host, process)
      for index in 0..<live {
        let job = tasks.call(TarwinCall.jobCreate, [root, host.policy()])
        XCTAssertEqual(job.status, 0)
        let other = host.process(handles: 4, in: host.object(job.first, of: process), threads: 2)
        if index % 100 == 0 {
          var theirs = threadCalls(host, other)
          XCTAssertEqual(theirs.call(TarwinCall.threadCreate, launchWords()).status, 0)
        }
      }
      let job = tasks.call(TarwinCall.jobCreate, [root, host.policy()])
      let thread = threads.call(TarwinCall.threadCreate, launchWords())
      let own = host.install(process.pointee.header, in: process)
      XCTAssertEqual(job.status, 0)
      XCTAssertEqual(thread.status, 0)
      var kernel = info(host, process)
      let rounds = 20_000
      var best = UInt64.max
      for _ in 0..<5 {
        let start = cpuNanoseconds()
        for _ in 0..<rounds {
          let a = kernel.call(TarwinCall.objectInfo, [job.first, UInt64(TarwinKind.job), 1, out, 96])
          let b = kernel.call(TarwinCall.objectInfo, [own, UInt64(TarwinKind.process), 1, out, 96])
          let c = kernel.call(
            TarwinCall.objectInfo, [thread.first, UInt64(TarwinKind.thread), 1, out, 96])
          precondition(a.status == 0 && b.status == 0 && c.status == 0)
        }
        best = min(best, (cpuNanoseconds() - start) / UInt64(rounds))
      }
      costs.append(best)
      print("TaskInfoTests.objectInfo beside \(live) jobs and processes: \(best) ns per three records")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }
}
