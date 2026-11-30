import TarwinArchHostedMachine

#if os(macOS)
  import Foundation
#elseif os(Linux)
  import Glibc
#endif

// The execution engine: every selected case boots its own machine — no case
// inherits another's CPUs, frames, accounting or fault counts — runs on it
// and is scored. Execution is sequential and deterministic: the machines
// count manually, so a case's evidence is a function of the kernel code it
// drove, never of host scheduling.

/// One executed case's result: the case, the outcome its body reported and
/// how long the evidence took in host microseconds (audit context, never a
/// measurement of the kernel).
public struct HostedCaseResult: Sendable {
  public let kase: HostedCase
  public let outcome: HostedCaseOutcome
  public let durationMicroseconds: UInt64

  public init(kase: HostedCase, outcome: HostedCaseOutcome, durationMicroseconds: UInt64) {
    self.kase = kase
    self.outcome = outcome
    self.durationMicroseconds = durationMicroseconds
  }
}

/// The runner. Cases are booted one machine at a time, in registry order,
/// on the calling thread. A case whose machine cannot boot is not-verified,
/// because then nothing about the kernel was observed at all.
public struct HostedRunner: Sendable {
  public init() {}

  /// Boots a machine of the case's geometry and clock. Most cases use the
  /// registry's manual default, so time in their evidence advances only where
  /// the case advances it; a case that models a real suspend or interrupt
  /// interaction explicitly asks for the host counter.
  private func boot(for kase: HostedCase) -> HostedMachine? {
    var domain: HostedResetDomain?
    if kase.reservedBytes > 0 {
      guard let resetDomain = HostedResetDomain(reservedBytes: kase.reservedBytes) else {
        return nil
      }
      domain = resetDomain
    }
    return HostedMachine(
      cpuCount: kase.cpuCount, lineCount: kase.lineCount,
      messageVectorCount: kase.messageVectorCount, counter: kase.counter, resetDomain: domain)
  }

  public func run(_ kase: HostedCase) -> HostedCaseResult {
    let started = hostMicroseconds()
    let outcome: HostedCaseOutcome
    if let machine = boot(for: kase) {
      outcome = kase.body(HostedCaseContext(machine: machine))
    } else {
      outcome = .notVerified("the machine refused its geometry")
    }
    return HostedCaseResult(
      kase: kase, outcome: outcome,
      durationMicroseconds: hostMicroseconds() - started)
  }

  public func runAll(_ cases: [HostedCase]) -> [HostedCaseResult] {
    cases.map { run($0) }
  }
}

private func hostMicroseconds() -> UInt64 {
  #if os(macOS)
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    return mach_absolute_time() * UInt64(info.numer) / UInt64(info.denom) / 1_000
  #elseif os(Linux)
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000 + UInt64(time.tv_nsec) / 1_000
  #else
    return 0
  #endif
}
