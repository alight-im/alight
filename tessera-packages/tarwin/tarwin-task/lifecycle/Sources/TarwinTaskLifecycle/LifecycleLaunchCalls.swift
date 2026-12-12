import TarwinABI
import TarwinKernelCalls
import TarwinLaunchKernel
import TarwinObjectCalls
import TarwinSyscall
import TarwinTaskCore

/// The complete launch-half of Tarwin §11's syscall surface: the public
/// process/job/thread calls of `LifecycleCalls`, the asynchronous
/// `Process.launch` request call, and the Launcher service's private
/// `Launch.next`/`Launch.complete` calls. `Process.launch` is already inside
/// `LifecycleCalls`; this type adds the service half only when composition
/// uses the kernel launch context, keeping the two ends of the exact same
/// request queue adjacent rather than letting a kernel wire one end and
/// forget the other.
///
/// The service calls remain authorizing calls: `LaunchServiceCalls` itself
/// proves the caller's registered Launch resource on every invocation. This
/// wrapper owns no authority and no queue state; it proves the canonical
/// scalar input shape of the service calls before provider authority, proves
/// that every call number it routes has exactly one provider, and hands the
/// dispatcher's checked words to that provider unchanged.
/// `Object.info` is part of the wrapped lifecycle surface: its process,
/// thread and job topics are lifecycle-owned state, so the same composition
/// constraint carries the object-information provider beside the launch half.
public struct LifecycleLaunchCalls<
  TaskContext: CurrentProcessContext & ExitingProcessContext & ProcessControlContext
    & ProcessCreationContext & JobControlContext & CurrentThreadContext
    & ThreadExitContext & CrashReporterContext & ThreadCreationContext & ThreadManagementContext
    & ThreadControlContext & ThreadSpawnContext & DebugCallContext & ExceptionControlContext
    & LifecycleObjectInformationContext,
  ObjectContext: ThreadObjectContext,
  M: LaunchCallMachine
>: CallProvider {
  private var lifecycle: LifecycleCalls<TaskContext, ObjectContext, KernelLaunchContext<M>>
  private var launchService: LaunchServiceCalls<M>

  // Invariant: `launch` is the per-thread kernel launch context whose task
  // space and launch space are pinned by the kernel composition.
  @_semantics("tarwin.context.any")
  public init(
    task: TaskContext,
    object: ObjectContext,
    launch: KernelLaunchContext<M>,
    processDefaultStackSize: UInt64 = 0,
    threadSpawnISA: TaskISA
  ) {
    lifecycle = LifecycleCalls(
      task: task,
      object: object,
      launch: launch,
      processDefaultStackSize: processDefaultStackSize,
      threadSpawnISA: threadSpawnISA)
    launchService = LaunchServiceCalls(context: launch)
  }

  private func owner(of number: UInt64) -> UInt8 {
    let inLifecycle = lifecycle.argumentCount(for: number) != nil
    let inService = launchService.argumentCount(for: number) != nil
    if inLifecycle, !inService { return 1 }
    if inService, !inLifecycle { return 2 }
    return 0
  }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch owner(of: number) {
    case 1: return lifecycle.argumentCount(for: number)
    case 2: return launchService.argumentCount(for: number)
    default: return nil
    }
  }

  /// Both halves validate and copy their own user tails after authority
  /// checks. The legacy numberless hook fails closed; dispatch uses the
  /// number-aware form below.
  // Invariant: The caller's buffer is never touched here.
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  // Invariant: The dispatcher's kernel buffer is handed unchanged only to
  // the provider that owns this exact call number.
  public mutating func copyUserWords(
    number: UInt64, from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    switch owner(of: number) {
    case 1:
      return unsafe lifecycle.copyUserWords(number: number, from: address, into: destination)
    case 2:
      return unsafe launchService.copyUserWords(number: number, from: address, into: destination)
    default:
      return false
    }
  }

  // Invariant: `words` is the dispatcher's checked argument buffer, handed
  // unchanged only to the owner of `number`.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    if number == TarwinCall.launchNext {
      // Output capacity and range geometry are copied scalar input, not
      // launch-queue or table state. Prove them before resource authority is
      // consulted; the handle word itself remains opaque object-owner
      // evidence inside the valid shape.
      guard case .valid = unsafe LaunchNextScalarContract.assess(
        words: words, userRange: launchService.context.userRange)
      else {
        return CallResult(status: syscallStatus(1, 1))
      }
    }
    if number == TarwinCall.launchComplete {
      // The scalar completion shape is copied input, not table state. Prove
      // it at the composition edge before the service provider can interpret
      // any handle or claim any request. Type, rights, request existence and
      // handle movement remain the provider's object-owner work.
      switch unsafe LaunchCompletionContract.assess(words: words) {
      case .valid: break
      case .refused: return CallResult(status: syscallStatus(1, 1))
      }
    }
    switch owner(of: number) {
    case 1: return unsafe lifecycle.invoke(number: number, words: words)
    case 2: return unsafe launchService.invoke(number: number, words: words)
    default: return CallResult(status: syscallStatus(10, 1))
    }
  }
}
