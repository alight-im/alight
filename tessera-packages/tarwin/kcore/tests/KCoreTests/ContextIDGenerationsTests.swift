import Foundation
import KCore
import Testing

/// An allocator with its storage, and `count` address spaces.
private final class Machine: @unchecked Sendable {
  let bits: UnsafeMutableBufferPointer<UInt64>
  let processors: UnsafeMutablePointer<ContextIDProcessorState>
  let contexts: UnsafeMutablePointer<KernelContextID>
  let allocator: UnsafeMutablePointer<ContextIDGenerations>
  let cpus: Int
  let count: Int
  private var made_ = false

  init?(cpus: Int, capacity: Int, first: Int = 0, contexts count: Int) {
    bits = .allocate(capacity: ContextIDGenerations.bitmapWords(capacity: max(capacity, 1)))
    processors = .allocate(capacity: max(cpus, 1))
    for cpu in 0..<max(cpus, 1) { (processors + cpu).initialize(to: ContextIDProcessorState()) }
    contexts = .allocate(capacity: max(count, 1))
    for index in 0..<max(count, 1) { (contexts + index).initialize(to: KernelContextID()) }
    allocator = .allocate(capacity: 1)
    self.cpus = cpus
    self.count = count
    guard
      let made = ContextIDGenerations(
        bits: bits, processors: processors, processorCount: cpus, capacity: capacity,
        firstIdentifier: first)
    else { return nil }  // `deinit` still runs and frees the storage.
    allocator.initialize(to: made)
    made_ = true
  }

  deinit {
    if made_ { allocator.deinitialize(count: 1) }
    allocator.deallocate()
    bits.deallocate()
    processors.deallocate()
    contexts.deallocate()
  }

  func run(_ context: Int, on cpu: Int, examined: UnsafeMutablePointer<Int>? = nil)
    -> ContextIDAssignment
  {
    allocator.pointee.assign(contexts[context], cpu: cpu, pause: {}, examined: examined)
  }
}

/// One CPU's translation cache as the hardware keeps it: for each identifier,
/// the address space whose translations are cached under it.
private struct ModelTLB {
  var owner: [UInt16: Int] = [:]

  /// Install `assignment` for `context`. False when translations of another
  /// address space are still cached under the identifier: the new address
  /// space would then run on the other's memory.
  mutating func install(_ assignment: ContextIDAssignment, context: Int) -> Bool {
    if assignment.flushLocal { owner.removeAll(keepingCapacity: true) }
    if let cached = owner[assignment.identifier], cached != context { return false }
    owner[assignment.identifier] = context
    return true
  }
}

@Test func contextIDStorageIsCheckedBeforeUse() {
  // As many CPUs as identifiers: a new generation could have none to give.
  #expect(Machine(cpus: 4, capacity: 4, contexts: 1) == nil)
  #expect(Machine(cpus: 4, capacity: 6, first: 2, contexts: 1) == nil)
  #expect(Machine(cpus: 1, capacity: 5, first: 5, contexts: 1) == nil)
  #expect(Machine(cpus: 1, capacity: 5, first: Int.max, contexts: 1) == nil)
  #expect(Machine(cpus: 0, capacity: 16, contexts: 1) == nil)
  #expect(Machine(cpus: 1, capacity: 65537, contexts: 1) == nil)
  #expect(Machine(cpus: 4, capacity: 5, contexts: 1) != nil)
  let bits = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 3)
  let state = UnsafeMutablePointer<ContextIDProcessorState>.allocate(capacity: 1)
  state.initialize(to: ContextIDProcessorState())
  defer {
    bits.deallocate()
    state.deallocate()
  }
  #expect(ContextIDGenerations.bitmapWords(capacity: 65) == 4)
  #expect(ContextIDGenerations.bitmapWords(capacity: 65536) == 2048)
  #expect(ContextIDGenerations.bitmapWords(capacity: 0) == 0)
  #expect(ContextIDGenerations.bitmapWords(capacity: -1) == 0)
  #expect(ContextIDGenerations.bitmapWords(capacity: 65537) == 0)
  #expect(ContextIDGenerations.bitmapWords(capacity: Int.max) == 0)
  // 65 identifiers need two bitmaps of two words.
  let short = ContextIDGenerations(
    bits: bits, processors: state, processorCount: 1, capacity: 65) == nil
  #expect(short)
}

@Test func anAddressSpaceKeepsItsIdentifierWithinAGeneration() throws {
  let machine = try #require(Machine(cpus: 2, capacity: 8, first: 1, contexts: 4))
  let never = machine.contexts[0].assigned() == nil
  #expect(never)
  var seen: [UInt16] = []
  for context in 0..<4 {
    let first = machine.run(context, on: 0)
    #expect(first.generation == 1)
    // The very first switch of a CPU owes nothing: nothing is cached yet
    // that the allocator handed out.
    #expect(!first.flushLocal)
    #expect(!seen.contains(first.identifier))
    #expect(first.identifier >= 1 && first.identifier < 8)
    seen.append(first.identifier)
  }
  #expect(seen == [1, 2, 3, 4])
  for round in 0..<3 {
    for context in 0..<4 {
      let again = machine.run(context, on: (round + context) % 2)
      #expect(again.identifier == seen[context] && again.generation == 1 && !again.flushLocal)
      let stored = machine.contexts[context].assigned()
      #expect(stored?.identifier == seen[context] && stored?.generation == 1)
    }
  }
  let generation = machine.allocator.pointee.currentGeneration()
  #expect(generation == 1)
}

@Test func aNewGenerationKeepsRunningIdentifiersAndMakesEveryCPUFlushOnce() throws {
  // Identifiers 0...3, two CPUs.
  let machine = try #require(Machine(cpus: 2, capacity: 4, contexts: 6))
  for context in 0..<4 { #expect(machine.run(context, on: 0).identifier == UInt16(context)) }
  // CPU 0 runs context 3 (identifier 3), CPU 1 runs context 1 (identifier 1).
  #expect(machine.run(1, on: 1).identifier == 1)

  // A fifth address space finds no identifier: generation 2 starts on CPU 0.
  let fifth = machine.run(4, on: 0)
  #expect(fifth.generation == 2 && fifth.flushLocal)
  // Identifiers 1 and 3 stay with what the CPUs were running.
  #expect(fifth.identifier == 0)
  let sixth = machine.run(5, on: 0)
  #expect(sixth.generation == 2 && sixth.identifier == 2 && !sixth.flushLocal)

  // CPU 1 was running context 1 across the start: it keeps identifier 1 in
  // the new generation, and flushes once before it installs anything.
  let kept = machine.run(1, on: 1)
  #expect(kept.identifier == 1 && kept.generation == 2 && kept.flushLocal)
  let settled = machine.run(1, on: 1)
  #expect(settled.identifier == 1 && !settled.flushLocal)
  // So does context 3, which CPU 0 was running.
  let other = machine.run(3, on: 1)
  #expect(other.identifier == 3 && other.generation == 2 && !other.flushLocal)

  // Context 0 was not running anywhere: its identifier went to context 4,
  // and with all four taken it starts generation 3.
  let displaced = machine.run(0, on: 0)
  #expect(displaced.generation == 3 && displaced.flushLocal)
  let generation = machine.allocator.pointee.currentGeneration()
  #expect(generation == 3)
}

@Test func aCPUThatSleepsThroughGenerationsStillOwnsWhatItRuns() throws {
  let machine = try #require(Machine(cpus: 2, capacity: 4, contexts: 40))
  // CPU 1 runs context 0 and then does not switch for many generations.
  let parked = machine.run(0, on: 1)
  var tlb = ModelTLB()
  let cached = tlb.install(parked, context: 0)
  #expect(cached)
  var last: UInt64 = 1
  for context in 1..<40 {
    let assignment = machine.run(context, on: 0)
    // Nothing else is ever given the parked CPU's identifier.
    #expect(assignment.identifier != parked.identifier)
    last = assignment.generation
  }
  #expect(last > 5)
  // When it switches again it flushes once, and context 0 still has its
  // identifier, now in the current generation.
  let woken = machine.run(0, on: 1)
  #expect(woken.identifier == parked.identifier && woken.generation == last && woken.flushLocal)
  let reinstalled = tlb.install(woken, context: 0)
  #expect(reinstalled)
}

@Test func aFlushTheCPUDidForItsOwnReasonsPaysTheOneOwed() throws {
  let machine = try #require(Machine(cpus: 2, capacity: 3, contexts: 4))
  for context in 0..<4 { _ = machine.run(context, on: 0) }
  let generation = machine.allocator.pointee.currentGeneration()
  #expect(generation == 2)
  machine.allocator.pointee.localFlushDone(cpu: 1)
  let first = machine.run(0, on: 1)
  #expect(!first.flushLocal)
}

@Test func noCPUEverRunsOnAnotherAddressSpacesCachedTranslations() throws {
  // Few identifiers, many address spaces: generations turn over constantly.
  for (cpus, capacity, first) in [(1, 2, 0), (3, 5, 1), (4, 16, 0), (8, 70, 3)] {
    let machine = try #require(Machine(cpus: cpus, capacity: capacity, first: first, contexts: 200))
    var tlbs = [ModelTLB](repeating: ModelTLB(), count: cpus)
    var running = [Int?](repeating: nil, count: cpus)
    var random = SystemRandomNumberGenerator()
    for _ in 0..<60_000 {
      let cpu = Int.random(in: 0..<cpus, using: &random)
      // Mostly a small working set, sometimes anything.
      let context =
        Bool.random(using: &random)
        ? Int.random(in: 0..<capacity, using: &random) % 200
        : Int.random(in: 0..<200, using: &random)
      let assignment = machine.run(context, on: cpu)
      #expect(Int(assignment.identifier) >= first && Int(assignment.identifier) < capacity)
      guard tlbs[cpu].install(assignment, context: context) else {
        Issue.record("CPU \(cpu) installed identifier \(assignment.identifier) over another's")
        return
      }
      running[cpu] = context
      // Two CPUs running different address spaces never share an identifier
      // of the same generation.
      for other in 0..<cpus where other != cpu {
        guard let theirs = running[other], theirs != context,
          let word = machine.contexts[theirs].assigned()
        else { continue }
        if word.identifier == assignment.identifier && word.generation == assignment.generation {
          Issue.record("identifier \(word.identifier) names two running address spaces")
          return
        }
      }
    }
    let generation = machine.allocator.pointee.currentGeneration()
    #expect(generation > 10)
  }
}

@Test func concurrentCPUsNeverInstallOverAnotherAddressSpace() throws {
  let cpus = 4
  let machine = try #require(Machine(cpus: cpus, capacity: 12, contexts: 64))
  let failures = UnsafeMutablePointer<Int>.allocate(capacity: cpus)
  let switches = UnsafeMutablePointer<Int>.allocate(capacity: cpus)
  failures.initialize(repeating: 0, count: cpus)
  switches.initialize(repeating: 0, count: cpus)
  defer {
    failures.deallocate()
    switches.deallocate()
  }
  nonisolated(unsafe) let failed = failures
  nonisolated(unsafe) let counted = switches
  let group = DispatchGroup()
  for cpu in 0..<cpus {
    group.enter()
    Thread.detachNewThread {
      var tlb = ModelTLB()
      var random = SystemRandomNumberGenerator()
      for step in 0..<150_000 {
        // Each CPU has its own favourites and sometimes runs a shared one.
        let context =
          step % 7 == 0
          ? Int.random(in: 0..<64, using: &random)
          : cpu * 3 + Int.random(in: 0..<3, using: &random)
        let assignment = machine.run(context, on: cpu)
        if !tlb.install(assignment, context: context) { failed[cpu] += 1 }
        counted[cpu] += 1
      }
      group.leave()
    }
  }
  group.wait()
  for cpu in 0..<cpus {
    #expect(failures[cpu] == 0)
    #expect(switches[cpu] == 150_000)
  }
  let generation = machine.allocator.pointee.currentGeneration()
  #expect(generation > 100)
}

/// The benchmark of the operation (work, not wall time, so that it holds on
/// a loaded machine): what a switch looks at does not follow the number of
/// address spaces, and a generation's start is paid for by the identifiers
/// it hands out.
@Test func switchCostDoesNotFollowTheNumberOfAddressSpaces() throws {
  let cpus = 64
  var perSwitch: [Double] = []
  for count in [70_000, 280_000, 1_120_000] {
    let machine = try #require(Machine(cpus: cpus, capacity: 65536, contexts: count))
    var examined = 0
    var switches = 0
    // Every address space runs once (the worst case: no switch stays within
    // its generation), on CPUs in turn.
    for context in 0..<count {
      _ = machine.run(context, on: context % cpus, examined: &examined)
      switches += 1
    }
    perSwitch.append(Double(examined) / Double(switches))

    // Within a generation a switch looks at nothing at all.
    let generation = machine.allocator.pointee.currentGeneration()
    var within = 0
    for context in (count - 1000)..<count {
      let assignment = machine.run(context, on: 0, examined: &within)
      #expect(assignment.generation == generation)
    }
    #expect(within == 0)
  }
  // 16 times the address spaces, the same work per switch: about one
  // bitmap word per new identifier, plus the generation starts.
  #expect(perSwitch[0] < 1.2)
  #expect(perSwitch[2] < 1.2)
  #expect(abs(perSwitch[2] - perSwitch[0]) < 0.05)

  // Address spaces returning in later generations, their identifiers long
  // given away: the same work, because the CPUs are searched only for an
  // identifier one of them kept (64 of 65,536 here).
  let large = try #require(Machine(cpus: cpus, capacity: 65536, contexts: 140_000))
  var returning = 0
  for round in 0..<3 {
    for context in 0..<140_000 {
      _ = large.run(context, on: (context + round) % cpus, examined: &returning)
    }
  }
  #expect(Double(returning) / 420_000 < 1.3)

  // The smallest identifier space with that many CPUs (8-bit ASIDs): a
  // quarter of the identifiers are kept at each generation start, so one
  // returning address space in four searches the 64 CPUs, and a generation
  // start (8 words and 64 CPUs) is shared by at least 192 identifiers.
  let small = try #require(Machine(cpus: cpus, capacity: 256, contexts: 2000))
  var examined = 0
  for round in 0..<20 {
    for context in 0..<2000 {
      _ = small.run(context, on: (context + round) % cpus, examined: &examined)
    }
  }
  #expect(Double(examined) / 40_000 < 24)
}
