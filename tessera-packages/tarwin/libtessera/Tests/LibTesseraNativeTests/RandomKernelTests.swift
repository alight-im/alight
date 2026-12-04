import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import TarwinKernelRandom
import TarwinRandomCalls
import TarwinRandomCore
import TarwinSyscall
import Testing

// The Random row of Tarwin.md section 31 on the kernel's own generator: a
// `ThreadRandom` over the generation page, seeded through the entry
// dispatcher by `RandomCalls` from a `KernelRandom` (ChaCha20 keyed from the
// boot seed and a hardware sample, reseeded with fresh samples). The test is
// the machine: it hands the kernel its boot seed and entropy samples, says
// which generation the machine has, and writes the generation page.

/// The kernel half and the machine under it.
private final class RandomKernel: KernelRandomCallContext {
  var userRange: Range<UInt64> = wholeUserRange
  private var random: KernelRandom
  /// The generation the platform reports now (trusted, read under the lock).
  private(set) var generation: RandomEpoch
  let publisher = GenerationPublisher()
  /// Every seed that left the kernel, as it was copied to the process.
  private(set) var seeds: [[UInt8]] = []

  /// `image` distinguishes machines; two kernels of one image are two
  /// copies of one snapshot.
  init?(generation: RandomEpoch, image: UInt8 = 1) {
    let boot = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
    let hardware = UnsafeMutableRawBufferPointer.allocate(byteCount: 32, alignment: 8)
    defer {
      boot.deallocate()
      hardware.deallocate()
    }
    for i in 0..<64 { boot[i] = UInt8(truncatingIfNeeded: i &* 7 &+ Int(image)) }
    for i in 0..<32 { hardware[i] = image }
    let made = KernelRandom(
      policy: .certified, bootSeed: UnsafeRawBufferPointer(boot),
      hardware: UnsafeRawBufferPointer(hardware), source: .physicalHardware,
      generation: generation)
    guard let made else { return nil }
    random = made
    self.generation = generation
    publish()
  }

  var remainingBlocks: Int { random.remainingBlocks }

  /// Spend output inside the kernel, so a boundary test does not have to
  /// enter it once for every block a sample covers.
  func drainBlocks(_ blocks: Int) -> Bool {
    guard blocks > 0, blocks <= remainingBlocks else { return false }
    var output = [UInt8](repeating: 0, count: blocks * 32)
    return output.withUnsafeMutableBytes { random.fill($0, generation: generation) }
  }

  private func publish() {
    let (low, high) = generation.wireWords
    publisher.publish(low: low, high: high)
  }

  /// The platform's entropy service delivers a checked sample.
  @discardableResult
  func reseed(with byte: UInt8) -> Bool {
    let hardware = [UInt8](repeating: byte, count: 32)
    return hardware.withUnsafeBytes {
      random.reseed(hardware: $0, source: .physicalHardware, generation: generation)
    }
  }

  /// The machine was restored from a snapshot: the platform reports another
  /// generation. The kernel replaces the page; its generator produces
  /// nothing until `reseed(with:)`.
  func restored(as generation: RandomEpoch) {
    self.generation = generation
    publish()
  }

  func freshSeed(into output: UnsafeMutableRawBufferPointer) -> RandomEpoch? {
    random.fill(output, generation: generation) ? generation : nil
  }

  func copyOut(to address: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    seeds.append(Array(bytes))
    return poke(address, from: bytes)
  }
}

private struct RandomGate: NativeGate {
  let isa: CallISA
  let kernel: RandomKernel
  var entries = 0

  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    entries += 1
    var provider = RandomCalls(context: kernel)
    var scratch = [UInt64](repeating: 0, count: 16)
    let outcome = scratch.withUnsafeMutableBufferPointer { scratch in
      dispatchCall(
        isa: isa, savedPC: 0x1010, libraryCode: 0x1000..<0x2000, userRange: kernel.userRange,
        number: number, registers: registers, scratch: scratch, provider: &provider)
    }
    guard case .returned(let result) = outcome else { return CallResult(status: 90 | 1 << 32) }
    return result
  }
}

private func onEveryISA(
  generation: RandomEpoch = .virtualMachine(low: 0x51, high: 0x7a),
  _ body: (inout LibTessera<RandomGate>, RandomKernel, GenerationPage) throws -> Void
) throws {
  for isa in [CallISA.aarch64, .x64, .rv64] {
    let kernel = try #require(RandomKernel(generation: generation))
    let page = try #require(kernel.publisher.reader)
    var tessera = LibTessera(gate: RandomGate(isa: isa, kernel: kernel))
    try body(&tessera, kernel, page)
  }
}

/// One draw. Nil when it was refused, after checking that a refused draw
/// leaves zeros and never bytes of an earlier state.
private func draw(
  _ generator: inout ThreadRandom, _ tessera: inout LibTessera<RandomGate>, _ page: GenerationPage,
  count: Int = 48
) -> [UInt8]? {
  var out = [UInt8](repeating: 0xA5, count: count)
  do {
    try out.withUnsafeMutableBytes { try generator.randomFill($0, kernel: &tessera, epoch: page) }
    return out
  } catch {
    #expect(out.allSatisfy { $0 == 0 })
    return nil
  }
}

@Suite struct RandomKernelTests {
  @Test func aThreadDrawsTheStreamOfTheSeedTheKernelGaveIt() throws {
    try onEveryISA { tessera, kernel, page in
      var generator = ThreadRandom()
      let first = try #require(draw(&generator, &tessera, page))
      let second = try #require(draw(&generator, &tessera, page, count: 200))
      let third = try #require(draw(&generator, &tessera, page, count: 1))
      // One seed for all of them: the kernel was entered once.
      #expect(tessera.gate.entries == 1)
      #expect(kernel.seeds.count == 1)
      #expect(first != Array(second[..<48]))

      // The same seed in the kernel's own per-thread state gives the same
      // bytes: nothing else goes into a thread's output.
      var reference = ThreadRandomState()
      let seeded = kernel.seeds[0].withUnsafeBytes {
        reference.replace(seed: $0, at: kernel.generation)
      }
      #expect(seeded)
      for drawn in [first, second, third] {
        var expected = [UInt8](repeating: 0, count: drawn.count)
        let filled = expected.withUnsafeMutableBytes {
          reference.fill($0, current: kernel.generation)
        }
        #expect(filled)
        #expect(expected == drawn)
      }
      // The seed itself is never output.
      #expect(Array(first[..<32]) != kernel.seeds[0])
    }
  }

  @Test func everyThreadGetsItsOwnSeed() throws {
    try onEveryISA { tessera, kernel, page in
      var one = ThreadRandom()
      var two = ThreadRandom()
      let a = try #require(draw(&one, &tessera, page))
      let b = try #require(draw(&two, &tessera, page))
      #expect(a != b)
      #expect(kernel.seeds.count == 2)
      #expect(kernel.seeds[0] != kernel.seeds[1])
      // Each goes on from its own seed without the kernel.
      #expect(draw(&one, &tessera, page) != nil)
      #expect(draw(&two, &tessera, page) != nil)
      #expect(tessera.gate.entries == 2)
    }
  }

  @Test func anEmptyDrawAsksNothing() throws {
    try onEveryISA { tessera, _, page in
      var generator = ThreadRandom()
      try generator.randomFill(
        UnsafeMutableRawBufferPointer(start: nil, count: 0), kernel: &tessera, epoch: page)
      #expect(tessera.gate.entries == 0)
    }
  }

  @Test func aPhysicalMachineSeedsItsThreads() throws {
    try onEveryISA(generation: .physical) { tessera, kernel, page in
      #expect(page.current() == .physical)
      var generator = ThreadRandom()
      let a = try #require(draw(&generator, &tessera, page))
      let b = try #require(draw(&generator, &tessera, page))
      #expect(a != b)
      #expect(a.contains { $0 != 0 })
      #expect(tessera.gate.entries == 1)
    }
  }

  @Test func aRestoredMachineGivesNothingUntilTheKernelHasFreshEntropy() throws {
    try onEveryISA { tessera, kernel, page in
      var generator = ThreadRandom()
      let before = try #require(draw(&generator, &tessera, page))
      #expect(tessera.gate.entries == 1)

      // The snapshot is restored. The thread's state is of the old
      // generation, so it asks for a seed; the kernel's generator is too
      // and has nothing to give.
      kernel.restored(as: .virtualMachine(low: 0x52, high: 0x7a))
      #expect(draw(&generator, &tessera, page) == nil)
      #expect(tessera.gate.entries == 2)
      #expect(kernel.seeds.count == 1)
      // It stays so, and each refusal is the kernel's.
      #expect(draw(&generator, &tessera, page) == nil)
      #expect(tessera.gate.entries == 3)

      // A fresh sample reaches the kernel: the thread is seeded anew.
      #expect(kernel.reseed(with: 0xC3))
      let after = try #require(draw(&generator, &tessera, page))
      #expect(kernel.seeds.count == 2)
      #expect(kernel.seeds[0] != kernel.seeds[1])
      #expect(after != before)
      #expect(draw(&generator, &tessera, page) != nil)
      #expect(tessera.gate.entries == 4)
    }
  }

  @Test func twoCopiesOfOneSnapshotShareNoOutput() throws {
    for isa in [CallISA.aarch64, .x64, .rv64] {
      // Two machines in the same state, thread generators included: the
      // snapshot and its copy. Left alone they would draw the same bytes.
      let generation = RandomEpoch.virtualMachine(low: 9, high: 4)
      let kernelA = try #require(RandomKernel(generation: generation))
      let kernelB = try #require(RandomKernel(generation: generation))
      let pageA = try #require(kernelA.publisher.reader)
      let pageB = try #require(kernelB.publisher.reader)
      var a = LibTessera(gate: RandomGate(isa: isa, kernel: kernelA))
      var b = LibTessera(gate: RandomGate(isa: isa, kernel: kernelB))
      var threadA = ThreadRandom()
      var threadB = ThreadRandom()
      let sameA = try #require(draw(&threadA, &a, pageA))
      let sameB = try #require(draw(&threadB, &b, pageB))
      #expect(sameA == sameB)

      // Each is resumed as a machine of its own.
      kernelA.restored(as: .virtualMachine(low: 10, high: 4))
      kernelB.restored(as: .virtualMachine(low: 11, high: 4))
      #expect(kernelA.reseed(with: 0x11))
      #expect(kernelB.reseed(with: 0x22))
      let apartA = try #require(draw(&threadA, &a, pageA))
      let apartB = try #require(draw(&threadB, &b, pageB))
      #expect(apartA != apartB)
      #expect(kernelA.seeds.last != kernelB.seeds.last)
      // Neither goes on with the stream they shared.
      var shared = ThreadRandomState()
      let seeded = kernelA.seeds[0].withUnsafeBytes { shared.replace(seed: $0, at: generation) }
      #expect(seeded)
      var skipped = [UInt8](repeating: 0, count: sameA.count)
      var next = [UInt8](repeating: 0, count: apartA.count)
      skipped.withUnsafeMutableBytes { _ = shared.fill($0, current: generation) }
      next.withUnsafeMutableBytes { _ = shared.fill($0, current: generation) }
      #expect(skipped == sameA)
      #expect(next != apartA && next != apartB)
    }
  }

  @Test func aSeedOfAnotherGenerationThanThePageIsNotUsed() throws {
    try onEveryISA { tessera, kernel, page in
      var generator = ThreadRandom()
      // The kernel has moved to the restored machine's generation and has
      // its entropy, but the page a process reads still shows the old one.
      kernel.restored(as: .virtualMachine(low: 0x60, high: 1))
      #expect(kernel.reseed(with: 0x3C))
      kernel.publisher.publish(low: 0x51, high: 0x7a)
      #expect(draw(&generator, &tessera, page) == nil)
      #expect(kernel.seeds.count == 1)
      // Once the page says what the kernel seeds for, the draw succeeds
      // from a seed of its own, not the one it had to drop.
      kernel.publisher.publish(low: 0x60, high: 1)
      #expect(draw(&generator, &tessera, page) != nil)
      #expect(kernel.seeds.count == 2)
      #expect(kernel.seeds[0] != kernel.seeds[1])
    }
  }

  @Test func theKernelSeedsNoMoreThreadsThanItsEntropyCovers() throws {
    try onEveryISA { tessera, kernel, page in
      // Spend all but one block inside the kernel. The last one is spent by
      // a thread's seed, which is the boundary the call enforces.
      #expect(kernel.remainingBlocks > 1)
      #expect(kernel.drainBlocks(kernel.remainingBlocks - 1))
      #expect(kernel.remainingBlocks == 1)
      var generator = ThreadRandom()
      #expect(draw(&generator, &tessera, page, count: 8) != nil)
      #expect(kernel.remainingBlocks == 0)
      #expect(kernel.seeds.count == 1)

      // A new thread is refused until the next sample arrives.
      var late = ThreadRandom()
      #expect(draw(&late, &tessera, page) == nil)
      #expect(kernel.seeds.count == 1)
      #expect(kernel.reseed(with: 0x77))
      #expect(draw(&late, &tessera, page) != nil)
      #expect(kernel.seeds.count == 2)
    }
  }

  @Test func aSeedTheKernelCannotDeliverSeedsNothing() throws {
    try onEveryISA { tessera, kernel, page in
      // The process's memory lies outside what the kernel may write.
      kernel.userRange = 0x1000..<0x2000
      var generator = ThreadRandom()
      #expect(draw(&generator, &tessera, page) == nil)
      #expect(kernel.seeds.isEmpty)
      kernel.userRange = wholeUserRange
      #expect(draw(&generator, &tessera, page) != nil)
      #expect(kernel.seeds.count == 1)
    }
  }
}
