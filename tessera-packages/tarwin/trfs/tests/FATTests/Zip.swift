import Foundation
import TarwinArchive
import TarwinReadOnlyFS
import XCTest

private func zipTestCRC32(_ bytes: [UInt8]) -> UInt32 {
  var state: UInt32 = 0xffff_ffff
  for byte in bytes {
    state ^= UInt32(byte)
    for _ in 0..<8 {
      state = state & 1 == 1 ? (state >> 1) ^ 0xedb8_8320 : state >> 1
    }
  }
  return state ^ 0xffff_ffff
}

private func append16(_ value: UInt32, to bytes: inout [UInt8]) {
  bytes.append(UInt8(truncatingIfNeeded: value))
  bytes.append(UInt8(truncatingIfNeeded: value >> 8))
}
private func append32(_ value: UInt32, to bytes: inout [UInt8]) {
  for shift in stride(from: 0, through: 24, by: 8) {
    bytes.append(UInt8(truncatingIfNeeded: value >> UInt32(shift)))
  }
}
private func append64(_ value: UInt64, to bytes: inout [UInt8]) {
  for shift in stride(from: 0, through: 56, by: 8) {
    bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(shift)))
  }
}

private struct ZipTestEntry {
  var name: String
  var data: [UInt8]
  var compressed: [UInt8]? = nil
  var method: UInt16 = 0
  var external: UInt32 = 0
  var flags: UInt16 = 0x0800
  var madeBy: UInt16 = (3 << 8) | 20
  var versionNeeded: UInt16 = 20
  var rawName: [UInt8]? = nil
  var dataDescriptor = false
  var signedDataDescriptor = true
}

private func makeZip(entries: [ZipTestEntry]) -> [UInt8] {
  var archive: [UInt8] = []
  var central: [UInt8] = []
  for entry in entries {
    let name = entry.rawName ?? Array(entry.name.utf8)
    let compressed = entry.compressed ?? entry.data
    let crc = zipTestCRC32(entry.data)
    let offset = UInt32(archive.count)
    append32(0x0403_4b50, to: &archive)
    append16(UInt32(entry.versionNeeded), to: &archive)
    append16(UInt32(entry.flags), to: &archive)
    append16(UInt32(entry.method), to: &archive)
    append16(0, to: &archive)
    append16(0, to: &archive)
    append32(entry.dataDescriptor ? 0 : crc, to: &archive)
    append32(entry.dataDescriptor ? 0 : UInt32(compressed.count), to: &archive)
    append32(entry.dataDescriptor ? 0 : UInt32(entry.data.count), to: &archive)
    append16(UInt32(name.count), to: &archive)
    append16(0, to: &archive)
    archive += name
    archive += compressed
    if entry.dataDescriptor {
      if entry.signedDataDescriptor { append32(0x0807_4b50, to: &archive) }
      append32(crc, to: &archive)
      append32(UInt32(compressed.count), to: &archive)
      append32(UInt32(entry.data.count), to: &archive)
    }

    append32(0x0201_4b50, to: &central)
    append16(UInt32(entry.madeBy), to: &central)
    append16(UInt32(entry.versionNeeded), to: &central)
    append16(UInt32(entry.flags), to: &central)
    append16(UInt32(entry.method), to: &central)
    append16(0, to: &central)
    append16(0, to: &central)
    append32(crc, to: &central)
    append32(UInt32(compressed.count), to: &central)
    append32(UInt32(entry.data.count), to: &central)
    append16(UInt32(name.count), to: &central)
    append16(0, to: &central)
    append16(0, to: &central)
    append16(0, to: &central)
    append16(0, to: &central)
    append32(entry.external, to: &central)
    append32(offset, to: &central)
    central += name
  }
  let centralOffset = UInt32(archive.count)
  archive += central
  append32(0x0605_4b50, to: &archive)
  append16(0, to: &archive)
  append16(0, to: &archive)
  append16(UInt32(entries.count), to: &archive)
  append16(UInt32(entries.count), to: &archive)
  append32(UInt32(central.count), to: &archive)
  append32(centralOffset, to: &archive)
  append16(0, to: &archive)
  return archive
}

/// A small archive in the exact stored ZIP64 spelling used by Tarwin's
/// canonical macOS release transport: version 4.5, no compression, no
/// descriptor and ZIP64 size/local-offset extra fields even for small files.
private func makeCanonicalZip64(entries: [(name: String, data: [UInt8])]) -> [UInt8] {
  var archive: [UInt8] = []
  var central: [UInt8] = []
  for entry in entries {
    let name = Array(entry.name.utf8)
    let size = UInt64(entry.data.count)
    let crc = zipTestCRC32(entry.data)
    let offset = UInt64(archive.count)

    append32(0x0403_4b50, to: &archive)
    append16(45, to: &archive)
    append16(0, to: &archive)
    append16(0, to: &archive)
    append16(0, to: &archive)
    append16(33, to: &archive)
    append32(crc, to: &archive)
    append32(0xffff_ffff, to: &archive)
    append32(0xffff_ffff, to: &archive)
    append16(UInt32(name.count), to: &archive)
    append16(20, to: &archive)
    archive += name
    append16(1, to: &archive)
    append16(16, to: &archive)
    append64(size, to: &archive)
    append64(size, to: &archive)
    archive += entry.data

    append32(0x0201_4b50, to: &central)
    append16(45, to: &central)
    append16(45, to: &central)
    append16(0, to: &central)
    append16(0, to: &central)
    append16(0, to: &central)
    append16(33, to: &central)
    append32(crc, to: &central)
    append32(0xffff_ffff, to: &central)
    append32(0xffff_ffff, to: &central)
    append16(UInt32(name.count), to: &central)
    append16(28, to: &central)
    append16(0, to: &central)
    append16(0, to: &central)
    append16(0, to: &central)
    append32(0, to: &central)
    append32(0xffff_ffff, to: &central)
    central += name
    append16(1, to: &central)
    append16(24, to: &central)
    append64(size, to: &central)
    append64(size, to: &central)
    append64(offset, to: &central)
  }

  let centralOffset = UInt64(archive.count)
  let centralBytes = UInt64(central.count)
  archive += central
  let zip64Offset = UInt64(archive.count)
  append32(0x0606_4b50, to: &archive)
  append64(44, to: &archive)
  append16(45, to: &archive)
  append16(45, to: &archive)
  append32(0, to: &archive)
  append32(0, to: &archive)
  append64(UInt64(entries.count), to: &archive)
  append64(UInt64(entries.count), to: &archive)
  append64(centralBytes, to: &archive)
  append64(centralOffset, to: &archive)
  append32(0x0706_4b50, to: &archive)
  append32(0, to: &archive)
  append64(zip64Offset, to: &archive)
  append32(1, to: &archive)
  append32(0x0605_4b50, to: &archive)
  append16(0, to: &archive)
  append16(0, to: &archive)
  append16(0xffff, to: &archive)
  append16(0xffff, to: &archive)
  append32(0xffff_ffff, to: &archive)
  append32(0xffff_ffff, to: &archive)
  append16(0, to: &archive)
  return archive
}

/// One ZIP64 streaming member. The local CRC is zero and the two classic
/// size fields carry their ZIP64 sentinels; the local ZIP64 extra field
/// carries the two zero width placeholders common streaming writers emit,
/// while the signed or unsigned descriptor after the data carries the central
/// record's exact 64-bit sizes.
private func makeDescriptorZip64(
  name: String, data: [UInt8], compressed: [UInt8]? = nil, method: UInt16 = 0,
  signedDescriptor: Bool = true
) -> [UInt8] {
  var archive: [UInt8] = []
  var central: [UInt8] = []
  let nameBytes = Array(name.utf8)
  let compressedBytes = compressed ?? data
  let size = UInt64(data.count)
  let compressedSize = UInt64(compressedBytes.count)
  let crc = zipTestCRC32(data)
  let offset = UInt64(archive.count)
  let flags: UInt16 = 0x0808

  append32(0x0403_4b50, to: &archive)
  append16(45, to: &archive)
  append16(UInt32(flags), to: &archive)
  append16(UInt32(method), to: &archive)
  append16(0, to: &archive)
  append16(33, to: &archive)
  append32(0, to: &archive)
  append32(0xffff_ffff, to: &archive)
  append32(0xffff_ffff, to: &archive)
  append16(UInt32(nameBytes.count), to: &archive)
  append16(20, to: &archive)
  archive += nameBytes
  append16(1, to: &archive)
  append16(16, to: &archive)
  append64(0, to: &archive)
  append64(0, to: &archive)
  archive += compressedBytes
  if signedDescriptor { append32(0x0807_4b50, to: &archive) }
  append32(crc, to: &archive)
  append64(compressedSize, to: &archive)
  append64(size, to: &archive)

  append32(0x0201_4b50, to: &central)
  append16(45, to: &central)
  append16(45, to: &central)
  append16(UInt32(flags), to: &central)
  append16(UInt32(method), to: &central)
  append16(0, to: &central)
  append16(33, to: &central)
  append32(crc, to: &central)
  append32(0xffff_ffff, to: &central)
  append32(0xffff_ffff, to: &central)
  append16(UInt32(nameBytes.count), to: &central)
  append16(28, to: &central)
  append16(0, to: &central)
  append16(0, to: &central)
  append16(0, to: &central)
  append32(0, to: &central)
  append32(0xffff_ffff, to: &central)
  central += nameBytes
  append16(1, to: &central)
  append16(24, to: &central)
  append64(size, to: &central)
  append64(compressedSize, to: &central)
  append64(offset, to: &central)

  let centralOffset = UInt64(archive.count)
  let centralBytes = UInt64(central.count)
  archive += central
  let zip64Offset = UInt64(archive.count)
  append32(0x0606_4b50, to: &archive)
  append64(44, to: &archive)
  append16(45, to: &archive)
  append16(45, to: &archive)
  append32(0, to: &archive)
  append32(0, to: &archive)
  append64(1, to: &archive)
  append64(1, to: &archive)
  append64(centralBytes, to: &archive)
  append64(centralOffset, to: &archive)
  append32(0x0706_4b50, to: &archive)
  append32(0, to: &archive)
  append64(zip64Offset, to: &archive)
  append32(1, to: &archive)
  append32(0x0605_4b50, to: &archive)
  append16(0, to: &archive)
  append16(0, to: &archive)
  append16(0xffff, to: &archive)
  append16(0xffff, to: &archive)
  append32(0xffff_ffff, to: &archive)
  append32(0xffff_ffff, to: &archive)
  append16(0, to: &archive)
  return archive
}

private final class ReadCounter {
  var count = 0
}
private struct CountingMedia: VolumeMedia {
  let base: Media
  let counter: ReadCounter
  var byteCount: UInt64 { base.byteCount }
  func read(at: UInt64, count: Int) -> [UInt8]? {
    counter.count += 1
    return base.read(at: at, count: count)
  }
}

private func repeated(_ unit: [UInt8], times: Int) -> [UInt8] {
  var result: [UInt8] = []
  result.reserveCapacity(unit.count * times)
  for _ in 0..<times { result += unit }
  return result
}

private func executableOnSearchPath(_ name: String) -> String? {
  for directory in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
    let path = URL(fileURLWithPath: String(directory)).appendingPathComponent(name).path
    if FileManager.default.isExecutableFile(atPath: path) { return path }
  }
  return nil
}

final class ZipTests: XCTestCase {
  func testStoredNamespaceDataAndSymlinkBehavior() throws {
    let fileBytes = (0..<1731).map { UInt8(truncatingIfNeeded: $0 * 37 + 5) }
    let target = Array("dir/file.bin".utf8)
    let image = makeZip(entries: [
      ZipTestEntry(name: "dir/", data: [], external: UInt32(0o040755 << 16)),
      ZipTestEntry(name: "dir/file.bin", data: fileBytes, external: UInt32(0o100644 << 16)),
      ZipTestEntry(name: "link", data: target, external: UInt32(0o120777 << 16)),
    ])
    let volume = try ZipVolume(Media(data: image))
    let directory = try volume.lookup(parent: volume.root, name: Array("dir".utf8))
    let file = try volume.lookup(parent: directory, name: Array("file.bin".utf8))
    let link = try volume.lookup(parent: volume.root, name: Array("link".utf8))
    XCTAssertEqual(try volume.node(file).size, fileBytes.count)
    XCTAssertEqual(try volume.bytes(node: file, offset: 499, count: 261), Array(fileBytes[499..<760]))
    XCTAssertEqual(try volume.bytes(node: file, offset: UInt64(fileBytes.count - 2), count: 20), Array(fileBytes.suffix(2)))
    XCTAssertEqual(try volume.linkTarget(node: link), target)
    XCTAssertTrue(try volume.node(link).symlink)
    XCTAssertEqual(try volume.node(link).size, 0)
    XCTAssertEqual(try volume.entry(parent: directory, index: 0)?.name, "file.bin")
    XCTAssertNil(try volume.entry(parent: directory, index: 1))
  }

  func testIndependentPythonZipDeflateStoredAndSymlinkParity() throws {
    guard let python = executableOnSearchPath("python3") else {
      throw XCTSkip("python3 required for independent zip fixture")
    }
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let script = temporary.appendingPathComponent("makezip.py")
    let archivePath = temporary.appendingPathComponent("archive.zip")
    try """
      import sys
      import zipfile
      fixed = bytes((i * 19 + 7) % 256 for i in range(173))
      dynamic = (b'abcdefgh01234567' * 700) + bytes(range(256))
      stored = bytes((i * 31 + 3) % 256 for i in range(3109))
      with zipfile.ZipFile(sys.argv[1], 'w') as archive:
          archive.writestr('fixed', fixed, compress_type=zipfile.ZIP_DEFLATED)
          archive.writestr('dynamic', dynamic, compress_type=zipfile.ZIP_DEFLATED)
          archive.writestr('stored', stored, compress_type=zipfile.ZIP_STORED)
          link = zipfile.ZipInfo('link')
          link.create_system = 3
          link.external_attr = (0o120777 << 16)
          archive.writestr(link, 'dynamic')
      """.write(to: script, atomically: true, encoding: .utf8)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: python)
    process.arguments = [script.path, archivePath.path]
    try process.run()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0)
    let image = Array(try Data(contentsOf: archivePath))
    let volume = try ZipVolume(Media(data: image))
    let fixedData = (0..<173).map { UInt8(($0 * 19 + 7) % 256) }
    let dynamicData = repeated(Array("abcdefgh01234567".utf8), times: 700) + (0...255).map { UInt8($0) }
    let storedData = (0..<3109).map { UInt8(($0 * 31 + 3) % 256) }
    let fixed = try volume.lookup(parent: volume.root, name: Array("fixed".utf8))
    let dynamic = try volume.lookup(parent: volume.root, name: Array("dynamic".utf8))
    let stored = try volume.lookup(parent: volume.root, name: Array("stored".utf8))
    let link = try volume.lookup(parent: volume.root, name: Array("link".utf8))
    XCTAssertEqual(try volume.bytes(node: fixed, offset: 0, count: fixedData.count), fixedData)
    XCTAssertEqual(try volume.bytes(node: dynamic, offset: 999, count: 1000), Array(dynamicData[999..<1999]))
    XCTAssertEqual(try volume.bytes(node: stored, offset: 2000, count: 1000), Array(storedData[2000..<3000]))
    XCTAssertEqual(try volume.linkTarget(node: link), Array("dynamic".utf8))
  }

  func testCorruptStoredCRCAndTraversalAreRejected() throws {
    let image = makeZip(entries: [ZipTestEntry(name: "file", data: Array("correct".utf8))])
    var corrupt = image
    let needle = Array("correct".utf8)
    guard let position = corrupt.firstRange(of: needle)?.lowerBound else {
      return XCTFail("fixture did not contain stored payload")
    }
    corrupt[position] ^= 1
    let volume = try ZipVolume(Media(data: corrupt))
    let file = try volume.lookup(parent: volume.root, name: Array("file".utf8))
    XCTAssertThrowsError(try volume.bytes(node: file, offset: 0, count: 7)) {
      XCTAssertEqual($0 as? VolumeError, .invalidMedia)
    }
    let traversal = makeZip(entries: [ZipTestEntry(name: "../escape", data: [1])])
    XCTAssertThrowsError(try ZipVolume(Media(data: traversal))) {
      XCTAssertEqual($0 as? VolumeError, .invalidName)
    }
  }

  func testDeflatedPageReadsUseOneAuthenticatedInflation() throws {
    guard let python = executableOnSearchPath("python3") else {
      throw XCTSkip("python3 required for independent compressed data")
    }
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let output = temporary.appendingPathComponent("compressed")
    let fixedOutput = temporary.appendingPathComponent("compressed-fixed")
    let storedOutput = temporary.appendingPathComponent("compressed-stored")
    let script = temporary.appendingPathComponent("deflate.py")
    try """
      import sys
      import zlib
      plain = (bytes(range(256)) * 40) + (b'repetition' * 800)
      compressor = zlib.compressobj(9, zlib.DEFLATED, -15)
      data = compressor.compress(plain) + compressor.flush()
      open(sys.argv[1], 'wb').write(data)
      fixed = zlib.compressobj(9, zlib.DEFLATED, -15, 9, zlib.Z_FIXED)
      data = fixed.compress(plain) + fixed.flush()
      open(sys.argv[2], 'wb').write(data)
      stored = zlib.compressobj(0, zlib.DEFLATED, -15)
      data = stored.compress(plain) + stored.flush()
      open(sys.argv[3], 'wb').write(data)
      """.write(to: script, atomically: true, encoding: .utf8)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: python)
    process.arguments = [script.path, output.path, fixedOutput.path, storedOutput.path]
    try process.run()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0)
    let compressed = Array(try Data(contentsOf: output))
    let fixedCompressed = Array(try Data(contentsOf: fixedOutput))
    let storedCompressed = Array(try Data(contentsOf: storedOutput))
    let plain = repeated((0...255).map { UInt8($0) }, times: 40) + repeated(Array("repetition".utf8), times: 800)
    let counter = ReadCounter()
    let image = makeZip(entries: [
      ZipTestEntry(name: "file", data: plain, compressed: compressed, method: 8),
      ZipTestEntry(name: "fixed", data: plain, compressed: fixedCompressed, method: 8),
      ZipTestEntry(name: "stored-block", data: plain, compressed: storedCompressed, method: 8),
    ])
    let volume = try ZipVolume(CountingMedia(base: Media(data: image), counter: counter))
    let file = try volume.lookup(parent: volume.root, name: Array("file".utf8))
    let readsAfterMount = counter.count
    XCTAssertEqual(try volume.bytes(node: file, offset: 0, count: 4096), Array(plain[..<4096]))
    let compressedReads = counter.count
    XCTAssertEqual(try volume.bytes(node: file, offset: 4096, count: 4096), Array(plain[4096..<8192]))
    XCTAssertEqual(try volume.bytes(node: file, offset: 37, count: 211), Array(plain[37..<248]))
    XCTAssertEqual(counter.count, compressedReads)
    XCTAssertGreaterThan(compressedReads, readsAfterMount)
    for name in ["fixed", "stored-block"] {
      let node = try volume.lookup(parent: volume.root, name: Array(name.utf8))
      XCTAssertEqual(try volume.bytes(node: node, offset: 1117, count: 2050), Array(plain[1117..<3167]))
      XCTAssertEqual(try volume.bytes(node: node, offset: UInt64(plain.count - 19), count: 100), Array(plain.suffix(19)))
    }
  }

  func testZip64BoundaryAndLookupDoesNotReadMedia() throws {
    var entries: [ZipTestEntry] = []
    entries.reserveCapacity(65_536)
    for index in 0..<65_536 {
      entries.append(ZipTestEntry(name: String(format: "f%05d", index), data: []))
    }
    // This archive really needs ZIP64 because 65,536 entries cannot fit the
    // classic sixteen-bit count. Rewrite the final EOCD into ZIP64 form.
    var classic = makeZip(entries: entries)
    let eocdAt = classic.count - 22
    let centralBytes = Int(UInt32(classic[eocdAt + 12]) | UInt32(classic[eocdAt + 13]) << 8
      | UInt32(classic[eocdAt + 14]) << 16 | UInt32(classic[eocdAt + 15]) << 24)
    let centralOffset = Int(UInt32(classic[eocdAt + 16]) | UInt32(classic[eocdAt + 17]) << 8
      | UInt32(classic[eocdAt + 18]) << 16 | UInt32(classic[eocdAt + 19]) << 24)
    classic.removeLast(22)
    let zip64At = classic.count
    append32(0x0606_4b50, to: &classic)
    append64(44, to: &classic)
    append16(45, to: &classic)
    append16(45, to: &classic)
    append32(0, to: &classic)
    append32(0, to: &classic)
    append64(65_536, to: &classic)
    append64(65_536, to: &classic)
    append64(UInt64(centralBytes), to: &classic)
    append64(UInt64(centralOffset), to: &classic)
    append32(0x0706_4b50, to: &classic)
    append32(0, to: &classic)
    append64(UInt64(zip64At), to: &classic)
    append32(1, to: &classic)
    append32(0x0605_4b50, to: &classic)
    append16(0, to: &classic)
    append16(0, to: &classic)
    append16(0xffff, to: &classic)
    append16(0xffff, to: &classic)
    append32(0xffff_ffff, to: &classic)
    append32(0xffff_ffff, to: &classic)
    append16(0, to: &classic)

    let counter = ReadCounter()
    let volume = try ZipVolume(CountingMedia(base: Media(data: classic), counter: counter))
    let last = try volume.lookup(parent: volume.root, name: Array("f65535".utf8))
    XCTAssertEqual(try volume.node(last).name, "f65535")
    counter.count = 0
    for _ in 0..<1_000 {
      _ = try volume.lookup(parent: volume.root, name: Array("f65535".utf8))
    }
    XCTAssertEqual(counter.count, 0)
  }

  /// The release package's canonical macOS transport is not merely close to
  /// ZIP: it is a narrow stored ZIP64 profile with replacement size and
  /// local-offset fields even for small members. Mount that spelling and
  /// serve one member through the production read-only A.5 server path.
  func testCanonicalReleaseStyleZip64ReadsThroughServer() throws {
    let artifact = (0..<5011).map { UInt8(truncatingIfNeeded: $0 * 41 + 9) }
    let inventory = Array("release-inventory\n".utf8)
    let image = makeCanonicalZip64(entries: [
      ("train.tpk", artifact),
      ("release.trl", inventory),
    ])
    let volume = try ZipVolume(Media(data: image))
    let artifactNode = try volume.lookup(parent: volume.root, name: Array("train.tpk".utf8))
    let inventoryNode = try volume.lookup(parent: volume.root, name: Array("release.trl".utf8))
    XCTAssertEqual(try volume.bytes(node: artifactNode, offset: 999, count: 1000), Array(artifact[999..<1999]))
    XCTAssertEqual(try volume.bytes(node: inventoryNode, offset: 0, count: 100), inventory)
    throughServer(volume, folders: [], file: "train.tpk", expected: artifact)
  }

  /// ZIP path text is namespace input, never a host path. Absolute,
  /// empty and dot components all reject at mount rather than being
  /// normalized into aliases. Non-UTF8 names use CP437 exactly as the format
  /// specifies, while creator systems determine whether Unix mode bits can
  /// mean a symbolic link at all.
  func testPathValidationCP437AndCreatorDependentAttributes() throws {
    for bad in ["./escape", "dir/./x", "dir/../x", "/absolute", "dir//x"] {
      let image = makeZip(entries: [ZipTestEntry(name: bad, data: [1])])
      XCTAssertThrowsError(try ZipVolume(Media(data: image)), bad) {
        XCTAssertEqual($0 as? VolumeError, .invalidName)
      }
    }

    let cp437Name: [UInt8] = [0x82, 0x90, 0xa4]
    let image = makeZip(entries: [
      ZipTestEntry(name: "ignored", data: [7], flags: 0, rawName: cp437Name)
    ])
    let volume = try ZipVolume(Media(data: image))
    let decoded = "éÉñ"
    let node = try volume.lookup(parent: volume.root, name: Array(decoded.utf8))
    XCTAssertEqual(try volume.node(node).name, decoded)
    XCTAssertEqual(try volume.bytes(node: node, offset: 0, count: 1), [7])

    let invalidUTF8 = makeZip(entries: [
      ZipTestEntry(name: "ignored", data: [7], flags: 0x0800, rawName: cp437Name)
    ])
    XCTAssertThrowsError(try ZipVolume(Media(data: invalidUTF8))) {
      XCTAssertEqual($0 as? VolumeError, .invalidName)
    }

    let target = Array("inside".utf8)
    let fatCreated = makeZip(entries: [
      ZipTestEntry(
        name: "link", data: target, external: UInt32(0o120777 << 16),
        madeBy: 20, rawName: nil)
    ])
    let hostVolume = try ZipVolume(Media(data: fatCreated))
    let hostNode = try hostVolume.lookup(parent: hostVolume.root, name: Array("link".utf8))
    XCTAssertFalse(try hostVolume.node(hostNode).symlink)
    XCTAssertEqual(try hostVolume.bytes(node: hostNode, offset: 0, count: target.count), target)

    let unicode = "Ångström Notes.txt"
    let unicodeImage = makeZip(entries: [ZipTestEntry(name: unicode, data: [1, 2])])
    let unicodeVolume = try ZipVolume(Media(data: unicodeImage))
    let unicodeNode = try unicodeVolume.lookup(parent: unicodeVolume.root, name: Array(unicode.utf8))
    XCTAssertEqual(try unicodeVolume.node(unicodeNode).name, unicode)
  }

  /// Inert bytes before the first member are the self-extracting-prefix gap
  /// ZIP permits. Only the committed member, central-directory and end
  /// extents are interpreted; the prefix itself is never file content.
  func testSelfExtractingPrefixIsUninterpretedPadding() throws {
    let payload = Array("payload".utf8)
    var shifted = makeZip(entries: [ZipTestEntry(name: "file", data: payload)])
    func integer32(_ at: Int) -> UInt32 {
      UInt32(shifted[at]) | UInt32(shifted[at + 1]) << 8
        | UInt32(shifted[at + 2]) << 16 | UInt32(shifted[at + 3]) << 24
    }
    func write32(_ value: UInt32, at: Int) {
      for byte in 0..<4 { shifted[at + byte] = UInt8(truncatingIfNeeded: value >> UInt32(byte * 8)) }
    }
    let prefixBytes = 137
    let eocd = shifted.count - 22
    let entries = Int(UInt16(shifted[eocd + 10]) | UInt16(shifted[eocd + 11]) << 8)
    var central = Int(integer32(eocd + 16))
    for _ in 0..<entries {
      let nameBytes = Int(UInt16(shifted[central + 28]) | UInt16(shifted[central + 29]) << 8)
      let extraBytes = Int(UInt16(shifted[central + 30]) | UInt16(shifted[central + 31]) << 8)
      let commentBytes = Int(UInt16(shifted[central + 32]) | UInt16(shifted[central + 33]) << 8)
      write32(integer32(central + 42) + UInt32(prefixBytes), at: central + 42)
      central += 46 + nameBytes + extraBytes + commentBytes
    }
    write32(integer32(eocd + 16) + UInt32(prefixBytes), at: eocd + 16)
    let image = [UInt8](repeating: 0x5a, count: prefixBytes) + shifted
    let volume = try ZipVolume(Media(data: image))
    let file = try volume.lookup(parent: volume.root, name: Array("file".utf8))
    XCTAssertEqual(try volume.bytes(node: file, offset: 0, count: 100), payload)
  }

  /// Streaming writers use bit 3 when the local header cannot be rewritten.
  /// The descriptor is not an obscure transformation: its signed and unsigned
  /// classic-width spellings both authenticate exactly against the central
  /// record and the member reads through the production volume.
  func testSignedAndUnsignedClassicDataDescriptors() throws {
    let payload = (0..<2197).map { UInt8(truncatingIfNeeded: $0 * 29 + 11) }
    for signed in [true, false] {
      let image = makeZip(entries: [
        ZipTestEntry(
          name: "streamed", data: payload, flags: 0x0808,
          dataDescriptor: true, signedDataDescriptor: signed)
      ])
      let volume = try ZipVolume(Media(data: image))
      let file = try volume.lookup(parent: volume.root, name: Array("streamed".utf8))
      XCTAssertEqual(try volume.bytes(node: file, offset: 997, count: 600), Array(payload[997..<1597]))
      XCTAssertEqual(try volume.bytes(node: file, offset: UInt64(payload.count - 7), count: 20), Array(payload.suffix(7)))
    }
  }

  /// An unsigned descriptor begins with the CRC, and that CRC may itself be
  /// the descriptor signature value. The parser must not mistake those four
  /// bytes for a signature and then reject the member when the shifted fields
  /// do not validate; it falls back to the exact unsigned interpretation.
  func testUnsignedDescriptorWhoseCRCIsTheSignatureValue() throws {
    let payload: [UInt8] = [
      115, 105, 103, 110, 97, 116, 117, 114, 101, 32, 99, 111,
      108, 108, 105, 115, 105, 111, 110, 33, 98, 10, 76, 243,
    ]
    XCTAssertEqual(zipTestCRC32(payload), 0x0807_4b50)
    let image = makeZip(entries: [
      ZipTestEntry(
        name: "collision", data: payload, flags: 0x0808,
        dataDescriptor: true, signedDataDescriptor: false)
    ])
    let volume = try ZipVolume(Media(data: image))
    let file = try volume.lookup(parent: volume.root, name: Array("collision".utf8))
    XCTAssertEqual(try volume.bytes(node: file, offset: 0, count: payload.count), payload)
  }

  /// Python's zipfile chooses the signed descriptor spelling when its output
  /// object is honestly unseekable. This is independent implementation
  /// evidence for deflated, stored and small forced-ZIP64 members — the last
  /// carries ZIP64 information only in its local record — not a hand-made
  /// positive fixture sharing the production parser's assumptions.
  func testIndependentPythonUnseekableZipDataDescriptors() throws {
    guard let python = executableOnSearchPath("python3") else {
      throw XCTSkip("python3 required for independent zip fixture")
    }
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let script = temporary.appendingPathComponent("make-streamed-zip.py")
    let archivePath = temporary.appendingPathComponent("streamed.zip")
    try """
      import sys
      import zipfile

      class Stream:
          def __init__(self, path):
              self.file = open(path, 'wb')
          def write(self, data):
              return self.file.write(data)
          def tell(self):
              return self.file.tell()
          def flush(self):
              self.file.flush()
          def seekable(self):
              return False
          def close(self):
              self.file.close()

      compressed = (bytes(range(256)) * 9) + (b'streaming' * 211)
      stored = bytes((i * 23 + 5) % 256 for i in range(1431))
      zip64_payload = (bytes(range(251)) * 8) + b'zip64-descriptor'
      stream = Stream(sys.argv[1])
      with zipfile.ZipFile(stream, 'w') as archive:
          archive.writestr('compressed', compressed, compress_type=zipfile.ZIP_DEFLATED)
          archive.writestr('stored', stored, compress_type=zipfile.ZIP_STORED)
          info = zipfile.ZipInfo('pythonzip64')
          with archive.open(info, 'w', force_zip64=True) as member:
              member.write(zip64_payload)
      """.write(to: script, atomically: true, encoding: .utf8)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: python)
    process.arguments = [script.path, archivePath.path]
    try process.run()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0)
    let image = Array(try Data(contentsOf: archivePath))
    XCTAssertNotEqual(image[6] & 0x08, 0)
    let volume = try ZipVolume(Media(data: image))
    let compressedData = repeated((0...255).map { UInt8($0) }, times: 9)
      + repeated(Array("streaming".utf8), times: 211)
    let storedData = (0..<1431).map { UInt8(($0 * 23 + 5) % 256) }
    let zip64Data = repeated((0...250).map { UInt8($0) }, times: 8)
      + Array("zip64-descriptor".utf8)
    let compressed = try volume.lookup(parent: volume.root, name: Array("compressed".utf8))
    let stored = try volume.lookup(parent: volume.root, name: Array("stored".utf8))
    let pythonZip64 = try volume.lookup(parent: volume.root, name: Array("pythonzip64".utf8))
    XCTAssertEqual(try volume.bytes(node: compressed, offset: 511, count: 1000), Array(compressedData[511..<1511]))
    XCTAssertEqual(try volume.bytes(node: stored, offset: 431, count: 1000), Array(storedData[431...]))
    XCTAssertEqual(try volume.bytes(node: pythonZip64, offset: 501, count: 1000), Array(zip64Data[501..<1501]))
  }

  /// ZIP64 streaming members use eight-byte descriptor sizes even for a small
  /// file. The width is self-describing through the local size sentinels and
  /// zeroed ZIP64 size placeholders because the writer cannot rewrite them.
  /// Both signature spellings mount, while the local CRC remains the required
  /// zero commitment rather than a second copy of the checksum.
  func testZip64DataDescriptorWidths() throws {
    let payload = (0..<1801).map { UInt8(truncatingIfNeeded: $0 * 13 + 7) }
    for signed in [true, false] {
      let image = makeDescriptorZip64(
        name: "zip64-stream", data: payload, signedDescriptor: signed)
      let volume = try ZipVolume(Media(data: image))
      let file = try volume.lookup(parent: volume.root, name: Array("zip64-stream".utf8))
      XCTAssertEqual(try volume.bytes(node: file, offset: 1001, count: 700), Array(payload[1001..<1701]))
    }
  }

  /// A descriptor is part of the member's structural extent. A wrong CRC or
  /// size, a truncated record, or nonzero local bit-3 fields all reject the
  /// mount; the parser never falls back to central values as though the
  /// descriptor were decorative padding.
  func testMalformedDataDescriptorsRejectMount() throws {
    let payload = Array("descriptor commitment".utf8)
    let image = makeZip(entries: [
      ZipTestEntry(
        name: "file", data: payload, flags: 0x0808,
        dataDescriptor: true, signedDataDescriptor: true)
    ])
    let descriptor = 30 + 4 + payload.count
    XCTAssertEqual(Array(image[descriptor..<(descriptor + 4)]), [0x50, 0x4b, 0x07, 0x08])

    var badCRC = image
    badCRC[descriptor + 4] ^= 1
    XCTAssertThrowsError(try ZipVolume(Media(data: badCRC))) {
      XCTAssertEqual($0 as? VolumeError, .invalidMedia)
    }

    var badSize = image
    badSize[descriptor + 8] ^= 1
    XCTAssertThrowsError(try ZipVolume(Media(data: badSize))) {
      XCTAssertEqual($0 as? VolumeError, .invalidMedia)
    }

    var truncated = image
    truncated.removeSubrange((descriptor + 8)..<(descriptor + 16))
    let endRecord = truncated.count - 22
    let shiftedCentral = UInt32(descriptor + 8)
    for byte in 0..<4 {
      truncated[endRecord + 16 + byte] = UInt8(truncatingIfNeeded: shiftedCentral >> (byte * 8))
    }
    XCTAssertThrowsError(try ZipVolume(Media(data: truncated))) {
      XCTAssertEqual($0 as? VolumeError, .invalidMedia)
    }

    var nonzeroLocal = image
    nonzeroLocal[14] = 1
    XCTAssertThrowsError(try ZipVolume(Media(data: nonzeroLocal))) {
      XCTAssertEqual($0 as? VolumeError, .invalidMedia)
    }

    let zip64 = makeDescriptorZip64(name: "zip64-stream", data: payload)
    var classicWithZip64Extra = zip64
    for index in 18..<26 { classicWithZip64Extra[index] = 0 }
    XCTAssertThrowsError(try ZipVolume(Media(data: classicWithZip64Extra))) {
      XCTAssertEqual($0 as? VolumeError, .invalidMedia)
    }

    var nonzeroZip64Placeholder = zip64
    nonzeroZip64Placeholder[30 + Array("zip64-stream".utf8).count + 4] = 1
    XCTAssertThrowsError(try ZipVolume(Media(data: nonzeroZip64Placeholder))) {
      XCTAssertEqual($0 as? VolumeError, .invalidMedia)
    }

    // The wide descriptor's two sizes are commitments too, not advisory
    // padding after its CRC.
    let zip64Descriptor = 30 + Array("zip64-stream".utf8).count + 20 + payload.count
    for offset in [zip64Descriptor + 8, zip64Descriptor + 16] {
      var badWideSize = zip64
      badWideSize[offset] ^= 1
      XCTAssertThrowsError(try ZipVolume(Media(data: badWideSize))) {
        XCTAssertEqual($0 as? VolumeError, .invalidMedia)
      }
    }
  }

  /// Unsupported ZIP transformations are damage to this immutable view, not
  /// ordinary files with approximate bytes. Structural commitments must also
  /// agree: no missing ZIP64 replacement fields, local/central version skew,
  /// duplicate names or file/directory collisions.
  func testUnsupportedTransformAndStructuralDamageRejectMount() throws {
    for entry in [
      ZipTestEntry(name: "encrypted", data: [1], flags: 0x0801),
      ZipTestEntry(name: "reserved", data: [1], flags: 0x0810),
      ZipTestEntry(name: "method", data: [1], method: 9),
      ZipTestEntry(name: "future", data: [1], versionNeeded: 46),
    ] {
      let image = makeZip(entries: [entry])
      XCTAssertThrowsError(try ZipVolume(Media(data: image)), entry.name) {
        XCTAssertEqual($0 as? VolumeError, .invalidMedia)
      }
    }

    var missingZip64 = makeZip(entries: [ZipTestEntry(name: "small", data: [])])
    guard let central = missingZip64.firstRange(of: [0x50, 0x4b, 0x01, 0x02])?.lowerBound else {
      return XCTFail("fixture had no central header")
    }
    for index in 20..<28 { missingZip64[central + index] = 0xff }
    XCTAssertThrowsError(try ZipVolume(Media(data: missingZip64))) {
      XCTAssertEqual($0 as? VolumeError, .invalidMedia)
    }

    var skewed = makeZip(entries: [ZipTestEntry(name: "small", data: [])])
    skewed[4] = 46
    XCTAssertThrowsError(try ZipVolume(Media(data: skewed))) {
      XCTAssertEqual($0 as? VolumeError, .invalidMedia)
    }

    // Enlarge the first stored member consistently in local and central
    // commitments until its extent enters the second local header. Even
    // though each header agrees with itself, the structural intervals overlap
    // and the archive must not mount with ambiguous bytes.
    var overlapping = makeZip(entries: [
      ZipTestEntry(name: "first", data: [1]), ZipTestEntry(name: "second", data: [2]),
    ])
    guard let overlapCentral = overlapping.firstRange(of: [0x50, 0x4b, 0x01, 0x02])?.lowerBound else {
      return XCTFail("fixture had no central header")
    }
    func put32(_ value: UInt32, at: Int, into bytes: inout [UInt8]) {
      for byte in 0..<4 { bytes[at + byte] = UInt8(truncatingIfNeeded: value >> UInt32(byte * 8)) }
    }
    put32(41, at: 18, into: &overlapping)
    put32(41, at: 22, into: &overlapping)
    put32(41, at: overlapCentral + 20, into: &overlapping)
    put32(41, at: overlapCentral + 24, into: &overlapping)
    XCTAssertThrowsError(try ZipVolume(Media(data: overlapping))) {
      XCTAssertEqual($0 as? VolumeError, .invalidMedia)
    }

    let duplicate = makeZip(entries: [
      ZipTestEntry(name: "same", data: []), ZipTestEntry(name: "same", data: []),
    ])
    XCTAssertThrowsError(try ZipVolume(Media(data: duplicate))) {
      XCTAssertEqual($0 as? VolumeError, .invalidMedia)
    }
    let collision = makeZip(entries: [
      ZipTestEntry(name: "a", data: []), ZipTestEntry(name: "a/b", data: []),
    ])
    XCTAssertThrowsError(try ZipVolume(Media(data: collision))) {
      XCTAssertEqual($0 as? VolumeError, .invalidMedia)
    }
  }

  /// Namespace operations are indexed when the immutable archive is mounted:
  /// enumeration and lookup of a large directory touch no media, and repeated
  /// stored-file reads do not repeat either directory scans or whole-file CRC
  /// authentication. The first read still scans the stored member once because
  /// its CRC is a whole-member commitment.
  func testZipNamespaceAndStoredReadWorkDoesNotGrowWithArchivePopulation() throws {
    let payload = (0..<131_072).map { UInt8(truncatingIfNeeded: $0 * 17 + 3) }
    var entries = (0..<800).map { ZipTestEntry(name: String(format: "n%04d", $0), data: []) }
    entries.append(ZipTestEntry(name: "payload", data: payload))
    let counter = ReadCounter()
    let volume = try ZipVolume(CountingMedia(base: Media(data: makeZip(entries: entries)), counter: counter))
    let file = try volume.lookup(parent: volume.root, name: Array("payload".utf8))

    counter.count = 0
    for index in 0..<1_000 {
      XCTAssertNotNil(try volume.entry(parent: volume.root, index: UInt64(index % 801)))
      XCTAssertEqual(
        try volume.lookup(parent: volume.root, name: Array(String(format: "n%04d", index % 800).utf8)),
        UInt64(index % 800 + 2))
    }
    XCTAssertEqual(counter.count, 0)

    XCTAssertEqual(try volume.bytes(node: file, offset: 0, count: 64), Array(payload[..<64]))
    let authenticated = counter.count
    XCTAssertGreaterThan(authenticated, 0)
    counter.count = 0
    for iteration in 0..<200 {
      let offset = UInt64((iteration * 613) % (payload.count - 64))
      XCTAssertEqual(
        try volume.bytes(node: file, offset: offset, count: 64),
        Array(payload[Int(offset)..<(Int(offset) + 64)]))
    }
    XCTAssertLessThanOrEqual(counter.count, 200)
  }
}
