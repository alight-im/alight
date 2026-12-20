/// The trace context of the running task, which every event it logs carries.
///
/// The context is task-local: child tasks inherit it, so work started inside
/// a span logs as part of it without passing anything by hand.
///
/// ```swift
/// try await LogTrace.span {
///   #log(.info, "a guest was placed", in: "acs.compute") { "instance" => id }
/// }
/// ```
public enum LogTrace {
  /// The current task's trace context; nil outside any trace.
  @TaskLocal public static var current: LogTraceContext?

  /// Runs `operation` in a new span: a child of the current span, or the
  /// first span of a new trace when there is none.
  public static func span<Result>(
    isolation: isolated (any Actor)? = #isolation, _ operation: () async throws -> Result
  ) async rethrows -> Result {
    try await $current.withValue(current?.child() ?? .newTrace(), operation: operation, isolation: isolation)
  }

  /// Runs `operation` continuing the trace a caller sent as a `traceparent`
  /// header, or in a new trace when the header is absent or malformed.
  public static func continuing<Result>(
    traceparent: String?, isolation: isolated (any Actor)? = #isolation, _ operation: () async throws -> Result
  ) async rethrows -> Result {
    let context = traceparent.flatMap(LogTraceContext.init(traceparent:)) ?? .newTrace()
    return try await $current.withValue(context, operation: operation, isolation: isolation)
  }
}
