#if canImport(CryptoKit)
  import CryptoKit
#endif
import Foundation
import TarwinBoot
import TarwinLoader
import XCTest

@testable import TarwinW0Verify

final class Stage1Tests: XCTestCase {
  func testFirmwareMeasurementLimitsAndExactRanges() throws {
    let limit = 1 << 20
    var archive = Data(repeating: 0x41, count: limit)
    func digest(_ range: Range<Int>) throws -> Data {
      let result = try archive.withUnsafeBytes { bytes in
        try XCTUnwrap(firmwareMeasurementSHA256(.init(rebasing: bytes[range])))
      }
      return withUnsafeBytes(of: result) { Data($0) }
    }
    let full = try digest(0..<limit)
    let end = try digest(limit - 1..<limit)
    XCTAssertEqual(full, Data(SHA256.hash(data: archive)))
    XCTAssertEqual(end, Data(SHA256.hash(data: archive.suffix(1))))
    archive[0] ^= 1
    XCTAssertNotEqual(try digest(0..<limit), full)
    XCTAssertEqual(try digest(limit - 1..<limit), end)
    archive.append(0)
    XCTAssertEqual(try digest(0..<archive.count), Data(SHA256.hash(data: archive)))
    XCTAssertNil(firmwareMeasurementSHA256(.init(start: nil, count: 0)))
    XCTAssertNil(firmwareMeasurementSHA256(
      .init(start: UnsafeRawPointer(bitPattern: UInt.max - 3), count: 8)))
  }

  func testBankDigestAgainstSystemSHA256() {
    var old = InlineArray<32, UInt8>(repeating: 0)
    var event = InlineArray<32, UInt8>(repeating: 0)
    for i in 0..<32 {
      old[i] = UInt8(i)
      event[i] = UInt8(63 - i)
    }
    let expected = SHA256.hash(
      data: withUnsafeBytes(of: old) { Data($0) } + withUnsafeBytes(of: event) { Data($0) })
    XCTAssertEqual(
      withUnsafeBytes(of: replaySHA256PCR(previous: old, event: event)) { Data($0) }, Data(expected)
    )
    for length in [0, 1, 55, 56, 63, 64, 65, 111, 119, 120, 127, 128, 16385] {
      let bytes = Data((0..<length).map { UInt8(truncatingIfNeeded: $0) })
      let result = bytes.withUnsafeBytes(measurementDigest)
      XCTAssertEqual(withUnsafeBytes(of: result) { Data($0) }, Data(SHA256.hash(data: bytes)))
    }
  }
  func testPlatformAssemblerAndWriter() throws {
    let base = try XCTUnwrap(Bundle.module.resourceURL).appendingPathComponent("InteropW1")
    func read(_ name: String) throws -> Data {
      try Data(contentsOf: base.appendingPathComponent(name))
    }
    let archive = try read("TEST-ONLY.TIR")
    let config = Data(#"{"flags":["debug"],"securityVersion":1,"slot":"A"}"#.utf8)
    let sidecar = try read("TEST-ONLY.SIG")
    let boot = try read("test-boot.pub")
    let system = try read("test-only.pub")
    let symbol = Data("_RIDL110LibTessera17tessera_test_openF_vea5d84f932ca1647".utf8)
    let uuid = withUnsafeBytes(of: UUID(uuidString: "ea5d84f9-32ca-1647-888d-f1c1d07d950f")!.uuid) {
      Data($0)
    }
    let textHash = Data(SHA256.hash(data: Data("function tessera_test_open() -> U32\n".utf8)))
    var hashes = [BlakeCv](
      repeating: .init(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0), count: 54)
    var poly = [Int32](repeating: 0, count: 2048)
    var msg = [UInt8](repeating: 0, count: 1024)
    var a = archive
    var s = sidecar
    var enrollment = boot
    var userKey = system
    var id = uuid
    var name = symbol
    var digest = textHash
    var type: UInt32 = 0x5e57_0002
    var entry: UInt32 = 0x5e57_0001
    let policy = W0Policy(
      machine: 183, baselineSupported: true, trustedUTC: 1_795_238_964,
      train: (26, 11, 1), tir: (26, 11, 2), addressLimit: 1 << 32, securityFloor: 1, slot: 0,
      debugEmulator: true)
    func validate(publicContract: Bool = false) -> Bool {
      a.withUnsafeBytes { ar in
        s.withUnsafeBytes { sig in
          enrollment.withUnsafeBytes { e in
            userKey.withUnsafeBytes { k in
              id.withUnsafeBytes { u in
                name.withUnsafeBytes { n in
                  digest.withUnsafeBytes { d in
                    hashes.withUnsafeMutableBufferPointer { h in
                      poly.withUnsafeMutableBufferPointer { w in
                        msg.withUnsafeMutableBytes { m in
                          let contract = EarlyRIDLContract(
                            uuid: u, symbol: n, textSHA256: d, typeTag: type)
                          if publicContract {
                            return withChainWork { cw in
                              authorizeQEMUStage1(
                                archive: ar, signature: sig, enrollment: e, systemEnrollment: k,
                                policy: policy, contract: contract, hashes: h, polynomials: w,
                                message: m, chainWork: cw) != nil
                            }
                          }
                          guard
                            let r = withChainWork({ cw in
                              verifyStage1(
                                archive: ar, signature: sig, enrollment: e,
                                systemEnrollment: k, policy: policy, initEntryTag: entry,
                                contract: contract,
                                hashes: h, polynomials: w, message: m, chainWork: cw)
                            })
                          else { return false }
                          XCTAssertEqual(
                            r.process.bytes.baseAddress,
                            ar.baseAddress! + r.process.range.lowerBound)
                          XCTAssertEqual(
                            r.library.bytes.baseAddress,
                            ar.baseAddress! + r.library.range.lowerBound)
                          XCTAssertFalse(r.process.range.overlaps(r.library.range))
                          XCTAssertEqual(r.process.layout.code, 0x4000..<0x4020)
                          XCTAssertEqual(r.library.layout.code, 0x4000..<0x401c)
                          XCTAssertEqual(r.binding.entryRVA, 0x4010)
                          XCTAssertEqual(r.binding.slotRVA, 0x8010)
                          XCTAssertEqual(r.binding.typeTag, 0x5e57_0002)
                          checkPlacement(r)
                          XCTAssertEqual(
                            withUnsafeBytes(of: r.archiveSHA256) { Data($0) },
                            Data(SHA256.hash(data: archive)))
                          XCTAssertEqual(
                            withUnsafeBytes(of: r.configurationSHA256) { Data($0) },
                            Data(SHA256.hash(data: config)))
                          XCTAssertEqual(
                            Data(SHA256.hash(data: Data(r.process.bytes))),
                            withUnsafeBytes(of: r.initSHA256) { Data($0) })

                          let archiveDigest = withUnsafeBytes(of: r.archiveSHA256) { Array($0) }
                          let configurationDigest = withUnsafeBytes(of: r.configurationSHA256) {
                            Array($0)
                          }
                          let log = w1MeasurementLog(
                            archiveDigest: archiveDigest, configurationDigest: configurationDigest)
                          let verified = log.withUnsafeBytes { bytes in
                            r.verifyFirmwareMeasurements(
                              log: bytes, readPCR: w1LivePCRReader(for: log))
                          }
                          guard case .success(let evidence) = verified else {
                            XCTFail("the exact ordered firmware measurements verify")
                            return false
                          }
                          XCTAssertFalse(evidence.developerMode)

                          // The public pre-entry measurement returns opaque
                          // proof for this archive; the initial-entry gate
                          // cannot be satisfied by copying a digest.
                          var entryLog = log + [UInt8](repeating: 0, count: 128)
                          var entryState = MeasurementLog(used: UInt64(log.count), stopped: false)
                          var entryPort = W1EmulatedTPM(pcr10: evidence.pcr10BeforeInit)
                          let entryProof = entryLog.withUnsafeMutableBytes { buffer in
                            r.measureInitForEntry(
                              evidence: evidence, port: &entryPort, state: &entryState,
                              log: buffer)
                          }
                          XCTAssertNotNil(entryProof)
                          XCTAssertFalse(entryState.stopped)

                          var wrongConfiguration = configurationDigest
                          wrongConfiguration[0] ^= 1
                          let wrongConfigurationLog = w1MeasurementLog(
                            archiveDigest: archiveDigest, configurationDigest: wrongConfiguration)
                          let configurationResult = wrongConfigurationLog.withUnsafeBytes { bytes in
                            r.verifyFirmwareMeasurements(
                              log: bytes, readPCR: w1LivePCRReader(for: wrongConfigurationLog))
                          }
                          guard case .failure(.configurationDigestMismatch) = configurationResult
                          else {
                            XCTFail("a substituted boot configuration measurement is exact evidence")
                            return false
                          }

                          var wrongArchive = archiveDigest
                          wrongArchive[0] ^= 1
                          let wrongArchiveLog = w1MeasurementLog(
                            archiveDigest: wrongArchive, configurationDigest: configurationDigest)
                          let archiveResult = wrongArchiveLog.withUnsafeBytes { bytes in
                            r.verifyFirmwareMeasurements(
                              log: bytes, readPCR: w1LivePCRReader(for: wrongArchiveLog))
                          }
                          guard case .failure(.archiveDigestMismatch) = archiveResult else {
                            XCTFail("a substituted boot archive measurement is exact evidence")
                            return false
                          }

                          let machineResult = log.withUnsafeBytes { bytes in
                            r.verifyFirmwareMeasurements(
                              log: bytes, readPCR: w1LivePCRReader(for: log, wrongIndex: 9))
                          }
                          guard case .failure(.pcrMismatch(index: 9)) = machineResult else {
                            XCTFail("a disagreeing live PCR is machine evidence")
                            return false
                          }
                          return true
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
    }
    XCTAssertTrue(validate())
    XCTAssertFalse(validate(publicContract: true))
    id[0] ^= 1
    XCTAssertFalse(validate())
    id = uuid
    name[8] ^= 1
    XCTAssertFalse(validate())
    name = symbol
    digest[0] ^= 1
    XCTAssertFalse(validate())
    digest = textHash
    type += 1
    XCTAssertFalse(validate())
    type -= 1
    entry += 1
    XCTAssertFalse(validate())
    entry -= 1
    userKey = boot
    XCTAssertFalse(validate())
    userKey = system
    enrollment = system
    XCTAssertFalse(validate())
    enrollment = boot
    s[sidecar.count - 1] ^= 1
    XCTAssertFalse(validate())
    s = sidecar
    let configRange = try XCTUnwrap(a.range(of: config))
    a[configRange.lowerBound] ^= 1
    XCTAssertFalse(validate())
    a = archive
    a[24] ^= 1
    XCTAssertFalse(validate())
    a = archive

    // Re-create two separately signed negative archives. The directory digest
    // and detached envelope are valid; only the selected native signature fails.
    let index = Int(
      archive.withUnsafeBytes {
        UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: 16, as: UInt64.self))
      })
    for (member, side, delta) in [("tessera.init", "init", 0), ("LibTessera", "lib", 64)] {
      var pos = index
      for _ in 0..<4 {
        let n = Int(a[pos])
        pos += 1
        let found = String(decoding: a[pos..<pos + n], as: UTF8.self) == member
        pos += n
        if found {
          func le(_ p: Int) -> Int {
            Int(
              a.withUnsafeBytes {
                UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: p, as: UInt64.self))
              })
          }
          let start = le(pos)
          let len = le(pos + 8)
          let file = start..<start + len
          let header = try XCTUnwrap(a.range(of: Data("TSG1".utf8), options: .backwards, in: file))
            .lowerBound
          let chain = Int(
            a.withUnsafeBytes {
              UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: header + 4, as: UInt32.self))
            })
          a[header + 8 + chain + delta] ^= 1
          let root = try XCTUnwrap(
            a.withUnsafeBytes { raw in
              hashes.withUnsafeMutableBufferPointer {
                bootSetDigest(.init(rebasing: raw[file]), scratch: $0)
              }
            })
          let digest = [root.w0, root.w1, root.w2, root.w3, root.w4, root.w5, root.w6, root.w7]
            .flatMap {
              withUnsafeBytes(of: $0.littleEndian) { Array($0) }
            }
          a.replaceSubrange(pos + 25..<pos + 57, with: digest)
          break
        }
        pos += 57
      }
      s = try read("bad-" + side + ".SIG")
      let expectedArchive =
        side == "init"
        ? "2ba3405c719439df91e5dec74c10d56421fe3eb09c6e80053956a11e2af78652"
        : "1aa0c0ab40f0f425350855ad34efd4798f9027a4d9ae64e9f37f79561f5dedd1"
      XCTAssertEqual(
        SHA256.hash(data: a).map { String(format: "%02x", $0) }.joined(), expectedArchive)
      XCTAssertFalse(validate())
      a = archive
      s = sidecar
    }
  }

  func testFirmwareMeasurementsVerifyExactDigestsAndLivePCRs() {
    func inline(_ byte: UInt8) -> InlineArray<32, UInt8> {
      InlineArray<32, UInt8>(repeating: byte)
    }
    func bytes(_ value: borrowing InlineArray<32, UInt8>) -> [UInt8] {
      withUnsafeBytes(of: value) { Array($0) }
    }
    let archiveDigest = inline(1)
    let configurationDigest = inline(2)
    let log = w1MeasurementLog(
      archiveDigest: bytes(archiveDigest), configurationDigest: bytes(configurationDigest))
    func verify(
      _ bytes: [UInt8], archive: InlineArray<32, UInt8>, configuration: InlineArray<32, UInt8>,
      reader: ((UInt8) -> InlineArray<32, UInt8>?)? = nil
    ) -> Result<W1FirmwareMeasurementEvidence, W1FirmwareMeasurementFailure> {
      bytes.withUnsafeBytes { logBytes in
        verifyW1FirmwareMeasurements(
          log: logBytes, archiveSHA256: archive, configurationSHA256: configuration,
          readPCR: reader ?? w1LivePCRReader(for: bytes))
      }
    }
    guard case .success(let evidence) = verify(
      log, archive: archiveDigest, configuration: configurationDigest)
    else {
      XCTFail("the exact ordered firmware measurements verify")
      return
    }
    XCTAssertFalse(evidence.developerMode)

    var wrongArchive = archiveDigest
    wrongArchive[0] ^= 1
    guard case .failure(.archiveDigestMismatch) = verify(
      log, archive: wrongArchive, configuration: configurationDigest)
    else {
      XCTFail("a substituted boot archive measurement is exact evidence")
      return
    }
    var wrongConfiguration = configurationDigest
    wrongConfiguration[0] ^= 1
    guard case .failure(.configurationDigestMismatch) = verify(
      log, archive: archiveDigest, configuration: wrongConfiguration)
    else {
      XCTFail("a substituted boot configuration measurement is exact evidence")
      return
    }
    guard case .failure(.pcrMismatch(index: 9)) = verify(
      log, archive: archiveDigest, configuration: configurationDigest,
      reader: w1LivePCRReader(for: log, wrongIndex: 9))
    else {
      XCTFail("a disagreeing live PCR is machine evidence")
      return
    }

    let developerDigest = withUnsafeBytes(of: developerModeMeasurementDigest()!) { Array($0) }
    let separated = w1SpecHeader()
      + w1MeasurementEvent(8, "Tarwin boot set", digest: bytes(archiveDigest))
      + w1MeasurementEvent(9, "Tarwin boot configuration", digest: bytes(configurationDigest))
      + w1MeasurementEvent(5, "firmware", digest: [UInt8](repeating: 9, count: 32))
      + w1MeasurementEvent(9, "Tarwin developer mode", digest: developerDigest)
    guard case .failure(.developerModeMeasurementMalformed) = verify(
      separated, archive: archiveDigest, configuration: configurationDigest,
      reader: w1LivePCRReader(for: separated))
    else {
      XCTFail("a developer statement not directly behind the configuration is exact evidence")
      return
    }
  }

  func testInitMeasurementBindsEvidenceAndPublishesExactlyOnce() {
    func inline(_ byte: UInt8) -> InlineArray<32, UInt8> {
      InlineArray<32, UInt8>(repeating: byte)
    }
    func bytes(_ value: borrowing InlineArray<32, UInt8>) -> [UInt8] {
      withUnsafeBytes(of: value) { Array($0) }
    }
    let archiveDigest = inline(1)
    let configurationDigest = inline(2)
    let log = w1MeasurementLog(
      archiveDigest: bytes(archiveDigest), configurationDigest: bytes(configurationDigest))
    let verified = log.withUnsafeBytes { bytes in
      verifyW1FirmwareMeasurements(
        log: bytes, archiveSHA256: archiveDigest, configurationSHA256: configurationDigest,
        readPCR: w1LivePCRReader(for: log))
    }
    guard case .success(let evidence) = verified else {
      XCTFail("the firmware measurement evidence verifies")
      return
    }
    let image = (0..<1031).map { UInt8(truncatingIfNeeded: $0 * 37 + $0 >> 1) }
    let imageSHA256 = image.withUnsafeBytes { measurementDigest($0) }
    XCTAssertTrue(
      checkInitMeasurement(
        image: image, imageSHA256: imageSHA256, evidence: evidence, log: log))
  }

}

private func w1LE32(_ value: UInt32) -> [UInt8] {
  (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
}

private func w1SpecHeader() -> [UInt8] {
  let spec = Array("Spec ID Event03".utf8) + [0] + w1LE32(0) + [0, 2, 0, 2] + w1LE32(1)
    + [11, 0, 32, 0, 0]
  return w1LE32(0) + w1LE32(3) + [UInt8](repeating: 0, count: 20)
    + w1LE32(UInt32(spec.count)) + spec
}

private func w1MeasurementEvent(
  _ pcr: UInt32, _ label: String, digest: [UInt8], type: UInt32 = 13
) -> [UInt8] {
  w1LE32(pcr) + w1LE32(type) + w1LE32(1) + [11, 0] + digest
    + w1LE32(UInt32(label.utf8.count)) + label.utf8
}

private func w1MeasurementLog(archiveDigest: [UInt8], configurationDigest: [UInt8]) -> [UInt8] {
  w1SpecHeader()
    + w1MeasurementEvent(5, "firmware", digest: [UInt8](repeating: 9, count: 32))
    + w1MeasurementEvent(8, "Tarwin boot set", digest: archiveDigest)
    + w1MeasurementEvent(9, "Tarwin boot configuration", digest: configurationDigest)
}

private func w1LivePCRReader(
  for log: [UInt8], wrongIndex: UInt8? = nil, unreadable: UInt8? = nil
) -> (UInt8) -> InlineArray<32, UInt8>? {
  let zero = InlineArray<32, UInt8>(repeating: 0)
  var values: [UInt8: InlineArray<32, UInt8>] = [:]
  for index in [UInt8(8), UInt8(9)] {
    log.withUnsafeBytes { bytes in
      if var replayed = replayMeasuredPCR(bytes, index: index, initial: zero) {
        if wrongIndex == index { replayed[0] ^= 0xff }
        values[index] = replayed
      }
    }
  }
  return { index in
    if unreadable == index { return nil }
    return values[index]
  }
}

private func checkPlacement(_ set: W1BootSet) {
  let base: UInt64 = 1 << 32
  let limit: UInt64 = 1 << 43
  let page: UInt64 = 16384
  let p = base..<base + 0xc000
  let l = limit - 0x8000..<limit
  let empty = UnsafeBufferPointer<Range<UInt64>>(start: nil, count: 0)
  let slots = (limit - base) / page
  // Independently known rank counts: three pages for init then two for the
  // library. Reject the first draw, pick first init and last library.
  var words = [0, slots - 2, 2 * (slots - 4) - 1].makeIterator()
  guard let plan = set.addressPlan(occupied: empty, nextRandom: { words.next() }) else {
    return XCTFail("separate reserved image slots")
  }
  XCTAssertNil(words.next())
  XCTAssertEqual(plan.processReservation.range, p)
  XCTAssertEqual(plan.libraryReservation.range, l)
  XCTAssertEqual(plan.processEntry, base + 0x4010)
  XCTAssertEqual(plan.libraryCode, limit - 0x4000..<limit - 0x3fe4)
  XCTAssertEqual(plan.targetAddress, limit - 0x3ff0)
  XCTAssertEqual(plan.slotAddress, base + 0x8010)
  XCTAssertEqual(plan.storageModifier, 0x0002_0001_0000_8010)
  XCTAssertEqual(plan.sealReadOnly, base + 0x8000..<base + 0xc000)
  XCTAssertNil(set.addressPlan(occupied: empty, nextRandom: { nil }))
  XCTAssertNil(set.addressPlan(occupied: empty, nextRandom: { 0 }))
  [base + (minimumImagePositions + 1) * page..<limit].withUnsafeBufferPointer { occupied in
    XCTAssertNil(
      set.addressPlan(
        occupied: occupied,
        nextRandom: {
          XCTFail("insufficient space")
          return nil
        }))
  }
  checkUserInstall(set, plan: plan)
  checkUserPaging(set, plan: plan)
}

private func checkUserPaging(_ set: W1BootSet, plan: W1AddressPlan) {
  let zero = BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0)
  guard let processCapacity = NativePageIndex.capacity(fileBytes: set.process.bytes.count),
    let libraryCapacity = NativePageIndex.capacity(fileBytes: set.library.bytes.count)
  else { return XCTFail("W1 images have page-index capacities") }
  var processNodes = [BlakeCv](repeating: zero, count: processCapacity)
  var libraryNodes = [BlakeCv](repeating: zero, count: libraryCapacity)
  let captured = processNodes.withUnsafeMutableBufferPointer { processStorage in
    libraryNodes.withUnsafeMutableBufferPointer { libraryStorage in
      set.captureUserExecutableSegments(
        processNodes: processStorage, libraryNodes: libraryStorage)
    }
  }
  guard let segments = captured else { return XCTFail("verified W1 images capture RX paging") }
  XCTAssertEqual(segments.process.rva, set.process.layout.code.lowerBound)
  XCTAssertEqual(segments.process.fileBytes, UInt64(set.process.layout.code.count))
  XCTAssertEqual(segments.library.rva, set.library.layout.code.lowerBound)
  XCTAssertEqual(segments.library.fileBytes, UInt64(set.library.layout.code.count))

  let page = Int(segments.process.pageSize)
  guard let offset = segments.process.fileOffset(pageRVA: segments.process.rva) else {
    return XCTFail("the first init code page has an authenticated file offset")
  }
  var frame = [UInt8](repeating: 0, count: page)
  for index in frame.indices {
    let at = Int(offset) + index
    frame[index] = at < set.process.bytes.count ? set.process.bytes[at] : 0
  }
  var witness = [UInt8](repeating: 0, count: 4096)
  let prepared = frame.withUnsafeMutableBufferPointer { frameBytes in
    witness.withUnsafeMutableBytes { witnessBytes in
      processNodes.withUnsafeBufferPointer { nodes in
        guard let used = segments.process.witnesses(
          pageRVA: segments.process.rva, nodes: nodes, into: witnessBytes)
        else { return false }
        return segments.process.prepare(
          pageRVA: segments.process.rva, frame: frameBytes,
          witnesses: UnsafeBufferPointer(
            start: witnessBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), count: used))
      }
    }
  }
  XCTAssertTrue(prepared)
  frame[0] ^= 1
  let changed = frame.withUnsafeMutableBufferPointer { frameBytes in
    witness.withUnsafeMutableBytes { witnessBytes in
      processNodes.withUnsafeBufferPointer { nodes in
        guard let used = segments.process.witnesses(
          pageRVA: segments.process.rva, nodes: nodes, into: witnessBytes)
        else { return true }
        return segments.process.prepare(
          pageRVA: segments.process.rva, frame: frameBytes,
          witnesses: UnsafeBufferPointer(
            start: witnessBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), count: used))
      }
    }
  }
  XCTAssertFalse(changed)

  var shared = [BlakeCv](repeating: zero, count: max(processCapacity, libraryCapacity))
  let overlapping = shared.withUnsafeMutableBufferPointer { storage in
    set.captureUserExecutableSegments(
      processNodes: UnsafeMutableBufferPointer(
        start: storage.baseAddress, count: processCapacity),
      libraryNodes: UnsafeMutableBufferPointer(
        start: storage.baseAddress, count: libraryCapacity))
  }
  XCTAssertNil(overlapping)

  var shortProcessNodes = [BlakeCv](repeating: zero, count: processCapacity - 1)
  let short = shortProcessNodes.withUnsafeMutableBufferPointer { processStorage in
    libraryNodes.withUnsafeMutableBufferPointer { libraryStorage in
      set.captureUserExecutableSegments(
        processNodes: processStorage, libraryNodes: libraryStorage)
    }
  }
  XCTAssertNil(short)

  // Fault serving through the placed pair: the plan's reservations translate
  // the raw fault address, never caller input.
  let processBase = plan.processReservation.range.lowerBound
  let libraryBase = plan.libraryReservation.range.lowerBound
  let processFirstPageVA = processBase + segments.process.rva
  let libraryFirstPageVA = libraryBase + segments.library.rva

  func serve(
    _ address: UInt64, frameCount: Int? = nil, corrupt: Bool = false,
    aliasWitness: Bool = false
  ) -> (W1UserFaultOutcome, [UInt8]) {
    // Fill the frame with the authentic file bytes of whichever image the
    // fault belongs to, exactly as a correct pager's read would.
    let inProcess = plan.processReservation.range.contains(address)
    let segment = inProcess ? segments.process : segments.library
    let member = inProcess ? set.process : set.library
    let base = inProcess ? processBase : libraryBase
    let faultPageRVA = (address - address % segment.pageSize) - base
    let fillOffset = segment.fileOffset(pageRVA: faultPageRVA)
    var serving = [UInt8](repeating: 0xa5, count: frameCount ?? page)
    if let fill = fillOffset {
      for index in serving.indices {
        let at = Int(fill) + index
        serving[index] = at < member.bytes.count ? member.bytes[at] : 0
      }
    }
    if corrupt { serving[3] ^= 0x40 }
    var witnessScratch = [UInt8](repeating: 0, count: 4096)
    let outcome = serving.withUnsafeMutableBufferPointer { frameBytes in
      witnessScratch.withUnsafeMutableBytes { witnessBytes in
        processNodes.withUnsafeBufferPointer { processCache in
          libraryNodes.withUnsafeBufferPointer { libraryCache in
            if aliasWitness {
              return segments.serveUserCodeFault(
                address: address, plan: plan,
                processNodes: processCache, libraryNodes: libraryCache,
                witnesses: UnsafeMutableRawBufferPointer(
                  start: UnsafeMutableRawPointer(frameBytes.baseAddress), count: 64),
                frame: frameBytes)
            }
            return segments.serveUserCodeFault(
              address: address, plan: plan,
              processNodes: processCache, libraryNodes: libraryCache,
              witnesses: witnessBytes, frame: frameBytes)
          }
        }
      }
    }
    return (outcome, serving)
  }

  // An unaligned fault inside init's first code page serves its page.
  let (servedProcess, servedFrame) = serve(processFirstPageVA + 7)
  guard case .prepared(let processPage) = servedProcess else {
    return XCTFail("init's first code page fault is served")
  }
  XCTAssertEqual(processPage.pageVA, processFirstPageVA)
  XCTAssertTrue(processPage.process)
  var expectedFrame = [UInt8](repeating: 0, count: page)
  for index in expectedFrame.indices {
    let at = Int(offset) + index
    expectedFrame[index] = at < set.process.bytes.count ? set.process.bytes[at] : 0
  }
  XCTAssertEqual(servedFrame, expectedFrame)

  // The library's first code page fault names the library image.
  let (servedLibrary, _) = serve(libraryFirstPageVA + 3)
  guard case .prepared(let libraryPage) = servedLibrary else {
    return XCTFail("the library's first code page fault is served")
  }
  XCTAssertEqual(libraryPage.pageVA, libraryFirstPageVA)
  XCTAssertFalse(libraryPage.process)

  // A fault in neither reservation is not this pair's to serve.
  let (outside, outsideFrame) = serve(plan.processReservation.range.upperBound)
  guard case .refused(let outsideRefusal) = outside else {
    return XCTFail("a fault outside both reservations is refused")
  }
  XCTAssertEqual(outsideRefusal, .outsideReservations)
  // The input frame was the sentinel pattern; the refusal left it untouched.
  XCTAssertEqual(outsideFrame, [UInt8](repeating: 0xa5, count: page))

  // The ELF-header page of init's reservation is not file-backed RX.
  let (header, _) = serve(processBase + 0x100)
  guard case .refused(let headerRefusal) = header else {
    return XCTFail("init's header page is not served as code")
  }
  XCTAssertEqual(headerRefusal, .notFileBackedCode)

  // A partial frame is never touched.
  let (shortFrame, shortFrameBytes) = serve(processFirstPageVA, frameCount: page / 2)
  guard case .refused(let sizeRefusal) = shortFrame else {
    return XCTFail("a frame of the wrong size is refused")
  }
  XCTAssertEqual(sizeRefusal, .frameSizeMismatch)
  XCTAssertEqual(shortFrameBytes.count, page / 2)

  // Witness scratch aliasing the frame is never written through.
  let (aliased, _) = serve(processFirstPageVA, aliasWitness: true)
  guard case .refused(let aliasRefusal) = aliased else {
    return XCTFail("witness output aliasing the frame is refused")
  }
  XCTAssertEqual(aliasRefusal, .witnessUnavailable)

  // A corrupted frame fails verification and is never zero-filled.
  let (corrupted, corruptedBytes) = serve(processFirstPageVA, corrupt: true)
  guard case .refused(let corruptionRefusal) = corrupted else {
    return XCTFail("a corrupted frame is a verification failure")
  }
  XCTAssertEqual(corruptionRefusal, .verificationFailed)
  var corruptedExpected = expectedFrame
  corruptedExpected[3] ^= 0x40
  XCTAssertEqual(corruptedBytes, corruptedExpected)
}

private struct W1ProbeSigner: StoragePointerSigner {
  var calls: [(target: UInt64, modifier: UInt64)] = []
  var fails = false

  mutating func sign(target: UInt64, modifier: UInt64) -> UInt64? {
    calls.append((target, modifier))
    return fails ? nil : target ^ (modifier &<< 1) ^ 0x5a00_0000_0000_0000
  }
}

private func checkUserInstall(_ set: W1BootSet, plan: W1AddressPlan) {
  var process = [UInt8](repeating: 0xa5, count: Int(set.process.layout.reservationBytes))
  var library = [UInt8](repeating: 0xa5, count: Int(set.library.layout.reservationBytes))
  var signer = W1ProbeSigner()
  let installed = process.withUnsafeMutableBytes { pm in
    library.withUnsafeMutableBytes { lm in
      set.installUserImages(plan: plan, processMemory: pm, libraryMemory: lm, signer: &signer)
    }
  }
  XCTAssertTrue(installed)
  XCTAssertEqual(signer.calls.count, 1)
  XCTAssertEqual(signer.calls.first?.target, plan.targetAddress)
  XCTAssertEqual(signer.calls.first?.modifier, plan.storageModifier)

  func expectImage(_ memory: [UInt8], _ member: W1UserMember, importSlot: Bool) {
    var expected = [UInt8](repeating: 0, count: memory.count)
    for at in stride(
      from: member.layout.image.programHeaders.lowerBound,
      to: member.layout.image.programHeaders.upperBound, by: 56
    ) {
      let kind = UInt32(littleEndian: member.bytes.loadUnaligned(fromByteOffset: at, as: UInt32.self))
      guard kind == 1 else { continue }
      let file = Int(UInt64(littleEndian: member.bytes.loadUnaligned(fromByteOffset: at + 8, as: UInt64.self)))
      let fileCount = Int(UInt64(littleEndian: member.bytes.loadUnaligned(fromByteOffset: at + 32, as: UInt64.self)))
      let virtual = Int(UInt64(littleEndian: member.bytes.loadUnaligned(fromByteOffset: at + 16, as: UInt64.self)))
      expected.replaceSubrange(virtual..<virtual + fileCount, with: member.bytes[file..<file + fileCount])
    }
    if importSlot {
      // The import slot is the only post-copy mutation in this restricted pair.
      let slot = Int(set.binding.slotRVA)
      let signed = plan.targetAddress ^ (plan.storageModifier &<< 1) ^ 0x5a00_0000_0000_0000
      expected.replaceSubrange(slot..<slot + 8, with: withUnsafeBytes(of: signed.littleEndian) { Array($0) })
    }
    XCTAssertEqual(memory, expected)
  }
  expectImage(process, set.process, importSlot: true)
  expectImage(library, set.library, importSlot: false)

  process = [UInt8](repeating: 0xa5, count: process.count)
  library = [UInt8](repeating: 0xa5, count: library.count)
  var failing = W1ProbeSigner(fails: true)
  let originalProcess = process
  let originalLibrary = library
  let refused = process.withUnsafeMutableBytes { pm in
    library.withUnsafeMutableBytes { lm in
      set.installUserImages(plan: plan, processMemory: pm, libraryMemory: lm, signer: &failing)
    }
  }
  XCTAssertFalse(refused)
  XCTAssertEqual(process, originalProcess)
  XCTAssertEqual(library, originalLibrary)

  var short = [UInt8](repeating: 0, count: process.count - 1)
  let shortRefused = short.withUnsafeMutableBytes { pm in
    library.withUnsafeMutableBytes { lm in
      set.installUserImages(plan: plan, processMemory: pm, libraryMemory: lm, signer: &signer)
    }
  }
  XCTAssertFalse(shortRefused)
  XCTAssertEqual(short, [UInt8](repeating: 0, count: short.count))

  process = [UInt8](repeating: 0xa5, count: process.count)
  var shortLibrary = [UInt8](repeating: 0, count: library.count - 1)
  let shortLibraryRefused = process.withUnsafeMutableBytes { pm in
    shortLibrary.withUnsafeMutableBytes { lm in
      set.installUserImages(plan: plan, processMemory: pm, libraryMemory: lm, signer: &signer)
    }
  }
  XCTAssertFalse(shortLibraryRefused)
  XCTAssertEqual(process, [UInt8](repeating: 0xa5, count: process.count))
  XCTAssertEqual(shortLibrary, [UInt8](repeating: 0, count: shortLibrary.count))

  var overlap = [UInt8](repeating: 0x5a, count: process.count)
  let overlapRefused = overlap.withUnsafeMutableBytes { bytes in
    set.installUserImages(
      plan: plan,
      processMemory: bytes,
      libraryMemory: .init(rebasing: bytes[..<library.count]),
      signer: &signer)
  }
  XCTAssertFalse(overlapRefused)
  XCTAssertEqual(overlap, [UInt8](repeating: 0x5a, count: overlap.count))
}

private func w1InlineBytes(_ value: borrowing InlineArray<32, UInt8>) -> [UInt8] {
  withUnsafeBytes(of: value) { Array($0) }
}

/// A small TPM 2.0 event-sequence emulation for the exact commands
/// `measureEarlyProcess` makes. It keeps one PCR 10 value and hashes the
/// bytes the command stream actually carries.
private struct W1EmulatedTPM: TpmPort {
  var bytes = [UInt8](repeating: 0, count: 300)
  var commands: [Int] = []
  var consumed: [UInt8] = []
  var pcr10: InlineArray<32, UInt8>
  private var sequenceActive = false
  private var sequenceBytes: [UInt8] = []

  init(pcr10: InlineArray<32, UInt8>) { self.pcr10 = pcr10 }

  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { bytes[Int(offset)] = value }

  mutating func submit(_ n: UInt64) -> UInt64 {
    guard n <= UInt64(bytes.count) else { return 0 }
    func big(_ at: Int, _ count: Int) -> Int {
      bytes[at..<at + count].reduce(0) { $0 << 8 | Int($1) }
    }
    let count = Int(n)
    let code = big(6, 4)
    commands.append(code)
    let response: [UInt8]
    switch code {
    case 0x17e:
      guard count == 20, big(0, 2) == 0x8001 else { return 0 }
      response = [
        0x80, 1, 0, 0, 0, 62, 0, 0, 0, 0, 0, 0, 0, 2,
        0, 0, 0, 1, 0, 11, 3, 0, 4, 0, 0, 0, 0, 1, 0, 32,
      ] + w1InlineBytes(pcr10)

    case 0x186:
      guard count == 14, big(0, 2) == 0x8001, big(10, 4) == 0x10 else { return 0 }
      sequenceActive = true
      sequenceBytes = []
      response = [0x80, 1, 0, 0, 0, 14, 0, 0, 0, 0, 0x80, 0, 0, 2]

    case 0x15c, 0x185:
      let final = code == 0x185
      let session = final ? 14 : 10
      let data = final ? 42 : 29
      let password: [UInt8] = [0x40, 0, 0, 9, 0, 0, 0, 0, 0]
      guard sequenceActive, count >= data, big(0, 2) == 0x8002,
        big(session, 4) == 0x8000_0002,
        big(session + 4, 4) == (final ? 18 : 9),
        Array(bytes[session + 8..<session + 17]) == password,
        !final || (big(10, 4) == 10 && Array(bytes[session + 17..<session + 26]) == password),
        big(data - 2, 2) == count - data
      else { return 0 }
      consumed.append(contentsOf: bytes[data..<count])
      sequenceBytes.append(contentsOf: bytes[data..<count])
      if !final {
        response = [0x80, 2, 0, 0, 0, 19, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0]
      } else {
        sequenceActive = false
        let digest = sequenceBytes.withUnsafeBytes { measurementDigest($0) }
        pcr10 = extendSHA256PCR(previous: pcr10, event: digest)
        let authorization: [UInt8] = [0, 0, 1, 0, 0]
        response = [
          0x80, 2, 0, 0, 0, 62, 0, 0, 0, 0, 0, 0, 0, 38, 0, 0, 0, 1, 0, 11,
        ] + w1InlineBytes(digest) + authorization + authorization
      }

    default:
      return 0
    }
    bytes.replaceSubrange(..<response.count, with: response)
    return UInt64(response.count)
  }
}

private func checkInitMeasurement(
  image: [UInt8], imageSHA256: InlineArray<32, UInt8>,
  evidence: W1FirmwareMeasurementEvidence, log: [UInt8]
) -> Bool {
  var measuredLog = log + [UInt8](repeating: 0, count: 128)
  let originalPrefix = measuredLog
  var state = MeasurementLog(used: UInt64(log.count), stopped: false)
  var port = W1EmulatedTPM(pcr10: evidence.pcr10BeforeInit)
  let measured = image.withUnsafeBytes { imageBytes in
    measuredLog.withUnsafeMutableBytes { buffer in
      w1MeasureInitForEntry(
        image: imageBytes, imageSHA256: imageSHA256, evidence: evidence,
        port: &port, state: &state, log: buffer)
    }
  }
  guard measured else {
    XCTFail("the authorized init measurement completes before entry")
    return false
  }
  XCTAssertFalse(state.stopped)
  XCTAssertEqual(port.consumed, image)
  XCTAssertEqual(Array(measuredLog[..<log.count]), log)
  let expectedPCR = extendSHA256PCR(previous: evidence.pcr10BeforeInit, event: imageSHA256)
  XCTAssertEqual(w1InlineBytes(port.pcr10), w1InlineBytes(expectedPCR))
  XCTAssertEqual(
    port.commands.first, 0x17e, "the live PCR is proved before the measurement begins")
  XCTAssertEqual(port.commands.last, 0x17e, "the extended PCR is proved before publication")

  let used = Int(state.used)
  var eventValid = false
  measuredLog.withUnsafeBytes { bytes in
    let prefix = UnsafeRawBufferPointer(rebasing: bytes[..<used])
    guard let format = EventLogFormat(prefix), let event = format.event(prefix, at: log.count)
    else { return }
    let label = Array("tessera.init".utf8)
    eventValid = event.pcr == 10 && event.type == 13 && event.payload.count == label.count
      && event.payload.allSatisfy { prefix[$0] == label[$0 - event.payload.lowerBound] }
      && (0..<32).allSatisfy { prefix[event.sha256 + $0] == imageSHA256[$0] }
  }
  XCTAssertTrue(eventValid)
  XCTAssertGreaterThan(used, log.count)
  XCTAssertEqual(Array(measuredLog[..<log.count]), Array(originalPrefix[..<log.count]))

  // Publication changes the prefix digest, so the same pre-entry evidence
  // cannot measure init a second time.
  let measuredOnce = measuredLog
  let commandsAfterFirst = port.commands.count
  var againState = state
  var againPort = port
  let again = image.withUnsafeBytes { imageBytes in
    measuredLog.withUnsafeMutableBytes { buffer in
      w1MeasureInitForEntry(
        image: imageBytes, imageSHA256: imageSHA256, evidence: evidence,
        port: &againPort, state: &againState, log: buffer)
    }
  }
  XCTAssertFalse(again)
  XCTAssertEqual(againState.used, state.used)
  XCTAssertFalse(againState.stopped)
  XCTAssertEqual(againPort.commands.count, commandsAfterFirst)
  XCTAssertEqual(measuredLog, measuredOnce)

  // Evidence of another log is refused before a TPM command, without stopping
  // or mutating the measurement log.
  var digestOffset: Int?
  log.withUnsafeBytes { bytes in
    guard let format = EventLogFormat(bytes) else { return }
    var position = format.firstEvent
    while position < bytes.count {
      guard let event = format.event(bytes, at: position) else { return }
      if event.pcr == 8 {
        digestOffset = event.sha256
        return
      }
      position = event.payload.upperBound
    }
  }
  guard let digestOffset else {
    XCTFail("the fixture log has a PCR 8 measurement")
    return false
  }
  var mismatchedPrefix = log
  mismatchedPrefix[digestOffset] ^= 1
  var mismatched = mismatchedPrefix + [UInt8](repeating: 0, count: 128)
  let mismatchedBefore = mismatched
  var refusedState = MeasurementLog(used: UInt64(mismatchedPrefix.count), stopped: false)
  var refusedPort = W1EmulatedTPM(pcr10: evidence.pcr10BeforeInit)
  let refused = image.withUnsafeBytes { imageBytes in
    mismatched.withUnsafeMutableBytes { buffer in
      w1MeasureInitForEntry(
        image: imageBytes, imageSHA256: imageSHA256, evidence: evidence,
        port: &refusedPort, state: &refusedState, log: buffer)
    }
  }
  XCTAssertFalse(refused)
  XCTAssertFalse(refusedState.stopped)
  XCTAssertEqual(refusedState.used, UInt64(mismatchedPrefix.count))
  XCTAssertTrue(refusedPort.commands.isEmpty)
  XCTAssertEqual(mismatched, mismatchedBefore)
  return true
}
