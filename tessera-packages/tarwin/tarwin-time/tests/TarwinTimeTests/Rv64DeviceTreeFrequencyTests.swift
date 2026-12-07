import TarwinTime
import XCTest

private func rv64BE32(_ value: UInt32) -> [UInt8] {
  [
    UInt8(truncatingIfNeeded: value >> 24),
    UInt8(truncatingIfNeeded: value >> 16),
    UInt8(truncatingIfNeeded: value >> 8),
    UInt8(truncatingIfNeeded: value),
  ]
}

private func rv64BE64(_ value: UInt64) -> [UInt8] {
  (0..<8).map { UInt8(truncatingIfNeeded: value >> UInt64((7 - $0) * 8)) }
}

private func rv64Aligned4(_ bytes: inout [UInt8]) {
  while bytes.count & 3 != 0 { bytes.append(0) }
}

private func rv64BeginNode(_ name: String) -> [UInt8] {
  var bytes = rv64BE32(1) + Array(name.utf8) + [0]
  rv64Aligned4(&bytes)
  return bytes
}

private func rv64EndNode() -> [UInt8] { rv64BE32(2) }

private func rv64Property(nameOffset: UInt32 = 0, value: [UInt8]) -> [UInt8] {
  var bytes = rv64BE32(3) + rv64BE32(UInt32(value.count)) + rv64BE32(nameOffset) + value
  rv64Aligned4(&bytes)
  return bytes
}

private func rv64FDT(structure: [UInt8], strings: [UInt8]) -> [UInt8] {
  let reserveOffset = 40
  let structureOffset = reserveOffset + 16
  let stringsOffset = structureOffset + structure.count
  let total = stringsOffset + strings.count
  var image =
    rv64BE32(0xd00d_feed) + rv64BE32(UInt32(total)) + rv64BE32(UInt32(structureOffset))
    + rv64BE32(UInt32(stringsOffset)) + rv64BE32(UInt32(reserveOffset))
    + rv64BE32(17) + rv64BE32(16) + rv64BE32(0)
    + rv64BE32(UInt32(strings.count)) + rv64BE32(UInt32(structure.count))
  image += Array(repeating: UInt8(0), count: 16) + structure + strings
  return image
}

private func rv64Tree(
  directProperties: [[UInt8]], cpusChildren: [UInt8] = [], includeCpus: Bool = true,
  strings: [UInt8] = Array("timebase-frequency\0".utf8)
) -> [UInt8] {
  var structure = rv64BeginNode("")
  if includeCpus {
    structure += rv64BeginNode("cpus")
    for property in directProperties { structure += property }
    structure += cpusChildren
    structure += rv64EndNode()
  }
  structure += rv64EndNode() + rv64BE32(9)
  return rv64FDT(structure: structure, strings: strings)
}

private struct Rv64TreeMemory: FirmwareTableMemory {
  let base: UInt64
  var bytes: [UInt64: UInt8]
  private(set) var reads: [UInt64] = []

  init(image: [UInt8], base: UInt64 = 0x8000, wrapping: Bool = false) {
    self.base = base
    var bytes: [UInt64: UInt8] = [:]
    for (index, byte) in image.enumerated() {
      let offset = UInt64(index)
      bytes[wrapping ? base &+ offset : base + offset] = byte
    }
    self.bytes = bytes
  }

  mutating func byte(at physical: UInt64) -> UInt8? {
    reads.append(physical)
    return bytes[physical]
  }
}

private struct Rv64CalibrationHardware: CalibrationHardware {
  var counter: UInt64 = 42
  private(set) var counterReads = 0

  mutating func readCounter() -> UInt64? {
    counterReads += 1
    return counter
  }

  mutating func readReference() -> UInt64? { nil }
  mutating func wait(nanoseconds: UInt64) {}
}

private func rv64FirstIndex(of needle: [UInt8], in haystack: [UInt8]) -> Int? {
  guard needle.count <= haystack.count else { return nil }
  var index = 0
  while index <= haystack.count - needle.count {
    var offset = 0
    var matches = true
    while offset < needle.count {
      if haystack[index + offset] != needle[offset] {
        matches = false
        offset = needle.count
      } else {
        offset += 1
      }
    }
    if matches { return index }
    index += 1
  }
  return nil
}

private func rv64FrequencyValue32(_ value: UInt32) -> [UInt8] {
  rv64Property(value: rv64BE32(value))
}

private func rv64FrequencyValue64(_ value: UInt64) -> [UInt8] {
  rv64Property(value: rv64BE64(value))
}

final class Rv64DeviceTreeFrequencyTests: XCTestCase {
  private func report(
    image: [UInt8], base: UInt64 = 0x8000
  ) -> (Result<CounterFrequencyReport, Rv64DeviceTreeFrequencyFailure>, Rv64TreeMemory) {
    var memory = Rv64TreeMemory(image: image, base: base)
    let result = rv64TimebaseFrequencyReport(deviceTree: base, memory: &memory)
    return (result, memory)
  }

  func testDirectCpusTimebaseFrequencyIsExactCounterEvidence() throws {
    let image = rv64Tree(directProperties: [rv64FrequencyValue32(10_000_000)])
    let (result, memory) = report(image: image)
    switch result {
    case .success(.exact(let frequency)): XCTAssertEqual(frequency, 10_000_000)
    case .success(let report): XCTFail("wrong report: \(report)")
    case .failure(let failure): XCTFail("valid tree refused: \(failure)")
    }
    XCTAssertFalse(memory.reads.isEmpty)
  }

  func testWideTimebaseFrequencyCellSequenceIsExactCounterEvidence() throws {
    let wide: UInt64 = 5_000_000_123
    let image = rv64Tree(directProperties: [rv64FrequencyValue64(wide)])
    let (result, _) = report(image: image)
    switch result {
    case .success(.exact(let frequency)): XCTAssertEqual(frequency, wide)
    case .success(let report): XCTFail("wrong report: \(report)")
    case .failure(let failure): XCTFail("wide valid tree refused: \(failure)")
    }
  }

  func testAbsentTreeOrAbsentDirectPropertyIsNoFrequencyReport() throws {
    var memory = Rv64TreeMemory(image: [])
    switch rv64TimebaseFrequencyReport(deviceTree: 0, memory: &memory) {
    case .success(.none): break
    case .success(let report): XCTFail("wrong report: \(report)")
    case .failure(let failure): XCTFail("absent tree refused: \(failure)")
    }
    XCTAssertEqual(memory.reads.count, 0, "zero is architectural absence, not a read at zero")

    let noCpus = rv64Tree(directProperties: [], includeCpus: false)
    switch report(image: noCpus).0 {
    case .success(.none): break
    case .success(let report): XCTFail("wrong report: \(report)")
    case .failure(let failure): XCTFail("tree without cpus refused: \(failure)")
    }
  }

  func testFrequencyPropertiesBelowCpusOrElsewhereAreNotMachineEvidence() throws {
    var child = rv64BeginNode("cpu@0")
    child += rv64FrequencyValue32(10_000_000)
    child += rv64EndNode()
    let nested = rv64Tree(directProperties: [], cpusChildren: child)
    switch report(image: nested).0 {
    case .success(.none): break
    case .success(let report): XCTFail("leaf property became machine evidence: \(report)")
    case .failure(let failure): XCTFail("valid nested tree refused: \(failure)")
    }

    var structure = rv64BeginNode("") + rv64FrequencyValue32(10_000_000)
    structure += rv64EndNode() + rv64BE32(9)
    let rootProperty = rv64FDT(
      structure: structure, strings: Array("timebase-frequency\0".utf8))
    switch report(image: rootProperty).0 {
    case .success(.none): break
    case .success(let report): XCTFail("root property became cpus evidence: \(report)")
    case .failure(let failure): XCTFail("root property tree refused: \(failure)")
    }
  }

  func testDuplicateInvalidOrZeroFrequencyEvidenceFailsClosed() throws {
    let duplicated = rv64Tree(directProperties: [
      rv64FrequencyValue32(10_000_000), rv64FrequencyValue32(10_000_000),
    ])
    switch report(image: duplicated).0 {
    case .failure(.malformed): break
    case .failure(let failure): XCTFail("wrong failure: \(failure)")
    case .success(let report): XCTFail("duplicate frequency became evidence: \(report)")
    }

    for length in [UInt8(0), 1, 3, 5, 9, 12] {
      let invalid = rv64Tree(directProperties: [
        rv64Property(value: Array(repeating: 1, count: Int(length)))
      ])
      switch report(image: invalid).0 {
      case .failure(.invalidFrequencyProperty): break
      case .failure(let failure): XCTFail("wrong failure for length \(length): \(failure)")
      case .success(let report): XCTFail("length \(length) became evidence: \(report)")
      }
    }

    let zero = rv64Tree(directProperties: [rv64FrequencyValue32(0)])
    switch report(image: zero).0 {
    case .failure(.invalidFrequencyProperty): break
    case .failure(let failure): XCTFail("wrong zero failure: \(failure)")
    case .success(let report): XCTFail("zero became evidence: \(report)")
    }
  }

  func testMalformedTreeAndUnreadableFirmwareAreDistinctRefusals() throws {
    switch report(image: []).0 {
    case .failure(.unreadable): break
    case .failure(let failure): XCTFail("wrong empty-memory failure: \(failure)")
    case .success(let report): XCTFail("empty memory became evidence: \(report)")
    }

    var badMagic = rv64Tree(directProperties: [rv64FrequencyValue32(10_000_000)])
    badMagic[0] ^= 1
    switch report(image: badMagic).0 {
    case .failure(.malformed): break
    case .failure(let failure): XCTFail("wrong bad-magic failure: \(failure)")
    case .success(let report): XCTFail("bad magic became evidence: \(report)")
    }

    let unterminated = rv64Tree(
      directProperties: [rv64FrequencyValue32(10_000_000)],
      strings: Array("timebase-frequency".utf8))
    switch report(image: unterminated).0 {
    case .failure(.malformed): break
    case .failure(let failure): XCTFail("wrong unterminated-string failure: \(failure)")
    case .success(let report): XCTFail("unterminated string became evidence: \(report)")
    }

    var noEnd = rv64Tree(directProperties: [rv64FrequencyValue32(10_000_000)])
    // Turn the final END token into NOP; the structure then runs out while
    // the token stream is still open.
    let structureCount = Int(noEnd[36]) << 24 | Int(noEnd[37]) << 16 | Int(noEnd[38]) << 8 | Int(noEnd[39])
    let structureOffset = Int(noEnd[8]) << 24 | Int(noEnd[9]) << 16 | Int(noEnd[10]) << 8 | Int(noEnd[11])
    let endOffset = structureOffset + structureCount - 4
    noEnd[endOffset] = 0
    noEnd[endOffset + 1] = 0
    noEnd[endOffset + 2] = 0
    noEnd[endOffset + 3] = 4
    switch report(image: noEnd).0 {
    case .failure(.malformed): break
    case .failure(let failure): XCTFail("wrong missing-end failure: \(failure)")
    case .success(let report): XCTFail("missing END became evidence: \(report)")
    }

    var unterminatedReserve = rv64Tree(directProperties: [rv64FrequencyValue32(10_000_000)])
    unterminatedReserve[40] = 1
    switch report(image: unterminatedReserve).0 {
    case .failure(.malformed): break
    case .failure(let failure): XCTFail("wrong unterminated-reserve failure: \(failure)")
    case .success(let report): XCTFail("unterminated memory reserve became evidence: \(report)")
    }

    var unalignedReserve = rv64Tree(directProperties: [rv64FrequencyValue32(10_000_000)])
    unalignedReserve[19] = 41
    switch report(image: unalignedReserve).0 {
    case .failure(.malformed): break
    case .failure(let failure): XCTFail("wrong unaligned-reserve failure: \(failure)")
    case .success(let report): XCTFail("unaligned memory reserve became evidence: \(report)")
    }
  }

  func testStructureLexicalRulesAndBlockSeparationFailClosed() throws {
    var propertyAfterChild = rv64BeginNode("") + rv64BeginNode("cpus")
    propertyAfterChild += rv64BeginNode("cpu@0") + rv64EndNode()
    propertyAfterChild += rv64FrequencyValue32(10_000_000)
    propertyAfterChild += rv64EndNode() + rv64EndNode() + rv64BE32(9)
    let orderedImage = rv64FDT(
      structure: propertyAfterChild, strings: Array("timebase-frequency\0".utf8))
    switch report(image: orderedImage).0 {
    case .failure(.malformed): break
    case .failure(let failure): XCTFail("wrong child-order failure: \(failure)")
    case .success(let report): XCTFail("property after a child became evidence: \(report)")
    }

    let secondRoot = rv64BeginNode("") + rv64EndNode() + rv64BeginNode("") + rv64EndNode()
      + rv64BE32(9)
    switch report(image: rv64FDT(structure: secondRoot, strings: [])).0 {
    case .failure(.malformed): break
    case .failure(let failure): XCTFail("wrong second-root failure: \(failure)")
    case .success(let report): XCTFail("a second root became evidence: \(report)")
    }

    let trailingToken = rv64BeginNode("") + rv64EndNode() + rv64BE32(9) + rv64BE32(4)
    switch report(image: rv64FDT(structure: trailingToken, strings: [])).0 {
    case .failure(.malformed): break
    case .failure(let failure): XCTFail("wrong trailing-token failure: \(failure)")
    case .success(let report): XCTFail("trailing structure bytes became evidence: \(report)")
    }

    var overlapping = rv64Tree(directProperties: [rv64FrequencyValue32(10_000_000)])
    let structureOffset = UInt32(
      Int(overlapping[8]) << 24 | Int(overlapping[9]) << 16 | Int(overlapping[10]) << 8
        | Int(overlapping[11]))
    for (index, byte) in rv64BE32(structureOffset).enumerated() { overlapping[12 + index] = byte }
    switch report(image: overlapping).0 {
    case .failure(.malformed): break
    case .failure(let failure): XCTFail("wrong overlapping-block failure: \(failure)")
    case .success(let report): XCTFail("overlapping blocks became evidence: \(report)")
    }

    var nonzeroPaddingProperty = rv64BE32(3) + rv64BE32(5) + rv64BE32(0)
      + [1, 2, 3, 4, 5]
    rv64Aligned4(&nonzeroPaddingProperty)
    var nonzeroPadding = rv64Tree(
      directProperties: [nonzeroPaddingProperty], strings: Array("timebase-frequency\0".utf8))
    let valueStart = try XCTUnwrap(rv64FirstIndex(of: [1, 2, 3, 4, 5], in: nonzeroPadding))
    nonzeroPadding[valueStart + 7] = 9
    switch report(image: nonzeroPadding).0 {
    case .failure(.malformed): break
    case .failure(let failure): XCTFail("wrong nonzero-padding failure: \(failure)")
    case .success(let report): XCTFail("nonzero padding became evidence: \(report)")
    }
  }

  func testMisalignedOrTruncatedTreeIsNotFrequencyEvidence() throws {
    let image = rv64Tree(directProperties: [rv64FrequencyValue32(10_000_000)])
    var memory = Rv64TreeMemory(image: image)
    switch rv64TimebaseFrequencyReport(deviceTree: 0x8002, memory: &memory) {
    case .failure(.malformed): break
    case .failure(let failure): XCTFail("wrong alignment failure: \(failure)")
    case .success(let report): XCTFail("unaligned tree became evidence: \(report)")
    }

    var truncatedTotal = image
    let structureBytes = Int(image[36]) << 24 | Int(image[37]) << 16 | Int(image[38]) << 8 | Int(image[39])
    let structureOffset = Int(image[8]) << 24 | Int(image[9]) << 16 | Int(image[10]) << 8 | Int(image[11])
    let short = UInt32(structureOffset + structureBytes - 1)
    truncatedTotal[4] = UInt8(truncatingIfNeeded: short >> 24)
    truncatedTotal[5] = UInt8(truncatingIfNeeded: short >> 16)
    truncatedTotal[6] = UInt8(truncatingIfNeeded: short >> 8)
    truncatedTotal[7] = UInt8(truncatingIfNeeded: short)
    switch report(image: truncatedTotal).0 {
    case .failure(.malformed): break
    case .failure(let failure): XCTFail("wrong truncation failure: \(failure)")
    case .success(let report): XCTFail("truncated tree became evidence: \(report)")
    }

    let highBase = UInt64.max - 47
    var highMemory = Rv64TreeMemory(image: image, base: highBase, wrapping: true)
    switch rv64TimebaseFrequencyReport(deviceTree: highBase, memory: &highMemory) {
    case .failure(.malformed): break
    case .failure(let failure): XCTFail("wrong high-address failure: \(failure)")
    case .success(let report): XCTFail("high overflowing tree became evidence: \(report)")
    }
  }

  func testRv64CalibrationConsumesTreeEvidenceBeforeCalibration() throws {
    let image = rv64Tree(directProperties: [rv64FrequencyValue32(10_000_000)])
    var memory = Rv64TreeMemory(image: image)
    var hardware = Rv64CalibrationHardware()
    switch calibrateRv64Counter(
      deviceTree: 0x8000, memory: &memory, reference: nil, hardware: &hardware)
    {
    case .success(let counter):
      XCTAssertEqual(counter.frequency, 10_000_000)
      XCTAssertEqual(counter.evidence, .reported)
    case .failure(let failure): XCTFail("valid calibration refused: \(failure)")
    }
    XCTAssertEqual(hardware.counterReads, 0, "an exact referenceless report needs no measurement sample")

    var badMemory = Rv64TreeMemory(image: [])
    var badHardware = Rv64CalibrationHardware()
    switch calibrateRv64Counter(
      deviceTree: 0x8000, memory: &badMemory, reference: nil, hardware: &badHardware)
    {
    case .failure(.deviceTree(.unreadable)): break
    case .failure(let failure): XCTFail("wrong calibration failure: \(failure)")
    case .success: XCTFail("unreadable tree calibrated")
    }
    XCTAssertEqual(badHardware.counterReads, 0)
  }

  /// Firmware parsing is boot-once evidence work over a fixed tree. Repeating
  /// independent discoveries at machine scale keeps the bounded structural
  /// scan visible without conflating it with calibration or later clock work.
  func testRv64TimebaseDiscoveryBenchmarkAtMachineScale() {
    let image = rv64Tree(directProperties: [rv64FrequencyValue32(10_000_000)])
    measure {
      var admitted = 0
      for _ in 0..<4_096 {
        var memory = Rv64TreeMemory(image: image)
        if case .success(.exact(10_000_000)) = rv64TimebaseFrequencyReport(
          deviceTree: 0x8000, memory: &memory)
        {
          admitted += 1
        }
      }
      XCTAssertEqual(admitted, 4_096)
    }
  }
}
