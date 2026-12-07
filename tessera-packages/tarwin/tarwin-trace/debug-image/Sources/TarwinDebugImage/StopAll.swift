import Synchronization

// §28.5: "it stops all CPUs while connected". The board is the protocol
// between the processor that serves the debugger and every other processor:
// the first asks for a stop and signals the others (an inter-processor
// interrupt the composition sends); each signalled processor enters `park`
// from its interrupt with the registers it was interrupted with, and stays
// there until the debugger leaves. A processor that does not answer the
// interrupt within the composition's first budget — one running with
// interrupts masked is the case a debugger exists for — is then interrupted
// once non-maskably and given a second budget; a processor that answers
// neither leaves no partly stopped machine: the stop is withdrawn whole.
// While the machine is stopped the debugger reads and writes each
// processor's registers in the board; a processor takes its registers back
// from the board when it resumes.
//
// The composition owns the memory: one slot per processor, a state word and
// the processor's register set in the debugger's byte order. The state word
// is zero while the processor is outside the stop, the stop's generation
// while it is held, and the generation with the top bit set for the few
// instructions between the processor's atomic entry and the end of its
// register copy, so a reader never takes a half-written register set for a
// held processor's and a second entry — the non-maskable signal landing
// while the maskable one's entry is still copying — is refused instead of
// counting the processor twice.
/// How a processor left `DebugStopBoard.hold`.
public enum DebugHold: UInt8, Sendable {
  /// No stop was in force; the processor was not held.
  case notStopped = 0
  /// The debugger let the machine run.
  case resumed = 1
  /// The debugger asked this processor for one instruction.
  case step = 2
}

public struct DebugStopBoard: ~Copyable {
  /// Odd while a stop is requested or held.
  private let generation = Atomic<UInt64>(0)
  private let parked = Atomic<UInt32>(0)
  /// The processor whose successful `stopAll` owns the current stop. This is
  /// evidence rather than a mutex: the generation's odd bit says whether the
  /// value may be read, while the owner lets trap and debugger composition
  /// tell the serving processor from a processor that merely joined the stop.
  private let owner = Atomic<UInt32>(UInt32.max)
  /// The held processor asked to run one step, plus one; zero when none is.
  private let stepping = Atomic<UInt32>(0)
  private let slots: UnsafeMutableRawPointer
  public let cpus: UInt32
  public let registerBytes: UInt32
  private let slotBytes: Int
  /// The state-word bit of a processor's first entry instructions: set with
  /// the stop's generation while the interrupted registers are still being
  /// copied onto the board, so the entering value is neither zero nor the
  /// generation itself.
  private static var entering: UInt64 { 1 << 63 }

  /// The memory a board for `cpus` processors needs, or nil for a machine
  /// or register set no debugger connection describes.
  public static func regionBytes(cpus: UInt32, registerBytes: UInt32) -> UInt64? {
    guard cpus >= 1, cpus <= 4096, registerBytes >= 1, registerBytes <= 1024 else { return nil }
    return UInt64(cpus) * UInt64(8 + (registerBytes + 7) & ~7)
  }

  /// `region` is eight-byte aligned, at least `regionBytes` long, and the
  /// board's alone for as long as the board exists.
  public init?(region: UnsafeMutableRawPointer, bytes: UInt64, cpus: UInt32, registerBytes: UInt32) {
    guard let needed = Self.regionBytes(cpus: cpus, registerBytes: registerBytes),
      bytes >= needed, UInt(bitPattern: region) & 7 == 0
    else { return nil }
    slots = region
    self.cpus = cpus
    self.registerBytes = registerBytes
    slotBytes = Int(8 + (registerBytes + 7) & ~7)
    var cpu: UInt32 = 0
    while cpu < cpus {
      state(cpu).initialize(to: Atomic<UInt64>(0))
      cpu += 1
    }
  }

  private func state(_ cpu: UInt32) -> UnsafeMutablePointer<Atomic<UInt64>> {
    (slots + Int(cpu) * slotBytes).assumingMemoryBound(to: Atomic<UInt64>.self)
  }

  private func register(_ cpu: UInt32, _ offset: UInt32) -> UnsafeMutablePointer<UInt8> {
    (slots + Int(cpu) * slotBytes + 8 + Int(offset)).assumingMemoryBound(to: UInt8.self)
  }

  /// Whether every processor is held.
  public var stopped: Bool { generation.load(ordering: .acquiring) & 1 == 1 }

  /// The processor that owns the current stop, or nil while no stop is in
  /// force. The answer is composition evidence after a successful `stopAll`
  /// or after another processor's trap finds the machine already stopped;
  /// concurrent observers must not use it to interpose in the stop race
  /// itself. A processor that entered `hold` because another processor's trap
  /// or connection stopped the machine is not the owner and must not serve
  /// the debugger merely because it is present on the board.
  public var stoppingProcessor: UInt32? {
    guard stopped, parked.load(ordering: .sequentiallyConsistent) == cpus - 1 else { return nil }
    let cpu = owner.load(ordering: .sequentiallyConsistent)
    return cpu < cpus ? cpu : nil
  }

  /// Processors now held in `park`.
  public var parkedProcessors: UInt32 { parked.load(ordering: .acquiring) }

  /// Stops the machine from processor `cpu`, which keeps running the stub.
  /// `registers` is that processor's own register set, `signal` interrupts
  /// one other processor, and `wait` is one bounded step of waiting that
  /// returns false when the composition will wait no longer. A processor
  /// that has not answered when the first budget ends — one running with
  /// its interrupts masked, the case a debugger exists for — is interrupted
  /// once through `force`, the composition's non-maskable signal, and the
  /// machine waits for it the second budget `forceWait` bounds. A
  /// composition without a non-maskable signal passes no `force` and the
  /// first budget is the whole wait, exactly as before. True when every
  /// other processor is held with its registers on the board. Otherwise the
  /// request is withdrawn, the processors that had stopped resume, and
  /// nothing is published: there is no partly stopped machine.
  public func stopAll(
    from cpu: UInt32, registers: (UInt32) -> UInt8, signal: (UInt32) -> Void,
    force: (UInt32) -> Void = { _ in }, wait: () -> Bool, forceWait: () -> Bool = { false }
  ) -> Bool {
    guard cpu < cpus else { return false }
    let before = generation.load(ordering: .acquiring)
    guard before & 1 == 0,
      generation.compareExchange(
        expected: before, desired: before + 1, ordering: .sequentiallyConsistent
      ).exchanged
    else { return false }
    let stop = before + 1
    // Ownership participates in the same total stop order as generation,
    // state and parked count. This is once per machine stop, not debugger or
    // trap hot-path work, so there is no reason for a weaker ordering race.
    owner.store(cpu, ordering: .sequentiallyConsistent)
    stepping.store(0, ordering: .releasing)
    var offset: UInt32 = 0
    while offset < registerBytes {
      register(cpu, offset).pointee = registers(offset)
      offset += 1
    }
    state(cpu).pointee.store(stop, ordering: .releasing)
    var other: UInt32 = 0
    while other < cpus {
      if other != cpu { signal(other) }
      other += 1
    }
    while parked.load(ordering: .acquiring) != cpus - 1 {
      if !wait() { break }
    }
    if parked.load(ordering: .acquiring) != cpus - 1 {
      // Escalate once: a processor that never took the interrupt — its
      // state word untouched — is interrupted non-maskably. One already on
      // its way in is left alone: forcing it would only make its entry
      // race the signal. The wait covers the second budget whether or not
      // any processor needed forcing, because an entry already in flight
      // when the first budget ended is a slow answer, not a failure.
      other = 0
      while other < cpus {
        if other != cpu, state(other).pointee.load(ordering: .acquiring) == 0 {
          force(other)
        }
        other += 1
      }
      while parked.load(ordering: .acquiring) != cpus - 1 {
        if !forceWait() { break }
      }
    }
    var held = parked.load(ordering: .acquiring) == cpus - 1
    // A processor still leaving an earlier stop is counted but not held.
    other = 0
    while held, other < cpus {
      if state(other).pointee.load(ordering: .acquiring) != stop { held = false }
      other += 1
    }
    if !held {
      state(cpu).pointee.store(0, ordering: .releasing)
      generation.store(stop + 1, ordering: .sequentiallyConsistent)
      // The processors that did stop are in `park`, watching the generation:
      // they leave without being signalled, so this wait ends by itself and
      // `wait` is called only for its pause.
      while parked.load(ordering: .acquiring) != 0 { _ = wait() }
      return false
    }
    return true
  }

  /// A signalled processor's stop, entered from its interrupt. `registers`
  /// reads the interrupted register set and `restore` writes it back, with
  /// whatever the debugger changed, before the interrupt returns. `relax`
  /// is one turn of the processor's wait. False when no stop is requested:
  /// the signal belonged to a stop that has ended. A composition whose
  /// debugger can step uses `hold` instead.
  public func park(
    cpu: UInt32, registers: (UInt32) -> UInt8, restore: (UInt32, UInt8) -> Void,
    relax: () -> Void
  ) -> Bool {
    hold(cpu: cpu, registers: registers, restore: restore, relax: relax) != .notStopped
  }

  /// `park`, for a processor the debugger may step. A processor enters it
  /// from the stop signal's interrupt, from the trap that ends a step, and
  /// from a breakpoint trap when another processor already stopped the
  /// machine. `.step` means the debugger asked this processor for one
  /// instruction: it returns from the trap with the registers `restore` was
  /// given, in which the step is armed, and enters `hold` again from the
  /// trap that follows. `.notStopped` from that trap means the debugger left
  /// meanwhile; the composition then takes the arming back out itself.
  public func hold(
    cpu: UInt32, registers: (UInt32) -> UInt8, restore: (UInt32, UInt8) -> Void,
    relax: () -> Void
  ) -> DebugHold {
    guard cpu < cpus else { return .notStopped }
    let stop = generation.load(ordering: .acquiring)
    guard stop & 1 == 1 else { return .notStopped }
    // Enter once, atomically. A processor's state word is zero whenever it
    // is outside every stop — each exit stores zero — so the first entrant
    // takes the slot with one compare-and-exchange and everyone else
    // leaves: a processor already held for this stop, one whose entry is
    // still copying its registers, and above all the second of the two
    // entries the maskable and the non-maskable signal can race to make.
    // Without the single exchange the second entry would count the
    // processor twice and overwrite the first entry's interrupted
    // registers with the interruption's own.
    guard state(cpu).pointee.compareExchange(
      expected: 0, desired: stop | Self.entering, ordering: .sequentiallyConsistent
    ).exchanged else { return .notStopped }
    var offset: UInt32 = 0
    while offset < registerBytes {
      register(cpu, offset).pointee = registers(offset)
      offset += 1
    }
    state(cpu).pointee.store(stop, ordering: .releasing)
    parked.add(1, ordering: .sequentiallyConsistent)
    var step = false
    while generation.load(ordering: .acquiring) == stop {
      if stepping.load(ordering: .acquiring) == cpu + 1 {
        step = true
        break
      }
      relax()
    }
    offset = 0
    while offset < registerBytes {
      restore(offset, register(cpu, offset).pointee)
      offset += 1
    }
    state(cpu).pointee.store(0, ordering: .releasing)
    parked.subtract(1, ordering: .sequentiallyConsistent)
    // Last: the stopper reads "no step asked and the processor held" as the
    // step's end, so the request goes only after the processor is not held.
    // Only its own request: a later stop may already have asked another.
    if step {
      _ = stepping.compareExchange(
        expected: cpu + 1, desired: 0, ordering: .sequentiallyConsistent)
    }
    return step ? .step : .resumed
  }

  /// Asks held processor `cpu` for one instruction, from the processor that
  /// stopped the machine. The debugger armed the step in `cpu`'s registers
  /// on the board first. Every other processor stays held. False when
  /// `cpu` is not held by the caller's stop or a step is already asked.
  public func step(cpu: UInt32, from stopper: UInt32) -> Bool {
    let stop = generation.load(ordering: .acquiring)
    guard cpu < cpus, stopper < cpus, cpu != stopper, stop & 1 == 1,
      state(stopper).pointee.load(ordering: .acquiring) == stop,
      state(cpu).pointee.load(ordering: .acquiring) == stop,
      stepping.load(ordering: .acquiring) == 0
    else { return false }
    stepping.store(cpu + 1, ordering: .releasing)
    return true
  }

  /// Whether the step asked of `cpu` has ended: the processor is held again,
  /// with the registers it trapped with on the board.
  public func stepped(cpu: UInt32) -> Bool {
    guard cpu < cpus else { return false }
    let stop = generation.load(ordering: .acquiring)
    return stop & 1 == 1 && stepping.load(ordering: .acquiring) == 0
      && state(cpu).pointee.load(ordering: .acquiring) == stop
  }

  /// The stopping processor's own step: `restore` receives its register set
  /// as the debugger left it, and the processor leaves the stub to run one
  /// instruction while every other processor stays held. It comes back with
  /// `publish`. False when `cpu` did not stop the machine.
  public func withdraw(from cpu: UInt32, restore: (UInt32, UInt8) -> Void) -> Bool {
    guard held(cpu, 0), parked.load(ordering: .acquiring) == cpus - 1 else { return false }
    var offset: UInt32 = 0
    while offset < registerBytes {
      restore(offset, register(cpu, offset).pointee)
      offset += 1
    }
    return true
  }

  /// The stopping processor back in the stub after its own step, with the
  /// registers it trapped with.
  public func publish(from cpu: UInt32, registers: (UInt32) -> UInt8) -> Bool {
    guard held(cpu, 0) else { return false }
    var offset: UInt32 = 0
    while offset < registerBytes {
      register(cpu, offset).pointee = registers(offset)
      offset += 1
    }
    return true
  }

  /// Ends the stop that processor `cpu` asked for. `restore` receives that
  /// processor's register set as the debugger left it. Returns once every
  /// held processor has left `park`, or `wait` gives up; false then. It
  /// also returns, true, when another processor has begun to stop the
  /// machine again (one that ran into a breakpoint as soon as it left):
  /// processors are then being held for that stop, and the caller is one
  /// of those it waits for.
  public func resumeAll(
    from cpu: UInt32, restore: (UInt32, UInt8) -> Void = { _, _ in }, wait: () -> Bool
  ) -> Bool {
    let stop = generation.load(ordering: .acquiring)
    guard cpu < cpus, stop & 1 == 1, state(cpu).pointee.load(ordering: .acquiring) == stop
    else { return false }
    var offset: UInt32 = 0
    while offset < registerBytes {
      restore(offset, register(cpu, offset).pointee)
      offset += 1
    }
    state(cpu).pointee.store(0, ordering: .releasing)
    generation.store(stop + 1, ordering: .sequentiallyConsistent)
    // A step asked of a processor that had not taken it yet is withdrawn.
    stepping.store(0, ordering: .releasing)
    while parked.load(ordering: .acquiring) != 0 {
      if generation.load(ordering: .acquiring) != stop + 1 { return true }
      if !wait() { return false }
    }
    return true
  }

  private func held(_ cpu: UInt32, _ offset: UInt32) -> Bool {
    guard cpu < cpus, offset < registerBytes else { return false }
    let stop = generation.load(ordering: .acquiring)
    return stop & 1 == 1 && state(cpu).pointee.load(ordering: .acquiring) == stop
  }

  /// One byte of a held processor's registers; nil when it is not held.
  public func registerByte(cpu: UInt32, offset: UInt32) -> UInt8? {
    held(cpu, offset) ? register(cpu, offset).pointee : nil
  }

  /// Changes one byte of a held processor's registers; the processor takes
  /// the change when it resumes.
  public func setRegisterByte(cpu: UInt32, offset: UInt32, _ value: UInt8) -> Bool {
    guard held(cpu, offset) else { return false }
    register(cpu, offset).pointee = value
    return true
  }
}
