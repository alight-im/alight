import XCTest

@testable import TarwinLoader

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

private struct TestStorageSigner: StoragePointerSigner {
  var calls: [(UInt64, UInt64)] = []
  var failAt: Int?
  mutating func sign(target: UInt64, modifier: UInt64) -> UInt64? {
    calls.append((target, modifier))
    return calls.count == failAt ? nil : target ^ modifier
  }
}

final class LoaderRecordTests: XCTestCase {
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

  func testRecordReadersRejectWrappingSnapshot() throws {
    let directory = try XCTUnwrap(readRecords(Records().serialized()))
    let wrapping = UnsafeRawBufferPointer(start: UnsafeRawPointer(bitPattern: UInt.max - 3), count: 4096)
    XCTAssertNil(inspectLoaderRecords(wrapping, addressLimit: 4096))
    XCTAssertNil(LoaderImportCursor(directory, section: wrapping))
    XCTAssertNil(LoaderRuntimeCursor(directory, section: wrapping))
  }

  func testPlainRelocationsAndBindingsRejectAliasedInputs() throws {
    let text = recordText(Array("symbol".utf8))
    var records = Records()
    records.tables = [
      le(0, 8), le(8, 8) + le(0x1234_5678, 4),
      le(16, 8) + [0, 0] + [UInt8](repeating: 1, count: 16) + le(0x1234_5678, 4) + text + text,
      le(24, 8) + le(7, 2), [], le(32, 8) + le(0, 8), le(0, 4), [],
    ]
    records.counts = [1, 1, 1, 1, 0, 1, 1, 0]
    let section = records.serialized()
    let directory = try XCTUnwrap(readRecords(section))
    let values: [UInt64] = [0x4000]
    let bindings = [ResolvedRuntimeBinding(identifier: 7, address: 0x4000)]
    func rejects(_ operation: (UnsafeRawBufferPointer, UnsafeMutableRawBufferPointer) -> Bool) {
      var storage = section + [UInt8](repeating: 0, count: 512)
      let before = storage
      let result = storage.withUnsafeMutableBytes { memory in
        operation(.init(rebasing: memory[..<section.count]), memory)
      }
      XCTAssertFalse(result)
      XCTAssertEqual(storage, before)
    }
    rejects { applyRelativeRelocations(directory, section: $0, memory: $1, imageBase: 0) }
    rejects { applyPlainAuthenticatedRelocations(
      directory, section: $0, memory: $1, imageBase: 0, machine: ElfMachine.x64) }
    rejects { applyTLSOffsets(directory, section: $0, memory: $1, blockOffset: 0) }
    rejects { bytes, memory in
      values.withUnsafeBufferPointer {
        applyPlainImportBindings(
          directory, section: bytes, memory: memory, machine: ElfMachine.x64, addresses: $0)
      }
    }
    rejects { bytes, memory in
      bindings.withUnsafeBufferPointer {
        applyPlainRuntimeBindings(
          directory, section: bytes, memory: memory, machine: ElfMachine.x64, bindings: $0)
      }
    }
    var words = [UInt64](repeating: 0x4000, count: 16)
    XCTAssertFalse(section.withUnsafeBytes { bytes in
      words.withUnsafeMutableBufferPointer { buffer in
        applyPlainImportBindings(
          directory, section: bytes, memory: .init(buffer), machine: ElfMachine.x64,
          addresses: .init(start: buffer.baseAddress, count: 1))
      }
    })
    XCTAssertEqual(words, [UInt64](repeating: 0x4000, count: 16))
    var runtimeStorage = [ResolvedRuntimeBinding](
      repeating: .init(identifier: 7, address: 0x4000), count: 8)
    XCTAssertFalse(section.withUnsafeBytes { bytes in
      runtimeStorage.withUnsafeMutableBufferPointer { buffer in
        applyPlainRuntimeBindings(
          directory, section: bytes, memory: .init(buffer), machine: ElfMachine.x64,
          bindings: .init(start: buffer.baseAddress, count: 1))
      }
    })
    XCTAssertEqual(runtimeStorage.map(\.address), [UInt64](repeating: 0x4000, count: 8))
  }

  func testArmAuthenticatedRelocationsStageBeforeWriting() throws {
    var records = Records()
    records.tables = [[], le(8, 8) + le(0x1234_5678, 4) + le(24, 8) + le(0x1234_5678, 4),
      [], [], [], [], le(0, 4), []]
    records.counts = [0, 2, 0, 0, 0, 0, 1, 0]
    let section = records.serialized()
    let directory = try XCTUnwrap(readRecords(section))
    var image = [UInt8](repeating: 0, count: 64)
    image[8..<16] = le(16, 8)[...]
    image[24..<32] = le(48, 8)[...]
    let original = image
    var work = [UInt8](repeating: 0, count: 16)
    var signer = TestStorageSigner(failAt: 2)
    func apply(_ base: UInt64 = 0x1000) -> Bool {
      section.withUnsafeBytes { input in
        image.withUnsafeMutableBytes { memory in
          work.withUnsafeMutableBytes {
            applyArmAuthenticatedRelocations(
              directory, section: input, memory: memory, imageBase: base,
              scratch: $0, signer: &signer)
          }
        }
      }
    }
    XCTAssertFalse(apply())
    XCTAssertEqual(image, original)
    XCTAssertEqual(signer.calls.count, 2)
    signer = TestStorageSigner()
    XCTAssertTrue(apply())
    XCTAssertEqual(signer.calls.map(\.0), [0x1010, 0x1030])
    XCTAssertEqual(signer.calls.map(\.1), [0x5678_0000_0000_1008, 0x5678_0000_0000_1018])
    XCTAssertEqual(Array(image[8..<16]), le(0x1010 ^ 0x5678_0000_0000_1008, 8))
    XCTAssertEqual(Array(image[24..<32]), le(0x1030 ^ 0x5678_0000_0000_1018, 8))
    image = original
    image[24..<32] = le(.max, 8)[...]
    let overflow = image
    signer = TestStorageSigner()
    XCTAssertFalse(apply())
    XCTAssertTrue(signer.calls.isEmpty)
    XCTAssertEqual(image, overflow)
    image = original
    XCTAssertFalse(apply(1))
    XCTAssertTrue(signer.calls.isEmpty)
    var invalid = section
    let tag = directory[.authenticated].bytes.lowerBound + 8
    invalid[tag..<tag + 4] = [0, 0, 0, 0]
    XCTAssertFalse(invalid.withUnsafeBytes { input in
      image.withUnsafeMutableBytes { memory in
        work.withUnsafeMutableBytes {
          applyArmAuthenticatedRelocations(
            directory, section: input, memory: memory, imageBase: 0x1000,
            scratch: $0, signer: &signer)
        }
      }
    })
    XCTAssertTrue(signer.calls.isEmpty)
    XCTAssertEqual(image, original)
    XCTAssertFalse(section.withUnsafeBytes { input in
      image.withUnsafeMutableBytes { memory in
        applyArmAuthenticatedRelocations(
          directory, section: input, memory: memory, imageBase: 0x1000,
          scratch: .init(rebasing: memory[32..<48]), signer: &signer)
      }
    })
    XCTAssertEqual(image, original)
  }

  func testRuntimeCursorPreservesIdentifiersAndSlots() throws {
    var records = Records()
    records.tables = [[], [], [], le(8, 8) + le(1, 2) + le(16, 8) + le(0xffff, 2),
      [], [], le(0, 4), []]
    records.counts = [0, 0, 0, 2, 0, 0, 1, 0]
    let section = records.serialized()
    let directory = try XCTUnwrap(readRecords(section))
    try section.withUnsafeBytes { bytes in
      var cursor = try XCTUnwrap(LoaderRuntimeCursor(directory, section: bytes))
      let first = try XCTUnwrap(cursor.next())
      XCTAssertEqual(first.slot, 8)
      XCTAssertEqual(first.identifier, 1)
      let second = try XCTUnwrap(cursor.next())
      XCTAssertEqual(second.slot, 16)
      XCTAssertEqual(second.identifier, 0xffff)
      XCTAssertNil(cursor.next())
      XCTAssertNil(LoaderRuntimeCursor(
        directory, section: .init(rebasing: bytes[..<(directory[.runtime].bytes.upperBound - 1)])))
    }
    var malformed = section
    malformed[directory[.runtime].bytes.lowerBound] = 9
    XCTAssertFalse(malformed.withUnsafeBytes { LoaderRuntimeCursor(directory, section: $0) != nil })
  }

  func testImportCursorPreservesBindingIdentities() throws {
    let uuid = (1...16).map(UInt8.init)
    let first = le(8, 8) + [0, 0] + uuid + le(0x1234_5678, 4)
      + recordText(Array("org.framework".utf8)) + recordText(Array("run".utf8))
    let second = le(16, 8) + [1, 1] + [UInt8](repeating: 0, count: 16) + le(0, 4)
      + recordText(Array("org.package".utf8)) + recordText(Array("data".utf8))
    var records = Records()
    records.tables = [[], [], first + second, [], [], [], le(0, 4), []]
    records.counts = [0, 0, 2, 0, 0, 0, 1, 0]
    let section = records.serialized()
    let directory = try XCTUnwrap(readRecords(section))
    try section.withUnsafeBytes { bytes in
      var cursor = try XCTUnwrap(LoaderImportCursor(directory, section: bytes))
      let function = try XCTUnwrap(cursor.next())
      XCTAssertEqual(function.slot, 8)
      XCTAssertEqual(function.kind, .function)
      XCTAssertEqual(function.moduleKind, .ridl)
      XCTAssertEqual(Array(bytes[function.abiUUID]), uuid)
      XCTAssertEqual(function.typeTag, 0x1234_5678)
      XCTAssertEqual(Array(bytes[function.module]), Array("org.framework".utf8))
      XCTAssertEqual(Array(bytes[function.symbol]), Array("run".utf8))
      let data = try XCTUnwrap(cursor.next())
      XCTAssertEqual(data.slot, 16)
      XCTAssertEqual(data.kind, .data)
      XCTAssertEqual(data.moduleKind, .packageFramework)
      XCTAssertEqual(Array(bytes[data.abiUUID]), [UInt8](repeating: 0, count: 16))
      XCTAssertEqual(data.typeTag, 0)
      XCTAssertEqual(Array(bytes[data.module]), Array("org.package".utf8))
      XCTAssertEqual(Array(bytes[data.symbol]), Array("data".utf8))
      XCTAssertNil(cursor.next())
      XCTAssertNil(LoaderImportCursor(
        directory, section: .init(rebasing: bytes[..<(directory[.imports].bytes.upperBound - 1)])))
    }
    var malformed = section
    malformed[directory[.imports].bytes.lowerBound + 8] = 2
    XCTAssertFalse(malformed.withUnsafeBytes { LoaderImportCursor(directory, section: $0) != nil })
  }

  func testCPUFeatureBytesUseNamedTrustedProviderAtomically() throws {
    struct Provider: CPUFeatureByteProvider {
      var failSecond = false
      var names: [String] = []
      mutating func value(forFeature name: UnsafeRawBufferPointer) -> UInt8? {
        let text = String(decoding: name, as: UTF8.self)
        names.append(text)
        if text == "aes" { return 0xa5 }
        if text == "sve2" && !failSecond { return 0x5a }
        return nil
      }
    }
    var records = Records()
    records.tables = [[], [], [], [], [], [], le(0, 4),
      le(2, 8) + recordText(Array("aes".utf8))
        + le(9, 8) + recordText(Array("sve2".utf8))]
    records.counts = [0, 0, 0, 0, 0, 0, 1, 2]
    let section = records.serialized()
    let directory = try XCTUnwrap(readRecords(section))
    XCTAssertEqual(featureByteScratchCount(directory), 2)
    var memory = [UInt8](repeating: 0xcc, count: 12)
    var scratch = [UInt8](repeating: 0, count: 3)
    var provider = Provider()
    func apply() -> Bool {
      section.withUnsafeBytes { bytes in
        memory.withUnsafeMutableBytes { output in
          scratch.withUnsafeMutableBytes {
            applyCPUFeatureBytes(
              directory, section: bytes, memory: output, scratch: .init(rebasing: $0[1..<3]),
              provider: &provider)
          }
        }
      }
    }
    XCTAssertTrue(apply())
    XCTAssertEqual(provider.names, ["aes", "sve2"])
    var expected = [UInt8](repeating: 0xcc, count: 12)
    expected[2] = 0xa5
    expected[9] = 0x5a
    XCTAssertEqual(memory, expected)
    let before = memory
    provider = Provider(failSecond: true)
    XCTAssertFalse(apply())
    XCTAssertEqual(provider.names, ["aes", "sve2"])
    XCTAssertEqual(memory, before)
    provider = Provider()
    XCTAssertFalse(section.withUnsafeBytes { bytes in
      memory.withUnsafeMutableBytes { output in
        scratch.withUnsafeMutableBytes {
          applyCPUFeatureBytes(
            directory, section: bytes, memory: output, scratch: .init(rebasing: $0[0..<1]),
            provider: &provider)
        }
      }
    })
    XCTAssertTrue(provider.names.isEmpty)
    XCTAssertEqual(memory, before)
    XCTAssertFalse(section.withUnsafeBytes { bytes in
      memory.withUnsafeMutableBytes { output in
        applyCPUFeatureBytes(
          directory, section: bytes, memory: output, scratch: output, provider: &provider)
      }
    })
    XCTAssertTrue(provider.names.isEmpty)
    XCTAssertEqual(memory, before)
    var shared = section + [UInt8](repeating: 0xcc, count: 12)
    let sharedBefore = shared
    XCTAssertFalse(shared.withUnsafeMutableBytes { buffer in
      scratch.withUnsafeMutableBytes {
        applyCPUFeatureBytes(
          directory, section: .init(rebasing: buffer[..<section.count]),
          memory: .init(rebasing: buffer[0..<12]), scratch: $0, provider: &provider)
      }
    })
    XCTAssertTrue(provider.names.isEmpty)
    XCTAssertEqual(shared, sharedBefore)
    XCTAssertFalse(shared.withUnsafeMutableBytes { buffer in
      memory.withUnsafeMutableBytes { output in
        applyCPUFeatureBytes(
          directory, section: .init(rebasing: buffer[..<section.count]), memory: output,
          scratch: .init(rebasing: buffer[0..<2]), provider: &provider)
      }
    })
    XCTAssertTrue(provider.names.isEmpty)
    XCTAssertEqual(shared, sharedBefore)
    XCTAssertEqual(memory, before)
    var shortMemory = [UInt8](repeating: 0xcc, count: 8)
    XCTAssertFalse(section.withUnsafeBytes { bytes in
      shortMemory.withUnsafeMutableBytes { output in
        scratch.withUnsafeMutableBytes {
          applyCPUFeatureBytes(
            directory, section: bytes, memory: output, scratch: .init(rebasing: $0[1..<3]),
            provider: &provider)
        }
      }
    })
    XCTAssertEqual(provider.names, ["aes"])
    XCTAssertEqual(shortMemory, [UInt8](repeating: 0xcc, count: 8))
    provider = Provider()
    XCTAssertFalse(section.withUnsafeBytes { bytes in
      memory.withUnsafeMutableBytes { output in
        scratch.withUnsafeMutableBytes {
          applyCPUFeatureBytes(
            directory,
            section: .init(rebasing: bytes[..<(directory[.features].bytes.upperBound - 1)]),
            memory: output, scratch: .init(rebasing: $0[1..<3]), provider: &provider)
        }
      }
    })
    XCTAssertEqual(memory, before)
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
    XCTAssertEqual(try install(virtualBase: virtual, physicalBase: physical), physical + 2)
    var expected = [UInt8](repeating: 0, count: memory.count)
    expected[0..<4] = [1, 2, 3, 4]
    expected[0x2000..<0x2008] = le(virtual + 0x10, 8)[...]
    expected[0x2008..<0x2010] = le(virtual + 0x20, 8)[...]
    XCTAssertEqual(memory, expected)
    memory = [UInt8](repeating: 0xa5, count: memory.count)
    let before = memory
    XCTAssertNil(try install(virtualBase: virtual + 1, physicalBase: physical))
    XCTAssertNil(try install(virtualBase: 0x4000_0000, physicalBase: physical))
    XCTAssertNil(try install(virtualBase: virtual, physicalBase: physical + 1))
    XCTAssertEqual(memory, before)
    file[profileOffset] = 0
    XCTAssertNil(try install(virtualBase: virtual, physicalBase: physical))
    XCTAssertEqual(memory, before)
    file[profileOffset] = 3
    records.tables[3] = le(0x2008, 8) + le(1, 2)
    records.counts[3] = 1
    setRecords()
    XCTAssertNil(try install(virtualBase: virtual, physicalBase: physical))
    XCTAssertEqual(memory, before)
    records.tables[3] = []
    records.counts[3] = 0
    records.tables[6] = le(1, 4)
    setRecords()
    XCTAssertNil(try install(virtualBase: virtual, physicalBase: physical))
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

  func testApplyPlainRuntimeBindingsRequiresMatchingResolvedIdentifiers() throws {
    var records = Records()
    records.tables = [[], [], [], le(0, 8) + le(7, 2) + le(8, 8) + le(32, 2),
      [], [], le(0, 4), []]
    records.counts = [0, 0, 0, 2, 0, 0, 1, 0]
    let section = records.serialized()
    let directory = try XCTUnwrap(readRecords(section))
    let bindings = [
      ResolvedRuntimeBinding(identifier: 7, address: 0x1234),
      ResolvedRuntimeBinding(identifier: 32, address: 0x5678),
    ]
    var memory = [UInt8](repeating: 0xa5, count: 16)
    func apply(_ machine: UInt16, _ resolved: [ResolvedRuntimeBinding]) -> Bool {
      section.withUnsafeBytes { bytes in
        resolved.withUnsafeBufferPointer { values in
          memory.withUnsafeMutableBytes {
            applyPlainRuntimeBindings(
              directory, section: bytes, memory: $0, machine: machine, bindings: values)
          }
        }
      }
    }
    for machine in [ElfMachine.x64, ElfMachine.rv64] {
      memory = [UInt8](repeating: 0xa5, count: 16)
      XCTAssertTrue(apply(machine, bindings))
      XCTAssertEqual(memory, le(0x1234, 8) + le(0x5678, 8))
    }
    let before = memory
    XCTAssertFalse(apply(ElfMachine.aarch64, bindings))
    XCTAssertFalse(apply(0, bindings))
    XCTAssertFalse(apply(ElfMachine.x64, [bindings[0]]))
    XCTAssertFalse(apply(ElfMachine.x64, [
      bindings[0], ResolvedRuntimeBinding(identifier: 33, address: 0x5678),
    ]))
    XCTAssertFalse(knownRuntimeIdentifier(0x13))
    XCTAssertFalse(knownRuntimeIdentifier(0x016f))
    XCTAssertTrue(knownRuntimeIdentifier(0x0170))
    XCTAssertTrue(knownRuntimeIdentifier(0x0182))
    XCTAssertFalse(knownRuntimeIdentifier(0x0183))
    XCTAssertFalse(knownRuntimeIdentifier(0x0803))
    XCTAssertTrue(knownRuntimeIdentifier(0x0802))
    XCTAssertTrue(knownRuntimeIdentifier(0x0862))
    XCTAssertFalse(knownRuntimeIdentifier(0x0863))
    XCTAssertTrue(knownRuntimeIdentifier(0x0880))
    XCTAssertTrue(knownRuntimeIdentifier(0x0882))
    XCTAssertFalse(knownRuntimeIdentifier(0x0883))
    XCTAssertTrue(knownRuntimeIdentifier(0x08e2))
    XCTAssertFalse(knownRuntimeIdentifier(0x08e3))
    XCTAssertFalse(knownRuntimeIdentifier(0x08e4))
    XCTAssertEqual(memory, before)
    var small = [UInt8](repeating: 0xa5, count: 8)
    XCTAssertFalse(section.withUnsafeBytes { bytes in
      bindings.withUnsafeBufferPointer { values in
        small.withUnsafeMutableBytes {
          applyPlainRuntimeBindings(
            directory, section: bytes, memory: $0, machine: ElfMachine.x64, bindings: values)
        }
      }
    })
    XCTAssertEqual(small, [UInt8](repeating: 0xa5, count: 8))
    XCTAssertFalse(section.withUnsafeBytes { bytes in
      bindings.withUnsafeBufferPointer { values in
        memory.withUnsafeMutableBytes {
          applyPlainRuntimeBindings(
            directory, section: .init(rebasing: bytes[..<(directory[.runtime].bytes.upperBound - 1)]),
            memory: $0, machine: ElfMachine.x64, bindings: values)
        }
      }
    })
    XCTAssertEqual(memory, before)
  }

  func testApplyPlainImportBindingsUsesResolvedAddressesAndFailsAtomically() throws {
    let text = recordText(Array("symbol".utf8))
    let function = le(0, 8) + [0, 0] + [UInt8](repeating: 1, count: 16)
      + le(0x1234_5678, 4) + text + text
    let data = le(8, 8) + [1, 1] + [UInt8](repeating: 0, count: 16)
      + le(0, 4) + text + text
    var records = Records()
    records.tables = [[], [], function + data, [], [], [], le(0, 4), []]
    records.counts = [0, 0, 2, 0, 0, 0, 1, 0]
    let section = records.serialized()
    let directory = try XCTUnwrap(readRecords(section))
    let values: [UInt64] = [0x1234_5678_9abc_def0, 0xfedc_ba98_7654_3210]
    var memory = [UInt8](repeating: 0xa5, count: 16)
    func apply(_ machine: UInt16, _ resolved: [UInt64]) -> Bool {
      section.withUnsafeBytes { bytes in
        resolved.withUnsafeBufferPointer { addresses in
          memory.withUnsafeMutableBytes {
            applyPlainImportBindings(
              directory, section: bytes, memory: $0, machine: machine, addresses: addresses)
          }
        }
      }
    }
    for machine in [ElfMachine.x64, ElfMachine.rv64] {
      memory = [UInt8](repeating: 0xa5, count: 16)
      XCTAssertTrue(apply(machine, values))
      XCTAssertEqual(memory, le(values[0], 8) + le(values[1], 8))
    }
    let before = memory
    XCTAssertFalse(apply(ElfMachine.aarch64, values))
    XCTAssertFalse(apply(0, values))
    XCTAssertFalse(apply(ElfMachine.x64, [values[0]]))
    XCTAssertEqual(memory, before)
    var small = [UInt8](repeating: 0xa5, count: 8)
    XCTAssertFalse(section.withUnsafeBytes { bytes in
      values.withUnsafeBufferPointer { addresses in
        small.withUnsafeMutableBytes {
          applyPlainImportBindings(
            directory, section: bytes, memory: $0, machine: ElfMachine.x64, addresses: addresses)
        }
      }
    })
    XCTAssertEqual(small, [UInt8](repeating: 0xa5, count: 8))

    records.tables[2] = data
    records.counts[2] = 1
    let dataSection = records.serialized()
    let dataDirectory = try XCTUnwrap(readRecords(dataSection))
    XCTAssertTrue(dataSection.withUnsafeBytes { bytes in
      [values[0]].withUnsafeBufferPointer { addresses in
        memory.withUnsafeMutableBytes {
          applyPlainImportBindings(
            dataDirectory, section: bytes, memory: $0, machine: ElfMachine.aarch64,
            addresses: addresses)
        }
      }
    })
    XCTAssertEqual(memory, le(values[0], 8) + le(values[0], 8))
    memory = before
    XCTAssertFalse(section.withUnsafeBytes { bytes in
      values.withUnsafeBufferPointer { addresses in
        memory.withUnsafeMutableBytes {
          applyPlainImportBindings(
            directory, section: .init(rebasing: bytes[..<(directory[.imports].bytes.upperBound - 1)]),
            memory: $0, machine: ElfMachine.x64, addresses: addresses)
        }
      }
    })
    XCTAssertEqual(memory, before)
  }

  func testArmImportsSignFunctionsAndStageAllBindings() throws {
    let text = recordText(Array("symbol".utf8))
    func function(_ slot: UInt64) -> [UInt8] {
      le(slot, 8) + [0, 0] + [UInt8](repeating: 1, count: 16)
        + le(0x1234_5678, 4) + text + text
    }
    let data = le(8, 8) + [1, 1] + [UInt8](repeating: 0, count: 16)
      + le(0, 4) + text + text
    var records = Records()
    records.tables = [[], [], function(0) + data + function(16), [], [], [], le(0, 4), []]
    records.counts = [0, 0, 3, 0, 0, 0, 1, 0]
    let section = records.serialized()
    let directory = try XCTUnwrap(readRecords(section))
    let values: [UInt64] = [0x1200, 0x3400, 0x5600]
    var memory = [UInt8](repeating: 0xa5, count: 24)
    var scratch = [UInt8](repeating: 0, count: 24)
    var signer = TestStorageSigner(failAt: 2)
    func apply(_ base: UInt64) -> Bool {
      section.withUnsafeBytes { bytes in
        values.withUnsafeBufferPointer { addresses in
          memory.withUnsafeMutableBytes { destination in
            scratch.withUnsafeMutableBytes {
              applyArmImportBindings(
                directory, section: bytes, memory: destination, imageBase: base,
                addresses: addresses, scratch: $0, signer: &signer)
            }
          }
        }
      }
    }
    XCTAssertFalse(apply(0x1000))
    XCTAssertEqual(memory, [UInt8](repeating: 0xa5, count: 24))
    XCTAssertEqual(signer.calls.count, 2)
    signer = TestStorageSigner()
    XCTAssertFalse(apply(.max - 7))
    XCTAssertFalse(apply(1))
    XCTAssertTrue(signer.calls.isEmpty)
    XCTAssertEqual(memory, [UInt8](repeating: 0xa5, count: 24))
    XCTAssertFalse(section.withUnsafeBytes { bytes in
      values.withUnsafeBufferPointer { addresses in
        memory.withUnsafeMutableBytes {
          applyArmImportBindings(
            directory, section: bytes, memory: $0, imageBase: 0x1000,
            addresses: addresses, scratch: $0, signer: &signer)
        }
      }
    })
    XCTAssertTrue(signer.calls.isEmpty)
    XCTAssertTrue(apply(0x1000))
    XCTAssertEqual(signer.calls.map(\.0), [0x1200, 0x5600])
    XCTAssertEqual(signer.calls.map(\.1), [0x5678_0000_0000_1000, 0x5678_0000_0000_1010])
    XCTAssertEqual(memory, le(0x1200 ^ 0x5678_0000_0000_1000, 8)
      + le(0x3400, 8) + le(0x5600 ^ 0x5678_0000_0000_1010, 8))
  }

  func testArmRuntimeUsesTrustedTagsAndStagesAllSignatures() throws {
    var records = Records()
    records.tables = [[], [], [], le(0, 8) + le(1, 2) + le(8, 8) + le(16, 2),
      [], [], le(0, 4), []]
    records.counts = [0, 0, 0, 2, 0, 0, 1, 0]
    let section = records.serialized()
    let directory = try XCTUnwrap(readRecords(section))
    var bindings: [ResolvedArmRuntimeBinding] = [
      .init(identifier: 1, address: 0x2000, typeTag: 0x1234_5678),
      .init(identifier: 16, address: 0x3000, typeTag: 0x1234_5678),
    ]
    var memory = [UInt8](repeating: 0xa5, count: 16)
    var scratch = [UInt8](repeating: 0, count: 16)
    var signer = TestStorageSigner(failAt: 2)
    func apply(_ base: UInt64 = 0x1000) -> Bool {
      section.withUnsafeBytes { bytes in
        bindings.withUnsafeBufferPointer { resolved in
          memory.withUnsafeMutableBytes { output in
            scratch.withUnsafeMutableBytes {
              applyArmRuntimeBindings(
                directory, section: bytes, memory: output, imageBase: base,
                bindings: resolved, scratch: $0, signer: &signer)
            }
          }
        }
      }
    }
    XCTAssertFalse(apply())
    XCTAssertEqual(memory, [UInt8](repeating: 0xa5, count: 16))
    signer = TestStorageSigner()
    XCTAssertFalse(apply(1))
    bindings[1] = .init(identifier: 17, address: 0x3000, typeTag: 0x1234_5678)
    XCTAssertFalse(apply())
    bindings[1] = .init(identifier: 16, address: 0x3000, typeTag: 0)
    XCTAssertFalse(apply())
    XCTAssertTrue(signer.calls.isEmpty)
    XCTAssertEqual(memory, [UInt8](repeating: 0xa5, count: 16))
    bindings[1] = .init(identifier: 16, address: 0x3000, typeTag: 0x1234_5678)
    XCTAssertTrue(apply())
    XCTAssertEqual(signer.calls.map(\.0), [0x2000, 0x3000])
    XCTAssertEqual(signer.calls.map(\.1), [0x5678_0000_0000_1000, 0x5678_0000_0000_1008])
    XCTAssertEqual(memory, le(0x2000 ^ 0x5678_0000_0000_1000, 8)
      + le(0x3000 ^ 0x5678_0000_0000_1008, 8))
  }

  func testApplyTLSOffsetsUsesSignedBlockBaseAndFailsAtomically() throws {
    var records = Records()
    records.tables = [[], [], [], [], [], le(0, 8) + le(0, 8)
      + le(8, 8) + le(16, 8) + le(16, 8) + le(40, 8), le(0, 4), []]
    records.counts = [0, 0, 0, 0, 0, 3, 1, 0]
    let section = records.serialized()
    let directory = try XCTUnwrap(readRecords(section))
    var memory = [UInt8](repeating: 0xa5, count: 24)
    func apply(_ base: Int64) -> Bool {
      section.withUnsafeBytes { bytes in
        memory.withUnsafeMutableBytes {
          applyTLSOffsets(directory, section: bytes, memory: $0, blockOffset: base)
        }
      }
    }
    XCTAssertTrue(apply(-32))
    XCTAssertEqual(memory, le(UInt64(bitPattern: -32), 8)
      + le(UInt64(bitPattern: -16), 8) + le(8, 8))
    let before = memory
    XCTAssertFalse(apply(Int64.max - 16))
    XCTAssertEqual(memory, before)
    var small = [UInt8](repeating: 0xa5, count: 16)
    let smallBefore = small
    XCTAssertFalse(section.withUnsafeBytes { bytes in
      small.withUnsafeMutableBytes {
        applyTLSOffsets(directory, section: bytes, memory: $0, blockOffset: -32)
      }
    })
    XCTAssertEqual(small, smallBefore)
    XCTAssertFalse(section.withUnsafeBytes { bytes in
      memory.withUnsafeMutableBytes {
        applyTLSOffsets(
          directory, section: .init(rebasing: bytes[..<(directory[.tls].bytes.upperBound - 1)]),
          memory: $0, blockOffset: -32)
      }
    })
    XCTAssertEqual(memory, before)

    records.tables[5] = le(0, 8) + le(UInt64.max, 8)
    records.counts[5] = 1
    let extremeSection = records.serialized()
    let extremeDirectory = try XCTUnwrap(readRecords(extremeSection))
    XCTAssertTrue(extremeSection.withUnsafeBytes { bytes in
      memory.withUnsafeMutableBytes {
        applyTLSOffsets(extremeDirectory, section: bytes, memory: $0, blockOffset: Int64.min)
      }
    })
    XCTAssertEqual(Array(memory[0..<8]), le(UInt64(Int64.max), 8))
    let extremeBefore = memory
    XCTAssertFalse(extremeSection.withUnsafeBytes { bytes in
      memory.withUnsafeMutableBytes {
        applyTLSOffsets(extremeDirectory, section: bytes, memory: $0, blockOffset: Int64.min + 1)
      }
    })
    XCTAssertEqual(memory, extremeBefore)
  }

  func testImportsBindOnlyToCanonicalZeroSlotsAndTypedLocalEntries() {
    let tag: UInt64 = 0x1234_5678
    var records = Records()
    let meta = [UInt8](repeating: 1, count: 16) + le(tag, 4) + recordText([65]) + recordText([66])
    let fun = le(0x8010, 8) + [0, 0] + meta
    let data =
      le(0x8028, 8) + [1, 1] + [UInt8](repeating: 0, count: 20) + recordText([67])
      + recordText([68])
    records.tables = [
      [], [], fun + data, le(0x8018, 8) + le(1, 2),
      le(0x8020, 8) + le(tag, 4) + le(1, 2) + le(0x4010, 8) + le(0, 2), [], le(0, 4), [],
    ]
    records.counts = [0, 0, 2, 1, 1, 0, 1, 0]
    var file = [UInt8](repeating: 0, count: 1536)
    func set(_ at: Int, _ v: UInt64, _ n: Int) { file[at..<(at + n)] = le(v, n)[...] }
    set(40, 1024, 8)
    set(58, 64, 2)
    set(60, 3, 2)
    set(62, 1, 2)
    set(1092, 3, 4)
    set(1112, 1280, 8)
    set(1120, 12, 8)
    let names = Array("\0.tirimport\0".utf8)
    file[1280..<(1280 + names.count)] = names[...]
    set(1152, 1, 4)
    set(1156, 1, 4)
    set(1160, 3, 8)
    set(1168, 0x8000, 8)
    set(1176, 384, 8)
    set(1184, 48, 8)
    for (i, k, fl, o, v, n): (Int, UInt64, UInt64, UInt64, UInt64, UInt64) in [
      (0, 1, 5, 256, 0x4000, 32), (1, 1, 6, 384, 0x8000, 48), (2, 0x6474_e552, 4, 384, 0x8000, 48),
    ] {
      let h = 64 + i * 56
      set(h, k, 4)
      set(h + 4, fl, 4)
      set(h + 8, o, 8)
      set(h + 16, v, 8)
      set(h + 32, n, 8)
      set(h + 40, n, 8)
    }
    for i in 0..<4 { set(384 + i * 4, 1, 4) }
    set(267, 0xb8, 1)
    set(268, tag, 4)
    set(272, 0xd503_245f, 4)
    func check(_ m: UInt16 = ElfMachine.aarch64) -> Bool {
      let bytes = file + records.serialized()
      return bytes.withUnsafeBytes { b in
        let r = ELFReader(bytes: b)
        let s = file.count..<b.count
        guard let dir = inspectLoaderRecords(.init(rebasing: b[s]), addressLimit: 0x10000) else {
          return false
        }
        let i = InspectedImage(
          entry: 0, notes: ImageNotes(), programHeaders: 64..<232, loaderRecords: s)
        return r.validImportSlots(i, directory: dir, section: s, machine: m,
          scratch: .init(start: nil, count: 0))
      }
    }
    XCTAssertTrue(check())
    for at in [68, 124, 176, 184, 268, 272, 384, 400, 1168, 1176, 1184] {
      let saved = file[at]
      file[at] ^= 1
      XCTAssertFalse(check(), "offset \(at)")
      file[at] = saved
    }
    set(208, 47, 8)
    XCTAssertFalse(check())
    set(208, 48, 8)
    set(1160, 7, 8)
    XCTAssertFalse(check())
    set(1160, 3, 8)
    records.tables[2] = data + fun
    XCTAssertFalse(check())
    records.tables[2] = fun + data
    records.tables[0] = le(0x8008, 8)
    records.counts[0] = 1
    XCTAssertFalse(check())
    records.tables[0] = []
    records.counts[0] = 0
    set(272, 0xfa1e_0ff3, 4)
    XCTAssertTrue(check(ElfMachine.x64))
    set(267, 0, 1)
    XCTAssertFalse(check(ElfMachine.x64))
    set(272, (tag << 12) & 0xffff_ffff | 0x17, 4)
    XCTAssertTrue(check(ElfMachine.rv64))
    set(272, 0x17, 4)
    XCTAssertFalse(check(ElfMachine.rv64))
  }
  func testAllEightTables() throws {
    let fixture = Records()
    let dir = try XCTUnwrap(readRecords(fixture.serialized()))
    XCTAssertEqual(dir[.relative].bytes, 144..<160)
    XCTAssertEqual(dir[.relative].count, 2)
    XCTAssertEqual(dir[.features].bytes.upperBound, fixture.serialized().count)
    var empty = fixture
    for i in 0..<8 where i != 6 {
      empty.tables[i] = []
      empty.counts[i] = 0
    }
    XCTAssertEqual(readRecords(empty.serialized())?[.gpu].bytes, 144..<148)
    XCTAssertEqual(readRecords(empty.serialized())?.hasDispatch, false)
  }

  func testV2RequiresNonemptyOrderedFieldPairs() {
    var r = Records()
    let ref = le(8, 8)
    r.tables.append([])
    r.counts.append(0)
    XCTAssertNil(readRecords(r.serialized()))
    r.counts[8] = 2
    for (a, b, s): (UInt64, UInt64, UInt64) in [
      (8, 8, 8), (16, 8, 8), (1, 24, 8), (8, 4096, 8), (8, 24, 1), (8, 24, 4096),
    ] {
      r.tables[8] = le(a, 8) + ref + le(b, 8) + le(s, 8)
      XCTAssertNil(readRecords(r.serialized()))
    }
    r.tables[8] = le(8, 8) + ref + le(16, 8) + ref
    XCTAssertEqual(readRecords(r.serialized())?[.dispatchFields].count, 2)
    XCTAssertEqual(readRecords(r.serialized())?.hasDispatch, true)
    var bytes = r.serialized()
    bytes[4] = 1
    XCTAssertNil(readRecords(bytes))
    bytes = r.serialized()
    bytes[6] = 8
    XCTAssertNil(readRecords(bytes))
    r.tables[8].removeLast()
    XCTAssertNil(readRecords(r.serialized()))
  }

  func testUnsignedWriterDispatchFields() throws {
    var file = Array(try Data(contentsOf: XCTUnwrap(Bundle.module.url(
      forResource: "dispatch-fields-aarch64", withExtension: "elf", subdirectory: "Fixtures"))))
    let arm = ElfMachine.aarch64
    let zero = BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0)
    let capacity = try file.withUnsafeBytes {
      try XCTUnwrap(unsignedInspectionScratchCount($0, machine: arm, addressLimit: 1 << 32,
        finalized: false, requiresEntry: true))
    }
    var stack = [BlakeCv](repeating: zero, count: capacity)
    let parsed = try file.withUnsafeBytes { b in
      try stack.withUnsafeMutableBufferPointer {
        try XCTUnwrap(parsedUnsignedArtifact(b, machine: arm, addressLimit: 1 << 32,
          finalized: false, requiresEntry: true, scratch: $0))
      }
    }
    let (image, dir, section, _) = parsed
    var records = Records()
    records.tables = (0..<9).map { i in
      let t = dir[LoaderTableKind(rawValue: i)!]
      return Array(file[section].dropFirst(t.bytes.lowerBound).prefix(t.bytes.count))
    }
    records.counts = (0..<9).map { dir[LoaderTableKind(rawValue: $0)!].count }
    let field = le(0x8008, 8), slot = le(0x8028, 8), tag = le(0xabcd_0001, 4)
    let candidate = le(0x4030, 8) + le(1, 2) + recordText(Array("sve2".utf8))
    let base = le(0x4040, 8) + le(0, 2)
    XCTAssertEqual(records.tables[4], slot + tag + le(2, 2) + candidate + base)
    XCTAssertEqual(records.tables[8], field + slot)
    let pristine = records
    // Exercise semantic refusals independently of the file's build ID.
    func accepts(_ scratchBytes: Int = 8, unaligned: Bool = false) -> Bool {
      let bytes = file + records.serialized()
      return bytes.withUnsafeBytes { b in
        let s = file.count..<b.count
        guard let d = inspectLoaderRecords(.init(rebasing: b[s]), addressLimit: 1 << 32) else { return false }
        var work = [UInt8](repeating: 0, count: scratchBytes + 8)
        return work.withUnsafeMutableBytes { buffer in
          guard let base = buffer.baseAddress else { return false }
          let offset = unaligned ? Int((8 - UInt(bitPattern: base) % 8) % 8) + 1 : 0
          return ELFReader(bytes: b).validImportSlots(
            image, directory: d, section: s, machine: arm,
            scratch: .init(rebasing: buffer[offset..<(offset + scratchBytes)]))
        }
      }
    }
    XCTAssertTrue(accepts())
    XCTAssertTrue(accepts(8, unaligned: true))
    XCTAssertFalse(accepts(7))
    // In v1 the set still needs a default, despite there being no fields.
    records.tables.removeLast()
    records.counts.removeLast()
    XCTAssertTrue(accepts(0))
    records.tables[4] = slot + tag + le(1, 2) + candidate
    XCTAssertFalse(accepts(0))
    records = pristine
    // Convert the data-import slot into a second, unreferenced dispatch set.
    file[0x8014] = 0
    file[0x801c] = 2
    records.tables[2].removeLast(49)
    records.counts[2] = 1
    records.tables[4] += le(0x8030, 8) + tag + le(1, 2) + base
    records.counts[4] = 2
    XCTAssertTrue(accepts(16))
    records.tables[4].removeLast(base.count)
    records.tables[4] += candidate
    XCTAssertFalse(accepts(16))
    file[0x8014] = 1
    file[0x801c] = 1
    records = pristine
    // Turn the fixture's separate writable segment into a TLS template
    // aliasing the field. The import and dispatch slot remain untouched.
    let tls = try file.withUnsafeBytes { b in
      let r = ELFReader(bytes: b)
      return try XCTUnwrap(stride(from: image.programHeaders.lowerBound,
        to: image.programHeaders.upperBound, by: 56).first { r.u32($0) == 1 && r.u64($0 + 16) == 0xc000 })
    }
    let originalHeader = Array(file[tls..<tls + 56])
    file[tls..<tls + 4] = le(7, 4)[...]
    file[tls + 16..<tls + 24] = field[...]
    XCTAssertFalse(accepts())
    file[tls..<tls + 56] = originalHeader[...]
    for (table, bytes): (Int, [UInt8]) in [
      (0, field), (0, le(0x8000, 8) + le(3, 8)), (1, field + tag),
      (5, field + le(0, 8)), (7, le(0x800f, 8) + recordText([65])),
    ] {
      records.tables[table] = bytes
      records.counts[table] = table == 0 ? UInt32(bytes.count / 8) : 1
      XCTAssertFalse(accepts(), "overlap from table \(table)")
      records = pristine
    }
    records.tables[1] = le(0xc000, 8) + tag
    records.counts[1] = 1
    let targetSlot = file.withUnsafeBytes { Int(ELFReader(bytes: $0).u64(tls + 8)) }
    let originalWord = Array(file[targetSlot..<targetSlot + 8])
    file[targetSlot..<targetSlot + 8] = le(0x4030, 8)[...]
    XCTAssertTrue(accepts(), "writable file-backed data is a relocation destination")
    for target: UInt64 in [0, 0x4031, 0x8000, 0xffff_ffff] {
      file[targetSlot..<targetSlot + 8] = le(target, 8)[...]
      XCTAssertFalse(accepts(), "authenticated target must be a typed local entry")
    }
    file[targetSlot..<targetSlot + 8] = le(0x4030, 8)[...]
    records.tables[1] = le(0xc000, 8) + le(0xabcd_0002, 4)
    XCTAssertFalse(accepts(), "authenticated target must match the relocation tag")
    records.tables[1] = le(0xc000, 8) + tag
    records.tables[0] = le(0xc000, 8)
    records.counts[0] = 1
    XCTAssertFalse(accepts(16), "relative and authenticated writes overlap")
    records.tables[0] = []
    records.counts[0] = 0
    records.tables[1] = le(0x4000, 8) + tag
    XCTAssertFalse(accepts(), "executable memory is not relocatable data")
    records.tables[1] = le(0xc008, 8) + tag
    XCTAssertFalse(accepts(), "relocation needs a complete file-backed slot")
    file[targetSlot..<targetSlot + 8] = originalWord[...]
    records = pristine
    for dest: UInt64 in [0x4000, 0x8010, 0x8028, 0xc000] {
      records.tables[8] = le(dest, 8) + slot
      XCTAssertFalse(accepts())
    }
    for source: UInt64 in [0x8020, 0x8030, 0xc000] {
      records.tables[8] = field + le(source, 8)
      XCTAssertFalse(accepts())
    }
    records = pristine
    records.tables[4] = slot + tag + le(1, 2) + candidate
    XCTAssertFalse(accepts())
    records.tables[4] = slot + tag + le(2, 2) + le(0x4030, 8) + le(0, 2) + base
    XCTAssertFalse(accepts(), "first featureless candidate is required")
    file[0x8008] = 0x30
    XCTAssertTrue(accepts())
    records = pristine
    XCTAssertFalse(accepts(), "preferred candidate is not the file preimage")
    file[0x8008] = 0x40
    // Two different fields can refer to the same dispatch set.
    file[0x8000..<0x8008] = le(0x4040, 8)[...]
    records.tables[8] = le(0x8000, 8) + slot + field + slot
    records.counts[8] = 2
    XCTAssertTrue(accepts())
    records = pristine
    file[0x4040] ^= 1
    XCTAssertFalse(accepts(), "invalid local landing pad")
  }


  func testApplyPlainDispatchSelectionsIsAtomicAndUsesFirstEligibleCandidate() {
    func emptyRecords() -> Records {
      var r = Records()
      for i in 0..<8 where i != 6 {
        r.tables[i] = []
        r.counts[i] = 0
      }
      return r
    }
    func run(
      table: [UInt8], machine: UInt16, base: UInt64, trusted: [UInt8], scratchBytes: Int,
      memory: inout [UInt8]
    ) -> Bool {
      table.withUnsafeBytes { raw in
        guard let directory = inspectLoaderRecords(raw, addressLimit: 4096) else { return false }
        return memory.withUnsafeMutableBytes { image in
          trusted.withUnsafeBytes { features in
            var workspace = [UInt8](repeating: 0, count: scratchBytes)
            return workspace.withUnsafeMutableBytes {
              applyPlainDispatchSelections(
                directory, section: raw, memory: image, imageBase: base, machine: machine,
                trustedFeatures: features, scratch: $0)
            }
          }
        }
      }
    }
    func word(_ memory: [UInt8], _ at: Int) -> [UInt8] {
      Array(memory[at..<(at + 8)])
    }

    var r = emptyRecords()
    r.tables.append(le(0x80, 8) + le(0x40, 8))
    r.counts.append(1)
    let tag = le(0xabcd_0001, 4)
    let feature = recordText(Array("sve2".utf8))
    r.tables[4] =
      le(0x40, 8) + tag + le(2, 2)
      + le(0x10, 8) + le(1, 2) + feature
      + le(0x20, 8) + le(0, 2)
    r.counts[4] = 1
    let table = r.serialized()
    let trustedFast = le(1, 2) + feature
    let trustedNone = le(0, 2)
    var memory = [UInt8](repeating: 0, count: 0x100)

    XCTAssertTrue(run(
      table: table, machine: ElfMachine.x64, base: 0x1000, trusted: trustedFast,
      scratchBytes: 16, memory: &memory))
    XCTAssertEqual(word(memory, 0x40), le(0x1010, 8), "first eligible candidate wins")
    XCTAssertEqual(word(memory, 0x80), le(0x1010, 8), "dispatch field follows the same selection")

    memory = [UInt8](repeating: 0, count: 0x100)
    XCTAssertTrue(run(
      table: table, machine: ElfMachine.rv64, base: 0x1000, trusted: trustedNone,
      scratchBytes: 16, memory: &memory))
    XCTAssertEqual(word(memory, 0x40), le(0x1020, 8), "featureless default is eligible")
    XCTAssertEqual(word(memory, 0x80), le(0x1020, 8))

    memory = [UInt8](repeating: 0, count: 0x100)
    XCTAssertFalse(run(
      table: table, machine: ElfMachine.aarch64, base: 0x1000, trusted: trustedFast,
      scratchBytes: 16, memory: &memory))
    XCTAssertFalse(run(
      table: table, machine: 0xffff, base: 0x1000, trusted: trustedFast,
      scratchBytes: 16, memory: &memory))
    XCTAssertFalse(run(
      table: table, machine: ElfMachine.x64, base: 0x1000, trusted: trustedFast,
      scratchBytes: 15, memory: &memory))
    XCTAssertTrue(memory.allSatisfy { $0 == 0 }, "machine and workspace refusals do not write")

    func fallback(_ slot: UInt64, _ entry: UInt64) -> [UInt8] {
      le(slot, 8) + tag + le(1, 2) + le(entry, 8) + le(0, 2)
    }
    var overflow = emptyRecords()
    overflow.tables.append(le(0x80, 8) + le(0x40, 8))
    overflow.counts.append(1)
    overflow.tables[4] = fallback(0x40, 0x10) + fallback(0x48, 0x20)
    overflow.counts[4] = 2
    memory = [UInt8](repeating: 0, count: 0x100)
    XCTAssertFalse(run(
      table: overflow.serialized(), machine: ElfMachine.x64, base: UInt64.max - 0x10,
      trusted: trustedNone, scratchBytes: 32, memory: &memory))
    XCTAssertTrue(memory.allSatisfy { $0 == 0 }, "late arithmetic failure must not leave earlier writes")
  }

  func testArmDispatchSignsEachSlotAndFieldAtomically() throws {
    var records = Records()
    records.tables = [[], [], [], [], le(0x40, 8) + le(0xabcd_0001, 4)
      + le(1, 2) + le(0x20, 8) + le(0, 2), [], le(0, 4), [],
      le(0x80, 8) + le(0x40, 8)]
    records.counts = [0, 0, 0, 0, 1, 0, 1, 0, 1]
    let section = records.serialized()
    let directory = try XCTUnwrap(readRecords(section))
    var image = [UInt8](repeating: 0xa5, count: 0x100)
    var scratch = [UInt8](repeating: 0, count: armDispatchScratchByteCount(directory))
    let features: [UInt8] = [0, 0]
    var signer = TestStorageSigner(failAt: 2)
    func apply(_ base: UInt64 = 0x1000) -> Bool {
      section.withUnsafeBytes { bytes in
        features.withUnsafeBytes { cpu in
          image.withUnsafeMutableBytes { memory in
            scratch.withUnsafeMutableBytes {
              applyArmDispatchSelections(
                directory, section: bytes, memory: memory, imageBase: base,
                trustedFeatures: cpu, scratch: $0, signer: &signer)
            }
          }
        }
      }
    }
    XCTAssertEqual(scratch.count, 40)
    XCTAssertFalse(apply())
    XCTAssertEqual(image, [UInt8](repeating: 0xa5, count: 0x100))
    XCTAssertEqual(signer.calls.count, 2)
    signer = TestStorageSigner()
    XCTAssertFalse(apply(.max - 15))
    XCTAssertTrue(signer.calls.isEmpty)
    XCTAssertFalse(section.withUnsafeBytes { bytes in
      features.withUnsafeBytes { cpu in
        image.withUnsafeMutableBytes {
          applyArmDispatchSelections(
            directory, section: bytes, memory: $0, imageBase: 0x1000,
            trustedFeatures: cpu, scratch: $0, signer: &signer)
        }
      }
    })
    XCTAssertTrue(signer.calls.isEmpty)
    XCTAssertTrue(apply())
    XCTAssertEqual(signer.calls.map(\.0), [0x1020, 0x1020])
    XCTAssertEqual(signer.calls.map(\.1), [0x0001_0000_0000_1040, 0x0001_0000_0000_1080])
    XCTAssertEqual(Array(image[0x40..<0x48]), le(0x1020 ^ 0x0001_0000_0000_1040, 8))
    XCTAssertEqual(Array(image[0x80..<0x88]), le(0x1020 ^ 0x0001_0000_0000_1080, 8))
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

  func testKernelProfileRefusesV2EvenWithMatchingBuildID() throws {
    var file = Array(try Data(contentsOf: XCTUnwrap(Bundle.module.url(
      forResource: "dispatch-fields-aarch64", withExtension: "elf", subdirectory: "Fixtures"))))
    let arm = ElfMachine.aarch64
    let image = try file.withUnsafeBytes {
      try XCTUnwrap(inspectLayout($0, target: arm, addressLimit: 1 << 32,
        finalized: false, requiresEntry: true, requiresLoaderRecords: true))
    }
    let profile = try XCTUnwrap(image.notes.profile)
    let id = try XCTUnwrap(image.notes.buildID)
    file[profile] = [3, 4]
    let zero = BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0)
    var stack = [BlakeCv](repeating: zero, count: 54)
    let digest = try file.withUnsafeBytes { b in
      try stack.withUnsafeMutableBufferPointer { try XCTUnwrap(unsignedBuildID(b, descriptor: id, scratch: $0)) }
    }
    file[id] = [digest.w0, digest.w1, digest.w2, digest.w3, digest.w4, digest.w5, digest.w6, digest.w7]
      .flatMap { le(UInt64($0), 4) }[...]
    XCTAssertNil(file.withUnsafeBytes { b in stack.withUnsafeMutableBufferPointer {
      inspectUnsignedArtifact(b, machine: arm, addressLimit: 1 << 32,
        finalized: false, requiresEntry: true, scratch: $0)
    } })
  }

  func testTLSRecordsRequireAndFitWithinTLSBlock() {
    var records = Records()
    for i in 0..<8 where i != 6 {
      records.tables[i] = []
      records.counts[i] = 0
    }
    records.tables[5] = le(0x8080, 8) + le(0x10, 8)
    records.counts[5] = 1

    var file = [UInt8](repeating: 0, count: 0x4200)
    func set(_ at: Int, _ v: UInt64, _ n: Int) { file[at..<(at + n)] = le(v, n)[...] }
    set(40, 0x4000, 8)
    set(58, 64, 2)
    set(60, 3, 2)
    set(62, 1, 2)
    let names = Array("\0.tirimport\0".utf8)
    file[0x4100..<(0x4100 + names.count)] = names[...]
    set(0x4000 + 64 + 4, 3, 4)
    set(0x4000 + 64 + 24, 0x4100, 8)
    set(0x4000 + 64 + 32, UInt64(names.count), 8)
    set(0x4000 + 128, 1, 4)
    set(0x4000 + 128 + 4, 1, 4)
    set(0x4000 + 128 + 8, 3, 8)
    set(0x4000 + 128 + 16, 0x8000, 8)
    set(0x4000 + 128 + 24, 0x2000, 8)
    set(0x4000 + 128 + 32, 16, 8)
    for (i, k, fl, o, v, n, alignment): (Int, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) in [
      (0, 1, 6, 0x2000, 0x8000, 0x120, 0x1000),
      (1, 0x6474_e552, 4, 0x2000, 0x8000, 0x100, 1),
      (2, 7, 4, 0x2100, 0x8100, 0x20, 8),
    ] {
      let h = 64 + i * 56
      set(h, k, 4)
      set(h + 4, fl, 4)
      set(h + 8, o, 8)
      set(h + 16, v, 8)
      set(h + 32, n, 8)
      set(h + 40, n, 8)
      set(h + 48, alignment, 8)
    }

    func check() -> Bool {
      let bytes = file + records.serialized()
      return bytes.withUnsafeBytes { b in
        let r = ELFReader(bytes: b)
        let s = file.count..<b.count
        guard let dir = inspectLoaderRecords(.init(rebasing: b[s]), addressLimit: 0x10000) else {
          return false
        }
        let i = InspectedImage(
          entry: 0, notes: ImageNotes(), programHeaders: 64..<232, loaderRecords: s)
        var work = [UInt8](repeating: 0, count: 8)
        return work.withUnsafeMutableBytes {
          r.validImportSlots(i, directory: dir, section: s, machine: ElfMachine.aarch64,
            scratch: $0)
        }
      }
    }
    XCTAssertTrue(check())

    let tlsHeader = 64 + 2 * 56
    let originalType = Array(file[tlsHeader..<tlsHeader + 4])
    file[tlsHeader..<tlsHeader + 4] = le(0, 4)[...]
    XCTAssertFalse(check(), "TLS record without a PT_TLS block")
    file[tlsHeader..<tlsHeader + 4] = originalType[...]

    records.tables[5] = le(0x8080, 8) + le(0x20, 8)
    XCTAssertFalse(check(), "TLS symbol offset at the end of the block")
    records.tables[5] = le(0x8080, 8) + le(0x10, 8)

    set(tlsHeader + 48, 0, 8)
    XCTAssertTrue(check(), "PT_TLS alignment zero means no alignment")
    set(tlsHeader + 48, 3, 8)
    XCTAssertFalse(check(), "PT_TLS alignment is not a power of two")
    set(tlsHeader + 48, 8, 8)
    set(tlsHeader + 8, 0x3001, 8)
    XCTAssertFalse(check(), "PT_TLS file and virtual offsets are incongruent")
    set(tlsHeader + 8, 0x2100, 8)
    set(tlsHeader + 16, 0x8200, 8)
    XCTAssertFalse(check(), "aligned PT_TLS outside every PT_LOAD is not image storage")
    set(tlsHeader + 16, 0x8100, 8)
    XCTAssertTrue(check())
    set(tlsHeader + 40, 0x10, 8)
    XCTAssertFalse(check(), "PT_TLS file bytes exceed memory bytes")
  }

  func testFeatureRecordsCoverExactlyTirfeatInByteOrder() {
    var records = Records()
    for i in 0..<8 where i != 6 {
      records.tables[i] = []
      records.counts[i] = 0
    }
    records.tables[7] = le(0x8010, 8) + recordText([65]) + le(0x8011, 8) + recordText([66])
    records.counts[7] = 2

    var file = [UInt8](repeating: 0, count: 0x4300)
    func set(_ at: Int, _ v: UInt64, _ n: Int) { file[at..<(at + n)] = le(v, n)[...] }
    set(40, 0x4000, 8)
    set(58, 64, 2)
    set(60, 4, 2)
    set(62, 1, 2)
    let names = Array("\0.tirimport\0.tirfeat\0".utf8)
    file[0x4100..<(0x4100 + names.count)] = names[...]
    set(0x4000 + 64 + 4, 3, 4)
    set(0x4000 + 64 + 24, 0x4100, 8)
    set(0x4000 + 64 + 32, UInt64(names.count), 8)
    set(0x4000 + 128, 1, 4)
    set(0x4000 + 128 + 4, 1, 4)
    set(0x4000 + 128 + 8, 3, 8)
    set(0x4000 + 128 + 16, 0x8000, 8)
    set(0x4000 + 128 + 24, 0x2000, 8)
    set(0x4000 + 128 + 32, 16, 8)
    set(0x4000 + 192, 12, 4)
    set(0x4000 + 192 + 4, 1, 4)
    set(0x4000 + 192 + 8, 3, 8)
    set(0x4000 + 192 + 16, 0x8010, 8)
    set(0x4000 + 192 + 24, 0x2010, 8)
    set(0x4000 + 192 + 32, 2, 8)
    for (i, k, fl, o, v, n, alignment): (Int, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) in [
      (0, 1, 6, 0x2000, 0x8000, 0x100, 0x1000),
      (1, 0x6474_e552, 4, 0x2000, 0x8000, 0x100, 1),
    ] {
      let h = 64 + i * 56
      set(h, k, 4)
      set(h + 4, fl, 4)
      set(h + 8, o, 8)
      set(h + 16, v, 8)
      set(h + 32, n, 8)
      set(h + 40, n, 8)
      set(h + 48, alignment, 8)
    }

    func check() -> Bool {
      let bytes = file + records.serialized()
      return bytes.withUnsafeBytes { b in
        let r = ELFReader(bytes: b)
        let s = file.count..<b.count
        guard let dir = inspectLoaderRecords(.init(rebasing: b[s]), addressLimit: 0x10000) else {
          return false
        }
        let i = InspectedImage(
          entry: 0, notes: ImageNotes(), programHeaders: 64..<176, loaderRecords: s)
        var work = [UInt8](repeating: 0, count: 24)
        return work.withUnsafeMutableBytes { buffer in
          guard let base = buffer.baseAddress else { return false }
          let offset = Int((8 - UInt(bitPattern: base) % 8) % 8) + 1
          return r.validImportSlots(i, directory: dir, section: s, machine: ElfMachine.aarch64,
            scratch: .init(rebasing: buffer[offset..<(offset + 16)]))
        }
      }
    }
    XCTAssertTrue(check())

    // An absent import section must not bypass other relocation checks.
    file[0x4101] = 88
    records.tables[2] = Records().tables[2]
    records.counts[2] = 1
    XCTAssertFalse(check(), "imports require an import section")
    records.tables[2] = []
    records.counts[2] = 0
    records.tables[0] = le(0x8020, 8)
    records.counts[0] = 1
    XCTAssertTrue(check())
    records.tables[0] = le(0x9000, 8)
    XCTAssertFalse(check(), "relative destination is outside writable file-backed data")
    records.tables[0] = le(0x8010, 8)
    XCTAssertFalse(check(), "relative destination overlaps feature bytes")
    records.tables[0] = le(0x8020, 8)
    records.tables[1] = le(0x8020, 8) + le(0xabcd_0001, 4)
    records.counts[1] = 1
    XCTAssertFalse(check(), "relative and authenticated destinations overlap")
    records.tables[0] = []
    records.counts[0] = 0
    records.tables[1] = []
    records.counts[1] = 0
    file[0x4101] = 46

    records.tables[7] = le(0x8011, 8) + recordText([66]) + le(0x8010, 8) + recordText([65])
    XCTAssertFalse(check(), "records are not in .tirfeat byte order")
    records.tables[7] = le(0x8010, 8) + recordText([65])
    records.counts[7] = 1
    XCTAssertFalse(check(), "one .tirfeat byte has no record")
    records.tables[7] = le(0x8010, 8) + recordText([65]) + le(0x8011, 8) + recordText([66])
    records.counts[7] = 2

    file[0x410c] = 88
    XCTAssertFalse(check(), "feature records without .tirfeat")
    file[0x410c] = 46
    set(0x4000 + 192 + 32, 3, 8)
    XCTAssertFalse(check(), "section bytes outnumber feature records")
    set(0x4000 + 192 + 32, 2, 8)
    records.tables[1] = le(0x8010, 8) + le(0xabcd_0001, 4)
    records.counts[1] = 1
    XCTAssertFalse(check(), "authenticated write overlaps a feature byte")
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

final class RelocationWriteSetTests: XCTestCase {
  private func separatedRecords() -> Records {
    var records = Records()
    let tag = le(0x1234_5678, 4)
    let text = recordText([0x41])
    let uuid = [UInt8](repeating: 1, count: 16)
    let candidate = le(32, 8) + le(0, 2)
    records.tables = [
      le(0, 8),
      le(8, 8) + tag,
      le(16, 8) + [0, 0] + uuid + tag + text + text,
      le(24, 8) + le(7, 2),
      le(32, 8) + tag + le(1, 2) + candidate,
      le(40, 8) + le(0, 8),
      le(0, 4),
      le(48, 8) + text,
    ]
    records.counts = [1, 1, 1, 1, 1, 1, 1, 1]
    return records
  }

  private func validate(_ records: Records, scratchCount: Int = 16) -> Bool {
    let section = records.serialized()
    guard let directory = readRecords(section) else { return false }
    var storage = [LoaderWriteDestination](
      repeating: LoaderWriteDestination(start: 0, bytes: 0), count: scratchCount)
    return section.withUnsafeBytes { bytes in
      storage.withUnsafeMutableBufferPointer {
        validateLoaderWriteSet(directory, section: bytes, imageSize: 4096, scratch: $0)
      }
    }
  }

  func testWriteSetAcceptsExactlyDisjointDestinations() throws {
    let records = separatedRecords()
    let section = records.serialized()
    let directory = try XCTUnwrap(readRecords(section))
    let count = try section.withUnsafeBytes {
      try XCTUnwrap(loaderWriteSetEntryCount(directory, section: $0, imageSize: 4096))
    }
    XCTAssertEqual(count, 7)
    XCTAssertTrue(validate(records, scratchCount: count))
    XCTAssertFalse(validate(records, scratchCount: count - 1))
  }

  func testWriteSetRejectsSlotAndFeatureByteOverlap() {
    var duplicate = separatedRecords()
    duplicate.tables[1] = le(0, 8) + le(0x1234_5678, 4)
    XCTAssertFalse(validate(duplicate))

    var feature = separatedRecords()
    feature.tables[7] = le(1, 8) + recordText([0x41])
    XCTAssertFalse(validate(feature))

    var adjacent = separatedRecords()
    adjacent.tables[7] = le(47, 8) + recordText([0x41])
    XCTAssertFalse(validate(adjacent))
    adjacent.tables[7] = le(48, 8) + recordText([0x41])
    XCTAssertTrue(validate(adjacent))
  }

  func testDispatchFieldReferenceIsNotAWriteButFieldDestinationIs() {
    var records = separatedRecords()
    records.tables.append(le(56, 8) + le(32, 8))
    records.counts.append(1)
    XCTAssertTrue(validate(records, scratchCount: 8))

    records.tables[8] = le(32, 8) + le(32, 8)
    XCTAssertFalse(validate(records, scratchCount: 8))
  }
}
