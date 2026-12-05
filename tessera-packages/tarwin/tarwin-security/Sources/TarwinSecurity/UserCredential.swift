// Per-user credential key derivation (Tarwin §25.7, decision SE-073). A
// user's credential never becomes a key directly: it is stretched through
// iterated HMAC-SHA-256 with a per-user salt, so guessing one password
// candidate costs the full iteration count and one user's work factor is
// useless against another's salt. The output is only ever installed into
// the kernel keyring as a wrapping key; the credential and every
// intermediate are erased before return.

/// The salt length of one user-credential record. Sixteen bytes keep salts
/// unique across users without a central allocator.
public let userCredentialSaltBytes = 16

/// The byte count of the stretched credential key: one wrapping key.
public let userCredentialKeyBytes = 32

/// The iteration count bounds the security service applies. Fewer than the
/// minimum makes a guessing attack cheaper than the platform accepts; the
/// maximum keeps one unlock bounded in time however large a stored record's
/// count claims to be, because an attacker-controlled record must not turn
/// an unlock into unbounded work.
public let userCredentialMinimumIterations: UInt32 = 1000
public let userCredentialMaximumIterations: UInt32 = 4_000_000

/// Whether `iterations` is a count the platform derives with.
public func userCredentialIterationsAdmissible(_ iterations: UInt32) -> Bool {
  iterations >= userCredentialMinimumIterations && iterations <= userCredentialMaximumIterations
}

private func writeBe32(_ value: UInt32, into output: UnsafeMutableRawBufferPointer, at offset: Int) {
  for byte in 0..<4 {
    output[offset + byte] = UInt8(truncatingIfNeeded: value >> UInt32((3 - byte) * 8))
  }
}

/// Stretch `credential` into a 32-byte wrapping key through PBKDF2-style
/// iterated HMAC-SHA-256: the first block is HMAC over the salt and the
/// big-endian block counter, each later block keys the hash with the
/// credential again over the previous block, and all blocks accumulate by
/// XOR. One output block is exactly one key, so the function is the single
/// block of the construction with no truncation ambiguity.
///
/// False — with `output` untouched — when the credential is empty, the salt
/// is not exactly `userCredentialSaltBytes`, the iteration count is outside
/// the platform's bounds or `output` is not `userCredentialKeyBytes`. Every
/// intermediate that depends on the credential is erased on all paths.
public func userCredentialStretch(
  credential: UnsafeRawBufferPointer, salt: UnsafeRawBufferPointer,
  iterations: UInt32, into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard !credential.isEmpty, salt.count == userCredentialSaltBytes,
    userCredentialIterationsAdmissible(iterations), output.count == userCredentialKeyBytes
  else { return false }

  // U1 = HMAC(credential, salt || 0x00000001), then U_n = HMAC(credential,
  // U_{n-1}); the result is U1 ^ U2 ^ ... ^ U_iterations.
  var current = InlineArray<32, UInt8>(repeating: 0)
  var accumulated = InlineArray<32, UInt8>(repeating: 0)
  withUnsafeMutableBytes(of: &current) { currentBytes in
    var first = InlineArray<20, UInt8>(repeating: 0)
    withUnsafeMutableBytes(of: &first) { firstBytes in
      for index in 0..<userCredentialSaltBytes { firstBytes[index] = salt[index] }
      writeBe32(1, into: firstBytes, at: userCredentialSaltBytes)
      var mac = HMACSHA256(key: credential)
      mac.update(UnsafeRawBufferPointer(firstBytes))
      mac.finalize(into: currentBytes)
      eraseSecretBytes(firstBytes)
    }
  }
  withUnsafeBytes(of: &current) { currentBytes in
    withUnsafeMutableBytes(of: &accumulated) { accumulatedBytes in
      for index in 0..<32 { accumulatedBytes[index] = currentBytes[index] }
    }
  }
  var iteration: UInt32 = 1
  while iteration < iterations {
    var previous = current
    withUnsafeBytes(of: &previous) { previousBytes in
      withUnsafeMutableBytes(of: &current) { next in
        var mac = HMACSHA256(key: credential)
        mac.update(previousBytes)
        mac.finalize(into: next)
      }
    }
    withUnsafeMutableBytes(of: &previous) { eraseSecretBytes($0) }
    withUnsafeBytes(of: &current) { currentBytes in
      withUnsafeMutableBytes(of: &accumulated) { accumulatedBytes in
        for index in 0..<32 { accumulatedBytes[index] ^= currentBytes[index] }
      }
    }
    iteration += 1
  }
  withUnsafeBytes(of: &accumulated) { accumulatedBytes in
    for index in 0..<32 { output[index] = accumulatedBytes[index] }
  }
  withUnsafeMutableBytes(of: &current) { eraseSecretBytes($0) }
  withUnsafeMutableBytes(of: &accumulated) { eraseSecretBytes($0) }
  return true
}
