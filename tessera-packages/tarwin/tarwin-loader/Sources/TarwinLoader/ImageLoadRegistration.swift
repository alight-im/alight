/// The per-process registration produced after image staging and binding:
/// exception tables plus the validated initializer plan. The process owner
/// registers the tables at the final load bias and may run initializers only
/// after the protection plan has been installed.
public struct ImageLoadRegistration {
  public let exceptionTables: ImageExceptionTables
  public let initializers: ImageInitializerPlan

  public init(exceptionTables: ImageExceptionTables, initializers: ImageInitializerPlan) {
    self.exceptionTables = exceptionTables
    self.initializers = initializers
  }
}

