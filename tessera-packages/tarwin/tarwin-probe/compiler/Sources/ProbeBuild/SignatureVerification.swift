import ProbeAnalysis
import TarwinProbe
import TarwinSecurity

/// Verify the detached hybrid signature carried by one completed compile
/// result against the two public halves of the device probe-signing key.
/// The message is reconstructed through the same canonical signing-input
/// encoder used when the private-key operations were invoked; there is no
/// second signing representation for a compile service or host tool to
/// accidentally accept.
///
/// Both public-key buffers and both signature halves must have their exact
/// algorithm lengths. `work` is caller-pinned ML-DSA verification scratch of
/// at least 2,048 lanes and is treated as scratch rather than as key or
/// message evidence. False is the only answer for malformed input or either
/// cryptographic half failing; this function never selects a partial hybrid
/// result.
public func verifyProbeSignedBuild(
  _ signed: ProbeSignedBuild,
  ed25519PublicKey: UnsafeRawBufferPointer,
  mldsa65PublicKey: UnsafeRawBufferPointer,
  work: UnsafeMutableBufferPointer<Int32>
) -> Bool {
  guard ed25519PublicKey.count == 32, mldsa65PublicKey.count == 1952,
    signed.signature.count == Int(ProbeDeviceSignatureLayout.bytes),
    let inputBytes = probeSigningInputBytes(UInt64(signed.image.count)),
    inputBytes <= UInt64(Int.max)
  else { return false }

  var input = [UInt8](repeating: 0, count: Int(inputBytes))
  guard writeProbeSigningInput(
    imageLength: UInt64(signed.image.count), imageByte: { signed.image[Int($0)] },
    write: { index, byte in
      input[Int(index)] = byte
      return true
    })
  else { return false }

  let edSignature = Array(signed.signature[..<Int(ProbeDeviceSignatureLayout.ed25519Bytes)])
  let mlSignature = Array(signed.signature[Int(ProbeDeviceSignatureLayout.ed25519Bytes)...])
  let emptyContext = UnsafeRawBufferPointer(start: nil, count: 0)
  return input.withUnsafeBytes { message in
    let classicalValid = edSignature.withUnsafeBytes { signature in
      ed25519Verify(publicKey: ed25519PublicKey, signature: signature, message: message)
    }
    guard classicalValid else { return false }
    return mlSignature.withUnsafeBytes { signature in
      verifyMLDSA65(
        key: mldsa65PublicKey, message: message, context: emptyContext,
        signature: signature, work: work)
    }
  }
}
