/// One independently stored value per CPU over caller-owned storage. The
/// architecture layer supplies the current CPU index; storage must be pinned
/// until all CPUs have left every critical section using it.
public struct PerCPUVariable<Element>: ~Copyable {
  private let storage: UnsafeMutableBufferPointer<Element>
  public let cpuCount: Int

  @unsafe public init?(storage: UnsafeMutableBufferPointer<Element>, cpuCount: Int) {
    guard cpuCount > 0, cpuCount <= storage.count else { return nil }
    self.storage = storage
    self.cpuCount = cpuCount
  }

  public func exists(forCPU cpu: Int) -> Bool {
    cpu >= 0 && cpu < cpuCount
  }

  /// Access one CPU's slot. Interrupt or migration exclusion is the caller's
  /// architecture-specific responsibility and is documented at that boundary.
  @unsafe public func slot(forCPU cpu: Int) -> UnsafeMutablePointer<Element>? {
    guard exists(forCPU: cpu), let base = storage.baseAddress else { return nil }
    return base + cpu
  }

  @unsafe public func withSlot<R: ~Copyable>(forCPU cpu: Int, _ body: (inout Element) -> R) -> R? {
    guard let slot = slot(forCPU: cpu) else { return nil }
    return body(&slot.pointee)
  }
}
