import TarwinBoot
import TarwinSecurity
import TarwinSecurityService

// TPM quote issuance at the security-service boundary (Tarwin.md section
// 25.6). `TarwinSecurityService` owns the canonical command and response
// wire shape; this adapter performs the one in-place TPM transaction and
// leaves callers with exactly the portable quote blob, never with a partially
// decoded TPM response.

/// Issue one TPM2_Quote over the canonical attestation transcript.
///
/// `port` is the platform's serialized in-place TPM command buffer. It must
/// remain disjoint from every byte interval passed here; because a `TpmPort`
/// is opaque storage, that isolation is part of the platform port contract.
/// The canonical empty-authorization command is encoded completely before
/// the first byte of the port is written, and no port byte is written when
/// the port cannot hold it. After exactly one `submit`, the complete response
/// is copied into caller-pinned `responseScratch` and decoded into
/// `quoteOutput` only if the whole response is well formed.
///
/// `responseScratch` is not evidence returned to the caller and need not be
/// secret: a quote, its nonce binding and its signature are public attestation
/// bytes. It must nevertheless be disjoint from the transcript and quote
/// output so the transport cannot rewrite bytes the operation still owns.
/// `quoteOutput` is never written on failure. The result is the canonical
/// Tarwin quote blob length, suitable for `AttestationStatement.quote` and
/// `validTarwinTpmQuote`, or nil for an invalid handle or scheme storage,
/// overlapping caller storage, insufficient port or scratch capacity, a
/// transport failure, a TPM error response or malformed quote evidence.
public func issueTarwinTpmQuote<Port: TpmPort>(
  port: inout Port,
  signerHandle: UInt32,
  transcript: UnsafeRawBufferPointer,
  scheme: TarwinTpmSignatureScheme,
  responseScratch: UnsafeMutableRawBufferPointer,
  into quoteOutput: UnsafeMutableRawBufferPointer
) -> Int? {
  guard outputDisjoint(from: transcript, into: responseScratch),
    outputDisjoint(from: transcript, into: quoteOutput),
    outputDisjoint(
      from: UnsafeRawBufferPointer(responseScratch), into: quoteOutput)
  else { return nil }

  var command = InlineArray<74, UInt8>(repeating: 0)
  let encoded = withUnsafeMutableBytes(of: &command) { commandBytes in
    encodeTarwinTpmQuoteCommand(
      signerHandle: signerHandle, transcript: transcript, scheme: scheme,
      into: commandBytes)
  }
  guard let commandBytes = encoded, commandBytes == tarwinTpmQuoteCommandByteCount(),
    port.byteCount() >= UInt64(commandBytes)
  else { return nil }

  withUnsafeBytes(of: &command) { bytes in
    for index in 0..<commandBytes {
      port.putByte(UInt64(index), value: bytes[index])
    }
  }
  let received64 = port.submit(UInt64(commandBytes))
  guard let received = Int(exactly: received64), received >= 0,
    received <= responseScratch.count, UInt64(received) <= port.byteCount()
  else { return nil }
  for index in 0..<received {
    responseScratch[index] = port.byteAt(UInt64(index))
  }
  return decodeTarwinTpmQuoteResponse(
    UnsafeRawBufferPointer(start: responseScratch.baseAddress, count: received),
    into: quoteOutput)
}
