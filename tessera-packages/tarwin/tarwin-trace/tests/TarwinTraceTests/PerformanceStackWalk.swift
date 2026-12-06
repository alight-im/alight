import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

@testable import TarwinTrace

private func walkFramePCs(
  _ walker: PerformanceFrameWalker, first: UInt64, words: [UInt64: UInt64]
) -> [UInt64] {
  var pcs: [UInt64] = []
  var frame = first
  while frame != 0 {
    guard let stepped = walker.sampleStep(frame, readWord: { words[$0] }) else { break }
    pcs.append(stepped.pc)
    frame = stepped.next
  }
  return pcs
}

@Test func x64FrameWalkerReadsTheArchitecturalChainInCallerOrder() throws {
  let memory = try #require(PerformanceMemoryRange(base: 0x1000, end: 0x2000))
  let walker = PerformanceFrameWalker(layout: .x64, memory: memory)
  let words: [UInt64: UInt64] = [
    0x1000: 0x1080, 0x1008: 0xccc,
    0x1080: 0x1100, 0x1088: 0xbbb,
    0x1100: 0, 0x1108: 0xaaa,
  ]
  #expect(walkFramePCs(walker, first: 0x1000, words: words) == [0xccc, 0xbbb, 0xaaa])
}

@Test func aarch64FrameWalkerUsesTheSameCanonicalPositiveLinkShape() throws {
  let memory = try #require(PerformanceMemoryRange(base: 0x1000, end: 0x2000))
  let walker = PerformanceFrameWalker(layout: .aarch64, memory: memory)
  let words: [UInt64: UInt64] = [
    0x1000: 0x1080, 0x1008: 0xccc,
    0x1080: 0x1100, 0x1088: 0xbbb,
    0x1100: 0, 0x1108: 0xaaa,
  ]
  #expect(walkFramePCs(walker, first: 0x1000, words: words) == [0xccc, 0xbbb, 0xaaa])
}

@Test func rv64FrameWalkerReadsLinksBelowTheFramePointer() throws {
  let memory = try #require(PerformanceMemoryRange(base: 0x1000, end: 0x2000))
  let walker = PerformanceFrameWalker(layout: .rv64, memory: memory)
  // Build the exact rv64 records explicitly rather than adapting the x64
  // shape: frame 0x1010 links through 0x1000/0x1008, frame 0x1090 through
  // 0x1080/0x1088 and outer frame 0x1110 through 0x1100/0x1108.
  let exact: [UInt64: UInt64] = [
    0x1000: 0x1090, 0x1008: 0xccc,
    0x1080: 0x1110, 0x1088: 0xbbb,
    0x1100: 0, 0x1108: 0xaaa,
  ]
  #expect(walkFramePCs(walker, first: 0x1010, words: exact) == [0xccc, 0xbbb, 0xaaa])
}

@Test func aMisalignedFramePointerIsNotChainEvidence() throws {
  let memory = try #require(PerformanceMemoryRange(base: 0x1000, end: 0x2000))
  let walker = PerformanceFrameWalker(layout: .x64, memory: memory)
  #expect(walker.step(0x1008, readWord: { _ in 0 }) == .invalid)
}

@Test func aFramePartlyOutsideItsStackRangeIsNotChainEvidence() throws {
  let memory = try #require(PerformanceMemoryRange(base: 0x1000, end: 0x100f))
  let walker = PerformanceFrameWalker(layout: .x64, memory: memory)
  #expect(walker.step(0x1000, readWord: { _ in 1 }) == .invalid)
}

@Test func aNonMonotonicCallerLinkTruncatesBeforeItsPCIsEvidence() throws {
  let memory = try #require(PerformanceMemoryRange(base: 0x1000, end: 0x2000))
  let walker = PerformanceFrameWalker(layout: .x64, memory: memory)
  let words: [UInt64: UInt64] = [0x1080: 0x1000, 0x1088: 0xccc]
  #expect(walker.step(0x1080, readWord: { words[$0] }) == .invalid)
}

@Test func theOutermostFrameStillContributesItsReturnPC() throws {
  let memory = try #require(PerformanceMemoryRange(base: 0x1000, end: 0x2000))
  let walker = PerformanceFrameWalker(layout: .x64, memory: memory)
  let words: [UInt64: UInt64] = [0x1000: 0, 0x1008: 0xaaa]
  #expect(walker.step(0x1000, readWord: { words[$0] }) == .frame(next: 0, pc: 0xaaa))
}

@Test func returnStackIndexesFromNewestTowardsOlderHigherEntries() throws {
  let memory = try #require(PerformanceMemoryRange(base: 0x2000, end: 0x3000))
  let stack = try #require(PerformanceReturnStack(memory: memory, newestPointer: 0x2fe8))
  let words: [UInt64: UInt64] = [0x2fe8: 0xddd, 0x2ff0: 0xeee]
  #expect((0...2).map { stack.pc(at: UInt64($0), readWord: { words[$0] }) } == [0xddd, 0xeee, nil])
}

@Test func anEmptyReturnStackEndsAtItsTopWithoutReadingTheGuard() throws {
  let memory = try #require(PerformanceMemoryRange(base: 0x2000, end: 0x3000))
  let stack = try #require(PerformanceReturnStack(memory: memory, newestPointer: 0x3000))
  #expect(stack.pc(at: 0, readWord: { _ in 0xddd }) == nil)
}

@Test func returnStackIterationIsCappedAtTheSampleChainCapacity() throws {
  let memory = try #require(PerformanceMemoryRange(base: 0x2000, end: 0x4000))
  let stack = try #require(PerformanceReturnStack(memory: memory, newestPointer: 0x2000))
  #expect(
    stack.pc(at: PerformanceSampleLayout.callersPerChain, readWord: { _ in 0xddd }) == nil)
}

@Test func deepFrameChainsCostNoMoreLinkReadsAfterTheCanonicalSampleCap() throws {
  func reads(depth: Int) throws -> Int {
    let memory = try #require(PerformanceMemoryRange(base: 0x1000, end: 0x1000 + UInt64(depth + 2) * 0x20))
    let walker = PerformanceFrameWalker(layout: .x64, memory: memory)
    var words: [UInt64: UInt64] = [:]
    for index in 0..<depth {
      let frame = 0x1000 + UInt64(index) * 0x10
      words[frame] = index + 1 == depth ? 0 : frame + 0x10
      words[frame + 8] = 0x5000 + UInt64(index)
    }
    var bytes = [UInt8](repeating: 0, count: Int(PerformanceSampleLayout.recordBytes))
    var reads = 0
    let length = writePerformanceSample(
      1, 2, backend: .framePointer, sampledPC: 0x4000, firstFrame: 0x1000,
      frameStep: { frame in
        walker.sampleStep(frame) { address in
          reads += 1
          return words[address]
        }
      },
      shadowPC: { _ in nil }, capacity: UInt64(bytes.count),
      write: { bytes[Int($0)] = $1; return true })
    try #require(length != 0)
    return reads
  }
  let shallow = try reads(depth: 256)
  let deep = try reads(depth: 4096)
  #expect(shallow == deep)
}


private func stackWalkBenchmarkNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Scale benchmark for §28.3 frame-chain capture. Serialization stops at the
/// canonical sample cap, so once a chain is deeper than that cap additional
/// stack history must not add reads or time to one counter interrupt.
@Test func deepFrameChainSerializationTimeStaysFlat() throws {
  func cost(depth: Int) throws -> Double {
    let memory = try #require(
      PerformanceMemoryRange(base: 0x1000, end: 0x1000 + UInt64(depth + 2) * 0x20))
    let walker = PerformanceFrameWalker(layout: .x64, memory: memory)
    var words: [UInt64: UInt64] = [:]
    for index in 0..<depth {
      let frame = 0x1000 + UInt64(index) * 0x10
      words[frame] = frame + 0x10
      words[frame + 8] = 0x5000 + UInt64(index)
    }
    var bytes = [UInt8](repeating: 0, count: Int(PerformanceSampleLayout.recordBytes))
    var best = UInt64.max
    for _ in 0..<4 {
      let started = stackWalkBenchmarkNanoseconds()
      for round in 0..<128 {
        let length = writePerformanceSample(
          UInt64(round + 1), 2, backend: .framePointer, sampledPC: 0x4000,
          firstFrame: 0x1000,
          frameStep: { frame in
            walker.sampleStep(frame, readWord: { words[$0] })
          },
          shadowPC: { _ in nil }, capacity: UInt64(bytes.count),
          write: { bytes[Int($0)] = $1; return true })
        try #require(length != 0)
      }
      best = min(best, stackWalkBenchmarkNanoseconds() - started)
    }
    let each = Double(best) / 128
    print("performance frame walk depth \(depth): \(each) ns/sample")
    return each
  }

  let shallow = try cost(depth: 256)
  let deep = try cost(depth: 4096)
  #expect(deep <= shallow * 4 + 20_000)
}
