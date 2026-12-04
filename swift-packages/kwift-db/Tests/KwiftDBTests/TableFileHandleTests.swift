import Foundation
@testable import KwiftDB
import Testing

@Suite("Immutable table descriptors")
struct TableFileHandleTests {
  @Test func evictedReadersReopenAndReadTheirOwnFile() throws {
    let root = try makeDirectory()
    defer { removeDirectory(root) }
    let pool = TableFileHandles(shards: 1, capacityPerShard: 2)
    let files = try (0..<8).map { number in
      let url = root.appending(path: "\(number).table")
      try Data([UInt8(number)]).write(to: url)
      return try StorageFile.openForReading(at: url, pool: pool)
    }

    for (number, file) in files.enumerated().reversed() {
      #expect(try file.read(at: 0, count: 1) == Data([UInt8(number)]))
      #expect(pool.openCount < files.count)
    }
    for file in files { try file.close() }
    #expect(pool.openCount == 0)
  }

  /// Exercises the same descriptor path at the live server's table count.
  @Test func tenThousandTablePathsStayWithinTheReaderBudget() async throws {
    let root = try makeDirectory()
    defer { removeDirectory(root) }
    let pool = TableFileHandles(shards: 8, capacityPerShard: 8)
    let tableCount = 10_000
    let paths = try (0..<tableCount).map { number in
      let path = root.appending(path: "\(number).table")
      try Data([UInt8(truncatingIfNeeded: number)]).write(to: path)
      return path
    }
    let clock = ContinuousClock()
    let start = clock.now
    let files = try paths.map { try StorageFile.openForReading(at: $0, pool: pool) }
    let opened = start.duration(to: clock.now)
    try await withThrowingTaskGroup(of: Bool.self) { group in
      let readers = 8
      for reader in 0..<readers {
        group.addTask {
          for number in stride(from: reader, to: tableCount, by: readers) {
            let expected = Data([UInt8(truncatingIfNeeded: number)])
            if try files[number].read(at: 0, count: 1) != expected { return false }
          }
          return true
        }
      }
      for try await matches in group { #expect(matches) }
    }
    #expect(pool.openCount <= 8 * 8)
    print("table reader benchmark: \(tableCount) opens in \(opened), opens and reads in \(start.duration(to: clock.now))")
    for file in files { try file.close() }
    #expect(pool.openCount == 0)
  }

  private func makeDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appending(path: "kwiftdb-descriptors-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
  }

  private func removeDirectory(_ path: URL) {
    do {
      try FileManager.default.removeItem(at: path)
    } catch {
      Issue.record("remove descriptor-test directory: \(error)")
    }
  }
}
