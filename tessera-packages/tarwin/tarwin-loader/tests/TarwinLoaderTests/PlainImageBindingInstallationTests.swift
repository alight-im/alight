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

  init(tlsSymbol: UInt64 = 128, gpuEntryCount: UInt32 = 0) {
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
      compositionLE(48, 8) + compositionLE(tlsSymbol, 8),
      compositionLE(UInt64(gpuEntryCount), 4),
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
  put(7, at: 120, bytes: 4)
  put(128, at: 128, bytes: 8)
  put(128, at: 136, bytes: 8)
  put(8, at: 152, bytes: 8)
  put(8, at: 160, bytes: 8)
  put(8, at: 168, bytes: 8)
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
    overlapExceptionScratchWithMemory: Bool = false,
    install: Bool = false,
    inPlace: Bool = false,
    gpuEntryCount: UInt32 = 0,
    fileOverride: [UInt8]? = nil,
    shortProtectionOutput: Bool = false,
    placementOverride: ImagePlacementReservation? = nil,
    role: ImageLoadRole = .ordinary,
    profileRange: Range<Int>? = nil,
    expectedProtectionOutput: [UInt8] = [11, 9]
  ) -> Bool {
    let file = fileOverride ?? compositionFile()
    let section = CompositionRecords(
      tlsSymbol: install ? 0 : 128, gpuEntryCount: gpuEntryCount).serialized()
    let notes = profileRange.map {
      ImageNotes(
        buildID: nil, signature: nil, buildIDRecord: nil, signatureRecord: nil,
        entitlements: nil, train: nil, target: nil, finalizer: nil, profile: $0)
    }
    let image = InspectedImage(
      entry: 0, notes: notes ?? ImageNotes(), programHeaders: install ? 64..<232 : 64..<176,
      loaderRecords: nil)
    return file.withUnsafeBytes { fileBytes in
      section.withUnsafeBytes { sectionBytes in
        guard let directory = inspectLoaderRecords(sectionBytes, addressLimit: 4096) else {
          return false
        }
        let imports: [UInt64] = [0x5000]
        let runtime = [ResolvedRuntimeBinding(identifier: 7, address: 0x6000)]
        let trusted = compositionLE(0, 2)
        var dispatchScratch = [UInt8](repeating: 0, count: 16)
        var featureScratch = [UInt8](repeating: 0, count: 1)
        var rollback = [UInt8](repeating: 0, count: 256)
        guard let exceptionScratchBytes = imageExceptionFrameScratchByteCount(image, file: fileBytes)
        else { return false }
        let exceptionScratch = UnsafeMutableRawBufferPointer.allocate(
          byteCount: exceptionScratchBytes, alignment: 1)
        defer { exceptionScratch.deallocate() }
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
                        guard var layout = StaticTLSLayout(
                          machine: machine, threadPointerAlignment: 64),
                          let reservation = reserveInitialImageTLS(
                            image, file: fileBytes, layout: &layout)
                        else { return false }
                        var protectionSharing = [UInt8](repeating: 0, count: memoryBytes.count / 4096)
                        var protectionRelro = [UInt8](repeating: 0, count: memoryBytes.count / 4096)
                        var protectionCoverage = [UInt16](repeating: 0, count: memoryBytes.count / 4096)
                        var protectionOutput = [UInt8](
                          repeating: 0,
                          count: memoryBytes.count / 4096 - (shortProtectionOutput ? 1 : 0))
                        return protectionSharing.withUnsafeMutableBufferPointer { sharingBuffer in
                          protectionRelro.withUnsafeMutableBufferPointer { relroBuffer in
                            protectionCoverage.withUnsafeMutableBufferPointer { coverageBuffer in
                              protectionOutput.withUnsafeMutableBufferPointer { outputBuffer in
                                let protection = ImageProtectionPlanBuffers(
                                  sharingPlan: sharingBuffer, relroPlan: relroBuffer,
                                  coverage: coverageBuffer, output: outputBuffer)
                                let effectiveExceptionScratch = overlapExceptionScratchWithMemory
                                ? UnsafeMutableRawBufferPointer(
                                  start: memoryBytes.baseAddress,
                                  count: min(exceptionScratchBytes, memoryBytes.count))
                                : exceptionScratch
                              guard let placement = placementOverride ?? testImagePlacement(
                                  machine: machine, span: memoryBytes.count, alignment: 4096),
                                  let registration = inPlace
                                    ? bindPlainImageInPlace(
                                    image, directory: directory, file: fileBytes, section: sectionBytes,
                                    memory: memoryBytes, placement: placement, machine: machine,
                                    imageRole: role,
                                    importAddresses: importBuffer, runtimeBindings: runtimeBuffer,
                                    trustedFeatures: trustedBytes, tls: reservation,
                                    initializerContext: .loadingThread,
                                    dispatchScratch: dispatchBytes, featureScratch: featureBytes,
                                    exceptionScratch: effectiveExceptionScratch,
                                    rollback: rollbackBytes, protection: protection, provider: &provider)
                                    : installPlainImageWithBindings(
                                    image, directory: directory, file: fileBytes, section: sectionBytes,
                                    memory: memoryBytes, placement: placement, machine: machine,
                                    imageRole: role,
                                    importAddresses: importBuffer, runtimeBindings: runtimeBuffer,
                                    trustedFeatures: trustedBytes, tls: reservation,
                                    initializerContext: .loadingThread,
                                    dispatchScratch: dispatchBytes, featureScratch: featureBytes,
                                    exceptionScratch: effectiveExceptionScratch,
                                    rollback: rollbackBytes, protection: protection, provider: &provider)
                                else { return false }
                                XCTAssertEqual(Array(outputBuffer), expectedProtectionOutput)
                                let expectedRange = role == .libTessera
                                  ? placement.range.lowerBound..<(placement.range.lowerBound + 256)
                                  : nil
                                return registration.exceptionTables.trap?.count == 0
                                  && registration.exceptionTables.unwindIndex != nil
                                  && registration.systemCallRange == expectedRange
                                  && registration.initializers.count == 0
                                  && registration.initializers.context == .loadingThread
                                  && registration.gpuEntryCount == gpuEntryCount
                              }
                            }
                          }
                        }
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
        entry: 0, notes: ImageNotes(), programHeaders: 64..<176, loaderRecords: nil)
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
    var file = compositionFile() + [UInt8](repeating: 0, count: 8192)
    for i in 0..<8 { file[72 + i] = UInt8(truncatingIfNeeded: UInt64(4096) >> (8 * i)) }
    for i in 0..<8 { file[128 + i] = UInt8(truncatingIfNeeded: UInt64(4096 + 128) >> (8 * i)) }
    for (at, value) in [(8, UInt64(16)), (16, UInt64(32))] {
      for i in 0..<8 { file[4096 + at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    addFinalizedRegistrationSections(
      file: &file, programAt: 176, fileOffset: 8192, virtualAddress: 4096,
      sectionTableAt: 0x2800, namesAt: 0x2b00, alignment: 4096)
    return file
  }

  private func stagedImage() -> [UInt8] {
    var memory = [UInt8](repeating: 0, count: 8192)
    for (at, value) in [(8, UInt64(16)), (16, UInt64(32))] {
      for i in 0..<8 { memory[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    memory[4096 + 8] = 1
    memory[4096 + 9] = 0x1a
    memory[4096 + 10] = 1
    memory[4096 + 11] = 0xff
    memory[4096 + 12] = 4
    return memory
  }

  func testFullPlainInstallationStagesThenBinds() {
    var memory = [UInt8](repeating: 0xcc, count: 8192)
    var provider = CompositionProvider()
    XCTAssertTrue(run(
      memory: &memory, provider: &provider, install: true, fileOverride: installableFile()))
    XCTAssertEqual(compositionWord(memory, 8), 0x1_0000_0010)
    XCTAssertEqual(compositionWord(memory, 16), 0x1_0000_0020)
    XCTAssertEqual(compositionWord(memory, 24), 0x5000)
    XCTAssertEqual(compositionWord(memory, 32), 0x6000)
    XCTAssertEqual(compositionWord(memory, 40), 0x1_0000_0040)
    XCTAssertEqual(compositionWord(memory, 48), UInt64(bitPattern: -8))
    XCTAssertEqual(memory[96], 0xa5)
  }

  /// The process's staging buffer holds only what the file has in its
  /// writable ranges: binding it in place leaves those bytes as the full
  /// installation does, and nothing else of the buffer is written.
  func testBindingInPlaceWritesWhatTheFullInstallationWritesAndNothingElse() {
    let file = installableFile()
    var full = [UInt8](repeating: 0xcc, count: 8192)
    var provider = CompositionProvider()
    XCTAssertTrue(run(memory: &full, provider: &provider, install: true, fileOverride: file))

    // The writable file-backed range of the image: its first load segment.
    let writable = 0..<Int(compositionWord(file, 64 + 32))
    let fileOffset = Int(compositionWord(file, 64 + 8))
    XCTAssertFalse(writable.isEmpty)
    var staged = [UInt8](repeating: 0, count: 8192)
    staged[writable] = file[fileOffset..<fileOffset + writable.count]
    let before = staged
    provider = CompositionProvider()
    XCTAssertTrue(run(
      memory: &staged, provider: &provider, install: true, inPlace: true, fileOverride: file))
    XCTAssertEqual(Array(staged[writable]), Array(full[writable]))
    XCTAssertNotEqual(Array(staged[writable]), Array(before[writable]))
    XCTAssertEqual(Array(staged[writable.upperBound...]), Array(before[writable.upperBound...]))
  }

  /// A refused in-place binding leaves the staging buffer as it was.
  func testARefusedInPlaceBindingLeavesTheStagingBufferAlone() {
    let file = installableFile()
    var staged = [UInt8](repeating: 0, count: 8192)
    staged[0..<256] = file[4096..<4096 + 256]
    let before = staged
    var provider = CompositionProvider(fail: true)
    XCTAssertFalse(run(
      memory: &staged, provider: &provider, install: true, inPlace: true, fileOverride: file))
    XCTAssertEqual(staged, before)
  }

  func testMismatchedPlacementMachineFailsBeforeStaging() throws {
    let badPlacement = try XCTUnwrap(testImagePlacement(
      machine: ElfMachine.rv64, span: 8192, alignment: 4096))
    var memory = [UInt8](repeating: 0xcc, count: 8192)
    var provider = CompositionProvider()
    XCTAssertFalse(run(
      memory: &memory, provider: &provider, install: true, fileOverride: installableFile(),
      placementOverride: badPlacement))
    XCTAssertEqual(memory, [UInt8](repeating: 0xcc, count: 8192))
  }

  func testAliasedExceptionScratchFailsBeforeStaging() {
    var memory = [UInt8](repeating: 0xcc, count: 8192)
    var provider = CompositionProvider()
    XCTAssertFalse(run(
      memory: &memory, provider: &provider, overlapExceptionScratchWithMemory: true,
      install: true, fileOverride: installableFile()))
    XCTAssertEqual(memory, [UInt8](repeating: 0xcc, count: 8192))
  }

  func testShortProtectionOutputFailsBeforeStaging() {
    var memory = [UInt8](repeating: 0xcc, count: 8192)
    var provider = CompositionProvider()
    XCTAssertFalse(run(
      memory: &memory, provider: &provider, install: true, fileOverride: installableFile(),
      shortProtectionOutput: true))
    XCTAssertEqual(memory, [UInt8](repeating: 0xcc, count: 8192))
  }

  func testFullPlainInstallationReturnsGPUEntryCountForRuntimeRegistration() {
    var memory = [UInt8](repeating: 0xcc, count: 8192)
    var provider = CompositionProvider()
    XCTAssertTrue(run(
      memory: &memory, provider: &provider, install: true, gpuEntryCount: 3,
      fileOverride: installableFile()))
  }

  func testFailedFullPlainInstallationLeavesOnlyStagedBytes() {
    var memory = [UInt8](repeating: 0xcc, count: 8192)
    var provider = CompositionProvider(fail: true)
    XCTAssertFalse(run(
      memory: &memory, provider: &provider, install: true, fileOverride: installableFile()))
    XCTAssertEqual(memory, stagedImage())
  }

  func testTypedTLSReservationMatchesExactImageAndLateSurplus() throws {
    let file = compositionFile()
    try file.withUnsafeBytes { fileBytes in
      let image = InspectedImage(
        entry: 0, notes: ImageNotes(), programHeaders: 64..<176, loaderRecords: nil)
      var layout = try XCTUnwrap(StaticTLSLayout(machine: ElfMachine.x64, threadPointerAlignment: 64))
      let initial = try XCTUnwrap(reserveInitialImageTLS(image, file: fileBytes, layout: &layout))
      XCTAssertTrue(initial.hasTemplate)
      XCTAssertEqual(initial.blockOffset, -8)
      XCTAssertTrue(imageTLSReservationMatches(initial, image: image, file: fileBytes))
      XCTAssertTrue(layout.reserveSurplus())
      let late = try XCTUnwrap(reserveLateImageTLS(image, file: fileBytes, layout: &layout))
      XCTAssertEqual(late.blockOffset, -16)
      var noTLSFile = file
      noTLSFile[120] = 0
      noTLSFile.withUnsafeBytes { noTLSBytes in
        XCTAssertFalse(imageTLSReservationMatches(initial, image: image, file: noTLSBytes))
        if var absentLayout = StaticTLSLayout(machine: ElfMachine.x64, threadPointerAlignment: 64) {
          let absent = reserveInitialImageTLS(image, file: noTLSBytes, layout: &absentLayout)
          XCTAssertEqual(absent?.blockOffset, 0)
          XCTAssertEqual(absent?.hasTemplate, false)
        } else {
          XCTFail("x64 TLS layout must accept a 64-byte thread-pointer alignment")
        }
      }
    }
  }

  func testLateTLSReservationCarriesExactSurplusExhaustionCause() throws {
    let file = compositionFile()
    try file.withUnsafeBytes { fileBytes in
      let image = InspectedImage(
        entry: 0, notes: ImageNotes(), programHeaders: 64..<176, loaderRecords: nil)
      var layout = try XCTUnwrap(StaticTLSLayout(machine: ElfMachine.x64, threadPointerAlignment: 64))
      XCTAssertNotNil(reserveInitialImageTLS(image, file: fileBytes, layout: &layout))
      XCTAssertTrue(layout.reserveSurplus())
      for index in 0..<8192 {
        guard case .reserved = lateImageTLSReservation(image, file: fileBytes, layout: &layout)
        else {
          XCTFail("late TLS block \(index) must fit the reserved surplus")
          return
        }
      }
      XCTAssertEqual(
        lateImageTLSReservation(image, file: fileBytes, layout: &layout), .tlsExhausted)
      var malformed = file
      malformed[160] = 0
      malformed.withUnsafeBytes { malformedBytes in
        XCTAssertEqual(
          lateImageTLSReservation(image, file: malformedBytes, layout: &layout), .invalid)
      }
    }
  }

  func testInstallationRefusesTLSRecordsWithoutTemplate() {
    var noTLS = installableFile()
    noTLS[120] = 0
    var memory = [UInt8](repeating: 0xcc, count: 8192)
    var provider = CompositionProvider()
    XCTAssertFalse(run(memory: &memory, provider: &provider, install: true, fileOverride: noTLS))
    XCTAssertEqual(memory, [UInt8](repeating: 0xcc, count: 8192))
  }

  private func libTesseraShapedFile(profile: Bool) -> [UInt8] {
    var file = installableFile()
    file[68] = 5  // the one PT_LOAD is executable, never writable here
    if profile {
      file[300] = 1  // note 7: system profile
      file[301] = 1  // note 7: framework kind
    }
    return file
  }

  func testLibTesseraRoleRegistersExactSystemCallRangeAtInstall() {
    // The composition fixture's single PT_LOAD is 256 bytes at image virtual
    // address zero. Making it executable and adding the system-framework
    // profile note makes the image a valid LibTessera-shaped input for this
    // wiring: the registration must carry exactly those memory bytes at the
    // final bias, computed inside `run` from the placement it made.
    var memory = [UInt8](repeating: 0xcc, count: 8192)
    var provider = CompositionProvider()
    XCTAssertTrue(
      run(
        memory: &memory, provider: &provider, install: true,
        fileOverride: libTesseraShapedFile(profile: true),
        role: .libTessera, profileRange: 300..<302, expectedProtectionOutput: [13, 9]))
    XCTAssertEqual(compositionWord(memory, 8), 0x1_0000_0010)
    XCTAssertEqual(compositionWord(memory, 24), 0x5000)
  }

  func testLibTesseraRoleFailsBeforeStagingWithoutSystemFrameworkProfile() {
    // The identical installable image without the system-framework profile
    // is not LibTessera: the only difference from the positive test is the
    // note, so the refusal is the role check, and because that check runs
    // before validation and staging every byte of target memory is untouched.
    var memory = [UInt8](repeating: 0xcc, count: 8192)
    let original = memory
    var provider = CompositionProvider()
    XCTAssertFalse(
      run(
        memory: &memory, provider: &provider, install: true,
        fileOverride: libTesseraShapedFile(profile: false), role: .libTessera))
    XCTAssertEqual(memory, original, "a failed role check stages nothing")

    // A second executable PT_LOAD inside the program-header span the
    // installer sees: role computation rejects split system-library code
    // before staging, even with the right profile.
    var splitProvider = CompositionProvider()
    var splitFile = libTesseraShapedFile(profile: true)
    splitFile[120] = 1
    splitFile[124] = 5
    XCTAssertFalse(
      run(
        memory: &memory, provider: &splitProvider, install: true, fileOverride: splitFile,
        role: .libTessera, profileRange: 300..<302))
    XCTAssertEqual(memory, original, "split executable code stages nothing")
  }

}
