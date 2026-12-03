import Foundation
import TarwinExFAT
import TarwinFsWire
import TarwinReadOnlyFS
import XCTest

final class WritableExFatDamageTests: XCTestCase {
  /// Power is cut at every write the file system makes during a run of
  /// changes. Whatever the cut, the volume still reads, every file the
  /// interrupted change did not name is whole, and where exfatprogs
  /// passes the volume after its repair the volume takes changes again.
  func testPowerCutAtEveryWrite() throws {
    let tools = try ExFatTools()
    defer { tools.remove() }
    for cluster in ["512", "4K"] {
      let pristine = try tools.format("pristine", cluster: cluster, bytes: 8 << 20)
      let original = try Data(contentsOf: URL(fileURLWithPath: pristine))
      let image = tools.path("cut")
      var cut = 0, finished = false, checked = 0, foundInUse = 0, unrepaired = 0
      while !finished {
        try original.write(to: URL(fileURLWithPath: image))
        var model: [String: [UInt8]?] = [:]
        var touched: Set<String> = []
        do {
          let media = ImageMedia(path: image)!
          media.cutAt = cut
          let fs = try ExFatFileSystem(media)
          do {
            try changeScript(fs, &model, &touched)
            finished = true
          } catch let failure as FsFailure {
            XCTAssertEqual(failure.status, .io, "cut \(cut)")
            XCTAssertTrue(fs.broken)
            XCTAssertThrowsError(
              try fs.create(parent: 1, name: Array("after".utf8), directory: false))
          }
        }
        let what = "cluster \(cluster) cut \(cut)"
        let found = try ExFatFileSystem(ImageMedia(path: image)!)
        if found.readOnly { foundInUse += 1 }
        try verifyTree(found, model, touched, what + " unrepaired")
        let repaired = try tools.repair(image)
        let after = try tools.check(image)
        if !after.clean {
          // Two cuts leave what this exfatprogs reports and never mends,
          // because it truncates nothing: between a table link and the
          // length that covers it, a chain is longer than its length says,
          // which every reader stops at; and between the two halves of a
          // rename both names name the data. Both are inside a change.
          XCTAssertFalse(touched.isEmpty, "\(what): \(repaired.report)\n\(after.report)")
          unrepaired += 1
          checked += 1
          cut += 1
          continue
        }
        let mended = try ExFatFileSystem(ImageMedia(path: image)!)
        XCTAssertFalse(mended.readOnly, what)
        try verifyTree(mended, model, touched, what + " repaired")
        // The repaired volume takes changes again.
        let file = try mended.create(parent: 1, name: Array("after repair".utf8), directory: false)
        XCTAssertEqual(try mended.write(file, offset: 0, bytes: pattern(9000, 5)), 9000)
        try mended.sync()
        let last = try tools.check(image)
        XCTAssertTrue(last.clean, "\(what): \(last.report)")
        checked += 1
        cut += 1
      }
      XCTAssertGreaterThan(checked, 100, "the run makes many writes to cut")
      XCTAssertGreaterThan(foundInUse, checked / 2, "a cut volume says it was in use")
      XCTAssertGreaterThan(checked - unrepaired, checked / 2, "most cuts leave a volume it passes")
    }
  }

  /// A removable medium is not trusted: whatever its metadata says, the
  /// file system answers or refuses, and stays inside the partition.
  func testDamagedMetadataIsAnsweredOrRefused() throws {
    let tools = try ExFatTools()
    defer { tools.remove() }
    func name(_ text: String) -> [UInt8] { Array(text.utf8) }
    for (cluster, rounds) in [("512", 1200), ("4K", 1200)] {
      let image = try tools.format("damage", cluster: cluster, bytes: 6 << 20)
      do {
        let fs = try ExFatFileSystem(ImageMedia(path: image)!)
        let folder = try fs.create(parent: 1, name: name("A folder with a long name"), directory: true)
        var ids: [UInt64] = []
        for index in 0..<30 {
          ids.append(
            try fs.create(
              parent: index % 2 == 0 ? 1 : folder, name: name("File number \(index) long.bin"),
              directory: false))
        }
        // Twice round, so that files stop being single runs.
        for pass in 0..<2 {
          for index in 0..<30 {
            _ = try fs.write(ids[index], offset: .max, bytes: pattern(400 * index, index + pass))
          }
        }
        _ = try fs.create(parent: folder, name: name("deeper"), directory: true)
        try fs.sync()
      }
      let original = Array(try Data(contentsOf: URL(fileURLWithPath: image)))
      // The bytes that mean something: everything set in the boot region,
      // the table, the bitmap, the up-case table, the directories and the
      // files' own bytes.
      let meaningful = (0..<original.count).filter { original[$0] != 0 }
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
        guard let fs = try? ExFatFileSystem(media) else { continue }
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
      XCTAssertGreaterThan(mounted, rounds / 8, "much damage still mounts and is exercised")
    }
  }
}
