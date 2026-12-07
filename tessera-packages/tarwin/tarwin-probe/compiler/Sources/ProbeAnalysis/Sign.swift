import TarwinProbe

public enum ProbeDeviceImageSigning: Equatable {
  case signed(bytes: UInt64)
  case invalidInput
  case signingFailed
  case writeFailed
}

/// Compile-service device-key signing step for a complete canonical probe ELF
/// image through one hybrid signing operation. The private key never leaves
/// the caller's device-key boundary: the operation receives exactly the
/// canonical signing input and one output buffer of exactly the detached
/// hybrid signature size. This function invokes it once, treats any false
/// answer as no signature however many output bytes the operation touched,
/// and only then exposes the detached signature object through `write`: first
/// Ed25519 (64 bytes), then ML-DSA-65 (3,309 bytes). A non-`signed` result
/// means no artifact exists even if a writer accepted a prefix before failing.
public func signProbeDeviceImageHybrid(
  imageLength: UInt64, imageByte: (UInt64) -> UInt8,
  hybridSign: (UnsafeRawBufferPointer, UnsafeMutableRawBufferPointer) -> Bool,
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

  var signature = [UInt8](repeating: 0, count: Int(ProbeDeviceSignatureLayout.bytes))
  let signed = input.withUnsafeBytes { message in
    signature.withUnsafeMutableBytes { output in
      hybridSign(message, output)
    }
  }
  guard signed else { return .signingFailed }

  var index: UInt64 = 0
  for byte in signature {
    if !write(index, byte) { return .writeFailed }
    index += 1
  }
  return .signed(bytes: ProbeDeviceSignatureLayout.bytes)
}

/// Compile-service device-key signing step for backends that expose the two
/// primitive operations separately. This is an adapter over the canonical
/// hybrid operation boundary: both callbacks receive exactly the same
/// canonical signing input, their raw outputs must have the exact hybrid half
/// lengths, and the detached object is assembled only after both exist.
/// Custody boundaries that can sign the pair atomically (a kernel keyring,
/// secure element or TPM composition) should use
/// `signProbeDeviceImageHybrid` instead of reimplementing pair assembly here.
public func signProbeDeviceImage(
  imageLength: UInt64, imageByte: (UInt64) -> UInt8,
  ed25519Sign: (UnsafeRawBufferPointer) -> [UInt8]?,
  mldsa65Sign: (UnsafeRawBufferPointer) -> [UInt8]?,
  write: (UInt64, UInt8) -> Bool
) -> ProbeDeviceImageSigning {
  signProbeDeviceImageHybrid(
    imageLength: imageLength, imageByte: imageByte,
    hybridSign: { message, output in
      guard let edSignature = ed25519Sign(message),
        let mlSignature = mldsa65Sign(message),
        edSignature.count == Int(ProbeDeviceSignatureLayout.ed25519Bytes),
        mlSignature.count == Int(ProbeDeviceSignatureLayout.mldsa65Bytes),
        output.count == Int(ProbeDeviceSignatureLayout.bytes)
      else { return false }
      var position = 0
      for byte in edSignature {
        output[position] = byte
        position += 1
      }
      for byte in mlSignature {
        output[position] = byte
        position += 1
      }
      return position == output.count
    },
    write: write)
}
