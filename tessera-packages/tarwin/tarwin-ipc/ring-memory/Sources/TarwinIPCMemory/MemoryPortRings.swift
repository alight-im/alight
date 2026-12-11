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
  /// Run `body` inside the same serialization from the memory worker and
  /// answer how many released pins it drained. The worker may wait for the
  /// serialization; `body` unmaps and settles window translations before it
  /// unpins their frames, exactly as `PortRingPins.drain` specifies.
  func withMemoryDrain(_ body: (borrowing MemoryComposition) -> Int) -> Int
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

  /// Whether a release is waiting for the memory worker. Any context, as
  /// `PortRingPins.needsDrain`: the kernel's worker-wake edge may poll it,
  /// but must evaluate it again after a drain because releases are
  /// concurrent with the worker.
  public var needsDrain: Bool {
    @_semantics("tarwin.context.any") get { pins.needsDrain }
  }

  @_semantics("tarwin.context.any")
  public init(pins: PortRingPins, gate: Gate) {
    self.pins = pins
    self.gate = gate
  }

  /// `PortCallMachine.pinPortRing`.
  // Invariant: the header is the Memory object the call holds a reference
  // to; only its koid is read.
  @_semantics("tarwin.context.sleepable")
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

  /// The memory worker's half of `unpin`: drain every released pin inside
  /// the same memory serialization that pinned it. The returned count is
  /// exact evidence for the worker's loop; zero means no release was pending.
  /// A release can arrive after the worker observed the list but before this
  /// serialization begins, so callers that need quiescence evaluate
  /// `pins.needsDrain` again after the drain rather than treating zero as a
  /// stable snapshot.
  @_semantics("tarwin.context.sleepable")
  public func drain() -> Int {
    gate.withMemoryDrain { memory in pins.drain(memory: memory) }
  }
}
