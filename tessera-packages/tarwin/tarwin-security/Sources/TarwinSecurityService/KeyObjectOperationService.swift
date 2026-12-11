import TarwinSecurity

// Object-first key operation composition (Tarwin.md sections 25.1 and 25.7).
// Handle resolution in tarwin-object eventually supplies the key-object payload
// reference and narrowed rights word. This plane joins that evidence to the
// fixed key-object table and only then enters the canonical cryptographic-use
// service, so providers never construct backend capabilities by hand.

/// Perform one copied security-service key operation named by key-object
/// custody rather than by a caller-assembled backend capability.
///
/// The order is part of the contract and matches the lower operation plane.
/// Security-service authority is proved first, the complete memory/operation
/// shape second, and only then the object reference, narrowed rights and
/// backend keyring custody are resolved. This ordering means malformed memory
/// or an unauthorized caller cannot be used as a key-existence oracle. The
/// object table revalidates its generation, reverse ownership, maximum type
/// rights, backend generation, class and lock state; the lower service plane
/// repeats canonical admission immediately before the cryptographic operation
/// and consumes randomness only after all of those proofs.
///
/// `rights` is the already narrowed complete object-rights word supplied by
/// trusted handle resolution. Generic bits are not interpreted here. They are
/// carried into the lower capability unchanged while key type bits must be a
/// subset of the object's maximum. All byte storage is pinned service or
/// kernel memory, never user memory. Nil means the operation completed and
/// `output` contains its complete result; every failure writes no
/// caller-visible output byte.
public func performSecurityServiceKeyObjectOperation(
  keyring: borrowing KernelKeyring,
  objects: borrowing KernelKeyObjectTable,
  objectReference: UInt64,
  rights: UInt64,
  operation: SecurityServiceKeyOperation,
  input: UnsafeRawBufferPointer,
  context: UnsafeRawBufferPointer,
  output: UnsafeMutableRawBufferPointer,
  work: UnsafeMutableBufferPointer<Int32>? = nil,
  securityResourceAuthorized: Bool,
  caller: SecurityOperationCaller,
  random: (UnsafeMutableRawBufferPointer) -> Bool
) -> SecurityServiceKeyOperationFailure? {
  if let failure = securityOperationServiceAdmissionFailure(
    admitSecurityOperation(
      securityOperationServiceClass(operation),
      securityResourceAuthorized: securityResourceAuthorized,
      caller: caller))
  {
    return failure
  }
  guard securityOperationCanonicalShape(
    operation: operation, input: input, context: context, output: output,
    work: work, keyring: keyring)
  else { return .malformedRequest }
  if let failure = securityOperationAdmissionFailure(
    objects.admission(
      objectReference: objectReference, rights: rights,
      use: securityOperationUse(operation), keyring: keyring))
  {
    return failure
  }
  guard let capability = objects.capability(
    objectReference: objectReference, rights: rights, keyring: keyring)
  else { return .operationFailed }
  let request = SecurityServiceKeyOperationRequest(
    operation: operation, key: capability, input: input, context: context,
    output: output, work: work)
  return performSecurityServiceKeyOperation(
    keyring: keyring, request: request,
    securityResourceAuthorized: securityResourceAuthorized,
    caller: caller, random: random)
}
