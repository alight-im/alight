// The device key's signature (Tarwin.md section 25.3): what this device
// puts on code it finalizes itself — sealed compile-service objects, probes
// and dynamic code — and checks before mapping it. Like every Tessera
// signature it is hybrid: an Ed25519 signature followed by an ML-DSA-65
// signature over the same bytes, valid only when both verify. The two
// halves of the device key are kernel keyring keys; nothing outside the
// kernel can produce this signature.

/// Bytes of a device signature: Ed25519 (64) then ML-DSA-65 (3309).
public let deviceSignatureByteCount = 64 + mldsa65SignatureByteCount
/// Bytes of the device's public signing identity: Ed25519 (32) then
/// ML-DSA-65 (1952).
public let devicePublicKeyByteCount = 32 + mldsa65PublicKeyByteCount

extension KernelKeyring {
  /// Sign `message` with both halves of a device key. `random` is 32 fresh
  /// random bytes; `work` is a pinned area of `mldsa65SeedSigningWorkCount`
  /// words. On failure `signature` holds no signature.
  public func signAsDevice(
    _ message: UnsafeRawBufferPointer, classical: UInt64, postQuantum: UInt64,
    random: UnsafeRawBufferPointer, into signature: UnsafeMutableRawBufferPointer,
    work: UnsafeMutableBufferPointer<Int32>
  ) -> Bool {
    guard signature.count == deviceSignatureByteCount else { return false }
    let signed =
      sign(message, with: classical, into: .init(rebasing: signature[0..<64]))
      && signPostQuantum(
        message, context: .init(start: nil, count: 0), with: postQuantum, random: random,
        into: .init(rebasing: signature[64...]), work: work)
    if !signed { for i in 0..<signature.count { signature[i] = 0 } }
    return signed
  }

  /// Write the device's public signing identity.
  public func copyDevicePublicKey(
    classical: UInt64, postQuantum: UInt64, into output: UnsafeMutableRawBufferPointer,
    work: UnsafeMutableBufferPointer<Int32>
  ) -> Bool {
    guard output.count == devicePublicKeyByteCount else { return false }
    return copyPublicKey(of: classical, into: .init(rebasing: output[0..<32]))
      && copyPostQuantumPublicKey(
        of: postQuantum, into: .init(rebasing: output[32...]), work: work)
  }
}

/// Whether `signature` is the device signature of `message` under the
/// public identity `publicKey`. Both halves must verify. `work` holds at
/// least 2048 words.
public func deviceSignatureValid(
  publicKey: UnsafeRawBufferPointer, message: UnsafeRawBufferPointer,
  signature: UnsafeRawBufferPointer, work: UnsafeMutableBufferPointer<Int32>
) -> Bool {
  guard publicKey.count == devicePublicKeyByteCount, signature.count == deviceSignatureByteCount
  else { return false }
  return ed25519Verify(
    publicKey: .init(rebasing: publicKey[0..<32]), signature: .init(rebasing: signature[0..<64]),
    message: message)
    && verifyMLDSA65(
      key: .init(rebasing: publicKey[32...]), message: message,
      context: .init(start: nil, count: 0), signature: .init(rebasing: signature[64...]),
      work: work)
}
