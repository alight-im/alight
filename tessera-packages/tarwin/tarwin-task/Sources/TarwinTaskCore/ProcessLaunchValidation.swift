/// Composition of the loader, first-entry and suspended-main-thread rules.
/// Validation happens before the main thread can become runnable. The frame
/// constructors receive only the child-local bootstrap channel as their one
/// architecturally visible argument; startup authority travels in the channel
/// message, never in spare registers or memory of unknown provenance.
public enum ProcessLaunchValidation {
  /// Startup authority is conferred only by the Startup message on the exact
  /// child-local channel named in the first-entry frame. A missing channel is
  /// never valid because that channel is the sole initial handle. A missing
  /// message confers zero other handles; the contract must record the number
  /// actually conferred, not the number the launcher asked for. Channel
  /// messages cannot carry more than 64 handles.
  public static func validateStartupAuthority(
    contract: ProcessLaunchContract,
    channelInHandleTable: UInt64,
    startupMessagePresent: Bool,
    handlesInMessage: UInt32
  ) -> Bool {
    guard channelInHandleTable != 0, channelInHandleTable == contract.bootstrapChannel,
      handlesInMessage <= 64
    else { return false }
    return (startupMessagePresent ? handlesInMessage : 0) == contract.startupHandles
  }

  public static func validateMainThread(
    contract: ProcessLaunchContract,
    executableRX: UnsafeRawBufferPointer,
    executableBase: UInt64,
    entryOffset: Int,
    entryAddress: UInt64,
    mainThread: ThreadCreateContract,
    channelInHandleTable: UInt64,
    startupMessagePresent: Bool,
    handlesInMessage: UInt32
  ) -> Bool {
    guard entryOffset >= 0, UInt64(entryOffset) <= UInt64.max - executableBase,
      executableBase + UInt64(entryOffset) == entryAddress,
      mainThread.phase == .suspended, mainThread.isa == contract.isa,
      mainThread.entry == entryAddress, mainThread.argument == contract.bootstrapChannel,
      FirstEntryValidation.validate(isa: contract.isa, executableRX: executableRX, entryOffset: entryOffset),
      validateStartupAuthority(
        contract: contract, channelInHandleTable: channelInHandleTable,
        startupMessagePresent: startupMessagePresent, handlesInMessage: handlesInMessage)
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
    startupMessagePresent: Bool,
    handlesInMessage: UInt32,
    processKeysInstalled: Bool,
    guardedControlStack: Bool
  ) -> AArch64FirstEntryFrame? {
    guard contract.isa == .aarch64,
      guardedControlStack == contract.shadowStackConfiguration.userShadowStackActive,
      validateMainThread(
        contract: contract, executableRX: executableRX, executableBase: executableBase,
        entryOffset: entryOffset, entryAddress: entryAddress, mainThread: mainThread,
        channelInHandleTable: channelInHandleTable,
        startupMessagePresent: startupMessagePresent, handlesInMessage: handlesInMessage)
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
    startupMessagePresent: Bool,
    handlesInMessage: UInt32,
    ibtActive: Bool,
    shadowStackActive: Bool
  ) -> X64FirstEntryFrame? {
    guard contract.isa == .x64,
      shadowStackActive == contract.shadowStackConfiguration.userShadowStackActive,
      validateMainThread(
        contract: contract, executableRX: executableRX, executableBase: executableBase,
        entryOffset: entryOffset, entryAddress: entryAddress, mainThread: mainThread,
        channelInHandleTable: channelInHandleTable,
        startupMessagePresent: startupMessagePresent, handlesInMessage: handlesInMessage)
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
    startupMessagePresent: Bool,
    handlesInMessage: UInt32,
    zicfilpActive: Bool,
    zicfissActive: Bool
  ) -> Rv64FirstEntryFrame? {
    guard contract.isa == .rv64,
      zicfissActive == contract.shadowStackConfiguration.userShadowStackActive,
      validateMainThread(
        contract: contract, executableRX: executableRX, executableBase: executableBase,
        entryOffset: entryOffset, entryAddress: entryAddress, mainThread: mainThread,
        channelInHandleTable: channelInHandleTable,
        startupMessagePresent: startupMessagePresent, handlesInMessage: handlesInMessage)
    else { return nil }
    return Rv64FirstEntryFrame(
      entry: entryAddress, channel: contract.bootstrapChannel,
      stack: mainThread.stackPointer, tcb: mainThread.tcb,
      zicfilpActive: zicfilpActive, zicfissActive: zicfissActive,
      userShadowStack: mainThread.userShadowStack)
  }
}
