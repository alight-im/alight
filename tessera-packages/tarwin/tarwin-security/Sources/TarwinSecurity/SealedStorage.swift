// Canonical sealed-storage bytes (Tarwin.md sections 9.4 and 25.7, decision
// SE-072). A sealed blob is the at-rest form of data the kernel protects for
// a service or a user: ciphertext and tag produced inside the keyring, with
// the nonce and the binding context carried beside them so the blob is
// self-describing. The key never leaves the keyring in any form; what is
// stored may sit in any untrusted file or service.
//
// Layout, all integers little-endian:
//
//   offset 0   magic "TSD1"                    4 bytes
//   offset 4   payload byte count (u64)        8 bytes
//   offset 12  context byte count (u32)        4 bytes
//   offset 16  flags (u32, zero)               4 bytes
//   offset 20  nonce                          16 bytes
//   offset 36  context                         context byte count
//   then       ciphertext                      payload byte count
//   then       tag                            32 bytes
//
// Opening is fail-closed in exact order: the fixed size, the magic, the
// flags, the length arithmetic, the stored context against the caller's
// expectation and then the keyring's constant-time tag proof. No refusal
// writes a byte of plaintext.

private let sealedStorageMagic0: UInt8 = 0x54  // T
private let sealedStorageMagic1: UInt8 = 0x53  // S
private let sealedStorageMagic2: UInt8 = 0x44  // D
private let sealedStorageMagic3: UInt8 = 0x31  // 1

/// The fixed bytes of one sealed blob before the context: magic, lengths,
/// flags and nonce.
public let sealedStorageHeaderBytes = 36
/// The bytes the authentication tag adds after the ciphertext.
public let sealedStorageTagBytes = 32

private func writeLe64(_ value: UInt64, into output: UnsafeMutableRawBufferPointer, at: Int) {
  for byte in 0..<8 {
    output[at + byte] = UInt8(truncatingIfNeeded: value >> UInt64(byte * 8))
  }
}

private func writeLe32(_ value: UInt32, into output: UnsafeMutableRawBufferPointer, at: Int) {
  for byte in 0..<4 {
    output[at + byte] = UInt8(truncatingIfNeeded: value >> UInt32(byte * 8))
  }
}

private func readLe64(_ bytes: UnsafeRawBufferPointer, at: Int) -> UInt64 {
  var value = UInt64(0)
  for byte in 0..<8 {
    value |= UInt64(bytes[at + byte]) << UInt64(byte * 8)
  }
  return value
}

private func readLe32(_ bytes: UnsafeRawBufferPointer, at: Int) -> UInt32 {
  var value = UInt32(0)
  for byte in 0..<4 {
    value |= UInt32(bytes[at + byte]) << UInt32(byte * 8)
  }
  return value
}

/// The total byte count of the canonical sealed form of a payload and
/// context. Nil when the lengths do not fit the format: the context is a u32
/// field, and the arithmetic must not overflow.
public func sealedStorageByteCount(payloadBytes: Int, contextBytes: Int) -> Int? {
  guard payloadBytes >= 0, contextBytes >= 0, contextBytes <= Int(UInt32.max) else { return nil }
  let (body, overflow) = payloadBytes.addingReportingOverflow(
    sealedStorageHeaderBytes + contextBytes + sealedStorageTagBytes)
  guard !overflow else { return nil }
  return body
}

/// Write the canonical sealed form of `plaintext` into `output`, which is
/// exactly `sealedStorageByteCount(payloadBytes:contextBytes:)` long.
/// `nonce` is 16 fresh random bytes drawn for this one blob by the caller
/// from the kernel's random source; a nonce is never reused under the same
/// key. `context` is the binding the caller proves when opening: a purpose
/// string, the canonical digest of the boot measurements the data belongs
/// to, or both. False when the key is not a usable sealing key, the nonce
/// or output is the wrong length, the lengths do not fit the format or any
/// input byte interval overlaps the output or any input or output byte interval
/// overlaps the keyring's pinned backing. Every refusal writes nothing: the keyring's
/// write-nothing cryptographic body is produced first, after which the
/// header and context copies are infallible.
public func sealStorage(
  keyring: borrowing KernelKeyring, key: UInt64,
  context: UnsafeRawBufferPointer, plaintext: UnsafeRawBufferPointer,
  nonce: UnsafeRawBufferPointer, into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard nonce.count == 16,
    let total = sealedStorageByteCount(payloadBytes: plaintext.count, contextBytes: context.count),
    output.count == total,
    outputDisjoint(from: plaintext, into: output),
    outputDisjoint(from: nonce, into: output),
    outputDisjoint(from: context, into: output),
    keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(output))
  else { return false }
  guard
    keyring.seal(
      plaintext, with: key, nonce: nonce, context: context,
      into: UnsafeMutableRawBufferPointer(
        rebasing: output[(36 + context.count)..<output.count]))
  else { return false }
  output[0] = sealedStorageMagic0
  output[1] = sealedStorageMagic1
  output[2] = sealedStorageMagic2
  output[3] = sealedStorageMagic3
  writeLe64(UInt64(plaintext.count), into: output, at: 4)
  writeLe32(UInt32(context.count), into: output, at: 12)
  writeLe32(0, into: output, at: 16)
  for byte in 0..<16 { output[20 + byte] = nonce[byte] }
  for byte in 0..<context.count { output[36 + byte] = context[byte] }
  return true
}

/// Open the canonical sealed form `sealed` into `output` under `key` of
/// `keyring`. `context` is the binding the caller expects: the context stored
/// in the blob must be exactly these bytes, so a blob carried into a boot
/// state, purpose or service it was not sealed for is refused before the
/// keyring is asked. `output` is exactly the payload length the blob
/// declares.
///
/// Every refusal — a truncated or overlong blob, wrong magic, nonzero
/// flags, length arithmetic that does not close, a context mismatch, an
/// unusable key, overlapping input and output, input or output overlapping the
/// keyring's pinned backing or a tag that does not prove — writes no
/// plaintext byte and answers false.
public func unsealStorage(
  keyring: borrowing KernelKeyring, key: UInt64,
  context: UnsafeRawBufferPointer, sealed: UnsafeRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard sealed.count >= sealedStorageHeaderBytes + sealedStorageTagBytes,
    sealed[0] == sealedStorageMagic0, sealed[1] == sealedStorageMagic1,
    sealed[2] == sealedStorageMagic2, sealed[3] == sealedStorageMagic3,
    readLe32(sealed, at: 16) == 0,
    outputDisjoint(from: sealed, into: output),
    outputDisjoint(from: context, into: output),
    keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(output))
  else { return false }
  let payloadBytes = readLe64(sealed, at: 4)
  let contextBytes = readLe32(sealed, at: 12)
  // A u32 context length always fits Int; the u64 payload length need not.
  guard payloadBytes <= UInt64(Int.max) else { return false }
  guard let expected = sealedStorageByteCount(
    payloadBytes: Int(payloadBytes), contextBytes: Int(contextBytes)),
    expected == sealed.count, output.count == Int(payloadBytes)
  else { return false }
  let storedContext = UnsafeRawBufferPointer(rebasing: sealed[36..<(36 + Int(contextBytes))])
  guard storedContext.count == context.count else { return false }
  var contextDifference: UInt8 = 0
  for byte in 0..<context.count { contextDifference |= storedContext[byte] ^ context[byte] }
  guard contextDifference == 0 else { return false }
  return keyring.open(
    UnsafeRawBufferPointer(rebasing: sealed[(36 + Int(contextBytes))..<sealed.count]),
    with: key,
    nonce: UnsafeRawBufferPointer(rebasing: sealed[20..<36]),
    context: context,
    into: output)
}

/// Capability-checked canonical sealed-storage production. The key handle
/// must carry `KernelKeyRights.seal`; after admission the byte format,
/// disjointness and write-nothing behavior are exactly `sealStorage`.
public func sealStorage(
  keyring: borrowing KernelKeyring, key: KernelKeyObjectCapability,
  context: UnsafeRawBufferPointer, plaintext: UnsafeRawBufferPointer,
  nonce: UnsafeRawBufferPointer, into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard kernelKeyUseAdmission(keyring: keyring, capability: key, use: .seal) == .admitted
  else { return false }
  return sealStorage(
    keyring: keyring, key: key.reference, context: context, plaintext: plaintext,
    nonce: nonce, into: output)
}

/// Capability-checked canonical sealed-storage opening. The key handle must
/// carry `KernelKeyRights.open`; after admission the byte format, context
/// equality proof, tag proof and write-nothing failure behavior are exactly
/// `unsealStorage`.
public func unsealStorage(
  keyring: borrowing KernelKeyring, key: KernelKeyObjectCapability,
  context: UnsafeRawBufferPointer, sealed: UnsafeRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard kernelKeyUseAdmission(keyring: keyring, capability: key, use: .open) == .admitted
  else { return false }
  return unsealStorage(
    keyring: keyring, key: key.reference, context: context, sealed: sealed, into: output)
}
