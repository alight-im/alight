/// Which CPU the caller runs on. The kernel's per-CPU block answers it; the
/// architecture packages keep that block's layout, not an index, so the
/// composition supplies this (Tarwin.md section 25.2.1).
public protocol ProtectedPortCPUs {
  /// CPUs the machine has: one alias, or one key state, each.
  var cpuCount: Int { get }

  /// The CPU the caller runs on, below `cpuCount`, or nil before the CPU
  /// has its block. It cannot change while interrupts are masked.
  func currentCPU() -> Int?
}
