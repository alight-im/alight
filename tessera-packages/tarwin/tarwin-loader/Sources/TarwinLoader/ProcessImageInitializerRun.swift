/// The outcome of driving every initializer currently runnable on one thread
/// context.
public enum ProcessImageInitializerRun: Equatable {
  /// Every initializer assigned to the context was invoked and consumed.
  /// `ran` is the number this call invoked, not the process lifetime total.
  case completed(ran: Int)
  /// The driver stopped because the next initializer belongs to the other
  /// thread context. The initializers already returned by this call were
  /// consumed; the foreign-context record remains first and unrun.
  case waiting(ran: Int)
  /// The invocation edge answered false for the exact peeked initializer.
  /// It was not consumed, so a later attempt sees the same record rather
  /// than silently skipping user code. `ran` counts earlier invocations
  /// this call completed.
  case notInvoked(initializer: ProcessImageInitializer, ran: Int)
  /// The invocation edge claimed success but the exact record could not be
  /// consumed. Under the process-image exclusion this is caller or memory
  /// corruption evidence: user code may already have run while the loader
  /// cursor did not advance, so the driver refuses to continue and possibly
  /// run it twice.
  case inconsistent(initializer: ProcessImageInitializer, ran: Int)
}

extension ProcessImageSet {
  /// Run the initializer sequence currently assigned to `context`.
  ///
  /// `invoke` is the thread machine's exact checked indirect-call edge. It
  /// receives the final process address, validated type tag, priority,
  /// TVISA function index and load-order image index of one signed
  /// initializer at a time. It must
  /// either complete that invocation and answer true, or answer false before
  /// any part of the initializer has run. A user initializer that faults
  /// after invocation begins is process termination evidence and is not a
  /// false return: the loader never retries or reorders it.
  ///
  /// The driver peeks before invocation and consumes only after success.
  /// This preserves exact ordering without making a resource or thread-machine
  /// refusal irreversible. Initializers are not sorted across images: process
  /// load order is the dependency ordering guarantee, while priority order is
  /// exact within each image. A `.waiting` result does not skip the foreign
  /// initializer; startup admission remains closed until the owning context
  /// drains it.
  ///
  /// The cost is one constant-time record decode per initializer plus one
  /// bounded advance per image whose plan becomes complete. No initializer is
  /// rescanned after it has been consumed, and the scan never inspects images
  /// of other processes.
  public mutating func runInitializers(
    on context: ImageInitializerContext,
    invoke: (ProcessImageInitializer) -> Bool
  ) -> ProcessImageInitializerRun {
    var ran = 0
    while true {
      switch peekInitializer(on: context) {
      case .run(let initializer):
        guard invoke(initializer) else {
          return .notInvoked(initializer: initializer, ran: ran)
        }
        guard consumeInitializer(initializer, on: context) else {
          return .inconsistent(initializer: initializer, ran: ran)
        }
        ran += 1
      case .waits:
        return .waiting(ran: ran)
      case .done:
        return .completed(ran: ran)
      }
    }
  }
}
