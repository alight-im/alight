/// A wired level-high source delegated to a supervisor APLIC MSI domain.
/// The board owner resolves the hart index (not the hart ID), reserves the
/// source and file identity, and supplies ordered 32-bit register accesses.
public struct RvWiredMSI {
  public let source, identity: UInt32
  private let target: UInt32
  private let sources: UInt32

  @_semantics("tarwin.context.any")
  public init?(source: UInt32, sources: UInt32, hartIndex: UInt32, identity: UInt32, identities: UInt32) {
    guard source > 0, source <= sources, sources <= 1023, hartIndex < 1 << 14,
      identities <= 2047, identities & 63 == 63, identity > 0, identity <= identities
    else { return nil }
    self.source = source
    self.sources = sources
    self.identity = identity
    target = hartIndex << 18 | identity  // guest index zero: supervisor file only
  }

  /// Cold, exclusive domain only: never enable delivery on another owner's
  /// already active sources. Source stays masked until the local file is ready.
  @_semantics("tarwin.context.any")
  public func installMasked(read: (UInt32) -> UInt32, write: (UInt32, UInt32) -> Void) -> Bool {
    guard let config = RvAPLICRegister.sourceConfigOffset(source: source, sources: sources),
      let dest = RvAPLICRegister.targetOffset(source: source, sources: sources)
    else { return false }
    guard read(RvAPLICRegister.domainConfig) == 0x8000_0004, read(config) == 0 else { return false }
    for word in 0...(sources / 32) where read(RvAPLICRegister.setIEBase + 4 * word) != 0 { return false }
    write(config, RvAPLICSourceMode.levelHigh.rawValue)
    write(dest, target)
    guard read(config) == RvAPLICSourceMode.levelHigh.rawValue, read(dest) == target else { return false }
    write(RvAPLICRegister.domainConfig, RvAPLICDomainConfig.value(enable: true, msiDelivery: true))
    return read(RvAPLICRegister.domainConfig)
      == (0x8000_0000 | RvAPLICDomainConfig.value(enable: true, msiDelivery: true))
  }

  /// Re-sample an asserted level before enabling; an MSI consumes its APLIC
  /// pending bit. Call after servicing the device or on initial registration.
  @_semantics("tarwin.context.any")
  public func unmask(write: (UInt32, UInt32) -> Void) {
    write(RvAPLICRegister.clearIPNumber, source)
    write(RvAPLICRegister.setIENumber, source)
  }

  @_semantics("tarwin.context.any")
  public func mask(write: (UInt32, UInt32) -> Void) { write(RvAPLICRegister.clearIENumber, source) }

  @_semantics("tarwin.context.any")
  public var enableSelect: UInt64 { UInt64(RvIMSIC.enableSelect(for: identity) ?? 0) }
  @_semantics("tarwin.context.any")
  public var enableBit: UInt64 { RvIMSIC.bit(for: identity) ?? 0 }
}
