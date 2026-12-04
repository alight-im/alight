import Foundation
import TarwinExFAT
import TarwinFsWire
import TarwinReadOnlyFS
import XCTest

private let interopFormats: [(name: String, cluster: String, bytes: Int)] = [
  ("small clusters", "512", 8 << 20), ("default", "4K", 64 << 20),
]

/// exfat-fuse, an independent exFAT implementation that shares no code
/// with this package or with exfatprogs: what it writes the server and the
/// eager reader must read, and what the server writes it must read. The
/// implementation is a fuse file system of the libfuse2 generation, whose
/// unprivileged mount path is broken on some machines, so the image is
/// mounted through a loop device as root with non-interactive sudo, with
/// the umask and allow_other options that leave the tree writable by the
/// test's own user. Machines without the implementation or without
/// passwordless sudo skip, exactly as the exfatprogs parity tests do.
final class FuseExfat {
  let tools: FatTools
  private var loop: String?
  /// A probe mount established that this machine can serve one.
  init() throws {
    tools = try FatTools(
      ["sudo", "losetup", "umount", "mount.exfat-fuse", "mkfs.exfat"],
      package: "exfat-fuse, exfatprogs and sudo")
    let (status, _) = try tools.run("sudo", ["-n", "true"])
    guard status == 0 else { throw XCTSkip("passwordless sudo required for the loop mount") }
    let probe = try format()
    let point = tools.path("probe-mount")
    try FileManager.default.createDirectory(atPath: point, withIntermediateDirectories: false)
    try mount(probe, point)
    unmount(point)
  }
  func remove() { tools.remove() }
  func path(_ name: String) -> String { tools.path(name) }

  func format(cluster: String = "4K", bytes: Int = 32 << 20) throws -> String {
    let image = tools.path(UUID().uuidString + ".img")
    guard FileManager.default.createFile(atPath: image, contents: nil),
      let handle = FileHandle(forWritingAtPath: image)
    else { throw XCTSkip("no room for an image") }
    try handle.truncate(atOffset: UInt64(bytes))
    try handle.close()
    let (status, out) = try tools.run("mkfs.exfat", ["-c", cluster, image])
    guard status == 0 else {
      throw XCTSkip("mkfs.exfat failed: \(String(decoding: out, as: UTF8.self))")
    }
    return image
  }

  /// Whether `point` is a fuse mount: the proof that what the test writes
  /// goes through exfat-fuse rather than into an empty directory.
  private func isMounted(_ point: String) -> Bool {
    guard let mounts = try? String(contentsOfFile: "/proc/mounts") else { return false }
    return mounts.split(separator: "\n").contains {
      let fields = $0.split(separator: " ")
      return fields.count > 2 && fields[1] == point && fields[2] == "fuseblk"
    }
  }

  /// Mounts `image` at `point` through a loop device. A failure of the
  /// mount itself skips: the implementation is present but this machine
  /// cannot run it.
  func mount(_ image: String, _ point: String) throws {
    let (attached, device) = try tools.run(
      "sudo", ["-n", "losetup", "-f", "--show", image])
    let loop = String(decoding: device, as: UTF8.self).trimmingCharacters(
      in: .whitespacesAndNewlines)
    guard attached == 0, loop.hasPrefix("/dev/") else {
      throw XCTSkip("losetup failed: \(String(decoding: device, as: UTF8.self))")
    }
    let (status, out) = try tools.run(
      "sudo", ["-n", "mount.exfat-fuse", "-o", "umask=0000,allow_other", loop, point])
    guard status == 0 else {
      _ = try? tools.run("sudo", ["-n", "losetup", "-d", loop])
      throw XCTSkip("mount.exfat-fuse failed: \(String(decoding: out, as: UTF8.self))")
    }
    var mounted = false
    for _ in 0..<40 {
      if isMounted(point) { mounted = true; break }
      Thread.sleep(forTimeInterval: 0.05)
    }
    guard mounted else {
      _ = try? tools.run("sudo", ["-n", "umount", point])
      _ = try? tools.run("sudo", ["-n", "losetup", "-d", loop])
      throw XCTSkip("an exfat-fuse mount never appeared")
    }
    self.loop = loop
  }

  func unmount(_ point: String) {
    // The image must be final when the test reads it, so wait for the
    // plain unmount to take before detaching the loop device.
    for _ in 0..<40 {
      if !isMounted(point) { break }
      _ = try? tools.run("sudo", ["-n", "umount", point])
      Thread.sleep(forTimeInterval: 0.05)
    }
    if let loop {
      _ = try? tools.run("sudo", ["-n", "losetup", "-d", loop])
      self.loop = nil
    }
  }

  /// The tree a mounted volume shows, read back through exfat-fuse:
  /// directories map to nil, files to their bytes.
  func tree(_ point: String) throws -> [String: [UInt8]?] {
    var found: [String: [UInt8]?] = [:]
    func visit(_ absolute: String, _ prefix: String) throws {
      let names = try FileManager.default.contentsOfDirectory(atPath: absolute).sorted()
      for name in names {
        let path = absolute + "/" + name, here = prefix + name
        var directory: ObjCBool = false
        _ = FileManager.default.fileExists(atPath: path, isDirectory: &directory)
        if directory.boolValue {
          found[here] = .some(nil)
          try visit(path, here + "/")
        } else {
          found[here] = Array(try Data(contentsOf: URL(fileURLWithPath: path)))
        }
      }
    }
    try visit(point, "")
    return found
  }
}

final class WritableExFatInteropTests: XCTestCase {
  var tools: ExFatTools!
  var fuse: FuseExfat!
  override func setUpWithError() throws {
    tools = try ExFatTools()
    fuse = try FuseExfat()
  }
  override func tearDown() {
    fuse?.remove()
    tools?.remove()
  }

  /// A tree exfat-fuse wrote — nested directories, empty and multi-cluster
  /// files, long and unicode names — reads back byte for byte through the
  /// eager reader and through the writable server, and exfatprogs finds
  /// the volume consistent.
  func testWhatExfatFuseWritesTheServerAndTheEagerReaderRead() throws {
    for format in interopFormats {
      let image = try fuse.format(cluster: format.cluster, bytes: format.bytes)
      let point = fuse.path("mnt")
      try FileManager.default.createDirectory(atPath: point, withIntermediateDirectories: false)
      try fuse.mount(image, point)
      var expected: [String: [UInt8]?] = [:]
      do {
        let fm = FileManager.default
        let album = point + "/Photos 2026"
        try fm.createDirectory(atPath: album, withIntermediateDirectories: false)
        expected["Photos 2026"] = .some(nil)
        let photo = pattern(700_000, 1), notes = pattern(900, 2), log = pattern(5000, 3)
        try Data(photo).write(to: URL(fileURLWithPath: album + "/Summer holiday.jpeg"))
        expected["Photos 2026/Summer holiday.jpeg"] = photo
        try Data(notes).write(to: URL(fileURLWithPath: point + "/NOTES.TXT"))
        expected["NOTES.TXT"] = notes
        try Data(log).write(to: URL(fileURLWithPath: point + "/readme.md"))
        expected["readme.md"] = log
        try Data().write(to: URL(fileURLWithPath: point + "/empty.bin"))
        expected["empty.bin"] = []
        let world = point + "/Ünïcödé — 日本語 🎈.txt"
        try Data(notes).write(to: URL(fileURLWithPath: world))
        expected["Ünïcödé — 日本語 🎈.txt"] = notes
        let long = String(repeating: "a very long name ", count: 14) + "of 255 units.bin"
        try Data(log).write(to: URL(fileURLWithPath: album + "/" + long))
        expected["Photos 2026/" + long] = log
        // Enough files to grow the directory past one cluster, with the
        // large ones interleaved so their chains cannot all be contiguous.
        for index in 0..<60 {
          let bytes = pattern(300 + 977 * (index % 5), index)
          try Data(bytes).write(
            to: URL(fileURLWithPath: album + "/picture number \(index) of the set.raw"))
          expected["Photos 2026/picture number \(index) of the set.raw"] = bytes
          if index % 3 == 0 {
            let big = pattern(40_000, index + 71)
            let name = "interleaved \(index).bin"
            try Data(big).write(to: URL(fileURLWithPath: point + "/" + name))
            expected[name] = big
          }
        }
        let nested = album + "/Nested folder/Deep"
        try fm.createDirectory(atPath: nested, withIntermediateDirectories: true)
        expected["Photos 2026/Nested folder"] = .some(nil)
        expected["Photos 2026/Nested folder/Deep"] = .some(nil)
        try Data(notes).write(to: URL(fileURLWithPath: nested + "/inner.txt"))
        expected["Photos 2026/Nested folder/Deep/inner.txt"] = notes
        // Rewriting part of a file and truncating it through the host.
        let handle = try FileHandle(
          forWritingTo: URL(fileURLWithPath: point + "/readme.md"))
        try handle.seek(toOffset: 1000)
        try handle.write(contentsOf: notes)
        try handle.truncate(atOffset: 1900)
        try handle.close()
        expected["readme.md"] = Array(log[..<1000]) + notes
      }
      fuse.unmount(point)
      let checked = try tools.check(image)
      XCTAssertTrue(checked.clean, "\(format.name): \(checked.report)")
      XCTAssertEqual(try exfatTree(image), expected, "\(format.name): the eager reader")
      let m = try ExFatMount(exfat: image, readOnly: true)
      XCTAssertEqual(try exfatTree(m.system), expected, "\(format.name): the server")
      try FileManager.default.removeItem(atPath: point)
    }
  }

  /// A tree the writable server wrote reads back byte for byte through
  /// exfat-fuse.
  func testWhatTheServerWritesExfatFuseReads() throws {
    for format in interopFormats {
      let image = try fuse.format(cluster: format.cluster, bytes: format.bytes)
      var expected: [String: [UInt8]?] = [:]
      do {
        let m = try ExFatMount(exfat: image)
        let root = m.volume.root
        let photo = pattern(700_000, 1), notes = pattern(900, 2), log = pattern(5000, 3)
        let album = try m.make(root, "Photos 2026", directory: true).get()
        expected["Photos 2026"] = .some(nil)
        let file = try m.make(album, "Summer holiday.jpeg").get()
        // Written in pieces and by append, interleaved with another file.
        let other = try m.make(root, "interleaved.bin").get()
        XCTAssertEqual(try m.put(file, 0, Array(photo[..<300_000])).get(), 300_000)
        XCTAssertEqual(try m.put(other, 0, Array(photo[..<200_000])).get(), 200_000)
        XCTAssertEqual(try m.put(file, 300_000, Array(photo[300_000...])).get(), 400_000)
        XCTAssertEqual(try m.put(other, .max, Array(photo[200_000..<400_000])).get(), 200_000)
        expected["Photos 2026/Summer holiday.jpeg"] = photo
        expected["interleaved.bin"] = Array(photo[..<400_000])
        let short = try m.make(root, "NOTES.TXT").get()
        XCTAssertEqual(try m.put(short, 0, notes).get(), 900)
        expected["NOTES.TXT"] = notes
        let lower = try m.make(root, "readme.md").get()
        XCTAssertEqual(try m.put(lower, 0, log).get(), 5000)
        expected["readme.md"] = log
        for index in 0..<60 {
          let entry = try m.make(album, "picture number \(index) of the set.raw").get()
          let bytes = pattern(300 + 977 * (index % 5), index)
          XCTAssertEqual(try m.put(entry, 0, bytes).get(), bytes.count)
          expected["Photos 2026/picture number \(index) of the set.raw"] = bytes
        }
        let world = try m.make(root, "Ünïcödé — 日本語 🎈.txt").get()
        XCTAssertEqual(try m.put(world, 0, notes).get(), 900)
        expected["Ünïcödé — 日本語 🎈.txt"] = notes
        let long = String(repeating: "a very long name ", count: 14) + "of 255 units.bin"
        let far = try m.make(album, long).get()
        XCTAssertEqual(try m.put(far, 0, log).get(), 5000)
        expected["Photos 2026/" + long] = log
        let sub = try m.make(album, "Nested folder", directory: true).get()
        expected["Photos 2026/Nested folder"] = .some(nil)
        let inner = try m.make(sub, "inner.txt").get()
        XCTAssertEqual(try m.put(inner, 0, notes).get(), 900)
        expected["Photos 2026/Nested folder/inner.txt"] = notes
        // A sparse extension reads as zeros inside exFAT too.
        XCTAssertNil(m.volume.resize(short, to: 400_000))
        XCTAssertEqual(try m.put(short, 350_000, notes).get(), 900)
        expected["NOTES.TXT"] =
          notes + [UInt8](repeating: 0, count: 349_100) + notes
          + [UInt8](repeating: 0, count: 49_100)
        XCTAssertNil(m.volume.sync(root))
        XCTAssertEqual(try exfatTree(m.system), expected, "\(format.name): before the fuse read")
      }
      let point = fuse.path("mnt")
      try FileManager.default.createDirectory(atPath: point, withIntermediateDirectories: false)
      try fuse.mount(image, point)
      let readBack = try fuse.tree(point)
      fuse.unmount(point)
      XCTAssertEqual(readBack, expected, "\(format.name): through exfat-fuse")
      try FileManager.default.removeItem(atPath: point)
    }
  }
}
