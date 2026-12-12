import TarwinSecurity
import TarwinProbe

public enum ProbeDeviceSignatureVerification: Equatable {
  case valid
  case invalid
  case policyRejected
  case signatureInvalid
}

/// Exact byte-range disjointness for verification storage. Returning false on
/// malformed arithmetic is deliberate: an unrepresentable workspace is not a
/// sound place to write cryptographic input before verification.
func probeByteStorageDisjoint(
  _ firstBase: UnsafeRawPointer?, _ firstCount: UInt64,
  _ secondBase: UnsafeRawPointer?, _ secondCount: UInt64
) -> Bool {
  guard let firstBase, let secondBase, firstCount != 0, secondCount != 0 else {
    return false
  }
  let firstStart = UInt64(UInt(bitPattern: firstBase))
  let secondStart = UInt64(UInt(bitPattern: secondBase))
  let firstEnd = firstStart.addingReportingOverflow(firstCount)
  let secondEnd = secondStart.addingReportingOverflow(secondCount)
  if firstEnd.overflow || secondEnd.overflow { return false }
  return firstEnd.partialValue <= secondStart || secondEnd.partialValue <= firstStart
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
  let workBytes = UInt64(work.count).multipliedReportingOverflow(
    by: UInt64(MemoryLayout<Int32>.stride))
  var workBase: UnsafeRawPointer?
  if let base = work.baseAddress { workBase = UnsafeRawPointer(base) }
  guard signature.count == Int(ProbeDeviceSignatureLayout.bytes),
    ed25519Key.count == 32, mldsa65Key.count == mldsa65PublicKeyByteCount,
    work.count >= mldsa65VerificationWorkCount,
    !workBytes.overflow,
    let messageBytes = probeSigningInputBytes(imageLength),
    messageBytes <= UInt64(scratch.count), scratch.baseAddress != nil,
    // The detached signature and the two key halves are independent immutable
    // inputs. Mutable verification storage must not rewrite any of them, and
    // the message workspace must not rewrite the primitive workspace. The
    // image itself is exposed only by an accessor, so physical image memory
    // remains pinned disjoint by the composition behind that abstraction.
    probeByteStorageDisjoint(
      signature.baseAddress, UInt64(signature.count),
      ed25519Key.baseAddress, UInt64(ed25519Key.count)),
    probeByteStorageDisjoint(
      signature.baseAddress, UInt64(signature.count),
      mldsa65Key.baseAddress, UInt64(mldsa65Key.count)),
    probeByteStorageDisjoint(
      ed25519Key.baseAddress, UInt64(ed25519Key.count),
      mldsa65Key.baseAddress, UInt64(mldsa65Key.count)),
    probeByteStorageDisjoint(
      scratch.baseAddress, UInt64(scratch.count),
      signature.baseAddress, UInt64(signature.count)),
    probeByteStorageDisjoint(
      scratch.baseAddress, UInt64(scratch.count),
      ed25519Key.baseAddress, UInt64(ed25519Key.count)),
    probeByteStorageDisjoint(
      scratch.baseAddress, UInt64(scratch.count),
      mldsa65Key.baseAddress, UInt64(mldsa65Key.count)),
    probeByteStorageDisjoint(
      scratch.baseAddress, UInt64(scratch.count), workBase, workBytes.partialValue),
    probeByteStorageDisjoint(
      workBase, workBytes.partialValue,
      signature.baseAddress, UInt64(signature.count)),
    probeByteStorageDisjoint(
      workBase, workBytes.partialValue,
      ed25519Key.baseAddress, UInt64(ed25519Key.count)),
    probeByteStorageDisjoint(
      workBase, workBytes.partialValue,
      mldsa65Key.baseAddress, UInt64(mldsa65Key.count))
  else { return .invalid }
  guard signerPermitted(
    .device, .probe, true, false, thisDevice, 0, revoked)
  else { return .policyRejected }

  // Build the contiguous input required by the cryptographic primitives in
  // caller-pinned scratch. Disjointness is proven above, so creating that
  // input cannot rewrite the signature, either trusted public key or the
  // primitive work buffer, and no immutable input aliases another. No heap or
  // probe-writable memory is involved.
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
