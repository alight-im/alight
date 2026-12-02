/// Compile-time inclusion gates referenced by every `#log` expansion.
///
/// The properties are `@inlinable` constants. Under optimization the compiler
/// folds a false gate before it considers the logging branch, so inactive
/// low-level calls leave no runtime work or capture code behind. Debug builds
/// keep `.trace` and `.debug`; optimized builds strip them by default. Define
/// `KWIFTLOG_ENABLE_LOW_LEVELS` while compiling KwiftLog to keep those levels
/// in an optimized build. This intentionally does not depend on the macro
/// plugin's process environment, which SwiftPM does not reliably include in
/// its expansion cache key.
public enum LogCompileTimeGate {
  #if DEBUG || KWIFTLOG_ENABLE_LOW_LEVELS
    /// Whether trace expansions exist in this build.
    @inlinable
    @inline(__always)
    public static var allowsTrace: Bool { true }

    /// Whether debug expansions exist in this build.
    @inlinable
    @inline(__always)
    public static var allowsDebug: Bool { true }
  #else
    /// Whether trace expansions exist in this build.
    @inlinable
    @inline(__always)
    public static var allowsTrace: Bool { false }

    /// Whether debug expansions exist in this build.
    @inlinable
    @inline(__always)
    public static var allowsDebug: Bool { false }
  #endif

  /// Whether info expansions exist in this build.
  @inlinable
  @inline(__always)
  public static var allowsInfo: Bool { true }

  /// Whether notice expansions exist in this build.
  @inlinable
  @inline(__always)
  public static var allowsNotice: Bool { true }

  /// Whether warning expansions exist in this build.
  @inlinable
  @inline(__always)
  public static var allowsWarning: Bool { true }

  /// Whether error expansions exist in this build.
  @inlinable
  @inline(__always)
  public static var allowsError: Bool { true }

  /// Whether critical expansions exist in this build.
  @inlinable
  @inline(__always)
  public static var allowsCritical: Bool { true }
}
