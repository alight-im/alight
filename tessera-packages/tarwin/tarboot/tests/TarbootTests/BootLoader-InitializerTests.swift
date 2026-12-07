import XCTest

@testable import Tarboot
@testable import TarwinLoader

private func putInitializerLE(_ value: UInt64, at: Int, width: Int, into bytes: inout [UInt8]) {
  for index in 0..<width { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (8 * index)) }
}

/// Extend `kernelImageFixture`'s x64 image with one valid version-one
/// `.tirinit` section and one tagged local function entry. Returns the file
/// offset of the initializer section. The layout stays inside the existing
/// first executable page, so the measured kernel geometry of the fixture is
/// unchanged.
@discardableResult
func addValidInitializerSection(to bytes: inout [UInt8]) -> Int {
  // The RX program header covers enough bytes for entry 0x10 and its five
  // byte tag/landing-pad prologue.
  putInitializerLE(0x20, at: 64 + 32, width: 8, into: &bytes)
  putInitializerLE(0x20, at: 64 + 40, width: 8, into: &bytes)
  // x64 tagged local entry: mov eax, 7; endbr64 at entry 0x10.
  bytes[0x100b] = 0xb8
  for index in 0..<4 { bytes[0x100c + index] = UInt8(7 >> (8 * index)) }
  bytes[0x1010..<0x1014] = [0xf3, 0x0f, 0x1e, 0xfa]

  // Add a fourth section named `.tirinit` after the existing `.tirload` name.
  let names = Array("\0.tirload\0.tirinit\0".utf8)
  bytes[0x4300..<(0x4300 + names.count)] = names[...]
  putInitializerLE(4, at: 60, width: 2, into: &bytes)
  putInitializerLE(UInt64(names.count), at: 0x4000 + 64 + 32, width: 8, into: &bytes)
  let section = 0x4000 + 3 * 64
  putInitializerLE(10, at: section, width: 4, into: &bytes)  // `.tirinit`
  putInitializerLE(1, at: section + 4, width: 4, into: &bytes)  // SHT_PROGBITS
  putInitializerLE(0x4600, at: section + 24, width: 8, into: &bytes)
  putInitializerLE(36, at: section + 32, width: 8, into: &bytes)

  let table = 0x4600
  bytes[table..<(table + 4)] = Array("TINI".utf8)[...]
  putInitializerLE(1, at: table + 4, width: 2, into: &bytes)
  putInitializerLE(1, at: table + 8, width: 4, into: &bytes)
  putInitializerLE(0x10, at: table + 16, width: 8, into: &bytes)
  putInitializerLE(7, at: table + 24, width: 4, into: &bytes)
  putInitializerLE(1, at: table + 28, width: 2, into: &bytes)
  putInitializerLE(1, at: table + 32, width: 4, into: &bytes)
  return table
}

func imageWithValidInitializerSection() -> [UInt8] {
  var image = kernelImageFixture(profile: [1, 0], machine: Tarboot.ElfMachine.x64)
  _ = addValidInitializerSection(to: &image)
  return image
}

/// The small machine-generic ELF fixture with `.tirdeps` renamed to a valid
/// `.tirinit` section. Entry 0x4180 is inside its existing executable segment
/// and beyond the program-header bytes, so each architecture's landing-pad
/// encoding can be written without disturbing the container headers.
private func initializerFixture(machine: UInt16) -> [UInt8] {
  var image = ImageFixture(machine, finalizer: false)
  image.addSections()
  // The generic fixture's executable file extent ends at 0x120. Entry
  // 0x4180 is real file-backed code for this test, not merely reservation
  // bytes, so extend that extent across its tagged landing pad.
  image.put(0x200, at: 96, width: 8)
  image.bytes[1364..<1372] = Array(".tirinit".utf8)[...]
  if image.bytes.count < 1556 {
    image.bytes.append(contentsOf: repeatElement(0, count: 1556 - image.bytes.count))
  }
  putInitializerLE(36, at: 1248, width: 8, into: &image.bytes)

  // The tagged local entry at virtual 0x4180 has file offset 0x180 in this
  // fixture's first load segment. x64 has a five-byte mov-immediate prologue;
  // aarch64 and rv64 have only the four-byte type tag before the landing pad.
  image.bytes[0x17b] = 0xb8
  for index in 0..<4 { image.bytes[0x17c + index] = UInt8(7 >> (8 * index)) }
  let pad: UInt32
  switch machine {
  case Tarboot.ElfMachine.x64: pad = 0xfa1e_0ff3
  case Tarboot.ElfMachine.aarch64: pad = 0xd503_245f
  case Tarboot.ElfMachine.rv64: pad = 7 << 12 | 0x17
  default: preconditionFailure("test fixture machine")
  }
  for index in 0..<4 { image.bytes[0x180 + index] = UInt8(truncatingIfNeeded: pad >> (8 * index)) }

  let table = 1520
  image.bytes[table..<(table + 4)] = Array("TINI".utf8)[...]
  putInitializerLE(1, at: table + 4, width: 2, into: &image.bytes)
  putInitializerLE(1, at: table + 8, width: 4, into: &image.bytes)
  putInitializerLE(0x4180, at: table + 16, width: 8, into: &image.bytes)
  putInitializerLE(7, at: table + 24, width: 4, into: &image.bytes)
  putInitializerLE(1, at: table + 28, width: 2, into: &image.bytes)
  putInitializerLE(1, at: table + 32, width: 4, into: &image.bytes)
  return image.bytes
}

final class BootImageInitializerTests: XCTestCase {
  private func initializerEvidence(
    _ bytes: [UInt8], machine: UInt16 = Tarboot.ElfMachine.x64
  ) -> (Int?, Tarboot.BootImageInitializerRefusal?) {
    bytes.withUnsafeBytes { file in
      guard let image = Tarboot.inspectELF(
        file, target: machine, addressLimit: 0x10000,
        finalized: false, requiresEntry: false, requiresLoaderRecords: false)
      else { return (nil, nil) }
      var refusal: Tarboot.BootImageInitializerRefusal?
      let count = Tarboot.bootImageInitializerCount(
        image, file: file, machine: machine, refusal: &refusal)
      return (count, refusal)
    }
  }

  private func initializerCount(
    _ bytes: [UInt8], machine: UInt16 = Tarboot.ElfMachine.x64
  ) -> Int? {
    initializerEvidence(bytes, machine: machine).0
  }

  func testAbsentInitializerSectionIsEmptyAndValidSectionHasItsCount() throws {
    let plain = kernelImageFixture(profile: [1, 0], machine: Tarboot.ElfMachine.x64)
    XCTAssertEqual(try XCTUnwrap(initializerCount(plain)), 0)
    XCTAssertEqual(try XCTUnwrap(initializerCount(imageWithValidInitializerSection())), 1)
  }

  func testMalformedInitializerEvidenceIsRefused() {
    let table = 0x4600
    for (offset, value, expected): (Int, UInt8, Tarboot.BootImageInitializerRefusal) in [
      (table, 0x55, .malformedHeader),
      (table + 4, 0, .malformedHeader),
      (table + 8, 0, .emptyRecordCount),
      (table + 12, 1, .malformedHeader),
      (table + 16, 0x11, .invalidEntryPoint),
      (table + 24, 0, .zeroTypeTag),
      (table + 30, 1, .nonzeroReservedRecordField),
    ] {
      var damaged = imageWithValidInitializerSection()
      damaged[offset] = value
      let evidence = initializerEvidence(damaged)
      XCTAssertNil(evidence.0, "offset \(offset)")
      XCTAssertEqual(evidence.1, expected, "offset \(offset)")
    }
  }

  func testKernelProfileRefusesInitializersRatherThanIgnoringTheirMeaning() throws {
    func installEvidence(_ bytes: [UInt8]) -> (UInt64?, Tarboot.KernelImageInstallationRefusal?) {
      bytes.withUnsafeBytes { file in
        guard let image = Tarboot.inspectELF(
          file, target: Tarboot.ElfMachine.x64, addressLimit: 0x10000,
          finalized: false, requiresEntry: true, requiresLoaderRecords: true)
        else { return (nil, nil) }
        var memory = [UInt8](repeating: 0xa5, count: 0x3000)
        return memory.withUnsafeMutableBytes { reservation in
          var refusal: Tarboot.KernelImageInstallationRefusal?
          let entry = Tarboot.installKernelImageAdmission(
            image, file: file, memory: reservation,
            virtualBase: 0xffff_8000_0000_0000, physicalBase: 0x4000_0000,
            refusal: &refusal)
          return (entry, refusal)
        }
      }
    }

    let kernel = kernelImageFixture()
    let accepted = installEvidence(kernel)
    XCTAssertEqual(accepted.0, 0x4000_0002)
    XCTAssertNil(accepted.1)

    var withInitializers = kernel
    let table = addValidInitializerSection(to: &withInitializers)
    let refused = installEvidence(withInitializers)
    XCTAssertNil(refused.0)
    XCTAssertEqual(refused.1, .forbiddenInitializers)

    withInitializers[table + 24] = 0
    let malformed = installEvidence(withInitializers)
    XCTAssertNil(malformed.0)
    XCTAssertEqual(malformed.1, .malformedInitializers(.zeroTypeTag))
  }

  func testTaggedLocalInitializerEntriesAreValidatedOnEveryBootArchitecture() {
    for machine in [Tarboot.ElfMachine.x64, Tarboot.ElfMachine.aarch64, Tarboot.ElfMachine.rv64] {
      let image = initializerFixture(machine: machine)
      XCTAssertEqual(initializerCount(image, machine: machine), 1, "machine \(machine)")
      var damaged = image
      damaged[0x180] ^= 1
      let evidence = initializerEvidence(damaged, machine: machine)
      XCTAssertNil(evidence.0, "machine \(machine)")
      XCTAssertEqual(evidence.1, .invalidEntryPoint, "machine \(machine)")

      let loaderAgrees = damaged.withUnsafeBytes { file -> Bool in
        guard let image = TarwinLoader.inspectELF(
          file, target: machine, addressLimit: 0x10000,
          finalized: false, requiresEntry: false, requiresLoaderRecords: false)
        else { return false }
        return TarwinLoader.inspectImageInitializers(
          image, file: file, machine: machine, context: .processMainThread) == nil
      }
      XCTAssertTrue(loaderAgrees, "machine \(machine)")
    }
  }

  func testInitializerCountAndFunctionIndexEvidenceIsExact() {
    let table = 0x4600
    var shortSection = imageWithValidInitializerSection()
    putInitializerLE(35, at: 0x4000 + 3 * 64 + 32, width: 8, into: &shortSection)
    XCTAssertEqual(initializerEvidence(shortSection).1, .recordCountMismatch)

    var wrongCount = imageWithValidInitializerSection()
    putInitializerLE(2, at: table + 8, width: 4, into: &wrongCount)
    XCTAssertEqual(initializerEvidence(wrongCount).1, .recordCountMismatch)

    var wrongIndex = imageWithValidInitializerSection()
    putInitializerLE(1 << 28, at: table + 16 + 16, width: 4, into: &wrongIndex)
    XCTAssertNil(initializerEvidence(wrongIndex).0)
    XCTAssertEqual(initializerEvidence(wrongIndex).1, .invalidFunctionIndex)
  }

  func testInitializerOrderIsExactEvidenceNotSortedInput() throws {
    var image = imageWithValidInitializerSection()
    let table = 0x4600
    // Grow the section to two records, both canonical when the second has a
    // larger function index at the same priority.
    putInitializerLE(56, at: 0x4000 + 3 * 64 + 32, width: 8, into: &image)
    putInitializerLE(2, at: table + 8, width: 4, into: &image)
    for index in 0..<20 { image[table + 36 + index] = image[table + 16 + index] }
    putInitializerLE(2, at: table + 36 + 16, width: 4, into: &image)
    XCTAssertEqual(try XCTUnwrap(initializerCount(image)), 2)
    // Swapping the function indexes makes the equal-priority order descend;
    // tarboot must refuse rather than sort or skip the malformed sequence.
    putInitializerLE(2, at: table + 16 + 16, width: 4, into: &image)
    putInitializerLE(1, at: table + 36 + 16, width: 4, into: &image)
    XCTAssertNil(initializerCount(image))
    XCTAssertEqual(initializerEvidence(image).1, .unorderedRecords)
  }

  func testInitializerValidationScalesLinearlyAtBootTableScale() throws {
    var image = imageWithValidInitializerSection()
    let table = 0x4600
    let count = 4096
    let bytes = 16 + count * 20
    if image.count < table + bytes {
      image.append(contentsOf: repeatElement(0, count: table + bytes - image.count))
    }
    putInitializerLE(UInt64(bytes), at: 0x4000 + 3 * 64 + 32, width: 8, into: &image)
    putInitializerLE(UInt64(count), at: table + 8, width: 4, into: &image)
    for index in 0..<count {
      let record = table + 16 + index * 20
      putInitializerLE(0x10, at: record, width: 8, into: &image)
      putInitializerLE(7, at: record + 8, width: 4, into: &image)
      putInitializerLE(1, at: record + 12, width: 2, into: &image)
      putInitializerLE(UInt64(index), at: record + 16, width: 4, into: &image)
    }

    let clock = ContinuousClock()
    var validated: Int?
    let elapsed = clock.measure {
      validated = initializerCount(image)
    }
    print("bootImageInitializerCount: \(validated ?? -1) records in \(elapsed)")
    XCTAssertEqual(validated, count)

    // Equal priority with a repeated final function index is not canonical.
    putInitializerLE(UInt64(count - 2), at: table + 16 + (count - 1) * 20 + 16, width: 4, into: &image)
    XCTAssertNil(initializerCount(image))
    XCTAssertEqual(initializerEvidence(image).1, .unorderedRecords)
  }

  func testInitializerValidationAgreesWithTheKernelLoader() throws {
    let original = imageWithValidInitializerSection()
    var image = original
    var compared = 0
    for offset in 0x4600..<(0x4600 + 36) {
      let byte = original[offset]
      for damaged in [byte ^ 1, byte ^ 0x80, byte == 0 ? 3 : 0] {
        image[offset] = damaged
        let agreement = image.withUnsafeBytes { file -> Bool in
          let mine = Tarboot.inspectELF(
            file, target: Tarboot.ElfMachine.x64, addressLimit: 0x10000,
            finalized: false, requiresEntry: true, requiresLoaderRecords: true).flatMap {
              var refusal: Tarboot.BootImageInitializerRefusal?
              return Tarboot.bootImageInitializerCount(
                $0, file: file, machine: Tarboot.ElfMachine.x64, refusal: &refusal)
            }
          let theirs = TarwinLoader.inspectELF(
            file, target: TarwinLoader.ElfMachine.x64, addressLimit: 0x10000,
            finalized: false, requiresEntry: true, requiresLoaderRecords: true).flatMap {
              TarwinLoader.inspectImageInitializers(
                $0, file: file, machine: TarwinLoader.ElfMachine.x64,
                context: .processMainThread)?.count
            }
          return mine == theirs
        }
        XCTAssertTrue(agreement, "byte \(offset - 0x4600) = \(damaged)")
        compared += 1
      }
      image[offset] = byte
    }
    XCTAssertEqual(compared, 108)
  }
}
