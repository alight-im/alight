import TarwinObject
import TarwinSync

extension HandleReadView {
  /// Use the epoch domain that guards this table's tombstones and retired
  /// object storage, entered through the calling CPU's reader slot. An
  /// acquired object reference survives the read epoch.
  @_semantics("tarwin.context.any")
  public func pin(
    _ name: UInt64, kind: UInt32, need: UInt64, in domain: borrowing EpochDomain, slot: Int
  ) -> PinResult {
    domain.withRead(slot: slot) { pinWithinEpoch(name, kind: kind, need: need) }
  }
}
