import TarwinSecurity

/// True when every grant in the image's canonical entitlement array is present
/// in the independently authorized canonical entitlement array. Both arrays
/// use IMAGE-WIRE note 3's exact RFC 8785 encoding. The policy input is not
/// trusted merely because it is canonical; its storage and derivation remain
/// independent evidence supplied by the caller.
///
/// Canonical decoding and indexed membership live in `tarwin-security`, so
/// image admission and later kernel entitlement queries cannot drift into two
/// different interpretations of the same signed bytes.
public func entitlementGrantsWithinPolicy(
  _ grants: UnsafeRawBufferPointer, authorizedEntitlements: UnsafeRawBufferPointer
) -> Bool {
  return canonicalEntitlementArraysSubset(
    grants: grants, authorizedEntitlements: authorizedEntitlements)
}
