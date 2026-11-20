import XCTest
@testable import TarwinLoader

private func compositionLE(_ value: UInt64, _ bytes: Int) -> [UInt8] {
  (0..<bytes).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
}

private func compositionText(_ string: String) -> [UInt8] {
  let bytes = Array(string.utf8)
  return compositionLE(UInt64(bytes.count), 2) + bytes
}

private struct CompositionRecords {
  var tables: [[UInt8]]
  var counts: [UInt32]

  init() {
    let tag = compositionLE(0x1234_5678, 4)
    let module = compositionText("module")
    let symbol = compositionText("symbol")
    let uuid = [UInt8](repeating: 1, count: 16)
    tables = [
      compositionLE(8, 8),
      compositionLE(16, 8) + tag,
      compositionLE(24, 8) + [0, 0] + uuid + tag + module + symbol,
      compositionLE(32, 8) + compositionLE(7, 2),
      compositionLE(40, 8) + tag + compositionLE(1, 2)
        + compositionLE(64, 8) + compositionLE(0, 2),
      compositionLE(48, 8) + compositionLE(128, 8),
      compositionLE(0, 4),
      compositionLE(96, 8) + compositionText("feature"),
    ]
    counts = [1, 1, 1, 1, 1, 1, 1, 1]
  }

  func serialized() -> [UInt8] {
    var position = 16 + 16 * tables.count
    let total = position + tables.reduce(0) { $0 + $1.count }
    var bytes: [UInt8] = [84, 76, 68, 49, 1, 0, UInt8(tables.count), 0]
    bytes += compositionLE(UInt64(total), 4) + [0, 0, 0, 0]
    for (index, table) in tables.enumerated() {
      bytes += compositionLE(UInt64(position), 4) + compositionLE(UInt64(table.count), 4)
        + compositionLE(UInt64(counts[index]), 4) + [0, 0, 0, 0]
      position += table.count
    }
    for table in tables { bytes += table }
    return bytes
  }
}

private struct CompositionProvider: CPUFeatureByteProvider {
  var fail = false
  mutating func value(forFeature name: UnsafeRawBufferPointer) -> UInt8? {
    if fail { return nil }
    return String(decoding: name, as: UTF8.self) == "feature" ? 0xa5 : nil
  }
}

private func compositionFile() -> [UInt8] {
  var file = [UInt8](repeating: 0, count: 4096)
  func put(_ value: UInt64, at: Int, bytes: Int) {
    for i in 0..<bytes { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
  }
  put(UInt64(ElfMachine.x64), at: 18, bytes: 2)
  put(1, at: 64, bytes: 4)
  put(6, at: 68, bytes: 4)
  put(0, at: 72, bytes: 8)
  put(0, at: 80, bytes: 8)
  put(256, at: 96, bytes: 8)
  put(256, at: 104, bytes: 8)
  put(4096, at: 112, bytes: 8)
  return file
}

private func compositionWord(_ memory: [UInt8], _ at: Int) -> UInt64 {
  var value: UInt64 = 0
  for i in 0..<8 { value |= UInt64(memory[at + i]) << UInt64(i * 8) }
  return value
}

final class PlainImageBindingInstallationTests: XCTestCase {
  private func run(
    memory: inout [UInt8], machine: UInt16 = ElfMachine.x64,
    provider: inout CompositionProvider,
    overlapRollbackWithMemory: Bool = false,
    install: Bool = false,
    fileOverride: [UInt8]? = nil
  ) -> Bool {
    let file = fileOverride ?? compositionFile()
    let section = CompositionRecords().serialized()
    let image = InspectedImage(entry: 0, notes: ImageNotes(), programHeaders: 64..<120, loaderRecords: nil)
    return file.withUnsafeBytes { fileBytes in
      section.withUnsafeBytes { sectionBytes in
        guard let directory = inspectLoaderRecords(sectionBytes, addressLimit: 4096) else {
          return false
        }
        var imports: [UInt64] = [0x5000]
        let runtime = [ResolvedRuntimeBinding(identifier: 7, address: 0x6000)]
        let trusted = compositionLE(0, 2)
        var dispatchScratch = [UInt8](repeating: 0, count: 16)
        var featureScratch = [UInt8](repeating: 0, count: 1)
        var rollback = [UInt8](repeating: 0, count: 256)
        return imports.withUnsafeBufferPointer { importBuffer in
          runtime.withUnsafeBufferPointer { runtimeBuffer in
            trusted.withUnsafeBytes { trustedBytes in
              memory.withUnsafeMutableBytes { memoryBytes in
                dispatchScratch.withUnsafeMutableBytes { dispatchBytes in
                  featureScratch.withUnsafeMutableBytes { featureBytes in
                    if overlapRollbackWithMemory {
                      return memoryBytes.baseAddress!.withMemoryRebound(
                        to: UInt8.self, capacity: 256
                      ) { pointer in
                        applyPlainImageBindings(
                          image, directory: directory, file: fileBytes, section: sectionBytes,
                          memory: memoryBytes, imageBase: 0x1000, machine: machine,
                          importAddresses: importBuffer, runtimeBindings: runtimeBuffer,
                          trustedFeatures: trustedBytes, tlsBlockOffset: -16,
                          dispatchScratch: dispatchBytes, featureScratch: featureBytes,
                          rollback: UnsafeMutableRawBufferPointer(start: pointer, count: 256),
                          provider: &provider)
                      }
                    }
                    return rollback.withUnsafeMutableBytes { rollbackBytes in
                      if install {
                        return installPlainImageWithBindings(
                          image, directory: directory, file: fileBytes, section: sectionBytes,
                          memory: memoryBytes, imageBase: 0x1000, machine: machine,
                          importAddresses: importBuffer, runtimeBindings: runtimeBuffer,
                          trustedFeatures: trustedBytes, tlsBlockOffset: -16,
                          dispatchScratch: dispatchBytes, featureScratch: featureBytes,
                          rollback: rollbackBytes, provider: &provider)
                      }
                      return applyPlainImageBindings(
                        image, directory: directory, file: fileBytes, section: sectionBytes,
                        memory: memoryBytes, imageBase: 0x1000, machine: machine,
                        importAddresses: importBuffer, runtimeBindings: runtimeBuffer,
                        trustedFeatures: trustedBytes, tlsBlockOffset: -16,
                        dispatchScratch: dispatchBytes, featureScratch: featureBytes,
                        rollback: rollbackBytes, provider: &provider)
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }

  func testPlainCompositionAppliesEveryTableInOrder() throws {
    var memory = [UInt8](repeating: 0, count: 4096)
    for (at, value) in [(8, UInt64(16)), (16, UInt64(32))] {
      for i in 0..<8 { memory[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    var provider = CompositionProvider()
    let file = compositionFile()
    file.withUnsafeBytes { fileBytes in
      let image = InspectedImage(
        entry: 0, notes: ImageNotes(), programHeaders: 64..<120, loaderRecords: nil)
      XCTAssertEqual(
        plainImageBindingRollbackByteCount(image, file: fileBytes, memoryBytes: 4096), 256)
    }
    XCTAssertTrue(run(memory: &memory, provider: &provider))
    XCTAssertEqual(compositionWord(memory, 8), 0x1010)
    XCTAssertEqual(compositionWord(memory, 16), 0x1020)
    XCTAssertEqual(compositionWord(memory, 24), 0x5000)
    XCTAssertEqual(compositionWord(memory, 32), 0x6000)
    XCTAssertEqual(compositionWord(memory, 40), 0x1040)
    XCTAssertEqual(compositionWord(memory, 48), 112)
    XCTAssertEqual(memory[96], 0xa5)
  }

  func testLateFailureRestoresEarlierBindingWrites() {
    var memory = [UInt8](repeating: 0, count: 4096)
    for (at, value) in [(8, UInt64(16)), (16, UInt64(32))] {
      for i in 0..<8 { memory[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    let original = memory
    var provider = CompositionProvider(fail: true)
    XCTAssertFalse(run(memory: &memory, provider: &provider))
    XCTAssertEqual(memory, original)
  }

  func testCompositionRefusesArmAndAliasedRollback() {
    var memory = [UInt8](repeating: 0, count: 4096)
    var provider = CompositionProvider()
    XCTAssertFalse(run(memory: &memory, machine: ElfMachine.aarch64, provider: &provider))
    XCTAssertFalse(run(memory: &memory, provider: &provider, overlapRollbackWithMemory: true))
    XCTAssertEqual(memory, [UInt8](repeating: 0, count: 4096))
  }

  private func installableFile() -> [UInt8] {
    var file = compositionFile() + [UInt8](repeating: 0, count: 4096)
    for i in 0..<8 { file[72 + i] = UInt8(truncatingIfNeeded: UInt64(4096) >> (8 * i)) }
    for (at, value) in [(8, UInt64(16)), (16, UInt64(32))] {
      for i in 0..<8 { file[4096 + at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    return file
  }

  private func stagedImage() -> [UInt8] {
    var memory = [UInt8](repeating: 0, count: 4096)
    for (at, value) in [(8, UInt64(16)), (16, UInt64(32))] {
      for i in 0..<8 { memory[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    return memory
  }

  func testFullPlainInstallationStagesThenBinds() {
    var memory = [UInt8](repeating: 0xcc, count: 4096)
    var provider = CompositionProvider()
    XCTAssertTrue(run(
      memory: &memory, provider: &provider, install: true, fileOverride: installableFile()))
    XCTAssertEqual(compositionWord(memory, 8), 0x1010)
    XCTAssertEqual(compositionWord(memory, 16), 0x1020)
    XCTAssertEqual(compositionWord(memory, 24), 0x5000)
    XCTAssertEqual(compositionWord(memory, 32), 0x6000)
    XCTAssertEqual(compositionWord(memory, 40), 0x1040)
    XCTAssertEqual(compositionWord(memory, 48), 112)
    XCTAssertEqual(memory[96], 0xa5)
  }

  func testFailedFullPlainInstallationLeavesOnlyStagedBytes() {
    var memory = [UInt8](repeating: 0xcc, count: 4096)
    var provider = CompositionProvider(fail: true)
    XCTAssertFalse(run(
      memory: &memory, provider: &provider, install: true, fileOverride: installableFile()))
    XCTAssertEqual(memory, stagedImage())
  }
}
