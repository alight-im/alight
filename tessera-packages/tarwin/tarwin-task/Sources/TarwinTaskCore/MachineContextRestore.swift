public enum ProcessAccessControlInstall: Equatable, Sendable {
  case installProcessState
  case retainProcessState
}

/// Process-owned access-control state visible to a machine-context restore.
/// The launch contract is immutable after validation, so a process identity
/// must never be paired with a different copy of these values. Architectures
/// use only the fields their ISA implements, but the task owner carries one
/// exact cross-architecture representation.
public struct ProcessAccessControlState: Equatable, Sendable {
  public let process: UInt64
  public let isa: TaskISA
  public let keys: ProcessKeySet
  public let memoryTagging: MemoryTaggingMode
  public let vscale: UInt16
  public let shadowStackConfiguration: ProcessShadowStackConfiguration
  public let syscallRange: SyscallRange

  public init(contract: ProcessLaunchContract) {
    process = contract.identity.process
    isa = contract.isa
    keys = contract.keys
    memoryTagging = contract.memoryTagging
    vscale = contract.vscale
    shadowStackConfiguration = contract.shadowStackConfiguration
    syscallRange = contract.syscallRange
  }

  fileprivate func isSameProcessState(as other: Self) -> Bool {
    process == other.process && isa == other.isa && keys == other.keys
      && memoryTagging == other.memoryTagging && vscale == other.vscale
      && shadowStackConfiguration == other.shadowStackConfiguration
      && syscallRange == other.syscallRange
  }
}

/// The task-owned part of one user machine-context restore. This is not the
/// architecture's frame layout: the architecture still owns registers, exact
/// shadow-stack pointers and privilege controls. This value proves which
/// process state must be installed before user execution and which thread
/// state the restore must carry independently of that process state.
public struct MachineContextRestoreContract: Equatable, Sendable {
  public let accessControl: ProcessAccessControlState
  public let userShadowStack: UserShadowStackProof
  public var userShadowStackBytes: UInt64 { userShadowStack.bytes }
  public let kernelShadowStackBytes: UInt64
  public let threadPointer: UInt64
  public let saveMask: ThreadStateSaveMask

  /// Compose dispatch evidence for one target CPU. `cpuIsaFeatures` is machine
  /// evidence of the target CPU's user-ISA feature set, not a scheduler hint:
  /// every bit required by the process's images must be present. The zero
  /// default is correct for a featureless process and fails closed for one
  /// whose launch contract carries required features. Initial runtime state
  /// must still agree with the creation contract; once the runtime owner has
  /// replaced the thread pointer through the validated TLS edge, the current
  /// runtime value is authoritative and need not equal immutable creation
  /// geometry.
  public init?(
    process: ProcessLaunchContract,
    thread: ThreadCreateContract,
    runtime: ThreadRuntimeState,
    cpuIsaFeatures: UInt64 = 0
  ) {
    guard process.isa == thread.isa, runtime.isa == thread.isa,
      process.requiredIsaFeatures & ~cpuIsaFeatures == 0,
      runtime.threadPointerWasReplaced || runtime.threadPointerValue() == thread.tcb
    else { return nil }
    accessControl = ProcessAccessControlState(contract: process)
    userShadowStack = thread.userShadowStack
    kernelShadowStackBytes = thread.kernelShadowStackBytes
    threadPointer = runtime.threadPointerValue()
    saveMask = runtime.saveMaskForSwitch()
  }

  /// Decide whether restoring this thread must reinstall process state.
  /// `installed` is the architecture's currently installed user process
  /// state, or nil after a CPU context that cannot prove one is installed.
  /// A different process always requires installation; a thread switch inside
  /// one process may retain it. The same process identity with inconsistent
  /// process-owned values is corrupt and fails closed, as does an ISA change.
  public func processInstall(
    after installed: ProcessAccessControlState?
  ) -> ProcessAccessControlInstall? {
    guard let installed else { return .installProcessState }
    guard installed.isa == accessControl.isa else { return nil }
    if installed.process == accessControl.process {
      guard installed.isSameProcessState(as: accessControl) else { return nil }
      return .retainProcessState
    }
    return .installProcessState
  }
}
