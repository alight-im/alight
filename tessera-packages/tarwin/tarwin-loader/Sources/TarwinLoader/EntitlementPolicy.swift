import TarwinSecurity

/// True when every grant in the image's canonical entitlement array is present
/// in the independently authorized canonical entitlement array. Both arrays
/// use IMAGE-WIRE note 3's exact RFC 8785 encoding. The policy input is not
/// trusted merely because it is canonical; its storage and derivation remain
/// independent evidence supplied by the caller.
///
/// This is the loader admission use of the security package's single canonical
/// entitlement implementation. Keeping parsing, escape decoding, ordering and
/// subset validation in one place prevents image admission and runtime
/// entitlement queries from diverging over the same signed bytes.
public func entitlementGrantsWithinPolicy(
  _ grants: UnsafeRawBufferPointer, authorizedEntitlements: UnsafeRawBufferPointer
) -> Bool {
  canonicalEntitlementArraysSubset(
    grants: grants, authorizedEntitlements: authorizedEntitlements)
}
