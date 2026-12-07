import TarwinABI
import TarwinArchHostedMachine
import TarwinSyscall

// Tarwin.md sections 10.1 and 10.2 at the hosted machine boundary. The
// portable dispatcher owns origin validation, signature-driven argument
// gathering, observer pairing, refusal statuses and provider invocation.
// These functions are the hosted architecture row of the same trap-body
// contract the three hardware ports supply: translate the hosted frame,
// run exactly that dispatcher, and write only the four architectural
// result registers of an ordinary return.

/// Logical argument words read from a hosted system-call frame.
///
/// The hosted convention deliberately uses the aarch64 row of section
/// 10.2: logical arguments zero through seven are general registers zero
/// through seven. This function performs no validation; it is only the
/// register-layout translation, so malformed input remains visible to the
/// production dispatcher rather than being pre-answered by the port.
public func hostedSystemCallRegisters(_ frame: HostedTrapFrame) -> CallRegisters {
  CallRegisters(frame[0], frame[1], frame[2], frame[3], frame[4], frame[5], frame[6], frame[7])
}

/// Write the logical result of an ordinary return in the hosted frame.
///
/// Only registers zero through three change. In particular the call-number
/// register, the non-result argument registers, the stack pointer, flags,
/// thread pointer and program counter are the entry path's business and are
/// not touched here. Refused calls use the same result path as successful
/// ordinary returns because the production dispatcher already encoded the
/// refusal in `result`.
public func writeHostedSystemCallResult(_ result: CallResult, to frame: inout HostedTrapFrame) {
  frame[HostedSystemCallConvention.statusRegister] = result.status
  frame[HostedSystemCallConvention.detailRegister] = result.detail
  frame[HostedSystemCallConvention.valueRegisters.lowerBound] = result.first
  frame[HostedSystemCallConvention.valueRegisters.lowerBound + 1] = result.second
}

/// Run tarwin-syscall's production dispatcher for one hosted system-call
/// exception.
///
/// `frame` must be the frame of a `.systemCall` exception. The hosted
/// machine enters with the program counter after its four-byte instruction,
/// which is exactly the saved-PC form of the aarch64 row the hosted
/// convention chose. `libraryCode` is the verified executable LibTessera
/// range and `userRange` the caller's user-address range; neither is
/// widened here. `scratch` is private kernel word storage for this CPU's
/// current entry and must satisfy the signature capacity the composition
/// supports.
///
/// An ordinary `.returned` result is written to the frame before it is
/// returned. `.stopCaller` and `.terminateBadOrigin` write nothing: the
/// kernel composition owns process termination and switching away from a
/// consumed context, and user execution must never observe partial result
/// registers for either control-flow outcome.
@inlinable @inline(__always)
public func dispatchHostedSystemCall<P: CallProvider>(
  frame: inout HostedTrapFrame,
  libraryCode: Range<UInt64>, userRange: Range<UInt64>,
  scratch: UnsafeMutableBufferPointer<UInt64>, provider: inout P
) -> DispatchResult {
  let outcome = dispatchCall(
    isa: .aarch64, savedPC: frame.programCounter,
    libraryCode: libraryCode, userRange: userRange,
    number: frame[HostedSystemCallConvention.numberRegister],
    registers: hostedSystemCallRegisters(frame), scratch: scratch,
    provider: &provider)
  if case .returned(let result) = outcome {
    writeHostedSystemCallResult(result, to: &frame)
  }
  return outcome
}

/// The observed form of `dispatchHostedSystemCall`.
///
/// The observer is tarwin-syscall's production hook-site observer. It sees
/// entry and exit exactly when the portable dispatcher's contract says so;
/// a forbidden LibTessera origin produces neither event. The hosted port
/// adds no second observation edge and does not buffer hook traffic.
@inlinable @inline(__always)
public func dispatchHostedSystemCall<P: CallProvider, O: CallObserver>(
  frame: inout HostedTrapFrame,
  libraryCode: Range<UInt64>, userRange: Range<UInt64>,
  scratch: UnsafeMutableBufferPointer<UInt64>, provider: inout P, observer: inout O
) -> DispatchResult {
  let outcome = dispatchCall(
    isa: .aarch64, savedPC: frame.programCounter,
    libraryCode: libraryCode, userRange: userRange,
    number: frame[HostedSystemCallConvention.numberRegister],
    registers: hostedSystemCallRegisters(frame), scratch: scratch,
    provider: &provider, observer: &observer)
  if case .returned(let result) = outcome {
    writeHostedSystemCallResult(result, to: &frame)
  }
  return outcome
}

/// Fixed per-CPU system-call argument scratch for a hosted composition.
///
/// System calls can run concurrently on every hosted CPU. The dispatcher
/// requires mutable word storage whose lifetime is one entry, so allocating
/// or sharing one buffer per call would either put the architecture hot
/// path on the host allocator or serialize unrelated CPUs. This owner
/// allocates `wordsPerCPU` words for each CPU once. `scratch(on:)` is an
/// arithmetic slice of the calling CPU's memory: it does not scan the CPU
/// population, take a lock or allocate, and nil means the calling thread is
/// not executing for one of the machine's CPUs.
///
/// The composition still owns exclusion of nested or migrated use exactly
/// as it does on hardware. An exception entry runs with ordinary interrupts
/// masked; a call that blocks must not reuse the same CPU scratch until the
/// first entry's dispatcher has returned, because the portable dispatcher
/// itself never retains the buffer after invocation.
public final class HostedSystemCallScratch: @unchecked Sendable {
  /// Words allocated for each CPU's one active entry.
  public let wordsPerCPU: Int
  private let storage: UnsafeMutableBufferPointer<UInt64>

  /// Allocate scratch for every CPU of `machine`. Nil when `wordsPerCPU`
  /// is zero or the fixed allocation cannot be represented.
  public init?(machine: HostedMachine, wordsPerCPU: Int = 32) {
    guard wordsPerCPU > 0,
      machine.cpuCount > 0,
      wordsPerCPU <= Int.max / machine.cpuCount
    else { return nil }
    let wordCount = machine.cpuCount * wordsPerCPU
    guard wordCount <= Int.max / MemoryLayout<UInt64>.stride else { return nil }
    self.wordsPerCPU = wordsPerCPU
    storage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    storage.initialize(repeating: 0)
  }

  deinit {
    storage.deinitialize()
    storage.deallocate()
  }

  /// The calling hosted CPU's private scratch. The returned memory is owned
  /// by this object and remains valid for the object's life; it is never
  /// copied, zeroed or otherwise scanned on lookup.
  public func scratch(on machine: HostedMachine) -> UnsafeMutableBufferPointer<UInt64>? {
    guard let cpu = machine.currentCPU, cpu >= 0, cpu < machine.cpuCount,
      let base = storage.baseAddress
    else { return nil }
    let start = cpu * wordsPerCPU
    return UnsafeMutableBufferPointer(start: base.advanced(by: start), count: wordsPerCPU)
  }
}
