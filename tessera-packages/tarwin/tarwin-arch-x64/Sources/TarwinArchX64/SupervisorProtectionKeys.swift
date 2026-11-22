/// x64 Protection Keys for Supervisor (PKS) encodings used by the gated
/// writer. PKS is optional hardware; CPUID evidence, machine-wide feature
/// intersection, CR4.PKS activation and interrupt-masked write windows remain
/// composition work. These functions only make the architectural leaf and
/// IA32_PKRS words exact.
public enum X64SupervisorProtectionKeys {
  /// IA32_PKRS, the supervisor protection-rights MSR.
  public static let msr: UInt32 = 0x6e1

  /// The architectural four-bit key field is bits 62...59 of a leaf paging
  /// entry. Key zero is the ordinary unrestricted key.
  public static let maximumKey: UInt8 = 15
  public static let leafKeyMask: UInt64 = 0x7800_0000_0000_0000
  public static let leafKeyShift: UInt8 = 59

  @_semantics("tarwin.context.any")
  public static func validKey(_ key: UInt8) -> Bool { key <= maximumKey }

  /// Key bits for one leaf. A nonzero key is meaningful only on supervisor
  /// leaves; user leaves use the user protection-key mechanism and are outside
  /// this type even though they share the architectural bit positions.
  @_semantics("tarwin.context.any")
  public static func leafKeyBits(_ key: UInt8) -> UInt64? {
    guard validKey(key) else { return nil }
    return UInt64(key) << leafKeyShift
  }

  /// Extract the architectural key field. The result is always in 0...15;
  /// interpreting whether PKS applies to the leaf is the caller's privilege
  /// and CR4-state responsibility.
  @_semantics("tarwin.context.any")
  public static func protectionKey(of leaf: UInt64) -> UInt8 {
    UInt8((leaf & leafKeyMask) >> leafKeyShift)
  }

  /// Return `leaf` with exactly `key` in its architectural key field. This
  /// transformation is restricted to present supervisor leaves so a user page
  /// cannot accidentally be reclassified as PKS-protected memory or vice
  /// versa. It does not validate cache, execute, physical-address or gated
  /// writer policy.
  @_semantics("tarwin.context.any")
  public static func withProtectionKey(_ leaf: UInt64, key: UInt8) -> UInt64? {
    guard validKey(key), leaf & 1 != 0, leaf & 4 == 0,
      let bits = leafKeyBits(key)
    else { return nil }
    return (leaf & ~leafKeyMask) | bits
  }

  /// Serialize IA32_PKRS. Each key owns two bits: access-disable at bit
  /// `2*key` and write-disable at bit `2*key+1`. The masks are key bitsets,
  /// not already shifted register values; bits 63...32 of the MSR are zero.
  @_semantics("tarwin.context.any")
  public static func pkrs(accessDisabledKeys: UInt16 = 0, writeDisabledKeys: UInt16 = 0) -> UInt64 {
    var value: UInt64 = 0
    for key in 0..<16 {
      if accessDisabledKeys & (UInt16(1) << key) != 0 { value |= UInt64(1) << (key * 2) }
      if writeDisabledKeys & (UInt16(1) << key) != 0 { value |= UInt64(1) << (key * 2 + 1) }
    }
    return value
  }

  /// A representable IA32_PKRS value has no bits outside the sixteen
  /// architectural two-bit pairs.
  @_semantics("tarwin.context.any")
  public static func pkrsValid(_ value: UInt64) -> Bool { value & 0xffff_ffff_0000_0000 == 0 }

  /// Tarwin's policy shape: key zero names ordinary supervisor memory and is
  /// never access- or write-disabled. Protected-data classes use nonzero keys;
  /// otherwise closing key zero would close nearly every kernel data access,
  /// not protect one object class. This predicate is separate from the
  /// architectural serializer above because hardware can represent restricted
  /// key-zero states even though Tarwin never installs one.
  @_semantics("tarwin.context.any")
  public static func pkrsTarwinValid(_ value: UInt64) -> Bool {
    guard let keyZero = pkrsPair(value, key: 0) else { return false }
    return !keyZero.accessDisabled && !keyZero.writeDisabled
  }

  /// Decode one key's access/write-disable pair in the architectural order.
  @_semantics("tarwin.context.any")
  public static func pkrsPair(
    _ value: UInt64, key: UInt8
  ) -> (accessDisabled: Bool, writeDisabled: Bool)? {
    guard pkrsValid(value), validKey(key) else { return nil }
    let shift = UInt64(key) * 2
    return (value & (UInt64(1) << shift) != 0, value & (UInt64(1) << (shift + 1)) != 0)
  }

  @_semantics("tarwin.context.any")
  public static func pkrsAllowsAccess(_ value: UInt64, key: UInt8) -> Bool {
    guard let pair = pkrsPair(value, key: key) else { return false }
    return !pair.accessDisabled
  }

  /// Writes require both the access-disable and write-disable bits to be
  /// clear. AD alone suppresses every data access, including writes.
  @_semantics("tarwin.context.any")
  public static func pkrsAllowsWrite(_ value: UInt64, key: UInt8) -> Bool {
    guard let pair = pkrsPair(value, key: key) else { return false }
    return !pair.accessDisabled && !pair.writeDisabled
  }

  /// The exact IA32_PKRS value a gated writer installs while opening one
  /// protected key for its validated write. Both pair bits for the target key
  /// must clear because either one prevents the write; every other key's
  /// policy passes through unchanged. The writer restores the complete prior
  /// value itself after closing the window; deriving a "close" value here
  /// would weaken that exact-restore contract.
  @_semantics("tarwin.context.any")
  public static func pkrsOpeningKeyForWrite(_ value: UInt64, key: UInt8) -> UInt64? {
    guard pkrsTarwinValid(value), key != 0, validKey(key) else { return nil }
    let pairMask = UInt64(3) << (UInt64(key) * 2)
    return value & ~pairMask
  }
}
