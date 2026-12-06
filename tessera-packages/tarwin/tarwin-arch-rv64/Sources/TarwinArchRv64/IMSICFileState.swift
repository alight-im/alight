/// Canonical architectural state of one rv64 IMSIC interrupt file.
///
/// Tarwin §23.4 and §24.4 require an in-kernel interrupt-controller state
/// that can be driven, observed, snapshotted and restored without relying on
/// an implementation's private scanout format. RISC-V AIA already fixes the
/// relevant state: pending bits, enable bits, delivery control and the
/// priority threshold. This type owns that architecture-level model. It is a
/// value type with fixed maximum storage, so snapshot, migration and vCPU
/// transitions never allocate and never expose partial mutation.
///
/// Identity zero is reserved. A file's last identity is 63 modulo 64 and at
/// most 2047, so implemented bitmaps always end on a whole rv64 indirect
/// register pair. IMSIC identity numbers are also their priority numbers:
/// the numerically lowest pending and enabled identity is selected. A
/// nonzero threshold admits only identities strictly below it; zero disables
/// the threshold. `deliveryEnabled` gates only the external interrupt line,
/// never pending visibility, selection or claiming.
public struct RvIMSICFileState: Equatable, Sendable {
  private var pending: InlineArray<32, UInt64> = .init(repeating: 0)
  private var enabled: InlineArray<32, UInt64> = .init(repeating: 0)

  /// The highest implemented identity. Identity zero is never implemented.
  public let lastIdentity: UInt16
  /// The architectural EIDELIVERY bit.
  public private(set) var deliveryEnabled = false
  /// The architectural EITHRESHOLD identity/priority field.
  public private(set) var threshold: UInt16 = 0

  /// Exact whole-state equality. `InlineArray` does not yet synthesize
  /// Equatable conformance, but the architectural comparison is simply all
  /// control state and all 64 bitmap words, including words beyond the
  /// configured endpoint that must remain zero.
  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    guard left.lastIdentity == right.lastIdentity,
      left.deliveryEnabled == right.deliveryEnabled,
      left.threshold == right.threshold
    else { return false }
    for bank in 0..<32 {
      guard left.pending[bank] == right.pending[bank],
        left.enabled[bank] == right.enabled[bank]
      else { return false }
    }
    return true
  }

  /// Whether an identity count endpoint is implementable as whole 64-bit
  /// EIP/EIE bitmap words. The minimum architectural file has identities
  /// 1...63; the maximum has 1...2047.
  @_semantics("tarwin.context.any")
  public static func admits(lastIdentity: UInt16) -> Bool {
    lastIdentity >= 63 && lastIdentity <= 2047 && lastIdentity & 63 == 63
  }

  /// A reset interrupt file: no pending edges, no enabled identities,
  /// delivery off and no priority threshold. Device-reset policy for a live
  /// machine is composition work; this initializer is the architectural zero
  /// state used for a new or fully restored vCPU file.
  @_semantics("tarwin.context.any")
  public init?(lastIdentity: UInt16) {
    guard Self.admits(lastIdentity: lastIdentity) else { return nil }
    self.lastIdentity = lastIdentity
  }

  /// Restore a complete canonical snapshot. Admission happened when the
  /// snapshot value was constructed, so this initializer cannot partially
  /// mutate an existing file: it either produces the whole exact state or is
  /// not called at all.
  @_semantics("tarwin.context.any")
  public init(restoring snapshot: RvIMSICFileSnapshot) {
    lastIdentity = UInt16(snapshot.words[1])
    deliveryEnabled = snapshot.words[2] == 1
    threshold = UInt16(snapshot.words[3])
    for bank in 0..<32 {
      pending[bank] = snapshot.words[RvIMSICFileSnapshotLayout.pendingBase + bank]
      enabled[bank] = snapshot.words[RvIMSICFileSnapshotLayout.enabledBase + bank]
    }
  }

  private var bankCount: Int { Int(lastIdentity / 64) + 1 }

  @_semantics("tarwin.context.any")
  private func location(of identity: UInt16) -> (bank: Int, mask: UInt64)? {
    guard identity != 0, identity <= lastIdentity else { return nil }
    return (Int(identity / 64), UInt64(1) << UInt64(identity % 64))
  }

  /// Whether `identity` is pending, or nil when the identity is not
  /// implemented in this file. Pending state is a bit per identity rather
  /// than a queue: multiple writes of the same MSI coalesce architecturally.
  @_semantics("tarwin.context.any")
  public func isPending(_ identity: UInt16) -> Bool? {
    guard let bit = location(of: identity) else { return nil }
    return pending[bit.bank] & bit.mask != 0
  }

  /// Whether `identity` is enabled, or nil when the identity is not
  /// implemented in this file.
  @_semantics("tarwin.context.any")
  public func isEnabled(_ identity: UInt16) -> Bool? {
    guard let bit = location(of: identity) else { return nil }
    return enabled[bit.bank] & bit.mask != 0
  }

  /// Publish one message-signalled interrupt edge. Returns false for identity
  /// zero, an unimplemented identity or an identity above this file's end;
  /// no state changes in those cases. Re-posting a pending identity is
  /// idempotent because there is one pending bit, not a message count.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func post(_ identity: UInt16) -> Bool {
    guard let bit = location(of: identity) else { return false }
    pending[bit.bank] |= bit.mask
    return true
  }

  /// Clear one pending identity without delivering it. This is the exact
  /// state transition needed when the interrupt owner's device state is
  /// withdrawn or reset. It never changes enablement or the threshold.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func withdraw(_ identity: UInt16) -> Bool {
    guard let bit = location(of: identity) else { return false }
    pending[bit.bank] &= ~bit.mask
    return true
  }

  /// Change one implemented enable bit. Reserved identity zero and identities
  /// outside this file are rejected rather than treated as read-only-zero
  /// bit-banging by callers of this high-level interface.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func setEnabled(_ identity: UInt16, _ value: Bool) -> Bool {
    guard let bit = location(of: identity) else { return false }
    if value { enabled[bit.bank] |= bit.mask }
    else { enabled[bit.bank] &= ~bit.mask }
    return true
  }

  /// Set the architectural EIDELIVERY bit. This has no effect on posted or
  /// claimable state; it controls assertion of the file's external interrupt
  /// line only.
  @_semantics("tarwin.context.any")
  public mutating func setDeliveryEnabled(_ value: Bool) {
    deliveryEnabled = value
  }

  /// Set EITHRESHOLD. The field is eleven bits wide; values above 2047 are
  /// malformed and rejected without changing state.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func setThreshold(_ value: UInt16) -> Bool {
    guard value <= 2047 else { return false }
    threshold = value
    return true
  }

  /// The identity selected by the architectural priority rule, or zero for
  /// no selectable interrupt. The scan covers at most the architectural 32
  /// bitmap words and therefore has a fixed bound independent of interrupt or
  /// machine history. A nonzero threshold rejects the first selected identity
  /// at or above it; because priority order is ascending identity order, no
  /// later identity can then be eligible.
  @_semantics("tarwin.context.any")
  public func selectedIdentity() -> UInt16 {
    for bank in 0..<bankCount {
      let selectable = pending[bank] & enabled[bank]
      guard selectable != 0 else { continue }
      let identity = UInt16(bank * 64 + selectable.trailingZeroBitCount)
      if threshold == 0 || identity < threshold { return identity }
      return 0
    }
    return 0
  }

  /// The architectural nonzero TOPEI payload: the selected identity copied
  /// into both bits 26...16 and bits 10...0. Zero means no selectable
  /// interrupt. Reading this value has no claim side effect.
  @_semantics("tarwin.context.any")
  public func topei() -> UInt64 {
    let identity = UInt64(selectedIdentity())
    return identity == 0 ? 0 : identity << 16 | identity
  }

  /// Whether this file asserts its external interrupt line. Delivery gates
  /// only this line; `topei()` may still select an identity while delivery is
  /// disabled, matching the separation in the AIA register interface.
  @_semantics("tarwin.context.any")
  public var lineAsserted: Bool { deliveryEnabled && selectedIdentity() != 0 }

  /// Claim the currently selected interrupt. A successful claim atomically
  /// clears exactly that pending bit; enables, other pending identities and
  /// delivery control are unchanged. Returns zero when nothing is selectable.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func claim() -> UInt16 {
    let identity = selectedIdentity()
    guard identity != 0, let bit = location(of: identity) else { return 0 }
    pending[bit.bank] &= ~bit.mask
    return identity
  }

  /// The architectural read-modify-write TOPEI operation. The result is the
  /// pre-write TOPEI payload. Any nonzero write mask claims the currently
  /// selected pending identity; the written value does not alter priority
  /// because IMSIC priority is fixed to the identity number.
  @_semantics("tarwin.context.any")
  public mutating func writeTopei(mask: UInt64) -> UInt64 {
    let before = topei()
    if mask != 0 && before != 0 { _ = claim() }
    return before
  }

  /// Claim and return the architectural TOPEI payload in one operation.
  @_semantics("tarwin.context.any")
  public mutating func claimTopei() -> UInt64 {
    writeTopei(mask: UInt64.max)
  }

  @_semantics("tarwin.context.any")
  private static func bitmapSelector(
    _ selector: UInt64
  ) -> (isPending: Bool, pairIndex: Int)? {
    let pendingBase = UInt64(RvIMSIC.pendingSelectBase)
    let enabledBase = UInt64(RvIMSIC.enableSelectBase)
    let isPending = selector >= pendingBase && selector < pendingBase + 64
    let isEnabled = selector >= enabledBase && selector < enabledBase + 64
    guard isPending || isEnabled else { return nil }
    let number = selector - (isPending ? pendingBase : enabledBase)
    // On rv64 one indirect access covers an even/odd pair of architectural
    // 32-bit EIP/EIE registers. Naming the odd half alone is not a complete
    // register-pair access and is invalid.
    guard number & 1 == 0 else { return nil }
    return (isPending, Int(number / 2))
  }

  /// Read one indirect interrupt-file register. Implemented bitmap selectors
  /// are the even rv64 pair selectors; an odd, reserved or unimplemented
  /// selector returns nil and exposes no partial value.
  @_semantics("tarwin.context.any")
  public func readIndirect(_ selector: UInt64) -> UInt64? {
    switch selector {
    case UInt64(RvIMSIC.deliverySelect):
      return deliveryEnabled ? 1 : 0
    case UInt64(RvIMSIC.thresholdSelect):
      return UInt64(threshold)
    default:
      guard let decoded = Self.bitmapSelector(selector), decoded.pairIndex < bankCount
      else { return nil }
      return decoded.isPending ? pending[decoded.pairIndex] : enabled[decoded.pairIndex]
    }
  }

  /// Write one indirect register through the AIA read-modify-write shape.
  /// Only bits present in `mask` may change. Writes to reserved identity zero
  /// and bits beyond this file's implemented end are ignored exactly as
  /// read-only-zero hardware bits are; an invalid selector changes nothing
  /// and returns false.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func writeIndirect(_ selector: UInt64, value: UInt64, mask: UInt64) -> Bool {
    func update(_ bitmap: inout InlineArray<32, UInt64>, pairIndex: Int) {
      var writeMask = mask
      if pairIndex == 0 { writeMask &= ~UInt64(1) }
      let remaining = Int(lastIdentity) + 1 - pairIndex * 64
      let implemented: UInt64
      if remaining >= 64 { implemented = UInt64.max }
      else if remaining > 0 { implemented = (UInt64(1) << UInt64(remaining)) - 1 }
      else { implemented = 0 }
      writeMask &= implemented
      bitmap[pairIndex] = bitmap[pairIndex] & ~writeMask | value & writeMask
    }

    switch selector {
    case UInt64(RvIMSIC.deliverySelect):
      if mask & 1 != 0 { deliveryEnabled = value & 1 != 0 }
      return true
    case UInt64(RvIMSIC.thresholdSelect):
      let fieldMask = mask & UInt64(RvIMSIC.maximumIdentity)
      let next = UInt64(threshold) & ~fieldMask | value & fieldMask
      threshold = UInt16(next)
      return true
    default:
      guard let decoded = Self.bitmapSelector(selector), decoded.pairIndex < bankCount
      else { return false }
      if decoded.isPending { update(&pending, pairIndex: decoded.pairIndex) }
      else { update(&enabled, pairIndex: decoded.pairIndex) }
      return true
    }
  }

  /// Perform a complete indirect-register read-modify-write. The result is
  /// the pre-write register value, which is the destination value published
  /// by CSR read/write instructions. Invalid selectors return nil and make no
  /// state transition.
  @_semantics("tarwin.context.any")
  public mutating func readModifyWriteIndirect(
    _ selector: UInt64, value: UInt64, mask: UInt64
  ) -> UInt64? {
    guard let before = readIndirect(selector), writeIndirect(selector, value: value, mask: mask)
    else { return nil }
    return before
  }

  /// The canonical fixed-width snapshot of this exact state. The format is
  /// always 68 words, independent of the implemented identity count, so the
  /// representation is stable across migration and does not allocate.
  @_semantics("tarwin.context.any")
  public var snapshot: RvIMSICFileSnapshot {
    var words = InlineArray<68, UInt64>(repeating: 0)
    words[RvIMSICFileSnapshotLayout.version] = RvIMSICFileSnapshotLayout.formatVersion
    words[RvIMSICFileSnapshotLayout.lastIdentity] = UInt64(lastIdentity)
    words[RvIMSICFileSnapshotLayout.delivery] = deliveryEnabled ? 1 : 0
    words[RvIMSICFileSnapshotLayout.threshold] = UInt64(threshold)
    for bank in 0..<32 {
      words[RvIMSICFileSnapshotLayout.pendingBase + bank] = pending[bank]
      words[RvIMSICFileSnapshotLayout.enabledBase + bank] = enabled[bank]
    }
    return RvIMSICFileSnapshot(validatedWords: words)
  }
}

/// Word indices of the canonical rv64 IMSIC interrupt-file snapshot. The
/// format is architecture evidence, not a transport container: byte order,
/// object lifetime, authentication and machine identity are owned by the
/// snapshot composition above this package.
public enum RvIMSICFileSnapshotLayout {
  /// Word zero: exact format version. Version one is the only admitted form.
  public static let version = 0
  /// Word one: last implemented identity (63 modulo 64, at most 2047).
  public static let lastIdentity = 1
  /// Word two: EIDELIVERY, encoded exactly as zero or one.
  public static let delivery = 2
  /// Word three: EITHRESHOLD, encoded in its architectural eleven-bit range.
  public static let threshold = 3
  /// First of 32 pending-bitmap words, identity `64*n + bit` in word `n`.
  public static let pendingBase = 4
  /// First of 32 enable-bitmap words, in the same bit layout.
  public static let enabledBase = 36
  /// Fixed words in every version-one snapshot.
  public static let wordCount = 68
  public static let formatVersion: UInt64 = 1
}

/// A validated canonical IMSIC interrupt-file snapshot. Validation is
/// exacting because restoration is all-or-nothing state publication: the
/// format version, identity endpoint, control encodings, bitmap-tail bits and
/// reserved identity zero must all be architectural. Malformed input never
/// produces a partially restored file.
public struct RvIMSICFileSnapshot: Equatable, Sendable {
  /// The complete fixed-width snapshot. Word layout is
  /// `RvIMSICFileSnapshotLayout`; callers may copy these words directly into
  /// nonallocating machine-register evidence without decoding them bitwise.
  public let words: InlineArray<68, UInt64>

  /// Canonical snapshot equality over the complete fixed-width encoding.
  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    for index in 0..<RvIMSICFileSnapshotLayout.wordCount {
      guard left.words[index] == right.words[index] else { return false }
    }
    return true
  }

  @_semantics("tarwin.context.any")
  fileprivate init(validatedWords words: InlineArray<68, UInt64>) {
    self.words = words
  }

  /// Validate and retain a canonical snapshot. Bits beyond the configured
  /// last identity, including reserved identity zero in bitmap word zero,
  /// must be zero. This rejects aliasing or trailing garbage instead of
  /// silently dropping bits that a destination file cannot represent.
  @_semantics("tarwin.context.any")
  public init?(words: InlineArray<68, UInt64>) {
    guard words[RvIMSICFileSnapshotLayout.version] == RvIMSICFileSnapshotLayout.formatVersion,
      let last = UInt16(exactly: words[RvIMSICFileSnapshotLayout.lastIdentity]),
      RvIMSICFileState.admits(lastIdentity: last),
      words[RvIMSICFileSnapshotLayout.delivery] <= 1,
      words[RvIMSICFileSnapshotLayout.threshold] <= UInt64(RvIMSIC.maximumIdentity)
    else { return nil }

    let end = Int(last)
    for bank in 0..<32 {
      let first = bank * 64
      let unimplemented: UInt64
      if first > end {
        unimplemented = UInt64.max
      } else {
        let implemented = end - first + 1
        unimplemented = implemented >= 64 ? 0 : UInt64.max << UInt64(implemented)
      }
      let pendingWord = words[RvIMSICFileSnapshotLayout.pendingBase + bank]
      let enabledWord = words[RvIMSICFileSnapshotLayout.enabledBase + bank]
      let reserved = bank == 0 ? unimplemented | 1 : unimplemented
      guard pendingWord & reserved == 0, enabledWord & reserved == 0 else { return nil }
    }
    self.words = words
  }

  /// Restore the complete architectural file state. This is a pure value
  /// construction: failure would have occurred in snapshot admission, before
  /// any live file can be touched.
  @_semantics("tarwin.context.any")
  public func restore() -> RvIMSICFileState {
    RvIMSICFileState(restoring: self)
  }
}
