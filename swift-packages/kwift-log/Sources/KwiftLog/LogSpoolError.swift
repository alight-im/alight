/// Why a spool could not be opened, written or read.
public enum LogSpoolError: Error, Sendable, Equatable {
  /// A file operation failed with this `errno` value.
  case system(operation: String, path: String, code: Int32)
  /// A segment does not begin with the spool's magic bytes and a source.
  case notASegment(String)
  /// A frame's payload is not what its kind says.
  case malformedFrame(String)
  /// The platform has no spool (no POSIX files).
  case unsupportedPlatform
}
