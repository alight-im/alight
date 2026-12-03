import Foundation
import TarwinExFAT
import TarwinFsWire
import TarwinReadOnlyFS
import XCTest

/// What the writable exFAT volume costs at size, in requests to the
/// medium: those are what a removable device makes slow. Each figure is
/// measured on a 64 GiB volume and compared with the same work where less
/// came before.
final class WritableExFatScaleTests: XCTestCase {
  func testCostsDoNotGrowWithTheVolume() throws {
    let tools = try ExFatTools()
    defer { tools.remove() }
    let small = try tools.format("small", cluster: "4K", bytes: 64 << 20)
    let large = try tools.format("large", cluster: "32K", bytes: 64 << 30)
    func name(_ text: String) -> [UInt8] { Array(text.utf8) }
    func timed(_ what: String, _ count: Int, _ media: ImageMedia, _ body: () throws -> Void)
      rethrows -> Int
    {
      let start = nowNanoseconds(), before = media.reads + media.writes
      try body()
      let spent = nowNanoseconds() - start, requests = media.reads + media.writes - before
      print(
        "exfat \(what): \(spent / UInt64(count) / 1000) us each, "
          + "\(Double(requests) / Double(count)) media requests each")
      return requests
    }

    // Mounting reads the same few pieces whatever the volume's size: the
    // bitmap and the allocation table are not among them.
    let smallMedia = ImageMedia(path: small)!
    _ = try ExFatFileSystem(smallMedia)
    let media = ImageMedia(path: large)!
    let fs = try ExFatFileSystem(media)
    XCTAssertEqual(media.reads, smallMedia.reads)
    XCTAssertEqual(media.writes, 0)

    // 20,000 long names in one directory: the last thousand cost what the
    // first thousand did.
    let folder = try fs.create(parent: 1, name: name("Twenty thousand files"), directory: true)
    func title(_ index: Int) -> [UInt8] { name("Document \(index) of many.txt") }
    var first = 0, last = 0
    for batch in 0..<20 {
      let cost = try timed("create, \(batch * 1000) names present", 1000, media) {
        for index in (batch * 1000)..<((batch + 1) * 1000) {
          fs.trim()
          _ = try fs.create(parent: folder, name: title(index), directory: false)
        }
      }
      if batch == 0 { first = cost }
      if batch == 19 { last = cost }
    }
    XCTAssertLessThanOrEqual(last, first * 3 / 2)
    let lookups = try timed("lookup among 20,000", 20_000, media) {
      for index in 0..<20_000 { _ = try fs.lookup(parent: folder, name: title(index * 7919 % 20_000)) }
    }
    XCTAssertEqual(lookups, 0, "a directory read once answers from memory")
    _ = try timed("list 20,000", 20_000, media) {
      var index: UInt64 = 0
      while try fs.entry(parent: folder, index: index) != nil { index += 1 }
      XCTAssertEqual(index, 20_000)
    }

    // A file grown by appending: the last mebibyte costs what the first did.
    let file = try fs.create(parent: 1, name: name("large recording.bin"), directory: false)
    let piece = pattern(1 << 20, 11)
    var early = 0, late = 0
    for batch in 0..<8 {
      let cost = try timed("append 1 MiB at \(batch * 64) MiB", 64, media) {
        for _ in 0..<64 {
          fs.trim()
          XCTAssertEqual(try fs.write(file, offset: .max, bytes: piece), 1 << 20)
        }
      }
      if batch == 0 { early = cost }
      if batch == 7 { late = cost }
    }
    XCTAssertLessThanOrEqual(late, early * 3 / 2)
    // A second file growing in turns with a third: neither stays one run,
    // and the last turn still costs what the first did.
    let left = try fs.create(parent: 1, name: name("left.bin"), directory: false)
    let right = try fs.create(parent: 1, name: name("right.bin"), directory: false)
    let turn = pattern(100_000, 13)
    var firstTurns = 0, lastTurns = 0
    for batch in 0..<8 {
      let cost = try timed("append 100 kB in turns, \(batch * 250) turns before", 250, media) {
        for _ in 0..<125 {
          fs.trim()
          XCTAssertEqual(try fs.write(left, offset: .max, bytes: turn), turn.count)
          XCTAssertEqual(try fs.write(right, offset: .max, bytes: turn), turn.count)
        }
      }
      if batch == 0 { firstTurns = cost }
      if batch == 7 { lastTurns = cost }
    }
    XCTAssertLessThanOrEqual(lastTurns, firstTurns * 3 / 2)
    XCTAssertEqual(try fs.read(left, offset: 99_900_000, count: 100_000), turn)

    let block = pattern(4096, 12)
    let overwrites = try timed("overwrite 4 KiB in place", 4096, media) {
      for index in 0..<4096 {
        _ = try fs.write(file, offset: UInt64(index * 7919 % 131_071) * 4096, bytes: block)
      }
    }
    XCTAssertEqual(overwrites, 4096, "a write inside a file is one write to the medium")
    let reads = try timed("read 4 KiB", 4096, media) {
      for index in 0..<4096 {
        _ = try fs.read(file, offset: UInt64(index * 104_729 % 131_071) * 4096, count: 4096)
      }
    }
    XCTAssertEqual(reads, 4096)
    XCTAssertEqual(try fs.read(file, offset: (511 << 20) + 5, count: 100), Array(piece[5..<105]))

    // Removal costs the same from a full directory as from an emptying one.
    var full = 0, sparse = 0
    for batch in 0..<20 {
      let cost = try timed("remove, \(20_000 - batch * 1000) names present", 1000, media) {
        for index in (batch * 1000)..<((batch + 1) * 1000) {
          fs.trim()
          try fs.remove(parent: folder, name: title(index))
        }
      }
      if batch == 0 { full = cost }
      if batch == 19 { sparse = cost }
    }
    XCTAssertLessThanOrEqual(full, sparse * 3 / 2)
    let removal = try timed("remove a 512 MiB file", 1, media) {
      try fs.remove(parent: 1, name: name("large recording.bin"))
    }
    XCTAssertLessThan(removal, 16, "a file in one run is released without walking a chain")
    _ = try timed("sync", 1, media) { try fs.sync() }
    _ = try timed("count free space of 64 GiB", 1, media) { _ = try fs.statistics() }
    let again = media.reads
    _ = try fs.statistics()
    XCTAssertEqual(media.reads, again, "free space once counted is kept current")

    // A cold mount makes a name by reading the root directory and the
    // bitmap where it allocates, not the volume.
    let coldMedia = ImageMedia(path: large)!
    let cold = try ExFatFileSystem(coldMedia)
    let kept = try cold.create(parent: 1, name: name("after remount.txt"), directory: false)
    XCTAssertEqual(try cold.write(kept, offset: 0, bytes: block), 4096)
    XCTAssertEqual(try cold.lookup(parent: 1, name: name("AFTER REMOUNT.TXT")), kept)
    XCTAssertLessThan(coldMedia.reads + coldMedia.writes, 64)
    try cold.sync()
    let checked = try tools.check(large)
    XCTAssertTrue(checked.clean, checked.report)
  }
}
