import TarwinPanic

// Tarwin §§18.5, 30.1 and 35: an uncorrectable error in kernel memory is
// `TARWIN-P0007`. The architecture packages decide whether a machine check
// is survivable; this file is the boundary at which their terminal outcome
// becomes the panic cause. Keeping the conversion here prevents each kernel
// composition from inventing a different syndrome packing or, worse, turning
// a fatal outcome into a generic unexpected fault.

#if canImport(TarwinArchX64)
  import TarwinArchX64

  /// The cause for an x64 machine check whose outcome is panic, or nil when
  /// the outcome permits the interrupted context or its process to end
  /// without a kernel panic.
  ///
  /// `record` is the fatal bank record when the handler has one. x64's
  /// architectural evidence triplet is preserved exactly in the cause:
  /// IA32_MCi_ADDR in `address` when ADDRV is set, IA32_MCi_STATUS in
  /// `subject`, and IA32_MCi_MISC in `detail` when MISCV is set. Status and
  /// miscellaneous remain zero without a valid record; the cause never
  /// fabricates address or syndrome evidence from a partial machine-check
  /// scan. Bank number and global status are deliberately not compressed
  /// into spare bits: the three architectural registers are the error record
  /// and packing them lossily would destroy implementation syndrome bits.
  @_semantics("tarwin.context.any")
  public func x64MachineCheckPanicCause(
    cpu: UInt32, outcome: X64MachineCheckOutcome, record: X64MachineCheckRecord?
  ) -> PanicCause? {
    guard outcome == .panic else { return nil }
    guard let record, record.status.valid else {
      return .uncorrectableMemoryError(cpu: cpu, physicalAddress: 0, record: 0)
    }
    return .uncorrectableMemoryError(
      cpu: cpu,
      physicalAddress: record.status.addressValid ? record.address : 0,
      record: record.status.rawValue,
      detail: record.status.miscellaneousValid ? record.misc : 0)
  }
#endif

#if canImport(TarwinArchAarch64)
  import TarwinArchAarch64

  /// The cause for an aarch64 memory-error exception whose outcome is
  /// panic, or nil when the outcome permits the interrupted context or its
  /// process to end without a kernel panic.
  ///
  /// A valid normal RAS record supplies the primary evidence: its usable
  /// non-secure physical address in `address` (zero when the record does not
  /// prove one) and ERR<n>STATUS in `subject`. `detail` carries the record
  /// index in bits 0...15, ERR<n>FR's ED/ERT record-kind bits in bits
  /// 16...19, and bit 20 set as the record-present marker. That small index
  /// and kind word lets the operator distinguish normal, continuation,
  /// proxy and reserved records without compressing the status syndrome.
  /// When no normal record exists, `exceptionSyndrome` becomes `subject`
  /// and bit 21 marks it as exception evidence; malformed or absent RAS
  /// evidence is exactly why the architecture outcome is fatal.
  @_semantics("tarwin.context.any")
  public func armMachineCheckPanicCause(
    cpu: UInt32, outcome: ArmMachineCheckOutcome, record: ArmRASErrorRecord?,
    exceptionSyndrome: UInt64
  ) -> PanicCause? {
    guard outcome == .panic else { return nil }
    if let record, record.feature.isNormalRecord, record.status.valid {
      let featureBits = UInt64(record.feature.rawValue & 0xf)
      let detail = UInt64(record.index) | featureBits << 16 | 1 << 20
      return .uncorrectableMemoryError(
        cpu: cpu,
        physicalAddress: record.address.usableNonSecurePhysicalAddress ?? 0,
        record: record.status.rawValue, detail: detail)
    }
    return .uncorrectableMemoryError(
      cpu: cpu, physicalAddress: 0, record: exceptionSyndrome, detail: 1 << 21)
  }
#endif

#if canImport(TarwinArchRv64)
  import TarwinArchRv64

  /// The cause for an rv64 memory-error action whose disposition is panic,
  /// or nil when the normalized action is user-containable, a corrected
  /// accounting action or diagnostic-only evidence.
  ///
  /// RVA23 has no uniform architectural RAS register format. `subject` is
  /// therefore the normalized evidence the platform decoder already proved:
  /// severity in bits 0...1, ownership in bits 2...3, address granularity
  /// log2 in bits 8...15, physical-address width in bits 16...23, and bit 24
  /// when a system physical address exists. `detail` is the platform's raw
  /// syndrome word, opaque to this package but essential to the operator.
  /// The physical address itself is not packed into the normalization word;
  /// it occupies the cause's address field exactly as on the other
  /// architectures.
  @_semantics("tarwin.context.any")
  public func rvMemoryErrorPanicCause(
    cpu: UInt32, action: RvMemoryErrorAction, severity: RvMemoryErrorSeverity,
    physicalAddress: UInt64?, granularityLog2: UInt8, physicalBits: UInt8,
    ownership: RvMemoryErrorOwnership, platformSyndrome: UInt64
  ) -> PanicCause? {
    guard action.panic else { return nil }
    let normalized =
      UInt64(severity.rawValue)
      | UInt64(ownership.rawValue) << 2
      | UInt64(granularityLog2) << 8
      | UInt64(physicalBits) << 16
      | (physicalAddress == nil ? 0 : UInt64(1) << 24)
    return .uncorrectableMemoryError(
      cpu: cpu, physicalAddress: physicalAddress ?? 0,
      record: normalized, detail: platformSyndrome)
  }
#endif
