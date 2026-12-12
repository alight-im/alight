import TarwinPower

// Collaborative Processor Performance Control over a generic Platform
// Communications Channel (ACPI 6.5 §8.4.6 and §14). CPPC uses the type 0-2
// channel command vocabulary: a write command tells the platform that PCC
// register fields in shared memory changed, and a read command asks it to
// refresh those fields. This client keeps the ordering and batching state in
// fixed storage; it does not sleep, allocate or decide when a completion
// interrupt is useful.

/// Why a CPPC register value was not staged in PCC shared memory.
public enum PCCCPPCWriteAdmission: Equatable, Sendable {
  /// The field was written and the batch now needs a CPPC write command.
  case staged
  /// A channel command is in flight, so the platform owns the memory.
  case commandInFlight
  /// No command of this client is in flight, but the ownership evidence says
  /// the platform still owns the memory.
  case platformBusy
  /// The shared-memory signature is absent or belongs to another subspace.
  case signatureMismatch
  /// The descriptor is not a PCC register in this client's subspace.
  case foreignRegister
  /// The descriptor or its address extent is malformed or outside the
  /// communication memory.
  case malformedGeometry
  /// The value does not fit the descriptor's bit width.
  case valueOverflow
}

/// Why a CPPC channel command did not start, or how it started.
public enum PCCCPPCBeginOutcome: Equatable, Sendable {
  /// Ownership was transferred and the doorbell was rung.
  case started(PCCCPPCCommand)
  /// Ownership was transferred but the doorbell access reported no effect.
  /// Retry with `ringPendingDoorbell`; never write payload memory meanwhile.
  case doorbellRefused(PCCCPPCCommand)
  /// A write command was requested before any register value was staged.
  case noStagedWrite
  /// An older command of either kind is still in flight.
  case commandInFlight(PCCCPPCCommand)
  /// A read cannot overtake staged write data: the write command must be
  /// issued and completed first, or the platform could overwrite the staged
  /// fields with stale values while never having been told they changed.
  case stagedWritePending
  /// The ownership evidence says the platform has not released the memory.
  case busy
  /// Minimum-turnaround pacing refused admission.
  case turnaround(retryAt: UInt64)
  /// The periodic commands-per-minute budget refused admission.
  case periodicRate(retryAt: UInt64)
  /// The shared-memory signature is absent or belongs to another subspace.
  case signatureMismatch
  /// A register access reported no effect before ownership was transferred.
  case registerFailure
  /// The shared-memory geometry cannot carry the command.
  case malformedGeometry
  /// The channel form or requested notification is unsupported.
  case unsupported
}

/// What one poll of the CPPC channel observed.
public enum PCCCPPCPollOutcome: Equatable, Sendable {
  /// No CPPC command is pending.
  case idle
  /// Ownership was transferred but the doorbell has not yet been rung.
  case awaitingDoorbell(PCCCPPCCommand)
  /// The platform still owns the command.
  case pending(PCCCPPCCommand, overdue: Bool)
  /// The command completed without masked platform error evidence. For a
  /// read command, the shared-memory register fields may now be read.
  case complete(PCCCPPCCommand)
  /// The command completed with platform error evidence.
  case platformError(PCCCPPCCommand)
  /// Completion evidence could not be read; the command remains pending.
  case registerFailure(PCCCPPCCommand)
  /// The serialized channel no longer has the command this client recorded.
  /// Correct use through this client cannot produce this state.
  case inconsistentChannel
}

/// The fixed-storage CPPC face of one serialized generic PCC channel.
///
/// Several processors may share a subspace. Their register writes may be
/// staged in any order while the operating system owns the memory and then
/// committed by one CPPC write command, which is exactly the batching the PCC
/// command exists to provide. The client deliberately does not turn that
/// batch into a synchronous performance-write result: nominal latency is not
/// a safe timeout, so completion must be observed by the composition's timer
/// or interrupt path before it treats the platform as having consumed the
/// update.
///
/// The composition serializes every call, normally with the same lock or
/// queue that serializes the underlying channel. This type is a value and
/// allocates nothing.
public struct PCCCPPCClient<Memory: PCCSharedMemoryAccess, Port: PCCRegisterAccess>: @unchecked Sendable {
  /// The serialized channel. It is read-only outside the module so callers
  /// cannot bypass the CPPC ordering state; the interrupt acknowledgement
  /// operation remains available through `acknowledgePlatformInterrupt`.
  public private(set) var channel: PCCChannel<Memory, Port>
  private var stagedWrite = false
  private var activeCommand: PCCCPPCCommand?
  private var transferStarted = false

  /// Nil unless `channel` is a type 0-2 initiator channel with no command
  /// already in flight. CPPC's read/write command values are defined for
  /// these generic shared-memory forms; extended and hardware-register PCC
  /// types are different protocols.
  public init?(channel: PCCChannel<Memory, Port>) {
    guard channel.subspace.type <= 2, !channel.commandInFlight else { return nil }
    self.channel = channel
  }

  /// The command currently in flight, when one is.
  public var active: PCCCPPCCommand? { activeCommand }

  /// Whether at least one register write has been staged but not yet handed
  /// to the platform through a CPPC write command.
  public var writeStaged: Bool { stagedWrite }

  private static func lowMask(width: UInt8) -> UInt64 {
    width == 64 ? .max : (UInt64(1) << UInt64(width)) - 1
  }

  private func writeShape(
    _ register: PerformanceRegister, value: UInt64, geometry: PCCSharedMemoryGeometry
  ) -> PCCCPPCWriteAdmission? {
    guard register.space == PerformanceRegister.platformChannel,
      Int(register.accessSize) == channel.subspaceID
    else { return .foreignRegister }
    guard let bytes = pccSharedRegisterByteCount(
      bitWidth: register.bitWidth, bitOffset: register.bitOffset),
      geometry.communicationOffset(address: register.address, byteCount: bytes) != nil
    else { return .malformedGeometry }
    guard value <= Self.lowMask(width: register.bitWidth) else { return .valueOverflow }
    return nil
  }

  private func operatingSystemOwnsMemory() -> Bool {
    if channel.subspace.type == 0, !transferStarted { return true }
    return pccReadGenericStatus(channel.memory).commandComplete
  }

  /// Stage one register value in shared memory without transferring
  /// ownership. Repeated successful calls accumulate one platform-visible
  /// batch. Overlapping fields are written in call order under the caller's
  /// serialization, so bits shared by two staged writes have the later
  /// value, while unrelated edge bits are preserved.
  public mutating func stageWrite(
    register: PerformanceRegister, value: UInt64
  ) -> PCCCPPCWriteAdmission {
    guard activeCommand == nil else { return .commandInFlight }
    guard channel.signatureValid() else { return .signatureMismatch }
    guard let geometry = PCCSharedMemoryGeometry(channel.subspace) else {
      return .malformedGeometry
    }
    // Type 0's initial completion bit is implementation-defined, exactly as
    // the underlying channel's first transfer handles. After the first
    // transfer, and always for types 1 and 2, the completion bit is the only
    // ownership evidence and must name the operating system before payload
    // memory is touched.
    guard operatingSystemOwnsMemory() else { return .platformBusy }
    if let refusal = writeShape(register, value: value, geometry: geometry) { return refusal }
    guard pccWriteSharedRegister(
      channel.memory, geometry: geometry, subspace: channel.subspaceID,
      register: register, value: value)
    else { return .malformedGeometry }
    stagedWrite = true
    return .staged
  }

  private mutating func begin(
    _ command: PCCCPPCCommand, notifyOnCompletion: Bool, periodic: Bool, now: UInt64
  ) -> PCCCPPCBeginOutcome {
    switch channel.beginGenericCommand(
      command.rawValue, notifyOnCompletion: notifyOnCompletion, periodic: periodic,
      nowMicroseconds: now)
    {
    case .started:
      activeCommand = command
      transferStarted = true
      if command == .writeRegisters { stagedWrite = false }
      return .started(command)
    case .doorbellRefused:
      activeCommand = command
      transferStarted = true
      if command == .writeRegisters { stagedWrite = false }
      return .doorbellRefused(command)
    case .busy: return .busy
    case .turnaround(let retryAt): return .turnaround(retryAt: retryAt)
    case .periodicRate(let retryAt): return .periodicRate(retryAt: retryAt)
    case .unsupported: return .unsupported
    case .malformedGeometry: return .malformedGeometry
    case .signatureMismatch: return .signatureMismatch
    case .registerFailure: return .registerFailure
    }
  }

  /// Commit every staged write with ACPI's CPPC write-registers command.
  /// The batch remains platform-visible shared-memory input until completion;
  /// a doorbell refusal is not a lost command because ownership has already
  /// been transferred, only a notification still owed to the platform.
  public mutating func submitWrite(
    notifyOnCompletion: Bool, periodic: Bool, nowMicroseconds now: UInt64
  ) -> PCCCPPCBeginOutcome {
    guard stagedWrite else { return .noStagedWrite }
    if let activeCommand { return .commandInFlight(activeCommand) }
    return begin(
      .writeRegisters, notifyOnCompletion: notifyOnCompletion, periodic: periodic, now: now)
  }

  /// Ask the platform to refresh every enabled processor's PCC registers in
  /// this shared memory. A read is refused while staged writes exist or a
  /// write is in flight: issuing it then would either discard the batching
  /// order or let stale platform output overwrite input the platform was
  /// never told about.
  public mutating func beginRead(
    notifyOnCompletion: Bool, periodic: Bool, nowMicroseconds now: UInt64
  ) -> PCCCPPCBeginOutcome {
    guard !stagedWrite else { return .stagedWritePending }
    if let activeCommand { return .commandInFlight(activeCommand) }
    return begin(
      .readRegisters, notifyOnCompletion: notifyOnCompletion, periodic: periodic, now: now)
  }

  /// Retry the doorbell of a command whose ownership transfer already
  /// succeeded. False means either no such command is waiting or the access
  /// again reported no effect; inspect `pollCommand` to distinguish them.
  public mutating func ringPendingDoorbell(nowMicroseconds now: UInt64) -> Bool {
    channel.ringPendingDoorbell(nowMicroseconds: now)
  }

  /// Poll the active command. Completion is consumed exactly once. A
  /// completed read command is the boundary after which `readRegister` may
  /// sample the refreshed fields; a completed write command is the boundary
  /// after which the operating system owns payload memory again.
  public mutating func pollCommand(nowMicroseconds now: UInt64) -> PCCCPPCPollOutcome {
    guard let command = activeCommand else { return .idle }
    switch channel.pollCommand(nowMicroseconds: now) {
    case .awaitingDoorbell: return .awaitingDoorbell(command)
    case .pending(let overdue): return .pending(command, overdue: overdue)
    case .complete:
      activeCommand = nil
      return .complete(command)
    case .platformError:
      activeCommand = nil
      return .platformError(command)
    case .registerFailure: return .registerFailure(command)
    case .unsupported:
      activeCommand = nil
      return .inconsistentChannel
    }
  }

  /// Read one PCC CPPC register field while the operating system owns the
  /// shared memory. Nil means a command is in flight, the subspace signature
  /// is absent, or the descriptor is foreign, malformed or outside the
  /// communication extent. The caller uses
  /// this after a completed CPPC read command for platform-refreshed fields;
  /// the memory itself carries no tag saying which fields the platform
  /// refreshed.
  public func readRegister(_ register: PerformanceRegister) -> UInt64? {
    guard activeCommand == nil, channel.signatureValid(), operatingSystemOwnsMemory(),
      let geometry = PCCSharedMemoryGeometry(channel.subspace)
    else { return nil }
    return pccReadSharedRegister(
      channel.memory, geometry: geometry, subspace: channel.subspaceID, register: register)
  }

  /// Acknowledge this channel's level-triggered platform interrupt. Edge or
  /// absent acknowledgement forms are the underlying channel's exact no-op.
  public func acknowledgePlatformInterrupt() -> Bool {
    channel.acknowledgePlatformInterrupt()
  }
}
