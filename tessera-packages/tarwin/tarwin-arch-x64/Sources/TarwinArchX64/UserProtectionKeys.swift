/// x64 Protection Keys for User (PKU) encodings. PKU is optional user-mode
/// hardware: CPUID.7.0:ECX[3] enumerates the instructions, CR4.PKE enables
/// them and XSAVE component 9 preserves PKRU when the composition exposes it
/// through XCR0. These functions make the leaf and register words exact;
/// machine-wide admission, XCR0 publication and thread migration remain
/// composition work.
public enum X64UserProtectionKeys {
  /// The architectural four-bit key field is bits 62...59 of a leaf paging
  /// entry, the same positions used by supervisor keys. Key zero is the
  /// architectural reset key of every ordinary user leaf.
  public static let maximumKey: UInt8 = 15
  public static let leafKeyMask: UInt64 = 0x7800_0000_0000_0000
  public static let leafKeyShift: UInt8 = 59

  /// XSAVE component 9 is PKRU. PKRU itself is a 32-bit register.
  public static let xsaveComponent: UInt8 = 9
  public static let xsaveComponentMask: UInt64 = UInt64(1) << xsaveComponent

  @_semantics("tarwin.context.any")
  public static func validKey(_ key: UInt8) -> Bool { key <= maximumKey }

  @_semantics("tarwin.context.any")
  public static func leafKeyBits(_ key: UInt8) -> UInt64? {
    guard validKey(key) else { return nil }
    return UInt64(key) << leafKeyShift
  }

  /// Extract the architectural key field. Whether PKRU applies to the leaf
  /// depends on its User bit and CR4.PKE, not on this field's encoding.
  @_semantics("tarwin.context.any")
  public static func protectionKey(of leaf: UInt64) -> UInt8 {
    UInt8((leaf & leafKeyMask) >> leafKeyShift)
  }

  /// Return `leaf` with exactly `key` in its architectural key field. The
  /// transformation is restricted to present user leaves so a supervisor
  /// page cannot accidentally be reclassified into the user-key mechanism.
  @_semantics("tarwin.context.any")
  public static func withProtectionKey(_ leaf: UInt64, key: UInt8) -> UInt64? {
    guard validKey(key), leaf & 1 != 0, leaf & 4 != 0,
      let bits = leafKeyBits(key)
    else { return nil }
    return (leaf & ~leafKeyMask) | bits
  }

  /// Serialize PKRU. Each key owns two bits: access-disable at bit `2*key`
  /// and write-disable at bit `2*key+1`. The masks are key bitsets, not
  /// already shifted register values. PKRU has no architectural high half.
  @_semantics("tarwin.context.any")
  public static func pkru(accessDisabledKeys: UInt16 = 0, writeDisabledKeys: UInt16 = 0) -> UInt32 {
    var value: UInt32 = 0
    for key in 0..<16 {
      if accessDisabledKeys & (UInt16(1) << key) != 0 { value |= UInt32(1) << (key * 2) }
      if writeDisabledKeys & (UInt16(1) << key) != 0 { value |= UInt32(1) << (key * 2 + 1) }
    }
    return value
  }

  /// A representable PKRU value has no bits outside its low 32 bits. The
  /// register itself is 32 bits wide; RDPKRU zero-extends it into EAX.
  @_semantics("tarwin.context.any")
  public static func pkruValid(_ value: UInt64) -> Bool { value <= UInt64(UInt32.max) }

  /// Decode one key's access/write-disable pair in the architectural order.
  @_semantics("tarwin.context.any")
  public static func pkruPair(
    _ value: UInt64, key: UInt8
  ) -> (accessDisabled: Bool, writeDisabled: Bool)? {
    guard pkruValid(value), validKey(key) else { return nil }
    let shift = UInt64(key) * 2
    return (value & (UInt64(1) << shift) != 0, value & (UInt64(1) << (shift + 1)) != 0)
  }

  /// Whether PKRU permits a data read on a page carrying `key`. Protection
  /// keys never restrict instruction fetches; execute permission remains the
  /// leaf/XD mechanism alone.
  @_semantics("tarwin.context.any")
  public static func pkruAllowsAccess(_ value: UInt64, key: UInt8) -> Bool {
    guard let pair = pkruPair(value, key: key) else { return false }
    return !pair.accessDisabled
  }

  /// Writes require both the access-disable and write-disable bits to be
  /// clear. AD alone suppresses every data access, including writes.
  @_semantics("tarwin.context.any")
  public static func pkruAllowsWrite(_ value: UInt64, key: UInt8) -> Bool {
    guard let pair = pkruPair(value, key: key) else { return false }
    return !pair.accessDisabled && !pair.writeDisabled
  }
}

/// Whether XCR0 makes the PKRU XSAVE component architecturally present.
@_semantics("tarwin.context.any")
public func x64XCR0UserProtectionKeysEnabled(_ value: UInt64) -> Bool {
  value & X64UserProtectionKeys.xsaveComponentMask != 0
}

/// The machine XCR0 value used when CPUID proves both PKU instructions and
/// the PKRU XSAVE component. The ordinary x87/SSE/AVX baseline must already
/// be complete; adding component 9 changes no other component bit. A caller
/// passes `X64TargetFeatures.userProtectionKeyState` as `usableState` after
/// its machine-wide intersection, never a single CPU's unqualified bit.
@_semantics("tarwin.context.any")
public func x64XCR0UserProtectionKeysMachineValue(current: UInt64, usableState: Bool) -> UInt64? {
  guard usableState,
    current & x64XSaveOrdinaryComponentMask == x64XSaveOrdinaryComponentMask
  else { return nil }
  return current | X64UserProtectionKeys.xsaveComponentMask
}
