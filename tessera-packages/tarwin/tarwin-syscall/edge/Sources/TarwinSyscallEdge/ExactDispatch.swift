import TarwinABI
import TarwinSyscall

@usableFromInline
struct NoExactCallObserver: CallObserver {
  @inlinable init() {}
  @inlinable @inline(__always)
  mutating func callEntered(number: UInt64, words: UnsafeBufferPointer<UInt64>) {}
  @inlinable @inline(__always)
  mutating func callExited(
    number: UInt64, words: UnsafeBufferPointer<UInt64>, result: CallResult
  ) {}
}

/// The reply of a call refused before a handler ran, reported through the
/// same entry/exit hook contract as a handled call.
// Invariant: `gathered` is at most the count of words written into `scratch`,
// so the rebased slice lies inside the caller's kernel buffer.
@inlinable @inline(__always)
func refuseExactCall<O: CallObserver>(
  number: UInt64, error: SyscallErrorCode, scratch: UnsafeMutableBufferPointer<UInt64>,
  gathered: Int, observer: inout O
) -> DispatchResult {
  let result = kernelErrorResult(error)
  let words = unsafe UnsafeBufferPointer(rebasing: UnsafeBufferPointer(scratch)[..<gathered])
  unsafe observer.callEntered(number: number, words: words)
  unsafe observer.callExited(number: number, words: words, result: result)
  return .returned(result)
}

/// Exact edge dispatch for Tarwin sections 10.1 through 10.3.
///
/// This differs deliberately from a permissive dispatcher at the two edges
/// the ABI makes distinct: a number outside the train-generated table is
/// malformed input (`InvalidArgument`), while an assigned number with no
/// provider is a valid request this composition cannot honour (`Unsupported`).
/// A user-memory fault in the argument tail is always `InvalidArgument`, and
/// insufficient kernel scratch is the kernel's own `Internal` failure rather
/// than user input.
// Invariant: `scratch` is private kernel storage of at least the arity the
// provider claims before the provider runs; every index written is below the
// layout's word count, and the rebased slices handed to provider and observer
// lie inside it.
@inlinable @inline(__always)
public func dispatchExactCall<P: CallProvider, O: CallObserver>(
  isa: CallISA, savedPC: UInt64, libraryCode: Range<UInt64>,
  userRange: Range<UInt64>, number: UInt64, registers: CallRegisters,
  scratch: UnsafeMutableBufferPointer<UInt64>, provider: inout P, observer: inout O
) -> DispatchResult {
  guard let instruction = isa.instruction(savedPC: savedPC),
    syscallOriginAllowed(
      instruction, isa.instructionWidth, libraryCode.lowerBound, libraryCode.upperBound)
  else {
    return .terminateBadOrigin
  }
  guard TarwinCall.isAssigned(number) else {
    return unsafe refuseExactCall(
      number: number, error: .invalidArgument, scratch: scratch, gathered: 0, observer: &observer)
  }
  guard let slots = provider.argumentCount(for: number) else {
    return unsafe refuseExactCall(
      number: number, error: .unsupported, scratch: scratch, gathered: 0, observer: &observer)
  }
  let capacity = UInt32(isa.argumentCount)
  let tailAddress = slots > capacity ? registers[Int(capacity) - 1] : 0
  switch planArgumentGather(
    isa: isa, wordCount: slots, scratchWordCount: scratch.count,
    tailAddress: tailAddress, userRange: userRange)
  {
  case .scratchInsufficient:
    return unsafe refuseExactCall(
      number: number, error: .internal, scratch: scratch, gathered: 0, observer: &observer)
  case .tailInvalid:
    let direct = Int(min(slots, capacity == 0 ? 0 : capacity - 1))
    for index in 0..<direct { unsafe scratch[index] = registers[index] }
    return unsafe refuseExactCall(
      number: number, error: .invalidArgument, scratch: scratch, gathered: direct,
      observer: &observer)
  case .complete(let layout):
    let direct = Int(layout.directWordCount)
    for index in 0..<direct { unsafe scratch[index] = registers[index] }
    if layout.needsTailBlock {
      let copied = unsafe provider.copyUserWords(
        number: number, from: tailAddress,
        into: UnsafeMutableBufferPointer(rebasing: scratch[direct..<Int(slots)]))
      guard copied else {
        return unsafe refuseExactCall(
          number: number, error: .invalidArgument, scratch: scratch, gathered: direct,
          observer: &observer)
      }
    }
    let words = unsafe UnsafeBufferPointer(rebasing: UnsafeBufferPointer(scratch)[..<Int(slots)])
    unsafe observer.callEntered(number: number, words: words)
    let result = unsafe provider.invoke(number: number, words: words)
    unsafe observer.callExited(number: number, words: words, result: result)
    if (number == TarwinCall.processExit || number == TarwinCall.threadExit)
      && result.status == 0
    { return .stopCaller }
    return .returned(result)
  }
}

/// Unobserved exact dispatch. The observer type is statically empty, so an
/// uninstrumented kernel carries no observer call or allocation.
// Invariant: `scratch` is handed on unchanged under the observed dispatch's
// contract.
public func dispatchExactCall<P: CallProvider>(
  isa: CallISA, savedPC: UInt64, libraryCode: Range<UInt64>,
  userRange: Range<UInt64>, number: UInt64, registers: CallRegisters,
  scratch: UnsafeMutableBufferPointer<UInt64>, provider: inout P
) -> DispatchResult {
  var observer = NoExactCallObserver()
  return unsafe dispatchExactCall(
    isa: isa, savedPC: savedPC, libraryCode: libraryCode, userRange: userRange,
    number: number, registers: registers, scratch: scratch, provider: &provider,
    observer: &observer)
}
