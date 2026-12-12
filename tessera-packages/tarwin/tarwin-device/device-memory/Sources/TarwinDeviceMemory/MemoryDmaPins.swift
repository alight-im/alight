import TarwinDevice
import TarwinDeviceKernel
import TarwinMM
import TarwinObject

/// What the DMA pins need from the kernel that composes them: its memory
/// serialization and the services DMA takes from other packages.
public protocol DmaMemoryGate {
  /// Run `body` inside the memory composition's serialization and answer
  /// what it answers. Called from a system call's thread with no lock held,
  /// so it may wait for the serialization and `body` for backing storage.
  mutating func withMemory(_ body: (borrowing MemoryComposition) -> DmaPrepared) -> DmaPrepared
  /// A pin was released and waits for `DmaPagePins.drain` in the memory
  /// worker. Under the device lock with preemption disabled: it wakes the
  /// worker and does nothing else.
  mutating func memoryNeedsDrain()
  /// One word from the kernel's random generator; nil when none is ready.
  /// Under the device lock.
  mutating func randomWord() -> UInt64?
  /// Acquire one peer mapping's reference to the reservation of a peer
  /// consent (Tarwin §19.4 rule 4). Under the device lock; false refuses
  /// before an IOVA entry or translation exists.
  mutating func acquirePeerConsent(_ consent: UInt64) -> Bool
  /// Give back one retired mapping's reference to the reservation of a
  /// peer consent (Tarwin §19.4 rule 4). Under the device lock.
  mutating func releasePeerConsent(_ consent: UInt64) -> Bool
  /// Developer-mode recording (Tarwin §33). Under the device lock.
  mutating func recordDmaMap(lease: GroupLease, memory: UInt64, span: DmaSpan, iova: UInt64)
  mutating func recordDmaUnmap(lease: GroupLease, iova: UInt64, bytes: UInt64)
}

extension DmaMemoryGate {
  @_semantics("tarwin.context.any")
  public mutating func recordDmaMap(
    lease: GroupLease, memory: UInt64, span: DmaSpan, iova: UInt64
  ) {}
  @_semantics("tarwin.context.any")
  public mutating func recordDmaUnmap(lease: GroupLease, iova: UInt64, bytes: UInt64) {}
}

/// The memory manager's side of DMA (Tarwin §19.4 rule 2): the
/// `DmaMemoryPins` a kernel gives `IommuDma`. Pages are pinned by `prepare`,
/// before the device call takes a lock; under the device lock this value
/// only reads the frames of a pin and hands a retired pin to the memory
/// worker.
@safe
public struct MemoryDmaPins<Gate: DmaMemoryGate>: DmaMemoryPins {
  public let pins: DmaPagePins
  public var gate: Gate

  @_semantics("tarwin.context.any")
  public init(pins: DmaPagePins, gate: Gate) {
    self.pins = pins
    self.gate = gate
  }

  // Invariant: the header is the Memory object the call holds a reference
  // to; only its koid is read.
  public mutating func prepare(_ memory: UnsafePointer<ObjectHeader>, span: DmaSpan)
    -> DmaPrepared?
  {
    let koid = unsafe memory.pointee.koid
    let pins = self.pins
    return gate.withMemory { pins.prepare(koid: koid, span: span, memory: $0) }
  }
  // Every pin is made by `prepare`: nothing of the memory manager can be
  // read or pinned under the device lock.
  // Invariant: nothing is read through the header.
  @_semantics("tarwin.context.any")
  public mutating func bytes(of memory: UnsafePointer<ObjectHeader>) -> UInt64? { nil }
  // Invariant: nothing is read through the header.
  @_semantics("tarwin.context.any")
  public mutating func pin(_ memory: UnsafePointer<ObjectHeader>, span: DmaSpan) -> UInt64 { 0 }
  @_semantics("tarwin.context.any")
  public mutating func frame(pin: UInt64, page: UInt64) -> UInt64? {
    pins.frame(pin: pin, page: page)
  }
  @_semantics("tarwin.context.any")
  public mutating func unpin(_ pin: UInt64) -> Bool {
    guard pins.release(pin) else { return false }
    gate.memoryNeedsDrain()
    return true
  }
  @_semantics("tarwin.context.any")
  public mutating func acquirePeerConsent(_ consent: UInt64) -> Bool {
    gate.acquirePeerConsent(consent)
  }
  @_semantics("tarwin.context.any")
  public mutating func releasePeerConsent(_ consent: UInt64) -> Bool {
    gate.releasePeerConsent(consent)
  }
  @_semantics("tarwin.context.any")
  public mutating func randomWord() -> UInt64? { gate.randomWord() }
  @_semantics("tarwin.context.any")
  public mutating func recordDmaMap(
    lease: GroupLease, memory: UInt64, span: DmaSpan, iova: UInt64
  ) {
    gate.recordDmaMap(lease: lease, memory: memory, span: span, iova: iova)
  }
  @_semantics("tarwin.context.any")
  public mutating func recordDmaUnmap(lease: GroupLease, iova: UInt64, bytes: UInt64) {
    gate.recordDmaUnmap(lease: lease, iova: iova, bytes: bytes)
  }
}
