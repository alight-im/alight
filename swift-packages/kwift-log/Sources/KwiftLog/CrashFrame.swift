import CKwiftLogCrash
import Foundation

/// The crash handler's frame, decoded.
///
/// The handler cannot encode Kten (encoding allocates, and a signal handler
/// must not), so its frame has a fixed little-endian layout: layout version,
/// signal, signal code, process id, fault address, time in nanoseconds since
/// 1970, incarnation, the sequence the next record would have taken, and the
/// Swift runtime's fatal message.
public struct CrashFrame: Hashable, Sendable {
  public var signal: Int32
  public var code: Int32
  public var processID: Int32
  public var address: UInt64
  public var time: Date
  public var incarnation: UInt64
  public var sequence: UInt64
  /// The Swift runtime's fatal error message; empty when the signal came
  /// from somewhere else or the platform keeps it elsewhere.
  public var message: String

  static let fixedBytes = 52

  /// Decodes a crash frame's payload.
  public init(payload: Data) throws {
    guard payload.count >= Self.fixedBytes else { throw LogSpoolError.malformedFrame("a crash frame is too short") }
    let base = payload.startIndex
    func u32(_ offset: Int) -> UInt32 { LogFrame.readLittleEndian(UInt32.self, payload, at: base + offset) }
    func u64(_ offset: Int) -> UInt64 { LogFrame.readLittleEndian(UInt64.self, payload, at: base + offset) }
    guard u32(0) == 1 else { throw LogSpoolError.malformedFrame("unknown crash frame layout \(u32(0))") }
    signal = Int32(bitPattern: u32(4))
    code = Int32(bitPattern: u32(8))
    processID = Int32(bitPattern: u32(12))
    address = u64(16)
    time = Date(timeIntervalSince1970: TimeInterval(Int64(bitPattern: u64(24))) / 1_000_000_000)
    incarnation = u64(32)
    sequence = u64(40)
    let length = Int(u32(48))
    guard payload.count >= Self.fixedBytes + length else { throw LogSpoolError.malformedFrame("a crash frame's message is cut short") }
    message = String(decoding: payload[(base + Self.fixedBytes)..<(base + Self.fixedBytes + length)], as: UTF8.self)
  }

  /// The crash as a record: a critical event of subsystem `kwiftlog.crash`
  /// carrying the signal, its name, code, fault address, process id and the
  /// fatal message.
  public var record: LogRecord {
    var fields = [
      LogField("signal", Int(signal)),
      LogField("signal_name", Self.name(of: signal)),
      LogField("code", Int(code)),
      LogField("address", address),
      LogField("pid", Int(processID)),
    ]
    if !message.isEmpty { fields.append(LogField("fatal", message.trimmingCharacters(in: .whitespacesAndNewlines))) }
    let event = LogEvent(
      timestamp: time, level: .critical, subsystem: "kwiftlog.crash", message: "the process crashed", fields: fields,
      context: LogContext(fileID: "KwiftLog/CrashHandler.c", filePath: "CrashHandler.c", line: 0, function: "crash_handler"))
    return LogRecord(kind: .crash, incarnation: incarnation, sequence: sequence, event: event)
  }

  /// The conventional name of a crash signal: `SIGSEGV`, `SIGTRAP`, …
  public static func name(of signal: Int32) -> String {
    #if os(Windows) || os(WASI)
      return "signal \(signal)"
    #else
      switch signal {
      case SIGSEGV: return "SIGSEGV"
      case SIGBUS: return "SIGBUS"
      case SIGILL: return "SIGILL"
      case SIGTRAP: return "SIGTRAP"
      case SIGFPE: return "SIGFPE"
      case SIGABRT: return "SIGABRT"
      case SIGKILL: return "SIGKILL"
      case SIGTERM: return "SIGTERM"
      default: return "signal \(signal)"
      }
    #endif
  }
}
