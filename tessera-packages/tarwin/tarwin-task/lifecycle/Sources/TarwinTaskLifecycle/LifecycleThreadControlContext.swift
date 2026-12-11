import TarwinKernelCalls
import TarwinTaskCore

/// Current-thread control context adapter enforcing the scalar part of the
/// canonical replacement-control-block geometry before architecture or memory
/// evidence is consulted. Zero and non-64-byte-aligned thread pointers can
/// never name the TVISA control block, so they are malformed at the lifecycle
/// boundary. Range, stack/guard disjointness, writability, exact-generation
/// liveness and machine-register representability remain the base context's
/// proofs; this adapter adds no second copy of them.
public struct LifecycleThreadControlContext<Base: ThreadControlContext>: ThreadControlContext {
  public var base: Base

  public init(base: Base) { self.base = base }

  public mutating func yieldNow() { base.yieldNow() }

  public mutating func sleep(until deadline: UInt64) -> Bool {
    base.sleep(until: deadline)
  }

  public func tlsBase() -> UInt64 { base.tlsBase() }

  public mutating func setTlsBase(_ base: UInt64) {
    self.base.setTlsBase(base)
  }

  public mutating func replaceTlsBase(_ base: UInt64) -> Bool {
    guard base != 0, base % InitialThreadControlBlockWire.alignment == 0 else { return false }
    return self.base.replaceTlsBase(base)
  }
}
