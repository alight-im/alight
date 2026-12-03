import LibTesseraTarwin
import TarwinABI

/// LibTessera on Tarwin (Tarwin.md section 31). One value owns the gate
/// through which every system call of the process leaves LibTessera's code
/// range (section 10.1); the domain extensions on it are the user-facing
/// surface, one method per entry of the LibTessera.md section 23 call index.
///
/// Argument words follow the declared parameter order. A `Buffer` is two
/// words (address, length), a struct one word (its address), an array two
/// (address, count). Calls with more words than the instruction set has
/// argument registers pass the tail as an 8-byte-slot block (Appendix A.3).
public struct LibTessera<G: NativeGate> {
  public var gate: G
  public init(gate: G) { self.gate = gate }

  /// Up to six words: these fit the argument registers of every supported
  /// instruction set, so no argument block is ever built.
  @inline(__always)
  public mutating func call(
    _ number: UInt64, _ a: UInt64 = 0, _ b: UInt64 = 0, _ c: UInt64 = 0, _ d: UInt64 = 0,
    _ e: UInt64 = 0, _ f: UInt64 = 0
  ) throws(TesseraError) -> CallResult {
    let result = gate.enter(number: number, registers: CallRegisters(a, b, c, d, e, f))
    if let error = TesseraError(status: result.status, detail: result.detail) { throw error }
    return result
  }

  /// Seven to twelve words. The tail block lives in this frame for exactly
  /// the duration of the entry.
  @inline(__always)
  public mutating func callWide(
    _ number: UInt64, count: Int,
    _ words: (
      UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
      UInt64
    )
  ) throws(TesseraError) -> CallResult {
    precondition(count >= 0 && count <= 12)
    var block = words
    let result = withUnsafeBytes(of: &block) { raw in
      nativeCall(
        number,
        words: UnsafeBufferPointer(
          start: raw.baseAddress!.assumingMemoryBound(to: UInt64.self), count: count),
        gate: &gate)
    }
    if let error = TesseraError(status: result.status, detail: result.detail) { throw error }
    return result
  }
}

@inline(__always) func address(_ p: UnsafeRawPointer?) -> UInt64 { UInt64(UInt(bitPattern: p)) }
@inline(__always) func address(_ p: UnsafeMutableRawPointer?) -> UInt64 {
  UInt64(UInt(bitPattern: p))
}
@inline(__always) func address<T>(_ p: UnsafePointer<T>?) -> UInt64 { UInt64(UInt(bitPattern: p)) }
@inline(__always) func address<T>(_ p: UnsafeMutablePointer<T>?) -> UInt64 {
  UInt64(UInt(bitPattern: p))
}

@inline(__always) func checked(_ result: CallResult) throws(TesseraError) -> CallResult {
  if let error = TesseraError(status: result.status, detail: result.detail) { throw error }
  return result
}

/// Scratch for a fixed-layout record the kernel fills or reads: 8-aligned,
/// zeroed, and gone when the body returns. It is the caller's own stack
/// frame, sized at compile time: a record never costs an allocation, and
/// the library builds where allocation is forbidden.
@inline(__always)
func withRecord<R, E: Error>(
  _ byteCount: Int, _ body: (UnsafeMutableRawBufferPointer) throws(E) -> R
) throws(E) -> R {
  var words = InlineArray<32, UInt64>(repeating: 0)
  return try withScratch(&words, byteCount, body)
}

/// The same for the one record with a variable tail, `Process.launch`'s
/// options followed by its initial handles. A launch with few handles, the
/// usual one, uses the small frame and does not pay for clearing the large.
@inline(__always)
func withLaunchRecord<R, E: Error>(
  _ byteCount: Int, _ body: (UnsafeMutableRawBufferPointer) throws(E) -> R
) throws(E) -> R {
  if byteCount <= 256 { return try withRecord(byteCount, body) }
  // 64 bytes of options and 256 initial handles of 16 bytes each, the most a
  // launch may pass; a larger request stops in `withScratch`.
  var words = InlineArray<520, UInt64>(repeating: 0)
  return try withScratch(&words, byteCount, body)
}

@inline(__always)
func withScratch<let N: Int, R, E: Error>(
  _ words: inout InlineArray<N, UInt64>, _ byteCount: Int,
  _ body: (UnsafeMutableRawBufferPointer) throws(E) -> R
) throws(E) -> R {
  precondition(byteCount <= N * 8)
  var result: Result<R, E>!
  withUnsafeMutableBytes(of: &words) { bytes in
    let record = UnsafeMutableRawBufferPointer(rebasing: bytes[..<byteCount])
    do throws(E) { result = .success(try body(record)) } catch { result = .failure(error) }
  }
  return try result.get()
}
