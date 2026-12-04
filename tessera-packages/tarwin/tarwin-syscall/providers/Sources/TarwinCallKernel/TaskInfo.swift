import TarwinABI
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyscall

/// What the scheduler and the memory package hold about one process, as
/// `Object.info` reports it (LibTessera section 11.2).
public struct ProcessUsage: Equatable, Sendable {
  /// When the process's main thread was first made runnable, on the
  /// Boottime clock; zero for a process that was never started.
  public var startTime: UInt64
  /// The CPU time of all its threads, stopped ones included, in nanoseconds.
  public var cpuTime: UInt64
  public var residentBytes: UInt64
  public var mappedBytes: UInt64

  @_semantics("tarwin.context.any")
  public init(startTime: UInt64, cpuTime: UInt64, residentBytes: UInt64, mappedBytes: UInt64) {
    self.startTime = startTime
    self.cpuTime = cpuTime
    self.residentBytes = residentBytes
    self.mappedBytes = mappedBytes
  }
}

/// What the `Process`, `Job` and `Thread` info records need beyond
/// `CallMachine`: the figures the scheduler and the memory package keep.
/// Each is called with no call-layer lock held and answers in constant time
/// from what its owner already accumulates; none may sleep or fault.
public protocol TaskUsageMachine: CallMachine {
  @_semantics("tarwin.context.any")
  func usage(ofProcess process: UnsafeMutablePointer<ProcessCallState>) -> ProcessUsage
  /// The CPU time `thread` of `process` has run for, in nanoseconds; kept
  /// after the thread has stopped for as long as its object exists.
  @_semantics("tarwin.context.any")
  func cpuTime(
    ofThread thread: UnsafePointer<ObjectHeader>,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> UInt64
  /// The CPU time charged to the job and every job beneath it, in
  /// nanoseconds (the accumulator behind the job's CPU limit, Tarwin §11.1).
  @_semantics("tarwin.context.any")
  func cpuTime(ofJob job: UnsafePointer<ObjectHeader>) -> UInt64
}

extension KernelTaskSpace {
  /// The memory package's charge: `process` now has a footprint of `bytes`
  /// (Tarwin §13.13). False, with nothing changed, when the process has left
  /// its job or the growth would take its job or an ancestor past its memory
  /// limit (Tarwin §11.1). The footprint leaves the job's accounting when the
  /// process terminates (§11.5). The cost is the depth of the process's job.
  // Invariant: `process` is one of the space's pinned process states.
  @_semantics("tarwin.context.any")
  public func setFootprint(
    of process: UnsafeMutablePointer<ProcessCallState>, to bytes: UInt64
  ) -> Bool {
    // The membership key is set once, when the process is made.
    let member = unsafe process.pointee.member
    treeLock.lock()
    let accepted = tree.resizeFootprint(member, to: bytes)
    treeLock.unlock()
    return accepted
  }

  /// `Object.info` for the objects the task space owns (Tarwin §9.5,
  /// LibTessera sections 7.2 and 11.2): version 1 of `ThreadInfo`,
  /// `ProcessInfo` or `JobInfo`, copied to the caller's buffer. Nil when
  /// `object` is not a job, process or thread of this space, which leaves
  /// the topic to the object's own package. A `CallMachine.objectInfo`
  /// starts with this.
  ///
  /// The call layer has resolved the handle with `Inspect`, holds a reference
  /// to `object` for the whole call and has checked that the topic is the
  /// object's type; `caller` is the calling thread's process. The record is
  /// one snapshot: it is built in kernel scratch under the lock that guards
  /// what it reads (the process's lock, or the job-tree lock for a job) and
  /// copied out after the lock is released, since the copy may fault. A
  /// version nobody defines is `unsupported` and a buffer shorter than the
  /// record is `bufferTooSmall` with the record's size; neither writes
  /// anything. The cost does not depend on how many jobs, processes, threads
  /// or handles exist.
  ///
  /// A thread handle never leaves its process (Tarwin §11.3: it carries no
  /// `Transfer`), so a thread's record is guarded by the caller's own lock.
  /// A thread of another process is `unsupported`: the lock that guards its
  /// record is not one this call may take.
  // Invariant: `object` is the header the caller pinned, and `caller` one of
  // the space's pinned process states. The scratch is this frame's, written
  // only inside its size; the user address goes only to the machine's
  // fault-recoverable accessors.
  public func objectInfo<M: TaskUsageMachine>(
    _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
    bytesAvailable: UInt64, caller: UnsafeMutablePointer<ProcessCallState>, machine: M
  ) -> ObjectInfoOutcome? {
    let kind = unsafe object.pointee.kind
    var scratch: (
      UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
      UInt64
    ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    let required: UInt64
    var written = false
    if kind == TarwinKind.process, let process = unsafe self.process(of: object) {
      required = ObjectInfoWire.processV1Bytes
      guard version == 1 else { return .unsupported }
      guard bytesAvailable >= required else { return .bufferTooSmall(required) }
      let usage = unsafe machine.usage(ofProcess: process)
      unsafe process.pointee.lock.lock()
      written = withUnsafeMutableBytes(of: &scratch) { raw in
        unsafe process.pointee.execution.writeInfo(
          version: version, into: raw, appId: process.pointee.identity.appId,
          isMain: process.pointee.identity.isMain, startTime: usage.startTime,
          cpuTime: usage.cpuTime, residentBytes: usage.residentBytes,
          mappedBytes: usage.mappedBytes)
      }
      unsafe process.pointee.lock.unlock()
    } else if kind == TarwinKind.job, let slot = unsafe jobSlot(of: object) {
      required = ObjectInfoWire.jobV1Bytes
      guard version == 1 else { return .unsupported }
      guard bytesAvailable >= required else { return .bufferTooSmall(required) }
      let cpuTime = unsafe machine.cpuTime(ofJob: object)
      treeLock.lock()
      if let key = key(ofJob: slot) {
        written = withUnsafeMutableBytes(of: &scratch) { raw in
          unsafe tree.writeInfo(key, version: version, into: raw, cpuTime: cpuTime)
        }
      }
      treeLock.unlock()
    } else if kind == TarwinKind.thread, let record = unsafe threads?.pointee.record(of: object) {
      required = ObjectInfoWire.threadV1Bytes
      guard version == 1 else { return .unsupported }
      // The record's process is set once, when the thread object is made.
      guard unsafe record.pointee.process == caller.pointee.member else { return .unsupported }
      guard bytesAvailable >= required else { return .bufferTooSmall(required) }
      let cpuTime = unsafe machine.cpuTime(ofThread: object, of: caller)
      unsafe caller.pointee.lock.lock()
      written = withUnsafeMutableBytes(of: &scratch) { raw in
        unsafe record.pointee.writeInfo(version: version, into: raw, cpuTime: cpuTime)
      }
      unsafe caller.pointee.lock.unlock()
    } else {
      return nil
    }
    guard written else { return .unsupported }
    let copied = withUnsafeBytes(of: &scratch) { raw in
      unsafe copyBytesToUser(
        to: address, from: UnsafeRawBufferPointer(rebasing: raw[..<Int(required)]),
        range: machine.userRange, primitive: machine.copy)
    }
    return copied ? .written(required) : .fault
  }
}
