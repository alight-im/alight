import Foundation
import LibTesseraNative
import LibTesseraTarwin
import Synchronization
import TarwinABI
import TarwinRandomCore
import TarwinTime
import Testing

// Section 10.4 with what a process really has: the machine's own counter
// under the time page, and the generation page under its random generators.

@Test func theMachineCounterNeverGoesBackAndAdvances() {
  let counter = ArchitecturalCounter()
  var last = counter.ticks()
  let first = last
  for _ in 0..<100_000 {
    let now = counter.ticks()
    #expect(now >= last)
    last = now
  }
  Thread.sleep(forTimeInterval: 0.002)
  #expect(counter.ticks() > first)
}

@Test func theTimePageReadsTheMachineCounterWithoutEnteringTheKernel() throws {
  try onEveryISA { tessera, _ in
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
    defer { page.deallocate() }
    guard let writer = TimePageWriter(freshPage: page) else {
      Issue.record("the kernel's writer refused a fresh page")
      return
    }
    // The kernel calibrates the page at the counter's present value.
    let origin = ArchitecturalCounter().ticks()
    let clocks = try #require(SystemClocks(frequency: 1_000_000_000, counter: origin))
    let published = writer.publish(clocks)
    #expect(published)
    let time = try #require(TimePage(page: UnsafeRawBufferPointer(page)))

    var last = try tessera.timeRead(.monotonic, page: time)
    let first = last
    for _ in 0..<10_000 {
      let now = try tessera.timeRead(.monotonic, page: time)
      #expect(now >= last)
      last = now
    }
    Thread.sleep(forTimeInterval: 0.002)
    #expect(try tessera.timeRead(.monotonic, page: time) > first)
    #expect(try tessera.timeRead(.boottime, page: time) >= first)
    #expect(tessera.gate.entries == 0)
  }
}

/// The kernel's side of the generation page: it owns the frame and replaces
/// the generation under the sequence word.
final class GenerationPublisher: @unchecked Sendable {
  let page: UnsafeMutableRawBufferPointer
  let words: UnsafeMutablePointer<Atomic<UInt64>>

  init(pageSize: Int = 16_384) {
    page = .allocate(byteCount: pageSize, alignment: pageSize)
    page.initializeMemory(as: UInt8.self, repeating: 0)
    words = page.baseAddress!.bindMemory(
      to: Atomic<UInt64>.self, capacity: GenerationPageLayout.wordCount)
  }
  deinit { page.deallocate() }

  var reader: GenerationPage? { GenerationPage(page: UnsafeRawBufferPointer(page)) }
  var sequence: UInt64 {
    words[GenerationPageLayout.sequence].load(ordering: .sequentiallyConsistent)
  }

  func begin() {
    words[GenerationPageLayout.sequence].store(sequence | 1, ordering: .sequentiallyConsistent)
  }
  func finish() {
    words[GenerationPageLayout.sequence].store(sequence + 1, ordering: .sequentiallyConsistent)
  }
  func publish(
    low: UInt64, high: UInt64, header: UInt64 = GenerationPageLayout.version
  ) {
    begin()
    words[GenerationPageLayout.header].store(header, ordering: .sequentiallyConsistent)
    words[GenerationPageLayout.low].store(low, ordering: .sequentiallyConsistent)
    words[GenerationPageLayout.high].store(high, ordering: .sequentiallyConsistent)
    finish()
  }
}

@Test func theGenerationPageSaysWhichMachineThisIs() throws {
  let kernel = GenerationPublisher()
  let page = try #require(kernel.reader)
  // Nothing was published: there is no generation to trust.
  #expect(page.current() == nil)
  kernel.publish(low: 0, high: 0)
  #expect(page.current() == .physical)
  kernel.publish(low: 7, high: 9)
  #expect(page.current() == .virtualMachine(low: 7, high: 9))
  // A page the kernel never finishes replacing answers nothing.
  kernel.begin()
  #expect(page.current() == nil)
  kernel.finish()
  #expect(page.current() == .virtualMachine(low: 7, high: 9))
  // A page of a layout this library does not know is not guessed at.
  kernel.publish(low: 7, high: 9, header: GenerationPageLayout.version &+ 1)
  #expect(page.current() == nil)
}

@Test func memoryThatIsNotAGenerationPageIsNotRead() {
  let kernel = GenerationPublisher()
  let whole = UnsafeRawBufferPointer(kernel.page)
  #expect(GenerationPage(page: UnsafeRawBufferPointer(rebasing: whole[8...])) == nil)
  #expect(GenerationPage(page: UnsafeRawBufferPointer(rebasing: whole[..<64])) == nil)
  #expect(GenerationPage(page: UnsafeRawBufferPointer(start: nil, count: 0)) == nil)
}

@Test func theGenerationPageFollowsTheTimePage() throws {
  for bits: UInt64 in [47, 56] {
    for size: UInt64 in [4096, 16_384] {
      let time = try #require(TimePage<ArchitecturalCounter>.address(userRangeBits: bits))
      let generation = try #require(GenerationPage.address(userRangeBits: bits, pageSize: size))
      // The next page of the shared region, inside the user range.
      #expect(generation == time + size)
      #expect(generation % size == 0)
      #expect(generation + size <= UInt64(1) << bits)
    }
  }
  #expect(GenerationPage.address(userRangeBits: 48, pageSize: 4096) == nil)
  #expect(GenerationPage.address(userRangeBits: 47, pageSize: 8192) == nil)
}

@Test func aGenerationIsNeverSeenHalfReplaced() async throws {
  let kernel = GenerationPublisher()
  kernel.publish(low: 1, high: ~1)
  let page = try #require(kernel.reader)
  let stop = Atomic<Bool>(false)
  let writer = Thread {
    var value: UInt64 = 1
    while !stop.load(ordering: .relaxed) {
      value &+= 1
      kernel.publish(low: value, high: ~value)
    }
  }
  writer.start()
  var seen = 0
  var torn = 0
  for _ in 0..<200_000 {
    guard let epoch = page.current() else { continue }
    seen += 1
    let words = epoch.wireWords
    if words.high != ~words.low { torn += 1 }
  }
  stop.store(true, ordering: .relaxed)
  while !writer.isFinished { try await Task.sleep(for: .milliseconds(1)) }
  #expect(torn == 0)
  #expect(seen > 0)
}

@Test func threadGeneratorsFollowTheGenerationPage() throws {
  try onEveryISA(raw: [TarwinCall.randomFill: 1]) { tessera, seen in
    let kernel = GenerationPublisher()
    let page = try #require(kernel.reader)
    var seedByte: UInt8 = 0
    // The kernel seeds a generator and says which generation the seed is of:
    // the one on the page.
    seen.rawAnswer = { _, words in
      seedByte &+= 1
      let seed = [UInt8](repeating: seedByte, count: 32)
      _ = seed.withUnsafeBytes { poke(words[0], from: $0) }
      return CallResult(
        first: kernel.words[GenerationPageLayout.low].load(ordering: .sequentiallyConsistent),
        second: kernel.words[GenerationPageLayout.high].load(ordering: .sequentiallyConsistent))
    }
    var generator = ThreadRandom()
    func draw(_ generator: inout ThreadRandom, _ tessera: inout LibTessera<KernelGate>)
      -> [UInt8]?
    {
      var out = [UInt8](repeating: 0xAA, count: 64)
      do {
        try out.withUnsafeMutableBytes { try generator.fill($0, kernel: &tessera, epoch: page) }
        return out
      } catch {
        // A refused draw leaves zeros, never bytes of an old generation.
        #expect(out.allSatisfy { $0 == 0 })
        return nil
      }
    }

    // Before the kernel has published a generation nothing is drawn and the
    // kernel is not asked for a seed.
    #expect(draw(&generator, &tessera) == nil)
    #expect(seen.raw.isEmpty)

    kernel.publish(low: 4, high: 2)
    let a = try #require(draw(&generator, &tessera))
    let b = try #require(draw(&generator, &tessera))
    #expect(a != b)
    #expect(seen.raw.count == 1)

    // A restore: the page changes, and the next draw is from a new seed.
    kernel.publish(low: 5, high: 2)
    let c = try #require(draw(&generator, &tessera))
    #expect(seen.raw.count == 2)
    #expect(c != a && c != b)

    // While the page is being replaced no draw succeeds.
    kernel.begin()
    #expect(draw(&generator, &tessera) == nil)
    kernel.finish()
    #expect(draw(&generator, &tessera) != nil)

    // A physical machine has generation zero and draws like any other.
    kernel.publish(low: 0, high: 0)
    #expect(draw(&generator, &tessera) != nil)
  }
}
