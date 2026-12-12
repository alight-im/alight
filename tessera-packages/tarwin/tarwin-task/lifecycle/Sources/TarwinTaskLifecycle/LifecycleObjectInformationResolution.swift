import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import TarwinTaskCore

/// Copyable capability to the fixed storage and synchronization owner behind
/// lifecycle task-object information resolution.
///
/// The pinned backing storage owns the noncopyable `ProcessExecutionLifecycle`
/// values and the recursive `JobTable`; this directory/resolution edge never
/// turns an owner token into a pointer itself. A conformance is therefore a
/// machine capability naming that storage, not the storage object, in the
/// same way a machine copy primitive is a capability to an architecture's
/// user-access routine. `withProcessLifecycle` must synchronize
/// every read of the selected lifecycle for the duration of its closure and
/// must return nil only when that owner token is not live process-execution
/// backing. `withJobTable` must do the same for the job table.
///
/// Closures supplied by object-information resolution only serialize into
/// kernel scratch. Implementations must not copy to user memory, wait, fault
/// intentionally or mutate object authority inside them. The user copy occurs
/// after the closure has returned, so an implementation that serializes with
/// a process/job lock can release that lock before the faulting copy phase.
public protocol LifecycleTaskExecutionBacking {
  func withProcessLifecycle<R>(
    owner: UInt32,
    _ body: (borrowing ProcessExecutionLifecycle) -> R
  ) -> R?

  func withJobTable<R>(
    _ body: (borrowing JobTable) -> R
  ) -> R
}

/// Resolution from pinned process, thread and job objects to lifecycle-owned
/// canonical Object.info bytes.
///
/// `TaskExecutionObjectDirectory` supplies the indexed object-to-owner proof;
/// the backing supplies synchronized access to the owner slot; task core
/// supplies fixed-size canonical serialization. User memory is touched only
/// in the final copy phase and only through the architecture's unprivileged
/// copy primitive. This keeps the lock ordering of the older task-space
/// producer: object state is sampled under owner synchronization, then the
/// faulting copy is made after that synchronization has been released.
///
/// The pinned object header remains object-owner evidence. This resolver does
/// not interpret handles, Inspect rights, object lifetime or foreign topics:
/// all were decided before `LifecycleTaskObjectInformationMachine.objectInfo`
/// was entered. Unsupported means that no live task execution/job state backs
/// the pinned object or that machine composition evidence disagrees; it is
/// never malformed scalar input.
@safe
public enum LifecycleTaskObjectInformationResolution {
  /// Resolve and publish one already canonical task-owned request. The fixed
  /// 96-byte scratch is the maximum version-one record size used by
  /// `LifecycleObjectInformationPublication`; no allocation or variable-size
  /// object buffer exists in this path.
  @_semantics("tarwin.context.any")
  public static func objectInfo<Copy: UserCopyPrimitive, Backing: LifecycleTaskExecutionBacking>(
    directory: borrowing TaskExecutionObjectDirectory,
    backing: Backing,
    copy: Copy,
    userRange: Range<UInt64>,
    object: UnsafePointer<ObjectHeader>,
    request: TaskObjectInformationRequest
  ) -> ObjectInfoOutcome {
    if case .tooSmall(let required) = request.outputSizing {
      return .bufferTooSmall(required)
    }
    let objectKoid = unsafe object.pointee.koid
    var scratchStorage = InlineArray<96, UInt8>(repeating: 0)
    return withUnsafeMutableBytes(of: &scratchStorage) { scratch in
      let stage: TaskObjectInformationStageOutcome
      switch unsafe object.pointee.kind {
      case TarwinKind.process:
        guard let owner = directory.owner(forProcessObjectKoid: objectKoid),
          let staged = backing.withProcessLifecycle(owner: owner, { lifecycle in
            guard lifecycle.processObjectKoid == objectKoid else {
              return TaskObjectInformationStageOutcome.unknownObject
            }
            return unsafe TaskObjectInformationCopyPublication.stageProcess(
              lifecycle,
              request: request,
              scratch: scratch)
          })
        else { return .unsupported }
        stage = staged

      case TarwinKind.thread:
        guard let evidence = directory.ownerEvidence(forThreadObjectKoid: objectKoid),
          let staged = backing.withProcessLifecycle(owner: evidence.owner, { lifecycle in
            guard lifecycle.processObjectKoid == evidence.processObjectKoid,
              let token = lifecycle.threadToken(forObjectID: objectKoid)
            else {
              return TaskObjectInformationStageOutcome.unknownObject
            }
            return unsafe TaskObjectInformationCopyPublication.stageThread(
              lifecycle,
              token: token,
              request: request,
              scratch: scratch)
          })
        else { return .unsupported }
        stage = staged

      case TarwinKind.job:
        stage = backing.withJobTable { jobs in
          unsafe TaskObjectInformationCopyPublication.stageJob(
            jobs,
            job: objectKoid,
            request: request,
            scratch: scratch)
        }

      default:
        return .unsupported
      }

      guard case .staged = stage else {
        return LifecycleObjectInformationPublication.machineOutcome(stage)
      }
      let outcome = unsafe TaskObjectInformationCopyPublication.copyStaged(
        request,
        scratch: scratch
      ) { address, bytes in
        unsafe copyBytesToUser(to: address, from: bytes, range: userRange, primitive: copy)
      }
      return LifecycleObjectInformationPublication.machineOutcome(outcome)
    }
  }
}
