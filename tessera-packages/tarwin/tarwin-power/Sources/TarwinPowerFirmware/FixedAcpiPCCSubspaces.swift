import KCore
import TarwinBoot

// Fixed ACPI Platform Communications Channel Table evidence (ACPI 6.5
// §14.1). A `_CPC` or `_PCT` register in the platform-communications-channel
// address space names one of these subspaces by index, so a machine whose
// performance control reaches firmware through shared memory cannot build an
// honest performance port without this table. This decoder reads only the
// PCCT's immutable evidence: the platform's interrupt capability and each
// subspace's shared-memory geometry, doorbell, acknowledgement,
// command-complete and error registers with their exact masks. Ringing a
// doorbell, writing shared memory, waiting out a nominal latency and
// interrupt ownership remain machine composition.

/// Why fixed ACPI communications-channel evidence was not usable.
public enum FixedAcpiPCCFailure: UInt8, Equatable, Sendable, Error {
  /// The PCCT header, stated length, checksum or explicit reserved field is
  /// malformed, or the table names no whole subspace entries.
  case malformed = 1
  /// A subspace entry is truncated, overlaps the table end, has a reserved
  /// type, violates its type's geometry contract, or carries a malformed
  /// register or reserved interrupt-flag bit.
  case malformedEntry = 2
  /// The caller's storage is too small for the table's subspaces. Nothing
  /// is published.
  case capacity = 3
}

/// One PCCT subspace's immutable evidence.
///
/// Fields a type does not carry are nil or zero and are documented per
/// field. All values are exact firmware evidence: no mask is applied, no
/// rate is interpreted and no shared-memory layout is assumed beyond the
/// base address and length the entry states.
public struct FixedAcpiPCCSubspace: Equatable, Sendable {
  /// The PCCT subspace type: 0 generic, 1 hardware-reduced, 2
  /// hardware-reduced type 2, 3 extended master, 4 extended slave, 5
  /// hardware-register communication.
  public let type: UInt8
  /// The entry's stated length in the table. Entries may be longer than
  /// their type's canonical form; only the canonical fields are decoded and
  /// the statement is preserved exactly.
  public let entryLength: UInt8
  /// The platform interrupt of types 1 to 4; nil for the generic type 0,
  /// whose completion is always polled, and for type 5.
  public let platformInterrupt: UInt32?
  /// The raw doorbell-flags byte of types 1 to 4: bit zero is interrupt
  /// polarity (set for active low) and bit one is interrupt mode (set for
  /// edge). Zero for types 0 and 5, which do not carry the byte. Reserved
  /// bits are validated zero before publication.
  public let interruptFlags: UInt8
  /// Base address of the subspace's shared memory region.
  public let baseAddress: UInt64
  /// Length in bytes of the shared memory region. Types 3 and 4 state a
  /// 32-bit length; the widened value is exact.
  public let byteLength: UInt64
  /// The doorbell register, written to notify the platform.
  public let doorbellRegister: FixedAcpiGenericAddress
  /// The doorbell preserve and write masks: a doorbell ring writes
  /// `(existing & preserve) | write` to the register.
  public let doorbellPreserve: UInt64
  public let doorbellWrite: UInt64
  /// The nominal latency in microseconds the platform needs for a command.
  public let nominalLatency: UInt32
  /// The maximum periodic access rate of types 0 to 4, in commands per
  /// minute; zero means no limitation. Zero for type 5, which does not carry
  /// the field.
  public let maximumAccessRate: UInt32
  /// The minimum request turnaround time in microseconds. Types 0 to 2
  /// state a 16-bit field and later types a 32-bit one; the widened value
  /// is exact.
  public let minimumTurnaroundTime: UInt32
  /// The platform-acknowledgement register of types 2 to 4; nil elsewhere.
  public let platformAckRegister: FixedAcpiGenericAddress?
  /// The acknowledgement preserve and write (type 2) or set (types 3 and
  /// 4) masks; zero when the type has no acknowledgement register.
  public let ackPreserve: UInt64
  public let ackWrite: UInt64
  /// The command-complete check register of types 3, 4 and 5; nil
  /// elsewhere. Types 3 and 4 report completion when the register's bits
  /// under `commandCompleteMask` are nonzero; type 5 reports completion when
  /// they are zero, with a zero mask meaning no completion hardware.
  public let commandCompleteRegister: FixedAcpiGenericAddress?
  public let commandCompleteMask: UInt64
  /// The command-complete update register of types 3 and 4. An initiator
  /// uses it to clear completion ownership before the doorbell; a responder
  /// uses it to restore completion after notification processing.
  public let commandUpdateRegister: FixedAcpiGenericAddress?
  public let commandUpdatePreserve: UInt64
  public let commandUpdateSet: UInt64
  /// The error-status register of types 3, 4 and 5; nil elsewhere.
  public let errorStatusRegister: FixedAcpiGenericAddress?
  public let errorStatusMask: UInt64
  /// The hardware-register communication version of type 5; nil elsewhere.
  public let hwregVersion: UInt16?

  public init(
    type: UInt8, entryLength: UInt8, platformInterrupt: UInt32?, interruptFlags: UInt8,
    baseAddress: UInt64, byteLength: UInt64, doorbellRegister: FixedAcpiGenericAddress,
    doorbellPreserve: UInt64, doorbellWrite: UInt64, nominalLatency: UInt32,
    maximumAccessRate: UInt32, minimumTurnaroundTime: UInt32,
    platformAckRegister: FixedAcpiGenericAddress?, ackPreserve: UInt64, ackWrite: UInt64,
    commandCompleteRegister: FixedAcpiGenericAddress?, commandCompleteMask: UInt64,
    commandUpdateRegister: FixedAcpiGenericAddress?, commandUpdatePreserve: UInt64,
    commandUpdateSet: UInt64, errorStatusRegister: FixedAcpiGenericAddress?,
    errorStatusMask: UInt64, hwregVersion: UInt16?
  ) {
    self.type = type
    self.entryLength = entryLength
    self.platformInterrupt = platformInterrupt
    self.interruptFlags = interruptFlags
    self.baseAddress = baseAddress
    self.byteLength = byteLength
    self.doorbellRegister = doorbellRegister
    self.doorbellPreserve = doorbellPreserve
    self.doorbellWrite = doorbellWrite
    self.nominalLatency = nominalLatency
    self.maximumAccessRate = maximumAccessRate
    self.minimumTurnaroundTime = minimumTurnaroundTime
    self.platformAckRegister = platformAckRegister
    self.ackPreserve = ackPreserve
    self.ackWrite = ackWrite
    self.commandCompleteRegister = commandCompleteRegister
    self.commandCompleteMask = commandCompleteMask
    self.commandUpdateRegister = commandUpdateRegister
    self.commandUpdatePreserve = commandUpdatePreserve
    self.commandUpdateSet = commandUpdateSet
    self.errorStatusRegister = errorStatusRegister
    self.errorStatusMask = errorStatusMask
    self.hwregVersion = hwregVersion
  }
}

/// The PCCT's validated immutable evidence.
public struct FixedAcpiPCCEvidence: Equatable, Sendable {
  /// The table revision byte.
  public let revision: UInt8
  /// PCCT flag bit zero: the platform raises its interrupt when a command
  /// completes, so a client may wait for it rather than poll. An extended
  /// slave subspace (type 4) is malformed without it.
  public let platformInterruptCapable: Bool
  /// The validated subspaces, in table order. The index in this table is
  /// the subspace number a PCC-space register address names.
  public let count: Int

  public init(revision: UInt8, platformInterruptCapable: Bool, count: Int) {
    self.revision = revision
    self.platformInterruptCapable = platformInterruptCapable
    self.count = count
  }
}

// Canonical entry lengths: header two bytes plus the type's fields, packed
// as ACPI tables are.
private func pccCanonicalLength(_ type: UInt8) -> Int? {
  switch type {
  case 0: return 62
  case 1: return 62
  case 2: return 90
  case 3, 4: return 164
  case 5: return 96
  default: return nil
  }
}

private func pccGASValid(
  _ gas: FixedAcpiGenericAddress, functionalFixedHardware: Bool
) -> Bool {
  // A communications-channel register is accessed in whole bytes inside one
  // 64-bit word. Types 1 to 4 may use functional fixed hardware as well as
  // system memory and system I/O; types 0 and 5 may not. PCI configuration
  // and platform-channel spaces do not name a register the kernel can access
  // for this purpose.
  guard gas.address != 0, gas.bitWidth != 0, gas.bitWidth % 8 == 0,
    UInt16(gas.bitWidth) + UInt16(gas.bitOffset) <= 64, gas.accessSize <= 4
  else { return false }
  return gas.space == 0 || gas.space == 1
    || (functionalFixedHardware && gas.space == 0x7f)
}

private func pccGASZero<Table: ByteSource>(_ table: Table, at offset: UInt64) -> Bool {
  var index: UInt64 = 0
  while index < 12 {
    if table.byteAt(offset + index) != 0 { return false }
    index += 1
  }
  return true
}

private func pccGAS<Table: ByteSource>(
  _ table: Table, at offset: UInt64
) -> FixedAcpiGenericAddress {
  FixedAcpiGenericAddress(
    space: table.byteAt(offset),
    bitWidth: table.byteAt(offset + 1),
    bitOffset: table.byteAt(offset + 2),
    accessSize: table.byteAt(offset + 3),
    address: little(table, at: offset + 4, bytes: 8))
}

/// Validate one subspace entry and write its immutable row. Shared by the
/// validation pass, which discards the row, and the publication pass.
private func pccEntry<Table: ByteSource>(
  _ table: Table, at offset: UInt64, interruptCapable: Bool
) -> Result<FixedAcpiPCCSubspace, FixedAcpiPCCFailure> {
  let type = table.byteAt(offset)
  let entryLength = table.byteAt(offset + 1)
  guard let canonical = pccCanonicalLength(type) else { return .failure(.malformedEntry) }
  guard Int(entryLength) >= canonical else { return .failure(.malformedEntry) }

  var at = offset + 2
  var interrupt: UInt32? = nil
  var interruptFlags: UInt8 = 0
  if type != 0, type != 5 {
    interrupt = UInt32(little(table, at: at, bytes: 4))
    interruptFlags = table.byteAt(at + 4)
    // Bit zero is polarity, bit one is mode; the rest are reserved.
    guard interruptFlags & ~0x3 == 0, table.byteAt(at + 5) == 0 else {
      return .failure(.malformedEntry)
    }
    at += 6
  } else if type == 5 {
    at += 2  // version, decoded below
  } else {
    // The generic form's six reserved bytes must be zero.
    var reserved: UInt64 = 0
    while reserved < 6 {
      guard table.byteAt(at + reserved) == 0 else { return .failure(.malformedEntry) }
      reserved += 1
    }
    at += 6
  }

  let baseAddress = little(table, at: at, bytes: 8)
  at += 8
  let byteLength: UInt64
  if type == 3 || type == 4 {
    byteLength = UInt64(little(table, at: at, bytes: 4))
    at += 4
  } else {
    byteLength = little(table, at: at, bytes: 8)
    at += 8
  }
  if type == 5 {
    // Type 5 may omit shared memory entirely; its base is ignored then.
    // Present reduced shared memory must at least hold its signature.
    guard byteLength == 0 || (byteLength >= 4 && baseAddress != 0) else {
      return .failure(.malformedEntry)
    }
  } else {
    // Types 0 to 2 have an eight-byte header and must carry communication
    // space after it; extended memory is exactly sixteen bytes of header at
    // its minimum.
    let minimum: UInt64 = type == 3 || type == 4 ? 16 : 9
    guard baseAddress != 0, byteLength >= minimum else { return .failure(.malformedEntry) }
  }

  let doorbell = pccGAS(table, at: at)
  at += 12
  let doorbellPreserve = little(table, at: at, bytes: 8)
  at += 8
  let doorbellWrite = little(table, at: at, bytes: 8)
  at += 8
  let registerMayBeFFH = type != 0 && type != 5
  let absentDoorbell = type == 4 && pccGASZero(table, at: at - 28)
  guard absentDoorbell || pccGASValid(doorbell, functionalFixedHardware: registerMayBeFFH) else {
    return .failure(.malformedEntry)
  }

  var latency: UInt32 = 0
  var accessRate: UInt32 = 0
  var turnaround: UInt32 = 0
  var ackRegister: FixedAcpiGenericAddress? = nil
  var ackPreserve: UInt64 = 0
  var ackWrite: UInt64 = 0
  var completeRegister: FixedAcpiGenericAddress? = nil
  var completeMask: UInt64 = 0
  var updateRegister: FixedAcpiGenericAddress? = nil
  var updatePreserve: UInt64 = 0
  var updateSet: UInt64 = 0
  var errorRegister: FixedAcpiGenericAddress? = nil
  var errorMask: UInt64 = 0

  if type == 5 {
    // The hardware-register form carries its command-complete and error
    // registers ahead of its timing fields, unlike the other layouts.
    let complete = pccGAS(table, at: at)
    at += 12
    guard pccGASValid(complete, functionalFixedHardware: registerMayBeFFH) else {
      return .failure(.malformedEntry)
    }
    completeRegister = complete
    completeMask = little(table, at: at, bytes: 8)
    at += 8
    let error = pccGAS(table, at: at)
    at += 12
    guard pccGASValid(error, functionalFixedHardware: registerMayBeFFH) else {
      return .failure(.malformedEntry)
    }
    errorRegister = error
    errorMask = little(table, at: at, bytes: 8)
    at += 8
    latency = UInt32(little(table, at: at, bytes: 4))
    at += 4
    turnaround = UInt32(little(table, at: at, bytes: 4))
    at += 4
  } else {
    latency = UInt32(little(table, at: at, bytes: 4))
    at += 4
    accessRate = UInt32(little(table, at: at, bytes: 4))
    at += 4
    if type == 0 || type == 1 || type == 2 {
      turnaround = UInt32(little(table, at: at, bytes: 2))
      at += 2
    } else {
      turnaround = UInt32(little(table, at: at, bytes: 4))
      at += 4
    }
    if type == 2 || type == 3 || type == 4 {
      let ackOffset = at
      let ack = pccGAS(table, at: ackOffset)
      at += 12
      let ackAbsent = type != 2 && pccGASZero(table, at: ackOffset)
      if ackAbsent {
        // Extended subspaces may omit acknowledgement for edge-triggered or
        // unused interrupts; a live level-triggered interrupt cannot be
        // cleared without it and is malformed.
        let interruptInUse = type == 4 || (type == 3 && interruptCapable)
        guard !interruptInUse || interruptFlags & 0x2 != 0 else {
          return .failure(.malformedEntry)
        }
      } else {
        guard pccGASValid(ack, functionalFixedHardware: registerMayBeFFH) else {
          return .failure(.malformedEntry)
        }
        ackRegister = ack
      }
      ackPreserve = little(table, at: at, bytes: 8)
      at += 8
      ackWrite = little(table, at: at, bytes: 8)
      at += 8
      if type == 3 || type == 4 {
        // The extended forms carry one reserved field, which must be zero.
        guard little(table, at: at, bytes: 8) == 0 else { return .failure(.malformedEntry) }
        at += 8
      }
    }
    if type == 3 || type == 4 {
      let complete = pccGAS(table, at: at)
      at += 12
      guard pccGASValid(complete, functionalFixedHardware: registerMayBeFFH) else {
        return .failure(.malformedEntry)
      }
      completeRegister = complete
      completeMask = little(table, at: at, bytes: 8)
      guard completeMask != 0 else { return .failure(.malformedEntry) }
      at += 8
      let update = pccGAS(table, at: at)
      at += 12
      guard pccGASValid(update, functionalFixedHardware: registerMayBeFFH) else {
        return .failure(.malformedEntry)
      }
      updateRegister = update
      updatePreserve = little(table, at: at, bytes: 8)
      at += 8
      updateSet = little(table, at: at, bytes: 8)
      at += 8
      let errorOffset = at
      let error = pccGAS(table, at: errorOffset)
      at += 12
      // Even though a responder's error-status field is ignored by the
      // operating system, ACPI does not make the GAS optional as it does
      // for the responder doorbell; its register shape remains validated.
      guard pccGASValid(error, functionalFixedHardware: registerMayBeFFH) else {
        return .failure(.malformedEntry)
      }
      errorRegister = error
      errorMask = little(table, at: at, bytes: 8)
      at += 8
    }
  }

  let version: UInt16? = type == 5 ? UInt16(little(table, at: offset + 2, bytes: 2)) : nil
  if type == 5, version != 1 { return .failure(.malformedEntry) }
  if type == 1, interruptFlags & 0x2 == 0 {
    // Type 1 has no acknowledgement mechanism and therefore does not
    // support a level-triggered platform interrupt.
    return .failure(.malformedEntry)
  }
  return .success(
    FixedAcpiPCCSubspace(
      type: type, entryLength: entryLength, platformInterrupt: interrupt,
      interruptFlags: interruptFlags, baseAddress: baseAddress, byteLength: byteLength,
      doorbellRegister: doorbell, doorbellPreserve: doorbellPreserve,
      doorbellWrite: doorbellWrite, nominalLatency: latency, maximumAccessRate: accessRate,
      minimumTurnaroundTime: turnaround, platformAckRegister: ackRegister,
      ackPreserve: ackPreserve, ackWrite: ackWrite,
      commandCompleteRegister: completeRegister, commandCompleteMask: completeMask,
      commandUpdateRegister: updateRegister, commandUpdatePreserve: updatePreserve,
      commandUpdateSet: updateSet, errorStatusRegister: errorRegister,
      errorStatusMask: errorMask, hwregVersion: version))
}

/// Decode the Platform Communications Channel Table into caller-pinned
/// fixed storage.
///
/// The table's signature, stated length, checksum, global reserved flag
/// bits and reserved field are validated before any entry is read. Every
/// entry is validated before the first row is published: a truncated or
/// overrunning entry, a reserved type, an entry shorter than its type's
/// canonical form, shared memory too small for its type's header, reserved
/// interrupt-flag bits, or a doorbell, acknowledgement, command-complete,
/// command-update or error register outside its type's permitted spaces,
/// with no width, a non-byte width or a field crossing 64 bits, refuses the
/// whole table and `entries` is left untouched. Types 1 to 4 permit
/// functional fixed hardware; types 0 and 5 do not. Type 5 memory may be
/// absent, type 3/4 acknowledgement may be absent where no level-triggered
/// interrupt needs it, and type 4 alone may omit its doorbell with an
/// all-zero GAS. Type 1 does not support a level-triggered interrupt because
/// type 1 has no acknowledgement mechanism. Types 3
/// and 4 carry a reserved field ACPI requires to be zero; a type 4 slave
/// subspace on a table without the platform-interrupt flag is malformed
/// because completion could never be observed.
///
/// Entries longer than their type's canonical form are accepted with their
/// exact stated length preserved: ACPI revises the table within a type only
/// by extension, and the canonical fields are unaffected. Returns the count
/// of validated subspaces, which is also the bound of the subspace index a
/// PCC-space performance register may name.
public func fixedAcpiPCCSubspaces<Table: ByteSource>(
  _ table: Table, into entries: UnsafeMutableBufferPointer<FixedAcpiPCCSubspace>
) -> Result<FixedAcpiPCCEvidence, FixedAcpiPCCFailure> {
  let size = table.byteCount()
  guard size >= 48, little(table, at: 0, bytes: 4) == 0x5443_4350 else {
    return .failure(.malformed)
  }
  let length = little(table, at: 4, bytes: 4)
  guard length >= 48, length <= size, little(table, at: 40, bytes: 8) == 0 else {
    return .failure(.malformed)
  }
  var sum: UInt8 = 0
  var byte: UInt64 = 0
  while byte < length {
    sum &+= table.byteAt(byte)
    byte += 1
  }
  guard sum == 0 else { return .failure(.malformed) }

  let flags = little(table, at: 36, bytes: 4)
  guard flags & ~UInt64(1) == 0 else { return .failure(.malformed) }
  let interruptCapable = flags & 1 != 0

  // Validation pass: no output is written until every entry is proven.
  var count = 0
  var at: UInt64 = 48
  var sawSlave = false
  while at < length {
    guard at + 2 <= length else { return .failure(.malformedEntry) }
    let entryLength = UInt64(table.byteAt(at + 1))
    guard entryLength != 0, at + entryLength <= length else {
      return .failure(.malformedEntry)
    }
    switch pccEntry(table, at: at, interruptCapable: interruptCapable) {
    case .success(let row):
      if row.type == 4 { sawSlave = true }
    case .failure(let failure):
      return .failure(failure)
    }
    count += 1
    at += entryLength
  }
  guard count > 0, count <= 256 else { return .failure(.malformed) }
  guard !sawSlave || interruptCapable else { return .failure(.malformedEntry) }
  guard count <= entries.count else { return .failure(.capacity) }

  at = 48
  var index = 0
  while index < count {
    // The validation pass proved every entry decodes, so a failure here is
    // impossible on immutable input; the loop bound comes from that pass.
    if case .success(let row) = pccEntry(table, at: at, interruptCapable: interruptCapable) {
      entries[index] = row
    }
    at += UInt64(table.byteAt(at + 1))
    index += 1
  }

  return .success(
    FixedAcpiPCCEvidence(
      revision: table.byteAt(8), platformInterruptCapable: interruptCapable, count: count))
}
