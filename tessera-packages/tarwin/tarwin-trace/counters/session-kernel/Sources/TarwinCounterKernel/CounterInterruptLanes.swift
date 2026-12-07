import TarwinCounters
import TarwinTrace

/// Fixed per-CPU private scratch for performance-counter interrupt passes.
///
/// A sample record is assembled in private memory before the persistent TPSR
/// producer validates and publishes it. That scratch must therefore be pinned
/// for the life of the kernel, large enough for one maximum record, unique to
/// the interrupted CPU and never allocated or resized in the interrupt path.
/// This value owns the layout and bounds of such a lane array; the caller owns
/// the pinned backing region.
@safe
public struct KernelCounterInterruptLanes: @unchecked Sendable {
  private let base: UnsafeMutableRawPointer
  public let cpuCount: UInt64

  /// Bytes in one lane: the maximum canonical sample record rounded up to a
  /// cache-line boundary so adjacent CPUs never share one line through their
  /// private interrupt scratch.
  public static var laneBytes: UInt64 {
    ((PerformanceSampleLayout.recordBytes + 63) & ~UInt64(63))
  }

  /// Bytes a region needs for `cpuCount` lanes. Nil for zero CPUs, a count
  /// beyond the fixed machine ceiling or arithmetic overflow. The ceiling is
  /// a composition bound, not a scan or sizing policy in the interrupt path.
  public static func regionBytes(cpuCount: UInt64) -> UInt64? {
    guard cpuCount != 0, cpuCount <= 4096,
      cpuCount <= UInt64.max / laneBytes
    else { return nil }
    return cpuCount * laneBytes
  }

  /// Take `region` as pinned interrupt-lane storage for exactly `cpuCount`
  /// CPUs. The region is zeroed once here so no byte of prior kernel memory
  /// can become part of an accidentally overlong private record; normal
  /// operation still publishes only the exact canonical record length.
  // Invariant: `region` is pinned kernel memory for the lifetime of every
  // copy of this value and is never used for another purpose.
  @_semantics("tarwin.context.any")
  public init?(region: UnsafeMutableRawBufferPointer, cpuCount: UInt64) {
    guard let bytes = Self.regionBytes(cpuCount: cpuCount),
      let base = region.baseAddress,
      UInt64(region.count) >= bytes,
      UInt(bitPattern: base) & 63 == 0
    else { return nil }
    var offset: UInt64 = 0
    while offset < bytes {
      unsafe base.storeBytes(of: 0, toByteOffset: Int(offset), as: UInt64.self)
      offset += 8
    }
    unsafe self.base = base
    self.cpuCount = cpuCount
  }

  /// The private scratch lane of `cpu`, or nil when the CPU is outside the
  /// composition this value was initialized for. The returned buffer is
  /// exactly one maximum-record lane; it must not be shared across nested
  /// lanes or retained after the backing region's owner withdraws it.
  // Invariant: the initializer's pinned-region promise. Bounds arithmetic is
  // checked before the pointer is formed.
  @_semantics("tarwin.context.any")
  public func scratch(forCPU cpu: UInt64) -> UnsafeMutableRawBufferPointer? {
    guard cpu < cpuCount else { return nil }
    let start = unsafe base + Int(cpu * Self.laneBytes)
    return unsafe UnsafeMutableRawBufferPointer(start: start, count: Int(Self.laneBytes))
  }
}

/// Run the canonical OB-141 overflow bridge using validated chain walkers
/// and the CPU's fixed private scratch lane.
///
/// This is the composition surface an architecture's live PMU interrupt calls
/// after decoding its trap frame. The architecture supplies facts only it can
/// know: the interrupted thread target and PC, the initial frame pointer, the
/// exact stack ranges bound into `frameWalker` and `returnStack`, the
/// interrupted thread's process for canonical scope membership, and
/// nonfaulting word readers for those two memory kinds. Everything that can
/// be centralized is centralized here: scratch selection, target scope
/// membership, frame/return-stack validation, chain cap
/// behavior, backend presence, PMU acknowledgment ordering, exact loss
/// accounting and reader-wake routing. `wakeReader` receives token and
/// session owner for every stored sample that consumed a ring's waiting
/// indication; it is bounded and nonwaiting exactly as in the lower-level
/// bridge.
///
/// `frameWalker` and `returnStack` are independent because an architecture
/// may have either, both or neither in the interrupted context. A nil walker
/// means the capability bit is absent rather than a zero-length chain of the
/// other backend. `readFrameWord` and `readShadowWord` must never fault or
/// block and must return nil for memory unavailable in the interrupted
/// context; shadow readers must also suppress architecture restore tokens or
/// other non-PC control entries rather than allowing them into call-chain
/// evidence.
///
/// Nil means `cpu` has no lane in `lanes`, which is kernel-composition damage
/// rather than interrupt evidence. In that case the PMU pass is deliberately
/// not acknowledged: silently consuming the interrupt without scratch would
/// destroy exactly the evidence the machine is required to preserve.
// Invariant: `space`, `machine` and the lane backing region are pinned kernel
// composition state; the word readers are nonfaulting for addresses they are
// asked to read during this interrupt pass.
@_semantics("tarwin.context.any")
public func performanceCounterOverflowWithWalkers<Machine: CounterCallMachine>(
  machine: borrowing Machine, space: UnsafePointer<KernelCounterSpace>,
  lanes: borrowing KernelCounterInterruptLanes, cpu: UInt64,
  monotonicNanos: UInt64, target: UInt64, interruptedProcess: UInt64,
  interruptedPC: UInt64, firstFrame: UInt64,
  frameWalker: PerformanceFrameWalker?, returnStack: PerformanceReturnStack?,
  readFrameWord: (UInt64) -> UInt64?,
  readShadowWord: (UInt64) -> UInt64?,
  wakeReader: (UInt64, UInt64) -> Void = { _, _ in }
) -> KernelCounterOverflowReport? {
  guard let scratch = lanes.scratch(forCPU: cpu) else { return nil }
  return performanceCounterOverflow(
    machine: machine, space: space, cpu: cpu,
    monotonicNanos: monotonicNanos, target: target,
    interruptedPC: interruptedPC,
    framePointer: frameWalker != nil, shadowStack: returnStack != nil,
    firstFrame: firstFrame,
    targetInScope: { scope, sessionTarget, interruptedThread in
      performanceCounterTargetInScope(
        scope, sessionTarget,
        interruptedThread: interruptedThread, interruptedProcess: interruptedProcess)
    },
    frameStep: { frame in
      guard let frameWalker else { return nil }
      return frameWalker.sampleStep(frame, readWord: readFrameWord)
    },
    shadowPC: { index in
      guard let returnStack else { return nil }
      return returnStack.pc(at: index, readWord: readShadowWord)
    },
    wakeReader: wakeReader,
    scratch: scratch)
}
