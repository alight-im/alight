import Foundation
import TRFS
import TarwinFAT
import TarwinFsWire
import TarwinReadOnlyFS
import XCTest

private let formats: [(name: String, options: [String], kibibytes: Int, kind: FatKind)] = [
  ("fat12", ["-F", "12"], 1440, .fat12),
  ("fat16", ["-F", "16", "-s", "1"], 4200, .fat16),
  ("fat32", ["-F", "32", "-s", "1"], 34000, .fat32),
]

/// The writable FAT server against the kernel's `ServerVolume` and against
/// dosfstools and mtools, which did not come from this code.
final class WritableFatTests: XCTestCase {
  var tools: FatTools!
  private func verifyFat(
    _ image: String, _ model: [String: [UInt8]?], _ touched: Set<String>, _ what: String
  ) throws {
    try verifyTree(FatFileSystem(ImageMedia(path: image)!, readOnly: true), model, touched, what)
  }
  override func setUpWithError() throws { tools = try FatTools() }
  override func tearDown() { tools?.remove() }

  /// What we write, dosfstools finds consistent and mtools reads back; what
  /// mtools writes, we read back.
  func testAgreesWithDosfstoolsAndMtools() throws {
    for format in formats {
      let image = try tools.format(format.name, format.options, kibibytes: format.kibibytes)
      let photo = pattern(70_000, 1), notes = pattern(900, 2), log = pattern(5000, 3)
      do {
        let m = try FatMount(image)
        XCTAssertEqual(m.system.kind, format.kind)
        let root = m.volume.root
        let album = try m.make(root, "Photos 2026", directory: true).get()
        let file = try m.make(album, "Summer holiday in the mountains.jpeg").get()
        // In pieces, the last by append.
        XCTAssertEqual(try m.put(file, 0, Array(photo[..<30_000])).get(), 30_000)
        XCTAssertEqual(try m.put(file, 30_000, Array(photo[30_000..<50_000])).get(), 20_000)
        XCTAssertEqual(try m.put(file, .max, Array(photo[50_000...])).get(), 20_000)
        let short = try m.make(root, "NOTES.TXT").get()
        XCTAssertEqual(try m.put(short, 0, notes).get(), 900)
        let lower = try m.make(root, "readme.md").get()
        XCTAssertEqual(try m.put(lower, 0, log).get(), 5000)
        // Enough names to make the directory grow past its first cluster.
        for index in 0..<60 {
          let entry = try m.make(album, "picture number \(index) of the set.raw").get()
          XCTAssertEqual(try m.put(entry, 0, pattern(300, index)).get(), 300)
        }
        for index in stride(from: 0, to: 60, by: 2) {
          XCTAssertNil(m.remove(album, "picture number \(index) of the set.raw"))
        }
        let world = try m.make(root, "Ünïcödé — 日本語 🎈.txt").get()
        XCTAssertEqual(try m.put(world, 0, notes).get(), 900)
        let doomed = try m.make(root, "shrinks.bin").get()
        XCTAssertEqual(try m.put(doomed, 0, photo).get(), 70_000)
        XCTAssertNil(m.volume.resize(doomed, to: 1234))
        XCTAssertNil(m.volume.resize(short, to: 4000))
        XCTAssertNil(m.rename(root, "readme.md", album, "Read me first.md"))
        let sub = try m.make(album, "Nested folder", directory: true).get()
        _ = try m.make(sub, "inner.txt").get()
        XCTAssertNil(m.rename(album, "Nested folder", root, "Moved folder"))
        XCTAssertNil(m.volume.sync(root))
      }
      let (status, report) = try tools.run("fsck.fat", ["-n", image])
      XCTAssertEqual(status, 0, "\(format.name): \(String(decoding: report, as: UTF8.self))")
      func theirs(_ path: String) throws -> [UInt8] {
        let (status, out) = try tools.run("mcopy", ["-i", image, "::" + path, "-"])
        XCTAssertEqual(status, 0, path)
        return Array(out)
      }
      XCTAssertEqual(try theirs("/Photos 2026/Summer holiday in the mountains.jpeg"), photo)
      XCTAssertEqual(try theirs("/NOTES.TXT"), notes + [UInt8](repeating: 0, count: 3100))
      XCTAssertEqual(try theirs("/Photos 2026/Read me first.md"), log)
      XCTAssertEqual(try theirs("/shrinks.bin"), Array(photo[..<1234]))
      XCTAssertEqual(try theirs("/Photos 2026/picture number 7 of the set.raw"), pattern(300, 7))
      XCTAssertEqual(try theirs("/Moved folder/inner.txt"), [])
      XCTAssertNotEqual(
        try tools.run("mcopy", ["-i", image, "::/Photos 2026/picture number 8 of the set.raw", "-"])
          .0, 0)

      // The other direction.
      let source = tools.path("source")
      try Data(photo).write(to: URL(fileURLWithPath: source))
      XCTAssertEqual(try tools.run("mmd", ["-i", image, "::/From Tools"]).0, 0)
      XCTAssertEqual(
        try tools.run(
          "mcopy", ["-i", image, source, "::/From Tools/A long name written by mtools.bin"]
        ).0, 0)
      XCTAssertEqual(try tools.run("mcopy", ["-i", image, source, "::/From Tools/lower.dat"]).0, 0)
      let m = try FatMount(image)
      XCTAssertFalse(m.system.readOnly)
      XCTAssertEqual(
        m.names(m.node("From Tools")!), ["A long name written by mtools.bin", "lower.dat"])
      XCTAssertEqual(m.get(m.node("from tools/a LONG name written by MTOOLS.bin")!), photo)
      XCTAssertEqual(m.get(m.node("From Tools/lower.dat")!), photo)
      XCTAssertEqual(m.get(m.node("Ünïcödé — 日本語 🎈.txt")!), notes)
      XCTAssertEqual(m.names(m.node("Photos 2026")!)?.count, 32)
      XCTAssertEqual(
        m.names(m.volume.root),
        ["From Tools", "Moved folder", "NOTES.TXT", "Photos 2026", "shrinks.bin",
          "Ünïcödé — 日本語 🎈.txt"].sorted())
    }
  }

  /// Names are one name whatever their case, and the format's rules for
  /// names and trees hold.
  func testNamesAndTreeRules() throws {
    let image = try tools.format("rules", ["-F", "16", "-s", "1"], kibibytes: 4200)
    let m = try FatMount(image)
    let root = m.volume.root
    let file = try m.make(root, "Report Final.txt").get()
    XCTAssertEqual(m.node("REPORT FINAL.TXT"), file)
    XCTAssertEqual(m.node("REPORT~1.TXT"), file, "the generated short name names it too")
    XCTAssertEqual(m.make(root, "report final.TXT"), .failure(.status(.exists)))
    for bad in ["a:b", "what?", "trailing.", "trailing ", "star*", "quo\"te"] {
      XCTAssertEqual(m.make(root, bad), .failure(.status(.invalid)), bad)
    }
    // Similar long names get distinct short names: all stay reachable.
    var made: [UInt64] = []
    for index in 0..<40 { made.append(try m.make(root, "Report Final (\(index)).txt").get()) }
    XCTAssertEqual(Set(made).count, 40)
    for index in 0..<40 { XCTAssertEqual(m.node("report final (\(index)).txt"), made[index]) }

    let a = try m.make(root, "a", directory: true).get()
    let b = try m.make(a, "b", directory: true).get()
    XCTAssertEqual(m.remove(root, "a"), .status(.notEmpty))
    XCTAssertEqual(m.rename(root, "a", b, "inside itself"), .status(.invalid))
    XCTAssertEqual(m.remove(root, "missing"), .status(.notFound))
    // A node keeps its number when its name moves, and its data follows.
    XCTAssertEqual(try m.put(file, 0, pattern(2000, 9)).get(), 2000)
    XCTAssertNil(m.rename(root, "Report Final.txt", b, "kept.txt"))
    XCTAssertEqual(m.node("a/b/kept.txt"), file)
    XCTAssertNil(m.node("Report Final.txt"))
    XCTAssertEqual(m.get(file), pattern(2000, 9))
    // Only the case of a name changes.
    XCTAssertNil(m.rename(b, "kept.txt", b, "KEPT.txt"))
    XCTAssertEqual(m.names(b), ["KEPT.txt"])
    // A rename onto a file replaces it; the name never stops naming data.
    let other = try m.make(b, "target.txt").get()
    XCTAssertEqual(try m.put(other, 0, pattern(9000, 4)).get(), 9000)
    let free = try m.volume.statistics().get().freeBlocks
    XCTAssertNil(m.rename(b, "KEPT.txt", b, "target.txt"))
    XCTAssertEqual(m.names(b), ["target.txt"])
    XCTAssertEqual(m.get(m.node("a/b/target.txt")!), pattern(2000, 9))
    XCTAssertGreaterThan(
      try m.volume.statistics().get().freeBlocks, free, "the replaced file's clusters are free")
    // A moved directory's parent entry follows it.
    XCTAssertNil(m.rename(a, "b", root, "b moved"))
    XCTAssertNil(m.volume.sync(root))
    XCTAssertEqual(try tools.run("fsck.fat", ["-n", image]).0, 0)
    XCTAssertEqual(m.remove(root, "a"), nil)
    XCTAssertNil(m.node("a"))
  }

  /// The A.5 rename modes over the wire: no-replace fails only where the
  /// destination exists, replace displaces a file, and an exchange is
  /// unsupported rather than emulated on a format that cannot swap two
  /// names without a partial-change window.
  func testRenameModes() throws {
    let image = try tools.format("modes", ["-F", "32"], kibibytes: 34000)
    let m = try FatMount(image)
    let root = m.volume.root
    let first = try m.make(root, "first.txt").get()
    XCTAssertEqual(try m.put(first, 0, pattern(100, 3)).get(), 100)
    let second = try m.make(root, "second.txt").get()
    XCTAssertEqual(try m.put(second, 0, pattern(200, 5)).get(), 200)

    // No-replace onto an existing name fails and changes nothing.
    XCTAssertEqual(
      m.rename(root, "first.txt", root, "second.txt", mode: .noReplace), .status(.exists))
    XCTAssertEqual(m.get(m.node("first.txt")!), pattern(100, 3))
    XCTAssertEqual(m.get(m.node("second.txt")!), pattern(200, 5))
    // No-replace onto an absent name moves.
    XCTAssertNil(m.rename(root, "first.txt", root, "moved.txt", mode: .noReplace))
    XCTAssertNil(m.node("first.txt"))
    XCTAssertEqual(m.get(m.node("moved.txt")!), pattern(100, 3))
    // Replace onto an existing file still displaces it.
    XCTAssertNil(m.rename(root, "moved.txt", root, "second.txt"))
    XCTAssertEqual(m.get(m.node("second.txt")!), pattern(100, 3))
    // Even when a client sends the exact same-name operation the namespace
    // layer would normally answer itself, no-replace still tells the truth
    // about the occupied destination; replace is already a no-op.
    XCTAssertEqual(
      m.rename(root, "second.txt", root, "second.txt", mode: .noReplace), .status(.exists))
    XCTAssertNil(m.rename(root, "second.txt", root, "second.txt", mode: .replace))
    // Exchange of one exact link with itself is already complete and needs
    // no format operation; exchanging distinct names remains unsupported,
    // never emulated.
    XCTAssertNil(m.rename(root, "second.txt", root, "second.txt", mode: .exchange))
    _ = try m.make(root, "third.txt").get()
    XCTAssertEqual(
      m.rename(root, "second.txt", root, "third.txt", mode: .exchange), .status(.unsupported))
    XCTAssertNil(m.volume.sync(root))
    XCTAssertEqual(try tools.run("fsck.fat", ["-n", image]).0, 0)
  }

  /// A full volume takes what fits and says so; nothing is lost and space
  /// comes back when files go.
  func testFullVolume() throws {
    let image = try tools.format("full", ["-F", "12"], kibibytes: 1440)
    let m = try FatMount(image)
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
    XCTAssertNil(m.remove(root, "big.bin"))
    XCTAssertEqual(
      try m.volume.statistics().get().freeBlocks,
      total.freeBlocks - UInt64((10_000 + Int(total.blockBytes) - 1) / Int(total.blockBytes)))
    XCTAssertNil(m.volume.sync(root))
    XCTAssertEqual(try tools.run("fsck.fat", ["-n", image]).0, 0)
  }

  /// A volume another system left in use is served, and not changed.
  func testVolumeLeftInUseIsReadOnly() throws {
    let image = try tools.format("dirty", ["-F", "32", "-s", "1"], kibibytes: 34000)
    do {
      let m = try FatMount(image)
      let file = try m.make(m.volume.root, "written before the cable was pulled.txt").get()
      XCTAssertEqual(try m.put(file, 0, pattern(3000, 1)).get(), 3000)
      // No sync: the medium goes away with the in-use mark on it.
    }
    let before = try Data(contentsOf: URL(fileURLWithPath: image))
    do {
      let m = try FatMount(image)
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
    // Once checked by dosfstools it is writable again.
    XCTAssertLessThan(try tools.run("fsck.fat", ["-a", image]).0, 2)
    let m = try FatMount(image)
    XCTAssertFalse(m.system.readOnly)
    // And an explicitly read-only mount of a clean volume writes nothing.
    let quiet = try FatMount(image, readOnly: true)
    XCTAssertEqual(quiet.make(quiet.volume.root, "x"), .failure(.status(.readOnly)))
    XCTAssertEqual(quiet.media.writes, 0)
  }

  /// Power is cut at every write the server makes during a run of changes.
  /// Whatever the cut, dosfstools can repair the volume, and every file the
  /// interrupted change did not name is whole.
  func testPowerCutAtEveryWrite() throws {
    for format in formats {
      let pristine = try tools.format(format.name, format.options, kibibytes: format.kibibytes)
      let original = try Data(contentsOf: URL(fileURLWithPath: pristine))
      let image = tools.path("cut")
      var cut = 0, finished = false, checked = 0
      // Every write on the small volumes, every third on the large one.
      let step = format.kind == .fat32 ? 3 : 1
      while !finished {
        try original.write(to: URL(fileURLWithPath: image))
        var model: [String: [UInt8]?] = [:]
        var touched: Set<String> = []
        do {
          let media = ImageMedia(path: image)!
          media.cutAt = cut
          let fs = try FatFileSystem(media)
          do {
            try changeScript(fs, &model, &touched)
            finished = true
          } catch let failure as FatFailure {
            XCTAssertEqual(failure.status, .io, "cut \(cut)")
            XCTAssertTrue(fs.broken)
            XCTAssertThrowsError(try fs.create(parent: 1, name: Array("after".utf8), directory: false))
          }
        }
        // Before any repair the volume reads, read-only where the format
        // can mark itself in use.
        try verifyFat(image, model, touched, "\(format.name) cut \(cut) unrepaired")
        let (status, report) = try tools.run("fsck.fat", ["-a", image])
        XCTAssertLessThan(
          status, 2, "\(format.name) cut \(cut): \(String(decoding: report, as: UTF8.self))")
        try verifyFat(image, model, touched, "\(format.name) cut \(cut) repaired")
        // A directory caught between its two names takes dosfstools more
        // than one pass: it empties the older entry, then drops it, then
        // drops what is left of its long name.
        var passes = 1
        var (again, second) = try tools.run("fsck.fat", ["-n", image])
        while again != 0, passes < 4 {
          _ = try tools.run("fsck.fat", ["-a", image])
          (again, second) = try tools.run("fsck.fat", ["-n", image])
          passes += 1
        }
        XCTAssertEqual(
          again, 0,
          "\(format.name) cut \(cut): \(String(decoding: report + second, as: UTF8.self))")
        try verifyFat(image, model, touched, "\(format.name) cut \(cut) repaired fully")
        checked += 1
        cut += step
      }
      XCTAssertGreaterThan(checked, 40, "the run makes many writes to cut")
    }
  }
}

/// Zero-range allocation over the A.5 server, on a small but well-formed
/// FAT12 image written directly here so this behavior does not depend on
/// dosfstools being installed.
final class WritableFatAllocationTests: XCTestCase {
  private func image() throws -> String {
    let path = FileManager.default.temporaryDirectory
      .appendingPathComponent("trfs-fat-allocate-\(UUID().uuidString).img").path
    func put(_ bytes: inout [UInt8], _ at: Int, _ value: Int, _ count: Int) {
      for index in 0..<count {
        bytes[at + index] = UInt8(truncatingIfNeeded: value >> (index * 8))
      }
    }
    var bytes = [UInt8](repeating: 0, count: 100 * 512)
    bytes[0] = 0xeb
    bytes[1] = 0x3c
    bytes[2] = 0x90
    put(&bytes, 11, 512, 2)
    bytes[13] = 1
    put(&bytes, 14, 1, 2)
    bytes[16] = 1
    put(&bytes, 17, 16, 2)
    put(&bytes, 19, 100, 2)
    bytes[21] = 0xf8
    put(&bytes, 22, 1, 2)
    bytes[510] = 0x55
    bytes[511] = 0xaa
    bytes[512] = 0xf8
    bytes[513] = 0xff
    bytes[514] = 0xff
    try Data(bytes).write(to: URL(fileURLWithPath: path))
    return path
  }

  func testZeroRangeZeroesOnlyInsideTheFileAndOtherModesStayTruthful() throws {
    let path = try image()
    defer { try? FileManager.default.removeItem(atPath: path) }
    let mount = try FatMount(path)
    let root = mount.volume.root
    let file = try mount.make(root, "zero.bin").get()
    let original = pattern(10_000, 12)
    XCTAssertEqual(try mount.put(file, 0, original).get(), original.count)

    XCTAssertNil(mount.volume.allocate(file, at: 1000, length: 5000, options: 2))
    var expected = original
    expected.replaceSubrange(1000..<6000, with: [UInt8](repeating: 0, count: 5000))
    XCTAssertEqual(mount.get(file), expected)

    XCTAssertNil(mount.volume.allocate(file, at: 9000, length: 5000, options: 2))
    expected.replaceSubrange(9000..<10_000, with: [UInt8](repeating: 0, count: 1000))
    XCTAssertEqual(mount.get(file), expected, "zeroing past EOF neither grows nor changes EOF")

    XCTAssertNil(mount.volume.allocate(file, at: 100, length: 100, options: 0))
    XCTAssertEqual(
      mount.volume.allocate(file, at: 10_000, length: 100, options: 0), .status(.unsupported))
    XCTAssertEqual(
      mount.volume.allocate(file, at: 100, length: 100, options: 1), .status(.unsupported))
    XCTAssertNil(mount.volume.allocate(file, at: 10_000, length: 100, options: 1))
    XCTAssertEqual(mount.get(file), expected)
  }

  func testCloneWithoutBackingPrimitiveIsUnsupportedAndCopiesNothingImplicitly() throws {
    let path = try image()
    defer { try? FileManager.default.removeItem(atPath: path) }
    let mount = try FatMount(path)
    let root = mount.volume.root
    let source = try mount.make(root, "source.bin").get()
    let destination = try mount.make(root, "destination.bin").get()
    XCTAssertEqual(try mount.put(source, 0, [1, 2, 3]).get(), 3)
    XCTAssertEqual(try mount.put(destination, 0, [9, 9, 9]).get(), 3)
    XCTAssertEqual(mount.volume.clone(into: destination, from: source), .status(.unsupported))
    XCTAssertEqual(mount.get(destination, 0, 3), [9, 9, 9])
  }
}
