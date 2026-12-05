#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

import TarwinArchHostedMachine

// Asynchronous secondary CPU startup (Tarwin.md sections 6.6 and 6.7). On
// hardware the boot CPU issues one firmware call per secondary — PSCI
// `CPU_ON`, the multiprocessor wakeup mailbox or SBI HSM `hart_start` —
// and each call returns once firmware has accepted it, long before the CPU
// executes its first kernel instruction. The CPUs then come up in parallel
// and boot learns of their arrival only through what they write themselves:
// the rendezvous is the kernel's own memory, never a synchronous answer of
// the start call. The hosted machine's start firmware has exactly this
// shape, so the boot composition uses it directly rather than the machine's
// synchronous thread-spawning convenience.

/// One secondary CPU's start answer, in the terms firmware answered it.
public struct SecondaryCPUStart: Equatable, Sendable {
  public var cpu: Int
  public var status: HostedCPUStartStatus

  public init(cpu: Int, status: HostedCPUStartStatus) {
    self.cpu = cpu
    self.status = status
  }
}

/// What boot knows of the secondary CPUs' arrival once its wait ended.
/// `arrivalOrder` is exact evidence: it is what the arriving CPUs recorded
/// about themselves, in the order they recorded it, never what the start
/// calls returned. A CPU missing past the deadline is one boot continues
/// without; it is evidence for the boot log and the machine owner's fault
/// policy, not a retry of the start.
public struct SecondaryArrivalEvidence: Equatable, Sendable {
  /// The CPUs that reached the kernel entry, in arrival order.
  public var arrivalOrder: [Int]
  /// What each arriving CPU established at its kernel entry, in the same
  /// order. A record is written only after that CPU installed its keys,
  /// execution controls and per-CPU base.
  public var entries: [HostedKernelEntryRecord]
  /// Accepted CPUs that had not reached the entry when the wait ended.
  public var missing: [Int]
  /// Whether the wait ended at the deadline rather than by every accepted
  /// CPU having arrived.
  public var expired: Bool

  public init(
    arrivalOrder: [Int], entries: [HostedKernelEntryRecord] = [], missing: [Int], expired: Bool
  ) {
    self.arrivalOrder = arrivalOrder
    self.entries = entries
    self.missing = missing
    self.expired = expired
  }
}

/// Nanoseconds of the host's monotonic clock, for the bounded quanta of the
/// arrival wait. The wait's deadline itself is in machine counter ticks;
/// the host clock only bounds how long one quantum sleeps before the
/// counter is read again, so a manual machine clock cannot stall boot's
/// timekeeping.
private func secondaryBootHostNanos() -> UInt64 {
  var now = timespec()
  clock_gettime(CLOCK_MONOTONIC, &now)
  return UInt64(now.tv_sec) * 1_000_000_000 + UInt64(now.tv_nsec)
}

/// The kernel's own record of which secondary CPUs reached their entry.
/// This is the rendezvous memory of a hardware boot: arriving CPUs write
/// it themselves, boot reads it, and no firmware answer is ever evidence
/// of arrival. The monitor exists so that boot can sleep in bounded quanta
/// instead of spinning the host machine for the whole wait; the facts it
/// protects are exactly the ones a hardware rendezvous location carries.
final class SecondaryBootRendezvous: @unchecked Sendable {
  private let mutex: UnsafeMutablePointer<pthread_mutex_t>
  private let condition: UnsafeMutablePointer<pthread_cond_t>
  /// One flag per CPU of the machine: the CPU reached the kernel entry.
  private var arrived: [Bool]
  /// The CPUs firmware accepted a start for, in start order.
  private var expected: [Int]
  /// The CPUs that reached the entry, in arrival order.
  private var order: [Int]
  /// What each of those CPUs established there, in the same order.
  private var entries: [HostedKernelEntryRecord]

  init(cpuCount: Int) {
    mutex = .allocate(capacity: 1)
    mutex.initialize(to: pthread_mutex_t())
    condition = .allocate(capacity: 1)
    condition.initialize(to: pthread_cond_t())
    var result = pthread_mutex_init(mutex, nil)
    precondition(result == 0, "host mutex")
    #if os(Linux)
      var attributes = pthread_condattr_t()
      pthread_condattr_init(&attributes)
      pthread_condattr_setclock(&attributes, CLOCK_MONOTONIC)
      result = pthread_cond_init(condition, &attributes)
      pthread_condattr_destroy(&attributes)
    #else
      result = pthread_cond_init(condition, nil)
    #endif
    precondition(result == 0, "host condition")
    arrived = [Bool](repeating: false, count: cpuCount)
    expected = []
    order = []
    entries = []
  }

  deinit {
    pthread_cond_destroy(condition)
    pthread_mutex_destroy(mutex)
    condition.deallocate()
    mutex.deallocate()
  }

  /// Firmware accepted the CPU's start: boot now owes it a deadline.
  func expect(cpu: Int) {
    pthread_mutex_lock(mutex)
    expected.append(cpu)
    pthread_mutex_unlock(mutex)
  }

  /// A started CPU records itself at its kernel entry, after installing
  /// the state `entry` describes and before it becomes the scheduler's idle
  /// context. This is the rendezvous write of a hardware entry.
  func arrive(cpu: Int, entry: HostedKernelEntryRecord) {
    pthread_mutex_lock(mutex)
    if cpu >= 0, cpu < arrived.count, !arrived[cpu] {
      arrived[cpu] = true
      order.append(cpu)
      entries.append(entry)
    }
    pthread_cond_broadcast(condition)
    pthread_mutex_unlock(mutex)
  }

  /// Wait until every expected CPU has recorded its arrival or the machine
  /// counter passes `deadline` ticks. Each quantum is bounded on the host
  /// clock so that a machine counter that does not advance on its own
  /// still ends the wait once its deadline is already past, and so that
  /// the counter is the wait's only time source: the quantum length is
  /// never evidence, the counter is.
  func waitForArrivals(deadline: UInt64, counter: () -> UInt64) -> SecondaryArrivalEvidence {
    pthread_mutex_lock(mutex)
    while order.count < expected.count, counter() < deadline {
      let quantum = secondaryBootHostNanos() &+ 1_000_000
      #if os(Linux)
        var absolute = timespec(
          tv_sec: Int(quantum / 1_000_000_000), tv_nsec: Int(quantum % 1_000_000_000))
        pthread_cond_timedwait(condition, mutex, &absolute)
      #else
        let hostNow = secondaryBootHostNanos()
        if quantum > hostNow {
          let delta = quantum - hostNow
          var relative = timespec(
            tv_sec: Int(delta / 1_000_000_000), tv_nsec: Int(delta % 1_000_000_000))
          pthread_cond_timedwait_relative_np(condition, mutex, &relative)
        }
      #endif
    }
    let missing = expected.filter { cpu in
      cpu < 0 || cpu >= arrived.count || !arrived[cpu]
    }
    let evidence = SecondaryArrivalEvidence(
      arrivalOrder: order, entries: entries, missing: missing, expired: !missing.isEmpty)
    pthread_mutex_unlock(mutex)
    return evidence
  }
}
