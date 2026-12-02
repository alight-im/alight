/// Emits one structured log event.
///
/// The level must be a literal member of ``LogLevel`` so the macro can place
/// the whole call behind that level's compile-time gate. The message and the
/// capture closure are not evaluated unless the event is enabled at runtime:
///
/// ```swift
/// #log(.info, "Synchronized \(records) records", in: "harmony.sync") {
///   "records" => records
///   "duration" => duration
/// }
/// ```
///
/// The capture closure is type-checked by ``LogFieldsBuilder``. Use the `=>`
/// operator for one field, or construct ``LogField`` values explicitly. In a
/// future language builtin this call shape maps directly to the same call
/// without the leading `#`; see `Documentation/FutureBuiltinMapping.md`.
@freestanding(expression)
public macro log(
  _ level: LogLevel,
  _ message: String,
  in subsystem: LogSubsystem = .default,
  @LogFieldsBuilder capturing fields: () -> [LogField] = { [] }
) -> Void = #externalMacro(module: "KwiftLogMacros", type: "LogMacro")
