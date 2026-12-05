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
}
