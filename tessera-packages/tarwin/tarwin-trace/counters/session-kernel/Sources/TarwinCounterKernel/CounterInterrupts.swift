import TarwinCounters
import TarwinTrace

/// Accounting for one performance-counter interrupt pass.
///
/// `samples` counts every counter sample the hardware reported, including
/// samples whose token names no sample-capable live session. The result
/// counts partition those samples: exactly one of them is incremented for
/// every sample. `busy` and `full` are evidence loss already represented in
/// the destination ring; they are counted here as interrupt-path facts so a
/// machine can tell a quiet interrupt pass from one that dropped evidence.
public struct KernelCounterOverflowReport: Equatable, Sendable {
  /// Samples the unit delivered during the pass.
  public private(set) var samples: UInt64 = 0
  /// Samples accepted into their sessions' canonical `TPSR` transports.
  public private(set) var stored: UInt64 = 0
  /// Samples whose token did not resolve to a live sampling session. This is
  /// normal for non-sampling performance sessions and for a stop/interrupt
  /// race the counter table has already folded; it is never silently retried.
  public private(set) var noSample: UInt64 = 0
  /// Samples rejected before transport because their backend or interrupted
  /// context could not form canonical evidence.
  public private(set) var invalid: UInt64 = 0
  /// Samples lost because another CPU or nested interrupt owned the ring's
  /// bounded writer word.
  public private(set) var busy: UInt64 = 0
  /// Samples lost because the owner had not consumed enough ring bytes.
  public private(set) var full: UInt64 = 0
  /// Stored samples whose publication consumed a ring reader's waiting
  /// indication. Each one is also reported through the bridge's wake callback
  /// with the session owner the kernel composition must wake.
  public private(set) var readerWakes: UInt64 = 0

  public init() {}

  /// Samples that became explicit ring loss rather than stored evidence.
  public var lost: UInt64 { busy + full }
  /// Whether the pass acknowledged at least one unit sample. A zero report
  /// means the interrupt was not a performance-counter sample this space
  /// recognizes; the architecture composition must route it onward or treat
  /// it as spurious according to its own interrupt ownership.
  public var recognized: Bool { samples != 0 }

  mutating func record(_ result: PerformanceSampleRingWriteResult) {
    samples += 1
    switch result {
    case .stored: stored += 1
    case .noSample: noSample += 1
    case .invalid: invalid += 1
    case .busy: busy += 1
    case .full: full += 1
    }
  }

  mutating func recordReaderWake() {
    readerWakes += 1
  }
}

/// The architecture's canonical performance-counter interrupt bridge.
///
/// This function joins the two ownership domains that must never be merged
/// into one type: `machine.withCpuCounters` owns the CPU's PMU exclusion and
/// `space` owns session objects, token reverse lookup and the persistent
/// sample-ring producers. One call acknowledges every pending counter and
/// statistical-extension sample in the CPU's own `CpuCounters.overflow` pass;
/// each sample is serialized through `KernelCounterSpace.performanceOverflowSample`
/// while the interrupted context is still the context being described.
///
/// The caller supplies the machine time and interrupted-context facts exactly
/// once for the pass. `target` is the identity the composition's
/// `targetInScope` relation expects for the interrupted thread (normally the
/// thread KOID; process membership is the relation's responsibility). When a
/// stored sample consumes its ring's reader-sleeping indication, `wakeReader`
/// receives that sample's counter token and session owner before the interrupt
/// pass continues. The callback must be bounded and nonwaiting; it normally
/// records or posts the composition's owner wake, rather than scanning session
/// state in interrupt context. Frame
/// and shadow-stack iterators are architecture-validated and bounded. The
/// scratch buffer must be pinned kernel memory at least
/// `PerformanceSampleLayout.recordBytes` long and must not be shared with
/// another interrupt lane. No allocation, wait or scan over sessions occurs
/// here: token lookup is the direct map of OB-140 and object admission is
/// nonwaiting, so contended or full transports become counted loss rather
/// than interrupt latency.
///
/// The report is evidence for interrupt routing and diagnostics. It is not a
/// replacement for the ring's own cumulative loss count, which remains the
/// exportable owner-visible accounting.
// Invariant: `space` is the pinned counter space for the machine whose PMU
// interrupted; `scratch` is pinned for the duration of the call and large
// enough for one maximum canonical sample record.
@_semantics("tarwin.context.any")
public func performanceCounterOverflow<Machine: CounterCallMachine>(
  machine: borrowing Machine, space: UnsafePointer<KernelCounterSpace>, cpu: UInt64,
  monotonicNanos: UInt64, target: UInt64,
  interruptedPC: UInt64, framePointer: Bool, shadowStack: Bool, firstFrame: UInt64,
  targetInScope: (CounterScope, UInt64, UInt64) -> Bool,
  frameStep: (UInt64) -> (next: UInt64, pc: UInt64)?,
  shadowPC: (UInt64) -> UInt64?,
  wakeReader: (UInt64, UInt64) -> Void = { _, _ in },
  scratch: UnsafeMutableRawBufferPointer
) -> KernelCounterOverflowReport {
  var report = KernelCounterOverflowReport()
  machine.withCpuCounters { counters in
    counters.overflow { token, precise in
      let sample = unsafe space.pointee.performanceOverflowSampleDetailed(
        token: token, cpu: cpu, monotonicNanos: monotonicNanos, target: target,
        precise: precise, interruptedPC: interruptedPC,
        framePointer: framePointer, shadowStack: shadowStack, firstFrame: firstFrame,
        targetInScope: targetInScope, frameStep: frameStep, shadowPC: shadowPC,
        scratch: scratch)
      report.record(sample.write.result)
      if sample.write.result == .stored, sample.write.wakeReader, sample.owner != 0 {
        report.recordReaderWake()
        wakeReader(token, sample.owner)
      }
    }
  }
  return report
}
