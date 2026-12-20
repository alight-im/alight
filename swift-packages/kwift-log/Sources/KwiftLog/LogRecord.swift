import Foundation

/// What a record is. The raw value is the record's spool frame kind.
public enum LogRecordKind: UInt8, Codable, Sendable, CaseIterable {
  /// An event a process logged.
  case event = 1
  /// A process's crash, written by the crash handler as it died.
  case crash = 2
  /// Records a bound forced out: how many, and which.
  case loss = 3
  /// A process's end as its supervisor saw it.
  case exit = 4
  /// The shipper's once-a-minute sign of life.
  case heartbeat = 5
  /// A line of text no KwiftLog producer wrote: a console, a journal.
  case line = 6
}

/// One record of a spool or a shipped batch: a kind, its identity (the
/// process incarnation and a sequence number that rises by one per record)
/// and its event.
public struct LogRecord: Equatable, Codable, Sendable {
  /// What the record is.
  public var kind: LogRecordKind
  /// The incarnation of the process the record belongs to.
  public var incarnation: UInt64
  /// The record's place among its incarnation's records, from one.
  public var sequence: UInt64
  /// The event.
  public var event: LogEvent

  /// Creates a record.
  public init(kind: LogRecordKind = .event, incarnation: UInt64, sequence: UInt64, event: LogEvent) {
    self.kind = kind
    self.incarnation = incarnation
    self.sequence = sequence
    self.event = event
  }
}

/// What the shipper sends the log service: one source and its records,
/// encoded in Kten (`application/x-kten`).
public struct LogBatch: Equatable, Codable, Sendable {
  /// The process the records came from.
  public var source: LogSource
  /// The records, in the order they were written.
  public var records: [LogRecord]

  /// Creates a batch.
  public init(source: LogSource, records: [LogRecord]) {
    self.source = source
    self.records = records
  }
}

/// The log service's answer to a batch: how many records it stored.
public struct LogBatchReceipt: Hashable, Codable, Sendable {
  /// The records stored, replays included.
  public var accepted: Int

  /// Creates a receipt.
  public init(accepted: Int) {
    self.accepted = accepted
  }
}
