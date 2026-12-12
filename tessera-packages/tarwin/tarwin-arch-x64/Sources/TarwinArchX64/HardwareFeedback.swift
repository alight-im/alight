/// Intel Hardware Feedback Interface (HFI) and logical-processor Thread
/// Director machine control (Tarwin §26.4). The architecture owns exact
/// CPUID geometry, the package-scoped asynchronous table writer contract,
/// bounded update-drain evidence and the logical processor's classification
/// enable. It does not choose scheduler classes, allocate the feedback table,
/// interpret performance/energy hints or serialize package composition: those
/// are power and scheduler composition inputs.
///
/// HFI is a memory-writing machine mechanism. Operations therefore order the
/// two ownership registers instead of treating them as independent bitfields:
/// a table cannot be installed or replaced while the writer is enabled, the
/// writer cannot be enabled before a valid table is visible, and table removal
/// is a separate exact-zero publication after composition has drained already
/// accepted updates.

/// MSRs owned or observed by the hardware-feedback architecture.
public enum X64HardwareFeedbackMSR {
  /// IA32_PACKAGE_THERM_STATUS, including the HFI update acknowledgement.
  public static let packageThermalStatus: UInt32 = 0x1b1
  /// IA32_HW_FEEDBACK_PTR, the package HFI table physical pointer.
  public static let hardwareFeedbackPointer: UInt32 = 0x17d0
  /// IA32_HW_FEEDBACK_CONFIG, the package HFI writer enable.
  public static let hardwareFeedbackConfiguration: UInt32 = 0x17d1
  /// IA32_THREAD_FEEDBACK_CHAR, the logical processor's run-time Thread
  /// Director classification feedback.
  public static let threadFeedbackCharacteristics: UInt32 = 0x17d2
  /// IA32_HW_FEEDBACK_THREAD_CONFIG, the logical-processor Thread Director
  /// enable whose clear operation also clears accumulated execution history.
  public static let threadDirectorConfiguration: UInt32 = 0x17d4
}

/// CPU-local or package-scoped MSR access for hardware-feedback operations.
/// The live implementation is owned by kernel composition and is never exposed
/// to a process; package operations must execute on a processor of the package
/// whose HFI instance they control.
public protocol X64HardwareFeedbackRegisters: X64ThermalStatusRegisters {
  @_semantics("tarwin.context.any")
  mutating func readMSR(_ number: UInt32) -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeMSR(_ number: UInt32, _ value: UInt64)
}

/// CPUID.06H:EAX evidence for the two hardware-feedback mechanisms. HFI and
/// Thread Director enumerate independently: a machine may have either, both
/// or neither.
public struct X64HardwareFeedbackFeatures: Equatable, Sendable {
  /// CPUID.06H:EAX bit 19: the package Hardware Feedback Interface.
  public let hardwareFeedbackInterface: Bool
  /// CPUID.06H:EAX bit 23: logical-processor Intel Thread Director.
  public let threadDirector: Bool

  @_semantics("tarwin.context.any")
  public init(hardwareFeedbackInterface: Bool, threadDirector: Bool) {
    self.hardwareFeedbackInterface = hardwareFeedbackInterface
    self.threadDirector = threadDirector
  }

  /// Decode exactly the architectural feature bits. Other leaf-six bits are
  /// frequency, thermal or unrelated machine evidence and are not consumed.
  @_semantics("tarwin.context.any")
  public init(leaf6EAX: UInt32) {
    hardwareFeedbackInterface = leaf6EAX & (1 << 19) != 0
    threadDirector = leaf6EAX & (1 << 23) != 0
  }

  /// A machine-wide mechanism exists only if every logical processor reports
  /// it. A package table additionally remains package-scoped composition even
  /// when this CPU-local evidence is uniform.
  @_semantics("tarwin.context.any")
  public func machineWide(with other: Self) -> Self {
    Self(
      hardwareFeedbackInterface:
        hardwareFeedbackInterface && other.hardwareFeedbackInterface,
      threadDirector: threadDirector && other.threadDirector)
  }
}

/// One currently architecturally defined HFI capability column.
public enum X64HardwareFeedbackCapability: UInt8, Equatable, Sendable {
  case performance = 0
  case energyEfficiency = 1
}

/// Exact CPUID.06H geometry for the calling processor's HFI or Intel Thread
/// Director table row. The table's memory format is architectural evidence,
/// not an allocation or scheduling policy. EDX capability bits above energy
/// efficiency are reserved in the architecture Tarwin implements; nonzero
/// reserved machine evidence is malformed rather than silently ignored
/// because it changes the table width.
public struct X64HardwareFeedbackTableGeometry: Equatable, Sendable {
  public let performance: Bool
  public let energyEfficiency: Bool
  /// Number of Intel Thread Director classes. HFI is architecturally the
  /// single-class form; CPUID.06H:ECX[15:8] supplies the multi-class count.
  public let classCount: UInt8
  /// Number of complete 4 KiB pages in the package table, one through 16.
  public let tablePages: UInt8
  /// The calling logical processor's architectural row index.
  public let rowIndex: UInt16

  /// Decode CPUID.06H:EDX exactly, with ECX[15:8] when Thread Director is
  /// present. Nil means the architecturally paired performance/efficiency
  /// capabilities are not both reported, a reserved EDX bit is nonzero,
  /// Thread Director enumerates zero classes, or the reported row cannot fit
  /// in the reported table under the architectural row stride.
  ///
  /// ECX bits outside 15...8 are not validated here: that CPUID register also
  /// carries unrelated architectural power-management evidence. The table
  /// class count is exactly the ECX[15:8] field.
  @_semantics("tarwin.context.any")
  public init?(leaf6EDX: UInt32, leaf6ECX: UInt32 = 0, threadDirector: Bool = false) {
    // EDX bits zero through seven are the capability byte; bits 11...8 are
    // the zero-based page count; bits 15...12 are reserved; bits 31...16 are
    // the logical processor's row index. The architecture states that
    // performance and energy-efficiency reporting are always set together.
    guard leaf6EDX & 0xf000 == 0, leaf6EDX & 0xfc == 0 else { return nil }
    guard leaf6EDX & 3 == 3 else { return nil }
    performance = true
    energyEfficiency = true

    if threadDirector {
      let enumeratedClasses = (leaf6ECX >> 8) & 0xff
      guard enumeratedClasses != 0 else { return nil }
      classCount = UInt8(enumeratedClasses)
    } else {
      classCount = 1
    }

    tablePages = UInt8(((leaf6EDX >> 8) & 0xf) + 1)
    rowIndex = UInt16(leaf6EDX >> 16)
    guard UInt64(rowIndex) * rowStride + rowStride + dataOffset <= tableBytes else {
      return nil
    }
  }

  /// Number of architecturally implemented capability columns per class.
  /// EDX bits zero and one are the only capabilities currently architecturally
  /// defined and are always enumerated together.
  @_semantics("tarwin.context.any")
  public var capabilityCount: UInt64 { 2 }

  /// Bytes in the table allocation.
  @_semantics("tarwin.context.any")
  public var tableBytes: UInt64 { UInt64(tablePages) << 12 }

  /// Bytes occupied by all class/capability pairs before eight-byte rounding.
  @_semantics("tarwin.context.any")
  public var classCapabilityBytes: UInt64 { capabilityCount * UInt64(classCount) }

  /// Bytes in the change-indication array after the eight-byte timestamp.
  /// The architectural formula rounds class-count times capability-count up
  /// to a whole eight-byte unit.
  @_semantics("tarwin.context.any")
  public var headerBytes: UInt64 { (classCapabilityBytes + 7) / 8 * 8 }

  /// Bytes in one logical-processor row, rounded by the same rule.
  @_semantics("tarwin.context.any")
  public var rowStride: UInt64 { (classCapabilityBytes + 7) / 8 * 8 }

  /// Absolute byte offset of the update timestamp in the table.
  @_semantics("tarwin.context.any")
  public var timestampOffset: UInt64 { 0 }

  /// Absolute byte offset of the class/capability change-indication array.
  @_semantics("tarwin.context.any")
  public var headerOffset: UInt64 { 8 }

  /// Absolute byte offset of the first logical-processor row.
  @_semantics("tarwin.context.any")
  public var dataOffset: UInt64 { headerOffset + headerBytes }

  /// The column number of `capability` within one class. Both architecturally
  /// defined capabilities are present whenever this geometry exists.
  @_semantics("tarwin.context.any")
  public func column(of capability: X64HardwareFeedbackCapability) -> UInt64 {
    capability.rawValue == 0 ? 0 : 1
  }

  /// Absolute byte offset of `capability` in `classIndex` of the calling
  /// processor's row. Nil means the class is outside the enumerated shape.
  @_semantics("tarwin.context.any")
  public func rowOffset(
    of capability: X64HardwareFeedbackCapability,
    inClass classIndex: UInt8 = 0
  ) -> UInt64? {
    guard classIndex < classCount else { return nil }
    return dataOffset + UInt64(rowIndex) * rowStride
      + UInt64(classIndex) * capabilityCount + column(of: capability)
  }

  /// Absolute byte offset of `capability`'s hardware-updated indication for
  /// `classIndex` in the table header. Nil means the class is outside the
  /// enumerated shape.
  @_semantics("tarwin.context.any")
  public func headerOffset(
    of capability: X64HardwareFeedbackCapability,
    inClass classIndex: UInt8 = 0
  ) -> UInt64? {
    guard classIndex < classCount else { return nil }
    return headerOffset + UInt64(classIndex) * capabilityCount + column(of: capability)
  }
}

/// Exact IA32_HW_FEEDBACK_PTR state. Bit zero is the table-valid control;
/// bits eleven through one must be zero because a valid table is 4 KiB
/// aligned. The architectural physical-address width is machine evidence
/// owned by memory composition, so this type validates only the table's
/// architectural alignment and exact pointer image.
public struct X64HardwareFeedbackTablePointer: Equatable, Sendable {
  public let valid: Bool
  /// The exact 4 KiB-aligned physical base carried in the pointer image.
  public let physicalAddress: UInt64

  @_semantics("tarwin.context.any")
  public init?(valid: Bool, physicalAddress: UInt64) {
    guard physicalAddress & 0xfff == 0 else { return nil }
    self.valid = valid
    self.physicalAddress = physicalAddress
  }

  /// Decode one MSR image. Nil means low reserved bits are nonzero or the
  /// physical base is not page aligned. Upper physical-address width remains
  /// separate machine evidence.
  @_semantics("tarwin.context.any")
  public init?(msr: UInt64) {
    guard msr & 0xffe == 0 else { return nil }
    self.init(valid: msr & 1 != 0, physicalAddress: msr & ~UInt64(0xfff))
  }

  @_semantics("tarwin.context.any")
  public var encoded: UInt64 {
    physicalAddress | (valid ? 1 : 0)
  }
}

/// Exactly how a package HFI table publication ended.
public enum X64HardwareFeedbackTableWriteOutcome: Equatable, Sendable {
  case written
  case unavailable
  case writerNotDisabled
  case publicationFailed
}

/// Publish the package HFI table pointer on the calling package. The writer
/// must be disabled first: replacing a physical table while hardware can
/// update it would make memory ownership ambiguous. The write and readback
/// proof are exact because bits eleven through one are reserved.
@_semantics("tarwin.context.any")
public func x64WriteHardwareFeedbackTablePointer<R: X64HardwareFeedbackRegisters>(
  _ pointer: X64HardwareFeedbackTablePointer,
  features: X64HardwareFeedbackFeatures,
  registers: inout R
) -> X64HardwareFeedbackTableWriteOutcome {
  guard features.hardwareFeedbackInterface else { return .unavailable }
  guard registers.readMSR(X64HardwareFeedbackMSR.hardwareFeedbackConfiguration) == 0
  else { return .writerNotDisabled }
  let msr = X64HardwareFeedbackMSR.hardwareFeedbackPointer
  registers.writeMSR(msr, pointer.encoded)
  return registers.readMSR(msr) == pointer.encoded ? .written : .publicationFailed
}

/// Read the exact package table pointer after positive HFI CPUID evidence.
/// Nil means unavailable or malformed machine state.
@_semantics("tarwin.context.any")
public func x64ReadHardwareFeedbackTablePointer<R: X64HardwareFeedbackRegisters>(
  features: X64HardwareFeedbackFeatures,
  registers: inout R
) -> X64HardwareFeedbackTablePointer? {
  guard features.hardwareFeedbackInterface else { return nil }
  return X64HardwareFeedbackTablePointer(
    msr: registers.readMSR(X64HardwareFeedbackMSR.hardwareFeedbackPointer))
}

/// Exact IA32_HW_FEEDBACK_CONFIG state. Bit zero enables the HFI table
/// writer; bit one additionally selects Intel Thread Director multi-class
/// operation. Bit one without bit zero is architecturally invalid and is
/// quietly ignored by hardware, so this control cannot represent it. All
/// upper bits are reserved zero.
public struct X64HardwareFeedbackWriterControl: Equatable, Sendable {
  public let hardwareFeedbackInterface: Bool
  public let threadDirector: Bool

  public static let disabled = Self(uncheckedHardwareFeedbackInterface: false, threadDirector: false)
  public static let hardwareFeedback = Self(uncheckedHardwareFeedbackInterface: true, threadDirector: false)
  public static let hardwareFeedbackAndThreadDirector = Self(
    uncheckedHardwareFeedbackInterface: true, threadDirector: true)

  private init(uncheckedHardwareFeedbackInterface: Bool, threadDirector: Bool) {
    hardwareFeedbackInterface = uncheckedHardwareFeedbackInterface
    self.threadDirector = threadDirector
  }

  /// Construct one of the three architecturally valid states. Nil is the
  /// invalid bit-one-without-bit-zero combination; it is never normalized to
  /// disabled because that would erase the caller's exact control mistake.
  @_semantics("tarwin.context.any")
  public init?(hardwareFeedbackInterface: Bool, threadDirector: Bool) {
    guard hardwareFeedbackInterface || !threadDirector else { return nil }
    self.init(
      uncheckedHardwareFeedbackInterface: hardwareFeedbackInterface,
      threadDirector: threadDirector)
  }

  /// Decode the architecturally valid package writer states exactly. Nil
  /// means reserved state is nonzero or bit one is set without bit zero.
  @_semantics("tarwin.context.any")
  public init?(msr: UInt64) {
    guard msr & ~UInt64(3) == 0 else { return nil }
    switch msr {
    case 0:
      self = .disabled
    case 1:
      self = .hardwareFeedback
    case 3:
      self = .hardwareFeedbackAndThreadDirector
    default:
      return nil
    }
  }

  @_semantics("tarwin.context.any")
  public var encoded: UInt64 {
    (hardwareFeedbackInterface ? 1 : 0) | (threadDirector ? 2 : 0)
  }

  @_semantics("tarwin.context.any")
  public var isActive: Bool { encoded != 0 }
}

/// Exactly how a package HFI writer configuration publication ended.
public enum X64HardwareFeedbackWriterOutcome: Equatable, Sendable {
  case written
  case unavailable
  case tableUnavailable
  case publicationFailed
}

/// Publish the package HFI/Thread Director writer state exactly. Enablement
/// is fail-closed: the architectural table-valid bit must already be visible,
/// preventing an enabled writer with no owned memory. Thread Director
/// publication additionally requires CPUID leaf six EAX bit 23. Hardware
/// implements the architectural state-transition table, including transitions
/// that are deliberately no-ops; readback therefore proves the final complete
/// MSR image rather than assuming every requested transition is effective.
@_semantics("tarwin.context.any")
public func x64WriteHardwareFeedbackWriter<R: X64HardwareFeedbackRegisters>(
  _ control: X64HardwareFeedbackWriterControl,
  features: X64HardwareFeedbackFeatures,
  registers: inout R
) -> X64HardwareFeedbackWriterOutcome {
  guard features.hardwareFeedbackInterface else { return .unavailable }
  guard !control.threadDirector || features.threadDirector else { return .unavailable }
  if control.isActive {
    guard let pointer = x64ReadHardwareFeedbackTablePointer(
      features: features, registers: &registers), pointer.valid
    else { return .tableUnavailable }
  }
  let msr = X64HardwareFeedbackMSR.hardwareFeedbackConfiguration
  registers.writeMSR(msr, control.encoded)
  return registers.readMSR(msr) == control.encoded ? .written : .publicationFailed
}

/// Read the package HFI/Thread Director writer state. Nil means unavailable,
/// malformed nonzero reserved configuration state, or the architecturally
/// invalid bit-one-only image.
@_semantics("tarwin.context.any")
public func x64ReadHardwareFeedbackWriter<R: X64HardwareFeedbackRegisters>(
  features: X64HardwareFeedbackFeatures,
  registers: inout R
) -> X64HardwareFeedbackWriterControl? {
  guard features.hardwareFeedbackInterface else { return nil }
  return X64HardwareFeedbackWriterControl(
    msr: registers.readMSR(X64HardwareFeedbackMSR.hardwareFeedbackConfiguration))
}

/// Read the sticky HFI/Thread Director table-update indication,
/// IA32_PACKAGE_THERM_STATUS bit 26. Nil means HFI is unavailable. Other bits
/// in the thermal-status MSR are independent thermal ownership and are never
/// interpreted here.
@_semantics("tarwin.context.any")
public func x64ReadHardwareFeedbackUpdatePending<R: X64HardwareFeedbackRegisters>(
  features: X64HardwareFeedbackFeatures,
  registers: inout R
) -> Bool? {
  guard features.hardwareFeedbackInterface else { return nil }
  return registers.readMSR(X64HardwareFeedbackMSR.packageThermalStatus)
    & (UInt64(1) << 26) != 0
}

/// Exactly how consumption of the HFI/Thread Director update indication ended.
public enum X64HardwareFeedbackUpdateClearOutcome: Equatable, Sendable {
  case alreadyClear
  case cleared
  case unavailable
  case malformed
  case publicationFailed
}

/// Clear IA32_PACKAGE_THERM_STATUS bit 26 without clearing any other sticky
/// thermal status bit. The MSR uses write-zero-to-clear sticky semantics, so
/// copying a sampled image back would erase an unrelated indication latched
/// after that sample. The operation therefore writes one to every enumerated
/// unselected sticky position and zero to the HFI position. The caller supplies
/// the machine's exact thermal CPUID shape because that shape decides which
/// sticky positions may be written as one. HFI itself admits the package
/// status MSR's update indication even when package thermal management is not
/// enumerated, so this operation does not require that independent facility.
/// Once the bit is clear, hardware may
/// publish another table update; consuming a notification is therefore an
/// explicit composition step, not an automatic side effect of draining.
@_semantics("tarwin.context.any")
public func x64ClearHardwareFeedbackUpdatePending<R: X64HardwareFeedbackRegisters>(
  features: X64HardwareFeedbackFeatures,
  thermalFeatures: X64ThermalInterruptFeatures,
  registers: inout R
) -> X64HardwareFeedbackUpdateClearOutcome {
  guard features.hardwareFeedbackInterface, thermalFeatures.hardwareFeedbackInterface
  else { return .unavailable }
  let msr = X64HardwareFeedbackMSR.packageThermalStatus
  let before = registers.readMSR(msr)
  guard let status = X64PackageThermalStatus(msr: before), status.validUnder(thermalFeatures)
  else { return .malformed }
  let updateBit = UInt64(1) << 26
  guard before & updateBit != 0 else { return .alreadyClear }
  let publication = x64PackageThermalStickyMask(features: thermalFeatures) & ~updateBit
  let preserved = before & publication
  registers.writeMSR(msr, publication)
  let after = registers.readMSR(msr)
  return after & updateBit == 0 && after & preserved == preserved
    ? .cleared : .publicationFailed
}

/// How a bounded HFI update drain ended. The acknowledgement is
/// IA32_PACKAGE_THERM_STATUS bit 26. `writerNotDisabled` is a sequencing
/// refusal: polling while the writer remains enabled cannot prove a memory
/// ownership boundary because hardware may accept another update immediately
/// after the acknowledgement. `inactive` means no valid table was visible
/// after exact disablement, so no accepted table update remains to drain
/// through this operation.
public enum X64HardwareFeedbackDrain: Equatable, Sendable {
  case drained
  case inactive
  case unavailable
  case writerNotDisabled
  case notDrained
}

/// Poll the package HFI acknowledgement up to a finite composition-chosen
/// number of MSR reads. The operation does not sleep and does not clear the
/// thermal interrupt status: acknowledgement consumption and notification
/// routing are interrupt/power composition. It is normally used after exact
/// writer disablement and before exact table-pointer removal.
@_semantics("tarwin.context.any")
public func x64DrainHardwareFeedbackUpdates<R: X64HardwareFeedbackRegisters>(
  features: X64HardwareFeedbackFeatures,
  pollLimit: UInt32,
  registers: inout R
) -> X64HardwareFeedbackDrain {
  guard features.hardwareFeedbackInterface else { return .unavailable }
  guard x64ReadHardwareFeedbackWriter(features: features, registers: &registers) == .disabled
  else { return .writerNotDisabled }
  let pointerActive = x64ReadHardwareFeedbackTablePointer(
    features: features, registers: &registers)?.valid == true
  guard pointerActive else { return .inactive }
  var remaining = pollLimit
  while remaining != 0 {
    remaining -= 1
    if registers.readMSR(X64HardwareFeedbackMSR.packageThermalStatus)
      & (UInt64(1) << 26) != 0
    { return .drained }
  }
  return .notDrained
}

/// Exactly how exact removal of a package HFI table ended.
public enum X64HardwareFeedbackTableClearOutcome: Equatable, Sendable {
  case cleared
  case unavailable
  case writerNotDisabled
  case publicationFailed
}

/// Remove the package HFI table pointer with an exact-zero write. The writer
/// must already read as exact disabled zero; bounded draining of updates that
/// were accepted before disablement remains a separate composition step.
@_semantics("tarwin.context.any")
public func x64ClearHardwareFeedbackTablePointer<R: X64HardwareFeedbackRegisters>(
  features: X64HardwareFeedbackFeatures,
  registers: inout R
) -> X64HardwareFeedbackTableClearOutcome {
  guard features.hardwareFeedbackInterface else { return .unavailable }
  guard x64ReadHardwareFeedbackWriter(features: features, registers: &registers) == .disabled
  else { return .writerNotDisabled }
  let msr = X64HardwareFeedbackMSR.hardwareFeedbackPointer
  registers.writeMSR(msr, 0)
  return registers.readMSR(msr) == 0 ? .cleared : .publicationFailed
}

/// Exactly how a logical Thread Director control publication ended.
public enum X64ThreadDirectorControlOutcome: Equatable, Sendable {
  case written
  case unavailable
  case publicationFailed
}

/// Publish this logical processor's Thread Director enable exactly. The
/// architectural control is zero when disabled and one when enabled. Clearing
/// it also clears hardware's accumulated execution-history classification;
/// enabling it starts fresh classification on this logical processor. Which
/// processors should accumulate classification is scheduler composition.
@_semantics("tarwin.context.any")
public func x64WriteThreadDirectorControl<R: X64HardwareFeedbackRegisters>(
  enabled: Bool,
  features: X64HardwareFeedbackFeatures,
  registers: inout R
) -> X64ThreadDirectorControlOutcome {
  guard features.threadDirector else { return .unavailable }
  let msr = X64HardwareFeedbackMSR.threadDirectorConfiguration
  let value: UInt64 = enabled ? 1 : 0
  registers.writeMSR(msr, value)
  return registers.readMSR(msr) == value ? .written : .publicationFailed
}

/// Read this logical processor's Thread Director enable after positive CPUID
/// evidence. Nil means unavailable or malformed nonzero reserved state.
@_semantics("tarwin.context.any")
public func x64ReadThreadDirectorControl<R: X64HardwareFeedbackRegisters>(
  features: X64HardwareFeedbackFeatures,
  registers: inout R
) -> Bool? {
  guard features.threadDirector else { return nil }
  switch registers.readMSR(X64HardwareFeedbackMSR.threadDirectorConfiguration) {
  case 0: return false
  case 1: return true
  default: return nil
  }
}

/// Exact IA32_THREAD_FEEDBACK_CHAR state. Bit 63 is hardware's validity
/// indication and bits seven through zero are the application class ID. Bits
/// 62...8 are reserved; nonzero reserved state is malformed machine evidence,
/// not part of a class identifier. An invalid feedback value deliberately
/// remains visible as `.valid == false` because the architecture directs the
/// scheduler to use a thread's last known class in that case.
public struct X64ThreadDirectorFeedback: Equatable, Sendable {
  public let valid: Bool
  public let classID: UInt8

  @_semantics("tarwin.context.any")
  public init(valid: Bool, classID: UInt8) {
    self.valid = valid
    self.classID = classID
  }

  /// Decode the architectural image exactly. Nil means reserved bits are
  /// nonzero. The valid bit itself is feedback, not malformedness.
  @_semantics("tarwin.context.any")
  public init?(msr: UInt64) {
    guard msr & 0x7fff_ffff_ffff_ff00 == 0 else { return nil }
    valid = msr & (UInt64(1) << 63) != 0
    classID = UInt8(msr & 0xff)
  }
}

/// Read this logical processor's run-time Thread Director classification.
/// Positive CPUID leaf six EAX bit 23 evidence is required before the MSR is
/// accessed. Nil means unavailable or malformed reserved machine state.
@_semantics("tarwin.context.any")
public func x64ReadThreadDirectorFeedback<R: X64HardwareFeedbackRegisters>(
  features: X64HardwareFeedbackFeatures,
  registers: inout R
) -> X64ThreadDirectorFeedback? {
  guard features.threadDirector else { return nil }
  return X64ThreadDirectorFeedback(
    msr: registers.readMSR(X64HardwareFeedbackMSR.threadFeedbackCharacteristics))
}
