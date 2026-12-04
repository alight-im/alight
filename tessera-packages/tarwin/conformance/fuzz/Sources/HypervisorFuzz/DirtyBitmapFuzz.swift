import FuzzCore
import TarwinHV

/// Malformed-input harness for the bitmap form of the section 23.3 dirty log.
/// Geometry, page numbers, collection indexes and callback failures are
/// hostile input. The bitmap is sparse so a gigantic guest does not make one
/// execution gigantic too.
public enum DirtyBitmapFuzz: FuzzTarget {
  public static let name = "dirty-bitmap"
  public static let surface = "hypervisor-dirty-bitmap"
  public static let maximumInputBytes = 190
  public static let failureVocabulary = [
    "fixture-refused", "mark-result-differs", "mark-access-order-differs",
    "mark-memory-differs", "collect-result-differs", "collect-access-order-differs",
    "collect-memory-differs", "collect-emission-differs", "retry-result-differs",
    "retry-access-order-differs", "retry-memory-differs", "retry-extent-differs",
  ]

  struct Memory {
    var pattern: UInt8
    var written: [UInt64: UInt64] = [:]
    var accesses: [String] = []

    func initial(_ index: UInt64) -> UInt64 {
      switch pattern {
      case 0: return 0
      case 1: return UInt64.max
      case 2: return index & 1 == 0 ? 0xffff_ffff_0000_0000 : 0x0000_0000_ffff_ffff
      default: return index &* 0x9e37_79b9_7f4a_7c15
      }
    }

    mutating func load(_ index: UInt64) -> UInt64 {
      accesses.append("load:\(index)")
      return written[index] ?? initial(index)
    }

    mutating func store(_ index: UInt64, _ value: UInt64) {
      accesses.append("store:\(index):\(value)")
      written[index] = value
    }
  }

  static func smallCount(_ raw: UInt64) -> UInt64 {
    switch raw & 15 {
    case 0: return 0
    case 1: return 1
    case 2: return 2
    case 3: return 63
    case 4: return 64
    case 5: return 65
    case 6: return 127
    case 7: return 128
    case 8: return 129
    case 9: return 255
    case 10: return 256
    case 11: return 257
    case 12: return 511
    case 13: return 512
    default: return raw % 130
    }
  }

  static func rangeValid(first: UInt64, pages: UInt64, page: UInt64, count: UInt64) -> Bool {
    guard pages != 0, pages - 1 <= UInt64.max - first, count != 0, page >= first else {
      return false
    }
    let start = page - first
    return start < pages && count <= pages - start
  }

  static func dirtyMask(_ wordFirst: UInt64, dirtyFirst: UInt64, dirtyCount: UInt64) -> UInt64 {
    var result: UInt64 = 0
    var bit: UInt64 = 0
    while bit < 64, bit <= UInt64.max - wordFirst {
      let page = wordFirst + bit
      if page >= dirtyFirst, page - dirtyFirst < dirtyCount { result |= UInt64(1) << bit }
      bit += 1
    }
    return result
  }

  static func oracleMark(
    memory: inout Memory, first: UInt64, pages: UInt64, page: UInt64, count: UInt64
  ) -> Bool {
    guard rangeValid(first: first, pages: pages, page: page, count: count) else { return false }
    let start = page - first
    let end = start + count - 1
    var index = start / 64
    while index <= end / 64 {
      let mask = dirtyMask(index * 64, dirtyFirst: start, dirtyCount: count)
      let old = memory.load(index)
      memory.store(index, old | mask)
      index += 1
    }
    return true
  }

  static func writer(_ mode: UInt8, first: UInt64, pages: UInt64, pattern: UInt8) -> FuzzWriter {
    var writer = FuzzWriter()
    writer.u8(mode)
    writer.u64(first)
    writer.u64(pages)
    writer.u8(pattern)
    return writer
  }

  static func markInput(
    first: UInt64, pages: UInt64, pattern: UInt8 = 0, operations: [(UInt64, UInt64)]
  ) -> [UInt8] {
    var writer = writer(0, first: first, pages: pages, pattern: pattern)
    for operation in operations {
      writer.u64(operation.0)
      writer.u64(operation.1)
    }
    return writer.bytes
  }

  static func collectInput(
    first: UInt64, pages: UInt64, pattern: UInt8 = 0, operations: [(UInt64, UInt8)]
  ) -> [UInt8] {
    var writer = writer(1, first: first, pages: pages, pattern: pattern)
    for operation in operations {
      writer.u64(operation.0)
      writer.u8(operation.1)
    }
    return writer.bytes
  }

  static func retryInput(
    pageSize: UInt64, ipaDelta: UInt64, failures: UInt8, trapped: Bool = true
  ) -> [UInt8] {
    var writer = FuzzWriter()
    writer.u8(2)
    writer.u64(pageSize)
    writer.u64(ipaDelta)
    writer.u8(failures)
    writer.u8(trapped ? 1 : 0)
    return writer.bytes
  }

  public static func seeds() -> [[UInt8]] {
    var out: [[UInt8]] = []
    out.append(markInput(first: 100, pages: 130, operations: [(100, 1), (100, 64), (101, 64), (162, 68)]))
    out.append(markInput(first: 100, pages: 130, operations: [(99, 1), (230, 1), (100, 0), (150, 81)]))
    out.append(markInput(first: UInt64.max - 10, pages: 11, operations: [(UInt64.max - 10, 1)]))
    out.append(markInput(first: UInt64.max - 10, pages: 12, operations: [(UInt64.max - 10, 1)]))
    out.append(markInput(first: 0, pages: UInt64.max, operations: [(0, 1), (63, 2), (64, 1), (127, 2)]))
    out.append(collectInput(first: 100, pages: 130, operations: [(0, 0), (1, 0), (2, 0), (3, 0)]))
    out.append(collectInput(first: 100, pages: 130, operations: [(2, 1), (1, 2), (0, 3), (3, 1)]))
    out.append(collectInput(first: 100, pages: 64, operations: [(0, 0), (1, 0)]))
    out.append(collectInput(first: UInt64.max - 63, pages: 64, operations: [(0, 0)]))
    out.append(collectInput(first: UInt64.max - 63, pages: 65, operations: [(0, 0), (1, 0)]))
    out.append(retryInput(pageSize: 4096, ipaDelta: 0, failures: 0))
    out.append(retryInput(pageSize: 4096, ipaDelta: 4095, failures: 0))
    out.append(retryInput(pageSize: 4096, ipaDelta: 4096, failures: 0))
    out.append(retryInput(pageSize: 8192, ipaDelta: 0, failures: 0))
    out.append(retryInput(pageSize: 16384, ipaDelta: 0, failures: 0, trapped: false))
    for failure in [UInt8(1), 2, 4, 8] {
      out.append(retryInput(pageSize: 4096, ipaDelta: 0, failures: failure))
    }
    return out
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var reader = FuzzBytes(input)
    switch reader.u8() % 3 {
    case 0: return marks(&reader)
    case 1: return collects(&reader)
    default: return retry(&reader)
    }
  }

  static func marks(_ reader: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "mark")
    let first = reader.u64()
    let pages = reader.u64()
    let pattern = reader.u8()
    var actual = Memory(pattern: pattern)
    var expected = Memory(pattern: pattern)
    let dirty = DirtyPages(first: first, pages: pages)
    for operation in 0..<4 {
      let page = reader.u64()
      let count = smallCount(reader.u64())
      let result = dirty.mark(
        page, count,
        { index in actual.load(index) },
        { index, value in actual.store(index, value) })
      let expectedResult = oracleMark(memory: &expected, first: first, pages: pages, page: page, count: count)
      evaluation.require(result == expectedResult, "mark-result-differs")
      evaluation.require(actual.accesses == expected.accesses, "mark-access-order-differs")
      evaluation.require(actual.written == expected.written, "mark-memory-differs")
      evaluation.edge("mark:\(operation):\(result):\(count == 0):\(page < first)")
    }
    evaluation.edge("mark:geometry:\(pages == 0):\(pages != 0 && pages - 1 <= UInt64.max - first)")
    return evaluation
  }

  struct CollectOracle {
    var result: Bool
    var emitted: [(UInt64, UInt64)] = []
    var calls: [String] = []
  }

  static func collectGeometryValid(first: UInt64, pages: UInt64, index: UInt64) -> Bool {
    pages != 0 && pages - 1 <= UInt64.max - first && index <= (pages - 1) / 64
  }

  static func oracleCollect(
    memory: inout Memory, first: UInt64, pages: UInt64, index: UInt64,
    rearmFails: Bool, emitFails: Bool
  ) -> CollectOracle {
    var oracle = CollectOracle(result: false)
    guard collectGeometryValid(first: first, pages: pages, index: index) else { return oracle }
    let start = index * 64
    let count = pages - start < 64 ? pages - start : UInt64(64)
    let mask = count == 64 ? UInt64.max : (UInt64(1) << count) - 1
    let bits = memory.load(index) & mask
    oracle.calls.append("rearm:\(first + start):\(count)")
    if rearmFails { return oracle }
    oracle.calls.append("emit:\(index):\(bits)")
    oracle.emitted.append((index, bits))
    if emitFails { return oracle }
    memory.store(index, 0)
    oracle.result = true
    return oracle
  }

  static func collects(_ reader: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "collect")
    let first = reader.u64()
    let pages = reader.u64()
    let pattern = reader.u8()
    var actual = Memory(pattern: pattern)
    var expected = Memory(pattern: pattern)
    let dirty = DirtyPages(first: first, pages: pages)
    for operation in 0..<4 {
      let index = reader.u64()
      let control = reader.u8()
      let rearmFails = control & 1 != 0
      let emitFails = control & 2 != 0
      var emissions: [(UInt64, UInt64)] = []
      var calls: [String] = []
      let result = dirty.collectWord(
        index,
        { index in actual.load(index) },
        { start, count in
          calls.append("rearm:\(start):\(count)")
          return !rearmFails
        },
        { index, value in actual.store(index, value) },
        { index, bits in
          calls.append("emit:\(index):\(bits)")
          emissions.append((index, bits))
          return !emitFails
        })
      let oracle = oracleCollect(
        memory: &expected, first: first, pages: pages, index: index,
        rearmFails: rearmFails, emitFails: emitFails)
      evaluation.require(result == oracle.result, "collect-result-differs")
      evaluation.require(actual.accesses == expected.accesses, "collect-access-order-differs")
      evaluation.require(calls == oracle.calls, "collect-access-order-differs")
      evaluation.require(actual.written == expected.written, "collect-memory-differs")
      evaluation.require(
        emissions.map { "\($0.0):\($0.1)" } == oracle.emitted.map { "\($0.0):\($0.1)" },
        "collect-emission-differs")
      evaluation.edge("collect:\(operation):\(result):\(rearmFails):\(emitFails)")
    }
    evaluation.edge("collect:geometry:\(pages == 0):\(pages != 0 && pages - 1 <= UInt64.max - first)")
    return evaluation
  }

  static func retry(_ reader: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "retry")
    let pageSize = reader.u64()
    let ipaDelta = reader.u64()
    let failures = reader.u8()
    let trapped = reader.u8() & 1 != 0
    let large = pageSize == 16384
    let guest: UInt64 = large ? 0x20000 : 0x10000
    let fixtureLength: UInt64 = large ? 16384 : 4096
    var extent = GuestExtent()
    let mapped = extent.map(
      guest, 0, fixtureLength, 0x1_0000_0000, 0x1_0000_0000, fixtureLength, 3, 7,
      { _, _ in 1 }, { _, _, _, _ in true }, { _ in })
    guard mapped else {
      evaluation.fail("fixture-refused")
      return evaluation
    }
    if trapped {
      let trap = extent.trapWrites(
        true,
        detach: { _, _ in true }, invalidate: { _, _ in true }, install: { _, _, _, _ in true })
      guard trap else {
        evaluation.fail("fixture-refused")
        return evaluation
      }
    }

    let ipa = guest &+ (ipaDelta % (fixtureLength * 2))
    var memory = Memory(pattern: 0)
    var expectedMemory = Memory(pattern: 0)
    var calls: [String] = []
    let basePage = guest / fixtureLength
    let first = basePage - 4
    let pages = basePage + 8 - first
    let dirty = DirtyPages(first: first, pages: pages)
    var invalidations = 0
    let result = dirty.retryWrite(
      ipa: ipa, pageSize: pageSize, extent: &extent,
      load: { memory.load($0) }, store: { memory.store($0, $1) },
      detach: { start, size in
        calls.append("detach:\(start):\(size)")
        return failures & 1 == 0
      },
      invalidate: { start, size in
        invalidations += 1
        calls.append("invalidate\(invalidations):\(start):\(size)")
        return invalidations == 1 ? failures & 2 == 0 : failures & 8 == 0
      },
      install: { start, size, token, permissions in
        calls.append("install:\(start):\(size):\(token):\(permissions)")
        return failures & 4 == 0
      })

    let soundGeometry = (pageSize == 4096 || pageSize == 16384) && trapped
      && ipa >= guest && ipa - guest < pageSize
    var expectedCalls: [String] = []
    var expectedResult = false
    var expectedPhase: ExtentPhase = .mapped
    var expectedTrapped = trapped
    if soundGeometry {
      _ = oracleMark(memory: &expectedMemory, first: first, pages: pages, page: guest / pageSize, count: 1)
      expectedCalls.append("detach:\(guest):\(pageSize)")
      if failures & 1 == 0 {
        expectedPhase = .detached
        expectedCalls.append("invalidate1:\(guest):\(pageSize)")
        if failures & 2 == 0 {
          expectedCalls.append("install:\(guest):\(pageSize):1:3")
          if failures & 4 == 0 {
            expectedPhase = .quarantinedMapped
            expectedCalls.append("invalidate2:\(guest):\(pageSize)")
            if failures & 8 == 0 {
              expectedPhase = .mapped
              expectedTrapped = false
              expectedResult = true
            }
          }
        }
      }
    }
    evaluation.require(result == expectedResult, "retry-result-differs")
    evaluation.require(calls == expectedCalls, "retry-access-order-differs")
    evaluation.require(memory.written == expectedMemory.written, "retry-memory-differs")
    evaluation.require(extent.phase == expectedPhase && extent.writeTrapped == expectedTrapped,
      "retry-extent-differs")
    evaluation.edge("retry:\(result):\(soundGeometry):\(trapped):\(pageSize == 4096):\(pageSize == 16384)")
    return evaluation
  }
}
