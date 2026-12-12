import Foundation
import TRFS
import TarwinExFAT
import TarwinFsWire
import TarwinReadOnlyFS
import XCTest

private let megabyte = 1 << 20
private let formats: [(name: String, cluster: String, bytes: Int)] = [
  ("small clusters", "512", 8 * megabyte), ("default", "4K", 64 * megabyte),
  ("large clusters", "128K", 96 * megabyte),
]
private func utf8(_ text: String) -> [UInt8] { Array(text.utf8) }

/// The clusters of the root directory, walked from the boot sector's
/// fields through the allocation table.
private func rootClusters(_ image: String) throws -> Int {
  let handle = try XCTUnwrap(FileHandle(forReadingAtPath: image))
  defer { try? handle.close() }
  func word(_ at: Int) throws -> Int {
    try handle.seek(toOffset: UInt64(at))
    return try XCTUnwrap(handle.read(upToCount: 4)).reversed().reduce(0) { $0 << 8 | Int($1) }
  }
  try handle.seek(toOffset: 108)
  let shift = Int(try XCTUnwrap(handle.read(upToCount: 1))[0])
  let table = try word(80) << shift
  var cluster = try word(96), count = 0
  while cluster != 0xffff_ffff, count < 1 << 20 {
    count += 1
    cluster = try word(table + 4 * cluster)
  }
  return count
}

/// The writable exFAT server against the kernel's `ServerVolume`, against
/// exfatprogs, and against the eager reader `ExFatVolume`: neither of the
/// two shares code with the writable file system.
final class WritableExFatTests: XCTestCase {
  var tools: ExFatTools!
  override func setUpWithError() throws { tools = try ExFatTools() }
  override func tearDown() { tools?.remove() }

  /// What we write to a volume exfatprogs made, exfatprogs finds
  /// consistent and the eager reader reads back.
  func testAgreesWithExfatprogsAndTheEagerReader() throws {
    for format in formats {
      let image = try tools.format("volume", cluster: format.cluster, bytes: format.bytes)
      let photo = pattern(700_000, 1), notes = pattern(900, 2), log = pattern(5000, 3)
      var expected: [String: [UInt8]?] = [:]
      do {
        let m = try ExFatMount(exfat: image)
        XCTAssertFalse(m.system.readOnly)
        let root = m.volume.root
        XCTAssertEqual(m.names(root), [], "a fresh volume shows none of the format's own entries")
        let album = try m.make(root, "Photos 2026", directory: true).get()
        let file = try m.make(album, "Summer holiday in the mountains.jpeg").get()
        // In pieces, the last by append, with another file growing between
        // them so that the two cannot both stay in one run.
        let other = try m.make(root, "interleaved.bin").get()
        XCTAssertEqual(try m.put(file, 0, Array(photo[..<300_000])).get(), 300_000)
        XCTAssertEqual(try m.put(other, 0, Array(photo[..<200_000])).get(), 200_000)
        XCTAssertEqual(try m.put(file, 300_000, Array(photo[300_000..<500_000])).get(), 200_000)
        XCTAssertEqual(try m.put(other, .max, Array(photo[200_000..<400_000])).get(), 200_000)
        XCTAssertEqual(try m.put(file, .max, Array(photo[500_000...])).get(), 200_000)
        expected["Photos 2026"] = .some(nil)
        expected["Photos 2026/Summer holiday in the mountains.jpeg"] = photo
        expected["interleaved.bin"] = Array(photo[..<400_000])
        let short = try m.make(root, "NOTES.TXT").get()
        XCTAssertEqual(try m.put(short, 0, notes).get(), 900)
        let lower = try m.make(root, "readme.md").get()
        XCTAssertEqual(try m.put(lower, 0, log).get(), 5000)
        // Enough names to make the directory grow.
        for index in 0..<300 {
          let entry = try m.make(album, "picture number \(index) of the set.raw").get()
          XCTAssertEqual(try m.put(entry, 0, pattern(300, index)).get(), 300)
        }
        for index in stride(from: 0, to: 300, by: 2) {
          XCTAssertNil(m.remove(album, "picture number \(index) of the set.raw"))
        }
        for index in stride(from: 1, to: 300, by: 2) {
          expected["Photos 2026/picture number \(index) of the set.raw"] = pattern(300, index)
        }
        let world = try m.make(root, "Ünïcödé — 日本語 🎈.txt").get()
        XCTAssertEqual(try m.put(world, 0, notes).get(), 900)
        expected["Ünïcödé — 日本語 🎈.txt"] = notes
        let long = String(repeating: "a very long name ", count: 14) + "of 255 units.bin"
        XCTAssertEqual(long.utf16.count, 254)
        _ = try m.make(album, long).get()
        expected["Photos 2026/" + long] = []
        let doomed = try m.make(root, "shrinks.bin").get()
        XCTAssertEqual(try m.put(doomed, 0, photo).get(), 700_000)
        XCTAssertNil(m.volume.resize(doomed, to: 1234))
        expected["shrinks.bin"] = Array(photo[..<1234])
        // A file made longer reads zeros where nothing was written, and a
        // write past them leaves them zeros.
        XCTAssertNil(m.volume.resize(short, to: 400_000))
        XCTAssertEqual(m.get(short, 300_000, 10), [UInt8](repeating: 0, count: 10))
        XCTAssertEqual(try m.put(short, 350_000, notes).get(), 900)
        expected["NOTES.TXT"] =
          notes + [UInt8](repeating: 0, count: 349_100) + notes
          + [UInt8](repeating: 0, count: 49_100)
        XCTAssertNil(m.rename(root, "readme.md", album, "Read me first.md"))
        expected["Photos 2026/Read me first.md"] = log
        let sub = try m.make(album, "Nested folder", directory: true).get()
        _ = try m.make(sub, "inner.txt").get()
        XCTAssertNil(m.rename(album, "Nested folder", root, "Moved folder"))
        expected["Moved folder"] = .some(nil)
        expected["Moved folder/inner.txt"] = []
        let emptied = try m.make(root, "emptied.bin").get()
        XCTAssertEqual(try m.put(emptied, 0, log).get(), 5000)
        XCTAssertNil(m.volume.resize(emptied, to: 0))
        XCTAssertEqual(try m.put(emptied, 0, notes).get(), 900)
        expected["emptied.bin"] = notes
        XCTAssertNil(m.volume.sync(root))
        XCTAssertEqual(try exfatTree(m.system), expected, format.name)
      }
      let checked = try tools.check(image)
      XCTAssertTrue(checked.clean, "\(format.name): \(checked.report)")
      XCTAssertEqual(try exfatTree(image), expected, format.name)

      // A second mount reads what the first left and goes on changing it.
      do {
        let m = try ExFatMount(exfat: image)
        XCTAssertFalse(m.system.readOnly)
        XCTAssertEqual(m.get(m.node("photos 2026/SUMMER holiday in the mountains.JPEG")!), photo)
        XCTAssertEqual(m.get(m.node("ünïcödé — 日本語 🎈.TXT")!), notes)
        let album = m.node("Photos 2026")!
        XCTAssertNil(m.remove(album, "Summer holiday in the mountains.jpeg"))
        expected["Photos 2026/Summer holiday in the mountains.jpeg"] = nil
        let again = try m.make(album, "second mount.bin").get()
        XCTAssertEqual(try m.put(again, 0, photo).get(), 700_000)
        expected["Photos 2026/second mount.bin"] = photo
        XCTAssertNil(m.volume.sync(m.volume.root))
      }
      let second = try tools.check(image)
      XCTAssertTrue(second.clean, "\(format.name): \(second.report)")
      XCTAssertEqual(try exfatTree(image), expected, format.name)
    }
  }

  /// Names are one name whatever their case, and the format's rules for
  /// names and trees hold.
  func testNamesAndTreeRules() throws {
    let image = try tools.format("rules", cluster: "4K", bytes: 16 * megabyte)
    let m = try ExFatMount(exfat: image)
    let root = m.volume.root
    let file = try m.make(root, "Report Final.txt").get()
    XCTAssertEqual(m.node("REPORT FINAL.TXT"), file)
    XCTAssertEqual(m.node("report final.txt"), file)
    XCTAssertEqual(m.make(root, "report final.TXT"), .failure(.status(.exists)))
    let accented = try m.make(root, "Émile.txt").get()
    XCTAssertEqual(m.node("émile.TXT"), accented, "case folds through the volume's own table")
    for bad in ["a:b", "what?", "trailing.", "trailing ", "star*", "quo\"te", "back\\slash"] {
      XCTAssertEqual(m.make(root, bad), .failure(.status(.invalid)), bad)
    }
    XCTAssertThrowsError(try m.make(root, String(repeating: "x", count: 256)).get())
    // Longer than a name on the wire may be.
    XCTAssertThrowsError(try m.system.create(
      parent: 1, name: utf8(String(repeating: "日本語", count: 86)), directory: false))

    let a = try m.make(root, "a", directory: true).get()
    let b = try m.make(a, "b", directory: true).get()
    XCTAssertEqual(m.remove(root, "a"), .status(.notEmpty))
    XCTAssertEqual(m.rename(root, "a", b, "inside itself"), .status(.invalid))
    XCTAssertEqual(m.remove(root, "missing"), .status(.notFound))
    XCTAssertEqual(m.make(file, "under a file"), .failure(.status(.notDirectory)))
    // A node keeps its number when its name moves, and its data follows.
    XCTAssertEqual(try m.put(file, 0, pattern(20_000, 9)).get(), 20_000)
    XCTAssertNil(m.rename(root, "Report Final.txt", b, "kept.txt"))
    XCTAssertEqual(m.node("a/b/kept.txt"), file)
    XCTAssertNil(m.node("Report Final.txt"))
    XCTAssertEqual(m.get(file), pattern(20_000, 9))
    // Only the case of a name changes.
    XCTAssertNil(m.rename(b, "kept.txt", b, "KEPT.txt"))
    XCTAssertEqual(m.names(b), ["KEPT.txt"])
    XCTAssertEqual(m.node("a/b/kept.txt"), file)
    // To a much longer name, which takes more entries than the old one.
    let long = String(repeating: "longer ", count: 30) + "name.txt"
    XCTAssertNil(m.rename(b, "KEPT.txt", b, long))
    XCTAssertEqual(m.names(b), [long])
    XCTAssertNil(m.rename(b, long, b, "KEPT.txt"))
    // A rename onto a file replaces it; the name never stops naming data.
    let other = try m.make(b, "target.txt").get()
    XCTAssertEqual(try m.put(other, 0, pattern(90_000, 4)).get(), 90_000)
    let free = try m.volume.statistics().get().freeBlocks
    XCTAssertNil(m.rename(b, "KEPT.txt", b, "target.txt"))
    XCTAssertEqual(m.names(b), ["target.txt"])
    XCTAssertEqual(m.get(m.node("a/b/target.txt")!), pattern(20_000, 9))
    XCTAssertEqual(try m.put(m.node("a/b/target.txt")!, .max, [7, 7]).get(), 2)
    XCTAssertGreaterThan(
      try m.volume.statistics().get().freeBlocks, free, "the replaced file's clusters are free")
    // Kinds do not replace each other, and a directory with entries is
    // not replaced.
    _ = try m.make(root, "plain file").get()
    XCTAssertEqual(
      m.rename(root, "plain file", root, "plain file", mode: .noReplace), .status(.exists))
    XCTAssertNil(m.rename(root, "plain file", root, "plain file", mode: .replace))
    // Exchange of one exact link with itself is already complete even
    // though the format cannot exchange two distinct names atomically.
    XCTAssertNil(m.rename(root, "plain file", root, "plain file", mode: .exchange))
    _ = try m.make(root, "swap file").get()
    XCTAssertEqual(
      m.rename(root, "plain file", root, "swap file", mode: .exchange), .status(.unsupported))
    let full = try m.make(root, "full", directory: true).get()
    _ = try m.make(full, "occupant").get()
    let empty = try m.make(root, "empty", directory: true).get()
    // Replace never displaces a directory and a directory moves only to an
    // absent destination (Appendix A.5), so every one of these is refused
    // and nothing changes.
    XCTAssertEqual(m.rename(root, "plain file", root, "empty"), .status(.unsupported))
    XCTAssertEqual(m.rename(root, "empty", root, "plain file"), .status(.unsupported))
    XCTAssertEqual(m.rename(root, "empty", root, "full"), .status(.unsupported))
    XCTAssertEqual(m.rename(root, "full", root, "empty"), .status(.unsupported))
    XCTAssertEqual(m.names(full), ["occupant"])
    XCTAssertNotNil(m.node("empty"))
    _ = empty
    // A moved directory is found where it went, with what it held.
    XCTAssertNil(m.rename(a, "b", root, "b moved"))
    XCTAssertEqual(m.node("b moved/target.txt"), file)
    XCTAssertNil(m.volume.sync(root))
    let checked = try tools.check(image)
    XCTAssertTrue(checked.clean, checked.report)
    XCTAssertEqual(try exfatTree(image), try exfatTree(m.system))
    XCTAssertNil(m.remove(root, "a"))
    XCTAssertNil(m.node("a"))
  }

  /// A full volume takes what fits and says so; nothing is lost and space
  /// comes back when files go.
  func testFullVolume() throws {
    let image = try tools.format("full", cluster: "4K", bytes: 8 * megabyte)
    let m = try ExFatMount(exfat: image)
    let root = m.volume.root
    let total = try m.volume.statistics().get()
    let room = Int(total.freeBlocks * total.blockBytes)
    let keep = try m.make(root, "keep.bin").get()
    XCTAssertEqual(try m.put(keep, 0, pattern(10_000, 5)).get(), 10_000)
    let big = try m.make(root, "big.bin").get()
    let bytes = pattern(room + 5000, 6)
    var done = 0
    while done < bytes.count {
      let piece = Array(bytes[done..<min(bytes.count, done + 100_000)])
      guard case .success(let n) = m.put(big, .max, piece), n > 0 else { break }
      done += n
    }
    XCTAssertLessThan(done, bytes.count)
    XCTAssertGreaterThan(done, room - 10_000 - 2 * Int(total.blockBytes))
    XCTAssertEqual(try m.volume.statistics().get().freeBlocks, 0)
    XCTAssertEqual(m.put(big, .max, [1]), .failure(.status(.noSpace)))
    XCTAssertEqual(m.make(root, "dir", directory: true), .failure(.status(.noSpace)))
    XCTAssertEqual(m.volume.resize(keep, to: 50_000), .status(.noSpace))
    XCTAssertEqual(m.get(keep), pattern(10_000, 5))
    var read: [UInt8] = []
    while read.count < done, let part = m.get(big, UInt64(read.count)), !part.isEmpty {
      read += part
    }
    XCTAssertEqual(read, Array(bytes[..<done]))
    XCTAssertNil(m.volume.sync(root))
    let whenFull = try tools.check(image)
    XCTAssertTrue(whenFull.clean, whenFull.report)
    XCTAssertNil(m.remove(root, "big.bin"))
    XCTAssertEqual(
      try m.volume.statistics().get().freeBlocks,
      total.freeBlocks - UInt64((10_000 + Int(total.blockBytes) - 1) / Int(total.blockBytes)))
    XCTAssertNil(m.volume.sync(root))
    let checked = try tools.check(image)
    XCTAssertTrue(checked.clean, checked.report)
    // The free count a cold mount counts is the one kept while changing.
    let cold = try ExFatMount(exfat: image, readOnly: true)
    XCTAssertEqual(
      try cold.volume.statistics().get().freeBlocks, try m.volume.statistics().get().freeBlocks)
  }

  /// A volume another system left in use is served, and not changed.
  func testVolumeLeftInUseIsReadOnly() throws {
    let image = try tools.format("dirty", cluster: "4K", bytes: 16 * megabyte)
    do {
      let m = try ExFatMount(exfat: image)
      let file = try m.make(m.volume.root, "written before the cable was pulled.txt").get()
      XCTAssertEqual(try m.put(file, 0, pattern(3000, 1)).get(), 3000)
      // No sync: the medium goes away with the in-use mark on it.
    }
    let before = try Data(contentsOf: URL(fileURLWithPath: image))
    do {
      let m = try ExFatMount(exfat: image)
      XCTAssertTrue(m.system.readOnly)
      XCTAssertEqual(try m.volume.statistics().get().flags & FsVolumeStatistics.readOnly, 1)
      let file = m.node("written before the cable was pulled.txt")!
      XCTAssertEqual(m.get(file), pattern(3000, 1))
      XCTAssertEqual(m.put(file, 0, [1, 2, 3]), .failure(.status(.readOnly)))
      XCTAssertEqual(m.make(m.volume.root, "new"), .failure(.status(.readOnly)))
      XCTAssertEqual(m.remove(m.volume.root, "new"), .status(.readOnly))
      XCTAssertNil(m.volume.sync(m.volume.root))
    }
    XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: image)), before)
    // Once checked by exfatprogs it is writable again.
    _ = try tools.repair(image)
    let m = try ExFatMount(exfat: image)
    XCTAssertFalse(m.system.readOnly)
    XCTAssertEqual(m.get(m.node("written before the cable was pulled.txt")!), pattern(3000, 1))
    // And an explicitly read-only mount of a clean volume writes nothing.
    let quiet = try ExFatMount(exfat: image, readOnly: true)
    XCTAssertEqual(quiet.make(quiet.volume.root, "x"), .failure(.status(.readOnly)))
    XCTAssertEqual(quiet.media.writes, 0)
  }

  /// A long run of random changes, mirrored in a model: after each batch
  /// the volume reads as the model, exfatprogs finds it consistent and the
  /// eager reader agrees.
  func testRandomChangesAgainstAModel() throws {
    for (cluster, bytes) in [("512", 32 * megabyte), ("4K", 48 * megabyte)] {
      let image = try tools.format("random", cluster: cluster, bytes: bytes)
      let freshRoot = try rootClusters(image)
      let freshUse: Int = try {
        let fresh = try ExFatFileSystem(ImageMedia(path: image)!, readOnly: true).statistics()
        return Int(fresh.totalBlocks - fresh.freeBlocks)
      }()
      var random = SystemRandomNumberGenerator()
      var model: [String: [UInt8]?] = [:]
      var counter = 0
      func directories() -> [String] { [""] + model.filter { $0.value == nil }.keys.sorted() }
      func files() -> [String] { model.filter { $0.value != nil }.keys.sorted() }
      func split(_ path: String) -> (parent: String, leaf: String) {
        guard let cut = path.lastIndex(of: "/") else { return ("", path) }
        return (String(path[..<cut]), String(path[path.index(after: cut)...]))
      }
      func fresh(_ kind: String) -> String {
        counter += 1
        let pad = String(repeating: "é", count: Int.random(in: 0...40, using: &random))
        return "\(kind) \(counter)\(pad)"
      }
      for round in 0..<6 {
        let fs = try ExFatFileSystem(ImageMedia(path: image)!)
        XCTAssertFalse(fs.readOnly)
        func find(_ path: String) throws -> UInt64 {
          try path.split(separator: "/").reduce(1) {
            try fs.lookup(parent: $0, name: Array($1.utf8))
          }
        }
        for _ in 0..<400 {
          fs.trim()
          switch Int.random(in: 0..<12, using: &random) {
          case 0, 1:
            let parent = directories().randomElement(using: &random)!
            let leaf = fresh("file")
            _ = try fs.create(parent: try find(parent), name: utf8(leaf), directory: false)
            model[parent.isEmpty ? leaf : parent + "/" + leaf] = []
          case 2:
            let parent = directories().randomElement(using: &random)!
            guard parent.split(separator: "/").count < 4 else { continue }
            let leaf = fresh("folder")
            _ = try fs.create(parent: try find(parent), name: utf8(leaf), directory: true)
            model[parent.isEmpty ? leaf : parent + "/" + leaf] = .some(nil)
          case 3, 4, 5:
            guard let path = files().randomElement(using: &random) else { continue }
            var content = model[path]!!
            guard content.count < 200_000 else { continue }
            let append = Bool.random(using: &random)
            let at = append ? content.count : Int.random(in: 0...(content.count + 20_000), using: &random)
            let piece = pattern(Int.random(in: 1...60_000, using: &random), counter)
            counter += 1
            XCTAssertEqual(
              try fs.write(try find(path), offset: append ? .max : UInt64(at), bytes: piece),
              piece.count)
            if at > content.count { content += [UInt8](repeating: 0, count: at - content.count) }
            let overlap = min(content.count - at, piece.count)
            content.replaceSubrange(at..<(at + overlap), with: piece[..<overlap])
            content += piece[overlap...]
            model[path] = content
          case 6:
            guard let path = files().randomElement(using: &random) else { continue }
            var content = model[path]!!
            let size = Int.random(in: 0...min(content.count * 2 + 5000, 300_000), using: &random)
            try fs.resize(try find(path), to: UInt64(size))
            if size < content.count {
              content.removeSubrange(size...)
            } else {
              content += [UInt8](repeating: 0, count: size - content.count)
            }
            model[path] = content
          case 7, 8:
            guard let path = files().randomElement(using: &random) else { continue }
            let (parent, leaf) = split(path)
            try fs.remove(parent: try find(parent), name: utf8(leaf))
            model[path] = nil
          case 9:
            guard let path = directories().dropFirst().randomElement(using: &random) else {
              continue
            }
            let (parent, leaf) = split(path)
            let holds = model.keys.contains { $0.hasPrefix(path + "/") }
            do {
              try fs.remove(parent: try find(parent), name: utf8(leaf))
              XCTAssertFalse(holds)
              model[path] = nil
            } catch let failure as FsFailure {
              XCTAssertEqual(failure.status, .notEmpty)
              XCTAssertTrue(holds)
            }
          default:
            guard let path = model.keys.sorted().randomElement(using: &random) else { continue }
            let isDirectory = model[path]! == nil
            let (parent, leaf) = split(path)
            let target = directories().randomElement(using: &random)!
            if isDirectory, target == path || target.hasPrefix(path + "/") { continue }
            // Onto a new name, or onto a file that is there.
            var newLeaf = fresh("moved")
            if !isDirectory, Bool.random(using: &random),
              let victim = files().filter({ split($0).parent == target && $0 != path })
                .randomElement(using: &random)
            {
              newLeaf = split(victim).leaf
            }
            try fs.rename(
              parent: try find(parent), name: utf8(leaf), to: try find(target),
              newName: utf8(newLeaf))
            let destination = target.isEmpty ? newLeaf : target + "/" + newLeaf
            for (key, value) in model where key == path || key.hasPrefix(path + "/") {
              model[key] = nil
              model[destination + key.dropFirst(path.count)] = value
            }
          }
        }
        try fs.sync()
        XCTAssertEqual(try exfatTree(fs), model, "\(cluster) round \(round)")
        let checked = try tools.check(image)
        XCTAssertTrue(checked.clean, "\(cluster) round \(round): \(checked.report)")
        XCTAssertEqual(try exfatTree(image), model, "\(cluster) round \(round)")
      }
      // Nothing is left marked that no file owns: with every name removed
      // the volume uses what it did when fresh, and the root directory's
      // growth.
      let fs = try ExFatFileSystem(ImageMedia(path: image)!)
      for path in model.keys.sorted(by: { $0.count > $1.count }).sorted(by: {
        $0.split(separator: "/").count > $1.split(separator: "/").count
      }) {
        let (parent, leaf) = split(path)
        let directory = try parent.split(separator: "/").reduce(1) {
          try fs.lookup(parent: $0, name: Array($1.utf8))
        }
        try fs.remove(parent: directory, name: utf8(leaf))
      }
      try fs.sync()
      let used = try fs.statistics()
      XCTAssertEqual(
        Int(used.totalBlocks - used.freeBlocks) - (try rootClusters(image)),
        freshUse - freshRoot, "cluster \(cluster)")
      XCTAssertTrue(try tools.check(image).clean)
    }
  }
}
