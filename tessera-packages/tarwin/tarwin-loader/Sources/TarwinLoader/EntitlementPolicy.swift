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

/// The kernel entitlements an image is admitted with (Tarwin.md sections 7.2
/// and 25.4): its signed note 3, held to the signer's authorized policy and to
/// what its note 7 profile may carry, as the mask process creation intersects
/// with the job ceiling. Nil refuses the image: the note is malformed, claims
/// a grant outside the policy, or names an entitlement its profile may never
/// hold (`tessera.network.raw` outside a system image). `profile` is note 7's
/// first byte.
///
/// The mask is derived here, from the bytes the signature covers, so that no
/// caller supplies a process's entitlement word from any other source.
public func admittedKernelEntitlements(
  _ grants: UnsafeRawBufferPointer, profile: UInt8,
  authorizedEntitlements: UnsafeRawBufferPointer
) -> KernelEntitlements? {
  guard let profile = SignedImageProfile(rawValue: profile),
    entitlementGrantsWithinPolicy(grants, authorizedEntitlements: authorizedEntitlements),
    case .granted(let entitlements) = kernelEntitlementTranslation(
      canonicalJSON: grants, profile: profile)
  else { return nil }
  return entitlements
}
