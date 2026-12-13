import TarwinObject
import TarwinTaskCore

/// Copyable capability to the fixed storage and synchronization owner behind
/// lifecycle thread-control mutations.
///
/// This protocol is intentionally separate from
/// `LifecycleTaskExecutionBacking`: object-information staging is a read-only
/// fixed-scratch operation, while thread control mutates exact execution
/// generations and the job table. A conformance must resolve the thread-object
/// association, keep the selected noncopyable lifecycle and job table
/// serialized for the whole closure and pass the associated process object
/// koid as the closure's third argument. It returns nil only when no live
/// association/backing pair serves the object. The closure never copies to
/// user memory or waits. When the operation is a scheduler transaction, the
/// caller enters scheduler
/// serialization before resolution and supplies that serialization's inner
/// state mutation; the mutation must not enter a public scheduler edge that
/// would acquire the same serialization again, and must not re-enter
/// lifecycle or job-table ownership. This preserves the machine-wide order
/// scheduler serialization, then lifecycle/job backing serialization.
public protocol LifecycleTaskExecutionMutationBacking {
  func withMutatingProcessLifecycle<R>(
    forThreadObjectKoid objectKoid: UInt64,
    _ body: (inout ProcessExecutionLifecycle, inout JobTable, UInt64) -> R
  ) -> R?
}

/// Availability of one pinned thread object for lifecycle-owned control.
/// `.outcome` carries the exact operation outcome. `.badState` means the
/// object association and backing agree but no resident execution generation
/// backs the stable thread object any more, the same public bad-state shape
/// as a stopped thread. `.unsupported` means the pinned object is not task
/// thread evidence or the machine association/backing evidence disagrees;
/// handle validity, object lifetime and Manage rights were decided before
/// this resolution edge.
public enum LifecycleThreadMutationResolution<Outcome> {
  case outcome(Outcome)
  case badState
  case unsupported
}

/// Resolution from pinned thread objects to lifecycle-owned execution control
/// transactions.
///
/// The object owner supplies a pinned thread object after handle, kind,
/// lifetime and Manage-rights validation. The mutation backing supplies the
/// indexed machine association and synchronized mutable access to the exact
/// process lifecycle and job table as one atomic ownership edge. This edge
/// never interprets a user handle, scans process backing or turns
/// a bare scalar into a lifecycle pointer. For the four scheduler
/// transactions below, the supplied mutation is the scheduler owner's inner
/// serialized state change, not a nested call into a public scheduler entry;
/// the caller owns that outer serialization so lifecycle/job backing always
/// nests beneath it in one machine-wide lock order.
@safe
public enum LifecycleThreadManagementResolution {
  /// Resolve one pinned thread object and invoke `operation` with its exact
  /// resident generation, process lifecycle and job table. This shared edge
  /// is the only object-association interpretation performed by the control
  /// resolutions below.
  @_semantics("tarwin.context.any")
  private static func withResolvedThread<Backing: LifecycleTaskExecutionMutationBacking, R>(
    backing: Backing,
    object: UnsafePointer<ObjectHeader>,
    operation: (inout ProcessExecutionLifecycle, inout JobTable, ThreadExecutionToken) -> R
  ) -> LifecycleThreadMutationResolution<R> {
    guard unsafe object.pointee.kind == TarwinKind.thread else { return .unsupported }
    let objectKoid = unsafe object.pointee.koid
    guard let resolved = backing.withMutatingProcessLifecycle(
      forThreadObjectKoid: objectKoid, {
        lifecycle, jobs, processObjectKoid in
        guard lifecycle.processObjectKoid == processObjectKoid else {
          return LifecycleThreadMutationResolution<R>.unsupported
        }
        guard let token = lifecycle.threadToken(forObjectID: objectKoid) else {
          return LifecycleThreadMutationResolution<R>.badState
        }
        return .outcome(operation(&lifecycle, &jobs, token))
      })
    else { return .unsupported }
    return resolved
  }

  /// Exact current realtime authority of the process owning a resolved
  /// generation. Launch entitlements are immutable admission evidence while
  /// the job ancestry is mutable policy; consulting both inside backing
  /// serialization prevents a stale caller copy from surviving ceiling
  /// tightening.
  private static func permitsRealtime(
    lifecycle: borrowing ProcessExecutionLifecycle,
    jobs: borrowing JobTable
  ) -> Bool {
    let launchRealtime = (lifecycle.launch.entitlements
      & TarwinEntitlement.schedulingRealtime) != 0
    return launchRealtime && jobs.allowsEntitlements(
      in: lifecycle.job, entitlements: TarwinEntitlement.schedulingRealtime)
  }

  /// Replace the requested QoS of the exact resident generation behind one
  /// pinned thread object. The scheduler mutation receives the exact token,
  /// old class and replacement class. Its result is preserved whether it
  /// commits or declines; a decline also restores execution truth bit-for-bit
  /// inside the same backing serialization.
  @_semantics("tarwin.context.any")
  public static func transactQoS<Backing: LifecycleTaskExecutionMutationBacking, Result>(
    backing: Backing,
    object: UnsafePointer<ObjectHeader>,
    qos: UInt8,
    mutation: (ThreadExecutionToken, UInt8, UInt8) -> (result: Result, commit: Bool)
  ) -> LifecycleThreadMutationResolution<ProcessQoSTransactionOutcome<Result>> {
    unsafe withResolvedThread(backing: backing, object: object) {
      lifecycle, jobs, token in
      // Class five is realtime authority even when the operation uses the
      // ordinary QoS edge rather than a deadline reservation.
      return lifecycle.transactThreadQoS(
        of: token,
        qos: qos,
        realtimeEntitled: permitsRealtime(lifecycle: lifecycle, jobs: jobs),
        jobs: &jobs
      ) { old, replacement in
        mutation(token, old, replacement)
      }
    }
  }

  /// Replace relative priority and requested slice for the exact resident
  /// generation behind one pinned thread object. The scheduler mutation
  /// receives exact token evidence beside the old and replacement contracts
  /// so queue placement can prove it is mutating the same generation the
  /// lifecycle validated.
  @_semantics("tarwin.context.any")
  public static func transactScheduling<Backing: LifecycleTaskExecutionMutationBacking, Result>(
    backing: Backing,
    object: UnsafePointer<ObjectHeader>,
    relativePriority: Int,
    requestedSlice: UInt64,
    mutation: (ThreadExecutionToken, ThreadSchedulingContract, ThreadSchedulingContract)
      -> (result: Result, commit: Bool)
  ) -> LifecycleThreadMutationResolution<ProcessSchedulingTransactionOutcome<Result>> {
    unsafe withResolvedThread(backing: backing, object: object) {
      lifecycle, _, token in
      lifecycle.transactThreadScheduling(
        of: token,
        relativePriority: relativePriority,
        requestedSlice: requestedSlice
      ) { old, replacement in
        mutation(token, old, replacement)
      }
    }
  }

  /// Install or replace deadline execution state for the exact resident
  /// generation behind one pinned thread object as one execution/job/
  /// scheduler transaction. `old` is the scheduler's replacement evidence in
  /// parts per billion and must match the generation's current reservation
  /// before any owner mutates.
  @_semantics("tarwin.context.any")
  public static func transactRealtime<Backing: LifecycleTaskExecutionMutationBacking, Result>(
    backing: Backing,
    object: UnsafePointer<ObjectHeader>,
    replacing old: UInt64,
    period: UInt64,
    computation: UInt64,
    constraint: UInt64,
    mutation: (ThreadExecutionToken, ThreadRealtimeContract) -> (result: Result, commit: Bool)
  ) -> LifecycleThreadMutationResolution<ProcessRealtimeTransactionOutcome<Result>> {
    unsafe withResolvedThread(backing: backing, object: object) {
      lifecycle, jobs, token in
      // Realtime authority is not independent caller input here; it is the
      // process's exact launch/job evidence at this serialized instant.
      return lifecycle.transactThreadRealtime(
        of: token,
        replacing: old,
        period: period,
        computation: computation,
        constraint: constraint,
        realtimeEntitled: permitsRealtime(lifecycle: lifecycle, jobs: jobs),
        jobs: &jobs
      ) { contract in
        mutation(token, contract)
      }
    }
  }

  /// Withdraw the deadline reservation of the exact resident generation
  /// behind one pinned thread object under thermal or system policy authority
  /// as one execution/job/scheduler transaction.
  @_semantics("tarwin.context.any")
  public static func transactRealtimeRevocation<
    Backing: LifecycleTaskExecutionMutationBacking, Result
  >(
    backing: Backing,
    object: UnsafePointer<ObjectHeader>,
    mutation: (ThreadExecutionToken, ThreadRealtimeContract) -> (result: Result, commit: Bool)
  ) -> LifecycleThreadMutationResolution<ProcessRealtimeRevocationTransactionOutcome<Result>> {
    unsafe withResolvedThread(backing: backing, object: object) {
      lifecycle, jobs, token in
      lifecycle.transactThreadRealtimeRevocation(of: token, jobs: &jobs) { contract in
        mutation(token, contract)
      }
    }
  }

  /// Request the lower-level execution stop primitive for the exact resident
  /// generation behind one pinned thread object. This is the primitive used
  /// by process termination and other execution-owner machinery: unlike the
  /// public direct-kill operation it can retire a never-started member.
  /// A returned `.stopRequested` is the exact point at which stop authority
  /// has been accepted; the architecture or scheduler owner may then perform
  /// its machine stop outside this backing serialization. Immediate
  /// before-start and safe-point completion outcomes already include their
  /// exact membership and process-death accounting.
  @_semantics("tarwin.context.any")
  public static func requestStop<Backing: LifecycleTaskExecutionMutationBacking>(
    backing: Backing,
    object: UnsafePointer<ObjectHeader>,
    resources: ProcessResourceSummary,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> LifecycleThreadMutationResolution<ProcessExecutionStopRequestOutcome> {
    unsafe withResolvedThread(backing: backing, object: object) {
      lifecycle, jobs, token in
      lifecycle.requestThreadStop(
        token,
        resources: resources,
        jobs: &jobs,
        alreadyAtSafePoint: alreadyAtSafePoint)
    }
  }

  /// Request public `Thread.kill` authority for the exact resident generation
  /// behind one pinned thread object. Object identity, owner-slot association,
  /// generation, started-thread state and live-process state are validated in
  /// the same backing-serialized edge as the stop mutation, so no start, exit,
  /// prior kill or process-death claim can interpose. A returned
  /// `.stopRequested` is the sole outcome that owes machine stop delivery;
  /// an already-at-safe-point outcome is already membership-complete.
  @_semantics("tarwin.context.any")
  public static func requestDirectKill<Backing: LifecycleTaskExecutionMutationBacking>(
    backing: Backing,
    object: UnsafePointer<ObjectHeader>,
    resources: ProcessResourceSummary,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> LifecycleThreadMutationResolution<ProcessExecutionDirectKillOutcome> {
    unsafe withResolvedThread(backing: backing, object: object) {
      lifecycle, jobs, token in
      lifecycle.requestDirectThreadKill(
        token,
        resources: resources,
        jobs: &jobs,
        alreadyAtSafePoint: alreadyAtSafePoint)
    }
  }

  /// Complete the machine safe point owed by a previously accepted kill or
  /// process-termination stop for the exact resident generation behind one
  /// pinned thread object. The architecture or scheduler invokes this only
  /// after it has driven that generation to the boundary outside backing
  /// serialization. The completion itself re-enters backing serialization so
  /// membership debit, realtime release and process-death accounting remain
  /// atomic with job-table mutation and association withdrawal cannot
  /// interpose.
  @_semantics("tarwin.context.any")
  public static func completeStop<Backing: LifecycleTaskExecutionMutationBacking>(
    backing: Backing,
    object: UnsafePointer<ObjectHeader>,
    resources: ProcessResourceSummary
  ) -> LifecycleThreadMutationResolution<ProcessExecutionThreadEndOutcome> {
    unsafe withResolvedThread(backing: backing, object: object) {
      lifecycle, jobs, token in
      lifecycle.completeThreadStop(token, resources: resources, jobs: &jobs)
    }
  }
}
