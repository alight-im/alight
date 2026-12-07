/// Indirect-register selectors of one RISC-V IMSIC interrupt file.
///
/// These are the architected `siselect`/`vsiselect` values, not byte offsets
/// in the message-signalling aperture. `topei` is deliberately absent: it is
/// a CSR claim interface rather than a selectable indirect register.
public enum IMSICIndirectRegister {
  public static let eidelivery: UInt64 = 0x70
  public static let eithreshold: UInt64 = 0x72
  public static let eip0: UInt64 = 0x80
  public static let eie0: UInt64 = 0xc0
  public static let registerCount: UInt64 = 64
  public static let maximumIdentity: UInt64 = 2047
}

/// One IMSIC guest interrupt-file's architectural state.
///
/// Identity zero is reserved. The configured last identity is 63 modulo 64,
/// so the file always covers whole 64-identity bitmap words up to the
/// architectural maximum of 2047. TOPI prioritizes the lowest pending and
/// enabled identity strictly below `threshold`; a zero threshold means no
/// software priority ceiling. `delivery` gates only the external interrupt
/// line, never the visible pending state or a claim.
///
/// The indirect-register operations implement the rv64 form of the AIA
/// register interface: EIP/EIE accesses are valid only at even register
/// numbers and report or update the adjacent pair as one 64-bit value.
/// Partial masks are honored bit by bit; identity zero of EIP0/EIE0 is
/// read-only zero. This is the same observable behavior as QEMU's reference
/// IMSIC model, including reset clearing delivery, threshold and enables
/// while retaining already posted pending edges.
public struct GuestInterruptFile {
  private var pending: InlineArray<32, UInt64> = .init(repeating: 0)
  private var enabled: InlineArray<32, UInt64> = .init(repeating: 0)
  public let lastID: UInt16
  public var delivery = false
  public var threshold: UInt16 = 0

  public init?(lastID: UInt16) {
    guard (63...2047).contains(lastID), lastID % 64 == 63 else { return nil }
    self.lastID = lastID
  }

  private var bankCount: Int { Int(lastID / 64) + 1 }

  private func bit(_ id: UInt16) -> (bank: Int, mask: UInt64)? {
    guard id != 0, id <= lastID else { return nil }
    return (Int(id / 64), UInt64(1) << (id % 64))
  }

  /// Post one message-signalled interrupt edge. Re-posting an already
  /// pending identity is idempotent because the architectural state is a
  /// pending bit, not a queue of messages.
  public mutating func post(_ id: UInt16) -> Bool {
    guard let location = bit(id) else { return false }
    pending[location.bank] |= location.mask
    return true
  }

  public mutating func setEnabled(_ id: UInt16, _ value: Bool) -> Bool {
    guard let location = bit(id) else { return false }
    if value { enabled[location.bank] |= location.mask }
    else { enabled[location.bank] &= ~location.mask }
    return true
  }

  /// The identity TOPI selects, or zero for none. The scan is bounded by the
  /// architectural 32 bitmap words rather than by machine or interrupt
  /// history.
  public func top() -> UInt16 {
    for bank in 0..<bankCount {
      let bits = pending[bank] & enabled[bank]
      guard bits != 0 else { continue }
      let id = UInt16(bank * 64 + bits.trailingZeroBitCount)
      return threshold == 0 || id < threshold ? id : 0
    }
    return 0
  }

  /// The architectural `topei` payload: the selected identity in both the
  /// interrupt-identity field bits 26...16 and the priority field bits
  /// 10...0. IMSIC files use the identity itself as priority.
  public func topEI() -> UInt64 {
    let id = UInt64(top())
    return id == 0 ? 0 : (id << 16) | id
  }

  public var lineAsserted: Bool { delivery && top() != 0 }

  /// Claim and clear the currently selected pending identity. This is the
  /// state transition of a write to TOPEI; reading TOPEI alone has no such
  /// side effect.
  public mutating func claim() -> UInt16 {
    let id = top()
    if let location = id == 0 ? nil : bit(id) {
      pending[location.bank] &= ~location.mask
    }
    return id
  }

  /// The architectural read-modify-write TOPEI operation. The value returned
  /// is the pre-write TOPEI payload. Any nonzero write mask claims (clears)
  /// the currently selected pending identity; the written data bits have no
  /// effect because identity priority is fixed by hardware. This distinction
  /// is essential for correct CSR read/write emulation.
  public mutating func writeTopEI(mask: UInt64) -> UInt64 {
    let encoded = topEI()
    if mask != 0, encoded != 0 { _ = claim() }
    return encoded
  }

  /// Claim as the architectural TOPEI payload, or zero when no interrupt is
  /// eligible.
  public mutating func claimTopEI() -> UInt64 {
    writeTopEI(mask: UInt64.max)
  }

  private static func bitmapSelector(
    _ selector: UInt64
  ) -> (isPending: Bool, pairIndex: Int)? {
    let isPending = selector >= IMSICIndirectRegister.eip0
      && selector < IMSICIndirectRegister.eip0 + IMSICIndirectRegister.registerCount
    let isEnabled = selector >= IMSICIndirectRegister.eie0
      && selector < IMSICIndirectRegister.eie0 + IMSICIndirectRegister.registerCount
    guard isPending || isEnabled else { return nil }
    let number = selector - (isPending ? IMSICIndirectRegister.eip0 : IMSICIndirectRegister.eie0)
    // On rv64 one indirect access covers an even/odd pair of the
    // architectural 32-bit EIP/EIE registers. Naming the odd half alone is
    // not a complete register-pair access and is invalid.
    guard number & 1 == 0 else { return nil }
    return (isPending, Int(number / 2))
  }

  private func bitmapValue(pairIndex: Int, pendingBits: Bool) -> UInt64 {
    let firstIdentity = pairIndex * 64
    guard firstIdentity <= Int(lastID) else { return 0 }
    let bank = pairIndex
    return pendingBits ? pending[bank] : enabled[bank]
  }

  /// Read one indirect register, or nil for a selector that is not an
  /// implemented aligned EIP/EIE pair, EIDELIVERY or EITHRESHOLD.
  public func readIndirect(_ selector: UInt64) -> UInt64? {
    switch selector {
    case IMSICIndirectRegister.eidelivery:
      return delivery ? 1 : 0
    case IMSICIndirectRegister.eithreshold:
      return UInt64(threshold)
    default:
      guard let decoded = Self.bitmapSelector(selector), decoded.pairIndex < bankCount
      else { return nil }
      return bitmapValue(pairIndex: decoded.pairIndex, pendingBits: decoded.isPending)
    }
  }

  /// Perform the complete architectural indirect-register read-modify-write
  /// operation. The result is the register's value before any bits changed,
  /// which is what CSR read/write instructions publish to their destination.
  /// The result is nil when the selector does not name an implemented aligned
  /// register pair or control register; in that case no state changes.
  public mutating func readModifyWriteIndirect(
    _ selector: UInt64, value: UInt64, mask: UInt64
  ) -> UInt64? {
    guard let old = readIndirect(selector) else { return nil }
    guard writeIndirect(selector, value: value, mask: mask) else { return nil }
    return old
  }

  /// Write one indirect register through the AIA read-modify-write primitive.
  /// Only bits set in `mask` change. EIDELIVERY admits only bit zero and
  /// EITHRESHOLD only the architectural eleven-bit identity field; bitmap
  /// writes outside the implemented identity range and bit zero of pair zero
  /// are ignored exactly as read-only-zero hardware bits are. Use
  /// `readModifyWriteIndirect` when emulating a CSR access whose destination
  /// must receive the pre-write value.
  @discardableResult
  public mutating func writeIndirect(_ selector: UInt64, value: UInt64, mask: UInt64) -> Bool {
    func update(_ current: inout InlineArray<32, UInt64>, pairIndex: Int) {
      let bank = pairIndex
      var writeMask = mask
      if bank == 0 { writeMask &= ~UInt64(1) }
      let implementedBits: UInt64
      let remaining = Int(lastID) + 1 - bank * 64
      if remaining >= 64 { implementedBits = UInt64.max }
      else if remaining > 0 { implementedBits = (UInt64(1) << UInt64(remaining)) - 1 }
      else { implementedBits = 0 }
      writeMask &= implementedBits
      current[bank] = (current[bank] & ~writeMask) | (value & writeMask)
    }

    switch selector {
    case IMSICIndirectRegister.eidelivery:
      if mask & 1 != 0 { delivery = value & 1 != 0 }
      return true
    case IMSICIndirectRegister.eithreshold:
      let fieldMask = mask & IMSICIndirectRegister.maximumIdentity
      let next = (UInt64(threshold) & ~fieldMask) | (value & fieldMask)
      threshold = UInt16(next)
      return true
    default:
      guard let decoded = Self.bitmapSelector(selector) else { return false }
      guard decoded.pairIndex < bankCount else { return false }
      if decoded.isPending {
        update(&pending, pairIndex: decoded.pairIndex)
      } else {
        update(&enabled, pairIndex: decoded.pairIndex)
      }
      return true
    }
  }

  /// Device-reset publication. Pending edges are retained because they are
  /// message state already accepted from the device side; software-owned
  /// delivery control and enablement return to their reset values.
  public mutating func reset() {
    delivery = false
    threshold = 0
    for index in enabled.indices { enabled[index] = 0 }
  }
}

/// Register set 5 on rv64: the complete architectural state of one IMSIC
/// guest interrupt file. The transport is architecture-independent even
/// though this layout is rv64-specific; the backing knows which interrupt
/// controller the machine was created with.
///
/// Word zero is the configured last identity. It is consistency evidence,
/// not a resize operation: a restore into a file of another size is not the
/// same machine state. Word one is EIDELIVERY bit zero, word two
/// EITHRESHOLD, words three through thirty-four are the thirty-two pending
/// bitmap banks and words thirty-five through sixty-six the enabled banks.
/// Banks above the configured file size are zero in a capture and must be
/// zero in a restore. The fixed maximum keeps transfer cost independent of
/// how many interrupts are pending.
public struct RVInterruptFileState: Equatable, Sendable {
  public static let wordCount = 67
  public static let lastIdentityWord = 0
  public static let deliveryWord = 1
  public static let thresholdWord = 2
  public static let pendingWordBase = 3
  public static let enabledWordBase = 35

  public var words: InlineArray<67, UInt64>

  public init() { words = .init(repeating: 0) }

  public init?(_ buffer: UnsafeBufferPointer<UInt64>) {
    guard buffer.count == Self.wordCount else { return nil }
    words = .init(repeating: 0)
    for index in 0..<Self.wordCount { words[index] = buffer[index] }
  }

  public func copy(into buffer: UnsafeMutableBufferPointer<UInt64>) {
    precondition(buffer.count == Self.wordCount)
    for index in 0..<Self.wordCount { buffer[index] = words[index] }
  }

  public static func == (a: RVInterruptFileState, b: RVInterruptFileState) -> Bool {
    for index in 0..<wordCount where a.words[index] != b.words[index] { return false }
    return true
  }
}

extension GuestInterruptFile {
  /// Capture the complete file in the register-set transport shape. The
  /// result is a snapshot only; no pending edge is claimed and no delivery
  /// control changes.
  public func capture() -> RVInterruptFileState {
    var state = RVInterruptFileState()
    state.words[RVInterruptFileState.lastIdentityWord] = UInt64(lastID)
    state.words[RVInterruptFileState.deliveryWord] = delivery ? 1 : 0
    state.words[RVInterruptFileState.thresholdWord] = UInt64(threshold)
    for bank in 0..<32 {
      state.words[RVInterruptFileState.pendingWordBase + bank] =
        bank < bankCount ? pending[bank] : 0
      state.words[RVInterruptFileState.enabledWordBase + bank] =
        bank < bankCount ? enabled[bank] : 0
    }
    return state
  }

  /// Replace the whole file with one `capture` could have produced for a
  /// file of this size. False leaves every bit unchanged. The prevalidation
  /// is what makes restoration transactional: malformed bitmap evidence is
  /// rejected before pending or enabled state is replaced, rather than
  /// producing a half-migrated interrupt file.
  public mutating func restore(_ state: RVInterruptFileState) -> Bool {
    guard state.words[RVInterruptFileState.lastIdentityWord] == UInt64(lastID),
      state.words[RVInterruptFileState.deliveryWord] <= 1,
      state.words[RVInterruptFileState.thresholdWord] <= IMSICIndirectRegister.maximumIdentity
    else { return false }

    for bank in 0..<32 {
      let pendingBits = state.words[RVInterruptFileState.pendingWordBase + bank]
      let enabledBits = state.words[RVInterruptFileState.enabledWordBase + bank]
      let remaining = Int(lastID) + 1 - bank * 64
      let implemented: UInt64
      if remaining >= 64 { implemented = UInt64.max }
      else if remaining > 0 { implemented = (UInt64(1) << UInt64(remaining)) - 1 }
      else { implemented = 0 }
      guard pendingBits & ~implemented == 0, enabledBits & ~implemented == 0 else { return false }
      if bank == 0 {
        // Identity zero is reserved by the architecture and can never be
        // pending or enabled in a file produced by the operations above.
        guard pendingBits & 1 == 0, enabledBits & 1 == 0 else { return false }
      }
    }

    delivery = state.words[RVInterruptFileState.deliveryWord] == 1
    threshold = UInt16(state.words[RVInterruptFileState.thresholdWord])
    for bank in 0..<32 {
      pending[bank] = state.words[RVInterruptFileState.pendingWordBase + bank]
      enabled[bank] = state.words[RVInterruptFileState.enabledWordBase + bank]
    }
    return true
  }
}
