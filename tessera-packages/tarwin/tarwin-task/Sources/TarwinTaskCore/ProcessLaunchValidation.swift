/// Composition of the loader, first-entry and suspended-main-thread rules.
/// Validation happens before the main thread can become runnable. The frame
/// constructors receive only the child-local bootstrap channel as their one
/// architecturally visible argument; startup authority travels in the channel
/// message, never in spare registers or memory of unknown provenance.
public enum ProcessLaunchValidation {
  /// Startup authority is conferred only by the Startup message on the exact
  /// child-local channel named in the first-entry frame. A missing channel is
  /// never valid because that channel is the sole initial handle. When the
  /// message is present, the contract must record exactly the handles it
  /// actually conferred rather than the number the launcher asked for, and
  /// channel messages cannot carry more than 64 handles. When it is absent,
  /// LibTessera defines the process as an early system process: the launch
  /// contract must already carry every entitlement and system memory-tagging
  /// classification, no handles may be claimed from a nonexistent message,
  /// and `startupHandles` must be zero.
  public static func validateStartupAuthority(
    contract: ProcessLaunchContract,
    channelInHandleTable: UInt64,
    startupMessagePresent: Bool,
    handlesInMessage: UInt32
  ) -> Bool {
    guard channelInHandleTable != 0, channelInHandleTable == contract.bootstrapChannel,
      handlesInMessage <= 64
    else { return false }
    if startupMessagePresent {
      return handlesInMessage == contract.startupHandles
    }
    return handlesInMessage == 0 && contract.startupHandles == 0
      && contract.entitlements == UInt64.max
      && contract.memoryTaggingSubject == .system
  }

  /// Validate the main thread and its startup authority as one edge. Present
  /// message evidence is the exact serialized message and handle array the
  /// Launcher will place on the bootstrap channel; it is validated as wire,
  /// identity, job and tag authority rather than merely counted. nil evidence
  /// is valid only for the early-system shape defined by LibTessera. There is
  /// deliberately no boolean/count form of this edge: two independent inputs
  /// could disagree about whether a message existed or how many handles it
  /// carried, and validation that can be bypassed is not launch admission.
  public static func validateMainThread(
    contract: ProcessLaunchContract,
    job: UInt64,
    executableRX: UnsafeRawBufferPointer,
    executableBase: UInt64,
    entryOffset: Int,
    entryAddress: UInt64,
    mainThread: ThreadCreateContract,
    channelInHandleTable: UInt64,
    startupMessage: StartupMessageEvidence?
  ) -> Bool {
    let startupAuthorityValid: Bool
    if let startupMessage {
      guard case .valid = StartupMessageContract.validateForLaunch(
        contract: contract, job: job,
        bytes: startupMessage.bytes, handles: startupMessage.handles,
        channelInHandleTable: channelInHandleTable)
      else { return false }
      startupAuthorityValid = true
    } else {
      startupAuthorityValid = validateStartupAuthority(
        contract: contract, channelInHandleTable: channelInHandleTable,
        startupMessagePresent: false, handlesInMessage: 0)
    }
    guard entryOffset >= 0, UInt64(entryOffset) <= UInt64.max - executableBase,
      executableBase + UInt64(entryOffset) == entryAddress,
      mainThread.phase == .suspended, mainThread.isa == contract.isa,
      mainThread.entry == entryAddress, mainThread.argument == contract.bootstrapChannel,
      FirstEntryValidation.validate(isa: contract.isa, executableRX: executableRX, entryOffset: entryOffset),
      startupAuthorityValid
    else { return false }
    return true
  }

  public static func aarch64Frame(
    contract: ProcessLaunchContract,
    executableRX: UnsafeRawBufferPointer,
    executableBase: UInt64,
    entryOffset: Int,
    entryAddress: UInt64,
    mainThread: ThreadCreateContract,
    channelInHandleTable: UInt64,
    startupMessage: StartupMessageEvidence?,
    job: UInt64,
    processKeysInstalled: Bool,
    guardedControlStack: Bool
  ) -> AArch64FirstEntryFrame? {
    guard contract.isa == .aarch64,
      guardedControlStack == contract.shadowStackConfiguration.userShadowStackActive,
      validateMainThread(
        contract: contract, job: job, executableRX: executableRX, executableBase: executableBase,
        entryOffset: entryOffset, entryAddress: entryAddress, mainThread: mainThread,
        channelInHandleTable: channelInHandleTable,
        startupMessage: startupMessage)
    else { return nil }
    return AArch64FirstEntryFrame(
      entry: entryAddress, channel: contract.bootstrapChannel,
      stack: mainThread.stackPointer, tcb: mainThread.tcb,
      processKeysInstalled: processKeysInstalled,
      guardedControlStack: guardedControlStack,
      userShadowStack: mainThread.userShadowStack)
  }

  public static func x64Frame(
    contract: ProcessLaunchContract,
    executableRX: UnsafeRawBufferPointer,
    executableBase: UInt64,
    entryOffset: Int,
    entryAddress: UInt64,
    mainThread: ThreadCreateContract,
    channelInHandleTable: UInt64,
    startupMessage: StartupMessageEvidence?,
    job: UInt64,
    ibtActive: Bool,
    shadowStackActive: Bool
  ) -> X64FirstEntryFrame? {
    guard contract.isa == .x64,
      shadowStackActive == contract.shadowStackConfiguration.userShadowStackActive,
      validateMainThread(
        contract: contract, job: job, executableRX: executableRX, executableBase: executableBase,
        entryOffset: entryOffset, entryAddress: entryAddress, mainThread: mainThread,
        channelInHandleTable: channelInHandleTable,
        startupMessage: startupMessage)
    else { return nil }
    return X64FirstEntryFrame(
      entry: entryAddress, channel: contract.bootstrapChannel,
      stack: mainThread.stackPointer, tcb: mainThread.tcb,
      ibtActive: ibtActive, shadowStackActive: shadowStackActive,
      userShadowStack: mainThread.userShadowStack)
  }

  public static func rv64Frame(
    contract: ProcessLaunchContract,
    executableRX: UnsafeRawBufferPointer,
    executableBase: UInt64,
    entryOffset: Int,
    entryAddress: UInt64,
    mainThread: ThreadCreateContract,
    channelInHandleTable: UInt64,
    startupMessage: StartupMessageEvidence?,
    job: UInt64,
    zicfilpActive: Bool,
    zicfissActive: Bool
  ) -> Rv64FirstEntryFrame? {
    guard contract.isa == .rv64,
      zicfissActive == contract.shadowStackConfiguration.userShadowStackActive,
      validateMainThread(
        contract: contract, job: job, executableRX: executableRX, executableBase: executableBase,
        entryOffset: entryOffset, entryAddress: entryAddress, mainThread: mainThread,
        channelInHandleTable: channelInHandleTable,
        startupMessage: startupMessage)
    else { return nil }
    return Rv64FirstEntryFrame(
      entry: entryAddress, channel: contract.bootstrapChannel,
      stack: mainThread.stackPointer, tcb: mainThread.tcb,
      zicfilpActive: zicfilpActive, zicfissActive: zicfissActive,
      userShadowStack: mainThread.userShadowStack)
  }
}
