import Foundation
import TarwinFAT
import XCTest

struct Media: FatMedia {
  var data: [UInt8]
  var byteCount: UInt64 { UInt64(data.count) }
  func read(at: UInt64, count: Int) -> [UInt8]? {
    guard at <= byteCount, UInt64(count) <= byteCount - at else { return nil }
    return Array(data[Int(at)..<(Int(at) + count)])
  }
}
private let sector = 512
private let root = 35 * 512
private let first = 36 * 512
func sample() -> Media {
  var b = [UInt8](repeating: 0, count: 4200 * 512)
  func put(_ p: Int, _ v: Int) {
    b[p] = UInt8(truncatingIfNeeded: v)
    b[p + 1] = UInt8(truncatingIfNeeded: v >> 8)
  }
  b[510] = 0x55
  b[511] = 0xaa
  put(11, 512)
  b[13] = 1
  put(14, 1)
  b[16] = 2
  put(17, 16)
  put(19, 4200)
  b[21] = 0xf8
  put(22, 17)
  for p in [512, 18 * 512] {
    put(p, 0xfff8)
    put(p + 2, 0xffff)
    put(p + 4, 4)
    put(p + 8, 0xfff8)
  }
  b.replaceSubrange(root..<(root + 11), with: "README  TXT".utf8)
  b[root + 11] = 32
  put(root + 26, 2)
  put(root + 28, 518)
  b[first + 511] = 44
  b.replaceSubrange((first + 1024)..<(first + 1030), with: [1, 2, 3, 4, 5, 6])
  return Media(data: b)
}
/// VFAT long-name entries for `text`, ordered as they are on disk and
/// ending with a zeroed short-entry template whose first eleven bytes are
/// `short`.
private func vfatEntryBytes(_ text: String, short: [UInt8]) -> [UInt8] {
  var units = Array(text.utf16)
  let parts = (units.count + 12) / 13
  if units.count % 13 != 0 {
    units.append(0)
    while units.count % 13 != 0 { units.append(0xffff) }
  }
  var sum: UInt8 = 0
  for byte in short { sum = ((sum & 1) << 7) &+ (sum >> 1) &+ byte }
  var out: [UInt8] = []
  for part in stride(from: parts, through: 1, by: -1) {
    var entry = [UInt8](repeating: 0, count: 32)
    entry[0] = UInt8(part) | (part == parts ? 0x40 : 0)
    entry[11] = 0x0f
    entry[13] = sum
    for (offset, at) in [1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30].enumerated() {
      let unit = units[(part - 1) * 13 + offset]
      entry[at] = UInt8(unit & 0xff)
      entry[at + 1] = UInt8(unit >> 8)
    }
    out += entry
  }
  var entry = [UInt8](repeating: 0, count: 32)
  for index in 0..<11 { entry[index] = short[index] }
  return out + entry
}

/// The sample image with one Unicode long-named file in cluster 3.
private func longNameSample() -> Media {
  var m = sample()
  let short = Array("ANGSTR~1TXT".utf8)
  let entries = vfatEntryBytes("Ångström Notes.txt", short: short)
  let at = root + 32
  m.data.replaceSubrange(at..<(at + entries.count), with: entries)
  let shortAt = at + entries.count - 32
  m.data[shortAt + 11] = 0x20
  for index in 0..<2 {
    m.data[shortAt + 26 + index] = UInt8(truncatingIfNeeded: 3 >> (index * 8))
    m.data[shortAt + 28 + index] = UInt8(truncatingIfNeeded: 5 >> (index * 8))
  }
  for table in [512, 18 * 512] {
    m.data[table + 6] = 0xf8
    m.data[table + 7] = 0xff
  }
  m.data.replaceSubrange((first + 512)..<(first + 517), with: [9, 8, 7, 6, 5])
  return m
}

/// The sample image with a small directory whose long-named file's VFAT
/// entry set crosses from the directory's first cluster into its second.
private func boundaryLongNameSample() -> Media {
  var m = sample()
  func put(_ at: Int, _ value: Int, _ bytes: Int) {
    for index in 0..<bytes {
      m.data[at + index] = UInt8(truncatingIfNeeded: value >> (index * 8))
    }
  }
  func fat(_ cluster: Int, _ value: Int) {
    for table in [512, 18 * 512] { put(table + cluster * 2, value, 2) }
  }
  var directoryShort = [UInt8](repeating: 0x20, count: 11)
  directoryShort[0] = 68
  directoryShort[1] = 73
  directoryShort[2] = 82
  m.data.replaceSubrange((root + 32)..<(root + 43), with: directoryShort)
  m.data[root + 43] = 0x10
  put(root + 32 + 26, 3, 2)
  fat(3, 5)
  fat(5, 0xfff8)
  fat(6, 0xfff8)
  let firstDirectory = first + (3 - 2) * 512
  let secondDirectory = first + (5 - 2) * 512
  for slot in 0..<15 { m.data[firstDirectory + slot * 32] = 0xe5 }
  let entries = vfatEntryBytes("Boundary Notes.txt", short: Array("BOUNDR~1TXT".utf8))
  m.data.replaceSubrange((firstDirectory + 15 * 32)..<(firstDirectory + 16 * 32), with: entries[..<32])
  m.data.replaceSubrange(secondDirectory..<(secondDirectory + 64), with: entries[32..<96])
  let shortAt = secondDirectory + 32
  m.data[shortAt + 11] = 0x20
  put(shortAt + 26, 6, 2)
  put(shortAt + 28, 5, 2)
  m.data.replaceSubrange((first + (6 - 2) * 512)..<(first + (6 - 2) * 512 + 5), with: [2, 4, 6, 8, 10])
  return m
}

/// A small FAT12 image whose file chain uses entries on both nibble
/// parities: 2 → 3 → 4. The two allocation-table copies are independently
/// packed, as they are on media.
private func fat12Sample() -> Media {
  let root12 = 25 * 512
  let first12 = 26 * 512
  var b = [UInt8](repeating: 0, count: 4000 * 512)
  func put(_ at: Int, _ value: Int, _ bytes: Int) {
    for index in 0..<bytes {
      b[at + index] = UInt8(truncatingIfNeeded: value >> (index * 8))
    }
  }
  b[510] = 0x55
  b[511] = 0xaa
  put(11, 512, 2)
  b[13] = 1
  put(14, 1, 2)
  b[16] = 2
  put(17, 16, 2)
  put(19, 4000, 2)
  b[21] = 0xf8
  put(22, 12, 2)
  var m = Media(data: b)
  func fat12(_ cluster: Int, _ value: Int) {
    for table in [512, 13 * 512] {
      let at = table + cluster * 3 / 2
      if (cluster & 1) == 0 {
        m.data[at] = UInt8(value & 0xff)
        m.data[at + 1] = (m.data[at + 1] & 0xf0) | UInt8((value >> 8) & 0x0f)
      } else {
        m.data[at] = (m.data[at] & 0x0f) | UInt8((value & 0x0f) << 4)
        m.data[at + 1] = UInt8((value >> 4) & 0xff)
      }
    }
  }
  fat12(0, 0xff8)
  fat12(1, 0xfff)
  fat12(2, 3)
  fat12(3, 4)
  fat12(4, 0xfff)
  m.data.replaceSubrange(root12..<(root12 + 11), with: "README  TXT".utf8)
  m.data[root12 + 11] = 0x20
  m.data[root12 + 26] = 2
  m.data[root12 + 28] = 6
  m.data[root12 + 29] = 4
  m.data[first12 + 511] = 44
  m.data[first12 + 512] = 55
  m.data[first12 + 1023] = 66
  m.data.replaceSubrange((first12 + 1024)..<(first12 + 1030), with: [1, 2, 3, 4, 5, 6])
  return m
}

final class VolumeTests: XCTestCase {
  func testFragmentedReadStopsAtEndAndRejectsPaths() throws {
    let v = try FatVolume(sample())
    let file = try v.lookup(parent: v.root, name: Array("readme.txt".utf8))
    XCTAssertThrowsError(try v.lookup(parent: v.root, name: Array("../README.TXT".utf8)))
    XCTAssertThrowsError(try v.lookup(parent: v.root, name: Array(".".utf8)))
    XCTAssertThrowsError(try v.lookup(parent: file, name: [65]))
    XCTAssertEqual(try v.bytes(node: file, offset: 511, count: 100), [44, 1, 2, 3, 4, 5, 6])
    XCTAssertEqual(try v.bytes(node: file, offset: .max, count: 1), [])
    XCTAssertThrowsError(try v.bytes(node: file, offset: 0, count: 1 << 21))
  }
  func testFat12PackedEntriesFollowEvenAndOddClusterLinks() throws {
    let v = try FatVolume(fat12Sample())
    let file = try v.lookup(parent: v.root, name: Array("readme.txt".utf8))
    XCTAssertEqual(try v.bytes(node: file, offset: 511, count: 2), [44, 55])
    XCTAssertEqual(try v.bytes(node: file, offset: 1023, count: 2), [66, 1])
    XCTAssertEqual(try v.bytes(node: file, offset: 1024, count: 6), [1, 2, 3, 4, 5, 6])

    var brokenMirror = fat12Sample()
    brokenMirror.data[13 * 512 + 4] ^= 0x10
    XCTAssertThrowsError(try FatVolume(brokenMirror))
  }

  func testLongUnicodeNamesFoldAndShortAliasesStayReachable() throws {
    let v = try FatVolume(longNameSample())
    let exact = "Ångström Notes.txt"
    let id = try v.lookup(parent: v.root, name: Array(exact.utf8))
    XCTAssertEqual(
      try v.lookup(parent: v.root, name: Array("åNGSTRÖM NOTES.TXT".utf8)), id)
    XCTAssertEqual(try v.lookup(parent: v.root, name: Array("angstr~1.txt".utf8)), id)
    XCTAssertEqual(try v.entry(parent: v.root, index: 1)?.name, exact)
    XCTAssertEqual(try v.bytes(node: id, offset: 0, count: 8), [9, 8, 7, 6, 5])
  }

  func testABrokenLongNameFallsBackToItsShortAlias() throws {
    var image = longNameSample()
    image.data[root + 32 + 13] ^= 1
    let v = try FatVolume(image)
    let id = try v.lookup(parent: v.root, name: Array("angstr~1.txt".utf8))
    XCTAssertEqual(try v.entry(parent: v.root, index: 1)?.name, "ANGSTR~1.TXT")
    XCTAssertThrowsError(
      try v.lookup(parent: v.root, name: Array("Ångström Notes.txt".utf8)))
    XCTAssertEqual(try v.bytes(node: id, offset: 0, count: 5), [9, 8, 7, 6, 5])
  }

  func testALongNameEntrySetMayCrossAClusterBoundary() throws {
    let v = try FatVolume(boundaryLongNameSample())
    let directory = try v.lookup(parent: v.root, name: Array("dir".utf8))
    let exact = "Boundary Notes.txt"
    let id = try v.lookup(parent: directory, name: Array(exact.utf8))
    XCTAssertEqual(
      try v.lookup(parent: directory, name: Array("bOUNDARY nOTES.TXT".utf8)), id)
    XCTAssertEqual(try v.lookup(parent: directory, name: Array("boundr~1.txt".utf8)), id)
    XCTAssertEqual(try v.entry(parent: directory, index: 0)?.name, exact)
    XCTAssertEqual(try v.bytes(node: id, offset: 0, count: 5), [2, 4, 6, 8, 10])
  }

  func testBadChainsCopiesAndDirectoriesFailBeforeRootIsExposed() {
    for (at, value) in [
      (18 * sector + 4, 9), (root + 26, 0), (root + 28, 0), (510, 0), (22, 1), (13, 3),
    ] {
      var m = sample()
      m.data[at] = UInt8(value)
      if at == root + 28 { m.data[at + 1] = 0 }
      XCTAssertThrowsError(try FatVolume(m))
    }
    for next in [2, 0, 0xfff7, 0xfff0, 0xfff8] {
      var m = sample()
      for p in [512, 18 * 512] {
        m.data[p + 4] = UInt8(truncatingIfNeeded: next)
        m.data[p + 5] = UInt8(next >> 8)
      }
      XCTAssertThrowsError(try FatVolume(m))
    }
    var crossed = sample()
    crossed.data.replaceSubrange(
      (root + 32)..<(root + 64), with: Array(crossed.data[root..<(root + 32)]))
    crossed.data[root + 32] = 65
    XCTAssertThrowsError(try FatVolume(crossed))
  }
  func testDosfsFormattedFAT12Image() throws {
    let tools = try FatTools(["mkfs.fat", "mcopy"])
    defer { tools.remove() }
    let image = try tools.format("fat12", ["-F", "12"], kibibytes: 1440)
    let source = tools.path("original")
    let data = Data((0..<9216).map { UInt8(truncatingIfNeeded: $0 * 17) })
    try data.write(to: URL(fileURLWithPath: source))
    let (status, out) = try tools.run("mcopy", ["-i", image, source, "::/NOTES.TXT"])
    guard status == 0 else {
      throw XCTSkip("mcopy failed: \(String(decoding: out, as: UTF8.self))")
    }
    let v = try FatVolume(Media(data: Array(try Data(contentsOf: URL(fileURLWithPath: image)))))
    let file = try v.lookup(parent: v.root, name: Array("notes.txt".utf8))
    XCTAssertEqual(try v.bytes(node: file, offset: 0, count: 10000), Array(data))
  }

  func testMtoolsFormattedImage() throws { try mtoolsImage(wide: false) }
  func testMtoolsFormattedFAT32Image() throws { try mtoolsImage(wide: true) }
  private func mtoolsImage(wide: Bool) throws {
    let fm = FileManager.default
    let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
    guard
      let bin = path.split(separator: ":").first(where: {
        fm.isExecutableFile(atPath: "\($0)/mformat")
      })
    else { throw XCTSkip("mtools required for independent media fixture") }
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: dir) }
    let img = dir.appendingPathComponent("disk").path
    let source = dir.appendingPathComponent("original")
    let data = Data((0..<9216).map { UInt8(truncatingIfNeeded: $0 * 31) })
    try data.write(to: source)
    func run(_ name: String, _ args: [String]) throws {
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "\(bin)/\(name)")
      p.arguments = ["-i", img] + args
      try p.run()
      p.waitUntilExit()
      guard p.terminationStatus == 0 else { throw FatError.io }
    }
    let geometry = wide ? ["-F", "-T", "73728"] : ["-h", "8", "-n", "32", "-t", "64"]
    try run("mformat", ["-C"] + geometry + ["-c", "1", "::"])
    try run("mmd", ["::/DOCS"])
    try run("mcopy", [source.path, "::/DOCS/NOTES.TXT"])
    let v = try FatVolume(Media(data: Array(try Data(contentsOf: URL(fileURLWithPath: img)))))
    let docs = try v.lookup(parent: v.root, name: Array("docs".utf8))
    let file = try v.lookup(parent: docs, name: Array("notes.txt".utf8))
    XCTAssertEqual(try v.bytes(node: file, offset: 0, count: 10000), Array(data))
    throughServer(v, folders: ["docs"], file: "notes.txt", expected: Array(data))
    readMountedMedia(v, node: file, expected: Array(data))
  }
}
