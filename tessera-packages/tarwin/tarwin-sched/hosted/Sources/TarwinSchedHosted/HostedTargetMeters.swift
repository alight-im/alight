import TarwinArchHostedMachine
import TarwinSched

/// A hosted boot-owned composition of the scheduler's section 12.11 target
/// meters.
///
/// Each CPU measures in fixed storage because recording is on the dispatch
/// path. The storage is pinned here for the machine lifetime, with one
/// independent meter per CPU and one additional meter reserved for aggregate
/// readout. Per-CPU storage starts on a 64-byte boundary and occupies a whole
/// number of 64-byte lines, so one processor's hot measurement words never
/// share a cache line with another processor's meter. The aggregate meter is
/// deliberately disjoint from every CPU meter, satisfying
/// `collectTargetMeasuresLocked`'s separate-storage rule.
///
/// Construction is boot-time allocation only. Recording and readout use the
/// meter handles without further allocation and remain serialized exactly as
/// `SchedulerTargetMeter` and `KernelScheduler` require. The composition must
/// remain alive for as long as any hosted scheduler CPU can dispatch through
/// its meters.
public final class HostedKernelTargetMeterComposition: @unchecked Sendable {
  /// Processors with independently pinned target meters.
  public let cpuCount: Int

  /// The separate pinned meter a diagnostics caller aggregates into. It is
  /// not a CPU meter and is never written by a dispatch adapter.
  public var aggregate: SchedulerTargetMeter { meterComposition.aggregate }

  private let meterComposition: SchedulerTargetMeterComposition
  private let storage: UnsafeMutableRawBufferPointer

  /// Pin the meter composition of exactly the processor set `machine` has.
  /// Deriving the count from the machine keeps the platform hook from
  /// covering a different processor count through a hand-copied boot fact.
  public static func pin(machine: HostedMachine) -> HostedKernelTargetMeterComposition? {
    HostedKernelTargetMeterComposition(cpuCount: machine.cpuCount)
  }

  /// Pin one meter for every hosted CPU plus the aggregate meter. Nil when
  /// `cpuCount` is not a valid hosted processor count or the fixed storage
  /// geometry cannot be formed. Machine compositions normally use
  /// `pin(machine:)`; this count form is the validated primitive beneath it.
  public init?(cpuCount: Int) {
    guard cpuCount > 0, cpuCount <= HostedMachine.maximumCPUCount else { return nil }
    guard let wordCount = SchedulerTargetMeterComposition.storageWords(cpuCount: cpuCount)
    else { return nil }
    let (byteCount, byteOverflow) = wordCount.multipliedReportingOverflow(
      by: MemoryLayout<UInt64>.stride)
    guard !byteOverflow else { return nil }

    let storage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: byteCount, alignment: SchedulerTargetMeterComposition.cacheLineBytes)
    guard let storageBase = storage.baseAddress else {
      storage.deallocate()
      return nil
    }
    let words = storageBase.bindMemory(to: UInt64.self, capacity: wordCount)
    let wordStorage = UnsafeMutableBufferPointer(start: words, count: wordCount)
    guard let meterComposition = unsafe SchedulerTargetMeterComposition(
      cpuCount: cpuCount, storage: wordStorage)
    else {
      storage.deallocate()
      return nil
    }

    self.cpuCount = cpuCount
    self.meterComposition = meterComposition
    self.storage = storage
  }

  /// The pinned target meter of one CPU, or nil outside the composed
  /// processor set. Copies of the returned handle name the same fixed words.
  @_semantics("tarwin.context.any")
  public func meter(on cpu: Int) -> SchedulerTargetMeter? {
    meterComposition.meter(on: cpu)
  }

  deinit { storage.deallocate() }
}

/// A hosted kernel owner that pins the scheduler target-meter composition as
/// part of boot. The default platform answer exposes exactly the composed CPU
/// meter; an owner never has to reproduce the fixed storage layout or invent
/// a second meter set in its platform hook.
public protocol HostedKernelTargetMeterOwner: HostedKernelSchedulerOwner {
  /// Boot-owned target meters whose lifetime covers every scheduler CPU.
  static var targetMeterComposition: HostedKernelTargetMeterComposition { get }
}

extension HostedKernelTargetMeterOwner {
  @_semantics("tarwin.context.any")
  public static func targetMeter(on cpu: Int) -> SchedulerTargetMeter? {
    targetMeterComposition.meter(on: cpu)
  }
}
