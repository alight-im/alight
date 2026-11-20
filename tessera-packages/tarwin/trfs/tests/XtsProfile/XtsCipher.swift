// Instantiate the fixed-storage cipher boundary in the kernel profile. The
// buffers themselves are supplied by pinned security-service storage.
public func xtsProfileCipher(
  keyObject: UInt64, tweakKey: UnsafeRawBufferPointer, dataKey: UnsafeRawBufferPointer
) -> Bool {
  guard var cipher = TrfsAes256XtsCipher(
    keyObject: keyObject, tweakKey: tweakKey, dataKey: dataKey)
  else { return false }
  let zero = CipherBlock(low: 0, high: 0)
  guard let tweak = cipher.encryptTweak(zero),
    let data = cipher.data(zero, decrypt: false),
    cipher.data(data, decrypt: true) == zero
  else { return false }
  cipher.eraseKeyframes()
  return tweak != zero
}
