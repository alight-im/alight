/// The per-process registration produced after image staging and binding:
/// exception tables, the validated initializer plan, the exact `.tirgpu`
/// entry count the process owner registers with `libtirrt`, and — only when
/// the trusted dependency being installed is LibTessera — the exact
/// system-call code interval section 10.1 records for the process. The
/// process owner registers the tables at the final load bias, registers the
/// consecutive GPU-entry identifier range with `libtirrt`, stores the
/// system-call interval in the process's system-call admission state, and
/// may run initializers only after the protection plan has been installed.
public struct ImageLoadRegistration {
  public let exceptionTables: ImageExceptionTables
  public let initializers: ImageInitializerPlan
  public let systemCallRange: Range<UInt64>?
  public let gpuEntryCount: UInt32

  public init(
    exceptionTables: ImageExceptionTables, initializers: ImageInitializerPlan,
    systemCallRange: Range<UInt64>?, gpuEntryCount: UInt32
  ) {
    self.exceptionTables = exceptionTables
    self.initializers = initializers
    self.systemCallRange = systemCallRange
    self.gpuEntryCount = gpuEntryCount
  }

  /// Whether every immutable signed backing this registration rereads is
  /// entirely outside `extent`. Publication writes several independently
  /// pinned process tables, so the evidence must be proved against each one,
  /// not merely against the table that stores the registration record.
  func memoryDisjoint(from extent: Range<UInt>?) -> Bool {
    guard initializers.memoryDisjoint(from: extent) else { return false }
    return exceptionTables.trap?.memoryDisjoint(from: extent) ?? true
  }
}

/// Read the TLD1 GPU scalar from the same immutable section that produced
/// `directory`. Installation revalidates the scalar's exact shape rather than
/// trusting table geometry checked by an earlier pass over different bytes.
func loaderGPUEntryCount(
  _ directory: LoaderDirectory, section: UnsafeRawBufferPointer
) -> UInt32? {
  let table = directory[.gpu]
  guard table.count == 1, table.bytes.count == 4,
    table.bytes.lowerBound >= 0, table.bytes.upperBound <= section.count
  else { return nil }
  return ELFReader(bytes: section).u32(table.bytes.lowerBound)
}

