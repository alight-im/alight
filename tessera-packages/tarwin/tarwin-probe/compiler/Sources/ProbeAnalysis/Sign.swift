import TarwinProbe

public enum ProbeDeviceImageSigning: Equatable {
  case signed(bytes: UInt64)
  case invalidInput
  case signingFailed
  case writeFailed
}

/// Compile-service device-key signing step for a complete canonical probe ELF
/// image. The private key never leaves the caller's device-key boundary: each
/// callback receives exactly the canonical signing input and returns one raw
/// signature. This function writes nothing until both hybrid halves exist,
/// then emits the detached signature object as exactly Ed25519 (64 bytes)
/// followed by ML-DSA-65 (3,309 bytes). A non-`signed` result means no
/// artifact exists even if a writer accepted a prefix before failing.
public func signProbeDeviceImage(
  imageLength: UInt64, imageByte: (UInt64) -> UInt8,
  ed25519Sign: (UnsafeRawBufferPointer) -> [UInt8]?,
  mldsa65Sign: (UnsafeRawBufferPointer) -> [UInt8]?,
  write: (UInt64, UInt8) -> Bool
) -> ProbeDeviceImageSigning {
  guard let inputBytes = probeSigningInputBytes(imageLength),
    inputBytes <= UInt64(Int.max)
  else { return .invalidInput }
  var input = [UInt8](repeating: 0, count: Int(inputBytes))
  let inputWritten = input.withUnsafeMutableBytes { output in
    writeProbeSigningInput(imageLength: imageLength, imageByte: imageByte) { index, byte in
      output[Int(index)] = byte
      return true
    }
  }
  guard inputWritten else { return .invalidInput }

  let (edSignature, mlSignature) = input.withUnsafeBytes { message -> ([UInt8]?, [UInt8]?) in
    (ed25519Sign(message), mldsa65Sign(message))
  }
  guard let edSignature, edSignature.count == Int(ProbeDeviceSignatureLayout.ed25519Bytes),
    let mlSignature, mlSignature.count == Int(ProbeDeviceSignatureLayout.mldsa65Bytes)
  else { return .signingFailed }

  var index: UInt64 = 0
  for byte in edSignature {
    if !write(index, byte) { return .writeFailed }
    index += 1
  }
  for byte in mlSignature {
    if !write(index, byte) { return .writeFailed }
    index += 1
  }
  return .signed(bytes: ProbeDeviceSignatureLayout.bytes)
}
