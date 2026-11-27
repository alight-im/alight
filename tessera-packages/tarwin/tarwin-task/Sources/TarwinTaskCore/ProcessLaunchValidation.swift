/// Composition of the loader, first-entry and suspended-main-thread rules.
/// Validation happens before the main thread can become runnable. The frame
/// constructors receive only the child-local bootstrap channel as their one
/// architecturally visible argument; startup authority travels in the channel
/// message, never in spare registers or memory of unknown provenance.
public enum ProcessLaunchValidation {
  public static func validateMainThread(
    contract: ProcessLaunchContract,
    executableRX: UnsafeRawBufferPointer,
    entryOffset: Int,
    entryAddress: UInt64,
    mainThread: ThreadCreateContract
  ) -> Bool {
    guard mainThread.phase == .suspended, mainThread.isa == contract.isa,
      mainThread.entry == entryAddress,
      FirstEntryValidation.validate(isa: contract.isa, executableRX: executableRX, entryOffset: entryOffset)
    else { return false }
    return true
  }

  public static func aarch64Frame(
    contract: ProcessLaunchContract,
    executableRX: UnsafeRawBufferPointer,
    entryOffset: Int,
    entryAddress: UInt64,
    mainThread: ThreadCreateContract,
    processKeysInstalled: Bool,
    guardedControlStack: Bool
  ) -> AArch64FirstEntryFrame? {
    guard contract.isa == .aarch64,
      validateMainThread(
        contract: contract, executableRX: executableRX, entryOffset: entryOffset,
        entryAddress: entryAddress, mainThread: mainThread)
    else { return nil }
    return AArch64FirstEntryFrame(
      entry: entryAddress, channel: contract.bootstrapChannel,
      stack: mainThread.stackPointer, tcb: mainThread.tcb,
      processKeysInstalled: processKeysInstalled,
      guardedControlStack: guardedControlStack)
  }

  public static func x64Frame(
    contract: ProcessLaunchContract,
    executableRX: UnsafeRawBufferPointer,
    entryOffset: Int,
    entryAddress: UInt64,
    mainThread: ThreadCreateContract,
    ibtActive: Bool,
    shadowStackActive: Bool
  ) -> X64FirstEntryFrame? {
    guard contract.isa == .x64,
      validateMainThread(
        contract: contract, executableRX: executableRX, entryOffset: entryOffset,
        entryAddress: entryAddress, mainThread: mainThread)
    else { return nil }
    return X64FirstEntryFrame(
      entry: entryAddress, channel: contract.bootstrapChannel,
      stack: mainThread.stackPointer, tcb: mainThread.tcb,
      ibtActive: ibtActive, shadowStackActive: shadowStackActive)
  }

  public static func rv64Frame(
    contract: ProcessLaunchContract,
    executableRX: UnsafeRawBufferPointer,
    entryOffset: Int,
    entryAddress: UInt64,
    mainThread: ThreadCreateContract,
    zicfilpActive: Bool,
    zicfissActive: Bool
  ) -> Rv64FirstEntryFrame? {
    guard contract.isa == .rv64,
      validateMainThread(
        contract: contract, executableRX: executableRX, entryOffset: entryOffset,
        entryAddress: entryAddress, mainThread: mainThread)
    else { return nil }
    return Rv64FirstEntryFrame(
      entry: entryAddress, channel: contract.bootstrapChannel,
      stack: mainThread.stackPointer, tcb: mainThread.tcb,
      zicfilpActive: zicfilpActive, zicfissActive: zicfissActive)
  }
}
