import TarwinSched
import TarwinTime

#if (arch(arm64) || arch(riscv64) || arch(x86_64)) && hasFeature(Extern)
@_extern(c, "tarwin_sched_ports_paravirtual_read_barrier")
@_semantics("tarwin.context.any")
private func paravirtualReadBarrier()
#endif

#if arch(arm64) && hasFeature(Extern)
/// Production aarch64 ordering for one half of a host-shared steal-record
/// consistent-copy read. The full-system barrier is deliberate: the writing
/// hypervisor is not merely another observer in the guest's inner-shareable
/// domain, and this port must not weaken that cross-domain contract to a
/// cacheability- or shareability-specific fence.
public enum ArmSchedulerParavirtualMemoryBarrier: SchedulerParavirtualMemoryBarrier {
  @_semantics("tarwin.context.any")
  public static func memoryBarrier() { paravirtualReadBarrier() }
}

/// The aarch64 paravirtual scheduler binding type a kernel composition
/// installs in each processor's accounting machine.
public typealias ArmParavirtualSchedulerCPUAccountingBinding =
  ParavirtualSchedulerCPUAccountingBinding<ArmSchedulerParavirtualMemoryBarrier>
#endif

#if arch(riscv64) && hasFeature(Extern)
/// Production rv64 read/write memory ordering for the two halves of an SBI
/// steal-record consistent-copy read. `fence rw,rw` is the architecture's
/// normal-memory ordering primitive; the scheduler does not use the weaker
/// I/O fences because the host contract is ordinary guest memory.
public enum Rv64SchedulerParavirtualMemoryBarrier: SchedulerParavirtualMemoryBarrier {
  @_semantics("tarwin.context.any")
  public static func memoryBarrier() { paravirtualReadBarrier() }
}

/// The rv64 paravirtual scheduler binding type a kernel composition
/// installs in each hart's accounting machine.
public typealias Rv64ParavirtualSchedulerCPUAccountingBinding =
  ParavirtualSchedulerCPUAccountingBinding<Rv64SchedulerParavirtualMemoryBarrier>
#endif

#if arch(x86_64) && hasFeature(Extern)
/// Production x64 load ordering for the two halves of a hypervisor
/// steal-record consistent-copy read. LFENCE serializes the surrounding
/// instruction stream; using no fence at all would leave the ordering fact
/// implicit in one compiler and CPU generation rather than part of the port.
public enum X64SchedulerParavirtualMemoryBarrier: SchedulerParavirtualMemoryBarrier {
  @_semantics("tarwin.context.any")
  public static func memoryBarrier() { paravirtualReadBarrier() }
}

/// The x64 paravirtual scheduler binding type a kernel composition
/// installs in each processor's accounting machine.
public typealias X64ParavirtualSchedulerCPUAccountingBinding =
  ParavirtualSchedulerCPUAccountingBinding<X64SchedulerParavirtualMemoryBarrier>
#endif

/// Why validating one complete boot set of paravirtual steal lanes failed
/// before admission. Validation is deliberately atomic evidence: malformed
/// count, CPU identity, architecture format or duplication is found before
/// the scheduler accounting state is mutated.
public enum ParavirtualSchedulerLaneSetFailure: Equatable, Sendable {
  /// The lane set does not have exactly one lane for every virtual CPU in
  /// the fixed accounting machine.
  case wrongCount(expected: Int, actual: Int)
  /// A lane's embedded CPU identity is outside the machine or two lanes
  /// name the same CPU. The first offending lane index is evidence.
  case duplicateOrInvalidCPU(lane: Int, cpu: UInt64)
  /// A lane's host record format is not the architecture port's format.
  case formatMismatch(lane: Int, expected: ParavirtualStealFormat, actual: ParavirtualStealFormat)
  /// Caller-pinned validation scratch has fewer than the ceil(cpuCount/64)
  /// words the exact-coverage pass requires.
  case scratchTooSmall(requiredWords: Int, actualWords: Int)
}

/// Outcome of admitting one complete boot set of steal lanes. Validation
/// failures occur before mutation. Charge-machine admission failures are
/// terminal boot-composition evidence: lanes already admitted remain
/// admitted, because they name live host registrations whose accounting
/// baselines may already have been consumed and cannot honestly be rewound.
public enum ParavirtualSchedulerLaneSetAdmission: Equatable, Sendable {
  case admitted
  case invalid(ParavirtualSchedulerLaneSetFailure)
  case chargeRefused(cpu: Int, refusal: ParavirtualCPUChargeAdmission)
}

/// Validate and admit exactly one architecture-correct steal lane for every
/// virtual CPU in `state`. `lanes` is a boot input, not a runtime query: it
/// must cover `0..<state.cpuCount` exactly once and every lane must already
/// be the product of the architecture's proven registration or discovery
/// operation in `ParavirtualStealLanes`.
///
/// The operation performs two bounded linear passes at boot. The first
/// validates shape, architecture format and exact CPU coverage without
/// mutating the state; the second performs the time package's own admission,
/// including the exact pre-accounting baseline sample. It never scans lanes
/// at scheduler runtime and never accepts a partial machine as if steal
/// accounting were optional after the composition chose it.
// Invariant: `state` is pinned and serialized exactly as documented on
// `ParavirtualSchedulerCPUAccountingBinding`. `visited` indexes only after a
// bounds check; its bits are validation scratch local to the boot operation.
@_semantics("tarwin.context.any")
@unsafe public func admitParavirtualSchedulerLaneSet<Barrier: SchedulerParavirtualMemoryBarrier>(
  lanes: UnsafeBufferPointer<ParavirtualStealLane>, format: ParavirtualStealFormat,
  barrierType: Barrier.Type, into state: UnsafeMutablePointer<ParavirtualSchedulerCPUAccountingState>,
  at monotonic: UInt64, visited: UnsafeMutableBufferPointer<UInt64>
) -> ParavirtualSchedulerLaneSetAdmission {
  let count = unsafe state.pointee.cpuCount
  guard lanes.count == count else {
    return .invalid(.wrongCount(expected: count, actual: lanes.count))
  }
  let words = (count + 63) / 64
  guard visited.count >= words else {
    return .invalid(.scratchTooSmall(requiredWords: words, actualWords: visited.count))
  }
  for index in 0..<words { unsafe visited[index] = 0 }
  for laneIndex in lanes.indices {
    let lane = unsafe lanes[laneIndex]
    guard lane.format == format else {
      return .invalid(.formatMismatch(lane: laneIndex, expected: format, actual: lane.format))
    }
    guard lane.cpu < UInt64(count) else {
      return .invalid(.duplicateOrInvalidCPU(lane: laneIndex, cpu: lane.cpu))
    }
    let cpu = Int(lane.cpu)
    let bit = UInt64(1) << UInt64(cpu & 63)
    let word = cpu / 64
    guard unsafe visited[word] & bit == 0 else {
      return .invalid(.duplicateOrInvalidCPU(lane: laneIndex, cpu: lane.cpu))
    }
    unsafe visited[word] |= bit
  }
  for laneIndex in lanes.indices {
    let lane = unsafe lanes[laneIndex]
    let outcome = unsafe state.pointee.admit(
      cpu: Int(lane.cpu), lane: lane, at: monotonic,
      barrier: { Barrier.memoryBarrier() })
    guard outcome == .admitted else {
      return .chargeRefused(cpu: Int(lane.cpu), refusal: outcome)
    }
  }
  return .admitted
}

#if arch(arm64) && hasFeature(Extern)
/// aarch64 form of `admitParavirtualSchedulerLaneSet`, fixing the DEN0057A
/// PV_TIME record format and production barrier at the port boundary.
@_semantics("tarwin.context.any")
@unsafe public func admitArmParavirtualSchedulerLaneSet(
  lanes: UnsafeBufferPointer<ParavirtualStealLane>,
  into state: UnsafeMutablePointer<ParavirtualSchedulerCPUAccountingState>,
  at monotonic: UInt64, visited: UnsafeMutableBufferPointer<UInt64>
) -> ParavirtualSchedulerLaneSetAdmission {
  unsafe admitParavirtualSchedulerLaneSet<ArmSchedulerParavirtualMemoryBarrier>(
    lanes: lanes, format: .arm, barrierType: ArmSchedulerParavirtualMemoryBarrier.self, into: state, at: monotonic, visited: visited)
}
#endif

#if arch(riscv64) && hasFeature(Extern)
/// rv64 form of `admitParavirtualSchedulerLaneSet`, fixing the SBI
/// steal-time record format and production barrier at the port boundary.
@_semantics("tarwin.context.any")
@unsafe public func admitRv64ParavirtualSchedulerLaneSet(
  lanes: UnsafeBufferPointer<ParavirtualStealLane>,
  into state: UnsafeMutablePointer<ParavirtualSchedulerCPUAccountingState>,
  at monotonic: UInt64, visited: UnsafeMutableBufferPointer<UInt64>
) -> ParavirtualSchedulerLaneSetAdmission {
  unsafe admitParavirtualSchedulerLaneSet<Rv64SchedulerParavirtualMemoryBarrier>(
    lanes: lanes, format: .sbi, barrierType: Rv64SchedulerParavirtualMemoryBarrier.self, into: state, at: monotonic, visited: visited)
}
#endif

#if arch(x86_64) && hasFeature(Extern)
/// x64 form of `admitParavirtualSchedulerLaneSet`, fixing the hypervisor
/// steal-time record format and production barrier at the port boundary.
@_semantics("tarwin.context.any")
@unsafe public func admitX64ParavirtualSchedulerLaneSet(
  lanes: UnsafeBufferPointer<ParavirtualStealLane>,
  into state: UnsafeMutablePointer<ParavirtualSchedulerCPUAccountingState>,
  at monotonic: UInt64, visited: UnsafeMutableBufferPointer<UInt64>
) -> ParavirtualSchedulerLaneSetAdmission {
  unsafe admitParavirtualSchedulerLaneSet<X64SchedulerParavirtualMemoryBarrier>(
    lanes: lanes, format: .x64, barrierType: X64SchedulerParavirtualMemoryBarrier.self, into: state, at: monotonic, visited: visited)
}
#endif
