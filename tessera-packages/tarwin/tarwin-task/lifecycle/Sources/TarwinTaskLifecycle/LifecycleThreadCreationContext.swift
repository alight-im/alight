import TarwinObject
import TarwinObjectCalls
import TarwinTaskCore

/// Thread.create context adapter that makes the initial thread-control block
/// canonical before the generic creation provider interprets it. The adapter
/// does not copy user memory itself and does not weaken the provider's
/// geometry, mapping or atomic-creation responsibilities: it validates only
/// the immutable copied 64-byte image with `InitialThreadControlBlockWire`.
/// A malformed image is refused before `createThread` can allocate or publish
/// any execution, memory or object resource.
public struct LifecycleThreadCreationContext<Base: ThreadCreationContext>: ThreadCreationContext {
  public var base: Base

  public init(base: Base) { self.base = base }

  public var userRange: Range<UInt64> { base.userRange }

  // Invariant: `destination` is the provider's fixed kernel scratch. The base
  // context performs the only user-memory access; this adapter reads only the
  // copied bytes already inside that scratch.
  public mutating func readThreadControlBlock(
    at address: UInt64, into destination: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard unsafe base.readThreadControlBlock(at: address, into: destination) else { return false }
    switch unsafe InitialThreadControlBlockWire.validate(
      UnsafeRawBufferPointer(destination), at: address) {
    case .valid: return true
    case .refused: return false
    }
  }

  public mutating func createThread(_ launch: ThreadLaunch) -> ThreadCreateOutcome {
    base.createThread(launch)
  }

  public mutating func startThread(named: UInt64) -> TarwinObjectCalls.ThreadStartOutcome {
    base.startThread(named: named)
  }
}
