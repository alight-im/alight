// Synchronous PCI configuration-space and MSI-X table-memory implementations
// of the MSI/MSI-X platform primitives. The sequencers in MsiProgramming and
// MsiXProgramming own ordering; these adapters own only exact register access
// and readback evidence. They allocate nothing, sleep nothing and never treat
// a non-completing configuration or BAR transaction as a zero or all-ones
// value.

/// Mediated dword access to one PCI function's configuration space.
///
/// Implementations are the same serialized, synchronous configuration access
/// used by power and reset control: offsets are byte offsets in the function's
/// configuration space, reads return nil when the transaction does not
/// complete or completion is uncertain, and writes return true only when the
/// write transaction is known complete. The adapter serializes every
/// read-modify-write through the caller; implementations must already exclude
/// hot-plug enumeration, power/reset programming and driver configuration
/// writes from the same function.
public protocol PciMsiConfigAccess: ~Copyable {
  /// Read one naturally aligned dword. Nil is non-completion or uncertainty,
  /// never a hardware value.
  mutating func read32(_ offset: UInt32) -> UInt32?
  /// Write one naturally aligned dword. False is non-completion or
  /// uncertainty; the caller retries the same idempotent step.
  mutating func write32(_ offset: UInt32, _ value: UInt32) -> Bool
}

/// Read one naturally aligned word through its containing dword. PCI
/// configuration accesses in this kernel are dword mediated, so a word is
/// exact when the dword transaction is exact.
@inline(__always)
private func readMsiWord<Access: PciMsiConfigAccess & ~Copyable>(
  _ access: inout Access, _ offset: UInt32
) -> UInt16? {
  guard offset & 1 == 0 else { return nil }
  guard let dword = access.read32(offset & ~UInt32(3)) else { return nil }
  return UInt16(truncatingIfNeeded: dword >> ((offset & 2) * 8))
}

/// Write one naturally aligned word by read-modify-write of its containing
/// dword and prove the exact word by readback. False leaves uncertainty with
/// the caller; because every step here is idempotent, retrying the same
/// write is safe whether or not the last write transaction completed.
@inline(__always)
private func writeMsiWord<Access: PciMsiConfigAccess & ~Copyable>(
  _ access: inout Access, _ offset: UInt32, _ value: UInt16
) -> Bool {
  guard offset & 1 == 0 else { return false }
  let aligned = offset & ~UInt32(3)
  let shift = (offset & 2) * 8
  guard let old = access.read32(aligned) else { return false }
  let mask = UInt32(0xffff) << shift
  let merged = (old & ~mask) | (UInt32(value) << shift)
  guard access.write32(aligned, merged), let readback = readMsiWord(&access, offset)
  else { return false }
  return readback == value
}


/// Exact dword access to a trusted device-memory mapping, addressed by
/// physical machine address as the platform names it.
/// Implementations perform volatile device-memory accesses. A write answer
/// of true means the platform's completion rule has been satisfied — for a
/// posted ECAM or BAR write that normally includes the synchronization the
/// machine requires, not merely that a store instruction retired.
public protocol PciMsiPhysicalMemory: ~Copyable {
  /// Read one naturally aligned dword. Nil is non-completion or uncertainty.
  mutating func readDword(at address: UInt64) -> UInt32?
  /// Write one naturally aligned dword. False is non-completion or
  /// uncertainty; callers retry the same idempotent write.
  mutating func writeDword(at address: UInt64, _ value: UInt32) -> Bool
}

/// Mediated configuration access of one PCI function through the immutable
/// ECAM window firmware selected for its segment and bus range.
///
/// The type binds one exact bus/device/function at construction and accepts
/// only naturally aligned dword offsets below 4,096. It performs no search:
/// every access is one ECAM address calculation plus the memory endpoint's
/// single transaction. The endpoint's mapping must be device/uncached and
/// cover the complete window, as `firmwareEcam`'s contract already requires.
public struct EcamMsiConfigAccess<Memory: PciMsiPhysicalMemory & ~Copyable>:
  PciMsiConfigAccess, ~Copyable
{
  public let ecam: FirmwareEcam
  public let bus: UInt32
  public let device: UInt32
  public let function: UInt32
  public var memory: Memory

  /// Nil when the function is outside `ecam`'s bus/device/function encoding.
  public init?(
    ecam: FirmwareEcam, bus: UInt32, device: UInt32, function: UInt32,
    memory: consuming Memory
  ) {
    guard ecam.address(
      bus: bus, device: device, function: function, register: 0, width: 4) != nil
    else { return nil }
    self.ecam = ecam
    self.bus = bus
    self.device = device
    self.function = function
    self.memory = memory
  }

  @inline(__always)
  private func address(_ offset: UInt32) -> UInt64? {
    ecam.address(
      bus: bus, device: device, function: function, register: offset, width: 4)
  }

  /// Read one aligned configuration dword. An ECAM completion of all ones
  /// is preserved as a value here: this layer cannot distinguish absence
  /// from a real all-ones register, while enumeration and capability use
  /// already apply the appropriate absence rule. Transaction uncertainty is
  /// nil.
  public mutating func read32(_ offset: UInt32) -> UInt32? {
    guard let address = address(offset) else { return nil }
    return memory.readDword(at: address)
  }

  /// Write one aligned configuration dword. True is the memory endpoint's
  /// completed-transaction evidence, not merely a retired store.
  public mutating func write32(_ offset: UInt32, _ value: UInt32) -> Bool {
    guard let address = address(offset) else { return false }
    return memory.writeDword(at: address, value)
  }
}

/// Mediated MSI-X table access through a trusted mapping of one memory BAR.
/// Offsets are BAR-relative as `PciMsiXTableAccess` requires; this object
/// bounds them to the BAR extent before adding the trusted base, so driver
/// or malformed geometry arithmetic cannot wrap into another device.
public struct BarMsiXTableAccess<Memory: PciMsiPhysicalMemory & ~Copyable>:
  PciMsiXTableAccess, ~Copyable
{
  public let barBase: UInt64
  public let barBytes: UInt64
  public var memory: Memory

  /// Nil when the base is not dword aligned, the extent is empty or its end
  /// wraps the machine address space.
  public init?(barBase: UInt64, barBytes: UInt64, memory: consuming Memory) {
    guard barBase & 3 == 0, barBytes >= 4, barBytes <= UInt64.max - barBase else { return nil }
    self.barBase = barBase
    self.barBytes = barBytes
    self.memory = memory
  }

  @inline(__always)
  private func address(_ offset: UInt64) -> UInt64? {
    guard offset & 3 == 0, offset <= barBytes, 4 <= barBytes - offset else { return nil }
    let (address, overflow) = barBase.addingReportingOverflow(offset)
    return overflow ? nil : address
  }

  /// Read one volatile BAR dword.
  public mutating func read32(_ offset: UInt64) -> UInt32? {
    guard let address = address(offset) else { return nil }
    return memory.readDword(at: address)
  }

  /// Write one volatile BAR dword with completion evidence supplied by the
  /// memory endpoint.
  public mutating func write32(_ offset: UInt64, _ value: UInt32) -> Bool {
    guard let address = address(offset) else { return false }
    return memory.writeDword(at: address, value)
  }
}

/// MSI configuration primitive implementation over a mediated PCI
/// configuration dword access. This type deliberately does not interpret the
/// message address or data: interrupt-remapping owns their meaning. It also
/// does not decide when delivery may be enabled; `MsiVectorProgramming` and
/// `MsiVectorActivation` supply that ordering.
public struct PciMsiConfigPlatform<Access: PciMsiConfigAccess & ~Copyable>:
  MsiConfigPlatform, ~Copyable
{
  public var access: Access

  public init(access: consuming Access) {
    self.access = access
  }

  @inline(__always)
  private mutating func control(_ capability: MsiCapability) -> UInt16? {
    readMsiWord(&access, capability.controlOffset)
  }

  @inline(__always)
  private mutating func writeControl(
    _ capability: MsiCapability, _ value: UInt16
  ) -> Bool {
    writeMsiWord(&access, capability.controlOffset, value)
  }

  /// Clear MSI enable while preserving every other writable architected bit.
  /// True only after the cleared enable bit reads back. Read-only capability
  /// bits are preserved by the read-modify-write rather than being invented.
  public mutating func disableMsi(capability: MsiCapability) -> Bool {
    guard let old = control(capability) else { return false }
    if old & 1 != 0 {
      guard writeControl(capability, old & ~UInt16(1)) else { return false }
    }
    guard let readback = control(capability) else { return false }
    return readback & 1 == 0
  }

  /// Replace the complete message address while MSI is disabled. A 64-bit
  /// capability writes high then low: either half may be retried after an
  /// uncertain transaction, and no partial value can deliver because the
  /// sequencer never enables MSI until the separate whole-message
  /// verification has passed.
  public mutating func writeMessageAddress(
    capability: MsiCapability, assignment: MsiVectorAssignment
  ) -> Bool {
    if !capability.uses64BitAddress, assignment.messageAddress > UInt64(UInt32.max) {
      return false
    }
    if capability.uses64BitAddress, let highOffset = capability.messageAddressHighOffset {
      guard access.write32(
        highOffset, UInt32(truncatingIfNeeded: assignment.messageAddress >> 32))
      else { return false }
    }
    return access.write32(
      capability.messageAddressLowOffset,
      UInt32(truncatingIfNeeded: assignment.messageAddress))
  }

  /// Replace the base message-data word while MSI is disabled. The low vector
  /// selection bits are part of the assignment and therefore of readback;
  /// hardware may own them only after delivery is enabled.
  public mutating func writeMessageData(
    capability: MsiCapability, assignment: MsiVectorAssignment
  ) -> Bool {
    writeMsiWord(&access, capability.messageDataOffset, assignment.messageData)
  }

  /// Program the exact power-of-two multiple-message count while keeping MSI
  /// disabled. Static capability bits are preserved from hardware; the count
  /// must read back exactly before true.
  public mutating func writeMultipleMessageCount(
    capability: MsiCapability, assignment: MsiVectorAssignment
  ) -> Bool {
    guard let old = control(capability) else { return false }
    let exponent = assignment.multipleMessageExponent << 4
    let value = (old & ~(UInt16(1) | UInt16(7) << 4)) | exponent
    guard writeControl(capability, value), let readback = control(capability)
    else { return false }
    return readback & 1 == 0 && (readback >> 4) & 7 == assignment.multipleMessageExponent
  }

  /// Prove the complete message and the exact programmed count. This is a
  /// read-only comparison: any uncertainty or mismatch is false and the
  /// sequencer retries rather than treating a stale enable-time value as
  /// evidence.
  public mutating func verifyMessage(
    capability: MsiCapability, assignment: MsiVectorAssignment
  ) -> Bool {
    guard let low = access.read32(capability.messageAddressLowOffset),
      low == UInt32(truncatingIfNeeded: assignment.messageAddress)
    else { return false }
    if capability.uses64BitAddress {
      guard let highOffset = capability.messageAddressHighOffset,
        let high = access.read32(highOffset),
        high == UInt32(truncatingIfNeeded: assignment.messageAddress >> 32)
      else { return false }
    } else if assignment.messageAddress > UInt64(UInt32.max) {
      return false
    }
    guard let data = readMsiWord(&access, capability.messageDataOffset),
      data == assignment.messageData,
      let control = control(capability),
      (control >> 4) & 7 == assignment.multipleMessageExponent
    else { return false }
    return true
  }

  /// Set every per-vector mask bit belonging to the exact allocation without
  /// disturbing masked vectors outside the batch. A mask read-modify-write is
  /// idempotent, and true requires every allocation bit to read back set.
  public mutating func maskAllocatedVectors(
    capability: MsiCapability, assignment: MsiVectorAssignment
  ) -> Bool {
    guard capability.perVectorMasking, let maskOffset = capability.maskOffset,
      let old = access.read32(maskOffset)
    else { return false }
    let wanted = old | assignment.allocationMask
    if wanted != old {
      guard access.write32(maskOffset, wanted) else { return false }
    }
    guard let readback = access.read32(maskOffset) else { return false }
    return readback & assignment.allocationMask == assignment.allocationMask
  }

  /// Set MSI enable only while the exact count is present. Readback must show
  /// both enable and that count; preserving static capability bits avoids
  /// depending on whether hardware ignores writes to those read-only fields.
  public mutating func enableMsi(
    capability: MsiCapability, assignment: MsiVectorAssignment
  ) -> Bool {
    guard let old = control(capability) else { return false }
    let countBits = assignment.multipleMessageExponent << 4
    let value = (old & ~(UInt16(7) << 4)) | countBits | 1
    if old & 1 == 0 || (old >> 4) & 7 != assignment.multipleMessageExponent {
      guard writeControl(capability, value) else { return false }
    }
    guard let readback = control(capability) else { return false }
    return readback & 1 != 0 && (readback >> 4) & 7 == assignment.multipleMessageExponent
  }

  /// Verify the exact base message and clear one allocation vector's mask
  /// bit. An already clear exact vector is successful idempotent evidence.
  /// Other mask bits are left exactly as they were: masking state of vectors
  /// outside this allocation is not owned by the activation.
  public mutating func unmaskVector(
    capability: MsiCapability, assignment: MsiVectorAssignment, vector: UInt16
  ) -> Bool {
    guard vector < assignment.count, capability.perVectorMasking,
      let maskOffset = capability.maskOffset,
      verifyMessage(capability: capability, assignment: assignment),
      let old = access.read32(maskOffset)
    else { return false }
    let bit = UInt32(1) << UInt32(vector)
    if old & bit != 0 {
      guard access.write32(maskOffset, old & ~bit) else { return false }
    }
    guard let readback = access.read32(maskOffset) else { return false }
    return readback & bit == 0
  }
}

/// Mediated dword access to one memory BAR or to the portion of it that
/// holds MSI-X structures. Offsets are BAR-relative byte offsets. The kernel
/// mapping is device memory: implementations perform exactly one volatile
/// naturally aligned dword access for each call and use nil/false for
/// non-completion or uncertainty.
public protocol PciMsiXTableAccess: ~Copyable {
  /// Read one naturally aligned dword at a BAR-relative byte offset.
  mutating func read32(_ offset: UInt64) -> UInt32?
  /// Write one naturally aligned dword at a BAR-relative byte offset.
  mutating func write32(_ offset: UInt64, _ value: UInt32) -> Bool
}

/// MSI-X platform primitives over mediated function configuration space and
/// the trusted kernel mapping of the function's MSI-X BAR. All table offsets
/// are taken from the validated capability geometry rather than from a
/// driver, and each entry's control word is written last so an uncertain
/// partial entry remains masked.
public struct PciMsiXTablePlatform<
  Config: PciMsiConfigAccess & ~Copyable,
  Table: PciMsiXTableAccess & ~Copyable
>: MsiXTablePlatform, ~Copyable {
  /// The capability whose message-control word this platform programs.
  public let capabilityOffset: UInt32
  public var config: Config
  public var tableMemory: Table

  /// `capabilityOffset` is the byte offset of the MSI-X capability in the
  /// same configuration space `config` mediates. The caller obtains it from
  /// trusted enumeration, never from a driver.
  public init(
    capabilityOffset: UInt32, config: consuming Config, tableMemory: consuming Table
  ) {
    self.capabilityOffset = capabilityOffset
    self.config = config
    self.tableMemory = tableMemory
  }

  private var controlOffset: UInt32 { capabilityOffset + 2 }

  @inline(__always)
  private mutating func control() -> UInt16? {
    readMsiWord(&config, controlOffset)
  }

  @inline(__always)
  private mutating func writeControl(_ value: UInt16) -> Bool {
    writeMsiWord(&config, controlOffset, value)
  }

  /// Set the architected function mask while preserving enable and the
  /// read-only table-size bits. The bit must read back set before true.
  public mutating func setFunctionMask() -> Bool {
    guard let old = control() else { return false }
    if old & 0x4000 == 0 {
      guard writeControl(old | 0x4000) else { return false }
    }
    guard let readback = control() else { return false }
    return readback & 0x4000 != 0
  }

  /// Enable MSI-X and clear the function mask as one read-modify-write.
  /// Static table-size bits are preserved and the exact resulting dynamic
  /// bits must read back before true.
  public mutating func enableAndClearFunctionMask() -> Bool {
    guard let old = control() else { return false }
    let wanted = (old | 0x8000) & ~UInt16(0x4000)
    if old & 0xc000 != 0x8000 {
      guard writeControl(wanted) else { return false }
    }
    guard let readback = control() else { return false }
    return readback & 0xc000 == 0x8000
  }

  @inline(__always)
  private func entryOffset(
    table: MsiXBarStructure, vector: UInt16
  ) -> UInt64? {
    guard vector < 2048 else { return nil }
    let relative = UInt64(vector) &* 16
    let (offset, overflow) = table.offset.addingReportingOverflow(relative)
    guard !overflow, table.bytes >= 16, relative <= table.bytes - 16 else { return nil }
    return offset
  }

  @inline(__always)
  private mutating func writeEntryWord(
    _ base: UInt64, _ index: UInt64, _ value: UInt32
  ) -> Bool {
    tableMemory.write32(base + index * 4, value)
  }

  @inline(__always)
  private mutating func readEntryWord(_ base: UInt64, _ index: UInt64) -> UInt32? {
    tableMemory.read32(base + index * 4)
  }

  /// Write one entry's three message words and then its masked control word.
  /// A false answer can mean any prefix completed; retrying writes the same
  /// values, and because control is last no partial message is deliverable.
  public mutating func writeMaskedEntry(
    table: MsiXBarStructure, assignment: MsiXVectorAssignment
  ) -> Bool {
    guard let base = entryOffset(table: table, vector: assignment.vector) else { return false }
    let words = assignment.maskedEntryWords
    guard writeEntryWord(base, 0, words.0),
      writeEntryWord(base, 1, words.1),
      writeEntryWord(base, 2, words.2),
      writeEntryWord(base, 3, words.3)
    else { return false }
    return true
  }

  /// Read back all four words and require the exact assigned message with
  /// the architected masked-control value. Reserved control bits are not
  /// tolerated because the activation sequence owns the whole control word.
  public mutating func verifyMaskedEntry(
    table: MsiXBarStructure, assignment: MsiXVectorAssignment
  ) -> Bool {
    guard let base = entryOffset(table: table, vector: assignment.vector) else { return false }
    let words = assignment.maskedEntryWords
    guard readEntryWord(base, 0) == words.0,
      readEntryWord(base, 1) == words.1,
      readEntryWord(base, 2) == words.2,
      readEntryWord(base, 3) == words.3
    else { return false }
    return true
  }

  /// Mask one entry while leaving its message words intact. True requires
  /// the mask bit to read back set; other control bits are preserved because
  /// the architected control word currently has no other defined writable
  /// state.
  public mutating func maskEntry(table: MsiXBarStructure, vector: UInt16) -> Bool {
    guard let base = entryOffset(table: table, vector: vector),
      let old = readEntryWord(base, 3)
    else { return false }
    if old & 1 == 0 {
      guard writeEntryWord(base, 3, old | 1) else { return false }
    }
    guard let readback = readEntryWord(base, 3) else { return false }
    return readback & 1 != 0
  }

  /// Verify the complete entry and unmask it atomically with respect to the
  /// platform serialization. An already unmasked exact entry is a successful
  /// retry; any substituted message or reserved control state is false rather
  /// than being repaired in place.
  public mutating func unmaskEntry(
    table: MsiXBarStructure, assignment: MsiXVectorAssignment
  ) -> Bool {
    guard let base = entryOffset(table: table, vector: assignment.vector) else { return false }
    let words = assignment.maskedEntryWords
    guard readEntryWord(base, 0) == words.0,
      readEntryWord(base, 1) == words.1,
      readEntryWord(base, 2) == words.2,
      let control = readEntryWord(base, 3)
    else { return false }
    switch control {
    case 0:
      return true
    case 1:
      guard writeEntryWord(base, 3, 0) else { return false }
      return readEntryWord(base, 3) == 0
    default:
      return false
    }
  }
}
