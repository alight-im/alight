import TarwinSecurity
import TarwinProbe

public enum ProbeDeviceSignatureVerification: Equatable {
  case valid
  case invalid
  case policyRejected
  case signatureInvalid
}

func verifyProbeDeviceSignatureHybrid(
  imageLength: UInt64, imageByte: (UInt64) -> UInt8,
  signature: UnsafeRawBufferPointer,
  ed25519Key: UnsafeRawBufferPointer,
  mldsa65Key: UnsafeRawBufferPointer,
  thisDevice: Bool, revoked: Bool,
  scratch: UnsafeMutableRawBufferPointer,
  work: UnsafeMutableBufferPointer<Int32>,
  edVerify: (UnsafeRawBufferPointer, UnsafeRawBufferPointer, UnsafeRawBufferPointer) -> Bool,
  mlVerify: (
    UnsafeRawBufferPointer, UnsafeRawBufferPointer, UnsafeRawBufferPointer,
    UnsafeRawBufferPointer, UnsafeMutableBufferPointer<Int32>
  ) -> Bool
) -> ProbeDeviceSignatureVerification {
  guard signature.count == Int(ProbeDeviceSignatureLayout.bytes),
    ed25519Key.count == 32, mldsa65Key.count == 1952, work.count >= 2048,
    let messageBytes = probeSigningInputBytes(imageLength),
    messageBytes <= UInt64(scratch.count), scratch.baseAddress != nil
  else { return .invalid }
  guard signerPermitted(
    .device, .probe, true, false, thisDevice, 0, revoked)
  else { return .policyRejected }

  // Build the contiguous input required by the cryptographic primitives in
  // caller-pinned scratch. The composition must supply scratch disjoint from
  // the immutable image and signature objects, just as it does for loader
  // verification workspaces. No heap or probe-writable memory is involved.
  var index: UInt64 = 0
  while index < messageBytes {
    scratch[Int(index)] = probeSigningInputByte(
      index, imageLength: imageLength, imageByte: imageByte)
    index += 1
  }
  let message = UnsafeRawBufferPointer(start: scratch.baseAddress, count: Int(messageBytes))
  let edSignature = UnsafeRawBufferPointer(
    rebasing: signature[0..<Int(ProbeDeviceSignatureLayout.ed25519Bytes)])
  let mlSignature = UnsafeRawBufferPointer(
    rebasing: signature[Int(ProbeDeviceSignatureLayout.ed25519Bytes)..<signature.count])
  guard edVerify(ed25519Key, edSignature, message) else { return .signatureInvalid }
  let emptyContext = UnsafeRawBufferPointer(start: nil, count: 0)
  guard mlVerify(mldsa65Key, message, emptyContext, mlSignature, work)
  else { return .signatureInvalid }
  return .valid
}

/// Verify the detached hybrid device-key signature over one immutable probe
/// ELF image. The public key halves are independently trusted device-key
/// material, not bytes from the signed artifact. `thisDevice` is external
/// secure-element/TPM provenance evidence and `revoked` is the trust-store
/// revocation fact required by §25.3; neither is derived from the signature.
/// A valid result authenticates only the exact image bytes in the probe role;
/// attachment still validates ELF, manifest, train, hardening, hook and maps.
public func verifyProbeDeviceImageSignature(
  imageLength: UInt64, imageByte: (UInt64) -> UInt8,
  signature: UnsafeRawBufferPointer,
  ed25519Key: UnsafeRawBufferPointer,
  mldsa65Key: UnsafeRawBufferPointer,
  thisDevice: Bool, revoked: Bool,
  scratch: UnsafeMutableRawBufferPointer,
  work: UnsafeMutableBufferPointer<Int32>
) -> ProbeDeviceSignatureVerification {
  verifyProbeDeviceSignatureHybrid(
    imageLength: imageLength, imageByte: imageByte,
    signature: signature, ed25519Key: ed25519Key, mldsa65Key: mldsa65Key,
    thisDevice: thisDevice, revoked: revoked, scratch: scratch, work: work,
    edVerify: { key, signature, message in
      ed25519Verify(publicKey: key, signature: signature, message: message)
    },
    mlVerify: { key, message, context, signature, work in
      verifyMLDSA65(key: key, message: message, context: context, signature: signature, work: work)
    })
}

/// Fail-closed implementation of the attachment `verifyAndPin` boundary for a
/// probe module whose immutable bytes and detached signature are already
/// resident in composition memory. The native pin is requested only after the
/// complete hybrid probe-role signature verifies. This helper does not relax
/// the remaining composition obligations: relocation/hardening validation,
/// native entry pinning, revocation-source freshness and object lifetime
/// pinning still belong to the caller.
public func verifyAndPinProbeDeviceImage(
  module: UInt64, hookToken: UInt64,
  imageLength: UInt64, imageByte: (UInt64) -> UInt8,
  signature: UnsafeRawBufferPointer,
  ed25519Key: UnsafeRawBufferPointer,
  mldsa65Key: UnsafeRawBufferPointer,
  thisDevice: Bool, revoked: Bool,
  scratch: UnsafeMutableRawBufferPointer,
  work: UnsafeMutableBufferPointer<Int32>,
  pin: (UInt64, UInt64) -> UInt64
) -> UInt64 {
  guard module != 0, hookToken != 0 else { return 0 }
  guard verifyProbeDeviceImageSignature(
    imageLength: imageLength, imageByte: imageByte,
    signature: signature, ed25519Key: ed25519Key, mldsa65Key: mldsa65Key,
    thisDevice: thisDevice, revoked: revoked, scratch: scratch, work: work) == .valid
  else { return 0 }
  return pin(module, hookToken)
}
