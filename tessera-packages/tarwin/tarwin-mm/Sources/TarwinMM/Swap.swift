public enum SwapDeviceClass: UInt8, Equatable, Sendable {
  case phone = 0
  case tablet = 1
  case console = 2
  case homeDevice = 3
  case laptop = 4
  case desktop = 5
  case server = 6
}

/// §13.7: swap exists only on laptops, desktops and servers. Every other form
/// factor must retain memory in RAM or jetsam under pressure.
public func swapAllowed(_ device: SwapDeviceClass) -> Bool {
  device == .laptop || device == .desktop || device == .server
}

private func rotl(_ x: UInt32, _ n: UInt32) -> UInt32 { (x << n) | (x >> (32 - n)) }

private func quarterRound(_ s: inout InlineArray<16, UInt32>, _ a: Int, _ b: Int, _ c: Int, _ d: Int) {
  s[a] &+= s[b]
  s[d] = rotl(s[d] ^ s[a], 16)
  s[c] &+= s[d]
  s[b] = rotl(s[b] ^ s[c], 12)
  s[a] &+= s[b]
  s[d] = rotl(s[d] ^ s[a], 8)
  s[c] &+= s[d]
  s[b] = rotl(s[b] ^ s[c], 7)
}

private func chachaRounds(_ input: InlineArray<16, UInt32>) -> InlineArray<16, UInt32> {
  var x = input
  for _ in 0..<10 {
    quarterRound(&x, 0, 4, 8, 12)
    quarterRound(&x, 1, 5, 9, 13)
    quarterRound(&x, 2, 6, 10, 14)
    quarterRound(&x, 3, 7, 11, 15)
    quarterRound(&x, 0, 5, 10, 15)
    quarterRound(&x, 1, 6, 11, 12)
    quarterRound(&x, 2, 7, 8, 13)
    quarterRound(&x, 3, 4, 9, 14)
  }
  return x
}

// Invariant: each buffer is the caller's, valid for its count for the
// duration of the call, or this structure's own storage, fixed for its life.
// Every position and byte count used comes from those counts or from the
// structure's page geometry, so no access leaves them.
private func load32(_ bytes: UnsafeMutableBufferPointer<UInt8>, _ offset: Int) -> UInt32 {
  unsafe UInt32(bytes[offset]) | (UInt32(bytes[offset + 1]) << 8)
    | (UInt32(bytes[offset + 2]) << 16) | (UInt32(bytes[offset + 3]) << 24)
}

// Invariant: the unsafe values are the caller's pointers and buffers, valid
// for this call by its contract, or this structure's own storage and
// addresses inside it. They are formed, compared or handed on here, with any
// count attached no larger than the storage it describes; the callees answer
// for their own accesses.
private func hchacha20(key: UnsafeMutableBufferPointer<UInt8>, nonce: UnsafeMutableBufferPointer<UInt8>)
  -> InlineArray<8, UInt32> {
  var state = InlineArray<16, UInt32>(repeating: 0)
  state[0] = 0x6170_7865
  state[1] = 0x3320_646e
  state[2] = 0x7962_2d32
  state[3] = 0x6b20_6574
  for i in 0..<8 { state[4 + i] = unsafe load32(key, i * 4) }
  for i in 0..<4 { state[12 + i] = unsafe load32(nonce, i * 4) }
  let x = chachaRounds(state)
  var output = InlineArray<8, UInt32>(repeating: 0)
  output[0] = x[0]
  output[1] = x[1]
  output[2] = x[2]
  output[3] = x[3]
  output[4] = x[12]
  output[5] = x[13]
  output[6] = x[14]
  output[7] = x[15]
  return output
}

private func load32Key(_ key: InlineArray<32, UInt8>, _ offset: Int) -> UInt32 {
  UInt32(key[offset]) | (UInt32(key[offset + 1]) << 8)
    | (UInt32(key[offset + 2]) << 16) | (UInt32(key[offset + 3]) << 24)
}

private func load32Block(_ bytes: InlineArray<16, UInt8>, _ offset: Int) -> UInt32 {
  UInt32(bytes[offset]) | (UInt32(bytes[offset + 1]) << 8)
    | (UInt32(bytes[offset + 2]) << 16) | (UInt32(bytes[offset + 3]) << 24)
}

/// Poly1305 over 26-bit limbs. The arithmetic uses only data-independent
/// integer operations; the final subtraction selects with masks rather than
/// branching on the secret authenticator state.
struct Poly1305 {
  private var h = InlineArray<5, UInt64>(repeating: 0)
  private var r = InlineArray<5, UInt64>(repeating: 0)
  private var s = InlineArray<5, UInt64>(repeating: 0)
  private var pad = InlineArray<4, UInt32>(repeating: 0)

  init(key: InlineArray<32, UInt8>) {
    let t0 = UInt64(load32Key(key, 0))
    let t1 = UInt64(load32Key(key, 4))
    let t2 = UInt64(load32Key(key, 8))
    let t3 = UInt64(load32Key(key, 12))
    r[0] = t0 & 0x3ff_ffff
    r[1] = ((t0 >> 26) | (t1 << 6)) & 0x3ff_ff03
    r[2] = ((t1 >> 20) | (t2 << 12)) & 0x3ff_c0ff
    r[3] = ((t2 >> 14) | (t3 << 18)) & 0x3f0_3fff
    r[4] = (t3 >> 8) & 0x00f_ffff
    for i in 1..<5 { s[i] = r[i] * 5 }
    for i in 0..<4 { pad[i] = load32Key(key, 16 + i * 4) }
  }

  // Invariant: `bytes` is valid for `count` bytes from `offset` for this
  // call; count never exceeds sixteen because the callers slice fixed blocks.
  private mutating func absorbBlock(
    _ bytes: UnsafeRawBufferPointer, offset: Int, count: Int
  ) {
    var block = InlineArray<16, UInt8>(repeating: 0)
    for i in 0..<count { block[i] = unsafe bytes[offset + i] }
    if count < 16 { block[count] = 1 }
    absorbPreparedBlock(block, count: count)
  }

  /// Absorb one prepared block. Full blocks carry the implicit one bit in
  /// `highBit`; a short block already has its one byte appended by the caller.
  private mutating func absorbPreparedBlock(
    _ block: InlineArray<16, UInt8>, count: Int
  ) {
    let highBit: UInt64 = count == 16 ? 1 << 24 : 0
    let t0 = UInt64(load32Block(block, 0))
    let t1 = UInt64(load32Block(block, 4))
    let t2 = UInt64(load32Block(block, 8))
    let t3 = UInt64(load32Block(block, 12))
    let mask: UInt64 = 0x3ff_ffff
    h[0] += t0 & mask
    h[1] += ((t0 >> 26) | (t1 << 6)) & mask
    h[2] += ((t1 >> 20) | (t2 << 12)) & mask
    h[3] += ((t2 >> 14) | (t3 << 18)) & mask
    h[4] += (t3 >> 8) | highBit

    let d0 = h[0] * r[0] + h[1] * s[4] + h[2] * s[3] + h[3] * s[2] + h[4] * s[1]
    let d1 = h[0] * r[1] + h[1] * r[0] + h[2] * s[4] + h[3] * s[3] + h[4] * s[2]
    let d2 = h[0] * r[2] + h[1] * r[1] + h[2] * r[0] + h[3] * s[4] + h[4] * s[3]
    let d3 = h[0] * r[3] + h[1] * r[2] + h[2] * r[1] + h[3] * r[0] + h[4] * s[4]
    let d4 = h[0] * r[4] + h[1] * r[3] + h[2] * r[2] + h[3] * r[1] + h[4] * r[0]

    var c = d0 >> 26
    h[0] = d0 & mask
    var limb = d1 + c
    c = limb >> 26
    h[1] = limb & mask
    limb = d2 + c
    c = limb >> 26
    h[2] = limb & mask
    limb = d3 + c
    c = limb >> 26
    h[3] = limb & mask
    limb = d4 + c
    c = limb >> 26
    h[4] = limb & mask
    h[0] += c * 5
    c = h[0] >> 26
    h[0] &= mask
    h[1] += c
  }

  mutating func absorb(_ bytes: UnsafeRawBufferPointer) {
    var offset = 0
    while offset + 16 <= bytes.count {
      // Invariant: `bytes` remains valid for its counted extent while this
      // loop runs; `offset + 16` is within that extent by the loop condition.
      unsafe absorbBlock(bytes, offset: offset, count: 16)
      offset += 16
    }
    if offset < bytes.count {
      // Invariant: `bytes` remains valid for its counted extent while this
      // call runs, and the trailing byte count is within that extent.
      unsafe absorbBlock(bytes, offset: offset, count: bytes.count - offset)
    }
  }

  mutating func absorbAssociated(_ associated: InlineArray<32, UInt8>) {
    var first = InlineArray<16, UInt8>(repeating: 0)
    var second = InlineArray<16, UInt8>(repeating: 0)
    for i in 0..<16 {
      first[i] = associated[i]
      second[i] = associated[16 + i]
    }
    absorbPreparedBlock(first, count: 16)
    absorbPreparedBlock(second, count: 16)
  }

  borrowing func tag() -> InlineArray<16, UInt8> {
    let mask: UInt64 = 0x3ff_ffff
    var x = h
    var c = x[1] >> 26
    x[1] &= mask
    x[2] += c
    c = x[2] >> 26
    x[2] &= mask
    x[3] += c
    c = x[3] >> 26
    x[3] &= mask
    x[4] += c
    c = x[4] >> 26
    x[4] &= mask
    x[0] += c * 5
    c = x[0] >> 26
    x[0] &= mask
    x[1] += c

    var g0 = x[0] &+ 5
    c = g0 >> 26
    g0 &= mask
    var g1 = x[1] &+ c
    c = g1 >> 26
    g1 &= mask
    var g2 = x[2] &+ c
    c = g2 >> 26
    g2 &= mask
    var g3 = x[3] &+ c
    c = g3 >> 26
    g3 &= mask
    let g4 = x[4] &+ c &- (1 << 26)

    // If the subtraction borrowed, g4 underflowed to a huge UInt64 and the
    // original x is the canonical residue; otherwise x + 5 - 2^130 is.
    let useG = 1 - ((g4 >> 63) & 1)
    let gmask = UInt64(0) &- useG
    x[0] = (g0 & gmask) | (x[0] & ~gmask)
    x[1] = (g1 & gmask) | (x[1] & ~gmask)
    x[2] = (g2 & gmask) | (x[2] & ~gmask)
    x[3] = (g3 & gmask) | (x[3] & ~gmask)
    x[4] = (g4 & gmask) | (x[4] & ~gmask)

    let word0 = (x[0] | (x[1] << 26)) & 0xffff_ffff
    let word1 = ((x[1] >> 6) | (x[2] << 20)) & 0xffff_ffff
    let word2 = ((x[2] >> 12) | (x[3] << 14)) & 0xffff_ffff
    let word3 = ((x[3] >> 18) | (x[4] << 8)) & 0xffff_ffff
    var carry = word0 + UInt64(pad[0])
    let out0 = UInt32(carry & 0xffff_ffff)
    carry = word1 + UInt64(pad[1]) + (carry >> 32)
    let out1 = UInt32(carry & 0xffff_ffff)
    carry = word2 + UInt64(pad[2]) + (carry >> 32)
    let out2 = UInt32(carry & 0xffff_ffff)
    carry = word3 + UInt64(pad[3]) + (carry >> 32)
    let out3 = UInt32(carry & 0xffff_ffff)

    var output = InlineArray<16, UInt8>(repeating: 0)
    output[0] = UInt8(out0 & 255)
    output[1] = UInt8((out0 >> 8) & 255)
    output[2] = UInt8((out0 >> 16) & 255)
    output[3] = UInt8((out0 >> 24) & 255)
    output[4] = UInt8(out1 & 255)
    output[5] = UInt8((out1 >> 8) & 255)
    output[6] = UInt8((out1 >> 16) & 255)
    output[7] = UInt8((out1 >> 24) & 255)
    output[8] = UInt8(out2 & 255)
    output[9] = UInt8((out2 >> 8) & 255)
    output[10] = UInt8((out2 >> 16) & 255)
    output[11] = UInt8((out2 >> 24) & 255)
    output[12] = UInt8(out3 & 255)
    output[13] = UInt8((out3 >> 8) & 255)
    output[14] = UInt8((out3 >> 16) & 255)
    output[15] = UInt8((out3 >> 24) & 255)
    return output
  }
}

private func store64LE(_ value: UInt64, output: inout InlineArray<32, UInt8>, offset: Int) {
  for i in 0..<8 { output[offset + i] = UInt8((value >> UInt64(i * 8)) & 255) }
}

/// Fixed-width authenticated metadata for one swap frame. Its fixed length
/// makes concatenation with the ciphertext unambiguous to Poly1305.
func swapAuthenticationData(
  compressedBytes: Int, logicalBytes: Int, tagged: Bool, codec: CompressedCodec
) -> InlineArray<32, UInt8> {
  var data = InlineArray<32, UInt8>(repeating: 0)
  // "TSWAUTH1": swap-frame authentication, first construction.
  data[0] = 0x54
  data[1] = 0x53
  data[2] = 0x57
  data[3] = 0x41
  data[4] = 0x55
  data[5] = 0x54
  data[6] = 0x48
  data[7] = 0x31
  store64LE(UInt64(compressedBytes), output: &data, offset: 8)
  store64LE(UInt64(logicalBytes), output: &data, offset: 16)
  data[24] = tagged ? 1 : 0
  data[25] = codec.rawValue
  return data
}

func swapTagsEqual(_ first: InlineArray<16, UInt8>, _ second: InlineArray<16, UInt8>) -> Bool {
  var difference: UInt8 = 0
  for i in 0..<16 { difference |= first[i] ^ second[i] }
  return difference == 0
}

/// Compute the XChaCha20-Poly1305 authenticator of one ciphertext and its
/// fixed swap metadata. The Poly1305 key is the first keystream block at
/// counter zero; the frame itself starts at counter one, as in RFC 8439's
/// ChaCha20-Poly1305 composition.
func swapAuthenticationTag(
  key: borrowing BootSwapKey, nonce: UnsafeMutableBufferPointer<UInt8>,
  compressedBytes: Int, logicalBytes: Int, tagged: Bool, codec: CompressedCodec,
  ciphertext: UnsafeRawBufferPointer
) -> InlineArray<16, UInt8>? {
  guard compressedBytes == ciphertext.count else { return nil }
  // Invariant: `nonce` is the caller's 24-byte scratch buffer and stays
  // valid for this key derivation; the callee reads only within its count.
  let derivedKey = unsafe key.authenticationKey(nonce: nonce)
  guard let polyKey = derivedKey else { return nil }
  var poly = Poly1305(key: polyKey)
  poly.absorbAssociated(
    swapAuthenticationData(
      compressedBytes: compressedBytes, logicalBytes: logicalBytes, tagged: tagged,
      codec: codec))
  // Invariant: `ciphertext` is the caller's counted ciphertext extent and
  // stays valid for this call; absorption reads only within its count.
  unsafe poly.absorb(ciphertext)
  return poly.tag()
}


/// Per-boot XChaCha20 swap key. The key bytes live only in caller-owned wired
/// kernel memory; no operation copies them to output, swap metadata or a log.
@safe
public struct BootSwapKey: ~Copyable {
  private let key: UnsafeMutableBufferPointer<UInt8>

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init?(key: UnsafeMutableBufferPointer<UInt8>) {
    guard key.count == 32 else { return nil }
    unsafe self.key = key  // Invariant: the count check above makes the key exactly the caller-owned 32-byte storage, kept allocated for the structure's life.
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  private func subkey(_ nonce: UnsafeMutableBufferPointer<UInt8>) -> InlineArray<8, UInt32>? {
    guard nonce.count == 24 else { return nil }
    return unsafe hchacha20(key: key, nonce: nonce)
  }

  /// The one-time Poly1305 key of this nonce: the first 32 bytes of the
  /// XChaCha20 keystream at counter zero. Frame encryption starts at counter
  /// one, so encryption and authentication never share keystream bytes.
  // Invariant: nonce is the caller's 24-byte buffer for this call, as in
  // `transform`; no access leaves its count.
  borrowing func authenticationKey(
    nonce: UnsafeMutableBufferPointer<UInt8>
  ) -> InlineArray<32, UInt8>? {
    guard let subkey = unsafe subkey(nonce), nonce.count == 24 else { return nil }
    var state = InlineArray<16, UInt32>(repeating: 0)
    state[0] = 0x6170_7865
    state[1] = 0x3320_646e
    state[2] = 0x7962_2d32
    state[3] = 0x6b20_6574
    for i in 0..<8 { state[4 + i] = subkey[i] }
    state[12] = 0
    state[13] = 0
    state[14] = unsafe load32(nonce, 16)
    state[15] = unsafe load32(nonce, 20)
    let mixed = chachaRounds(state)
    var output = InlineArray<32, UInt8>(repeating: 0)
    for i in 0..<8 {
      let word = mixed[i] &+ state[i]
      output[i * 4] = UInt8(word & 255)
      output[i * 4 + 1] = UInt8((word >> 8) & 255)
      output[i * 4 + 2] = UInt8((word >> 16) & 255)
      output[i * 4 + 3] = UInt8((word >> 24) & 255)
    }
    return output
  }

  /// Encrypt or decrypt one bounded segment in place. `counter` is unique for
  /// the segment under this boot key and nonce; reuse would be a key-stream
  /// reuse and is rejected by the swap ledger before this routine is called.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public borrowing func apply(
    bytes: UnsafeMutableBufferPointer<UInt8>, nonce: UnsafeMutableBufferPointer<UInt8>, counter: UInt32
  ) -> Bool {
    unsafe transform(input: UnsafeRawBufferPointer(bytes), output: bytes, nonce: nonce, counter: counter)
  }

  /// Transform directly into the output so plaintext is never staged there.
  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  fileprivate borrowing func transform(
    input: UnsafeRawBufferPointer, output: UnsafeMutableBufferPointer<UInt8>,
    nonce: UnsafeMutableBufferPointer<UInt8>, counter: UInt32
  ) -> Bool {
    guard input.count == output.count else { return false }
    guard let subkey = unsafe subkey(nonce), nonce.count == 24 else { return false }
    if input.count != 0 {
      let blockCount = UInt64((input.count - 1) / 64 + 1)
      guard blockCount <= UInt64(UInt32.max) + 1,
        UInt64(counter) + blockCount - 1 <= UInt64(UInt32.max)
      else { return false }
    }
    var blockCounter = counter
    var offset = 0
    while offset < input.count {
      var state = InlineArray<16, UInt32>(repeating: 0)
      state[0] = 0x6170_7865
      state[1] = 0x3320_646e
      state[2] = 0x7962_2d32
      state[3] = 0x6b20_6574
      for i in 0..<8 { state[4 + i] = subkey[i] }
      state[12] = blockCounter
      state[13] = 0
      state[14] = unsafe load32(nonce, 16)
      state[15] = unsafe load32(nonce, 20)
      let mixed = chachaRounds(state)
      let count = min(64, input.count - offset)
      for i in 0..<count {
        let word = mixed[i / 4] &+ state[i / 4]
        unsafe output[offset + i] = input[offset + i] ^ UInt8((word >> UInt32((i % 4) * 8)) & 255)
      }
      offset += count
      blockCounter &+= 1
    }
    return true
  }
}

/// Encode the ledger's monotonic publication number as a 24-byte XChaCha
/// nonce. The high bytes stay zero because the key itself is per-boot and the
/// ledger never wraps or reuses a nonce.
// Invariant: each buffer is the caller's, valid for its count for the
// duration of the call, or this structure's own storage, fixed for its life.
// Every position and byte count used comes from those counts or from the
// structure's page geometry, so no access leaves them.
public func swapNonceBytes(_ nonce: UInt64, output: UnsafeMutableBufferPointer<UInt8>) -> Bool {
  guard output.count == 24, nonce != 0 else { return false }
  for i in 0..<24 { unsafe output[i] = 0 }
  for i in 0..<8 { unsafe output[i] = UInt8((nonce >> UInt64(i * 8)) & 255) }
  return true
}

public struct SwapSlot {
  fileprivate var active = false
  fileprivate var nonce: UInt64 = 0
  fileprivate var counter: UInt32 = 0
  fileprivate var compressedBytes = 0
  fileprivate var logicalBytes = 0
  fileprivate var tagged = false
  fileprivate var codec = CompressedCodec.lz4Reclaim
  fileprivate var authenticationTag = InlineArray<16, UInt8>(repeating: 0)
  fileprivate var authenticated = false
  fileprivate var references: UInt32 = 0
  /// Intrusive free-list membership while inactive. Slot allocation must pop
  /// one known-free record rather than scan unrelated active publications.
  fileprivate var freeNext = -1
  public init() {}
}

/// Bounded ledger of swap publications. Nonces are monotonic for the boot key;
/// failure to allocate a fresh nonce is fatal to further swapping, never a
/// nonce reuse. The TRFS pager owns durability and physical placement.
public struct SwapLedger: ~Copyable {
  private let slots: RecordTable<SwapSlot>
  private var nextNonce: UInt64 = 1
  /// Free slots inside the published file window. Retired slots join only
  /// this list; unpublished ceiling slots never do, so allocation cannot
  /// select backing the swap file has not grown into.
  private var freeHead = -1
  /// Head of the never-allocated ceiling tail. Unpublished slots retain the
  /// initializer's sequential chain, which lets growth publish a whole new
  /// prefix in constant time rather than walking the slots being added.
  private var unpublishedHead = -1
  /// Slots currently writable by swap publication. This is backing geometry,
  /// not occupancy: cloning or retiring references never changes it.
  private var publishedSlots = 0
  /// Slots whose ciphertext is owned by at least one memory object. Clone
  /// references change reference counts, not this slot cardinality, so the
  /// swap-file owner can read occupancy in constant time however large the
  /// file or object population becomes.
  private var activeSlots = 0
  /// Free-list candidates inspected by the last publication. A successful
  /// publication inspects exactly the head slot; it never scans active slots.
  public private(set) var lastPublishProbes = 0

  /// Create a fixed ledger over caller-pinned slot records. `slots.count` is
  /// the boot ceiling. `publishedSlots` is the initial file window; nil keeps
  /// the historical all-ceiling behavior for compositions whose backing was
  /// provisioned in full at boot. Values outside the count are clamped to
  /// the empty/full boundary, never mirrored or faulted.
  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init(slots: UnsafeMutableBufferPointer<SwapSlot>, publishedSlots: Int? = nil) {
    let published = publishedSlots.map { max(0, min($0, slots.count)) } ?? slots.count
    for i in slots.indices {
      unsafe slots[i] = SwapSlot()
      let next = i + 1
      // Two chains share the fixed records: `[0, published)` is allocatable
      // file space, while `[published, count)` remains an untouched ceiling
      // chain growth can splice in constant time. The boundary link is the
      // whole partition; without it publication could allocate unbacked file
      // capacity merely because its metadata exists.
      unsafe slots[i].freeNext = next == slots.count || next == published ? -1 : next
    }
    self.slots = unsafe RecordTable(slots)
    self.publishedSlots = published
    self.freeHead = published == 0 ? -1 : 0
    self.unpublishedHead = published == slots.count ? -1 : published
  }

  /// Total fixed publication slots provisioned for this boot. This is the
  /// swap file's ceiling capacity; a file that currently publishes fewer
  /// slots enforces that smaller window in the ledger itself.
  public borrowing func slotCapacity() -> Int { slots.count }

  /// Slots the current swap file may publish. This prefix is a subset of the
  /// fixed ceiling metadata and grows only monotonically during one boot.
  public borrowing func publishedSlotCount() -> Int { publishedSlots }

  /// Publish newly backed ceiling capacity. The caller is the swap-file
  /// owner and invokes this only after the backing already covers `count`
  /// slots. Because unpublished slots are still on their initializer's
  /// sequential chain, moving the boundary is constant time however large
  /// the growth increment or file ceiling is. False changes nothing.
  public mutating func growPublishedSlots(to count: Int) -> Bool {
    guard count >= publishedSlots, count <= slots.count else { return false }
    guard count != publishedSlots else { return true }
    guard unpublishedHead == publishedSlots else { return false }
    let firstNew = publishedSlots
    let lastNew = count - 1
    slots[lastNew].freeNext = freeHead
    freeHead = firstNew
    publishedSlots = count
    unpublishedHead = count == slots.count ? -1 : count
    return true
  }

  /// Slots currently owning ciphertext. The count is exact even when one
  /// slot backs many clone-shared pages.
  public borrowing func activeSlotCount() -> Int { activeSlots }

  /// Fixed slots without an active publication, including capacity a swap
  /// file has not yet grown into. The swap-file governor subtracts geometry
  /// before treating this as file free space.
  public borrowing func inactiveSlotCount() -> Int { slots.count - activeSlots }

  /// Publication records the codec because raw LZ4 blocks carry neither a
  /// magic nor a logical size: restoration cannot identify or bounds-check a
  /// frame without this metadata. References begin at one; object clones
  /// retain the slot exactly like a compressed block.
  public mutating func publish(
    compressedBytes: Int, logicalBytes: Int, tagged: Bool, codec: CompressedCodec
  ) -> Int? {
    guard compressedBytes > 0, logicalBytes > 0, nextNonce != 0, freeHead >= 0
    else {
      lastPublishProbes = 0
      return nil
    }
    let slot = freeHead
    // The free-list partition makes this true in correct operation. Keep the
    // guard as an invariant check: a corrupt composition must fail closed
    // rather than encrypt into backing outside the current file window.
    guard slot < publishedSlots else {
      lastPublishProbes = 0
      return nil
    }
    lastPublishProbes = 1
    freeHead = slots[slot].freeNext
    slots[slot].freeNext = -1
    slots[slot].active = true
    slots[slot].nonce = nextNonce
    slots[slot].counter = 1
    slots[slot].compressedBytes = compressedBytes
    slots[slot].logicalBytes = logicalBytes
    slots[slot].tagged = tagged
    slots[slot].codec = codec
    slots[slot].authenticated = false
    slots[slot].references = 1
    activeSlots += 1
    nextNonce &+= 1
    return slot
  }

  public mutating func retainSlot(_ slot: Int) -> Bool {
    guard slots.indices.contains(slot), slots[slot].active,
      slots[slot].references != 0, slots[slot].references != .max
    else { return false }
    slots[slot].references += 1
    return true
  }

  /// Exact memory-owner reference cardinality of one active slot. This is
  /// publication-transaction evidence: a not-yet-adopted write has exactly
  /// the one reference publication created, while object adoption turns that
  /// reference into the first owner and adds the others.
  public borrowing func referenceCount(_ slot: Int) -> UInt32? {
    guard slots.indices.contains(slot), slots[slot].active else { return nil }
    return slots[slot].references
  }

  public borrowing func nonce(_ slot: Int) -> UInt64? {
    guard slots.indices.contains(slot), slots[slot].active else { return nil }
    return slots[slot].nonce
  }

  /// Logical bytes include the packed per-granule tags when `tagged` is true.
  /// The encrypted payload is the compressed frame itself; no separate or
  /// truncated tag copy exists in swap metadata.
  public borrowing func metadata(_ slot: Int) -> (
    compressedBytes: Int, logicalBytes: Int, tagged: Bool, codec: CompressedCodec
  )? {
    guard slots.indices.contains(slot), slots[slot].active else { return nil }
    return (slots[slot].compressedBytes, slots[slot].logicalBytes, slots[slot].tagged,
      slots[slot].codec)
  }

  /// Attach the authenticator computed after encryption. The tag lives in
  /// the kernel-owned ledger rather than the swap image, so authentication
  /// costs no bytes in a fixed-stride backing slot and is never mutable file
  /// metadata.
  mutating func sealAuthentication(_ slot: Int, tag: InlineArray<16, UInt8>) -> Bool {
    guard slots.indices.contains(slot), slots[slot].active, slots[slot].references != 0
    else { return false }
    slots[slot].authenticationTag = tag
    slots[slot].authenticated = true
    return true
  }

  borrowing func authenticationTag(_ slot: Int) -> InlineArray<16, UInt8>? {
    guard slots.indices.contains(slot), slots[slot].active, slots[slot].authenticated
    else { return nil }
    return slots[slot].authenticationTag
  }

  /// Drop one reference. The slot is retired only after the final reference,
  /// so clone-shared swapped pages survive any single owner's destruction.
  /// The ciphertext is never re-encrypted or moved by retirement.
  public mutating func retire(_ slot: Int) -> Bool {
    guard slots.indices.contains(slot), slots[slot].active, slots[slot].references != 0
    else { return false }
    slots[slot].references -= 1
    if slots[slot].references == 0 {
      let oldFreeHead = freeHead
      slots[slot] = SwapSlot()
      slots[slot].freeNext = oldFreeHead
      freeHead = slot
      activeSlots -= 1
    }
    return true
  }
}

/// §13.7 write-out of one compressed frame. The compressed payload is copied
/// into the caller's swap-file image and encrypted in place under the frame's
/// unique publication nonce; plaintext never reaches the swap image. The
/// logical byte count must be a valid page/tag frame size so restored frames
/// cannot carry truncated or invented tag state. On failure nothing is
/// published and the output contents are indeterminate.
// Invariant: the callback and the context word were supplied together by the
// composition, which keeps the context valid for as long as the callback can
// run; the word is only handed back to it.
public func swapWriteFrame(
  ledger: inout SwapLedger, key: borrowing BootSwapKey,
  compressed: UnsafeRawBufferPointer, logicalBytes: Int, tagged: Bool,
  codec: CompressedCodec,
  swapOutput: SwapFrameSink,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>
) -> Int? {
  let validLogical = logicalBytes == Int(frameBytes(4096, tagged: tagged))
    || logicalBytes == Int(frameBytes(16384, tagged: tagged))
  guard compressed.count > 0, validLogical,
    nonceScratch.count == 24,
    let slot = ledger.publish(
      compressedBytes: compressed.count, logicalBytes: logicalBytes, tagged: tagged,
      codec: codec)
  else { return nil }
  guard
    let nonceValue = ledger.nonce(slot),
    let output = unsafe swapOutput(slot),
    output.count >= compressed.count
  else {
    let retired = ledger.retire(slot)
    precondition(retired, "new swap slot must remain owned")
    return nil
  }
  // Fixed-stride backing slots are larger than most frames; encrypt only the
  // compressed bytes and leave the stride tail untouched.
  let frame = unsafe UnsafeMutableBufferPointer(start: output.baseAddress, count: compressed.count)
  guard unsafe swapNonceBytes(nonceValue, output: nonceScratch),
    unsafe key.transform(input: compressed, output: frame, nonce: nonceScratch, counter: 1),
    let tag = unsafe swapAuthenticationTag(
      key: key, nonce: nonceScratch, compressedBytes: compressed.count,
      logicalBytes: logicalBytes, tagged: tagged, codec: codec,
      ciphertext: UnsafeRawBufferPointer(frame)),
    ledger.sealAuthentication(slot, tag: tag)
  else {
    let retired = ledger.retire(slot)
    precondition(retired, "new swap slot must remain owned")
    return nil
  }
  return slot
}

/// §13.7 read-back of one swapped compressed frame. The ciphertext is copied
/// out of the swap image and decrypted in the caller's output. The slot stays
/// active: the caller retires it only after the restored frame is safely
/// resident or re-published in the compressed pool, so a decompression or
/// memory-shortage failure never loses the only copy. Returns the logical
/// frame size and tag state recorded at publication.
// Invariant: each buffer is the caller's, valid for its count for the
// duration of the call, or this structure's own storage, fixed for its life.
// Every position and byte count used comes from those counts or from the
// structure's page geometry, so no access leaves them.
public func swapReadFrame(
  ledger: borrowing SwapLedger, key: borrowing BootSwapKey, slot: Int,
  swapInput: UnsafeRawBufferPointer, output: UnsafeMutableBufferPointer<UInt8>,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>
) -> (logicalBytes: Int, tagged: Bool, codec: CompressedCodec)? {
  guard let metadata = ledger.metadata(slot),
    let nonceValue = ledger.nonce(slot),
    let expectedTag = ledger.authenticationTag(slot),
    metadata.compressedBytes == swapInput.count,
    swapInput.count == output.count, output.count > 0,
    nonceScratch.count == 24,
    unsafe swapNonceBytes(nonceValue, output: nonceScratch),
    let actualTag = unsafe swapAuthenticationTag(
      key: key, nonce: nonceScratch, compressedBytes: metadata.compressedBytes,
      logicalBytes: metadata.logicalBytes, tagged: metadata.tagged,
      codec: metadata.codec, ciphertext: swapInput),
    swapTagsEqual(expectedTag, actualTag)
  else { return nil }
  unsafe UnsafeMutableRawBufferPointer(start: output.baseAddress, count: output.count).copyMemory(from: swapInput)
  guard unsafe key.apply(bytes: output, nonce: nonceScratch, counter: 1) else { return nil }
  return (metadata.logicalBytes, metadata.tagged, metadata.codec)
}

/// Slot-indexed swap backing store access for restoration compositions. Each
/// swap slot owns an independent location in the swap file, so multi-page
/// restoration cannot share one buffer across slots: the closure returns the
/// ciphertext bytes for exactly the requested slot, or nil when the slot has
/// no readable backing. The returned buffer must stay valid for the duration
/// of the calling operation.
public typealias SwapFrameSource = (_ slot: Int) -> UnsafeRawBufferPointer?

/// Slot-indexed swap backing store access for write-out compositions: the
/// closure returns the writable ciphertext location for exactly the allocated
/// slot, or nil when the backing store cannot hold it. Write-out allocates
/// the ledger slot before asking, so the backing store never stages bytes
/// outside the slot they belong to.
public typealias SwapFrameSink = (_ slot: Int) -> UnsafeMutableBufferPointer<UInt8>?
