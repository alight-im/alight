/// One independently stored value per CPU over caller-owned storage. The
/// architecture layer supplies the current CPU index; storage must be pinned
/// until all CPUs have left every critical section using it.
@safe
public struct PerCPUVariable<Element>: ~Copyable {
  private let storage: UnsafeMutableBufferPointer<Element>
  public let cpuCount: Int

  // Invariant: The caller of this `@unsafe` initializer vouches that `storage`
  // holds one initialized element per CPU, pinned for the variable's lifetime.
  @_semantics("tarwin.context.any")
  @unsafe public init?(storage: UnsafeMutableBufferPointer<Element>, cpuCount: Int) {
    guard cpuCount > 0, cpuCount <= storage.count else { return nil }
    unsafe self.storage = unsafe storage
    self.cpuCount = cpuCount
  }

  @_semantics("tarwin.context.any")
  public func exists(forCPU cpu: Int) -> Bool {
    cpu >= 0 && cpu < cpuCount
  }

  /// Access one CPU's slot. Interrupt or migration exclusion is the caller's
  /// architecture-specific responsibility and is documented at that boundary.
  // Invariant: `exists(forCPU:)` checked `cpu` against the CPU count, which the
  // initializer checked against `storage.count`, so the slot is inside the
  // buffer. Access to it is the caller's to serialize, which is why this is
  // `@unsafe`.
  @_semantics("tarwin.context.any")
  @unsafe public func slot(forCPU cpu: Int) -> UnsafeMutablePointer<Element>? {
    guard exists(forCPU: cpu), let base = unsafe storage.baseAddress else { return nil }
    return unsafe base + cpu
  }

  // Invariant: `slot(forCPU:)` returns a pointer inside `storage` or nil. The
  // caller of this `@unsafe` function vouches that nothing else touches this
  // CPU's slot during `body` (interrupts masked or migration disabled).
  @_semantics("tarwin.context.any")
  @unsafe public func withSlot<R: ~Copyable>(forCPU cpu: Int, _ body: (inout Element) -> R) -> R? {
    guard let slot = unsafe slot(forCPU: cpu) else { return nil }
    return unsafe body(&slot.pointee)
  }
}
