import Foundation
import KwiftLog

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

/// The machine's journal as the shipper reads it (docs: Logging, Crash
/// capture, Exits): systemd's records of a unit's main process ending, of the
/// out-of-memory killer ending one, of a restart, and systemd-coredump's
/// record of a crash, from every unit; and the lines of the units that are
/// not KwiftLog producers. It reads from the cursor it last committed, in
/// bounded batches, so a shipper that restarts replays at most a batch.
public struct JournalSource: Sendable {
  /// What to read and where to keep the cursor.
  public struct Configuration: Sendable {
    /// The `journalctl` executable.
    public var journalctl: URL
    /// Where the last delivered cursor is kept.
    public var cursorFile: URL
    /// Units whose every line ships, as line records.
    public var lineUnits: [String]
    /// The machine the records' sources name.
    public var machine: String
    /// How far back the first read reaches.
    public var lookback: TimeInterval
    /// The most entries one read takes.
    public var batch: Int

    public init(
      journalctl: URL, cursorFile: URL, lineUnits: [String], machine: String, lookback: TimeInterval = 600, batch: Int = 1_000
    ) {
      self.journalctl = journalctl
      self.cursorFile = cursorFile
      self.lineUnits = lineUnits
      self.machine = machine
      self.lookback = lookback
      self.batch = batch
    }
  }

  /// systemd's "a unit's process exited" record.
  static let processExited = "98e322203f7a4ed290d09fe03c09fe15"
  /// systemd's "a unit's process was killed by the OOM killer" record.
  static let killedByOOM = "fe6faa94e7774663a0da52717891d8ef"
  /// systemd's "a unit was scheduled to restart" record.
  static let restartScheduled = "5eb03494b6584870a536b337290809b3"
  /// systemd-coredump's record of one crashed process.
  static let coreDumped = "fc2e22bc6ee647b6b90729ab34a250b1"
  /// The most output one read keeps.
  static let outputLimit = 8 << 20

  public let configuration: Configuration

  public init(configuration: Configuration) {
    self.configuration = configuration
  }

  /// The `journalctl` arguments that read the next batch after `cursor`.
  func arguments(after cursor: String?, now: Date) -> [String] {
    let start = cursor.map { "--after-cursor=\($0)" } ?? "--since=@\(Int(now.timeIntervalSince1970 - configuration.lookback))"
    var arguments = ["--no-pager", "--output=export", start, "--lines=+\(configuration.batch)"]
    arguments += [Self.processExited, Self.killedByOOM, Self.restartScheduled, Self.coreDumped].map { "MESSAGE_ID=\($0)" }
    if !configuration.lineUnits.isEmpty {
      arguments.append("+")
      arguments += configuration.lineUnits.map { "_SYSTEMD_UNIT=\($0.hasSuffix(".service") ? $0 : $0 + ".service")" }
    }
    return arguments
  }

  /// The cursor last committed.
  public func cursor() throws -> String? {
    guard FileManager.default.fileExists(atPath: configuration.cursorFile.path) else { return nil }
    let text = try String(contentsOf: configuration.cursorFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? nil : text
  }

  /// Records `cursor` as delivered, by an atomic write.
  public func commit(_ cursor: String) throws {
    try Data(cursor.utf8).write(to: configuration.cursorFile, options: .atomic)
  }

  /// The next batch: its records grouped into one batch per unit, and the
  /// cursor to commit once every batch is delivered; nil when nothing is new.
  public func read(now: Date = Date()) async throws -> (batches: [LogBatch], cursor: String)? {
    let output = try await Self.run(configuration.journalctl, arguments: arguments(after: try cursor(), now: now))
    let entries = JournalExport.entries(output)
    guard let last = entries.last?["__CURSOR"] else { return nil }
    return (batches(entries), last)
  }

  /// The entries as records, one batch per unit.
  func batches(_ entries: [[String: String]]) -> [LogBatch] {
    var grouped: [String: (source: LogSource, records: [LogRecord])] = [:]
    var order: [String] = []
    for entry in entries {
      guard let (unit, record) = record(entry) else { continue }
      if grouped[unit] == nil {
        let boot = entry["_BOOT_ID"] ?? ""
        let incarnation = LogSpoolShipper.stableIdentity("journal/\(boot)/\(unit)")
        grouped[unit] = (LogSource(service: unit, machine: configuration.machine, processID: 0,
                                   started: Date(timeIntervalSince1970: 0), incarnation: incarnation), [])
        order.append(unit)
      }
      var placed = record
      placed.incarnation = grouped[unit]!.source.incarnation
      grouped[unit]!.records.append(placed)
    }
    return order.compactMap { grouped[$0] }.map { LogBatch(source: $0.source, records: $0.records) }
  }

  /// One entry as a record, and the unit it belongs to.
  func record(_ entry: [String: String]) -> (String, LogRecord)? {
    let micros = entry["__REALTIME_TIMESTAMP"].flatMap(UInt64.init) ?? 0
    let time = Date(timeIntervalSince1970: TimeInterval(micros) / 1_000_000)
    let message = entry["MESSAGE_ID"]
    func unitName(_ name: String?) -> String? {
      guard let name, !name.isEmpty else { return nil }
      return name.hasSuffix(".service") ? String(name.dropLast(".service".count)) : name
    }
    func event(_ level: LogLevel, _ text: String, _ fields: [LogField]) -> LogEvent {
      LogEvent(
        timestamp: time, level: level, subsystem: "kwiftlog.journal", message: text, fields: fields,
        context: LogContext(fileID: "KwiftLogShipping/JournalSource.swift", filePath: "JournalSource.swift", line: 0, function: "journal"))
    }
    switch message {
    case Self.processExited:
      guard let unit = unitName(entry["UNIT"]) else { return nil }
      let code = entry["EXIT_CODE"] ?? "exited"
      let status = entry["EXIT_STATUS"] ?? ""
      let clean = code == "exited" && status == "0"
      var fields = [LogField("unit", unit), LogField("exit_code", code), LogField("exit_status", status)]
      if let command = entry["COMMAND"] { fields.append(LogField("command", command)) }
      return (unit, LogRecord(kind: .exit, incarnation: 0, sequence: micros,
                              event: event(clean ? .info : .error, "a unit's main process ended", fields)))
    case Self.killedByOOM:
      guard let unit = unitName(entry["UNIT"]) else { return nil }
      return (unit, LogRecord(kind: .exit, incarnation: 0, sequence: micros,
                              event: event(.error, "the out-of-memory killer ended a unit's process", [LogField("unit", unit), LogField("oom", true)])))
    case Self.restartScheduled:
      guard let unit = unitName(entry["UNIT"]) else { return nil }
      var fields = [LogField("unit", unit)]
      if let restarts = entry["N_RESTARTS"].flatMap(Int.init) { fields.append(LogField("restarts", restarts)) }
      return (unit, LogRecord(kind: .event, incarnation: 0, sequence: micros, event: event(.notice, "systemd restarted a unit", fields)))
    case Self.coreDumped:
      let unit = unitName(entry["COREDUMP_UNIT"]) ?? (entry["COREDUMP_EXE"].map { URL(fileURLWithPath: $0).lastPathComponent } ?? "unknown")
      var fields = [LogField("unit", unit)]
      for (name, key) in [("executable", "COREDUMP_EXE"), ("core", "COREDUMP_FILENAME"), ("cgroup", "COREDUMP_CGROUP")] {
        if let value = entry[key] { fields.append(LogField(name, value)) }
      }
      if let signal = entry["COREDUMP_SIGNAL"].flatMap(Int.init) {
        fields += [LogField("signal", signal), LogField("signal_name", CrashFrame.name(of: Int32(signal)))]
      }
      if let pid = entry["COREDUMP_PID"].flatMap(Int.init) { fields.append(LogField("pid", pid)) }
      return (unit, LogRecord(kind: .crash, incarnation: 0, sequence: micros, event: event(.critical, "a process dumped core", fields)))
    default:
      guard let unit = unitName(entry["_SYSTEMD_UNIT"]), let text = entry["MESSAGE"] else { return nil }
      let level: LogLevel = switch entry["PRIORITY"].flatMap(Int.init) ?? 6 {
      case 0...2: .critical
      case 3: .error
      case 4: .warning
      case 5: .notice
      case 7: .debug
      default: .info
      }
      return (unit, LogRecord(kind: .line, incarnation: 0, sequence: micros, event: event(level, "", [LogField("line", text)])))
    }
  }

  /// Runs `journalctl` without blocking a thread: its output goes to a file
  /// and its exit is awaited through the termination handler. A run still
  /// going after `timeout` is killed.
  static func run(_ executable: URL, arguments: [String], timeout: Duration = .seconds(60)) async throws -> Data {
    let files = FileManager.default
    let outputFile = files.temporaryDirectory.appending(path: "kwift-log-journal-\(UUID().uuidString).export")
    guard files.createFile(atPath: outputFile.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
    defer {
      do { try files.removeItem(at: outputFile) } catch {
        #log(.warning, "a journal read's output file was not removed", in: "kwiftlog.shipper") { "error" => error }
      }
    }
    let output = try FileHandle(forWritingTo: outputFile)
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.environment = ["LANG": "C.UTF-8"]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = output
    let (exits, exited) = AsyncStream.makeStream(of: Int32.self, bufferingPolicy: .bufferingNewest(1))
    process.terminationHandler = { child in
      exited.yield(child.terminationStatus)
      exited.finish()
    }
    do {
      try process.run()
    } catch {
      try output.close()
      throw error
    }
    try output.close()
    let pid = process.processIdentifier
    let status: Int32? = try await withThrowingTaskGroup(of: Int32?.self) { group in
      group.addTask {
        for await code in exits { return code }
        return nil
      }
      group.addTask {
        try await Task.sleep(for: timeout)
        kill(pid, SIGKILL)
        return nil
      }
      defer { group.cancelAll() }
      return try await group.next() ?? nil
    }
    guard status == 0 else { throw JournalFailure.journalctl(status: status ?? -1) }
    let reader = try FileHandle(forReadingFrom: outputFile)
    defer {
      do { try reader.close() } catch {
        #log(.warning, "a journal read's output was not closed", in: "kwiftlog.shipper") { "error" => error }
      }
    }
    return try reader.read(upToCount: outputLimit) ?? Data()
  }

  enum JournalFailure: Error {
    case journalctl(status: Int32)
  }

  /// `journalctl` on `PATH`, nil when there is none (not a systemd host).
  public static func locate(environment: [String: String]) -> URL? {
    guard let path = environment["PATH"] else { return nil }
    return path.split(separator: ":")
      .map { URL(fileURLWithPath: String($0)).appending(path: "journalctl") }
      .first { FileManager.default.isExecutableFile(atPath: $0.path) }
  }
}
