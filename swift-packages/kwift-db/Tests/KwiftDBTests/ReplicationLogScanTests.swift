import Foundation
@testable import KwiftDB
import Testing

/// Replication-log maintenance uses the order-preserving numeric keys to scan
/// only the entries inside the requested retention range. The malformed raw
/// keys outside those ranges would make a whole-log scan fail before it ever
/// reached the live entries.
@Suite("Replication log scan bounds")
struct ReplicationLogScanTests {
  @Test func suffixReadsStartAfterTheRequestedIndex() async throws {
    let directory = try Self.makeDirectory(named: "suffix")
    defer { Self.remove(directory) }
    try await Self.writeRawKey(Self.logPrefix() + [0], in: directory)
    let log = try ReplicationLog(directory: directory)
    for index in Int64(1)...Int64(4) { try await log.append(Self.entry(index)) }

    let entries = try await log.entries(after: Number(2))

    #expect(entries.map(\.index) == [Number(3), Number(4)])
    try await log.close()
  }

  @Test func byteBoundedSuffixKeepsOneOversizedEntryAndStops() async throws {
    let directory = try Self.makeDirectory(named: "bounded")
    defer { Self.remove(directory) }
    try await Self.writeRawKey(Self.entryKey(3) + [0], in: directory)
    let log = try ReplicationLog(directory: directory)
    for index in Int64(1)...Int64(3) { try await log.append(Self.entry(index)) }

    let entries = try await log.entries(after: .zero, maximumBytes: 1)

    #expect(entries.map(\.index) == [Number(1)])
    try await log.close()
  }

  @Test func truncationStartsAtTheRequestedIndex() async throws {
    let directory = try Self.makeDirectory(named: "truncate")
    defer { Self.remove(directory) }
    try await Self.writeRawKey(Self.logPrefix() + [0], in: directory)
    let log = try ReplicationLog(directory: directory)
    for index in Int64(1)...Int64(3) { try await log.append(Self.entry(index)) }

    try await log.truncate(from: Number(3))

    let presence = [
      try await log.entry(at: Number(1)) != nil,
      try await log.entry(at: Number(2)) != nil,
      try await log.entry(at: Number(3)) != nil,
    ]
    #expect(presence == [true, true, false])
    try await log.close()
  }

  @Test func snapshotRetentionStopsAfterTheSnapshotIndex() async throws {
    let directory = try Self.makeDirectory(named: "snapshot")
    defer { Self.remove(directory) }
    let malformedAfterSnapshot = try Self.entryKey(2) + [0]
    try await Self.writeRawKey(malformedAfterSnapshot, in: directory)
    let log = try ReplicationLog(directory: directory)
    for index in Int64(1)...Int64(4) { try await log.append(Self.entry(index)) }

    try await log.store(snapshot: ReplicationSnapshot(index: Number(2), term: Number(1), members: []))

    let presence = [
      try await log.entry(at: Number(1)) != nil,
      try await log.entry(at: Number(2)) != nil,
      try await log.entry(at: Number(3)) != nil,
      try await log.entry(at: Number(4)) != nil,
    ]
    #expect(presence == [false, false, true, true])
    #expect(try await log.state().snapshot?.index == Number(2))
    try await log.close()
  }

  private static func makeDirectory(named name: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: "replication-log-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private static func remove(_ directory: URL) {
    do { try FileManager.default.removeItem(at: directory) }
    catch { Issue.record("could not remove \(directory.path): \(error)") }
  }

  private static func writeRawKey(_ key: [UInt8], in directory: URL) async throws {
    let database = try Database(directory: directory)
    var batch = WriteBatch()
    batch.put([0], for: key)
    try await database.writeBatch(batch)
    try await database.close()
  }

  private static func entry(_ index: Int64) throws -> ReplicationEntry {
    var batch = WriteBatch()
    batch.put([UInt8(index)], for: [UInt8(index)])
    return ReplicationEntry(index: Number(index), term: Number(1), batch: batch)
  }

  private static func logPrefix() throws -> [UInt8] {
    try KeyEncoder.encodeTuple([.text("r"), .text("log")])
  }

  private static func entryKey(_ index: Int64) throws -> [UInt8] {
    try KeyEncoder.encodeTuple([.text("r"), .text("log"), .number(Number(index))])
  }
}
