import TarwinBlock
import TarwinBlockQos
import TarwinBlockWire

/// The production device-owner composition of section 20.2's issuer rule.
/// `Base` remains the owner of DMA grants, rings, driver faults and block
/// events; `Threading` is the machine's authenticated snapshot of the
/// running thread and its job. The wrapper is the one place those halves
/// meet, so a composition cannot accidentally ask a driver, a client or a
/// cached volume property for the class.
///
/// The wrapper itself is move-only because both halves may be. It adds no
/// queueing, locking or state of its own: every operation is forwarded under
/// the channel serialization that `TrfsBlockLink` already requires, and an
/// issuer report is read at the instant the command is made.
public struct TrfsBlockQosLink<
  Base: TrfsBlockLink & ~Copyable,
  Threading: BlockQosThreading & ~Copyable
>: TrfsBlockLink, ~Copyable {
  public var base: Base
  public var threading: Threading

  public init(base: consuming Base, threading: consuming Threading) {
    self.base = base
    self.threading = threading
  }

  public mutating func grant(data: UInt64, bytes: Int, deviceWrites: Bool, list: UInt64) -> Bool {
    base.grant(data: data, bytes: bytes, deviceWrites: deviceWrites, list: list)
  }

  public mutating func retire(data: UInt64, bytes: Int, list: UInt64) {
    base.retire(data: data, bytes: bytes, list: list)
  }

  public mutating func notify(queue: UInt32) {
    base.notify(queue: queue)
  }

  public mutating func wait(queue: UInt32) -> TrfsBlockEvent {
    base.wait(queue: queue)
  }

  public mutating func fault(queue: UInt32) {
    base.fault(queue: queue)
  }

  public mutating func observe(_ event: BlockEvent) {
    base.observe(event)
  }

  /// The running thread's effective class lowered by its job's I/O ceiling,
  /// or nil in the threadless boot context. This is exactly
  /// `BlockQosIssuer`'s rule; keeping the composition here means the volume
  /// never reimplements ceiling arithmetic.
  public mutating func issuer() -> IoQos? {
    BlockQosIssuer.issuerClass(&threading)
  }
}
