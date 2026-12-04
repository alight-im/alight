import Foundation
import TarwinImageHost
import Testing

@Suite struct ArchiveFileByteSourceTests {
  /// The shared artifact source returns the file's exact bytes in a forward
  /// digest pass across several 64 KiB windows and again when a member extent
  /// makes the pass seek backwards. The timing print is the suite's scale
  /// evidence; correctness is the byte comparison, never a fixed duration.
  @Test func fileSourceReadsExactlyAcrossWindowsAndSeeks() throws {
    let count = 150_017
    let bytes = (0..<count).map { UInt8(($0 * 31 + 7) & 0xff) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("tarwin-image-file-source-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appendingPathComponent("artifact.bin").path
    try Data(bytes).write(to: URL(fileURLWithPath: path))

    let source = try #require(ArchiveFileByteSource.open(path))
    let clock = ContinuousClock()
    var exact = source.byteCount() == UInt64(count)
    let elapsed = clock.measure {
      for offset in 0..<count where source.byteAt(UInt64(offset)) != bytes[offset] {
        exact = false
      }
      for offset in stride(from: count - 1, through: 0, by: -997)
      where source.byteAt(UInt64(offset)) != bytes[offset]
      {
        exact = false
      }
    }
    #expect(exact && !source.failed)
    print("ArchiveFileByteSource: \(count) bytes in \(elapsed)")
  }

  /// A member extent crossing many digest windows copies as exactly the same
  /// bytes through the bulk file interface native-image verification uses.
  /// The timing print is scale evidence; correctness is the byte comparison.
  @Test func fileSourceCopiesMemberExtentsInBulkExactly() throws {
    let count = 1_048_576 + 997
    let bytes = (0..<count).map { UInt8(($0 * 31 + 7) & 0xff) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("tarwin-image-file-source-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appendingPathComponent("artifact.bin").path
    try Data(bytes).write(to: URL(fileURLWithPath: path))

    let source = try #require(ArchiveFileByteSource.open(path))
    let start = 65_531
    let length = 917_509
    var copied: [UInt8]?
    let elapsed = ContinuousClock().measure {
      copied = source.bytesAt(UInt64(start), count: length)
    }
    #expect(copied == Array(bytes[start..<(start + length)]) && !source.failed)
    print("ArchiveFileByteSource bulk extent: \(length) bytes in \(elapsed)")
  }

  /// Truncating an artifact below the extent its source opened with makes the
  /// member copy fail as unreadable evidence rather than returning the prefix
  /// as though it were the authenticated member.
  @Test func fileSourceRefusesATruncatedBulkMemberExtent() throws {
    let count = 150_017
    let bytes = [UInt8](repeating: 0xa5, count: count)
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("tarwin-image-file-source-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appendingPathComponent("artifact.bin").path
    try Data(bytes).write(to: URL(fileURLWithPath: path))

    let source = try #require(ArchiveFileByteSource.open(path))
    let handle = try #require(FileHandle(forUpdatingAtPath: path))
    try handle.truncate(atOffset: 65_536)
    try handle.close()
    let copied = source.bytesAt(1_000, count: 100_000)
    #expect(copied == nil && source.failed)
  }
}
