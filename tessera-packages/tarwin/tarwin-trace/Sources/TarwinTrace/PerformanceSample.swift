// §28.3 sampling records. The architecture composition owns frame-pointer
// decoding, stack bounds, canonical-address checks and direction; this writer
// bounds the chain and serializes exactly the PCs it is given. A shadow-stack
// iterator is indexed because the hardware structure is a return-address stack,
// not a frame-pointer chain.
public enum PerformanceSampleBackend: UInt8, Sendable {
  case framePointer = 1
  case shadowStack = 2
  case armSPE = 3
  case intelPEBS = 4
  case amdIBS = 5
}

/// The sampling sources behind one sample. The composition reports them; it
/// does not choose a preferred backend itself. When a statistical extension
/// recorded the sample it is the required source: section 28.3 does not
/// permit writing such a sample as a plain frame chain. A sample the
/// counter's interrupt took, because the extension cannot sample the
/// session's event or samples for another session, reports no extension
/// (decision OB-059).
public struct PerformanceSamplingCapabilities: Sendable {
  public let framePointer: Bool
  public let shadowStack: Bool
  public let armSPE: Bool
  public let intelPEBS: Bool
  public let amdIBS: Bool

  public init(
    framePointer: Bool = false, shadowStack: Bool = false, armSPE: Bool = false,
    intelPEBS: Bool = false, amdIBS: Bool = false
  ) {
    self.framePointer = framePointer
    self.shadowStack = shadowStack
    self.armSPE = armSPE
    self.intelPEBS = intelPEBS
    self.amdIBS = amdIBS
  }
}

public func preferredPerformanceSampleBackend(
  _ capabilities: PerformanceSamplingCapabilities
) -> PerformanceSampleBackend? {
  var statistical: PerformanceSampleBackend? = nil
  var statisticalCount = 0
  if capabilities.armSPE {
    statistical = .armSPE
    statisticalCount += 1
  }
  if capabilities.intelPEBS {
    statistical = .intelPEBS
    statisticalCount += 1
  }
  if capabilities.amdIBS {
    statistical = .amdIBS
    statisticalCount += 1
  }
  // A machine cannot have competing vendor statistical extensions. Treat
  // inconsistent discovery as no valid backend rather than picking one by
  // accident and misidentifying every serialized sample.
  if statisticalCount > 1 { return nil }
  if let statistical { return statistical }
  if capabilities.framePointer { return .framePointer }
  if capabilities.shadowStack { return .shadowStack }
  return nil
}

public enum PerformanceSampleLayout {
  public static let callersPerChain: UInt64 = 128
  public static let headerBytes: UInt64 = 24
  public static let recordBytes: UInt64 = headerBytes + callersPerChain * 8 * 2
}

/// The canonical facts of one variable-length sample record. PCs are tightly
/// packed: every frame PC comes first, then every shadow-stack PC. The record
/// length is therefore evidence, not trailing padding that could carry bytes
/// from an older sample.
public struct PerformanceSampleHeader: Sendable {
  public let monotonicNanos: UInt64
  public let target: UInt64
  public let backend: PerformanceSampleBackend
  public let frameCount: UInt64
  public let shadowCount: UInt64
  public let frameOffset: UInt64
  public let shadowOffset: UInt64
  public let recordBytes: UInt64
}

func sampleLittleEndian(_ get: (UInt64) -> UInt8, _ at: UInt64, _ bytes: UInt64) -> UInt64 {
  var value: UInt64 = 0
  var index: UInt64 = 0
  while index < bytes {
    value |= UInt64(get(at + index)) << (index * 8)
    index += 1
  }
  return value
}

/// The exact byte length of a sample record with these chain counts, or nil
/// when the counts cannot belong to a canonical record. Transport readers use
/// this one calculation before copying a variable-length shared-memory record;
/// keeping it beside the parser prevents a reader from accepting a padding or
/// truncation shape the writer could not produce.
public func performanceSampleRecordBytes(frameCount: UInt64, shadowCount: UInt64) -> UInt64? {
  guard frameCount <= PerformanceSampleLayout.callersPerChain,
    shadowCount <= PerformanceSampleLayout.callersPerChain,
    frameCount + shadowCount != 0
  else { return nil }
  return PerformanceSampleLayout.headerBytes + (frameCount + shadowCount) * 8
}

/// Validate one complete performance-sample record. A record is canonical only
/// when its version, backend, reserved bytes, counts, exact length, nonzero
/// target and every nonzero PC agree. The service performs this validation
/// before archiving or exporting shared-memory evidence; malformed bytes are
/// never partially decoded.
public func parsePerformanceSample(
  _ length: UInt64, _ get: (UInt64) -> UInt8
) -> PerformanceSampleHeader? {
  if length < PerformanceSampleLayout.headerBytes
    || length > PerformanceSampleLayout.recordBytes
    || get(0) != 1 || get(2) != 0 || get(3) != 0
  {
    return nil
  }
  guard let backend = PerformanceSampleBackend(rawValue: get(1)) else { return nil }
  let frameCount = sampleLittleEndian(get, 4, 2)
  let shadowCount = sampleLittleEndian(get, 6, 2)
  guard let expected = performanceSampleRecordBytes(
    frameCount: frameCount, shadowCount: shadowCount), length == expected
  else { return nil }
  let target = sampleLittleEndian(get, 16, 8)
  if target == 0 { return nil }
  var index: UInt64 = 0
  while index < frameCount + shadowCount {
    if sampleLittleEndian(get, PerformanceSampleLayout.headerBytes + index * 8, 8) == 0 {
      return nil
    }
    index += 1
  }
  return PerformanceSampleHeader(
    monotonicNanos: sampleLittleEndian(get, 8, 8), target: target, backend: backend,
    frameCount: frameCount, shadowCount: shadowCount,
    frameOffset: PerformanceSampleLayout.headerBytes,
    shadowOffset: PerformanceSampleLayout.headerBytes + frameCount * 8,
    recordBytes: length)
}

func sampleByte(_ value: UInt64, _ index: UInt64) -> UInt8 {
  return UInt8((value >> (index * 8)) & 255)
}

func writeSampleInteger(
  _ at: UInt64, _ value: UInt64, _ bytes: UInt64,
  _ write: (UInt64, UInt8) -> Bool
) -> Bool {
  var index: UInt64 = 0
  while index < bytes {
    if !write(at + index, sampleByte(value, index)) { return false }
    index += 1
  }
  return true
}

// frameStep decodes one frame and returns (next frame, return PC), or nil at a
// validated end. The callback must reject an invalid, unaligned, out-of-stack,
// non-canonical or non-monotonic frame pointer before this writer ever uses it.
// shadowPC returns the return PC at a zero-based shadow-stack index, or nil at
// its end. Each chain is capped independently; iteration therefore terminates
// even if a hardware extension reports nonsense. PCs are written before the
// fixed header, so a caller publishing only on success never exposes a partial
// chain as a sample.
// sampledPC, when not zero, is the instruction the sample is of and leads the
// frame chain: the address a statistical profiling extension recorded for the
// sampled operation, or the interrupted PC where the counter's interrupt is
// the sample. The callers the frame pointers give follow it.
public func writePerformanceSample(
  _ monotonicNanos: UInt64, _ target: UInt64, backend: PerformanceSampleBackend,
  sampledPC: UInt64 = 0,
  firstFrame: UInt64,
  frameStep: (UInt64) -> (next: UInt64, pc: UInt64)?,
  shadowPC: (UInt64) -> UInt64?,
  capacity: UInt64,
  write: (UInt64, UInt8) -> Bool
) -> UInt64 {
  if target == 0 || capacity < PerformanceSampleLayout.recordBytes {
    return 0
  }
  var framePCs: UInt64 = 0
  var output = PerformanceSampleLayout.headerBytes
  var frame = firstFrame
  if sampledPC != 0 {
    if !writeSampleInteger(output, sampledPC, 8, write) { return 0 }
    output += 8
    framePCs = 1
  }
  while framePCs < PerformanceSampleLayout.callersPerChain {
    if frame == 0 { break }
    guard let stepped = frameStep(frame), stepped.pc != 0 else { break }
    if !writeSampleInteger(output, stepped.pc, 8, write) { return 0 }
    output += 8
    framePCs += 1
    frame = stepped.next
  }
  var shadowPCs: UInt64 = 0
  while shadowPCs < PerformanceSampleLayout.callersPerChain {
    guard let pc = shadowPC(shadowPCs) else { break }
    if pc == 0 || !writeSampleInteger(output, pc, 8, write) { return 0 }
    output += 8
    shadowPCs += 1
  }
  if framePCs == 0 && shadowPCs == 0 { return 0 }
  if !write(0, 1) || !write(1, backend.rawValue) || !write(2, 0) || !write(3, 0)
    || !writeSampleInteger(4, framePCs, 2, write)
    || !writeSampleInteger(6, shadowPCs, 2, write)
    || !writeSampleInteger(8, monotonicNanos, 8, write)
    || !writeSampleInteger(16, target, 8, write)
  {
    return 0
  }
  return output
}

/// The exact target membership relation of Tarwin's performance scopes.
/// `interruptedThread` and `interruptedProcess` are the scheduler's facts for
/// the context the PMU interrupted: a thread session samples only that one
/// thread, a process session samples any thread of that one process, and a
/// system session is machine-wide. Zero kernel-thread process facts cannot
/// accidentally match a process session because process targets are nonzero
/// object identifiers.
public func performanceCounterTargetInScope(
  _ scope: CounterScope, _ target: UInt64,
  interruptedThread: UInt64, interruptedProcess: UInt64
) -> Bool {
  switch scope {
  case .thread: return target == interruptedThread
  case .process: return target == interruptedProcess
  case .system: return true
  }
}

/// Serialize a sample only through an active PerformanceSession. `targetInScope`
/// is the composition's exact membership relation, normally
/// `performanceCounterTargetInScope` applied to the scheduler's interrupted
/// thread/process facts. No frame or shadow iterator runs when the session
/// owner, active PMU state or target membership check fails, so an
/// unauthorized request cannot even observe timing side effects of sampling.
public func writePerformanceSessionSample(
  _ session: borrowing PerformanceSession, caller: UInt64,
  monotonicNanos: UInt64, target: UInt64,
  targetInScope: (CounterScope, UInt64, UInt64) -> Bool,
  backend: PerformanceSampleBackend,
  capabilities: PerformanceSamplingCapabilities,
  sampledPC: UInt64 = 0,
  firstFrame: UInt64,
  frameStep: (UInt64) -> (next: UInt64, pc: UInt64)?,
  shadowPC: (UInt64) -> UInt64?,
  capacity: UInt64,
  write: (UInt64, UInt8) -> Bool
) -> UInt64? {
  guard session.usable(by: caller), session.hardware != 0,
    backend == preferredPerformanceSampleBackend(capabilities),
    targetInScope(session.scope, session.target, target)
  else { return nil }
  let written = writePerformanceSample(
    monotonicNanos, target, backend: backend, sampledPC: sampledPC, firstFrame: firstFrame,
    frameStep: frameStep, shadowPC: shadowPC, capacity: capacity, write: write)
  return written == 0 ? nil : written
}
