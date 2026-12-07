// FIPS 204 ML-DSA-65 key generation and signing for keys the kernel holds:
// the device key's post-quantum half (Tarwin.md sections 25.3 and 25.7).
// Verification (MLDSA65.swift) computes on public values and reduces with
// the division instruction; signing computes on the secret vectors, so this
// file has its own arithmetic: every reduction is a multiplication and a
// masked subtraction, and no branch, array index or loop bound depends on a
// secret coefficient. The two places FIPS 204 itself branches on secret-derived
// bytes are kept as the standard defines them: rejection sampling of the
// secret vectors, which reveals only discarded samples, and the signing
// loop's restart, which reveals only that a candidate was discarded.
//
// Nothing here allocates. The caller lends a pinned work area of
// `mldsa65SigningWorkCount` words; it is erased before every return.

private let q: UInt32 = 8_380_417
/// floor(2^64 / q), for Barrett reduction of a 46-bit product.
private let barrett: UInt64 = 2_201_172_575_745
private let gamma1: UInt32 = 1 << 19
private let gamma2: UInt32 = 261_888
private let beta: UInt32 = 196
private let omega = 55

/// Words of work area key generation and signing need: 36 polynomials.
public let mldsa65SigningWorkCount = 36 * 256
/// Words of work area signing from a seed needs: the signing area and the
/// expanded secret key behind it.
public let mldsa65SeedSigningWorkCount = mldsa65SigningWorkCount + 4032 / 4
public let mldsa65SeedByteCount = 32
public let mldsa65PublicKeyByteCount = 1952
public let mldsa65SecretKeyByteCount = 4032
public let mldsa65SignatureByteCount = 3309
/// Restarts of the signing loop before signing reports failure. FIPS 204
/// Appendix C permits a bound of at least 814, which a correct signer
/// reaches with probability below 2^-256.
public let mldsa65SigningAttemptLimit = 814

/// All ones when `a >= b`, for values below 2^31.
@inline(__always)
private func geMask(_ a: UInt32, _ b: UInt32) -> UInt32 {
  ~UInt32(bitPattern: Int32(bitPattern: a &- b) >> 31)
}

/// x - q when x >= q, for x below 2q.
@inline(__always)
private func reduceOnce(_ x: UInt32) -> UInt32 {
  x &- (q & geMask(x, q))
}

@inline(__always)
private func addMod(_ a: UInt32, _ b: UInt32) -> UInt32 { reduceOnce(a &+ b) }

@inline(__always)
private func subMod(_ a: UInt32, _ b: UInt32) -> UInt32 { reduceOnce(a &+ q &- b) }

/// a·b mod q for a, b below q.
@inline(__always)
private func mulMod(_ a: UInt32, _ b: UInt32) -> UInt32 {
  let product = UInt64(a) &* UInt64(b)
  let quotient = product.multipliedFullWidth(by: barrett).high
  return reduceOnce(UInt32(truncatingIfNeeded: product &- quotient &* UInt64(q)))
}

/// The magnitude of the representative of `a` in (-q/2, q/2].
@inline(__always)
private func magnitude(_ a: UInt32) -> UInt32 {
  let mask = geMask(a, (q + 1) / 2)
  return (a & ~mask) | ((q &- a) & mask)
}

/// The representative of `a` in (-q/2, q/2].
@inline(__always)
private func centered(_ a: UInt32) -> Int32 {
  Int32(bitPattern: a &- (q & geMask(a, (q + 1) / 2)))
}

/// The canonical residue of a value in (-q, q).
@inline(__always)
private func canonical(_ a: Int32) -> UInt32 {
  UInt32(bitPattern: a &+ (Int32(q) & (a >> 31)))
}

/// HighBits for gamma2 = (q - 1) / 32 (FIPS 204 Algorithm 37).
@inline(__always)
private func highBits(_ a: UInt32) -> UInt32 {
  ((((a &+ 127) >> 7) &* 1025 &+ (1 << 21)) >> 22) & 15
}

/// The magnitude of LowBits (Algorithm 38) of `a`.
@inline(__always)
private func lowMagnitude(_ a: UInt32) -> UInt32 {
  var low = Int32(bitPattern: a) &- Int32(bitPattern: highBits(a) &* (2 * gamma2))
  low = low &- (((Int32(q - 1) / 2 &- low) >> 31) & Int32(q))
  let sign = low >> 31
  return UInt32(bitPattern: (low ^ sign) &- sign)
}

private typealias Poly = UnsafeMutablePointer<UInt32>

private func forwardTransform(_ a: Poly) {
  var width = 128
  var index = 0
  while width >= 1 {
    var base = 0
    while base < 256 {
      index += 1
      let root = UInt32(bitPattern: mldsa65Roots[index])
      for j in base..<base + width {
        let t = mulMod(root, a[j + width])
        a[j + width] = subMod(a[j], t)
        a[j] = addMod(a[j], t)
      }
      base += 2 * width
    }
    width /= 2
  }
}

private func inverseTransform(_ a: Poly) {
  var width = 1
  var index = 256
  while width <= 128 {
    var base = 0
    while base < 256 {
      index -= 1
      let root = UInt32(bitPattern: mldsa65Roots[index])
      for j in base..<base + width {
        let x = a[j]
        let y = a[j + width]
        a[j] = addMod(x, y)
        a[j + width] = mulMod(subMod(y, x), root)
      }
      base += 2 * width
    }
    width *= 2
  }
  // 256^-1 mod q.
  for i in 0..<256 { a[i] = mulMod(a[i], 8_347_681) }
}

/// row = sum over columns of A[row][column] ∘ vector[column], with A expanded
/// from the public seed as it is consumed (Algorithm 32), then leaves the
/// transform domain.
private func matrixRow(
  _ row: Int, seed: UnsafeRawBufferPointer, vector: Poly, into output: Poly
) {
  for i in 0..<256 { output[i] = 0 }
  for column in 0..<5 {
    var stream = Shake(128)
    stream.absorb(seed)
    stream.put(UInt8(column))
    stream.put(UInt8(row))
    stream.finish()
    let poly = vector + column * 256
    var i = 0
    while i < 256 {
      let low = UInt32(stream.byte())
      let middle = UInt32(stream.byte())
      let high = UInt32(stream.byte() & 127)
      let a = low | (middle << 8) | (high << 16)
      // The matrix is public: rejecting on its samples reveals nothing.
      if a < q {
        output[i] = addMod(output[i], mulMod(a, poly[i]))
        i += 1
      }
    }
  }
  inverseTransform(output)
}

/// product = inverse transform of a ∘ b, both in the transform domain.
private func multiplyOut(_ a: Poly, _ b: Poly, into product: Poly) {
  for i in 0..<256 { product[i] = mulMod(a[i], b[i]) }
  inverseTransform(product)
}

private struct BitWriter {
  let output: UnsafeMutableRawBufferPointer
  var position: Int
  var accumulator: UInt64 = 0
  var bits = 0
  mutating func put(_ value: UInt32, _ count: Int) {
    accumulator |= UInt64(value) << UInt64(bits)
    bits += count
    while bits >= 8 {
      output[position] = UInt8(truncatingIfNeeded: accumulator)
      position += 1
      accumulator >>= 8
      bits -= 8
    }
  }
}

private struct BitReader {
  let input: UnsafeRawBufferPointer
  var position: Int
  var accumulator: UInt64 = 0
  var bits = 0
  mutating func take(_ count: Int) -> UInt32 {
    while bits < count {
      accumulator |= UInt64(input[position]) << UInt64(bits)
      position += 1
      bits += 8
    }
    let value = UInt32(truncatingIfNeeded: accumulator) & ((1 << UInt32(count)) - 1)
    accumulator >>= UInt64(count)
    bits -= count
    return value
  }
}

/// Sample one secret polynomial with coefficients in [-4, 4] (Algorithm 31).
private func sampleSecret(seed: UnsafeRawBufferPointer, index: UInt16, into poly: Poly) {
  var stream = Shake(256)
  stream.absorb(seed)
  stream.put(UInt8(truncatingIfNeeded: index))
  stream.put(UInt8(truncatingIfNeeded: index >> 8))
  stream.finish()
  var i = 0
  while i < 256 {
    let byte = stream.byte()
    let low = UInt32(byte & 15)
    let high = UInt32(byte >> 4)
    if low < 9 {
      poly[i] = canonical(4 - Int32(low))
      i += 1
    }
    if high < 9 && i < 256 {
      poly[i] = canonical(4 - Int32(high))
      i += 1
    }
  }
  stream.erase()
}

@inline(never)
private func eraseWork(_ work: UnsafeMutableBufferPointer<Int32>) {
  eraseSecretBytes(UnsafeMutableRawBufferPointer(work))
}

/// ML-DSA.KeyGen_internal (FIPS 204 Algorithm 6): expand a 32-byte seed into
/// the 1952-byte public key and the 4032-byte secret key, either of which
/// may be omitted. False, with nothing written, when a length is wrong, an
/// output overlaps the seed or the other output, or writable `work` overlaps
/// the seed or an output. once admitted, `work` is erased before returning; `secretKey`
/// is the caller's secret.
public func mldsa65GenerateKey(
  seed: UnsafeRawBufferPointer,
  publicKey: UnsafeMutableRawBufferPointer?,
  secretKey: UnsafeMutableRawBufferPointer?,
  work: UnsafeMutableBufferPointer<Int32>
) -> Bool {
  guard seed.count == mldsa65SeedByteCount, work.count >= mldsa65SigningWorkCount,
    publicKey == nil || publicKey!.count == mldsa65PublicKeyByteCount,
    secretKey == nil || secretKey!.count == mldsa65SecretKeyByteCount,
    memoryMutableBufferDisjoint(work, from: seed)
  else { return false }
  if let publicKey {
    guard outputDisjoint(from: seed, into: publicKey),
      memoryMutableBufferDisjoint(work, into: publicKey)
    else { return false }
  }
  if let secretKey {
    guard outputDisjoint(from: seed, into: secretKey),
      memoryMutableBufferDisjoint(work, into: secretKey)
    else { return false }
  }
  if let publicKey, let secretKey {
    guard memoryRegionsDisjoint(
      UnsafeRawPointer(publicKey.baseAddress), publicKey.count,
      UnsafeRawPointer(secretKey.baseAddress), secretKey.count)
    else { return false }
  }
  guard let base = work.baseAddress else { return false }
  let polys = UnsafeMutableRawPointer(base).assumingMemoryBound(to: UInt32.self)
  defer { eraseWork(work) }

  // (rho, rho', K) = H(seed || k || l).
  var expanded = InlineArray<128, UInt8>(repeating: 0)
  var hash = Shake(256)
  hash.absorb(seed)
  hash.put(6)
  hash.put(5)
  hash.finish()
  for i in 0..<128 { expanded[i] = hash.byte() }
  hash.erase()
  defer { withUnsafeMutableBytes(of: &expanded) { eraseSecretBytes($0) } }

  withUnsafeBytes(of: &expanded) { expanded in
    let rho = UnsafeRawBufferPointer(rebasing: expanded[0..<32])
    let rhoPrime = UnsafeRawBufferPointer(rebasing: expanded[32..<96])
    // s1 at polynomials 0..<5 (then transformed), s2 at 5..<11, t at 11.
    let s1 = polys
    let s2 = polys + 5 * 256
    let t = polys + 11 * 256
    for r in 0..<5 { sampleSecret(seed: rhoPrime, index: UInt16(r), into: s1 + r * 256) }
    for r in 0..<6 { sampleSecret(seed: rhoPrime, index: UInt16(r + 5), into: s2 + r * 256) }

    var secret = secretKey.map { BitWriter(output: $0, position: 128) }
    if let secretKey {
      for i in 0..<32 {
        secretKey[i] = rho[i]
        secretKey[32 + i] = expanded[96 + i]
      }
      for i in 0..<5 * 256 { secret!.put(UInt32(bitPattern: 4 - centered(s1[i])), 4) }
      for i in 0..<6 * 256 { secret!.put(UInt32(bitPattern: 4 - centered(s2[i])), 4) }
    }
    for r in 0..<5 { forwardTransform(s1 + r * 256) }

    // tr = H(pk) is absorbed as the public key is produced, so it exists
    // whether or not the caller wants the public key itself.
    var tr = Shake(256)
    tr.absorb(rho)
    if let publicKey { for i in 0..<32 { publicKey[i] = rho[i] } }
    var packed: UInt32 = 0
    var packedBits: UInt32 = 0
    var publicPosition = 32
    for row in 0..<6 {
      matrixRow(row, seed: rho, vector: s1, into: t)
      let s2Row = s2 + row * 256
      for i in 0..<256 {
        // Power2Round (Algorithm 35).
        let value = addMod(t[i], s2Row[i])
        let high = (value &+ 4095) >> 13
        let low = Int32(bitPattern: value) &- Int32(bitPattern: high << 13)
        secret?.put(UInt32(bitPattern: 4096 - low), 13)
        packed |= high << packedBits
        packedBits += 10
        while packedBits >= 8 {
          let byte = UInt8(truncatingIfNeeded: packed)
          tr.put(byte)
          publicKey?[publicPosition] = byte
          publicPosition += 1
          packed >>= 8
          packedBits -= 8
        }
      }
    }
    tr.finish()
    if let secretKey {
      for i in 0..<64 { secretKey[64 + i] = tr.byte() }
    }
  }
  return true
}

/// ML-DSA.Sign (FIPS 204 Algorithms 2 and 7), pure mode: sign `message`
/// under `context` (at most 255 bytes) with a 4032-byte secret key, writing
/// the 3309-byte signature. `random` is 32 bytes: fresh random bytes for the
/// hedged variant, zeros for the deterministic one. False, with `signature`
/// unspecified, when a length is wrong, the key is not a well-formed secret
/// key, the attempt limit is reached, the signature output overlaps an input,
/// or writable `work` overlaps an input or the signature. Overlap is refused
/// before the first write. Once admitted, `work` is erased before returning.
public func mldsa65Sign(
  secretKey: UnsafeRawBufferPointer, message: UnsafeRawBufferPointer,
  context: UnsafeRawBufferPointer, random: UnsafeRawBufferPointer,
  into signature: UnsafeMutableRawBufferPointer,
  work: UnsafeMutableBufferPointer<Int32>
) -> Bool {
  guard secretKey.count == mldsa65SecretKeyByteCount, context.count <= 255, random.count == 32,
    signature.count == mldsa65SignatureByteCount, work.count >= mldsa65SigningWorkCount,
    outputDisjoint(from: secretKey, into: signature),
    outputDisjoint(from: message, into: signature),
    outputDisjoint(from: context, into: signature),
    outputDisjoint(from: random, into: signature),
    memoryMutableBufferDisjoint(work, from: secretKey),
    memoryMutableBufferDisjoint(work, from: message),
    memoryMutableBufferDisjoint(work, from: context),
    memoryMutableBufferDisjoint(work, from: random),
    memoryMutableBufferDisjoint(work, into: signature),
    let base = work.baseAddress
  else { return false }
  let polys = UnsafeMutableRawPointer(base).assumingMemoryBound(to: UInt32.self)
  defer { eraseWork(work) }
  let s1 = polys
  let s2 = polys + 5 * 256
  let t0 = polys + 11 * 256
  let y = polys + 17 * 256
  let z = polys + 22 * 256
  let w = polys + 27 * 256
  let c = polys + 33 * 256
  let scratch = polys + 34 * 256
  let rho = UnsafeRawBufferPointer(rebasing: secretKey[0..<32])

  // Unpack the secret vectors. A nibble above 2·eta is not an encoding.
  var reader = BitReader(input: secretKey, position: 128)
  var malformed: UInt32 = 0
  for i in 0..<11 * 256 {
    let nibble = reader.take(4)
    malformed |= geMask(nibble, 9)
    polys[i] = canonical(4 - Int32(bitPattern: nibble))
  }
  guard malformed == 0 else { return false }
  for i in 0..<6 * 256 { t0[i] = canonical(4096 - Int32(bitPattern: reader.take(13))) }
  for r in 0..<17 { forwardTransform(polys + r * 256) }

  // mu = H(tr || 0 || |context| || context || message).
  var mu = InlineArray<64, UInt8>(repeating: 0)
  var hash = Shake(256)
  hash.absorb(.init(rebasing: secretKey[64..<128]))
  hash.put(0)
  hash.put(UInt8(context.count))
  hash.absorb(context)
  hash.absorb(message)
  hash.finish()
  for i in 0..<64 { mu[i] = hash.byte() }

  // rho'' = H(K || random || mu).
  var maskSeed = InlineArray<64, UInt8>(repeating: 0)
  hash = Shake(256)
  hash.absorb(.init(rebasing: secretKey[32..<64]))
  hash.absorb(random)
  for i in 0..<64 { hash.put(mu[i]) }
  hash.finish()
  for i in 0..<64 { maskSeed[i] = hash.byte() }
  hash.erase()
  defer { withUnsafeMutableBytes(of: &maskSeed) { eraseSecretBytes($0) } }

  var challenge = InlineArray<48, UInt8>(repeating: 0)
  var hints = InlineArray<61, UInt8>(repeating: 0)
  var attempt = 0
  while attempt < mldsa65SigningAttemptLimit {
    let counter = UInt16(attempt * 5)
    attempt += 1

    // y = ExpandMask(rho'', counter) (Algorithm 34); z holds its transform.
    for r in 0..<5 {
      var stream = Shake(256)
      for i in 0..<64 { stream.put(maskSeed[i]) }
      let index = counter &+ UInt16(r)
      stream.put(UInt8(truncatingIfNeeded: index))
      stream.put(UInt8(truncatingIfNeeded: index >> 8))
      stream.finish()
      let poly = y + r * 256
      let transformed = z + r * 256
      var i = 0
      while i < 256 {
        // Two 20-bit values in five bytes.
        let b0 = UInt32(stream.byte())
        let b1 = UInt32(stream.byte())
        let b2 = UInt32(stream.byte())
        let b3 = UInt32(stream.byte())
        let b4 = UInt32(stream.byte())
        let first = b0 | (b1 << 8) | ((b2 & 15) << 16)
        let second = (b2 >> 4) | (b3 << 4) | (b4 << 12)
        poly[i] = canonical(Int32(gamma1) - Int32(bitPattern: first))
        poly[i + 1] = canonical(Int32(gamma1) - Int32(bitPattern: second))
        transformed[i] = poly[i]
        transformed[i + 1] = poly[i + 1]
        i += 2
      }
      stream.erase()
      forwardTransform(transformed)
    }

    // w = A·y; the challenge is H(mu || w1Encode(HighBits(w))).
    var commitment = Shake(256)
    for i in 0..<64 { commitment.put(mu[i]) }
    for row in 0..<6 {
      let wRow = w + row * 256
      matrixRow(row, seed: rho, vector: z, into: wRow)
      var i = 0
      while i < 256 {
        commitment.put(UInt8(highBits(wRow[i]) | (highBits(wRow[i + 1]) << 4)))
        i += 2
      }
    }
    commitment.finish()
    for i in 0..<48 { challenge[i] = commitment.byte() }
    commitment.erase()

    // c = SampleInBall(challenge) (Algorithm 29).
    var ball = Shake(256)
    for i in 0..<48 { ball.put(challenge[i]) }
    ball.finish()
    var signs: UInt64 = 0
    for i in 0..<8 { signs |= UInt64(ball.byte()) << UInt64(8 * i) }
    for i in 0..<256 { c[i] = 0 }
    for i in 207..<256 {
      var j = Int(ball.byte())
      while j > i { j = Int(ball.byte()) }
      c[i] = c[j]
      c[j] = signs & 1 == 0 ? 1 : q - 1
      signs >>= 1
    }
    ball.erase()
    forwardTransform(c)

    // z = y + c·s1, refused when it could reveal s1.
    var refused: UInt32 = 0
    for r in 0..<5 {
      multiplyOut(c, s1 + r * 256, into: scratch)
      let yRow = y + r * 256
      let zRow = z + r * 256
      for i in 0..<256 {
        let value = addMod(yRow[i], scratch[i])
        zRow[i] = value
        refused |= geMask(magnitude(value), gamma1 - beta)
      }
    }
    // w becomes w - c·s2, refused when its low bits could reveal s2.
    for row in 0..<6 {
      multiplyOut(c, s2 + row * 256, into: scratch)
      let wRow = w + row * 256
      for i in 0..<256 {
        let value = subMod(wRow[i], scratch[i])
        wRow[i] = value
        refused |= geMask(lowMagnitude(value), gamma2 - beta)
      }
    }
    if refused != 0 { continue }

    // c·t0 must be small enough for a hint to correct it.
    for row in 0..<6 {
      multiplyOut(c, t0 + row * 256, into: scratch)
      for i in 0..<256 { refused |= geMask(magnitude(scratch[i]), gamma2) }
    }
    if refused != 0 { continue }

    // Hints: where adding c·t0 changes the high bits (Algorithm 39). From
    // here the candidate's hint vector is what the signature publishes, or
    // one that only exceeded the hint limit.
    var hintCount = 0
    var overflow: UInt32 = 0
    for i in 0..<61 { hints[i] = 0 }
    for row in 0..<6 {
      multiplyOut(c, t0 + row * 256, into: scratch)
      let wRow = w + row * 256
      for i in 0..<256 {
        if highBits(wRow[i]) != highBits(addMod(wRow[i], scratch[i])) {
          if hintCount < omega {
            hints[hintCount] = UInt8(i)
            hintCount += 1
          } else {
            overflow = 1
          }
        }
      }
      hints[omega + row] = UInt8(hintCount)
    }
    if overflow != 0 { continue }

    for i in 0..<48 { signature[i] = challenge[i] }
    var writer = BitWriter(output: signature, position: 48)
    for i in 0..<5 * 256 {
      writer.put(UInt32(bitPattern: Int32(gamma1) - centered(z[i])), 20)
    }
    for i in 0..<61 { signature[48 + 3200 + i] = hints[i] }
    return true
  }
  return false
}

/// Sign with the key a 32-byte seed generates: the form the kernel keyring
/// holds a post-quantum signing key in. The secret key is expanded into the
/// tail of `work` (`mldsa65SeedSigningWorkCount` words) and all of `work`
/// is erased before returning once the request is admitted. The whole work
/// area is disjoint from the seed, message, context, random input and
/// signature output, and the output is disjoint from every input, before
/// key expansion begins.
public func mldsa65Sign(
  seed: UnsafeRawBufferPointer, message: UnsafeRawBufferPointer,
  context: UnsafeRawBufferPointer, random: UnsafeRawBufferPointer,
  into signature: UnsafeMutableRawBufferPointer,
  work: UnsafeMutableBufferPointer<Int32>
) -> Bool {
  guard seed.count == mldsa65SeedByteCount, context.count <= 255, random.count == 32,
    signature.count == mldsa65SignatureByteCount,
    work.count >= mldsa65SeedSigningWorkCount,
    outputDisjoint(from: seed, into: signature),
    outputDisjoint(from: message, into: signature),
    outputDisjoint(from: context, into: signature),
    outputDisjoint(from: random, into: signature),
    memoryMutableBufferDisjoint(work, from: seed),
    memoryMutableBufferDisjoint(work, from: message),
    memoryMutableBufferDisjoint(work, from: context),
    memoryMutableBufferDisjoint(work, from: random),
    memoryMutableBufferDisjoint(work, into: signature)
  else { return false }
  defer { eraseWork(work) }
  let head = UnsafeMutableBufferPointer(rebasing: work[0..<mldsa65SigningWorkCount])
  let secretKey = UnsafeMutableRawBufferPointer(
    rebasing: UnsafeMutableRawBufferPointer(work)[
      mldsa65SigningWorkCount * 4..<mldsa65SigningWorkCount * 4 + mldsa65SecretKeyByteCount])
  guard mldsa65GenerateKey(seed: seed, publicKey: nil, secretKey: secretKey, work: head)
  else { return false }
  return mldsa65Sign(
    secretKey: UnsafeRawBufferPointer(secretKey), message: message, context: context,
    random: random, into: signature, work: head)
}
