/// The machine-check architecture of one x64 CPU (Tarwin section 18.5):
/// turning reporting on, reading and acknowledging error-reporting banks,
/// and deciding what a #MC or a poll of the banks requires. The decision
/// about one memory page (count, retire, terminate, panic) is
/// `X64MemoryErrorAction`; ownership lookup, termination, retirement and
/// the panic itself are composition operations.

/// The registers this file reads and writes. The live conformance is
/// `X64LocalMachineCheckRegisters`; never expose it to a process.
public protocol X64MachineCheckRegisters {
  @_semantics("tarwin.context.any")
  mutating func readMSR(_ number: UInt32) -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeMSR(_ number: UInt32, _ value: UInt64)
  @_semantics("tarwin.context.any")
  mutating func readControl4() -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeControl4(_ value: UInt64)
}

public enum X64MachineCheckMSR {
  public static let featureControl: UInt32 = 0x3a
  public static let capabilities: UInt32 = 0x179
  public static let globalStatus: UInt32 = 0x17a
  public static let globalControl: UInt32 = 0x17b
  public static let extendedControl: UInt32 = 0x4d0
  /// The x2APIC LVT entry of the corrected machine-check interrupt.
  public static let correctedInterruptLVT: UInt32 = 0x82f

  /// IA32_MCi_CTL2 are MSRs 0x280 to 0x29f and the next block after the
  /// banks' own registers begins at 0x480, so the legacy register layout
  /// names at most this many banks.
  public static let maximumBanks: UInt8 = 32

  @_semantics("tarwin.context.any")
  public static func control(bank: UInt8) -> UInt32 { 0x400 + 4 * UInt32(bank) }
  @_semantics("tarwin.context.any")
  public static func status(bank: UInt8) -> UInt32 { 0x401 + 4 * UInt32(bank) }
  @_semantics("tarwin.context.any")
  public static func address(bank: UInt8) -> UInt32 { 0x402 + 4 * UInt32(bank) }
  @_semantics("tarwin.context.any")
  public static func miscellaneous(bank: UInt8) -> UInt32 { 0x403 + 4 * UInt32(bank) }
  @_semantics("tarwin.context.any")
  public static func control2(bank: UInt8) -> UInt32 { 0x280 + UInt32(bank) }
}

/// IA32_MCG_CAP.
public struct X64MachineCheckCapabilities: Equatable, Sendable {
  public let rawValue: UInt64
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  @_semantics("tarwin.context.any")
  public var bankCount: UInt8 { UInt8(rawValue & 0xff) }
  /// IA32_MCG_CTL exists.
  @_semantics("tarwin.context.any")
  public var hasGlobalControl: Bool { rawValue & (1 << 8) != 0 }
  /// Banks may signal corrected errors by interrupt (IA32_MCi_CTL2).
  @_semantics("tarwin.context.any")
  public var hasCorrectedInterrupt: Bool { rawValue & (1 << 10) != 0 }
  /// Software error recovery: the S and AR bits of a status are defined.
  @_semantics("tarwin.context.any")
  public var hasSoftwareRecovery: Bool { rawValue & (1 << 24) != 0 }
  /// A recoverable error may be delivered to the affected CPU alone.
  @_semantics("tarwin.context.any")
  public var hasLocalMachineCheck: Bool { rawValue & (1 << 27) != 0 }
}

/// Whose definition of the implementation-specific status bits applies.
public enum X64MachineCheckVendor: UInt8, Equatable, Sendable {
  case intel = 0
  case amd = 1
}

/// One CPU's machine-check evidence. The initializer refuses a CPU that
/// has no machine-check architecture or whose banks this register layout
/// cannot name; nothing may be read or written for such a CPU.
public struct X64MachineCheckConfiguration: Equatable, Sendable {
  public let capabilities: X64MachineCheckCapabilities
  public let vendor: X64MachineCheckVendor
  public let physicalBits: UInt8
  /// Banks that trusted platform discovery proved belong to an AMD unified
  /// memory controller (bit i is bank i). Always zero on Intel, where the
  /// status says so itself.
  public let amdMemoryBanks: UInt32

  /// `cpuid1EDX` is CPUID.1:EDX of this CPU (bit 7 MCE, bit 14 MCA) and
  /// `capabilities` its IA32_MCG_CAP, read only after those bits were seen.
  @_semantics("tarwin.context.any")
  public init?(
    cpuid1EDX: UInt32, capabilities raw: UInt64, vendor: X64MachineCheckVendor,
    physicalBits: UInt8, amdMemoryBanks: UInt32 = 0
  ) {
    let capabilities = X64MachineCheckCapabilities(rawValue: raw)
    let count = capabilities.bankCount
    guard cpuid1EDX & (1 << 7) != 0, cpuid1EDX & (1 << 14) != 0,
      count >= 1, count <= X64MachineCheckMSR.maximumBanks,
      (12...52).contains(physicalBits)
    else { return nil }
    let named: UInt32 = count == 32 ? .max : (UInt32(1) << UInt32(count)) - 1
    guard amdMemoryBanks & ~named == 0, vendor == .amd || amdMemoryBanks == 0
    else { return nil }
    self.capabilities = capabilities
    self.vendor = vendor
    self.physicalBits = physicalBits
    self.amdMemoryBanks = amdMemoryBanks
  }

  @_semantics("tarwin.context.any")
  public var bankCount: UInt8 { capabilities.bankCount }
}

/// What `x64EnableMachineChecks` turned on.
public struct X64MachineCheckEnablement: Equatable, Sendable {
  /// Banks whose corrected errors interrupt this CPU (bit i is bank i). A
  /// bank shared with a CPU that claimed it first is not here: that CPU
  /// reads it. The banks not here are read by the periodic poll.
  public let correctedInterruptBanks: UInt32
  public let localMachineChecks: Bool
}

/// Turn machine-check reporting on for the running CPU: every error source
/// of every bank, the corrected-error interrupt where the CPU has one, a
/// machine check local to the affected CPU where firmware allowed it, and
/// last CR4.MCE, without which a machine check shuts the processor down.
///
/// The caller runs this on the CPU itself, with interrupts masked, after
/// the #MC gate is installed on its own stack and after the records left
/// from before the last reset were read (`x64ReadMachineCheckBank`) and
/// acknowledged: a status is not cleared here. `correctedInterruptVector`
/// is the installed vector of the corrected-error interrupt, or nil to
/// leave every bank to the poll; the local APIC is in x2APIC mode when it
/// is given. `reclaimedBanks` are the banks this CPU owned before a
/// suspend, which it claims again though their enable bit is still set.
/// Nil: the vector is not a usable one (nothing was written), or CR4.MCE
/// did not hold.
@_semantics("tarwin.context.any")
public func x64EnableMachineChecks<R: X64MachineCheckRegisters>(
  _ configuration: X64MachineCheckConfiguration, correctedInterruptVector: UInt8?,
  reclaimedBanks: UInt32 = 0, registers: inout R
) -> X64MachineCheckEnablement? {
  if let vector = correctedInterruptVector, vector < 32 || vector == 255 { return nil }
  let capabilities = configuration.capabilities
  if capabilities.hasGlobalControl {
    registers.writeMSR(X64MachineCheckMSR.globalControl, .max)
  }
  var bank: UInt8 = 0
  while bank < configuration.bankCount {
    registers.writeMSR(X64MachineCheckMSR.control(bank: bank), .max)
    bank += 1
  }

  var owned: UInt32 = 0
  if let vector = correctedInterruptVector, capabilities.hasCorrectedInterrupt {
    let enable: UInt64 = 1 << 30
    bank = 0
    while bank < configuration.bankCount {
      let register = X64MachineCheckMSR.control2(bank: bank)
      let bit = UInt32(1) << UInt32(bank)
      let current = registers.readMSR(register)
      if current & enable != 0 && reclaimedBanks & bit == 0 {
        // A CPU sharing the bank enabled it first and reads it.
        bank += 1
        continue
      }
      // Interrupt at the first corrected error: a threshold firmware left
      // is kept, and none becomes one.
      let threshold = current & 0x7fff == 0 ? 1 : current & 0x7fff
      registers.writeMSR(register, (current & ~0x7fff) | threshold | enable)
      // The bit holds only in a bank that has the interrupt.
      if registers.readMSR(register) & enable != 0 { owned |= bit }
      bank += 1
    }
    // Fixed delivery, not masked.
    registers.writeMSR(X64MachineCheckMSR.correctedInterruptLVT, UInt64(vector))
  }

  var local = false
  if configuration.vendor == .intel, capabilities.hasLocalMachineCheck {
    // IA32_FEATURE_CONTROL: locked (bit 0) with LMCE allowed (bit 20).
    let allowed: UInt64 = 1 | 1 << 20
    if registers.readMSR(X64MachineCheckMSR.featureControl) & allowed == allowed {
      let control = registers.readMSR(X64MachineCheckMSR.extendedControl)
      registers.writeMSR(X64MachineCheckMSR.extendedControl, control | 1)
      local = registers.readMSR(X64MachineCheckMSR.extendedControl) & 1 != 0
    }
  }

  let machineCheckEnable: UInt64 = 1 << 6
  registers.writeControl4(registers.readControl4() | machineCheckEnable)
  guard registers.readControl4() & machineCheckEnable != 0 else { return nil }
  return X64MachineCheckEnablement(correctedInterruptBanks: owned, localMachineChecks: local)
}

/// One valid record of one bank.
public struct X64MachineCheckRecord: Equatable, Sendable {
  public let bank: UInt8
  public let status: X64MCAStatus
  /// IA32_MCi_ADDR when the status says it is valid, else zero.
  public let address: UInt64
  /// IA32_MCi_MISC when the status says it is valid, else zero.
  public let misc: UInt64

  @_semantics("tarwin.context.any")
  public init(bank: UInt8, status: X64MCAStatus, address: UInt64, misc: UInt64) {
    self.bank = bank
    self.status = status
    self.address = address
    self.misc = misc
  }

  /// The 4 KiB page the record names, when it names one by physical
  /// address no coarser than a page. Composition looks its ownership up
  /// before asking for the record's disposition.
  @_semantics("tarwin.context.any")
  public func physicalPage(_ configuration: X64MachineCheckConfiguration) -> UInt64? {
    x64MCAPhysicalPage(
      status: status, address: address, misc: misc, physicalBits: configuration.physicalBits)
  }
}

/// Read one bank. Nil: the bank is not one of this CPU's, or holds no
/// valid record. The address and miscellaneous registers are read only
/// when the status says they hold something, and the status is read again
/// after them, so the three belong to one error: a record that changed
/// underneath is read once more, and one that keeps changing is returned
/// with neither.
@_semantics("tarwin.context.any")
public func x64ReadMachineCheckBank<R: X64MachineCheckRegisters>(
  _ bank: UInt8, _ configuration: X64MachineCheckConfiguration, registers: inout R
) -> X64MachineCheckRecord? {
  guard bank < configuration.bankCount else { return nil }
  let register = X64MachineCheckMSR.status(bank: bank)
  var status = X64MCAStatus(rawValue: registers.readMSR(register))
  var attempt = 0
  while attempt < 2 {
    guard status.valid else { return nil }
    let address = status.addressValid
      ? registers.readMSR(X64MachineCheckMSR.address(bank: bank)) : 0
    let misc = status.miscellaneousValid
      ? registers.readMSR(X64MachineCheckMSR.miscellaneous(bank: bank)) : 0
    let after = X64MCAStatus(rawValue: registers.readMSR(register))
    if after == status {
      return X64MachineCheckRecord(bank: bank, status: status, address: address, misc: misc)
    }
    status = after
    attempt += 1
  }
  guard status.valid else { return nil }
  // Still changing: the status alone, with no address claimed for it.
  let unlocated = status.rawValue & ~(UInt64(1) << 58 | UInt64(1) << 59)
  return X64MachineCheckRecord(
    bank: bank, status: X64MCAStatus(rawValue: unlocated), address: 0, misc: 0)
}

/// Clear the bank a record was read from, so that it can hold the next
/// error. False, with nothing written: the bank no longer holds this
/// record (a later error replaced it or set its overflow bit), and the
/// caller reads the bank again. A record `x64ReadMachineCheckBank` returned
/// without its location is never acknowledged, for the same reason.
@_semantics("tarwin.context.any")
public func x64AcknowledgeMachineCheck<R: X64MachineCheckRegisters>(
  _ record: X64MachineCheckRecord, _ configuration: X64MachineCheckConfiguration,
  registers: inout R
) -> Bool {
  guard record.bank < configuration.bankCount else { return false }
  let register = X64MachineCheckMSR.status(bank: record.bank)
  guard registers.readMSR(register) == record.status.rawValue else { return false }
  // Only zero may be written to a status register.
  registers.writeMSR(register, 0)
  return true
}

/// IA32_MCG_STATUS as a #MC handler finds it.
public struct X64MachineCheckGlobalStatus: Equatable, Sendable {
  public let rawValue: UInt64
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  /// RIPV: the interrupted program can be resumed at the saved pointer.
  @_semantics("tarwin.context.any")
  public var restartValid: Bool { rawValue & 1 != 0 }
  /// EIPV: the saved pointer is the instruction the error belongs to.
  @_semantics("tarwin.context.any")
  public var errorPointerValid: Bool { rawValue & 2 != 0 }
  /// MCIP: a machine check is being handled; a second one shuts down.
  @_semantics("tarwin.context.any")
  public var inProgress: Bool { rawValue & 4 != 0 }
  /// LMCE_S: this machine check was delivered to this CPU alone.
  @_semantics("tarwin.context.any")
  public var local: Bool { rawValue & 8 != 0 }
}

/// Who is reading the bank.
public enum X64MachineCheckPath: Equatable, Sendable {
  /// The #MC handler, with the global status it found.
  case exception(X64MachineCheckGlobalStatus)
  /// The corrected-error interrupt, the periodic poll, or the read of what
  /// was left from before a reset.
  case poll
}

/// What one record requires of the path that read it.
public enum X64MachineCheckDisposition: Equatable, Sendable {
  /// Not this path's record: the bank is left as found. A #MC leaves
  /// corrected and unsignaled records to the poll; the poll leaves a
  /// signaled record to the #MC that is on its way.
  case leave
  /// Nothing to act on: report the record and acknowledge it.
  case diagnostic
  /// Act on the page, then acknowledge. `consumed`: the interrupted
  /// program used the damaged data and cannot continue past it.
  case memory(X64MemoryErrorAction, consumed: Bool)
  /// Panic. The bank is left for the record of the panic.
  case fatal
}

private enum X64MachineCheckClass {
  case corrected
  /// Uncorrected, not signaled: no action required (UCNA; AMD deferred).
  case unsignaled
  /// Signaled, action optional (SRAO).
  case optional
  /// Signaled, action required (SRAR).
  case required
  case fatal
}

@_semantics("tarwin.context.any")
private func x64MachineCheckClass(
  _ status: X64MCAStatus, _ configuration: X64MachineCheckConfiguration
) -> X64MachineCheckClass {
  if status.processorContextCorrupt { return .fatal }
  if configuration.vendor == .amd {
    // Nothing architectural says what a signaled uncorrected AMD error
    // left intact. Bits 44 and 43 are AMD's: an error deferred until the
    // data is used is uncorrected though UC is clear, and is not signaled.
    if status.uncorrected { return .fatal }
    return status.amdDeferred || status.amdPoison ? .unsignaled : .corrected
  }
  guard status.uncorrected else { return .corrected }
  // Without software error recovery nothing says an uncorrected error left
  // the processor's state intact.
  guard configuration.capabilities.hasSoftwareRecovery else { return .fatal }
  if !status.signaled {
    // AR without S is not a defined combination.
    return status.actionRequired ? .fatal : .unsignaled
  }
  guard status.actionRequired else { return .optional }
  // An action-required error that overwrote another lost the one that had
  // to be acted on.
  return status.overflow ? .fatal : .required
}

/// The uncorrected errors whose address names damaged memory. The filter
/// bit (12) is not part of the code.
@_semantics("tarwin.context.any")
private func x64MachineCheckIsMemory(
  _ record: X64MachineCheckRecord, _ kind: X64MachineCheckClass,
  _ configuration: X64MachineCheckConfiguration
) -> Bool {
  if configuration.vendor == .amd {
    return configuration.amdMemoryBanks & (UInt32(1) << UInt32(record.bank)) != 0
      && record.status.hasZeroAMDExtendedErrorCode
  }
  let code = record.status.mcaErrorCode & 0xefff
  // A chain of comparisons, not a switch: the kernel takes no indirect
  // jump (a jump table) on this path.
  if kind == .required {
    // Data load and instruction fetch from damaged memory.
    return code == 0x134 || code == 0x150
  }
  if kind == .optional {
    // Memory scrubbing, and an explicit write-back from the last cache.
    return code & 0xfff0 == 0xc0 || code == 0x17a
  }
  if kind == .fatal { return false }
  return record.status.isIntelMemoryControllerError
}

/// What one valid record requires (section 18.5). `ownership` is that of
/// `record.physicalPage`, `.unknown` when there is none;
/// `correctedErrorCount` the page's count before this record.
///
/// Corrected errors are counted, and retire their page at the threshold,
/// when a memory controller reports them with the page; other corrected
/// errors are diagnostic. An uncorrected error is survived only when it is
/// a memory error whose page is known and mapped by user memory alone:
/// those processes are terminated and the page retired. In kernel memory,
/// with processor state lost, without a page, or of a kind this file does
/// not know to be contained, it is a panic.
@_semantics("tarwin.context.any")
public func x64MachineCheckDisposition(
  _ record: X64MachineCheckRecord, path: X64MachineCheckPath,
  _ configuration: X64MachineCheckConfiguration, ownership: X64MemoryErrorOwnership,
  correctedErrorCount: UInt64, retirementThreshold: UInt64
) -> X64MachineCheckDisposition {
  guard record.status.valid, retirementThreshold != 0 else { return .leave }
  let kind = x64MachineCheckClass(record.status, configuration)
  let memory = x64MachineCheckIsMemory(record, kind, configuration)
  let page = record.physicalPage(configuration)

  // Comparisons, not a switch: no jump table on the machine-check path.
  if kind == .fatal { return .fatal }
  if kind == .optional || kind == .required {
    // Signaled: a #MC is delivered for it, and reads it.
    guard case .exception(let global) = path else { return .leave }
    // Reporting of this error was off: it is not what was signaled.
    guard record.status.enabled else { return .diagnostic }
    guard memory else { return kind == .required ? .fatal : .diagnostic }
    guard let page, ownership == .userOnly else { return .fatal }
    // On the CPUs that only heard of the error the saved pointer is not
    // the instruction that used the data.
    return .memory(
      X64MemoryErrorAction(physicalPage: page, retirePage: true, terminateUserMappings: true),
      consumed: kind == .required && global.errorPointerValid)
  }
  // Corrected and unsignaled records are the poll's.
  if case .exception = path { return .leave }
  if kind == .corrected {
    guard memory, let page else { return .diagnostic }
    let count = correctedErrorCount == .max ? UInt64.max : correctedErrorCount + 1
    return .memory(
      X64MemoryErrorAction(
        physicalPage: page, countCorrected: true, retirePage: count >= retirementThreshold),
      consumed: false)
  }
  guard memory else { return .diagnostic }
  guard let page, ownership == .userOnly else { return .fatal }
  return .memory(
    X64MemoryErrorAction(physicalPage: page, retirePage: true, terminateUserMappings: true),
    consumed: false)
}

/// How a #MC handler leaves.
public enum X64MachineCheckOutcome: Equatable, Sendable {
  /// Return to the interrupted program.
  case resume
  /// The interrupted user thread cannot continue: its process is
  /// terminated (reason `Crashed`, cause `MemoryError`) before any return
  /// to user mode.
  case terminateInterruptedThread
  /// The kernel was copying from or to the damaged user page: resume at
  /// the copy routine's fixup, so the copy fails (section 10.3).
  case copyFixup(UInt64)
  case panic
}

/// One #MC on one CPU. The handler, on its own stack, creates the event,
/// reads every bank (`x64ReadMachineCheckBank`), notes each record's
/// disposition, acts on and acknowledges the records that ask for it, asks
/// for the outcome and, unless that is a panic, calls `finish` before it
/// returns.
public struct X64MachineCheckEvent: Equatable, Sendable {
  public let global: X64MachineCheckGlobalStatus
  public let fromUser: Bool
  public private(set) var fatal = false
  public private(set) var consumed = false

  @_semantics("tarwin.context.any")
  public init<R: X64MachineCheckRegisters>(fromUser: Bool, registers: inout R) {
    global = X64MachineCheckGlobalStatus(
      rawValue: registers.readMSR(X64MachineCheckMSR.globalStatus))
    self.fromUser = fromUser
  }

  @_semantics("tarwin.context.any")
  public var path: X64MachineCheckPath { .exception(global) }

  @_semantics("tarwin.context.any")
  public mutating func note(_ disposition: X64MachineCheckDisposition) {
    switch disposition {
    case .fatal: fatal = true
    case .memory(_, let used): if used { consumed = true }
    case .leave, .diagnostic: break
    }
  }

  /// `instructionPointer` is the saved pointer of the interrupted program.
  /// A kernel that cannot be resumed where it was, or that used damaged
  /// data, continues only at the fixup of the user-copy access it was
  /// executing.
  @_semantics("tarwin.context.any")
  public func outcome(
    instructionPointer: UInt64, copyFaults: X64ExpectedUserCopyFaults
  ) -> X64MachineCheckOutcome {
    if fatal { return .panic }
    guard consumed || !global.restartValid else { return .resume }
    if fromUser { return .terminateInterruptedThread }
    guard consumed, global.errorPointerValid,
      let fixup = copyFaults.fixup(for: instructionPointer)
    else { return .panic }
    return .copyFixup(fixup)
  }

  /// Clear the in-progress bit, so that the next machine check is
  /// delivered rather than shutting the processor down.
  @_semantics("tarwin.context.any")
  public func finish<R: X64MachineCheckRegisters>(registers: inout R) {
    registers.writeMSR(X64MachineCheckMSR.globalStatus, 0)
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// The running CPU's registers. Only kernel code that owns the CPU's
  /// machine-check state (its #MC handler, its poll, its bring-up) uses it.
  public struct X64LocalMachineCheckRegisters: X64MachineCheckRegisters {
    @_semantics("tarwin.context.any")
    public init() {}
    @_semantics("tarwin.context.any")
    public func readMSR(_ number: UInt32) -> UInt64 { x64MSR(number) }
    @_semantics("tarwin.context.any")
    public func writeMSR(_ number: UInt32, _ value: UInt64) { x64WriteMSR(number, value) }
    @_semantics("tarwin.context.any")
    public func readControl4() -> UInt64 { x64ReadControl4() }
    @_semantics("tarwin.context.any")
    public func writeControl4(_ value: UInt64) { x64WriteControl4(value) }
  }
#endif
