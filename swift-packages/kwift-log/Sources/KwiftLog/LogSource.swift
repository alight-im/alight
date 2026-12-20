import Foundation

/// Who emitted a run of records: the process, once, instead of every event.
///
/// A spool segment begins with its process's source and every shipped batch
/// carries one; the log service attaches it to each event it stores.
public struct LogSource: Hashable, Codable, Sendable {
  /// The service or program name: `acshostd`, `harmonyd`, `acs`.
  public var service: String
  /// The release the process runs, when it knows one.
  public var release: String?
  /// The environment (`staging`, `production`), when there is one.
  public var environment: String?
  /// The region the process runs in, when there is one.
  public var region: String?
  /// The machine: a fleet machine name, a host id, or the host name.
  public var machine: String
  /// The instance, when the process runs inside a guest.
  public var instance: String?
  /// The operating-system process id.
  public var processID: Int32
  /// When the process started.
  public var started: Date
  /// A random number chosen when the process started, which with a
  /// record's sequence names the record uniquely.
  public var incarnation: UInt64

  /// Creates a source. `processID`, `started` and `incarnation` describe
  /// the calling process unless given.
  public init(
    service: String, release: String? = nil, environment: String? = nil, region: String? = nil,
    machine: String = ProcessInfo.processInfo.hostName, instance: String? = nil,
    processID: Int32 = ProcessInfo.processInfo.processIdentifier, started: Date = Date(),
    incarnation: UInt64 = .random(in: 1...UInt64.max)
  ) {
    self.service = service
    self.release = release
    self.environment = environment
    self.region = region
    self.machine = machine
    self.instance = instance
    self.processID = processID
    self.started = started
    self.incarnation = incarnation
  }
}
