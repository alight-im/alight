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

public enum PerformanceSampleLayout {
  public static let callersPerChain: UInt64 = 128
  public static let headerBytes: UInt64 = 24
  public static let recordBytes: UInt64 = headerBytes + callersPerChain * 8 * 2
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
public func writePerformanceSample(
  _ monotonicNanos: UInt64, _ target: UInt64, backend: PerformanceSampleBackend,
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
