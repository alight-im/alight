import TarwinIPCKernel
import TarwinMM
import TarwinObject

/// What the ring pins need from the kernel that composes them: its memory
/// serialization.
public protocol PortRingMemoryGate {
  /// Run `body` inside the memory composition's serialization and answer
  /// what it answers. Called from `Port.create`'s thread with no lock held,
  /// so it may wait for the serialization and `body` for backing storage.
  func withMemory(_ body: (borrowing MemoryComposition) -> PortRingPin) -> PortRingPin
  /// A pin was released and waits for `PortRingPins.drain` in the memory
  /// worker. Any context: it wakes the worker and does nothing else.
  @_semantics("tarwin.context.any") func memoryNeedsDrain()
}

/// The memory manager's side of a ring-backed port (Tarwin §10.5 rule 1):
/// what a kernel's `PortCallMachine` forwards `pinPortRing` and
/// `unpinPortRing` to.
@safe
public struct MemoryPortRings<Gate: PortRingMemoryGate> {
  public let pins: PortRingPins
  public let gate: Gate

  @_semantics("tarwin.context.any")
  public init(pins: PortRingPins, gate: Gate) {
    self.pins = pins
    self.gate = gate
  }

  /// `PortCallMachine.pinPortRing`.
  // Invariant: the header is the Memory object the call holds a reference
  // to; only its koid is read.
  public func pin(memory: UnsafePointer<ObjectHeader>, offset: UInt64, length: UInt64)
    -> PortRingPin
  {
    let koid = unsafe memory.pointee.koid
    let pins = self.pins
    return gate.withMemory {
      pins.pin(koid: koid, offset: offset, length: length, memory: $0)
    }
  }

  /// `PortCallMachine.unpinPortRing`.
  @_semantics("tarwin.context.any")
  public func unpin(_ pin: UInt64) {
    if pins.release(pin) { gate.memoryNeedsDrain() }
  }
}
