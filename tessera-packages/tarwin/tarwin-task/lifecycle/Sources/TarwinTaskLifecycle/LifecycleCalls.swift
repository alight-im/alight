import TarwinABI
import TarwinKernelCalls
import TarwinObjectCalls
import TarwinSyscall
import TarwinTaskCore

/// The process, job, thread, crash-reporter and exception-control syscall
/// surface of Tarwin §11 as one allocation-free provider. Lifecycle providers
/// first consume the task package's canonical scalar and wire contracts, while
/// authority checks and object/machine semantics remain with their contexts;
/// this composition owns exact ownership of every §11 call number. Keeping
/// the whole surface in one type prevents a kernel
/// composition from accidentally routing half of creation, control or
/// teardown to a stale provider while the other half uses the task context.
///
/// Native composition has three context shapes: `KernelTaskContext` carries
/// the calling process and task-space edges, the object context carries the
/// caller's handle-table lookup used by `Thread.id`, and the launch context
/// carries the kernel-owned asynchronous launch space of `Process.launch`.
/// Crash-reporter registration and the Debug exception-lane controls are
/// routed beside them because both are process-lifecycle diagnostic state;
/// neither is itself one of the exception-decision lanes owned by execution
/// routing. `Object.info` is routed beside them because its process, thread
/// and job topics are lifecycle-owned state: the provider canonicalizes the
/// scalar wire shape before object authority, sends task-owned version-one
/// evidence through the task context's object-information refinement, and
/// leaves handle lookup, Inspect rights, object lifetime, production and
/// foreign topics with object/machine ownership. Thread.id still uses the
/// separate object context, while Process.launch uses the separate launch
/// context; keeping those inputs distinct preserves their boundaries. No
/// context shares mutable wire state through this wrapper.
public struct LifecycleCalls<
  TaskContext: CurrentProcessContext & ExitingProcessContext & ProcessControlContext
    & ProcessCreationContext & JobControlContext & CurrentThreadContext
    & ThreadExitContext & CrashReporterContext & ThreadCreationContext & ThreadManagementContext
    & ThreadControlContext & ThreadSpawnContext & DebugCallContext & ExceptionControlContext
    & LifecycleObjectInformationContext,
  ObjectContext: ThreadObjectContext,
  LaunchContext: ProcessLaunchContext
>: CallProvider {
  private var processCurrent: LifecycleProcessCurrentCalls<TaskContext>
  private var processExit: LifecycleProcessExitCalls<TaskContext>
  private var processControl: LifecycleProcessControlCalls<TaskContext>
  private var processCreation: LifecycleProcessCreationCalls<TaskContext>
  private var processLaunch: LifecycleProcessLaunchCalls<LaunchContext>
  private var jobControl: LifecycleJobControlCalls<TaskContext>
  private var threadCurrent: LifecycleThreadCurrentCalls<TaskContext>
  private var threadObject: LifecycleThreadObjectCalls<ObjectContext>
  private var threadExit: LifecycleThreadExitCalls<TaskContext>
  private var crashReporter: LifecycleCrashReporterCalls<TaskContext>
  private var threadCreation: LifecycleThreadCreationCalls<TaskContext>
  private var threadManagement: LifecycleThreadManagementCalls<TaskContext>
  private var threadControl: LifecycleThreadControlCalls<TaskContext>
  private var threadSpawn: LifecycleThreadSpawnCalls<TaskContext>
  private var debug: LifecycleDebugCalls<TaskContext>
  private var exceptionControl: LifecycleExceptionControlCalls<TaskContext>
  private var objectInformation: LifecycleObjectInformationCalls<TaskContext>

  /// Compose the lifecycle surface. `processDefaultStackSize` is the
  /// system-information owner's nonzero default thread-stack size; zero means
  /// this composition has no default evidence, so wire input that uses the
  /// zero-selects-default form fails closed rather than manufacturing a
  /// geometry the machine cannot prove. `threadSpawnISA` is the exact
  /// userspace ISA evidence used to resolve Thread.spawn's default guard
  /// page; it is fixed by the kernel machine composition. Thread.create's
  /// scalar geometry is architecture-independent because it names an existing
  /// user mapping; page and machine-frame facts remain memory/machine proofs.
  @_semantics("tarwin.context.any")
  public init(
    task: TaskContext,
    object: ObjectContext,
    launch: LaunchContext,
    processDefaultStackSize: UInt64 = 0,
    threadSpawnISA: TaskISA
  ) {
    processCurrent = LifecycleProcessCurrentCalls(context: task)
    processExit = LifecycleProcessExitCalls(context: task)
    processControl = LifecycleProcessControlCalls(context: task)
    processCreation = LifecycleProcessCreationCalls(
      context: task, defaultStackSize: processDefaultStackSize)
    processLaunch = LifecycleProcessLaunchCalls(
      context: launch, defaultStackSize: processDefaultStackSize)
    jobControl = LifecycleJobControlCalls(context: task)
    threadCurrent = LifecycleThreadCurrentCalls(context: task)
    threadObject = LifecycleThreadObjectCalls(context: object)
    threadExit = LifecycleThreadExitCalls(context: task)
    crashReporter = LifecycleCrashReporterCalls(context: task)
    threadCreation = LifecycleThreadCreationCalls(context: task)
    threadManagement = LifecycleThreadManagementCalls(context: task)
    threadControl = LifecycleThreadControlCalls(context: task)
    threadSpawn = LifecycleThreadSpawnCalls(
      context: task, isa: threadSpawnISA, defaultStackSize: processDefaultStackSize)
    debug = LifecycleDebugCalls(context: task)
    exceptionControl = LifecycleExceptionControlCalls(context: task)
    objectInformation = LifecycleObjectInformationCalls(context: task)
  }

  private func owner(of number: UInt64) -> UInt8 {
    var found: UInt8 = 0
    var count = 0
    if processCurrent.argumentCount(for: number) != nil { found = 1; count += 1 }
    if processExit.argumentCount(for: number) != nil { found = 2; count += 1 }
    if processControl.argumentCount(for: number) != nil { found = 3; count += 1 }
    if processCreation.argumentCount(for: number) != nil { found = 4; count += 1 }
    if processLaunch.argumentCount(for: number) != nil { found = 5; count += 1 }
    if jobControl.argumentCount(for: number) != nil { found = 6; count += 1 }
    if threadCurrent.argumentCount(for: number) != nil { found = 7; count += 1 }
    if threadObject.argumentCount(for: number) != nil { found = 8; count += 1 }
    if threadExit.argumentCount(for: number) != nil { found = 9; count += 1 }
    if threadCreation.argumentCount(for: number) != nil { found = 10; count += 1 }
    if threadManagement.argumentCount(for: number) != nil { found = 11; count += 1 }
    if threadControl.argumentCount(for: number) != nil { found = 12; count += 1 }
    if threadSpawn.argumentCount(for: number) != nil { found = 13; count += 1 }
    if crashReporter.argumentCount(for: number) != nil { found = 14; count += 1 }
    if debug.argumentCount(for: number) != nil { found = 15; count += 1 }
    if exceptionControl.argumentCount(for: number) != nil { found = 16; count += 1 }
    if objectInformation.argumentCount(for: number) != nil { found = 17; count += 1 }
    return count == 1 ? found : 0
  }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch owner(of: number) {
    case 1: return processCurrent.argumentCount(for: number)
    case 2: return processExit.argumentCount(for: number)
    case 3: return processControl.argumentCount(for: number)
    case 4: return processCreation.argumentCount(for: number)
    case 5: return processLaunch.argumentCount(for: number)
    case 6: return jobControl.argumentCount(for: number)
    case 7: return threadCurrent.argumentCount(for: number)
    case 8: return threadObject.argumentCount(for: number)
    case 9: return threadExit.argumentCount(for: number)
    case 10: return threadCreation.argumentCount(for: number)
    case 11: return threadManagement.argumentCount(for: number)
    case 12: return threadControl.argumentCount(for: number)
    case 13: return threadSpawn.argumentCount(for: number)
    case 14: return crashReporter.argumentCount(for: number)
    case 15: return debug.argumentCount(for: number)
    case 16: return exceptionControl.argumentCount(for: number)
    case 17: return objectInformation.argumentCount(for: number)
    default: return nil
    }
  }

  /// Every lifecycle provider copies any user tail itself, after its
  /// authority checks. This legacy numberless hook therefore fails closed;
  /// dispatch uses the number-aware form below.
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
    case 1: return unsafe processCurrent.copyUserWords(number: number, from: address, into: destination)
    case 2: return unsafe processExit.copyUserWords(number: number, from: address, into: destination)
    case 3: return unsafe processControl.copyUserWords(number: number, from: address, into: destination)
    case 4: return unsafe processCreation.copyUserWords(number: number, from: address, into: destination)
    case 5: return unsafe processLaunch.copyUserWords(number: number, from: address, into: destination)
    case 6: return unsafe jobControl.copyUserWords(number: number, from: address, into: destination)
    case 7: return unsafe threadCurrent.copyUserWords(number: number, from: address, into: destination)
    case 8: return unsafe threadObject.copyUserWords(number: number, from: address, into: destination)
    case 9: return unsafe threadExit.copyUserWords(number: number, from: address, into: destination)
    case 10: return unsafe threadCreation.copyUserWords(number: number, from: address, into: destination)
    case 11: return unsafe threadManagement.copyUserWords(number: number, from: address, into: destination)
    case 12: return unsafe threadControl.copyUserWords(number: number, from: address, into: destination)
    case 13: return unsafe threadSpawn.copyUserWords(number: number, from: address, into: destination)
    case 14: return unsafe crashReporter.copyUserWords(number: number, from: address, into: destination)
    case 15: return unsafe debug.copyUserWords(number: number, from: address, into: destination)
    case 16: return unsafe exceptionControl.copyUserWords(number: number, from: address, into: destination)
    case 17: return unsafe objectInformation.copyUserWords(number: number, from: address, into: destination)
    default: return false
    }
  }

  // Invariant: `words` is the dispatcher's checked argument buffer, handed
  // unchanged only to the owner of `number`.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    switch owner(of: number) {
    case 1: return unsafe processCurrent.invoke(number: number, words: words)
    case 2: return unsafe processExit.invoke(number: number, words: words)
    case 3: return unsafe processControl.invoke(number: number, words: words)
    case 4: return unsafe processCreation.invoke(number: number, words: words)
    case 5: return unsafe processLaunch.invoke(number: number, words: words)
    case 6: return unsafe jobControl.invoke(number: number, words: words)
    case 7: return unsafe threadCurrent.invoke(number: number, words: words)
    case 8: return unsafe threadObject.invoke(number: number, words: words)
    case 9: return unsafe threadExit.invoke(number: number, words: words)
    case 10: return unsafe threadCreation.invoke(number: number, words: words)
    case 11: return unsafe threadManagement.invoke(number: number, words: words)
    case 12: return unsafe threadControl.invoke(number: number, words: words)
    case 13: return unsafe threadSpawn.invoke(number: number, words: words)
    case 14: return unsafe crashReporter.invoke(number: number, words: words)
    case 15: return unsafe debug.invoke(number: number, words: words)
    case 16: return unsafe exceptionControl.invoke(number: number, words: words)
    case 17: return unsafe objectInformation.invoke(number: number, words: words)
    default: return CallResult(status: syscallStatus(10, 1))
    }
  }
}
