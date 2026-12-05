import TarwinLoader
import XCTest

private struct ImageFixture {
  var bytes = [UInt8](repeating: 0, count: 1024)
  mutating func put(_ value: UInt64, at: Int, width: Int) {
    for i in 0..<width { bytes[at + i] = UInt8(truncatingIfNeeded: value >> (i * 8)) }
  }
  init(_ machine: UInt16, finalizer: Bool) {
    put(0x464c_457f, at: 0, width: 4)
    bytes[4...6] = [2, 1, 1]
    put(3, at: 16, width: 2)
    put(UInt64(machine), at: 18, width: 2)
    put(1, at: 20, width: 4)
    put(0x4100, at: 24, width: 8)
    put(64, at: 32, width: 8)
    put(64, at: 52, width: 2)
    put(56, at: 54, width: 2)
    put(2, at: 56, width: 2)
    put(1, at: 64, width: 4)
    put(5, at: 68, width: 4)
    put(0x4000, at: 80, width: 8)
    put(0x120, at: 96, width: 8)
    put(0x200, at: 104, width: 8)
    put(imagePage(machine), at: 112, width: 8)
    put(4, at: 120, width: 4)
    let noteStart = Int(imagePage(machine))
    put(UInt64(noteStart), at: 128, width: 8)
    let noteCapacity = noteStart + 512
    if bytes.count < noteCapacity {
      bytes += [UInt8](repeating: 0, count: noteCapacity - bytes.count)
    }
    var pos = noteStart
    for kind in 1...7 where kind != 6 || finalizer {
      let n = kind == 1 ? 32 : 1
      put(8, at: pos, width: 4)
      put(UInt64(n), at: pos + 4, width: 4)
      put(UInt64(kind), at: pos + 8, width: 4)
      bytes[(pos + 12)..<(pos + 20)] = Array("Tessera\0".utf8)[...]
      pos += 20 + ((n + 3) & ~3)
    }
    put(UInt64(pos - noteStart), at: 152, width: 8)
    bytes.removeSubrange(pos...)
  }
  mutating func addSections() {
    if bytes.count < 1536 {
      bytes += [UInt8](repeating: 0, count: 1536 - bytes.count)
    }
    put(1024, at: 40, width: 8)
    put(64, at: 58, width: 2)
    put(4, at: 60, width: 2)
    put(1, at: 62, width: 2)
    let names = Array("\0.shstrtab\0.tirload\0.tirdeps\0".utf8)
    bytes[1344..<(1344 + names.count)] = names[...]
    put(1, at: 1088, width: 4)
    put(3, at: 1092, width: 4)
    put(1344, at: 1112, width: 8)
    put(UInt64(names.count), at: 1120, width: 8)
    put(11, at: 1152, width: 4)
    put(1, at: 1156, width: 4)
    put(1440, at: 1176, width: 8)
    put(24, at: 1184, width: 8)
    put(20, at: 1216, width: 4)
    put(1, at: 1220, width: 4)
    put(1520, at: 1240, width: 8)
    put(1, at: 1248, width: 8)
  }
  func inspect(
    _ machine: UInt16, finalized: Bool = false, requiresEntry: Bool = true,
    records: Bool = false
  )
    -> InspectedImage?
  {
    bytes.withUnsafeBytes {
      inspectELF(
        $0, target: machine, addressLimit: 0x10000, finalized: finalized,
        requiresEntry: requiresEntry, requiresLoaderRecords: records)
    }
  }
}

final class ELFTests: XCTestCase {
  func testRejectsWrappingImageSnapshot() {
    let wrapping = UnsafeRawBufferPointer(start: UnsafeRawPointer(bitPattern: UInt.max - 3), count: 4096)
    XCTAssertNil(inspectELF(
      wrapping, target: ElfMachine.x64, addressLimit: 0x10000,
      finalized: false, requiresEntry: true))
  }

  func testSigningMessagePreflightsOutputAndAliasing() throws {
    var file = ImageFixture(ElfMachine.x64, finalizer: false)
    let image = try XCTUnwrap(file.inspect(ElfMachine.x64))
    let original = file.bytes
    var short = [UInt8](repeating: 0xa5, count: 60)
    file.bytes.withUnsafeMutableBytes { raw in
      let source = UnsafeRawBufferPointer(raw)
      let overlapping = UnsafeMutableRawBufferPointer(rebasing: raw.prefix(128))
      XCTAssertNil(nativeSigningMessage(source, notes: image.notes, into: overlapping))
      XCTAssertNil(short.withUnsafeMutableBytes {
        nativeSigningMessage(source, notes: image.notes, into: $0)
      })
    }
    XCTAssertEqual(file.bytes, original)
    XCTAssertEqual(short, [UInt8](repeating: 0xa5, count: 60))
    var output = [UInt8](repeating: 0xa5, count: 128)
    let count = try file.bytes.withUnsafeBytes { source in
      try output.withUnsafeMutableBytes {
        try XCTUnwrap(nativeSigningMessage(source, notes: image.notes, into: $0))
      }
    }
    var expected = Array("Tarwin native image v1".utf8) + [0]
    expected += Array(original[try XCTUnwrap(image.notes.buildID)])
    let ranges = try [XCTUnwrap(image.notes.train), XCTUnwrap(image.notes.target),
      XCTUnwrap(image.notes.entitlements)]
    for range in ranges {
      let n = UInt32(range.count)
      expected += (0..<4).map { UInt8(truncatingIfNeeded: n >> (8 * $0)) }
      expected += Array(original[range])
    }
    XCTAssertEqual(count, expected.count)
    XCTAssertEqual(Array(output.prefix(count)), expected)
    XCTAssertTrue(output.dropFirst(count).allSatisfy { $0 == 0xa5 })
  }

  func testUnsignedLinkInterchangeIsNotASignedImage() throws {
    var file = ImageFixture(ElfMachine.x64, finalizer: false)
    file.addSections()
    let start = 4096
    file.bytes += [UInt8](repeating: 0, count: 8192 - file.bytes.count)
    let section = 1800
    file.put(UInt64(section), at: 1176, width: 8)
    file.put(148, at: 1184, width: 8)
    file.put(0x3144_4c54, at: section, width: 4)
    file.put(1, at: section + 4, width: 2)
    file.put(8, at: section + 6, width: 2)
    file.put(148, at: section + 8, width: 4)
    for i in 0..<8 { file.put(i == 7 ? 148 : 144, at: section + 16 + i * 16, width: 4) }
    file.put(4, at: section + 20 + 6 * 16, width: 4)
    file.put(1, at: section + 24 + 6 * 16, width: 4)
    file.put(UInt64(start), at: 128, width: 8)
    var notes = [Int: Range<Int>]()
    var pos = start
    for (k, data): (Int, [UInt8]) in [
      (1, [UInt8](repeating: 0, count: 32)), (3, Array("[\"tessera.network.client\"]".utf8)),
      (4, [26, 11, 1, 26, 11, 1, 27, 4, 1]), (5, targetNote("x64.v3", x64Features, 2)),
      (7, [0, 0]),
    ] {
      file.put(8, at: pos, width: 4)
      file.put(UInt64(data.count), at: pos + 4, width: 4)
      file.put(UInt64(k), at: pos + 8, width: 4)
      file.bytes[(pos + 12)..<(pos + 20)] = Array("Tessera\0".utf8)[...]
      let d = (pos + 20)..<(pos + 20 + data.count)
      notes[k] = d
      file.bytes[d] = data[...]
      pos = (d.upperBound + 3) & ~3
    }
    file.put(UInt64(pos - start), at: 152, width: 8)
    var stack = [BlakeCv](
      repeating: BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0), count: 54)
    func setID(_ image: inout ImageFixture) throws {
      let extent = try XCTUnwrap(notes[1])
      let cv = try XCTUnwrap(
        image.bytes.withUnsafeBytes { bytes in
          stack.withUnsafeMutableBufferPointer {
            unsignedBuildID(bytes, descriptor: extent, scratch: $0)
          }
        })
      for (i, w) in [cv.w0, cv.w1, cv.w2, cv.w3, cv.w4, cv.w5, cv.w6, cv.w7].enumerated() {
        image.put(UInt64(w), at: extent.lowerBound + 4 * i, width: 4)
      }
    }
    func inspect(_ image: ImageFixture) -> UnsignedArtifact? {
      image.bytes.withUnsafeBytes { bytes in
        stack.withUnsafeMutableBufferPointer {
          inspectUnsignedArtifact(
            bytes, machine: ElfMachine.x64, addressLimit: 0x10000, finalized: false,
            requiresEntry: true, scratch: $0)
        }
      }
    }
    try setID(&file)
    XCTAssertEqual(inspect(file)?.section, section..<(section + 148))
    XCTAssertNil(file.inspect(ElfMachine.x64))
    var badPassThrough = file
    badPassThrough.put(0, at: 1220, width: 4)
    try setID(&badPassThrough)
    XCTAssertNil(inspect(badPassThrough))
    var orphan = file
    orphan.put(2, at: section + 144, width: 4)
    try setID(&orphan)
    XCTAssertNil(inspect(orphan))
    var gpu = file
    let gpuName = Array(".tirgpu\0".utf8)
    gpu.bytes[1364..<(1364 + gpuName.count)] = gpuName[...]
    gpu.put(UInt64(20 + gpuName.count), at: 1120, width: 8)
    gpu.put(1, at: 1220, width: 4)
    gpu.put(3000, at: 1240, width: 8)
    gpu.put(16, at: 1248, width: 8)
    gpu.bytes[3000..<3008] = [84, 71, 80, 85, 26, 11, 1, 0]
    try setID(&gpu)
    XCTAssertNotNil(inspect(gpu))
    var wrongRevision = gpu
    wrongRevision.bytes[3007] = 1
    try setID(&wrongRevision)
    XCTAssertNil(inspect(wrongRevision))
    var nonzeroGPU = gpu
    nonzeroGPU.put(2, at: section + 144, width: 4)
    nonzeroGPU.put(2, at: 3008, width: 4)
    try setID(&nonzeroGPU)
    XCTAssertNotNil(inspect(nonzeroGPU))
    var mismatchedGPUCount = nonzeroGPU
    mismatchedGPUCount.put(3, at: 3008, width: 4)
    try setID(&mismatchedGPUCount)
    XCTAssertNil(inspect(mismatchedGPUCount))
    gpu.put(1, at: 3008, width: 4)
    try setID(&gpu)
    XCTAssertNil(inspect(gpu))
    var trailing = file
    trailing.bytes[1364..<(1364 + gpuName.count)] = gpuName[...]
    trailing.put(UInt64(20 + gpuName.count), at: 1120, width: 8)
    trailing.put(1, at: 1220, width: 4)
    trailing.put(3000, at: 1240, width: 8)
    trailing.put(17, at: 1248, width: 8)
    trailing.bytes[3000..<3008] = [84, 71, 80, 85, 26, 11, 1, 0]
    try setID(&trailing)
    XCTAssertNil(inspect(trailing))
    var wrongBinaryCount = trailing
    wrongBinaryCount.put(16, at: 1248, width: 8)
    wrongBinaryCount.put(1, at: 3012, width: 4)
    try setID(&wrongBinaryCount)
    XCTAssertNil(inspect(wrongBinaryCount))
    var ridl = file
    let ridlName = Array(".ridlmeta\0".utf8)
    ridl.bytes[1364..<(1364 + ridlName.count)] = ridlName[...]
    ridl.put(UInt64(20 + ridlName.count), at: 1120, width: 8)
    ridl.put(1, at: 1220, width: 4)
    ridl.put(3000, at: 1240, width: 8)
    let uuid = Array(UInt8(1)...16)
    let ridlBlob: [UInt8] = [82, 73, 68, 76, 1, 0, 0, 0, 10, 0, 0, 0]
      + Array("LibTessera".utf8) + [1, 0, 0, 0] + uuid + [0]
      + [0, 0, 0, 0] + Array(repeating: 0, count: 32) + [0, 0, 0, 0]
    ridl.put(UInt64(ridlBlob.count), at: 1248, width: 8)
    ridl.bytes[3000..<(3000 + ridlBlob.count)] = ridlBlob[...]
    try setID(&ridl)
    XCTAssertNotNil(inspect(ridl))
    var badRIDL = ridl
    badRIDL.put(UInt64(ridlBlob.count + 1), at: 1248, width: 8)
    try setID(&badRIDL)
    XCTAssertNil(inspect(badRIDL))
    var corrupt = file
    corrupt.bytes[256] ^= 1
    XCTAssertNil(inspect(corrupt))
    for (kind, relative, byte): (Int, Int, UInt8) in [
      (3, 0, 123), (4, 4, 13), (5, 9, 1), (5, 11, 4), (7, 0, 2),
    ] {
      var bad = file
      let base = try XCTUnwrap(notes[kind]).lowerBound
      bad.bytes[base + relative] = byte
      try setID(&bad)
      XCTAssertNil(inspect(bad))
    }
  }
  func testLoaderSectionDiscovery() {
    var good = ImageFixture(ElfMachine.x64, finalizer: false)
    XCTAssertNil(good.inspect(ElfMachine.x64, records: true))
    good.addSections()
    XCTAssertEqual(good.inspect(ElfMachine.x64, records: true)?.loaderRecords, 1440..<1464)
    let noteStart = imagePage(ElfMachine.x64)
    for (at, value, width): (Int, UInt64, Int) in [
      (40, .max, 8), (58, 0, 2), (60, 0xffff, 2), (62, 4, 2),
      (1092, 1, 4), (1112, .max, 8), (1120, .max, 8),
      (1152, 0xffff_ffff, 4), (1156, 8, 4), (1160, 1, 8),
      (1176, 160, 8), (1176, 256, 8), (1176, noteStart, 8), (1176, 1024, 8),
      (1176, 1344, 8), (1176, .max, 8), (1184, .max, 8), (1216, 11, 4),
    ] {
      var bad = good
      bad.put(value, at: at, width: width)
      XCTAssertNil(bad.inspect(ElfMachine.x64, records: true), "offset \(at)")
    }
    var allocated = good
    allocated.put(2, at: 1160, width: 8)
    XCTAssertNil(allocated.inspect(ElfMachine.x64, records: true))
    good.bytes[1355..<1363] = Array(".tirtrap".utf8)[...]
    XCTAssertNil(good.inspect(ElfMachine.x64, records: true))
    XCTAssertNotNil(good.inspect(ElfMachine.x64))
  }
  func testRejectsNoteSegmentBeginningBeforeLoadedFilePages() {
    var image = ImageFixture(ElfMachine.x64, finalizer: false)
    let noteStart = Int(imagePage(ElfMachine.x64)) - 512
    var pos = noteStart
    func note(_ kind: UInt64, _ size: Int) {
      image.put(8, at: pos, width: 4)
      image.put(UInt64(size), at: pos + 4, width: 4)
      image.put(kind, at: pos + 8, width: 4)
      image.bytes[(pos + 12)..<(pos + 20)] = Array("Tessera\0".utf8)[...]
      pos += 20 + ((size + 3) & ~3)
    }
    note(3, 500)
    note(1, 32)
    for kind in [UInt64(2), 4, 5, 7] { note(kind, 1) }
    image.put(UInt64(noteStart), at: 128, width: 8)
    image.put(UInt64(pos - noteStart), at: 152, width: 8)
    XCTAssertNil(image.inspect(ElfMachine.x64))
  }

  func testNoteSectionMirrorsPTNoteExtent() {
    var image = ImageFixture(ElfMachine.x64, finalizer: false)
    image.addSections()
    let names = Array("\0.shstrtab\0.tirload\0.note.tessera\0".utf8)
    image.bytes[1344..<(1344 + names.count)] = names[...]
    image.put(UInt64(names.count), at: 1120, width: 8)
    func word(_ at: Int) -> UInt64 {
      (0..<8).reduce(UInt64(0)) { $0 | UInt64(image.bytes[at + $1]) << UInt64(8 * $1) }
    }
    let noteStart = word(128)
    let noteSize = word(152)
    image.put(20, at: 1216, width: 4)
    image.put(7, at: 1220, width: 4)
    image.put(0, at: 1224, width: 8)
    image.put(0, at: 1232, width: 8)
    image.put(noteStart, at: 1240, width: 8)
    image.put(noteSize, at: 1248, width: 8)
    XCTAssertNotNil(image.inspect(ElfMachine.x64, records: true))
    for (at, value, width): (Int, UInt64, Int) in [
      (1220, 1, 4), (1224, 2, 8), (1232, 1, 8), (1240, noteStart + 1, 8),
      (1248, noteSize + 1, 8),
    ] {
      var bad = image
      bad.put(value, at: at, width: width)
      XCTAssertNil(bad.inspect(ElfMachine.x64, records: true), "offset \(at)")
    }
  }

  func testRejectsSectionOutsideTesseraInventory() {
    var image = ImageFixture(ElfMachine.x64, finalizer: false)
    image.addSections()
    XCTAssertNotNil(image.inspect(ElfMachine.x64))
    image.bytes[1364..<1371] = Array(".other\0".utf8)[...]
    XCTAssertNil(image.inspect(ElfMachine.x64))
  }

  func testNotesAndEntryOnSupportedMachines() throws {
    for machine in [ElfMachine.aarch64, ElfMachine.x64, ElfMachine.rv64] {
      var image = ImageFixture(machine, finalizer: false)
      let parsed = try XCTUnwrap(image.inspect(machine))
      let noteStart = Int(imagePage(machine))
      XCTAssertEqual(parsed.notes.buildID, (noteStart + 20)..<(noteStart + 52))
      XCTAssertEqual(parsed.notes.signature, (noteStart + 72)..<(noteStart + 73))
      XCTAssertEqual(parsed.entry, 0x4100)
      XCTAssertNil(image.inspect(machine, finalized: true))
      XCTAssertNotNil(ImageFixture(machine, finalizer: true).inspect(machine, finalized: true))
      XCTAssertNil(ImageFixture(machine, finalizer: true).inspect(machine))
      image.put(0, at: 24, width: 8)
      XCTAssertNotNil(image.inspect(machine, requiresEntry: false))
      XCTAssertNil(image.inspect(machine))
    }
  }
  func testRejectsMalformedDynamicSymbolTable() {
    var image = ImageFixture(ElfMachine.x64, finalizer: false)
    image.addSections()
    if image.bytes.count < 1600 {
      image.bytes += [UInt8](repeating: 0, count: 1600 - image.bytes.count)
    }
    let dynamicNames = Array("\0.shstrtab\0.tirload\0.dynsym\0.dynstr\0.text\0".utf8)
    image.bytes[1800..<(1800 + dynamicNames.count)] = dynamicNames[...]
    image.put(1800, at: 1112, width: 8)
    image.put(UInt64(dynamicNames.count), at: 1120, width: 8)
    image.put(6, at: 60, width: 2)
    image.put(20, at: 1216, width: 4)
    image.put(11, at: 1220, width: 4)
    image.put(1500, at: 1240, width: 8)
    image.put(48, at: 1248, width: 8)
    image.put(4, at: 1256, width: 4)
    image.put(1, at: 1260, width: 4)
    image.put(8, at: 1264, width: 8)
    image.put(24, at: 1272, width: 8)
    image.put(28, at: 1280, width: 4)
    image.put(3, at: 1284, width: 4)
    image.put(1560, at: 1304, width: 8)
    image.put(3, at: 1312, width: 8)
    image.put(1, at: 1328, width: 8)
    image.put(36, at: 1344, width: 4)
    image.put(1, at: 1348, width: 4)
    image.put(6, at: 1352, width: 8)
    image.put(0x4100, at: 1360, width: 8)
    image.put(0x100, at: 1368, width: 8)
    image.put(0x20, at: 1376, width: 8)
    image.bytes[1560...1562] = [0, 120, 0]
    image.put(1, at: 1524, width: 4)
    image.bytes[1528] = 0x12
    image.put(5, at: 1530, width: 2)
    image.put(0x4100, at: 1532, width: 8)
    image.put(4, at: 1540, width: 8)
    XCTAssertNotNil(image.inspect(ElfMachine.x64))
    for (at, value, width): (Int, UInt64, Int) in [
      (1220, 1, 4), (1256, 1, 4), (1260, 0, 4), (1272, 0, 8),
      (1500, 1, 1), (1528, 0x22, 1), (1530, 6, 2), (1562, 1, 1),
      (1348, 3, 4), (1352, 2, 8), (1532, 0x40ff, 8), (1540, 0x21, 8),
      (1532, 0x4101, 8), (1368, 0x101, 8), (1224, 2, 8), (1288, 2, 8),
      (1232, 0x5000, 8),
    ] {
      var bad = image
      bad.put(value, at: at, width: width)
      XCTAssertNil(bad.inspect(ElfMachine.x64), "offset \(at)")
    }
  }

  func testDynamicExportedDataObjects() {
    let dynamicNames = Array("\0.shstrtab\0.dynsym\0.dynstr\0.rodata\0.bss\0.data\0.data.rel.ro\0".utf8)
    for (name, type, flags, loadFlags): (UInt64, UInt64, UInt64, UInt64) in [
      (27, 1, 2, 4), (40, 1, 3, 6), (35, 8, 3, 6),
    ] {
      var image = ImageFixture(ElfMachine.x64, finalizer: false)
      image.addSections()
      if image.bytes.count < 2048 {
        image.bytes += [UInt8](repeating: 0, count: 2048 - image.bytes.count)
      }
      image.put(0, at: 24, width: 8)
      image.put(UInt64(loadFlags), at: 68, width: 4)
      image.bytes[1800..<(1800 + dynamicNames.count)] = dynamicNames[...]
      image.put(1800, at: 1112, width: 8)
      image.put(UInt64(dynamicNames.count), at: 1120, width: 8)
      image.put(5, at: 60, width: 2)
      for (at, value, width): (Int, UInt64, Int) in [
        (1152, 11, 4), (1156, 11, 4), (1176, 1500, 8), (1184, 48, 8),
        (1192, 3, 4), (1196, 1, 4), (1200, 8, 8), (1208, 24, 8),
        (1216, 19, 4), (1220, 3, 4), (1240, 1560, 8), (1248, 5, 8), (1264, 1, 8),
        (1280, name, 4), (1284, type, 4), (1288, flags, 8), (1296, 0x40c0, 8),
        (1304, 0xc0, 8), (1312, 0x20, 8), (1336, 1, 8),
      ] {
        image.put(value, at: at, width: width)
      }
      image.bytes[1560...1564] = [0, 111, 98, 106, 0]
      image.put(1, at: 1524, width: 4)
      image.bytes[1528] = 0x11
      image.put(4, at: 1530, width: 2)
      image.put(0x40c0, at: 1532, width: 8)
      image.put(8, at: 1540, width: 8)
      XCTAssertNotNil(image.inspect(ElfMachine.x64, requiresEntry: false), "type \(type)")

      var badType = image
      badType.bytes[1528] = 0x16
      XCTAssertNil(badType.inspect(ElfMachine.x64, requiresEntry: false))
      var badExtent = image
      badExtent.put(0x21, at: 1540, width: 8)
      XCTAssertNil(badExtent.inspect(ElfMachine.x64, requiresEntry: false))
      var badTarget = image
      badTarget.put(1, at: 1280, width: 4)
      XCTAssertNil(badTarget.inspect(ElfMachine.x64, requiresEntry: false))
    }
  }

  func testRejectsNonzeroELFIdentificationPadding() {
    let image = ImageFixture(ElfMachine.x64, finalizer: false)
    XCTAssertNotNil(image.inspect(ElfMachine.x64))
    for index in 9..<16 {
      var bad = image
      bad.bytes[index] = 1
      XCTAssertNil(bad.inspect(ElfMachine.x64), "index \(index)")
    }
  }

  func testRejectsNotesInsideRoundedLoadFilePages() {
    var image = ImageFixture(ElfMachine.x64, finalizer: false)
    let noteStart = Int(imagePage(ElfMachine.x64))
    let notes = Array(image.bytes[noteStart...])
    image.bytes = Array(image.bytes.prefix(512)) + notes
    image.put(512, at: 128, width: 8)
    XCTAssertNil(image.inspect(ElfMachine.x64))
  }

  func testRejectsBuildIDNoteBeforeRoundedLoadEnd() {
    var image = ImageFixture(ElfMachine.x64, finalizer: false)
    let noteStart = Int(imagePage(ElfMachine.x64))
    let buildIDRange = noteStart..<(noteStart + 52)
    let buildID = Array(image.bytes[buildIDRange])
    image.bytes.replaceSubrange(buildIDRange, with: [])
    image.bytes[512..<(512 + buildID.count)] = buildID[...]
    image.put(120, at: 152, width: 8)
    image.put(3, at: 56, width: 2)
    image.put(4, at: 176, width: 4)
    image.put(512, at: 184, width: 8)
    image.put(52, at: 208, width: 8)
    XCTAssertNil(image.inspect(ElfMachine.x64))
  }

  func testRejectsSignatureNoteBeforeRoundedLoadEnd() {
    var image = ImageFixture(ElfMachine.x64, finalizer: false)
    let noteStart = Int(imagePage(ElfMachine.x64))
    let signatureRange = (noteStart + 52)..<(noteStart + 76)
    let signature = Array(image.bytes[signatureRange])
    image.bytes.replaceSubrange(signatureRange, with: [])
    image.bytes[512..<(512 + signature.count)] = signature[...]
    image.put(148, at: 152, width: 8)
    image.put(3, at: 56, width: 2)
    image.put(4, at: 176, width: 4)
    image.put(512, at: 184, width: 8)
    image.put(24, at: 208, width: 8)
    XCTAssertNil(image.inspect(ElfMachine.x64))
  }

  func testRejectsNonzeroNoteDescriptorPadding() {
    var image = ImageFixture(ElfMachine.x64, finalizer: false)
    image.bytes[Int(imagePage(ElfMachine.x64)) + 73] = 1
    XCTAssertNil(image.inspect(ElfMachine.x64))
  }

  func testRejectsNonzeroNoteNamePadding() {
    var image = ImageFixture(ElfMachine.x64, finalizer: false)
    let pos = image.bytes.count
    image.bytes += [UInt8](repeating: 0, count: 16)
    image.put(2, at: pos, width: 4)
    image.put(0, at: pos + 4, width: 4)
    image.put(1, at: pos + 8, width: 4)
    image.bytes[pos + 12] = 88
    image.bytes[pos + 14] = 1
    image.put(UInt64(pos + 16 - Int(imagePage(ElfMachine.x64))), at: 152, width: 8)
    XCTAssertNil(image.inspect(ElfMachine.x64))
  }

  func testRejectsUnknownTesseraNoteType() {
    var image = ImageFixture(ElfMachine.x64, finalizer: false)
    let pos = image.bytes.count
    image.bytes += [UInt8](repeating: 0, count: 24)
    image.put(8, at: pos, width: 4)
    image.put(1, at: pos + 4, width: 4)
    image.put(8, at: pos + 8, width: 4)
    image.bytes[(pos + 12)..<(pos + 20)] = Array("Tessera\0".utf8)[...]
    image.put(UInt64(pos + 24 - Int(imagePage(ElfMachine.x64))), at: 152, width: 8)
    XCTAssertNil(image.inspect(ElfMachine.x64))
  }

  func testRejectsInvalidExtentsAndNotes() {
    let good = ImageFixture(ElfMachine.rv64, finalizer: false)
    XCTAssertNotNil(good.inspect(ElfMachine.rv64))
    let noteStart = UInt64(imagePage(ElfMachine.rv64))
    for (at, value, width): (Int, UInt64, Int) in [
      (68, 7, 4), (24, 0x4120, 8), (120, 3, 4), (120, 2, 4),
      (Int(noteStart + 60), 1, 4), (Int(noteStart + 12), 0, 4),
      (Int(noteStart + 4), 0xffff_ffff, 4), (128, .max - 3, 8),
      (32, .max - 7, 8), (Int(noteStart + 8), 0, 4), (96, .max, 8),
      (136, 1, 8),
    ] {
      var image = good
      image.put(value, at: at, width: width)
      XCTAssertNil(image.inspect(ElfMachine.rv64), "offset \(at)")
    }
    for n in 0..<good.bytes.count {
      var image = good
      image.bytes.removeSubrange(n...)
      XCTAssertNil(image.inspect(ElfMachine.rv64), "prefix \(n)")
    }
  }

  func testLoadPagesCannotAliasEachOtherInFile() {
    var f = ImageFixture(ElfMachine.rv64, finalizer: false)
    f.put(3, at: 56, width: 2)
    f.put(1, at: 176, width: 4)
    f.put(6, at: 180, width: 4)
    f.put(0, at: 184, width: 8)
    f.put(0x6000, at: 192, width: 8)
    f.put(32, at: 208, width: 8)
    f.put(32, at: 216, width: 8)
    f.put(4096, at: 224, width: 8)
    XCTAssertNil(f.inspect(ElfMachine.rv64))
    f.put(0x180, at: 184, width: 8)
    f.put(0x6180, at: 192, width: 8)
    XCTAssertNil(f.inspect(ElfMachine.rv64))
    let originalNoteStart = Int(imagePage(ElfMachine.rv64))
    let noteBytes = Array(f.bytes[originalNoteStart...])
    let relocatedNoteStart = 8192
    if f.bytes.count < relocatedNoteStart + noteBytes.count {
      f.bytes += [UInt8](repeating: 0, count: relocatedNoteStart + noteBytes.count - f.bytes.count)
    }
    f.bytes[relocatedNoteStart..<(relocatedNoteStart + noteBytes.count)] = noteBytes[...]
    f.put(UInt64(relocatedNoteStart), at: 128, width: 8)
    f.put(4096, at: 184, width: 8)
    f.put(0x6000, at: 192, width: 8)
    XCTAssertNotNil(f.inspect(ElfMachine.rv64))
  }

  func testRejectsMalformedRelroProgramHeadersAtInspection() {
    func fixture() -> ImageFixture {
      var image = ImageFixture(ElfMachine.x64, finalizer: false)
      image.put(5, at: 56, width: 2)
      image.put(1, at: 176, width: 4)
      image.put(6, at: 180, width: 4)
      image.put(4096, at: 184, width: 8)
      image.put(0x6000, at: 192, width: 8)
      image.put(0x100, at: 208, width: 8)
      image.put(0x100, at: 216, width: 8)
      image.put(4096, at: 224, width: 8)
      for (header, start) in [(232, 0x6000), (288, 0x6080)] {
        image.put(0x6474_e552, at: header, width: 4)
        image.put(UInt64(4096 + start - 0x6000), at: header + 8, width: 8)
        image.put(UInt64(start), at: header + 16, width: 8)
        image.put(0x80, at: header + 32, width: 8)
        image.put(0x80, at: header + 40, width: 8)
      }
      let originalNoteStart = Int(imagePage(ElfMachine.x64))
      let noteBytes = Array(image.bytes[originalNoteStart...])
      let relocatedNoteStart = 8192
      if image.bytes.count < relocatedNoteStart + noteBytes.count {
        image.bytes += [UInt8](
          repeating: 0, count: relocatedNoteStart + noteBytes.count - image.bytes.count)
      }
      image.bytes[relocatedNoteStart..<(relocatedNoteStart + noteBytes.count)] = noteBytes[...]
      image.put(UInt64(relocatedNoteStart), at: 128, width: 8)
      return image
    }
    XCTAssertNotNil(fixture().inspect(ElfMachine.x64))

    var overlapping = fixture()
    overlapping.put(4223, at: 288 + 8, width: 8)
    overlapping.put(0x607f, at: 288 + 16, width: 8)
    XCTAssertNil(overlapping.inspect(ElfMachine.x64))

    var descending = fixture()
    descending.put(4224, at: 232 + 8, width: 8)
    descending.put(0x6080, at: 232 + 16, width: 8)
    descending.put(4096, at: 288 + 8, width: 8)
    descending.put(0x6000, at: 288 + 16, width: 8)
    XCTAssertNil(descending.inspect(ElfMachine.x64))

    var mismatchedFile = fixture()
    mismatchedFile.put(4225, at: 288 + 8, width: 8)
    XCTAssertNil(mismatchedFile.inspect(ElfMachine.x64))

    var uncovered = fixture()
    uncovered.put(4352, at: 288 + 8, width: 8)
    uncovered.put(0x6100, at: 288 + 16, width: 8)
    XCTAssertNil(uncovered.inspect(ElfMachine.x64))

    var emptyRange = fixture()
    emptyRange.put(0, at: 288 + 32, width: 8)
    emptyRange.put(0, at: 288 + 40, width: 8)
    XCTAssertNotNil(emptyRange.inspect(ElfMachine.x64))
  }
}
