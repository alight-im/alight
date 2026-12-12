import TarwinPower

// Platform Communications Channel shared-memory and register arithmetic
// (ACPI 6.5 §14.2 to §14.7). The PCCT decoder supplies immutable evidence;
// these operations are the fixed, non-allocating pieces a machine composition
// needs to use that evidence. The memory and register access protocols are
// deliberately small because only the machine knows whether a Generic Address
// Structure is backed by mapped memory, a system I/O port or functional fixed
// hardware. Serialization, sleeping while a platform command is pending and
// interrupt routing remain composition policy.

/// Byte access to one PCC subspace's mapped shared memory. Implementations
/// must use device-memory-safe accesses when the firmware memory is device
/// memory and must not cache or reorder across `pccOrderingBarrier`.
public protocol PCCSharedMemoryAccess {
  /// Read one byte at `offset` bytes from the shared-memory base.
  func loadPCCByte(at offset: UInt64) -> UInt8
  /// Write one byte at `offset` bytes from the shared-memory base.
  func storePCCByte(at offset: UInt64, value: UInt8)
  /// Read the type 0-2 status word as one interlocked access. ACPI requires
  /// every access to that word to be interlocked because the platform can
  /// write it asynchronously.
  func interlockedLoadPCCStatus(at offset: UInt64) -> UInt16
  /// Atomically replace the type 0-2 status word's bits with
  /// `(old & ~clearBits) | setBits` as one interlocked access.
  func interlockedUpdatePCCStatus(at offset: UInt64, clearBits: UInt16, setBits: UInt16)
  /// Order shared-memory writes before the ownership-update and doorbell
  /// writes that publish them, and the completion observation before
  /// response reads. This is the composition's machine ordering boundary,
  /// not an ordinary data dependency.
  func pccOrderingBarrier()
}

/// Raw access to the register named by a PCC Generic Address Structure.
/// `accessBytes` is the access-unit width derived from the structure. Reads
/// return the complete access unit in the low bits; writes receive the
/// complete access unit in the low bits. PCC preserve/write/set masks are
/// applied by the generic arithmetic here, so an implementation performs
/// exactly one access of the requested width. A false or nil result means no
/// access effect was issued.
public protocol PCCRegisterAccess {
  func readPCCRegister(_ register: FixedAcpiGenericAddress, accessBytes: Int) -> UInt64?
  func writePCCRegister(
    _ register: FixedAcpiGenericAddress, accessBytes: Int, value: UInt64
  ) -> Bool
}

/// The validated geometry of one subspace's shared-memory mapping.
/// `communicationStart` is the PCC-address zero byte: offset 8 for types 0
/// to 2, offset 16 for types 3 and 4, and offset 4 for type 5. Type 5 may
/// have no shared memory at all.
public struct PCCSharedMemoryGeometry: Equatable, Sendable {
  public let type: UInt8
  public let byteLength: UInt64
  public let communicationStart: UInt64
  public let communicationBytes: UInt64

  public init?(_ subspace: FixedAcpiPCCSubspace) {
    let start: UInt64
    let minimum: UInt64
    switch subspace.type {
    case 0, 1, 2:
      start = 8
      minimum = 9
    case 3, 4:
      start = 16
      minimum = 16
    case 5:
      start = 4
      minimum = 0
    default:
      return nil
    }
    if subspace.type == 5, subspace.byteLength == 0 {
      type = 5
      byteLength = 0
      communicationStart = start
      communicationBytes = 0
      return
    }
    guard subspace.byteLength >= minimum, subspace.byteLength >= start else { return nil }
    type = subspace.type
    byteLength = subspace.byteLength
    communicationStart = start
    communicationBytes = subspace.byteLength - start
  }

  /// The offset in the mapping of PCC address `address` when a byte run of
  /// `byteCount` starting there lies completely inside the communication
  /// space.
  public func communicationOffset(address: UInt64, byteCount: Int) -> UInt64? {
    guard byteCount >= 0, UInt64(byteCount) <= communicationBytes,
      address <= communicationBytes - UInt64(byteCount)
    else { return nil }
    return communicationStart + address
  }
}

/// The signature a PCC shared-memory header carries for `subspace`, or nil
/// when the number is outside the one-byte PCC subspace namespace.
public func pccSharedMemorySignature(subspace: Int) -> UInt32? {
  guard subspace >= 0, subspace <= 255 else { return nil }
  return 0x5043_4300 | UInt32(subspace)
}

/// Load a little-endian 16-bit word through the byte accessor. PCC shared
/// memory layouts are byte ordered by ACPI, so this is identical on every
/// host endianness.
public func pccLoad16<Memory: PCCSharedMemoryAccess>(
  _ memory: Memory, at offset: UInt64
) -> UInt16 {
  UInt16(memory.loadPCCByte(at: offset))
    | UInt16(memory.loadPCCByte(at: offset + 1)) << 8
}

/// Load a little-endian 32-bit word through the byte accessor.
public func pccLoad32<Memory: PCCSharedMemoryAccess>(
  _ memory: Memory, at offset: UInt64
) -> UInt32 {
  var value: UInt32 = 0
  var index: UInt64 = 0
  while index < 4 {
    value |= UInt32(memory.loadPCCByte(at: offset + index)) << UInt32(index * 8)
    index += 1
  }
  return value
}

/// Store a little-endian 16-bit word through the byte accessor.
public func pccStore16<Memory: PCCSharedMemoryAccess>(
  _ memory: Memory, at offset: UInt64, value: UInt16
) {
  memory.storePCCByte(at: offset, value: UInt8(truncatingIfNeeded: value))
  memory.storePCCByte(at: offset + 1, value: UInt8(truncatingIfNeeded: value >> 8))
}

/// Store a little-endian 32-bit word through the byte accessor.
public func pccStore32<Memory: PCCSharedMemoryAccess>(
  _ memory: Memory, at offset: UInt64, value: UInt32
) {
  var index: UInt64 = 0
  while index < 4 {
    memory.storePCCByte(
      at: offset + index, value: UInt8(truncatingIfNeeded: value >> UInt32(index * 8)))
    index += 1
  }
}

/// Whether the shared memory's leading signature is the exact signature of
/// `subspace`. The signature is platform-initialized evidence; composition
/// validates it before using the channel rather than writing it itself.
public func pccSharedMemorySignatureValid<Memory: PCCSharedMemoryAccess>(
  _ memory: Memory, subspace: Int
) -> Bool {
  guard let expected = pccSharedMemorySignature(subspace: subspace) else { return false }
  return pccLoad32(memory, at: 0) == expected
}

/// The decoded type 0-2 shared-memory status word. Reserved bits remain in
/// `raw`; the named bits are ACPI's command-complete, platform-interrupt,
/// error and platform-notification evidence.
public struct PCCGenericStatus: Equatable, Sendable {
  public let raw: UInt16
  public let commandComplete: Bool
  public let platformInterrupt: Bool
  public let error: Bool
  public let platformNotification: Bool

  public init(raw: UInt16) {
    self.raw = raw
    commandComplete = raw & 0x1 != 0
    platformInterrupt = raw & 0x2 != 0
    error = raw & 0x4 != 0
    platformNotification = raw & 0x8 != 0
  }
}

/// Encode a type 0-2 command word. Bits 8-14 are reserved and therefore
/// always zero; bit 15 may request completion notification only when the
/// PCCT's global interrupt capability is present.
public func pccGenericCommandWord(
  command: UInt8, notifyOnCompletion: Bool, platformInterruptCapable: Bool
) -> UInt16? {
  guard !notifyOnCompletion || platformInterruptCapable else { return nil }
  return UInt16(command) | (notifyOnCompletion ? 0x8000 : 0)
}

/// Read the type 0-2 status word at its fixed offset six.
public func pccReadGenericStatus<Memory: PCCSharedMemoryAccess>(
  _ memory: Memory
) -> PCCGenericStatus {
  PCCGenericStatus(raw: memory.interlockedLoadPCCStatus(at: 6))
}

/// Write the type 0-2 command word at its fixed offset four. The caller
/// writes it only after filling the command payload and before clearing the
/// command-complete ownership bit.
public func pccWriteGenericCommand<Memory: PCCSharedMemoryAccess>(
  _ memory: Memory, word: UInt16
) {
  pccStore16(memory, at: 4, value: word)
}

/// Clear the type 0-2 command-complete bit with one interlocked status
/// update, transferring shared-memory ownership to the platform.
public func pccClearGenericCommandComplete<Memory: PCCSharedMemoryAccess>(
  _ memory: Memory
) {
  memory.interlockedUpdatePCCStatus(at: 6, clearBits: 0x1, setBits: 0)
}

/// Clear the asynchronous platform-interrupt and notification bits with one
/// interlocked status update. This is separate from command ownership so a
/// notification observation cannot be erased merely by sending a command.
public func pccClearGenericPlatformNotification<Memory: PCCSharedMemoryAccess>(
  _ memory: Memory
) {
  memory.interlockedUpdatePCCStatus(at: 6, clearBits: 0x2 | 0x8, setBits: 0)
}

/// The fixed-layout header of an extended (type 3 or 4) PCC shared-memory
/// message. `length` is ACPI's wire length and includes the four-byte
/// command; `payloadBytes` is the part present in the communication space.
public struct PCCExtendedHeader: Equatable, Sendable {
  public let flags: UInt32
  public let length: UInt32
  public let command: UInt32
  public let payloadBytes: UInt32
  public let notifyOnCompletion: Bool

  public init?(command: UInt32, payloadBytes: UInt32, notifyOnCompletion: Bool) {
    let (length, overflow) = payloadBytes.addingReportingOverflow(4)
    guard !overflow else { return nil }
    self.flags = notifyOnCompletion ? 1 : 0
    self.length = length
    self.command = command
    self.payloadBytes = payloadBytes
    self.notifyOnCompletion = notifyOnCompletion
  }

  /// Decode a header. Nil when reserved flag bits are nonzero, the length is
  /// shorter than its command field or the payload overruns `communicationBytes`.
  public init?(flags: UInt32, length: UInt32, command: UInt32, communicationBytes: UInt64) {
    guard flags & ~UInt32(1) == 0, length >= 4 else { return nil }
    let payload = length - 4
    guard UInt64(payload) <= communicationBytes else { return nil }
    self.flags = flags
    self.length = length
    self.command = command
    payloadBytes = payload
    notifyOnCompletion = flags & 1 != 0
  }
}

/// Write an extended header's flags, length and command fields at offsets
/// four, eight and twelve. The signature remains platform evidence and the
/// payload is written by the caller inside the same ownership critical
/// section before ownership is transferred.
public func pccWriteExtendedHeader<Memory: PCCSharedMemoryAccess>(
  _ memory: Memory, header: PCCExtendedHeader
) {
  pccStore32(memory, at: 4, value: header.flags)
  pccStore32(memory, at: 8, value: header.length)
  pccStore32(memory, at: 12, value: header.command)
}

/// Read and validate an extended header against the communication-space
/// capacity of `geometry`. Nil means malformed platform input or input for a
/// larger memory region than the mapping evidence supplies.
public func pccReadExtendedHeader<Memory: PCCSharedMemoryAccess>(
  _ memory: Memory, geometry: PCCSharedMemoryGeometry
) -> PCCExtendedHeader? {
  guard geometry.type == 3 || geometry.type == 4 else { return nil }
  return PCCExtendedHeader(
    flags: pccLoad32(memory, at: 4), length: pccLoad32(memory, at: 8),
    command: pccLoad32(memory, at: 12), communicationBytes: geometry.communicationBytes)
}

/// The number of bytes a PCC-space register field occupies when its first
/// byte is the descriptor's PCC address. PCC redefines the descriptor's
/// access-size byte as the subspace number, so the bit width and bit offset
/// alone define this memory extent.
public func pccSharedRegisterByteCount(bitWidth: UInt8, bitOffset: UInt8) -> Int? {
  let bits = Int(bitWidth) + Int(bitOffset)
  guard bitWidth != 0, bits <= 64 else { return nil }
  return (bits + 7) / 8
}

private func pccLowMask(width: UInt8) -> UInt64 {
  width == 64 ? .max : (UInt64(1) << UInt64(width)) - 1
}

/// Read a little-endian PCC-space register field from shared memory. The
/// descriptor must name `subspace` through its access-size byte and the whole
/// byte extent must fit the geometry's communication space. Bits outside the
/// field but inside its edge bytes are ignored.
public func pccReadSharedRegister<Memory: PCCSharedMemoryAccess>(
  _ memory: Memory, geometry: PCCSharedMemoryGeometry, subspace: Int,
  register: PerformanceRegister
) -> UInt64? {
  guard register.space == PerformanceRegister.platformChannel,
    Int(register.accessSize) == subspace,
    let bytes = pccSharedRegisterByteCount(
      bitWidth: register.bitWidth, bitOffset: register.bitOffset),
    let offset = geometry.communicationOffset(address: register.address, byteCount: bytes)
  else { return nil }
  var raw: UInt64 = 0
  var index = 0
  while index < bytes {
    raw |= UInt64(memory.loadPCCByte(at: offset + UInt64(index))) << UInt64(index * 8)
    index += 1
  }
  return (raw >> UInt64(register.bitOffset)) & pccLowMask(width: register.bitWidth)
}

/// Write a little-endian PCC-space register field in shared memory. Edge
/// bytes are read and written back so bits outside the field are preserved;
/// the channel's ownership rule is what makes that read-modify-write race
/// free. False means the descriptor is foreign to this subspace, malformed,
/// outside the memory extent or the value does not fit; nothing is written.
public func pccWriteSharedRegister<Memory: PCCSharedMemoryAccess>(
  _ memory: Memory, geometry: PCCSharedMemoryGeometry, subspace: Int,
  register: PerformanceRegister, value: UInt64
) -> Bool {
  guard register.space == PerformanceRegister.platformChannel,
    Int(register.accessSize) == subspace,
    let bytes = pccSharedRegisterByteCount(
      bitWidth: register.bitWidth, bitOffset: register.bitOffset),
    let offset = geometry.communicationOffset(address: register.address, byteCount: bytes),
    value <= pccLowMask(width: register.bitWidth)
  else { return false }
  var raw: UInt64 = 0
  var index = 0
  while index < bytes {
    raw |= UInt64(memory.loadPCCByte(at: offset + UInt64(index))) << UInt64(index * 8)
    index += 1
  }
  let shiftedMask = pccLowMask(width: register.bitWidth) << UInt64(register.bitOffset)
  raw = raw & ~shiftedMask | value << UInt64(register.bitOffset)
  index = 0
  while index < bytes {
    memory.storePCCByte(
      at: offset + UInt64(index), value: UInt8(truncatingIfNeeded: raw >> UInt64(index * 8)))
    index += 1
  }
  return true
}

/// Which PCC subspaces a fixed register list names.
public enum PCCRegisterSubspaceScan: Equatable, Sendable {
  /// No registers were supplied.
  case empty
  /// Every register is a PCC register in this one subspace.
  case one(Int)
  /// At least one register is not in PCC space.
  case foreign
  /// PCC registers name more than one subspace.
  case mixed
}

/// Scan the subspace identity of PCC register descriptors. ACPI requires all
/// PCC registers of one performance domain (or of one `_CPC` object without a
/// domain) to be in one subspace; this scan is the fixed-storage evidence for
/// enforcing that grouping before a batched channel command.
public func pccRegisterSubspaceScan(
  _ registers: UnsafeBufferPointer<PerformanceRegister>
) -> PCCRegisterSubspaceScan {
  guard !registers.isEmpty else { return .empty }
  var answer: Int? = nil
  for register in registers {
    guard register.space == PerformanceRegister.platformChannel else { return .foreign }
    let subspace = Int(register.accessSize)
    if let existing = answer {
      guard existing == subspace else { return .mixed }
    } else {
      answer = subspace
    }
  }
  if let answer { return .one(answer) }
  return .empty
}

/// The CPPC commands defined for a generic PCC channel.
public enum PCCCPPCCommand: UInt8, Equatable, Sendable {
  /// Update every enabled processor's PCC registers with current values.
  case readRegisters = 0
  /// Tell the platform that one or more writable registers were updated.
  case writeRegisters = 1
}

/// Encode a CPPC command for a type 0-2 PCC shared-memory header. Reserved
/// command values never reach the channel.
public func pccCPPCCommandWord(
  _ command: PCCCPPCCommand, notifyOnCompletion: Bool, platformInterruptCapable: Bool
) -> UInt16? {
  pccGenericCommandWord(
    command: command.rawValue, notifyOnCompletion: notifyOnCompletion,
    platformInterruptCapable: platformInterruptCapable)
}

/// The access-unit byte width of a PCC hardware register GAS. An explicit
/// ACPI access-size code is honored; undefined access uses the smallest
/// power-of-two access containing the field, the same rule
/// `PerformanceRegister` uses.
public func pccRegisterAccessBytes(_ register: FixedAcpiGenericAddress) -> Int? {
  let bits = Int(register.bitWidth) + Int(register.bitOffset)
  guard register.bitWidth != 0, bits <= 64 else { return nil }
  let bytes: Int
  switch register.accessSize {
  case 0: bytes = bits <= 8 ? 1 : bits <= 16 ? 2 : bits <= 32 ? 4 : 8
  case 1: bytes = 1
  case 2: bytes = 2
  case 3: bytes = 4
  case 4: bytes = 8
  default: return nil
  }
  return bits <= bytes * 8 ? bytes : nil
}

private func pccAccessUnitMask(bytes: Int) -> UInt64 {
  bytes == 8 ? .max : (UInt64(1) << UInt64(bytes * 8)) - 1
}

/// Whether the masks used in one register read-modify-write operation fit
/// the register's access unit. Out-of-range mask bits are malformed rather
/// than silently discarded.
public func pccRegisterMasksFit(
  _ register: FixedAcpiGenericAddress, preserve: UInt64, set: UInt64
) -> Bool {
  guard let bytes = pccRegisterAccessBytes(register) else { return false }
  let mask = pccAccessUnitMask(bytes: bytes)
  return preserve & ~mask == 0 && set & ~mask == 0
}

/// Perform ACPI's register update `(old & preserve) | set` as one read and
/// one write of the access unit. False means the register shape or masks are
/// unusable or the access port reported that no effect occurred.
public func pccReadModifyWriteRegister<Port: PCCRegisterAccess>(
  _ port: Port, register: FixedAcpiGenericAddress, preserve: UInt64, set: UInt64
) -> Bool {
  guard let bytes = pccRegisterAccessBytes(register),
    pccRegisterMasksFit(register, preserve: preserve, set: set),
    let old = port.readPCCRegister(register, accessBytes: bytes)
  else { return false }
  let mask = pccAccessUnitMask(bytes: bytes)
  let new = ((old & preserve) | set) & mask
  return port.writePCCRegister(register, accessBytes: bytes, value: new)
}

/// Ring a subspace's doorbell exactly as its PCCT masks specify.
public func pccRingDoorbell<Port: PCCRegisterAccess>(
  _ port: Port, subspace: FixedAcpiPCCSubspace
) -> Bool {
  pccReadModifyWriteRegister(
    port, register: subspace.doorbellRegister, preserve: subspace.doorbellPreserve,
    set: subspace.doorbellWrite)
}

/// Acknowledge a level platform interrupt when the subspace carries an
/// acknowledgement register. Edge-triggered and absent acknowledgement forms
/// are a successful no-op; a present register must update exactly.
public func pccAcknowledgePlatformInterrupt<Port: PCCRegisterAccess>(
  _ port: Port, subspace: FixedAcpiPCCSubspace
) -> Bool {
  guard subspace.interruptFlags & 0x2 == 0 else { return true }
  guard let register = subspace.platformAckRegister else { return true }
  return pccReadModifyWriteRegister(
    port, register: register, preserve: subspace.ackPreserve, set: subspace.ackWrite)
}

/// Read a register and test a mask against its complete access unit.
public func pccRegisterMaskedBits<Port: PCCRegisterAccess>(
  _ port: Port, register: FixedAcpiGenericAddress, mask: UInt64
) -> UInt64? {
  guard let bytes = pccRegisterAccessBytes(register), mask & ~pccAccessUnitMask(bytes: bytes) == 0,
    let value = port.readPCCRegister(register, accessBytes: bytes)
  else { return nil }
  return value & mask
}

/// Whether an extended initiator command is complete: the command-complete
/// check register has any masked bit set. A zero mask cannot express a
/// completion bit and is therefore always incomplete rather than complete.
public func pccExtendedCommandComplete(registerValue: UInt64, mask: UInt64) -> Bool {
  mask != 0 && registerValue & mask != 0
}

/// Whether an extended responder notification is waiting for the operating
/// system: ownership was transferred by clearing every masked completion bit.
public func pccResponderNotificationPending(registerValue: UInt64, mask: UInt64) -> Bool {
  mask != 0 && registerValue & mask == 0
}

/// Whether a type 5 command is complete. Type 5 uses the inverse polarity of
/// the extended forms: zero masked bits means complete. Nil means completion
/// hardware is absent because the mask is zero; in that form the minimum
/// request turnaround time is the only completion evidence.
public func pccType5CommandComplete(registerValue: UInt64, mask: UInt64) -> Bool? {
  guard mask != 0 else { return nil }
  return registerValue & mask == 0
}

/// Whether a type 5 error is present. A zero mask means the error register
/// is ignored exactly as ACPI specifies.
public func pccType5Error(registerValue: UInt64, mask: UInt64) -> Bool {
  mask != 0 && registerValue & mask != 0
}

/// Why a command may not yet be admitted to a PCC subspace.
public enum PCCCommandAdmission: Equatable, Sendable {
  /// The command may be written and the doorbell rung.
  case admitted
  /// The minimum request turnaround time after the previous completion has
  /// not elapsed; retry no earlier than this Boot-time microsecond instant.
  case turnaround(retryAt: UInt64)
  /// A periodic command would exceed the subspace's commands-per-minute
  /// limit; retry no earlier than the end of the current one-minute window.
  case periodicRate(retryAt: UInt64)
}

/// Fixed-storage PCC command pacing. The minimum request turnaround time is
/// measured from completion of the previous command. Maximum periodic access
/// rate is a count per minute and applies only to periodic evaluation; ACPI
/// does not restrict infrequent event-driven commands by it. The minute
/// window starts at the first periodic command after admission or expiry.
public struct PCCCommandPacer: Equatable, Sendable {
  private var lastCompletionMicroseconds: UInt64?
  private var periodicWindowStartMicroseconds: UInt64?
  private var periodicCommandsUsed: UInt32

  public init() {
    lastCompletionMicroseconds = nil
    periodicWindowStartMicroseconds = nil
    periodicCommandsUsed = 0
  }

  private static func saturatedAdd(_ base: UInt64, _ increment: UInt64) -> UInt64 {
    let (sum, overflow) = base.addingReportingOverflow(increment)
    return overflow ? .max : sum
  }

  /// Admit one command at `now`, a Boot-time microsecond instant. A refused
  /// admission does not consume rate budget.
  public mutating func admit(
    at now: UInt64, minimumTurnaroundMicroseconds: UInt32,
    maximumPeriodicAccessRate: UInt32, periodic: Bool
  ) -> PCCCommandAdmission {
    if let completion = lastCompletionMicroseconds, minimumTurnaroundMicroseconds != 0 {
      let retry = Self.saturatedAdd(completion, UInt64(minimumTurnaroundMicroseconds))
      if now < retry { return .turnaround(retryAt: retry) }
    }
    guard periodic, maximumPeriodicAccessRate != 0 else { return .admitted }
    let minuteMicroseconds: UInt64 = 60_000_000
    if let start = periodicWindowStartMicroseconds {
      let end = Self.saturatedAdd(start, minuteMicroseconds)
      if now < end {
        guard periodicCommandsUsed < maximumPeriodicAccessRate else {
          return .periodicRate(retryAt: end)
        }
        periodicCommandsUsed += 1
        return .admitted
      }
    }
    periodicWindowStartMicroseconds = now
    periodicCommandsUsed = 1
    return .admitted
  }

  /// Record completion at `now`, starting the turnaround interval measured
  /// before the next command.
  public mutating func complete(at now: UInt64) {
    lastCompletionMicroseconds = now
  }
}

/// Write one complete PCC register access unit. False means the register
/// shape is unusable, the value does not fit the access unit or the port
/// reported no effect.
public func pccWriteRegisterValue<Port: PCCRegisterAccess>(
  _ port: Port, register: FixedAcpiGenericAddress, value: UInt64
) -> Bool {
  guard let bytes = pccRegisterAccessBytes(register),
    value & ~pccAccessUnitMask(bytes: bytes) == 0
  else { return false }
  return port.writePCCRegister(register, accessBytes: bytes, value: value)
}

/// The result of trying to transfer one command to the platform.
public enum PCCBeginOutcome: Equatable, Sendable {
  /// Ownership was transferred and the doorbell was rung.
  case started
  /// Ownership was transferred but the doorbell access reported no effect.
  /// The channel retains the command and `ringPendingDoorbell` must retry it.
  case doorbellRefused
  /// The previous command still owns the channel or the completion evidence
  /// says the platform has not released the shared memory.
  case busy
  /// Minimum-turnaround or periodic-rate pacing refused admission.
  case turnaround(retryAt: UInt64)
  case periodicRate(retryAt: UInt64)
  /// The subspace type cannot issue this form of command.
  case unsupported
  /// The shared-memory geometry is not usable.
  case malformedGeometry
  /// The shared-memory signature is absent or belongs to another subspace.
  case signatureMismatch
  /// A register access reported no effect before ownership was transferred.
  case registerFailure
}

/// What one poll of a pending command observed.
public enum PCCPollOutcome: Equatable, Sendable {
  /// Ownership was transferred but the doorbell has not yet been rung.
  case awaitingDoorbell
  /// The platform still owns the command. `overdue` means more than the
  /// subspace's nominal latency has elapsed since notification; because that
  /// latency is expectation rather than a protocol timeout, the command
  /// remains pending and shared memory remains platform owned.
  case pending(overdue: Bool)
  /// The command completed without masked platform error evidence. Shared
  /// memory and its response are owned by the operating system again.
  case complete
  /// The command completed and the subspace's error evidence is set.
  case platformError
  /// Completion or error evidence could not be read. The command state is
  /// unchanged unless completion had already been observed in the same poll.
  case registerFailure
  /// The pending form cannot be polled on this subspace.
  case unsupported
}

private struct PCCPendingCommand: Equatable, Sendable {
  var command: UInt32
  var notifiedMicroseconds: UInt64?
  var nominalLatencyMicroseconds: UInt32
}

/// One serialized PCC initiator channel. The value itself performs no
/// allocation and owns no memory: composition pins the subspace evidence,
/// memory accessor and register accessor and serializes every call. Payload
/// writes are made through the same memory accessor after the caller has
/// observed the channel idle and before the corresponding `begin` call; the
/// begin operation publishes header/command metadata, orders memory, transfers
/// ownership and rings the doorbell in the required order. While a command is
/// pending no payload or header mutation is permitted.
public struct PCCChannel<Memory: PCCSharedMemoryAccess, Port: PCCRegisterAccess>: @unchecked Sendable {
  public let subspace: FixedAcpiPCCSubspace
  public let subspaceID: Int
  public let platformInterruptCapable: Bool
  public let memory: Memory
  public let registers: Port
  public private(set) var pacer: PCCCommandPacer
  private var pending: PCCPendingCommand?
  private var transferredOnce = false

  public init?(
    subspace: FixedAcpiPCCSubspace, subspaceID: Int, platformInterruptCapable: Bool,
    memory: Memory, registers: Port
  ) {
    guard subspaceID >= 0, subspaceID <= 255, subspace.type <= 5,
      PCCSharedMemoryGeometry(subspace) != nil
    else { return nil }
    self.subspace = subspace
    self.subspaceID = subspaceID
    self.platformInterruptCapable = platformInterruptCapable
    self.memory = memory
    self.registers = registers
    pacer = PCCCommandPacer()
    pending = nil
  }

  /// Whether a command currently owns the channel or still needs its
  /// doorbell retry.
  public var commandInFlight: Bool { pending != nil }

  /// Validate the platform-initialized shared-memory signature for this
  /// channel. Type 5 without shared memory has no signature to validate and
  /// answers true.
  public func signatureValid() -> Bool {
    if subspace.type == 5, subspace.byteLength == 0 { return true }
    return pccSharedMemorySignatureValid(memory, subspace: subspaceID)
  }

  private mutating func admission(
    periodic: Bool, now: UInt64
  ) -> PCCBeginOutcome? {
    switch pacer.admit(
      at: now, minimumTurnaroundMicroseconds: subspace.minimumTurnaroundTime,
      maximumPeriodicAccessRate: subspace.maximumAccessRate, periodic: periodic
    ) {
    case .admitted: return nil
    case .turnaround(let retry): return .turnaround(retryAt: retry)
    case .periodicRate(let retry): return .periodicRate(retryAt: retry)
    }
  }

  /// Start a type 0-2 command. The payload, if any, must already have been
  /// written inside the communication space by the serialized caller. The
  /// eight-bit command is application-defined; CPPC callers normally use
  /// `pccCPPCCommandWord` to form the same wire word and can use this lower
  /// boundary with its command byte.
  public mutating func beginGenericCommand(
    _ command: UInt8, notifyOnCompletion: Bool, periodic: Bool, nowMicroseconds now: UInt64
  ) -> PCCBeginOutcome {
    guard subspace.type <= 2 else { return .unsupported }
    guard PCCSharedMemoryGeometry(subspace) != nil else { return .malformedGeometry }
    guard pending == nil else { return .busy }
    guard signatureValid() else { return .signatureMismatch }
    guard let word = pccGenericCommandWord(
      command: command, notifyOnCompletion: notifyOnCompletion,
      platformInterruptCapable: platformInterruptCapable)
    else { return .unsupported }

    // Type 0's initial completion bit is implementation-defined, so its first
    // transfer need not check it. Every later command, and every type 1/2
    // command, may proceed only when ownership is with the operating system.
    if subspace.type != 0 || transferredOnce {
      guard pccReadGenericStatus(memory).commandComplete else { return .busy }
    }
    if let refusal = admission(periodic: periodic, now: now) { return refusal }

    pccWriteGenericCommand(memory, word: word)
    memory.pccOrderingBarrier()
    pccClearGenericCommandComplete(memory)
    memory.pccOrderingBarrier()
    transferredOnce = true
    var commandState = PCCPendingCommand(
      command: UInt32(command), notifiedMicroseconds: nil,
      nominalLatencyMicroseconds: subspace.nominalLatency)
    pending = commandState
    guard pccRingDoorbell(registers, subspace: subspace) else {
      return .doorbellRefused
    }
    commandState.notifiedMicroseconds = now
    pending = commandState
    return .started
  }

  /// Start a type 3 initiator command. `payloadBytes` counts only bytes after
  /// the four-byte command; the payload itself must already be in the
  /// communication space. The header written here is ACPI's flags, length and
  /// command triple. Type 4 is responder-only and is refused.
  public mutating func beginExtendedCommand(
    command: UInt32, payloadBytes: UInt32, notifyOnCompletion: Bool, periodic: Bool,
    nowMicroseconds now: UInt64
  ) -> PCCBeginOutcome {
    guard subspace.type == 3 else { return .unsupported }
    guard let geometry = PCCSharedMemoryGeometry(subspace) else { return .malformedGeometry }
    guard payloadBytes <= geometry.communicationBytes else { return .malformedGeometry }
    guard let header = PCCExtendedHeader(
      command: command, payloadBytes: payloadBytes, notifyOnCompletion: notifyOnCompletion)
    else { return .malformedGeometry }
    guard pending == nil else { return .busy }
    guard signatureValid() else { return .signatureMismatch }
    guard let completeRegister = subspace.commandCompleteRegister,
      let completeValue = pccRegisterMaskedBits(
        registers, register: completeRegister, mask: subspace.commandCompleteMask)
    else { return .registerFailure }
    guard pccExtendedCommandComplete(
      registerValue: completeValue, mask: subspace.commandCompleteMask)
    else { return .busy }
    if let refusal = admission(periodic: periodic, now: now) { return refusal }

    pccWriteExtendedHeader(memory, header: header)
    memory.pccOrderingBarrier()
    guard let update = subspace.commandUpdateRegister,
      pccReadModifyWriteRegister(
        registers, register: update, preserve: subspace.commandUpdatePreserve,
        set: subspace.commandUpdateSet)
    else { return .registerFailure }
    memory.pccOrderingBarrier()

    var commandState = PCCPendingCommand(
      command: command, notifiedMicroseconds: nil,
      nominalLatencyMicroseconds: subspace.nominalLatency)
    pending = commandState
    guard pccRingDoorbell(registers, subspace: subspace) else {
      return .doorbellRefused
    }
    commandState.notifiedMicroseconds = now
    pending = commandState
    return .started
  }

  /// Start a hardware-register (type 5) operation. Type 5 carries no standard
  /// command field in shared memory: the operation value is the doorbell
  /// update firmware described, and any application-defined payload occupies
  /// reduced shared memory. Because no explicit ownership bit is cleared, a
  /// doorbell refusal leaves nothing pending.
  public mutating func beginHardwareRegisterCommand(
    periodic: Bool, nowMicroseconds now: UInt64
  ) -> PCCBeginOutcome {
    guard subspace.type == 5 else { return .unsupported }
    guard PCCSharedMemoryGeometry(subspace) != nil else { return .malformedGeometry }
    guard pending == nil else { return .busy }
    guard signatureValid() else { return .signatureMismatch }
    guard let completeRegister = subspace.commandCompleteRegister else { return .registerFailure }
    if subspace.commandCompleteMask != 0 {
      guard let value = pccRegisterMaskedBits(
        registers, register: completeRegister, mask: subspace.commandCompleteMask)
      else { return .registerFailure }
      guard pccType5CommandComplete(
        registerValue: value, mask: subspace.commandCompleteMask) == true
      else { return .busy }
    }
    if let refusal = admission(periodic: periodic, now: now) { return refusal }
    memory.pccOrderingBarrier()
    guard pccRingDoorbell(registers, subspace: subspace) else { return .doorbellRefused }
    pending = PCCPendingCommand(
      command: 0, notifiedMicroseconds: now,
      nominalLatencyMicroseconds: subspace.nominalLatency)
    return .started
  }

  /// Retry the doorbell of a command whose ownership transfer already
  /// succeeded. False means the access again reported no effect and the
  /// command remains in the awaiting-doorbell state.
  public mutating func ringPendingDoorbell(nowMicroseconds now: UInt64) -> Bool {
    guard var commandState = pending, commandState.notifiedMicroseconds == nil else {
      return false
    }
    guard pccRingDoorbell(registers, subspace: subspace) else { return false }
    commandState.notifiedMicroseconds = now
    pending = commandState
    return true
  }

  private mutating func finishCommand(completionMicroseconds completion: UInt64) {
    pending = nil
    pacer.complete(at: completion)
  }

  private mutating func extendedCompletion(at now: UInt64) -> PCCPollOutcome {
    guard let completeRegister = subspace.commandCompleteRegister,
      let value = pccRegisterMaskedBits(
        registers, register: completeRegister, mask: subspace.commandCompleteMask)
    else { return .registerFailure }
    guard pccExtendedCommandComplete(
      registerValue: value, mask: subspace.commandCompleteMask)
    else { return .pending(overdue: false) }
    memory.pccOrderingBarrier()
    finishCommand(completionMicroseconds: now)
    guard let errorRegister = subspace.errorStatusRegister, subspace.errorStatusMask != 0 else {
      return .complete
    }
    // ACPI clears extended error evidence by writing back the same access
    // unit with the mask bits removed. One read supplies both the error
    // decision and the preserved value.
    guard let bytes = pccRegisterAccessBytes(errorRegister),
      subspace.errorStatusMask & ~pccAccessUnitMask(bytes: bytes) == 0,
      let whole = registers.readPCCRegister(errorRegister, accessBytes: bytes)
    else { return .registerFailure }
    guard whole & subspace.errorStatusMask != 0 else { return .complete }
    guard pccWriteRegisterValue(
      registers, register: errorRegister, value: whole & ~subspace.errorStatusMask)
    else { return .registerFailure }
    return .platformError
  }

  private mutating func hardwareRegisterCompletion(
    at now: UInt64, notified: UInt64
  ) -> PCCPollOutcome {
    guard let completeRegister = subspace.commandCompleteRegister else { return .registerFailure }
    if subspace.commandCompleteMask == 0 {
      // Without completion hardware the type 5 contract substitutes the
      // minimum request turnaround interval measured from the doorbell ring.
      let elapsed = now >= notified ? now - notified : 0
      guard elapsed >= UInt64(subspace.minimumTurnaroundTime) else {
        return .pending(overdue: false)
      }
    } else {
      guard let value = pccRegisterMaskedBits(
        registers, register: completeRegister, mask: subspace.commandCompleteMask)
      else { return .registerFailure }
      guard pccType5CommandComplete(
        registerValue: value, mask: subspace.commandCompleteMask) == true
      else { return .pending(overdue: false) }
    }
    memory.pccOrderingBarrier()
    finishCommand(
      completionMicroseconds: subspace.commandCompleteMask == 0 ? notified : now)
    guard subspace.errorStatusMask != 0 else { return .complete }
    guard let errorRegister = subspace.errorStatusRegister,
      let errorValue = pccRegisterMaskedBits(
        registers, register: errorRegister, mask: subspace.errorStatusMask)
    else { return .registerFailure }
    return pccType5Error(registerValue: errorValue, mask: subspace.errorStatusMask)
      ? .platformError : .complete
  }

  /// Poll the pending command at `now`. Completion is consumed exactly once,
  /// records the turnaround instant and orders the completion observation
  /// before any response bytes the caller subsequently reads. Overdue is
  /// evidence only: nominal latency is not a safe cancellation boundary, so
  /// an overdue command stays pending and memory ownership is unchanged.
  public mutating func pollCommand(nowMicroseconds now: UInt64) -> PCCPollOutcome {
    guard let commandState = pending else { return .unsupported }
    guard let notified = commandState.notifiedMicroseconds else { return .awaitingDoorbell }
    func overdue() -> Bool {
      let deadline: UInt64
      let (sum, overflow) = notified.addingReportingOverflow(
        UInt64(commandState.nominalLatencyMicroseconds))
      deadline = overflow ? .max : sum
      return now > deadline
    }

    if subspace.type <= 2 {
      let status = pccReadGenericStatus(memory)
      guard status.commandComplete else { return .pending(overdue: overdue()) }
      memory.pccOrderingBarrier()
      finishCommand(completionMicroseconds: now)
      return status.error ? .platformError : .complete
    }
    if subspace.type == 3 {
      let preliminary = extendedCompletion(at: now)
      if case .pending = preliminary { return .pending(overdue: overdue()) }
      return preliminary
    }
    if subspace.type == 5 {
      let preliminary = hardwareRegisterCompletion(at: now, notified: notified)
      if case .pending = preliminary { return .pending(overdue: overdue()) }
      return preliminary
    }
    return .unsupported
  }

  /// Acknowledge this channel's level-triggered platform interrupt. The
  /// interrupt handler calls this independently of polling; edge-triggered
  /// and absent acknowledgement forms are exact no-ops.
  public func acknowledgePlatformInterrupt() -> Bool {
    pccAcknowledgePlatformInterrupt(registers, subspace: subspace)
  }
}

/// What a poll of a type 4 responder subspace found.
public enum PCCResponderPoll: Equatable, Sendable {
  /// No platform notification is waiting.
  case none
  /// A complete validated notification header is waiting. Its payload may be
  /// read from the communication space until `completeResponderNotification`.
  case notification(PCCExtendedHeader)
  /// The completion evidence register could not be read.
  case registerFailure
  /// The platform transferred ownership but the fixed header is malformed.
  case malformed
}

/// Arm a type 4 responder channel when the operating system is first ready
/// to receive platform notifications. Responder memory is owned by the
/// operating system by default, which the platform observes as completion
/// evidence set through the same update register used after each
/// notification. No doorbell is rung: ACPI does not make initial readiness a
/// notification completion signal.
public func pccArmResponderNotificationChannel<Port: PCCRegisterAccess>(
  _ registers: Port, subspace: FixedAcpiPCCSubspace
) -> Bool {
  guard subspace.type == 4, let update = subspace.commandUpdateRegister else { return false }
  return pccReadModifyWriteRegister(
    registers, register: update, preserve: subspace.commandUpdatePreserve,
    set: subspace.commandUpdateSet)
}

/// Poll a type 4 responder channel for a platform notification. Ownership is
/// inverted from an initiator channel: the platform clears the completion
/// evidence to transfer a notification to the operating system. Calling this
/// does not acknowledge the interrupt or consume the notification.
public func pccPollResponderNotification<Memory: PCCSharedMemoryAccess, Port: PCCRegisterAccess>(
  memory: Memory, registers: Port, subspace: FixedAcpiPCCSubspace,
  geometry: PCCSharedMemoryGeometry
) -> PCCResponderPoll {
  guard subspace.type == 4, geometry.type == 4,
    let completeRegister = subspace.commandCompleteRegister,
    let value = pccRegisterMaskedBits(
      registers, register: completeRegister, mask: subspace.commandCompleteMask)
  else { return .registerFailure }
  guard pccResponderNotificationPending(
    registerValue: value, mask: subspace.commandCompleteMask)
  else { return .none }
  memory.pccOrderingBarrier()
  guard let header = pccReadExtendedHeader(memory, geometry: geometry) else {
    return .malformed
  }
  return .notification(header)
}

/// The result of completing a type 4 responder notification.
public enum PCCResponderCompletion: Equatable, Sendable {
  /// Completion was written and any requested doorbell ring succeeded.
  case completed
  /// The completion update access reported no effect. The notification
  /// remains owned by the operating system and may be completed again.
  case completionRegisterFailure
  /// Completion was written, but a requested doorbell ring reported no
  /// effect. The completion must not be written again; only the doorbell may
  /// be retried.
  case doorbellRefused
}

/// Complete a type 4 responder notification after its command and payload
/// have been processed. The command-complete update register is written with
/// the responder's exact preserve/set masks; the doorbell is then rung only
/// when the notification's flags requested that signal and the PCCT supplies
/// a nonzero doorbell register. The result distinguishes a completion
/// failure from the point-of-no-return case in which completion succeeded
/// and only the doorbell remains owed.
public func pccCompleteResponderNotification<Memory: PCCSharedMemoryAccess, Port: PCCRegisterAccess>(
  memory: Memory, registers: Port, subspace: FixedAcpiPCCSubspace,
  header: PCCExtendedHeader
) -> PCCResponderCompletion {
  guard subspace.type == 4, let update = subspace.commandUpdateRegister else {
    return .completionRegisterFailure
  }
  memory.pccOrderingBarrier()
  guard pccReadModifyWriteRegister(
    registers, register: update, preserve: subspace.commandUpdatePreserve,
    set: subspace.commandUpdateSet)
  else { return .completionRegisterFailure }
  memory.pccOrderingBarrier()
  guard header.notifyOnCompletion, subspace.doorbellRegister.address != 0 else {
    return .completed
  }
  return pccRingDoorbell(registers, subspace: subspace) ? .completed : .doorbellRefused
}
