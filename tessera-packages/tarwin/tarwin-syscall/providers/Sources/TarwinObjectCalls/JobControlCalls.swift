import TarwinABI
import TarwinObject
import TarwinSyscall

/// Kernel boundary for job control. The implementation owns the registry that
/// maps each job object to its JobTree key, the object allocator that mints
/// fresh job headers, and the scheduler queue that stops member processes.
public protocol JobControlContext {
  /// Resolve the user-supplied job handle under its table epoch, requiring
  /// exact job type and the complete rights mask. Hold the tree, registry and
  /// table locks across body. `stop` queues a kick for a member process whose
  /// standing changed (its job was killed, frozen, thawed or given a narrower
  /// policy), for a termination, scheduling-state or policy recheck; it never
  /// re-enters the tree.
  mutating func withJob<R>(
    named: UInt64, need: UInt64,
    _ body: (JobKey, inout JobTree, inout HandleTable, (ProcessKey) -> Void) -> R
  ) -> ObjectLookup<R>
  /// `withJob`, additionally passing brackets for the implementation's
  /// realtime-accounting leaf serialization. They bracket any bounded mutation
  /// of JobTree registration or policy storage. `withJob` already holds the
  /// tree lock; the scheduler's reservation transaction holds the same leaf
  /// without that lock, so a store to the policy structure containing a
  /// realtime cap must use this exact ordering. The brackets are nonescaping
  /// and surround tree mutation only: never a kick, allocation, sleep or
  /// re-entry of the implementation. Contexts that do not compose realtime
  /// accounting may use the protocol extension's empty brackets; production
  /// task spaces override this surface with the real leaf.
  mutating func withJobAndRealtimeSerialization<R>(
    named: UInt64, need: UInt64,
    _ body: (
      JobKey, inout JobTree, inout HandleTable, (ProcessKey) -> Void,
      (lock: () -> Void, unlock: () -> Void)
    ) -> R
  ) -> ObjectLookup<R>
  /// Mint a fresh, unpublished job object owned by the given job, outside the
  /// tree and table locks. Nil when the object allocator is exhausted. The
  /// object is not registered anywhere yet; a failed creation must return it
  /// with unmint.
  mutating func mintJob(ownerJob: UInt64) -> UnsafePointer<ObjectHeader>?
  mutating func unmint(_ header: UnsafePointer<ObjectHeader>)
  /// Fixed job-registration storage outside the object layer's own `JobNode`
  /// and header: the implementation's parallel job slot and node-to-slot
  /// directory entry. It is charged atomically with registration and reversed
  /// at job destruction. Compositions without such storage use zero.
  var additionalOccupiedJobMemory: UInt64 { get }
  var userRange: Range<UInt64> { get }
  /// Fault-recoverable copy of user memory, before acquiring locks.
  mutating func readWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool
}

private func jobError(_ code: UInt32) -> CallResult {
  CallResult(status: syscallStatus(code, 1))
}

/// LibTessera §11.2 JobPolicy, 64 bytes. Fields absent from the public struct
/// (entitlement ceiling, jetsam band, I/O rank, kill-on-close) are inherited
/// from the effective policy of the parent or current job: this ABI can only
/// tighten them.
private struct JobPolicyWire {
  var processes: UInt32 = 0
  var threadsPerProcess: UInt32 = 0
  var handlesPerProcess: UInt32 = 0
  var footprint: UInt64 = 0
  var cpuShare: UInt32 = 0
  var maxQos: UInt32 = 0
  var denials: UInt32 = 0

  // Invariant: `words` holds exactly eight words (the guard below), so indices
  // 0 to 7 are inside it.
  init?(words: UnsafeMutableBufferPointer<UInt64>) {
    guard words.count == 8 else { return nil }
    processes = unsafe UInt32(truncatingIfNeeded: words[0])
    threadsPerProcess = unsafe UInt32(truncatingIfNeeded: words[0] >> 32)
    handlesPerProcess = unsafe UInt32(truncatingIfNeeded: words[1])
    footprint = unsafe words[2]
    cpuShare = unsafe UInt32(truncatingIfNeeded: words[3])
    maxQos = unsafe UInt32(truncatingIfNeeded: words[3] >> 32)
    let flags = unsafe UInt32(truncatingIfNeeded: words[4])
    // Every reserved wire field must be zero. A nonzero reserved field may
    // acquire meaning in a later train; accepting it here would silently
    // enforce a different policy than the caller requested.
    guard flags & ~7 == 0, unsafe words[1] >> 32 == 0, unsafe words[4] >> 32 == 0,
      unsafe words[5] == 0, unsafe words[6] == 0, unsafe words[7] == 0
    else { return nil }
    denials = flags
    // Values beyond Tarwin §32 cannot be represented by the kernel and are
    // malformed policy input, not quota exhaustion at creation time.
    guard processes <= 1_048_576, threadsPerProcess <= ThreadLayout.maximumPerProcess,
      maxQos <= 5, handlesPerProcess <= HandleLayout.maximumSlots
    else { return nil }
  }

  /// Resolve what the caller left unstated and inherit every axis the wire
  /// cannot express, so the tree's tightening equality compares only what
  /// the caller chose. A zero memoryLimit or cpuShare inherits the ceiling.
  /// A zero maxThreads or maxHandlesPerProcess states no width: a new job
  /// gets the §32 default (or the ceiling, where an ancestor is narrower),
  /// and Job.setPolicy keeps the job's current width (EX-130).
  func limits(inheriting ceiling: JobLimits, creating: Bool) -> JobLimits {
    JobLimits(
      processes: processes,
      threadsPerProcess: creating
        ? JobLimits.threadsPerProcess(requested: threadsPerProcess, ceiling: ceiling.threadsPerProcess)
        : (threadsPerProcess == 0 ? ceiling.threadsPerProcess : threadsPerProcess),
      handlesPerProcess: creating
        ? JobLimits.handlesPerProcess(requested: handlesPerProcess, ceiling: ceiling.handlesPerProcess)
        : (handlesPerProcess == 0 ? ceiling.handlesPerProcess : handlesPerProcess),
      footprint: footprint == 0 ? ceiling.footprint : footprint,
      cpuShare: cpuShare == 0 ? ceiling.cpuShare : cpuShare,
      realtimeLimitPpb: ceiling.realtimeLimitPpb,
      maxQos: UInt8(maxQos), jetsamBand: ceiling.jetsamBand, ioRank: ceiling.ioRank,
      entitlements: ceiling.entitlements,
      denials: denials | ceiling.denials, killOnClose: ceiling.killOnClose)
  }

  /// True when every caller-chosen axis is at most the ceiling. An unstated
  /// (zero) axis never loosens. Loosening is AccessDenied, per LibTessera
  /// §11.3.
  func tightened(by ceiling: JobLimits) -> Bool {
    processes <= ceiling.processes && threadsPerProcess <= ceiling.threadsPerProcess
      && handlesPerProcess <= ceiling.handlesPerProcess
      && (footprint == 0 || footprint <= ceiling.footprint)
      && (cpuShare == 0 || cpuShare <= ceiling.cpuShare)
      && maxQos <= ceiling.maxQos
  }
}

private enum JobControlOutcome {
  case ok, loose, failed, noSlots, installed(UInt64)
}

extension JobControlContext {
  public var additionalOccupiedJobMemory: UInt64 { 0 }

  /// Compatibility form for routing fixtures and compositions that have no
  /// realtime job ledger. It preserves the original job-control context
  /// contract; a production composition with the ledger overrides the method
  /// rather than accepting empty serialization.
  public mutating func withJobAndRealtimeSerialization<R>(
    named: UInt64, need: UInt64,
    _ body: (
      JobKey, inout JobTree, inout HandleTable, (ProcessKey) -> Void,
      (lock: () -> Void, unlock: () -> Void)
    ) -> R
  ) -> ObjectLookup<R> {
    withJob(named: named, need: need) { key, tree, table, kick in
      withoutActuallyEscaping(kick) { forwardingKick in
        body(key, &tree, &table, forwardingKick, (lock: {}, unlock: {}))
      }
    }
  }
}

public struct JobControlCalls<C: JobControlContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.jobCreate, TarwinCall.jobSetPolicy: 2
    case TarwinCall.jobKill, TarwinCall.jobFreeze, TarwinCall.jobThaw: 1
    default: nil
    }
  }
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  // Invariant: Buffers are kernel scratch, sliced only inside the size they
  // were made with; a user address is never turned into a pointer and goes to
  // the context's fault-recoverable copy.
  private mutating func decode(_ address: UInt64) -> JobPolicyWire? {
    guard address & 7 == 0, context.userRange.contains(address),
      64 <= context.userRange.upperBound - address
    else { return nil }
    var storage = InlineArray<8, UInt64>(repeating: 0)
    return withUnsafeMutableBytes(of: &storage) { raw in
      let buffer = unsafe raw.bindMemory(to: UInt64.self)
      guard unsafe context.readWords(from: address, into: buffer) else { return nil }
      return unsafe JobPolicyWire(words: buffer)
    }
  }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it. An object header comes from
  // a pinned handle, a held grant or a fresh mint and is alive for the whole
  // use.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number) else { return jobError(10) }
    guard words.count == Int(count) else { return jobError(1) }
    // §9.3.2: prove the job's type and Manage right before copying user memory.
    // The resolution also yields the parent's koid, needed to mint outside the
    // locks for Job.create.
    var ownerJob: UInt64 = 0
    switch unsafe context.withJobAndRealtimeSerialization(named: words[0], need: TarwinRights.manage, { key, _, _, _, _ in key.id }) {
    case .invalidHandle: return jobError(2)
    case .wrongType: return jobError(3)
    case .accessDenied: return jobError(4)
    case .value(let id): ownerJob = id
    }
    if number == TarwinCall.jobKill || number == TarwinCall.jobFreeze || number == TarwinCall.jobThaw {
      switch unsafe context.withJobAndRealtimeSerialization(named: words[0], need: TarwinRights.manage, { key, tree, _, kick, _ in
        let transition: JobStateTransition
        switch number {
        case TarwinCall.jobKill:
          transition = tree.killTransition(key)
        case TarwinCall.jobFreeze:
          transition = tree.frozenTransition(true, job: key)
        default:
          transition = tree.frozenTransition(false, job: key)
        }
        guard transition != .refused else { return false }
        // Members recheck the inherited gate at their next user return. The
        // scheduler kick is needed in both directions: freeze must reach a
        // running thread without a voluntary blocking point, and thaw must
        // wake threads already held at that gate. A repeated idempotent call
        // changes no standing and therefore neither walks nor kicks the
        // subtree again.
        if transition == .changed { tree.visitMembers(of: key) { kick($0) } }
        return true
      }) {
      case .value(let ok): return ok ? CallResult() : jobError(23)
      case .invalidHandle: return jobError(2)
      case .wrongType: return jobError(3)
      case .accessDenied: return jobError(4)
      }
    }
    guard let wire = unsafe decode(words[1]) else { return jobError(1) }
    if number == TarwinCall.jobSetPolicy {
      switch unsafe context.withJobAndRealtimeSerialization(named: words[0], need: TarwinRights.manage, { key, tree, _, kick, realtimeSerialization in
        guard let ceiling = tree.policy(key), wire.tightened(by: ceiling) else {
          return JobControlOutcome.loose
        }
        let limits = wire.limits(inheriting: ceiling, creating: false)
        realtimeSerialization.lock()
        let tightened = tree.tighten(key, to: limits)
        realtimeSerialization.unlock()
        guard tightened else { return .failed }
        // A narrowed policy changes the standing of every process beneath the
        // job (its CPU share, QoS ceiling and footprint limit; section 11.1):
        // each is kicked so the scheduler and the memory package read it
        // again. A call that states the policy the job already has kicks
        // nobody.
        if limits != ceiling { tree.visitMembers(of: key) { kick($0) } }
        return .ok
      }) {
      case .value(.ok): return CallResult()
      case .value(.loose): return jobError(4)
      case .value(.failed), .value(.noSlots), .value(.installed): return jobError(23)
      case .invalidHandle: return jobError(2)
      case .wrongType: return jobError(3)
      case .accessDenied: return jobError(4)
      }
    }
    // Job.create. Minting allocates before the locks; the child is registered
    // and published under them, and a full handle table or job registry rolls
    // the mint back.
    guard let header = unsafe context.mintJob(ownerJob: ownerJob) else { return jobError(30) }
    let additionalOccupiedBytes = context.additionalOccupiedJobMemory
    let outcome = unsafe context.withJobAndRealtimeSerialization(named: words[0], need: TarwinRights.manage) { key, tree, table, _, realtimeSerialization in
      guard let ceiling = tree.policy(key), wire.tightened(by: ceiling) else {
        return JobControlOutcome.loose
      }
      realtimeSerialization.lock()
      let createdKey = unsafe tree.create(
        header.pointee, under: key, policy: wire.limits(inheriting: ceiling, creating: true),
        additionalOccupiedBytes: additionalOccupiedBytes)
      realtimeSerialization.unlock()
      guard let child = createdKey else { return .noSlots }
      switch unsafe table.install(header, rights: TarwinObjectRights.jobCreated) {
      case .installed(let name): return .installed(name)
      default:
        realtimeSerialization.lock()
        _ = tree.remove(child)
        realtimeSerialization.unlock()
        return .noSlots
      }
    }
    switch outcome {
    case .value(.installed(let name)): return CallResult(first: name)
    case .value(.loose):
      unsafe context.unmint(header)
      return jobError(4)
    case .value(.noSlots):
      unsafe context.unmint(header)
      return jobError(33)
    case .value(.ok), .value(.failed):
      unsafe context.unmint(header)
      return jobError(23)
    case .invalidHandle:
      unsafe context.unmint(header)
      return jobError(2)
    case .wrongType:
      unsafe context.unmint(header)
      return jobError(3)
    case .accessDenied:
      unsafe context.unmint(header)
      return jobError(4)
    }
  }
}
