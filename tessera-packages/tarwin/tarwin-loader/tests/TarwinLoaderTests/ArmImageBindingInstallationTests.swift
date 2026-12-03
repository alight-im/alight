import XCTest
@testable import TarwinLoader

private func armLE(_ value: UInt64, _ bytes: Int) -> [UInt8] {
  (0..<bytes).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
}

private func armText(_ string: String) -> [UInt8] {
  let bytes = Array(string.utf8)
  return armLE(UInt64(bytes.count), 2) + bytes
}

private struct ArmSigner: StoragePointerSigner {
  mutating func sign(target: UInt64, modifier: UInt64) -> UInt64? { target + 1 }
}

private struct ArmProvider: CPUFeatureByteProvider {
  var fail = false
  mutating func value(forFeature name: UnsafeRawBufferPointer) -> UInt8? {
    fail ? nil : 0x5a
  }
}

private func armRecords(gpuEntryCount: UInt32 = 0) -> [UInt8] {
  let tables: [[UInt8]] = [
    [], armLE(8, 8) + armLE(0x1234_5678, 4), [], [], [], [], armLE(UInt64(gpuEntryCount), 4),
    armLE(96, 8) + armText("feature"),
  ]
  let counts: [UInt32] = [0, 1, 0, 0, 0, 0, 1, 1]
  var position = 16 + 16 * tables.count
  let total = position + tables.reduce(0) { $0 + $1.count }
  var bytes: [UInt8] = [84, 76, 68, 49, 1, 0, UInt8(tables.count), 0]
  bytes += armLE(UInt64(total), 4) + [0, 0, 0, 0]
  for (index, table) in tables.enumerated() {
    bytes += armLE(UInt64(position), 4) + armLE(UInt64(table.count), 4)
      + armLE(UInt64(counts[index]), 4) + [0, 0, 0, 0]
    position += table.count
  }
  for table in tables { bytes += table }
  return bytes
}

private func armFile() -> [UInt8] {
  var file = [UInt8](repeating: 0, count: 16_384)
  func put(_ value: UInt64, at: Int, bytes: Int) {
    for i in 0..<bytes { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
  }
  put(UInt64(ElfMachine.aarch64), at: 18, bytes: 2)
  put(1, at: 64, bytes: 4)
  put(6, at: 68, bytes: 4)
  put(256, at: 96, bytes: 8)
  put(256, at: 104, bytes: 8)
  put(16_384, at: 112, bytes: 8)
  return file
}

private func armWord(_ memory: [UInt8], _ at: Int) -> UInt64 {
  var value: UInt64 = 0
  for i in 0..<8 { value |= UInt64(memory[at + i]) << UInt64(i * 8) }
  return value
}

final class ArmImageBindingInstallationTests: XCTestCase {
  private func run(
    memory: inout [UInt8], provider: inout ArmProvider,
    install: Bool = false, inPlace: Bool = false, gpuEntryCount: UInt32 = 0,
    fileOverride: [UInt8]? = nil,
    overlapExceptionScratchWithMemory: Bool = false,
    shortProtectionOutput: Bool = false,
    placementOverride: ImagePlacementReservation? = nil,
    role: ImageLoadRole = .ordinary,
    profileRange: Range<Int>? = nil,
    expectedProtectionOutput: [UInt8] = [11, 9]
  ) -> Bool {
    let file = fileOverride ?? armFile()
    let section = armRecords(gpuEntryCount: gpuEntryCount)
    let notes = profileRange.map {
      ImageNotes(
        buildID: nil, signature: nil, buildIDRecord: nil, signatureRecord: nil,
        entitlements: nil, train: nil, target: nil, finalizer: nil, profile: $0)
    }
    let image = InspectedImage(
      entry: 0, notes: notes ?? ImageNotes(), programHeaders: install ? 64..<176 : 64..<120,
      loaderRecords: nil)
    return file.withUnsafeBytes { fileBytes in
      section.withUnsafeBytes { sectionBytes in
        guard let directory = inspectLoaderRecords(sectionBytes, addressLimit: 16_384) else {
          return false
        }
        let imports: [UInt64] = []
        let runtime: [ResolvedArmRuntimeBinding] = []
        let trusted = armLE(0, 2)
        var scratch = [UInt8](repeating: 0, count: 9)
        var rollback = [UInt8](repeating: 0, count: 256)
        guard let exceptionScratchBytes = imageExceptionFrameScratchByteCount(image, file: fileBytes)
        else { return false }
        let exceptionScratch = UnsafeMutableRawBufferPointer.allocate(
          byteCount: exceptionScratchBytes, alignment: 1)
        defer { exceptionScratch.deallocate() }
        var signer = ArmSigner()
        return imports.withUnsafeBufferPointer { importBuffer in
          runtime.withUnsafeBufferPointer { runtimeBuffer in
            trusted.withUnsafeBytes { trustedBytes in
              memory.withUnsafeMutableBytes { memoryBytes in
                scratch.withUnsafeMutableBytes { scratchBytes in
                  rollback.withUnsafeMutableBytes { rollbackBytes in
                    if install {
                      guard var layout = StaticTLSLayout(
                        machine: ElfMachine.aarch64, threadPointerAlignment: 64),
                        let reservation = reserveInitialImageTLS(
                          image, file: fileBytes, layout: &layout)
                      else { return false }
                      var protectionSharing = [UInt8](repeating: 0, count: memoryBytes.count / 16_384)
                      var protectionRelro = [UInt8](repeating: 0, count: memoryBytes.count / 16_384)
                      var protectionCoverage = [UInt16](repeating: 0, count: memoryBytes.count / 16_384)
                      var protectionOutput = [UInt8](
                        repeating: 0,
                        count: memoryBytes.count / 16_384 - (shortProtectionOutput ? 1 : 0))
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
                                machine: ElfMachine.aarch64, span: memoryBytes.count, alignment: 16_384),
                                let registration = inPlace
                                  ? bindArmImageInPlace(
                                  image, directory: directory, file: fileBytes, section: sectionBytes,
                                  memory: memoryBytes, placement: placement,
                                  imageRole: role,
                                  importAddresses: importBuffer, runtimeBindings: runtimeBuffer,
                                  trustedFeatures: trustedBytes, tls: reservation,
                                  initializerContext: .processMainThread,
                                  scratch: scratchBytes, exceptionScratch: effectiveExceptionScratch,
                                  rollback: rollbackBytes,
                                  protection: protection, signer: &signer, provider: &provider)
                                  : installArmImageWithBindings(
                                  image, directory: directory, file: fileBytes, section: sectionBytes,
                                  memory: memoryBytes, placement: placement,
                                  imageRole: role,
                                  importAddresses: importBuffer, runtimeBindings: runtimeBuffer,
                                  trustedFeatures: trustedBytes, tls: reservation,
                                  initializerContext: .processMainThread,
                                  scratch: scratchBytes, exceptionScratch: effectiveExceptionScratch,
                                  rollback: rollbackBytes,
                                  protection: protection, signer: &signer, provider: &provider)
                              else { return false }
                              XCTAssertEqual(Array(outputBuffer), expectedProtectionOutput)
                              let expectedRange = role == .libTessera
                                ? placement.range.lowerBound..<(placement.range.lowerBound + 256)
                                : nil
                              return registration.exceptionTables.trap?.count == 0
                                && registration.exceptionTables.unwindIndex != nil
                                && registration.systemCallRange == expectedRange
                                && registration.initializers.count == 0
                                && registration.initializers.context == .processMainThread
                                && registration.gpuEntryCount == gpuEntryCount
                            }
                          }
                        }
                      }
                    }
                    return applyArmImageBindings(
                      image, directory: directory, file: fileBytes, section: sectionBytes,
                      memory: memoryBytes, imageBase: 0x1000,
                      importAddresses: importBuffer, runtimeBindings: runtimeBuffer,
                      trustedFeatures: trustedBytes, tlsBlockOffset: 0,
                      scratch: scratchBytes, rollback: rollbackBytes,
                      signer: &signer, provider: &provider)
                  }
                }
              }
            }
          }
        }
      }
    }
  }

  func testArmCompositionSignsAndInitializesAtomically() throws {
    var memory = [UInt8](repeating: 0, count: 16_384)
    for i in 0..<8 { memory[8 + i] = UInt8(truncatingIfNeeded: UInt64(32) >> (8 * i)) }
    var provider = ArmProvider()
    let file = armFile()
    file.withUnsafeBytes { fileBytes in
      let image = InspectedImage(
        entry: 0, notes: ImageNotes(), programHeaders: 64..<120, loaderRecords: nil)
      XCTAssertEqual(
        plainImageBindingRollbackByteCount(image, file: fileBytes, memoryBytes: 16_384), 256)
    }
    try armRecords().withUnsafeBytes {
      XCTAssertEqual(
        armImageBindingScratchByteCount(
          try XCTUnwrap(inspectLoaderRecords($0, addressLimit: 16_384))), 9)
    }
    XCTAssertTrue(run(memory: &memory, provider: &provider))
    XCTAssertEqual(armWord(memory, 8), 0x1021)
    XCTAssertEqual(memory[96], 0x5a)
  }

  func testArmLateFailureRestoresSignedWrites() {
    var memory = [UInt8](repeating: 0, count: 16_384)
    for i in 0..<8 { memory[8 + i] = UInt8(truncatingIfNeeded: UInt64(32) >> (8 * i)) }
    let original = memory
    var provider = ArmProvider(fail: true)
    XCTAssertFalse(run(memory: &memory, provider: &provider))
    XCTAssertEqual(memory, original)
  }

  private func installableArmFile() -> [UInt8] {
    var file = armFile() + [UInt8](repeating: 0, count: 32_768)
    for i in 0..<8 { file[72 + i] = UInt8(truncatingIfNeeded: UInt64(16_384) >> (8 * i)) }
    for i in 0..<8 { file[16_384 + 8 + i] = UInt8(truncatingIfNeeded: UInt64(32) >> (8 * i)) }
    addFinalizedRegistrationSections(
      file: &file, programAt: 120, fileOffset: 32_768, virtualAddress: 16_384,
      sectionTableAt: 0x9000, namesAt: 0x9900, alignment: 16_384)
    return file
  }

  private func stagedArmImage() -> [UInt8] {
    var memory = [UInt8](repeating: 0, count: 32_768)
    for i in 0..<8 { memory[8 + i] = UInt8(truncatingIfNeeded: UInt64(32) >> (8 * i)) }
    memory[16_384 + 8] = 1
    memory[16_384 + 9] = 0x1a
    memory[16_384 + 10] = 1
    memory[16_384 + 11] = 0xff
    memory[16_384 + 12] = 4
    return memory
  }

  func testFullArmInstallationStagesThenSigns() {
    var memory = [UInt8](repeating: 0xcc, count: 32_768)
    var provider = ArmProvider()
    XCTAssertTrue(run(
      memory: &memory, provider: &provider, install: true, fileOverride: installableArmFile()))
    XCTAssertEqual(armWord(memory, 8), 0x1_0000_0021)
    XCTAssertEqual(memory[96], 0x5a)
  }

  /// The process's staging buffer holds only what the file has in its
  /// writable range: signing it in place leaves those bytes as the full
  /// installation does, and nothing else of the buffer is written.
  func testBindingInPlaceWritesWhatTheFullInstallationWritesAndNothingElse() {
    let file = installableArmFile()
    var full = [UInt8](repeating: 0xcc, count: 32_768)
    var provider = ArmProvider()
    XCTAssertTrue(run(memory: &full, provider: &provider, install: true, fileOverride: file))

    let writable = 0..<Int(armWord(file, 64 + 32))
    let fileOffset = Int(armWord(file, 64 + 8))
    XCTAssertFalse(writable.isEmpty)
    var staged = [UInt8](repeating: 0, count: 32_768)
    staged[writable] = file[fileOffset..<fileOffset + writable.count]
    let before = staged
    provider = ArmProvider()
    XCTAssertTrue(run(
      memory: &staged, provider: &provider, install: true, inPlace: true, fileOverride: file))
    XCTAssertEqual(Array(staged[writable]), Array(full[writable]))
    XCTAssertNotEqual(Array(staged[writable]), Array(before[writable]))
    XCTAssertEqual(Array(staged[writable.upperBound...]), Array(before[writable.upperBound...]))

    // A refused binding leaves the staging buffer as it was.
    staged = before
    provider = ArmProvider(fail: true)
    XCTAssertFalse(run(
      memory: &staged, provider: &provider, install: true, inPlace: true, fileOverride: file))
    XCTAssertEqual(staged, before)
  }

  func testMismatchedPlacementSpanFailsBeforeStaging() throws {
    let badPlacement = try XCTUnwrap(testImagePlacement(
      machine: ElfMachine.aarch64, span: 49_152, alignment: 16_384))
    var memory = [UInt8](repeating: 0xcc, count: 32_768)
    var provider = ArmProvider()
    XCTAssertFalse(run(
      memory: &memory, provider: &provider, install: true, fileOverride: installableArmFile(),
      placementOverride: badPlacement))
    XCTAssertEqual(memory, [UInt8](repeating: 0xcc, count: 32_768))
  }

  func testAliasedExceptionScratchFailsBeforeStaging() {
    var memory = [UInt8](repeating: 0xcc, count: 32_768)
    var provider = ArmProvider()
    XCTAssertFalse(run(
      memory: &memory, provider: &provider, install: true,
      overlapExceptionScratchWithMemory: true))
    XCTAssertEqual(memory, [UInt8](repeating: 0xcc, count: 32_768))
  }

  func testShortProtectionOutputFailsBeforeStaging() {
    var memory = [UInt8](repeating: 0xcc, count: 32_768)
    var provider = ArmProvider()
    XCTAssertFalse(run(
      memory: &memory, provider: &provider, install: true, fileOverride: installableArmFile(),
      shortProtectionOutput: true))
    XCTAssertEqual(memory, [UInt8](repeating: 0xcc, count: 32_768))
  }

  func testFullArmInstallationReturnsGPUEntryCountForRuntimeRegistration() {
    var memory = [UInt8](repeating: 0xcc, count: 32_768)
    var provider = ArmProvider()
    XCTAssertTrue(run(
      memory: &memory, provider: &provider, install: true, gpuEntryCount: 3,
      fileOverride: installableArmFile()))
  }

  func testFailedFullArmInstallationLeavesOnlyStagedBytes() {
    var memory = [UInt8](repeating: 0xcc, count: 32_768)
    var provider = ArmProvider(fail: true)
    XCTAssertFalse(run(
      memory: &memory, provider: &provider, install: true, fileOverride: installableArmFile()))
    XCTAssertEqual(memory, stagedArmImage())
  }

  private func libTesseraShapedArmFile(profile: Bool) -> [UInt8] {
    var file = installableArmFile()
    file[68] = 5  // the one PT_LOAD is executable, never writable here
    if profile {
      file[300] = 1  // note 7: system profile
      file[301] = 1  // note 7: framework kind
    }
    return file
  }

  func testArmLibTesseraRoleRegistersExactSystemCallRangeAtInstall() {
    // Mirror of the plain-image wiring proof on the AArch64 composition path:
    // the 256 executable memory bytes at image virtual address zero become
    // the process system-call range at the final load bias.
    var memory = [UInt8](repeating: 0xcc, count: 32_768)
    var provider = ArmProvider()
    XCTAssertTrue(
      run(
        memory: &memory, provider: &provider, install: true,
        fileOverride: libTesseraShapedArmFile(profile: true),
        role: .libTessera, profileRange: 300..<302, expectedProtectionOutput: [13, 9]))
    XCTAssertEqual(armWord(memory, 8), 0x1_0000_0021)
  }

  func testArmLibTesseraRoleFailsBeforeStagingWithoutSystemFrameworkProfile() {
    // The identical installable image without the system-framework profile
    // note is refused by the role check, which runs before validation and
    // staging: target memory stays byte-identical.
    var memory = [UInt8](repeating: 0xcc, count: 32_768)
    let original = memory
    var provider = ArmProvider()
    XCTAssertFalse(
      run(
        memory: &memory, provider: &provider, install: true,
        fileOverride: libTesseraShapedArmFile(profile: false), role: .libTessera))
    XCTAssertEqual(memory, original, "a failed role check stages nothing")
  }
}
