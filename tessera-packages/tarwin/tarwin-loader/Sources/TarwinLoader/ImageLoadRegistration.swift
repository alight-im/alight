/// The per-process registration produced after image staging and binding:
/// exception tables, the validated initializer plan, and — only when the
/// trusted dependency being installed is LibTessera — the exact system-call
/// code interval section 10.1 records for the process. The process owner
/// registers the tables at the final load bias, stores that interval in the
/// process's system-call admission state, and may run initializers only
/// after the protection plan has been installed.
public struct ImageLoadRegistration {
  public let exceptionTables: ImageExceptionTables
  public let initializers: ImageInitializerPlan
  public let systemCallRange: Range<UInt64>?

  public init(
    exceptionTables: ImageExceptionTables, initializers: ImageInitializerPlan,
    systemCallRange: Range<UInt64>?
  ) {
    self.exceptionTables = exceptionTables
    self.initializers = initializers
    self.systemCallRange = systemCallRange
  }
}

