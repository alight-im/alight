import Foundation
import TarwinFAT
import TarwinFsWire
import TarwinReadOnlyFS
import XCTest

/// A removable medium is not trusted: whatever its metadata says, the
/// server answers or refuses, and stays inside the partition.
final class WritableFatDamageTests: XCTestCase {
  func testDamagedMetadataIsAnsweredOrRefused() throws {
    let tools = try FatTools()
    defer { tools.remove() }
    func name(_ text: String) -> [UInt8] { Array(text.utf8) }
    for (kind, options, kibibytes, rounds) in [
      ("12", ["-F", "12"], 1440, 1500), ("16", ["-F", "16", "-s", "1"], 4200, 1000),
      ("32", ["-F", "32", "-s", "1"], 34000, 150),
    ] {
      let image = try tools.format("damage" + kind, options, kibibytes: kibibytes)
      do {
        let fs = try FatFileSystem(ImageMedia(path: image)!)
        let folder = try fs.create(parent: 1, name: name("A folder with a long name"), directory: true)
        for index in 0..<30 {
          let file = try fs.create(
            parent: index % 2 == 0 ? 1 : folder, name: name("File number \(index) long.bin"),
            directory: false)
          _ = try fs.write(file, offset: 0, bytes: pattern(700 * index, index))
        }
        _ = try fs.create(parent: folder, name: name("deeper"), directory: true)
        try fs.sync()
      }
      let original = Array(try Data(contentsOf: URL(fileURLWithPath: image)))
      // The bytes that mean something: everything set in the metadata and
      // the first clusters.
      let limit = min(original.count, kind == "32" ? 1_200_000 : 200_000)
      let meaningful = (0..<limit).filter { original[$0] != 0 }
      var random = SystemRandomNumberGenerator()
      var mounted = 0
      for _ in 0..<rounds {
        var bytes = original
        for _ in 0..<Int.random(in: 1...6, using: &random) {
          let at = meaningful.randomElement(using: &random)!
          bytes[at] = Bool.random(using: &random)
            ? UInt8.random(in: 0...255, using: &random)
            : bytes[at] ^ (1 << UInt8.random(in: 0..<8, using: &random))
        }
        let media = MemoryMedia(bytes)
        guard let fs = try? FatFileSystem(media) else { continue }
        mounted += 1
        var visited = 0
        func visit(_ directory: UInt64, _ depth: Int) {
          var index: UInt64 = 0
          while visited < 300, let entry = try? fs.entry(parent: directory, index: index) {
            visited += 1
            index += 1
            if entry.type == .directory {
              if depth < 4 { visit(entry.id, depth + 1) }
            } else {
              _ = try? fs.read(entry.id, offset: 0, count: 1 << 16)
              _ = try? fs.write(entry.id, offset: .max, bytes: pattern(3000, 1))
              _ = try? fs.resize(entry.id, to: entry.size / 2)
            }
          }
          if let made = try? fs.create(
            parent: directory, name: name("Made on damaged media.txt"), directory: false)
          {
            _ = try? fs.write(made, offset: 100_000, bytes: pattern(5000, 2))
            _ = try? fs.rename(
              parent: directory, name: name("Made on damaged media.txt"), to: 1,
              newName: name("File number 2 long.bin"))
          }
          _ = try? fs.remove(parent: directory, name: name("File number 4 long.bin"))
          _ = try? fs.create(parent: directory, name: name("new folder"), directory: true)
        }
        visit(1, 0)
        _ = try? fs.statistics()
        _ = try? fs.sync()
        XCTAssertEqual(media.bytes.count, original.count)
      }
      XCTAssertGreaterThan(mounted, rounds / 4, "most damage still mounts and is exercised")
    }
  }

  /// The stamp of an instant is the calendar's date and time of it.
  func testStampsAgreeWithTheCalendar() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    var random = SystemRandomNumberGenerator()
    for _ in 0..<20_000 {
      let seconds = Int64.random(in: 315_532_800..<4_354_819_200, using: &random)
      let parts = calendar.dateComponents(
        [.year, .month, .day, .hour, .minute, .second],
        from: Date(timeIntervalSince1970: TimeInterval(seconds)))
      XCTAssertEqual(
        FatStamp(secondsSince1970: seconds),
        FatStamp(
          year: parts.year!, month: parts.month!, day: parts.day!, hour: parts.hour!,
          minute: parts.minute!, second: parts.second!), "\(seconds)")
    }
    XCTAssertEqual(FatStamp(secondsSince1970: 0), .epoch)
    XCTAssertNil(FatStamp(year: 1979, month: 12, day: 31, hour: 0, minute: 0, second: 0))
  }
}
