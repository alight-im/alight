import Foundation
import KCore
import XCTest

@testable import Tarboot
@testable import TarwinLoader

/// Whether tarboot and the kernel loader read one loader-record section the
/// same way: both refuse it, or both find the same nine tables.
func loaderRecordsAreReadAsTheKernelLoaderReadsThem(_ section: [UInt8]) -> Bool {
  section.withUnsafeBytes { bytes in
    let mine = Tarboot.inspectLoaderRecords(bytes, addressLimit: 4096)
    let loaders = TarwinLoader.inspectLoaderRecords(bytes, addressLimit: 4096)
    guard let mine, let loaders else { return mine == nil && loaders == nil }
    for index in 0...8 {
      guard let kind = Tarboot.LoaderTableKind(rawValue: index),
        let theirKind = TarwinLoader.LoaderTableKind(rawValue: index),
        mine[kind].bytes == loaders[theirKind].bytes, mine[kind].count == loaders[theirKind].count
      else { return false }
    }
    return true
  }
}

/// What an inspection read, in one comparable form.
typealias Reading = [Int]

private func flat(_ ranges: [Range<Int>?]) -> Reading {
  ranges.flatMap { range -> [Int] in
    guard let range else { return [-1, -1] }
    return [range.lowerBound, range.upperBound]
  }
}

private func ours(_ bytes: UnsafeRawBufferPointer, machine: UInt16) -> Reading? {
  guard
    let image = Tarboot.inspectLayout(
      bytes, target: machine, addressLimit: 1 << 40, finalized: false, requiresEntry: false,
      requiresLoaderRecords: false)
  else { return nil }
  let notes = image.notes
  return [Int(truncatingIfNeeded: image.entry)]
    + flat([
      image.programHeaders, image.loaderRecords, notes.buildID, notes.signature,
      notes.entitlements, notes.train, notes.target, notes.finalizer, notes.profile,
    ])
}

private func theirs(_ bytes: UnsafeRawBufferPointer, machine: UInt16) -> Reading? {
  guard
    let image = TarwinLoader.inspectLayout(
      bytes, target: machine, addressLimit: 1 << 40, finalized: false, requiresEntry: false,
      requiresLoaderRecords: false)
  else { return nil }
  let notes = image.notes
  return [Int(truncatingIfNeeded: image.entry)]
    + flat([
      image.programHeaders, image.loaderRecords, notes.buildID, notes.signature,
      notes.entitlements, notes.train, notes.target, notes.finalizer, notes.profile,
    ])
}

/// Whether tarboot and the kernel loader read one image the same way. An
/// image only tarboot refuses is a difference too: the caller excuses the
/// ones decision BO-033 explains.
func imageIsReadAsTheKernelLoaderReadsIt(_ image: [UInt8], machine: UInt16) -> Bool {
  image.withUnsafeBytes { ours($0, machine: machine) == theirs($0, machine: machine) }
}

/// tarboot inspects images and certificate chains with its own copy of the
/// kernel loader's checks (decisions BO-025, BO-085). These tests hold the
/// copy to the loader: over real images and every damaged variant of their
/// structure, tarboot accepts what the loader accepts and reads it the same
/// way. The one rule tarboot adds is BO-033's: it refuses at inspection an
/// image whose thread-local template or read-only-after-relocation header is
/// malformed, which the loader refuses later, when it reserves them.
final class LoaderParityTests: XCTestCase {
  private struct Source: ByteSource {
    let bytes: UnsafeRawBufferPointer
    func byteCount() -> UInt64 { UInt64(bytes.count) }
    func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  }

  private struct Name: ByteSource {
    let text: [UInt8]
    func byteCount() -> UInt64 { UInt64(text.count) }
    func byteAt(_ offset: UInt64) -> UInt8 { text[Int(offset)] }
  }

  private static let machines = [
    Tarboot.ElfMachine.aarch64, Tarboot.ElfMachine.x64, Tarboot.ElfMachine.rv64,
  ]

  /// The images of tarboot's signed boot set and the loader's own fixture
  /// with dispatch sets, each with the machine it is for.
  private func corpus() throws -> [(name: String, machine: UInt16, bytes: [UInt8])] {
    var images: [(String, [UInt8])] = []
    let root = try XCTUnwrap(Bundle.module.resourceURL)
    let archive = [UInt8](
      try Data(contentsOf: root.appendingPathComponent("SignedBootSet/BOOT.TIR")))
    archive.withUnsafeBytes { bytes in
      for name in ["kernel", "tessera.init", "devicekit.manager", "LibTessera"] {
        let member = findBootMember(Source(bytes: bytes), name: Name(text: Array(name.utf8)))
        if member.validArchive, member.found, member.compression == 0 {
          images.append((name, Array(bytes[Int(member.offset)..<Int(member.offset + member.stored)])))
        }
      }
    }
    // The loader's fixture, found from this file: both packages sit in one
    // folder of the repository.
    let fixture = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent(
        "tarwin-loader/tests/TarwinLoaderTests/Fixtures/dispatch-fields-aarch64.elf")
    if let data = try? Data(contentsOf: fixture) { images.append(("dispatch-fields", [UInt8](data))) }
    var result: [(String, UInt16, [UInt8])] = []
    for (name, bytes) in images {
      for machine in Self.machines
      where bytes.withUnsafeBytes({ ours($0, machine: machine) != nil }) {
        result.append((name, machine, bytes))
      }
    }
    return result
  }

  private func word(_ bytes: [UInt8], _ at: Int, _ width: Int) -> Int {
    guard at >= 0, at + width <= bytes.count else { return 0 }
    var value = 0
    for index in 0..<width { value |= Int(bytes[at + index]) << (8 * index) }
    return value
  }

  /// Whether a program header names a thread-local template or a
  /// read-only-after-relocation extent: what BO-033 has tarboot check early.
  private func hasEarlyCheckedHeader(_ bytes: [UInt8]) -> Bool {
    let table = word(bytes, 32, 8)
    let count = word(bytes, 56, 2)
    for index in 0..<count {
      let kind = word(bytes, table + index * 56, 4)
      if kind == 7 || kind == 0x6474_e552 { return true }
    }
    return false
  }

  /// The bytes that give an image its structure: the file header, the
  /// program and section headers, the section names, the notes and the
  /// loader records.
  private func structure(_ bytes: [UInt8], reading: Reading) -> [Int] {
    var offsets = Set(0..<min(64, bytes.count))
    func add(_ start: Int, _ count: Int) {
      guard start >= 0, count > 0, start < bytes.count else { return }
      for offset in start..<min(start + min(count, 2048), bytes.count) { offsets.insert(offset) }
    }
    let programs = word(bytes, 32, 8)
    let programCount = word(bytes, 56, 2)
    add(programs, programCount * 56)
    for index in 0..<programCount where word(bytes, programs + index * 56, 4) == 4 {
      add(word(bytes, programs + index * 56 + 8, 8), word(bytes, programs + index * 56 + 32, 8))
    }
    let sections = word(bytes, 40, 8)
    let sectionCount = word(bytes, 60, 2)
    add(sections, sectionCount * 64)
    let names = sections + word(bytes, 62, 2) * 64
    add(word(bytes, names + 24, 8), word(bytes, names + 32, 8))
    if reading[3] >= 0 { add(reading[3], reading[4] - reading[3]) }
    return offsets.sorted()
  }

  func testEveryDamagedImageIsReadAsTheKernelLoaderReadsIt() throws {
    let images = try corpus()
    try XCTSkipIf(images.isEmpty, "no image of the fixtures is inspectable")
    var accepted = 0
    var refused = 0
    for (name, machine, original) in images {
      let reading = try XCTUnwrap(original.withUnsafeBytes { ours($0, machine: machine) })
      XCTAssertEqual(
        original.withUnsafeBytes { theirs($0, machine: machine) }, reading, "\(name), undamaged")
      var image = original
      for offset in structure(original, reading: reading) {
        let byte = original[offset]
        for damaged in [byte ^ 1, byte ^ 0x80, byte == 0 ? 7 : 0, byte &+ 1] {
          image[offset] = damaged
          let (mine, loaders) = image.withUnsafeBytes {
            (ours($0, machine: machine), theirs($0, machine: machine))
          }
          if let mine {
            accepted += 1
            XCTAssertEqual(mine, loaders, "\(name): byte \(offset) = \(damaged)")
          } else {
            refused += 1
            if loaders != nil {
              XCTAssertTrue(
                hasEarlyCheckedHeader(image),
                "\(name): byte \(offset) = \(damaged) is refused by tarboot alone")
            }
          }
        }
        image[offset] = byte
      }
    }
    // The damage reached both outcomes, so agreement was tested on each.
    XCTAssertGreaterThan(accepted, 0)
    XCTAssertGreaterThan(refused, 0)
  }

  func testRuntimeEntriesAreTheKernelLoaders() {
    for identifier in UInt16.min...UInt16.max {
      XCTAssertEqual(
        Tarboot.knownRuntimeIdentifier(identifier), TarwinLoader.knownRuntimeIdentifier(identifier),
        "runtime entry \(identifier)")
    }
  }

  private func trainAdmissionOrdinal(_ result: Tarboot.LoaderTrainAdmissionResult) -> Int {
    switch result {
    case .admitted: return 0
    case .invalid: return 1
    case .deliveryUnitExpired: return 2
    case .builtForAnotherTrain: return 3
    }
  }

  private func trainAdmissionOrdinal(_ result: TarwinLoader.LoaderTrainAdmissionResult) -> Int {
    switch result {
    case .admitted: return 0
    case .invalid: return 1
    case .deliveryUnitExpired: return 2
    case .builtForAnotherTrain: return 3
    }
  }

  func testTrainsAndTrainNotesAreAdmittedAsTheKernelLoaderAdmitsThem() throws {
    var valid: [(Tarboot.LoaderTrainVersion, TarwinLoader.LoaderTrainVersion)] = []
    for year in UInt8(0)...101 {
      for month in UInt8(0)...13 {
        for week in UInt8(0)...6 {
          let mine = Tarboot.LoaderTrainVersion(year: year, month: month, week: week)
          let loaders = TarwinLoader.LoaderTrainVersion(year: year, month: month, week: week)
          XCTAssertEqual(mine == nil, loaders == nil, "train \(year).\(month).\(week)")
          if let mine, let loaders { valid.append((mine, loaders)) }
        }
      }
    }
    // Constructor parity above is exhaustive. For the note cross-product a
    // few trains at the ends and middle of the calendar exercise the same
    // comparisons without multiplying an already large parser matrix by every
    // valid week of a century.
    let chosen = [0, 1, valid.count / 2, valid.count - 2, valid.count - 1]
      .filter { $0 >= 0 && $0 < valid.count }
    let trains = chosen.map { valid[$0] }
    XCTAssertFalse(trains.isEmpty)
    for (name, machine, image) in try corpus() {
      let reading = try XCTUnwrap(image.withUnsafeBytes { ours($0, machine: machine) })
      guard reading[11] >= 0 else { continue }
      var note = Array(image[reading[11]..<reading[12]])
      for index in note.indices {
        let byte = note[index]
        for value in UInt8.min...UInt8.max {
          note[index] = value
          for profile in UInt8(0)...4 {
            for (mine, loaders) in trains {
              let (a, b) = note.withUnsafeBytes {
                (
                  Tarboot.trainNoteAdmission($0, profile: profile, current: mine),
                  TarwinLoader.trainNoteAdmission($0, profile: profile, current: loaders)
                )
              }
              if trainAdmissionOrdinal(a) != trainAdmissionOrdinal(b) {
                XCTFail("\(name): train note byte \(index) = \(value), profile \(profile)")
                return
              }
            }
          }
        }
        note[index] = byte
      }
    }
  }

  func testTargetNotesAreAdmittedAsTheKernelLoaderAdmitsThem() throws {
    for (name, machine, image) in try corpus() {
      let reading = try XCTUnwrap(image.withUnsafeBytes { ours($0, machine: machine) })
      guard reading[13] >= 0 else { continue }
      var trusted = [UInt8](repeating: 0, count: Tarboot.baselineCPUFeatureSetByteCount(machine))
      XCTAssertEqual(trusted.count, TarwinLoader.baselineCPUFeatureSetByteCount(machine))
      var theirTrusted = trusted
      let wrote = trusted.withUnsafeMutableBytes {
        Tarboot.writeBaselineCPUFeatureSet(machine, into: $0)
      }
      let theyWrote = theirTrusted.withUnsafeMutableBytes {
        TarwinLoader.writeBaselineCPUFeatureSet(machine, into: $0)
      }
      XCTAssertEqual(wrote, theyWrote)
      XCTAssertEqual(trusted, theirTrusted, "\(name): the baseline feature set")
      var note = Array(image[reading[13]..<reading[14]])
      let scales: [UInt8?] = [nil, 0, 1, 2, 4]
      for index in note.indices {
        let byte = note[index]
        for value in UInt8.min...UInt8.max {
          note[index] = value
          let agrees = note.withUnsafeBytes { target in
            trusted.withUnsafeBytes { features in
              guard
                Tarboot.targetFeatureSetIsSupported(
                  target, machine: machine, trustedFeatures: features)
                  == TarwinLoader.targetFeatureSetIsSupported(
                    target, machine: machine, trustedFeatures: features)
              else { return false }
              return scales.allSatisfy {
                Tarboot.targetSVecIsAdmitted(target, machine: machine, processVScale: $0)
                  == TarwinLoader.targetSVecIsAdmitted(target, machine: machine, processVScale: $0)
              }
            }
          }
          if !agrees {
            XCTFail("\(name): target note byte \(index) = \(value)")
            return
          }
        }
        note[index] = byte
      }
    }
  }

  // MARK: Signatures and certificates

  private func oursOf(envelope bytes: UnsafeRawBufferPointer, _ descriptor: Range<Int>) -> Reading? {
    guard let envelope = Tarboot.HybridEnvelope(bytes, descriptor: descriptor) else { return nil }
    var reading = flat([envelope.chain, envelope.ed25519, envelope.mldsa65])
    if let chain = Tarboot.CertificateChainJSON(.init(rebasing: bytes[envelope.chain])) {
      reading += flat([
        chain.ed25519Certificates, chain.mldsa65Certificates, chain.ed25519Leaf,
        chain.ed25519Root, chain.mldsa65Leaf, chain.mldsa65Root,
      ])
    }
    return reading
  }

  private func theirsOf(envelope bytes: UnsafeRawBufferPointer, _ descriptor: Range<Int>) -> Reading?
  {
    guard let envelope = TarwinLoader.HybridEnvelope(bytes, descriptor: descriptor) else {
      return nil
    }
    var reading = flat([envelope.chain, envelope.ed25519, envelope.mldsa65])
    if let chain = TarwinLoader.CertificateChainJSON(.init(rebasing: bytes[envelope.chain])) {
      reading += flat([
        chain.ed25519Certificates, chain.mldsa65Certificates, chain.ed25519Leaf,
        chain.ed25519Root, chain.mldsa65Leaf, chain.mldsa65Root,
      ])
    }
    return reading
  }

  private func oursOf(certificate bytes: UnsafeRawBufferPointer) -> [Int64]? {
    guard let c = Tarboot.X509Certificate(bytes) else { return nil }
    var reading = flat([
      c.tbs, c.serial, c.signatureAlgorithm, c.signature, c.issuer, c.subject, c.notBefore,
      c.notAfter, c.publicKeyAlgorithm, c.publicKey, c.extensions,
    ]).map(Int64.init)
    reading += [Int64(c.notBeforeTag), Int64(c.notAfterTag)]
    if let validity = Tarboot.x509Validity(bytes, certificate: c) {
      reading += [validity.notBefore, validity.notAfter]
    }
    return reading
  }

  private func theirsOf(certificate bytes: UnsafeRawBufferPointer) -> [Int64]? {
    guard let c = TarwinLoader.X509Certificate(bytes) else { return nil }
    var reading = flat([
      c.tbs, c.serial, c.signatureAlgorithm, c.signature, c.issuer, c.subject, c.notBefore,
      c.notAfter, c.publicKeyAlgorithm, c.publicKey, c.extensions,
    ]).map(Int64.init)
    reading += [Int64(c.notBeforeTag), Int64(c.notAfterTag)]
    if let validity = TarwinLoader.x509Validity(bytes, certificate: c) {
      reading += [validity.notBefore, validity.notAfter]
    }
    return reading
  }

  /// The certificates of an image's chain, decoded.
  private func certificates(_ image: [UInt8], descriptor: Range<Int>) -> [[UInt8]] {
    image.withUnsafeBytes { bytes -> [[UInt8]] in
      guard let envelope = Tarboot.HybridEnvelope(bytes, descriptor: descriptor) else { return [] }
      let text = UnsafeRawBufferPointer(rebasing: bytes[envelope.chain])
      guard let chain = Tarboot.CertificateChainJSON(text) else { return [] }
      var decoded: [[UInt8]] = []
      for algorithm in [Tarboot.CertificateChainAlgorithm.ed25519, .mldsa65] {
        var cursor = chain.certificates(in: text, algorithm: algorithm)
        while let range = cursor.next() {
          var der = [UInt8](repeating: 0, count: range.count)
          let count = der.withUnsafeMutableBytes {
            Tarboot.decodeCanonicalBase64(text, range: range, into: $0)
          }
          if let count { decoded.append(Array(der[..<count])) }
        }
      }
      return decoded
    }
  }

  func testDamagedSignaturesAndCertificatesAreReadAsTheKernelLoaderReadsThem() throws {
    var envelopes = 0
    var parsed = 0
    for (name, machine, original) in try corpus() {
      let reading = try XCTUnwrap(original.withUnsafeBytes { ours($0, machine: machine) })
      guard reading[7] >= 0 else { continue }
      let descriptor = reading[7]..<reading[8]
      envelopes += 1
      var image = original
      for offset in descriptor {
        let byte = original[offset]
        for damaged in [byte ^ 1, byte ^ 0x20, byte == 0 ? 0x5d : 0] {
          image[offset] = damaged
          let (mine, loaders) = image.withUnsafeBytes {
            (oursOf(envelope: $0, descriptor), theirsOf(envelope: $0, descriptor))
          }
          if mine != loaders {
            XCTFail("\(name): signature byte \(offset - descriptor.lowerBound) = \(damaged)")
            return
          }
        }
        image[offset] = byte
      }
      for certificate in certificates(original, descriptor: descriptor) {
        var der = certificate
        XCTAssertNotNil(der.withUnsafeBytes { oursOf(certificate: $0) }, "\(name): a certificate")
        for offset in der.indices {
          let byte = der[offset]
          for damaged in [byte ^ 1, byte ^ 0x80, byte &+ 1] {
            der[offset] = damaged
            let (mine, loaders) = der.withUnsafeBytes {
              (oursOf(certificate: $0), theirsOf(certificate: $0))
            }
            if mine != nil { parsed += 1 }
            if mine != loaders {
              XCTFail("\(name): certificate byte \(offset) = \(damaged)")
              return
            }
          }
          der[offset] = byte
        }
      }
    }
    try XCTSkipIf(envelopes == 0, "no image of the fixtures is signed")
    XCTAssertGreaterThan(parsed, 0)
  }
}
