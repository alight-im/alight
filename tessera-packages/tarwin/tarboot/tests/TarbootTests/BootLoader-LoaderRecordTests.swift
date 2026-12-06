import XCTest

@testable import Tarboot

private func le(_ value: UInt64, _ n: Int) -> [UInt8] {
  (0..<n).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
}

private func recordText(_ bytes: [UInt8]) -> [UInt8] {
  le(UInt64(bytes.count), 2) + bytes
}

private struct Records {
  var tables: [[UInt8]]
  var counts: [UInt32]

  init() {
    let slot = le(8, 8)
    let tag = le(0x1234_5678, 4)
    let text = recordText([0x41, 0xc3, 0xa9])
    let uuid = [UInt8](repeating: 1, count: 16)
    let candidate = le(32, 8) + le(2, 2) + recordText([0x61]) + recordText([0x62])
    let defaultCandidate = le(64, 8) + le(0, 2)
    tables = [
      slot + le(3, 8), slot + tag, slot + [0, 0] + uuid + tag + text + text,
      slot + le(0x0010, 2), slot + tag + le(2, 2) + candidate + defaultCandidate,
      slot + le(128, 8), le(0, 4), le(15, 8) + text,
    ]
    counts = [2, 1, 1, 1, 1, 1, 1, 1]
  }

  func serialized() -> [UInt8] {
    var pos = 16 + 16 * tables.count
    let total = pos + tables.reduce(0) { $0 + $1.count }
    var b: [UInt8] = [84, 76, 68, 49, tables.count == 9 ? 2 : 1, 0, UInt8(tables.count), 0]
    b += le(UInt64(total), 4) + [0, 0, 0, 0]
    for (i, t) in tables.enumerated() {
      b += le(UInt64(pos), 4) + le(UInt64(t.count), 4) + le(UInt64(counts[i]), 4) + [0, 0, 0, 0]
      pos += t.count
    }
    for t in tables { b += t }
    return b
  }
}

private func readRecords(_ bytes: [UInt8]) -> LoaderDirectory? {
  bytes.withUnsafeBytes { inspectLoaderRecords($0, addressLimit: 4096) }
}


final class BootLoaderLoaderRecordTests: XCTestCase {
  func testRuntimeTableRejectsReservedIdentifiers() throws {
    let valid = Records().serialized()
    let directory = try XCTUnwrap(readRecords(valid))
    let identifierAt = directory[.runtime].bytes.lowerBound + 8
    for id: UInt16 in [0x0013, 0x0022, 0x0066, 0x0083, 0x0098, 0x00a1, 0x0863, 0x08e3] {
      var bytes = valid
      bytes[identifierAt..<(identifierAt + 2)] = le(UInt64(id), 2)[...]
      XCTAssertNil(readRecords(bytes), "reserved runtime id \(String(id, radix: 16))")
    }
    for id: UInt16 in [0x0001, 0x0065, 0x0082, 0x0170, 0x0182, 0x0097, 0x00a0, 0x0862, 0x08e2, 0xf000] {
      var bytes = valid
      bytes[identifierAt..<(identifierAt + 2)] = le(UInt64(id), 2)[...]
      XCTAssertNotNil(readRecords(bytes), "assigned runtime id \(String(id, radix: 16))")
    }
  }

  func testDispatchRecordRequiresFeaturelessDefaultMember() {
    var records = Records()
    let slot = le(8, 8)
    let tag = le(0x1234_5678, 4)
    let preferred = le(32, 8) + le(1, 2) + recordText([0x61])
    let fallback = le(64, 8) + le(0, 2)

    records.tables[4] = slot + tag + le(1, 2) + preferred
    XCTAssertNil(
      readRecords(records.serialized()),
      "a dispatch set with only feature-bearing candidates has no defined fallback")

    records.tables[4] = slot + tag + le(2, 2) + preferred + fallback
    XCTAssertNotNil(readRecords(records.serialized()))
  }

  func testDamagedRecordsAreReadAsTheKernelLoaderReadsThem() {
    let slot = le(8, 8)
    let tag = le(0x1234_5678, 4)
    let preferred = le(32, 8) + le(1, 2) + recordText([0x61])
    var withoutDefault = Records()
    withoutDefault.tables[4] = slot + tag + le(1, 2) + preferred
    var defaultFirst = Records()
    defaultFirst.tables[4] = slot + tag + le(2, 2) + le(64, 8) + le(0, 2) + preferred
    var accepted = 0
    for records in [Records(), withoutDefault, defaultFirst] {
      let valid = records.serialized()
      XCTAssertTrue(loaderRecordsAreReadAsTheKernelLoaderReadsThem(valid))
      var bytes = valid
      for index in valid.indices {
        for damaged in [valid[index] ^ 1, valid[index] ^ 0x80, valid[index] == 0 ? 2 : 0] {
          bytes[index] = damaged
          XCTAssertTrue(
            loaderRecordsAreReadAsTheKernelLoaderReadsThem(bytes), "byte \(index) = \(damaged)")
          if readRecords(bytes) != nil { accepted += 1 }
        }
        bytes[index] = valid[index]
      }
    }
    // Some damage leaves the records acceptable, so agreement was tested on
    // acceptance as well as on refusal.
    XCTAssertGreaterThan(accepted, 0)
  }

  func testKernelInstallationRequiresKernelProfileAndRelativeOnlyRecords() throws {
    var file = [UInt8](repeating: 0, count: 0x5000)
    func put(_ value: UInt64, _ at: Int, _ size: Int) {
      file[at..<(at + size)] = le(value, size)[...]
    }
    put(0x464c_457f, 0, 4)
    file[4...6] = [2, 1, 1]
    put(3, 16, 2)
    put(UInt64(ElfMachine.x64), 18, 2)
    put(1, 20, 4)
    put(2, 24, 8)
    put(64, 32, 8)
    put(0x4000, 40, 8)
    put(64, 52, 2)
    put(56, 54, 2)
    put(3, 56, 2)
    put(64, 58, 2)
    put(3, 60, 2)
    put(1, 62, 2)
    for (at, flags, offset, address, length): (Int, UInt64, UInt64, UInt64, UInt64) in [
      (64, 5, 0x1000, 0, 4), (120, 6, 0x2000, 0x2000, 16),
    ] {
      put(1, at, 4)
      put(flags, at + 4, 4)
      put(offset, at + 8, 8)
      put(address, at + 16, 8)
      put(length, at + 32, 8)
      put(0x1000, at + 40, 8)
      put(0x1000, at + 48, 8)
    }
    file[0x1000..<0x1004] = [1, 2, 3, 4]
    put(0x10, 0x2000, 8)
    put(0x20, 0x2008, 8)
    put(4, 176, 4)
    put(0x3000, 176 + 8, 8)
    var note = 0x3000
    var profileOffset = 0
    for (kind, payload): (UInt64, [UInt8]) in [
      (1, [UInt8](repeating: 0, count: 32)), (3, Array("[]".utf8)),
      (4, [1]), (5, [1]), (7, [3, 4]),
    ] {
      put(8, note, 4)
      put(UInt64(payload.count), note + 4, 4)
      put(kind, note + 8, 4)
      file[(note + 12)..<(note + 20)] = Array("Tessera\0".utf8)[...]
      file[(note + 20)..<(note + 20 + payload.count)] = payload[...]
      if kind == 7 { profileOffset = note + 20 }
      note += 20 + ((payload.count + 3) & ~3)
    }
    put(UInt64(note - 0x3000), 176 + 32, 8)
    let names = Array("\0.tirload\0".utf8)
    file[0x4300..<(0x4300 + names.count)] = names[...]
    put(3, 0x4000 + 64 + 4, 4)
    put(0x4300, 0x4000 + 64 + 24, 8)
    put(UInt64(names.count), 0x4000 + 64 + 32, 8)
    put(1, 0x4000 + 128, 4)
    put(1, 0x4000 + 128 + 4, 4)
    put(0x4400, 0x4000 + 128 + 24, 8)
    var records = Records()
    records.tables = [le(0x2000, 8) + le(3, 8), [], [], [], [], [], le(0, 4), []]
    records.counts = [2, 0, 0, 0, 0, 0, 1, 0]
    func setRecords() {
      let bytes = records.serialized()
      file[0x4400..<(0x4400 + bytes.count)] = bytes[...]
      put(UInt64(bytes.count), 0x4000 + 128 + 32, 8)
    }
    setRecords()
    var memory = [UInt8](repeating: 0xa5, count: 0x3000)
    let virtual: UInt64 = 0xffff_8000_0000_0000
    let physical: UInt64 = 0x4000_0000
    func install(virtualBase: UInt64, physicalBase: UInt64) throws -> UInt64? {
      try file.withUnsafeBytes { bytes in
        let image = try XCTUnwrap(inspectLayout(
          bytes, target: ElfMachine.x64, addressLimit: 0x10000,
          finalized: false, requiresEntry: true, requiresLoaderRecords: true))
        return memory.withUnsafeMutableBytes {
          installKernelImage(
            image, file: bytes, memory: $0, virtualBase: virtualBase, physicalBase: physicalBase)
        }
      }
    }
    func installEvidence(virtualBase: UInt64, physicalBase: UInt64) throws
      -> KernelImageInstallationRefusal?
    {
      try file.withUnsafeBytes { bytes in
        let image = try XCTUnwrap(inspectLayout(
          bytes, target: ElfMachine.x64, addressLimit: 0x10000,
          finalized: false, requiresEntry: true, requiresLoaderRecords: true))
        var refusal: KernelImageInstallationRefusal?
        _ = memory.withUnsafeMutableBytes {
          installKernelImageAdmission(
            image, file: bytes, memory: $0, virtualBase: virtualBase, physicalBase: physicalBase,
            refusal: &refusal)
        }
        return refusal
      }
    }
    XCTAssertEqual(try install(virtualBase: virtual, physicalBase: physical), physical + 2)
    var expected = [UInt8](repeating: 0, count: memory.count)
    expected[0..<4] = [1, 2, 3, 4]
    expected[0x2000..<0x2008] = le(virtual + 0x10, 8)[...]
    expected[0x2008..<0x2010] = le(virtual + 0x20, 8)[...]
    XCTAssertEqual(memory, expected)
    memory = [UInt8](repeating: 0xa5, count: memory.count)
    let before = memory
    XCTAssertNil(try install(virtualBase: virtual + 1, physicalBase: physical))
    XCTAssertEqual(try installEvidence(virtualBase: virtual + 1, physicalBase: physical), .invalidKernelPlacement)
    XCTAssertNil(try install(virtualBase: 0x4000_0000, physicalBase: physical))
    XCTAssertEqual(try installEvidence(virtualBase: 0x4000_0000, physicalBase: physical), .invalidKernelPlacement)
    XCTAssertNil(try install(virtualBase: virtual, physicalBase: physical + 1))
    XCTAssertEqual(try installEvidence(virtualBase: virtual, physicalBase: physical + 1), .invalidKernelPlacement)
    XCTAssertEqual(memory, before)
    file[profileOffset] = 0
    XCTAssertNil(try install(virtualBase: virtual, physicalBase: physical))
    XCTAssertEqual(
      try installEvidence(virtualBase: virtual, physicalBase: physical),
      .wrongKernelProfile(profile: 0, kind: 4))
    XCTAssertEqual(memory, before)
    file[profileOffset] = 3
    records.tables[3] = le(0x2008, 8) + le(1, 2)
    records.counts[3] = 1
    setRecords()
    XCTAssertNil(try install(virtualBase: virtual, physicalBase: physical))
    XCTAssertEqual(try installEvidence(virtualBase: virtual, physicalBase: physical), .malformedLoaderRecords)
    XCTAssertEqual(memory, before)
    records.tables[3] = []
    records.counts[3] = 0
    records.tables[6] = le(1, 4)
    setRecords()
    XCTAssertNil(try install(virtualBase: virtual, physicalBase: physical))
    XCTAssertEqual(try installEvidence(virtualBase: virtual, physicalBase: physical), .forbiddenLoaderRecords)
    XCTAssertEqual(memory, before)
  }

  func testStageImageAndRelativeRelocationsAreAtomic() throws {
    var file = [UInt8](repeating: 0, count: 0x3000)
    func put(_ value: UInt64, _ at: Int, _ size: Int) {
      file[at..<(at + size)] = le(value, size)[...]
    }
    put(UInt64(ElfMachine.x64), 18, 2)
    for (at, flags, offset, address, length): (Int, UInt64, UInt64, UInt64, UInt64) in [
      (64, 5, 0x1000, 0, 4), (120, 6, 0x2000, 0x2000, 16),
    ] {
      put(1, at, 4)
      put(flags, at + 4, 4)
      put(offset, at + 8, 8)
      put(address, at + 16, 8)
      put(length, at + 32, 8)
      put(0x1000, at + 40, 8)
      put(0x1000, at + 48, 8)
    }
    file[0x1000..<0x1004] = [1, 2, 3, 4]
    put(0x10, 0x2000, 8)
    put(0x20, 0x2008, 8)
    let image = InspectedImage(
      entry: 0, notes: ImageNotes(), programHeaders: 64..<176, loaderRecords: nil)
    var records = Records()
    records.tables = [le(0x2000, 8) + le(3, 8), [], [], [], [], [], le(0, 4), []]
    records.counts = [2, 0, 0, 0, 0, 0, 1, 0]
    var memory = [UInt8](repeating: 0xa5, count: 0x3000)
    let aliasSection = records.serialized()
    let aliasDirectory = try XCTUnwrap(aliasSection.withUnsafeBytes {
      inspectLoaderRecords($0, addressLimit: 0x10000)
    })
    memory[0..<aliasSection.count] = aliasSection[...]
    let aliasBefore = memory
    XCTAssertFalse(file.withUnsafeBytes { bytes in
      memory.withUnsafeMutableBytes { destination in
        installImageWithRelativeRelocations(
          image, directory: aliasDirectory, file: bytes,
          section: UnsafeRawBufferPointer(rebasing: destination[..<aliasSection.count]),
          memory: destination, imageBase: 0x4000_0000)
      }
    })
    XCTAssertEqual(memory, aliasBefore)
    memory = [UInt8](repeating: 0xa5, count: 0x3000)
    func install(base: UInt64 = 0x4000_0000) throws -> Bool {
      let section = records.serialized()
      let directory = try XCTUnwrap(section.withUnsafeBytes {
        inspectLoaderRecords($0, addressLimit: 0x10000)
      })
      return file.withUnsafeBytes { bytes in
        section.withUnsafeBytes { recordBytes in
          memory.withUnsafeMutableBytes {
            installImageWithRelativeRelocations(
              image, directory: directory, file: bytes, section: recordBytes,
              memory: $0, imageBase: base)
          }
        }
      }
    }
    XCTAssertTrue(try install())
    var expected = [UInt8](repeating: 0, count: memory.count)
    expected[0..<4] = [1, 2, 3, 4]
    expected[0x2000..<0x2008] = le(0x4000_0010, 8)[...]
    expected[0x2008..<0x2010] = le(0x4000_0020, 8)[...]
    XCTAssertEqual(memory, expected)

    memory = [UInt8](repeating: 0xa5, count: memory.count)
    let before = memory
    put(UInt64.max, 0x2008, 8)
    XCTAssertFalse(try install(), "late relocation overflow")
    XCTAssertEqual(memory, before)
    put(0x20, 0x2008, 8)
    XCTAssertFalse(try install(base: .max), "reservation address overflow")
    XCTAssertEqual(memory, before)
    memory = [UInt8](repeating: 0xa5, count: 0x2008)
    XCTAssertFalse(try install(), "reservation does not cover the final slot")
    XCTAssertEqual(memory, [UInt8](repeating: 0xa5, count: 0x2008))
    memory = before
    records.tables[0] = le(0, 8)
    records.counts[0] = 1
    XCTAssertFalse(try install(), "code is not a relocation destination")
    XCTAssertEqual(memory, before)
    records.tables[0] = le(0x2000, 8)
    put(7, 120 + 4, 4)
    XCTAssertFalse(try install(), "invalid later segment")
    XCTAssertEqual(memory, before)
  }

  func testKernelProfilePermitsOnlyRelativeRelocations() throws {
    var kernel = Records()
    for i in 0..<8 where i != 0 && i != 6 {
      kernel.tables[i] = []
      kernel.counts[i] = 0
    }
    let baseline = kernel
    let directory = try XCTUnwrap(readRecords(kernel.serialized()))
    XCTAssertTrue(loaderRecordsPermitted(profile: 3, records: directory, gpuEntries: 0))
    for table in [1, 2, 3, 4, 5, 7] {
      kernel = baseline
      kernel.tables[table] = Records().tables[table]
      kernel.counts[table] = Records().counts[table]
      let prohibited = try XCTUnwrap(readRecords(kernel.serialized()))
      XCTAssertFalse(
        loaderRecordsPermitted(profile: 3, records: prohibited, gpuEntries: 0),
        "kernel table \(table) requires the kernel loader")
      XCTAssertTrue(
        loaderRecordsPermitted(profile: 0, records: prohibited, gpuEntries: 0),
        "profile-independent table \(table)")
    }
    XCTAssertFalse(
      loaderRecordsPermitted(profile: 3, records: directory, gpuEntries: 1),
      "kernel GPU entries require libtirrt registration")
  }

  func testApplyRelativeRelocationsIsRebasedAndAtomic() throws {
    var records = Records()
    for i in 0..<8 where i != 6 {
      records.tables[i] = []
      records.counts[i] = 0
    }
    records.tables[0] = le(0x20, 8) + le(7, 8)
    records.counts[0] = 2
    let serialized = records.serialized()
    let directory = try XCTUnwrap(serialized.withUnsafeBytes {
      inspectLoaderRecords($0, addressLimit: 0x100)
    })
    var memory = [UInt8](repeating: 0, count: 0x100)
    func put(_ value: UInt64, _ at: Int) { memory[at..<(at + 8)] = le(value, 8)[...] }
    func word(_ at: Int) -> UInt64 {
      var value: UInt64 = 0
      for i in 0..<8 { value |= UInt64(memory[at + i]) << UInt64(i * 8) }
      return value
    }
    put(1, 0x20)
    put(2, 0x28)
    put(3, 0x30)
    let applied = serialized.withUnsafeBytes { section in
      memory.withUnsafeMutableBytes { memory in
        applyRelativeRelocations(
          directory, section: section, memory: memory, imageBase: 0x1000)
      }
    }
    XCTAssertTrue(applied)
    XCTAssertEqual(word(0x20), 0x1001)
    XCTAssertEqual(word(0x28), 0x1002)
    XCTAssertEqual(word(0x30), 0x1003)

    memory = [UInt8](repeating: 0, count: 0x100)
    put(1, 0x20)
    put(2, 0x28)
    put(UInt64.max, 0x30)
    let overflow = serialized.withUnsafeBytes { section in
      memory.withUnsafeMutableBytes { memory in
        applyRelativeRelocations(
          directory, section: section, memory: memory, imageBase: 0x1000)
      }
    }
    XCTAssertFalse(overflow)
    XCTAssertEqual(word(0x20), 1, "late overflow must not leave earlier writes behind")
    XCTAssertEqual(word(0x28), 2)
    XCTAssertEqual(word(0x30), UInt64.max)

    records.tables[0] = le(0x100, 8)
    records.counts[0] = 1
    let outside = records.serialized()
    let outsideDirectory = try XCTUnwrap(outside.withUnsafeBytes {
      inspectLoaderRecords($0, addressLimit: UInt64.max)
    })
    let outOfRange = outside.withUnsafeBytes { section in
      memory.withUnsafeMutableBytes { memory in
        applyRelativeRelocations(
          outsideDirectory, section: section, memory: memory, imageBase: 0x1000)
      }
    }
    XCTAssertFalse(outOfRange)
  }

  func testApplyPlainAuthenticatedRelocationsIsRebasedAtomicAndMachineExact() throws {
    var records = Records()
    for i in 0..<8 where i != 6 {
      records.tables[i] = []
      records.counts[i] = 0
    }
    records.tables[1] = le(0x40, 8) + le(0xabcd_0001, 4)
    records.counts[1] = 1
    let serialized = records.serialized()
    let directory = try XCTUnwrap(serialized.withUnsafeBytes {
      inspectLoaderRecords($0, addressLimit: 0x100)
    })
    var memory = [UInt8](repeating: 0, count: 0x100)
    memory[0x40..<0x48] = le(0x20, 8)[...]
    func word() -> UInt64 {
      var value: UInt64 = 0
      for i in 0..<8 { value |= UInt64(memory[0x40 + i]) << UInt64(i * 8) }
      return value
    }
    func apply(_ machine: UInt16, base: UInt64 = 0x1000) -> Bool {
      serialized.withUnsafeBytes { section in
        memory.withUnsafeMutableBytes {
          applyPlainAuthenticatedRelocations(
            directory, section: section, memory: $0, imageBase: base, machine: machine)
        }
      }
    }
    XCTAssertTrue(apply(ElfMachine.x64))
    XCTAssertEqual(word(), 0x1020)
    memory[0x40..<0x48] = le(UInt64.max, 8)[...]
    XCTAssertFalse(apply(ElfMachine.rv64), "overflow is rejected")
    XCTAssertEqual(word(), UInt64.max, "overflow leaves no partial write")
    memory[0x40..<0x48] = le(0x20, 8)[...]
    XCTAssertFalse(apply(ElfMachine.aarch64), "AArch64 requires process-key signing")
    XCTAssertEqual(word(), 0x20)
    XCTAssertFalse(apply(0), "unknown machine")
    var misaligned = serialized
    misaligned[directory[.authenticated].bytes.lowerBound] = 0x41
    let before = memory
    XCTAssertFalse(misaligned.withUnsafeBytes { section in
      memory.withUnsafeMutableBytes {
        applyPlainAuthenticatedRelocations(
          directory, section: section, memory: $0, imageBase: 0x1000, machine: ElfMachine.x64)
      }
    })
    XCTAssertEqual(memory, before)
  }

  func testTruncatedOrExtendedRecords() {
    for i in 0..<8 {
      let original = Records()
      for n in 0..<original.tables[i].count {
        var damaged = original
        damaged.tables[i] = Array(damaged.tables[i].prefix(n))
        XCTAssertNil(readRecords(damaged.serialized()), "table \(i), prefix \(n)")
      }
      var extra = original
      extra.tables[i].append(0)
      XCTAssertNil(readRecords(extra.serialized()))
      extra = original
      extra.counts[i] = .max
      XCTAssertNil(readRecords(extra.serialized()))
    }
  }

  func testDirectoryAndFieldRules() {
    let original = Records()
    for at in [0, 4, 6, 8, 12, 16, 20, 28, 32, 48, 64, 80, 96, 112, 128, 140] {
      var b = original.serialized()
      b[at] ^= 0xff
      XCTAssertNil(readRecords(b))
    }
    for (table, at, value): (Int, Int, UInt8) in [
      (0, 0, 1), (0, 0, 2), (1, 0, 7), (2, 8, 3), (2, 9, 1), (3, 1, 16),
      (4, 12, 0), (4, 14, 2), (4, 29, 97), (5, 0, 255), (7, 1, 16),
    ] {
      var f = original
      f.tables[table][at] = value
      XCTAssertNil(readRecords(f.serialized()), "table \(table) at \(at)")
    }
    for tag in [0, 0x100000, 0x1234_5017, 0xfa1e_0ff3, 0xd503_245f] as [UInt64] {
      var f = original
      f.tables[1].replaceSubrange(8..<12, with: le(tag, 4))
      XCTAssertNil(readRecords(f.serialized()))
    }
    for invalid in [
      [0], [], [0xc0, 0x80], [0xed, 0xa0, 0x80], [0xf4, 0x90, 0x80, 0x80],
      [0xe2, 0x82], [0x80], [0xf0, 0x80, 0x80, 0x80], [0xc2, 0x20],
    ] as [[UInt8]] {
      var f = original
      f.tables[7] = le(0, 8) + recordText(invalid)
      XCTAssertNil(readRecords(f.serialized()))
    }
  }
}
