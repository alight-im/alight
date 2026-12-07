import TarwinTime

/// The architecture-supplied access one x64 virtual CPU has to its raw
/// counter and host-published scaling record. Implementations are CPU-local
/// evidence sources: `clockLane` is the registered pvclock lane of the CPU on
/// which the adapter runs, `readRawCounter` reads that CPU's architectural
/// counter, and `memoryBarrier` is the architecture's load barrier. The port
/// stores no Swift closure context, so embedded compositions can implement it
/// with direct veneer calls and a pinned lane.
public protocol DeepParavirtualX64Port {
  /// The lane binding the 32-byte host-published scaling record to its owning
  /// virtual CPU. Its memory must remain pinned, readable and registered with
  /// the host for the adapter's life.
  @_semantics("tarwin.context.any")
  var clockLane: X64ParavirtualClockLane { get }
  /// The already-detected hypervisor feature evidence. Clock presence and
  /// machine stability are required before any record is consumed.
  @_semantics("tarwin.context.any")
  var hypervisor: ParavirtualHypervisor { get }
  /// Read the architectural counter on the calling virtual CPU.
  @_semantics("tarwin.context.any")
  func readRawCounter() -> UInt64
  /// Emit the load barrier required by the pvclock sequence protocol.
  @_semantics("tarwin.context.any")
  func memoryBarrier()
}

/// A deep comparator surface that translates the synthetic one-nanosecond
/// paravirtual clock domain back into exact x64 architectural counter words.
///
/// `SystemClocks` and `DeepTicklessCPU` operate on synthetic nanoseconds when
/// a guest uses `ParavirtualSystemClockBootstrap`; the underlying x64
/// comparator still needs a raw TSC-deadline word. This adapter performs that
/// boundary conversion in the same proven scale epoch as the read. It never
/// rounds the host's rational frequency into a hertz value. Deadline words
/// use the minimum counter value whose forward conversion reaches the target,
/// so the comparator cannot fire early; exactness remains visible in the
/// arithmetic but the hardware contract only needs the no-early-fire value.
///
/// Every operation rereads the scaling record with the counter rendezvous.
/// A torn, changing or missing record, absent clock/stability evidence, an
/// unrepresentable synthetic word or an out-of-domain inverse refuses the
/// operation. A read failure returns the reserved zero word, which is below
/// every valid synthetic clock origin and therefore makes the kernel clock
/// unreadable instead of manufacturing time. Programming a target already
/// reached in the newly sampled scale epoch programs the sampled counter for
/// immediate delivery rather than dropping the timer.
public struct DeepParavirtualX64TimerHardware<
  Port: DeepParavirtualX64Port,
  Architectural: DeepDeadlineTimerHardware
>: DeepDeadlineTimerHardware {
  private let port: Port
  /// The CPU-local architectural comparator beneath the conversion boundary.
  /// It remains visible for composition diagnostics and tests, but mutations
  /// must go through this adapter so raw compare words cannot bypass inverse
  /// conversion.
  public private(set) var architectural: Architectural

  /// Construct the conversion boundary. The caller of this unsafe initializer
  /// vouches that `port.clockLane` remains pinned, readable and registered
  /// with the host for the adapter's whole lifetime, and that the adapter is
  /// used only on the virtual CPU owning both the lane and comparator.
  /// Positive clock and stable-clock hypervisor evidence is required before
  /// construction; the per-read stable record flag is checked on every use.
  @_semantics("tarwin.context.any")
  @unsafe public init?(port: Port, architectural: Architectural) {
    guard port.hypervisor.clock, port.hypervisor.stableClock else { return nil }
    self.port = port
    self.architectural = architectural
  }

  /// Read one machine-stable scale/counter pair. Instability is refusal here
  /// even though `ParavirtualCounterSnapshot` itself can represent per-CPU
  /// evidence: this adapter serves the machine-wide deep clock lanes, where a
  /// CPU-private or drifting scale cannot define one comparator epoch.
  @_semantics("tarwin.context.any")
  private func stableSnapshot() -> ParavirtualCounterSnapshot? {
    guard let snapshot = port.clockLane.snapshot(
      hypervisor: port.hypervisor,
      counter: { port.readRawCounter() },
      barrier: { port.memoryBarrier() }),
      snapshot.machineStable
    else { return nil }
    return snapshot
  }

  /// Read the synthetic one-nanosecond counter. Zero is reserved no-evidence;
  /// because valid synthetic words are system time plus one, zero can never
  /// be mistaken for a legitimate counter reading in this domain.
  @_semantics("tarwin.context.any")
  public mutating func readCounter() -> UInt64 {
    guard let snapshot = stableSnapshot() else {
      return ParavirtualSyntheticClock.unreadableCounter
    }
    return ParavirtualSyntheticClock.syntheticCounter(at: snapshot)
  }

  /// Program the underlying architectural comparator for a synthetic
  /// nanosecond deadline. Conversion uses a fresh stable snapshot, not scale
  /// state cached across host publications. If the host's reanchored scale
  /// says the target has already been reached, the sampled raw counter is
  /// programmed so delivery is immediate; refusal is reserved for missing or
  /// unrepresentable evidence and for underlying architectural refusal.
  @_semantics("tarwin.context.any")
  public mutating func programDeadline(_ counter: UInt64) -> Bool {
    guard let target = ParavirtualSyntheticClock.systemTime(forSyntheticCounter: counter),
      let snapshot = stableSnapshot()
    else { return false }
    let rawDeadline: UInt64
    if target <= snapshot.systemTime {
      rawDeadline = snapshot.counter
    } else {
      guard let inverse = snapshot.counterDeadline(systemTime: target) else { return false }
      rawDeadline = inverse.counter
    }
    return architectural.programDeadline(rawDeadline)
  }

  @_semantics("tarwin.context.any")
  public mutating func cancelDeadline() {
    architectural.cancelDeadline()
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_x64_load_barrier")
  @_semantics("tarwin.context.any")
  private func deepX64ParavirtualLoadBarrier()

  /// The concrete CPU-local x64 port beneath the paravirtual timer adapter.
  /// It reads the same LFENCE-bracketed TSC used by the direct TSC-deadline
  /// adapter and uses the exported LFENCE load barrier for pvclock's
  /// versioned-copy protocol. The lane carries the scaling record's CPU and
  /// memory ownership rather than reducing that evidence to a loose pointer.
  public struct DeepX64ParavirtualPort: DeepParavirtualX64Port {
    public let clockLane: X64ParavirtualClockLane
    public let hypervisor: ParavirtualHypervisor

    /// The caller of this unsafe initializer vouches that `clockLane` is
    /// pinned, readable, registered with the host and used only on the virtual
    /// CPU owning it for as long as the port or any adapter containing it is
    /// alive. Feature validation happens when the timer adapter is built.
    @_semantics("tarwin.context.any")
    @unsafe public init(clockLane: X64ParavirtualClockLane, hypervisor: ParavirtualHypervisor) {
      self.clockLane = clockLane
      self.hypervisor = hypervisor
    }

    @_semantics("tarwin.context.any")
    public func readRawCounter() -> UInt64 { deepX64TscTicks() }

    @_semantics("tarwin.context.any")
    public func memoryBarrier() { deepX64ParavirtualLoadBarrier() }
  }

  extension DeepParavirtualX64TimerHardware
  where Port == DeepX64ParavirtualPort, Architectural == DeepX64TscDeadlineHardware {
    /// Construct the complete x64 paravirtual comparator boundary over the
    /// architectural TSC-deadline hardware. The caller's unsafe invariant is
    /// the port invariant above plus CPU-local ownership of the TSC-deadline
    /// comparator. `capability` is the exact per-CPU architectural admission
    /// token; machine-stable paravirtual feature detection and registration
    /// ordering remain preconditions established by platform composition.
    @_semantics("tarwin.context.any")
    @unsafe public init?(
      clockLane: X64ParavirtualClockLane, hypervisor: ParavirtualHypervisor,
      capability: X64TscDeadlineCapabilityProof
    ) {
      guard capability.cpu == clockLane.cpu else { return nil }
      let port = unsafe DeepX64ParavirtualPort(
        clockLane: clockLane, hypervisor: hypervisor)
      self.init(
        port: port, architectural: DeepX64TscDeadlineHardware(capability: capability))
    }
  }
#endif
