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
    unsafe self.key = key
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
  private var freeHead = -1
  /// Free-list candidates inspected by the last publication. A successful
  /// publication inspects exactly the head slot; it never scans active slots.
  public private(set) var lastPublishProbes = 0

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init(slots: UnsafeMutableBufferPointer<SwapSlot>) {
    for i in slots.indices {
      unsafe slots[i] = SwapSlot()
      unsafe slots[i].freeNext = i + 1 == slots.count ? -1 : i + 1
    }
    self.slots = unsafe RecordTable(slots)
    self.freeHead = slots.isEmpty ? -1 : 0
  }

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
    slots[slot].references = 1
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
    unsafe key.transform(input: compressed, output: frame, nonce: nonceScratch, counter: 1)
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
    metadata.compressedBytes == swapInput.count,
    swapInput.count == output.count, output.count > 0,
    nonceScratch.count == 24,
    unsafe swapNonceBytes(nonceValue, output: nonceScratch)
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
