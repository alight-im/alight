/// A wired source delegated to a supervisor APLIC MSI domain. Firmware owns
/// the source's trigger facts; the board owner resolves the hart index (not
/// the hart ID), reserves the source and file identity, and supplies ordered
/// 32-bit register accesses. Interrupt-object binding and serialisation
/// against other domain owners remain composition responsibilities.
public struct RvWiredMSI {
  public let source, identity: UInt32
  public let hartIndex: UInt32
  public let mode: RvAPLICSourceMode
  private let target: UInt32
  private let sources, identities: UInt32

  /// One active edge or level wire routed to the supervisor interrupt file.
  /// Detached is not a wired route and inactive cannot receive one.
  @_semantics("tarwin.context.any")
  public init?(
    source: UInt32, sources: UInt32, hartIndex: UInt32, identity: UInt32,
    identities: UInt32, mode: RvAPLICSourceMode = .levelHigh
  ) {
    guard source > 0, source <= sources, sources <= 1023, hartIndex < 1 << 14,
      identities <= 2047, identities & 63 == 63, identity > 0, identity <= identities
    else { return nil }
    switch mode {
    case .edgeRising, .edgeFalling, .levelHigh, .levelLow:
      break
    case .inactive, .detached:
      return nil
    }
    self.source = source
    self.sources = sources
    self.identity = identity
    self.identities = identities
    guard let encodedTarget = rvAPLICMSITarget(hartIndex: hartIndex, identity: identity)
    else { return nil }
    self.hartIndex = hartIndex
    self.mode = mode
    target = encodedTarget  // guest index zero: supervisor file only
  }

  @_semantics("tarwin.context.any")
  public var isLevel: Bool { mode == .levelHigh || mode == .levelLow }

  /// The exact MSI-mode target word this route programs or audits.
  @_semantics("tarwin.context.any")
  public var targetWord: UInt32 { target }

  /// Cold, exclusive domain only: never enable delivery on another owner's
  /// already active sources. The source stays masked until the local file is
  /// ready. sourcecfg is written first because target is read-only zero while
  /// the source is inactive; the target write and both readbacks follow before
  /// the domain's interrupt-enable bit is set.
  @_semantics("tarwin.context.any")
  public func installMasked(read: (UInt32) -> UInt32, write: (UInt32, UInt32) -> Void) -> Bool {
    guard let config = RvAPLICRegister.sourceConfigOffset(source: source, sources: sources),
      let dest = RvAPLICRegister.targetOffset(source: source, sources: sources)
    else { return false }
    guard read(RvAPLICRegister.domainConfig) == 0x8000_0004, read(config) == 0 else { return false }
    for word in 0...(sources / 32) where read(RvAPLICRegister.setIEBase + 4 * word) != 0 { return false }
    write(config, rvAPLICSourceConfig(mode: mode))
    write(dest, target)
    guard read(config) == UInt32(mode.rawValue), read(dest) == target else { return false }
    write(RvAPLICRegister.domainConfig, RvAPLICDomainConfig.value(enable: true, msiDelivery: true))
    return read(RvAPLICRegister.domainConfig)
      == (0x8000_0000 | RvAPLICDomainConfig.value(enable: true, msiDelivery: true))
  }

  /// Unmask the source without losing the assertion its wire is already
  /// making. In MSI delivery mode a level source's pending bit is set only by
  /// a low-to-high rectified-input transition or by setipnum while the input
  /// is high; merely clearing a stale pending bit before enabling can lose a
  /// continuously asserted level forever. The architecture's exact resampling
  /// operation is therefore setipnum for a level source. An edge source needs
  /// no write: its pending latch is architectural evidence and enabling must
  /// preserve an edge that arrived while masked.
  @_semantics("tarwin.context.any")
  public func unmask(write: (UInt32, UInt32) -> Void) {
    if isLevel { write(RvAPLICRegister.setIPNumber, source) }
    write(RvAPLICRegister.setIENumber, source)
  }

  @_semantics("tarwin.context.any")
  public func mask(write: (UInt32, UInt32) -> Void) { write(RvAPLICRegister.clearIENumber, source) }

  /// Complete service of a level wire before leaving its handler. When the
  /// device still asserts the line for another cause, setipnum reopens the
  /// pending bit even though the APLIC is ignoring the source until it has
  /// seen deassertion; when the line is low the write changes nothing. Edge
  /// sources do not use this path because an unconditional setipnum would
  /// fabricate an edge.
  @discardableResult
  @_semantics("tarwin.context.any")
  public func completeLevelService(write: (UInt32, UInt32) -> Void) -> Bool {
    guard isLevel else { return false }
    write(RvAPLICRegister.setIPNumber, source)
    return true
  }

  /// Whether this source's APLIC pending bit is set. `setip` reads back the
  /// pending array; writing that register is not involved.
  @_semantics("tarwin.context.any")
  public func pending(read: (UInt32) -> UInt32) -> Bool {
    guard let field = RvAPLICRegister.indexedOffset(
      base: RvAPLICRegister.setIPBase, source: source, sources: sources)
    else { return false }
    return read(field.offset) & field.mask != 0
  }

  /// Whether the source's rectified input is high, exactly as reading
  /// `in_clrip` reports it. For a level source this is the architectural wire
  /// test that lets a service loop drain every cause before exit.
  @_semantics("tarwin.context.any")
  public func rectifiedInput(read: (UInt32) -> UInt32) -> Bool {
    guard let field = RvAPLICRegister.indexedOffset(
      base: RvAPLICRegister.clearIPBase, source: source, sources: sources)
    else { return false }
    return read(field.offset) & field.mask != 0
  }

  /// Whether this source's enable bit is set, read from the set-enable array
  /// because the clear-enable array always reads as zero.
  @_semantics("tarwin.context.any")
  public func enabled(read: (UInt32) -> UInt32) -> Bool {
    guard let field = RvAPLICRegister.indexedOffset(
      base: RvAPLICRegister.setIEBase, source: source, sources: sources)
    else { return false }
    return read(field.offset) & field.mask != 0
  }

  /// Clear one latched edge pending bit. This is deliberately unavailable for
  /// a level route: clearing the bit while the rectified input remains high
  /// can retire the last architectural evidence of the assertion. Level
  /// service uses `rectifiedInput` and `completeLevelService` instead.
  @discardableResult
  @_semantics("tarwin.context.any")
  public func clearEdgePending(write: (UInt32, UInt32) -> Void) -> Bool {
    guard !isLevel else { return false }
    write(RvAPLICRegister.clearIPNumber, source)
    return true
  }

  /// The same route aimed at another hart index. Programming is separate so
  /// the composition can use the required order: mask the source, program the
  /// new target, synchronise the old hart through genmsi when it must know no
  /// earlier MSI is still in flight, then unmask.
  @_semantics("tarwin.context.any")
  public func retargeted(hartIndex newHartIndex: UInt32) -> RvWiredMSI? {
    RvWiredMSI(
      source: source, sources: sources, hartIndex: newHartIndex,
      identity: identity, identities: identities, mode: mode)
  }

  /// Write and read back this route's target while its enable bit is masked.
  /// Refusing an enabled source prevents a live route from being half-updated
  /// under the composition's feet; it does not order MSIs already emitted,
  /// which is what the genmsi synchronisation sequence is for.
  @_semantics("tarwin.context.any")
  public func programTargetMasked(read: (UInt32) -> UInt32, write: (UInt32, UInt32) -> Void) -> Bool {
    guard let dest = RvAPLICRegister.targetOffset(source: source, sources: sources),
      !enabled(read: read)
    else { return false }
    write(dest, target)
    return read(dest) == target
  }

  @_semantics("tarwin.context.any")
  public var enableSelect: UInt64 { UInt64(RvIMSIC.enableSelect(for: identity) ?? 0) }
  @_semantics("tarwin.context.any")
  public var enableBit: UInt64 { RvIMSIC.bit(for: identity) ?? 0 }
}
