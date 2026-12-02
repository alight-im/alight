import Foundation

/// Human-readable backend that writes Tessera's log entries.
///
/// An entry is Kira's: a `level[Module.File]: message` header, then one
/// `   = name: value` line per field, so a KwiftLog line reads, and parses
/// (`BootLog.kira`), like a Tessera one. The header is prefixed with the
/// event's time and subsystem, which a reader looking for the header skips:
///
/// ```text
/// 2026-11-30T10:04:12.381Z acs.compute info[ACSCore.Compute]: an instance was placed
///    = instance: "i-7f3a"
///    = host: "h-02"
/// ```
///
/// String values are quoted, and line breaks inside them are escaped, so an
/// entry's lines are exactly its header and its fields.
public struct TextLogBackend: LogBackend {
  private let writeLine: @Sendable (String) -> Void

  /// Creates a text backend. The default writes each entry to standard error.
  public init(writeLine: @escaping @Sendable (String) -> Void = TextLogBackend.writeStandardError) {
    self.writeLine = writeLine
  }

  /// Writes a line to standard error.
  public static func writeStandardError(_ line: String) {
    FileHandle.standardError.write(Data((line + "\n").utf8))
  }

  public func write(_ event: LogEvent) {
    writeLine(format(event))
  }

  /// Formats one event as its header line and one line per field.
  public func format(_ event: LogEvent) -> String {
    let timestamp = event.timestamp.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true))
    var entry = "\(timestamp)Z \(event.subsystem.identifier) \(event.level.entryName)[\(event.context.origin)]: \(event.message)"
    for field in event.fields {
      entry += "\n   = \(field.name): \(field.value.textDescription)"
    }
    return entry
  }
}

extension LogLevel {
  /// The level as a Tessera entry names it: `fault`, `warn`, `info`,
  /// `debug` or `trace`.
  public var entryName: String {
    switch self {
    case .trace: "trace"
    case .debug: "debug"
    case .info, .notice: "info"
    case .warning: "warn"
    case .error, .critical: "fault"
    }
  }
}

extension LogContext {
  /// Where the event was written, as `Module.File`: `ACSCore.Compute` for
  /// `ACSCore/Compute.swift`.
  public var origin: String {
    let file = fileID.split(separator: "/").last.map(String.init) ?? fileID
    let name = file.hasSuffix(".swift") ? String(file.dropLast(".swift".count)) : file
    let letters = name.map { $0.isLetter || $0.isNumber || $0 == "_" ? $0 : "_" }
    return "\(module.replacingOccurrences(of: "-", with: "_")).\(String(letters))"
  }
}
