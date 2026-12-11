// The kernel keyring (Tarwin §25.7): where the kernel holds the keys it
// holds itself, and the cryptographic operations that run on them. A key
// enters by installation from the trusted boot path, by generation from the
// kernel's random source, by derivation from another key, or by unwrapping;
// what leaves is a result (a tag, a signature, a public key, a wrapped key),
// never the key. The opaque value a `KernelKey` carries as its backend
// reference is a reference minted here.
//
// Every operation finds its key by index and costs the same however many
// keys the keyring holds.

/// What a key may be used for. A key has exactly one use for its whole life,
/// so a key that derives others can never also be asked to sign or to be
/// lent to a cipher.
public enum KeyringKeyClass: UInt8, Sendable {
  /// Derives other keys. 32 bytes.
  case derivation = 1
  /// Wraps and unwraps other keys. 32 bytes.
  case wrapping = 2
  /// Computes message authentication tags. 32 bytes.
  case authentication = 3
  /// An Ed25519 signing seed. 32 bytes.
  case signing = 4
  /// The two independent 32-byte halves of a storage (XTS) key. 64 bytes.
  case storagePair = 5
  /// An ML-DSA-65 key generation seed. 32 bytes.
  case postQuantumSigning = 6
  /// Seals and opens sealed-storage blobs. 32 bytes.
  case sealing = 7

  /// Bytes of clear key material the class holds. The keyring uses this as
  /// the exact installation, generation, derivation and wrapped payload
  /// length; secure hardware adapters use the same count when transferring a
  /// hardware-sealed key into kernel custody.
  public var byteCount: Int { self == .storagePair ? 64 : 32 }
}

/// Storage of one key. The kernel pins an array of these in memory that is
/// never paged, dumped or mapped into a process, and hands it to
/// `KernelKeyring`; nothing else reads it.
public struct KeyringSlot {
  var material = InlineArray<64, UInt8>(repeating: 0)
  var wrapped = InlineArray<72, UInt8>(repeating: 0)
  var generation: UInt32 = 1
  var nextFree: UInt32 = 0
  var state: UInt8 = 0
  var keyClass: UInt8 = 0
  var lockable = false

  public init() {}
}

private let slotFree: UInt8 = 0
private let slotReady: UInt8 = 1
private let slotLocked: UInt8 = 2
/// A slot whose generation counter is exhausted. It is never handed out
/// again, so a stale reference can never name a later key.
private let slotSpent: UInt8 = 3

private let keyringDerivationSalt: StaticString = "Tarwin keyring derive 1"
private let keyringWrapSalt: StaticString = "Tarwin keyring wrap 1"

@inline(__always)
private func staticBytes(_ string: StaticString) -> UnsafeRawBufferPointer {
  UnsafeRawBufferPointer(start: string.utf8Start, count: string.utf8CodeUnitCount)
}

public struct KernelKeyring: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<KeyringSlot>
  /// One-based index of the first free slot, zero when none is free.
  private var firstFree: UInt32 = 0
  public private(set) var liveCount = 0

  /// Take `storage` as the keyring's slots. Its memory need not be
  /// initialized; it must stay pinned and untouched by anything else for the
  /// keyring's life. Nil for fewer than two slots or more slots than a
  /// reference can index.
  ///
  /// Slot zero is never a key. It is the sacrificial entry a transiently
  /// mispredicted bounds check may read through `speculationSafeIndex`
  /// (section 25.8), so placing a live key there would make one keyring
  /// entry the speculation target of every out-of-range reference. The
  /// slot is initialized as permanently spent before the free chain of
  /// slots one onward is built.
  static func storageShapeValid(count: Int) -> Bool {
    count >= 2 && count < Int(UInt32.max)
  }

  public init?(storage: UnsafeMutableBufferPointer<KeyringSlot>) {
    guard KernelKeyring.storageShapeValid(count: storage.count) else { return nil }
    slots = storage
    var sentinel = KeyringSlot()
    sentinel.state = slotSpent
    sentinel.generation = UInt32.max
    (storage.baseAddress!).initialize(to: sentinel)
    var index = storage.count
    while index > 1 {
      index -= 1
      var slot = KeyringSlot()
      slot.nextFree = firstFree
      (storage.baseAddress! + index).initialize(to: slot)
      firstFree = UInt32(index + 1)
    }
  }

  /// The number of keys the keyring can hold. The sacrificial speculation
  /// slot is backing storage, not key capacity.
  public var capacity: Int { slots.count - 1 }

  /// Whether `bytes` is disjoint from the pinned backing storage whose
  /// slots, key material and wrapped forms this keyring borrows. The keyring
  /// and the security service use the proof before accepting caller memory as
  /// an input, output or scratch object; false means no valid disjointness
  /// evidence, never proof that an overlap exists.
  public func storageIsDisjoint(from bytes: UnsafeRawBufferPointer) -> Bool {
    storageRegionIsDisjoint(bytes.baseAddress, bytes.count)
  }

  /// Whether one address interval is disjoint from the pinned backing. This
  /// is the keyring's uniform isolation rule for caller-supplied byte
  /// storage: backing bytes are never an input, output or scratch object of
  /// an operation whose contract treats them as caller memory.
  private func storageRegionIsDisjoint(_ base: UnsafeRawPointer?, _ count: Int) -> Bool {
    let (byteCount, overflow) = slots.count.multipliedReportingOverflow(
      by: MemoryLayout<KeyringSlot>.stride)
    guard !overflow else { return false }
    return memoryRegionsDisjoint(
      UnsafeRawPointer(slots.baseAddress), byteCount,
      base, count)
  }

  func workIsDisjoint(
    _ work: UnsafeMutableBufferPointer<Int32>, from bytes: UnsafeRawBufferPointer
  ) -> Bool {
    memoryMutableBufferDisjoint(work, from: bytes)
  }

  func workIsDisjoint(
    _ work: UnsafeMutableBufferPointer<Int32>, from output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    memoryMutableBufferDisjoint(work, into: output)
  }

  /// Whether an `Int32` cryptographic work area is disjoint from the pinned
  /// backing. The security service uses this proof before consuming machine
  /// randomness for an operation whose later keyring boundary would otherwise
  /// be the first overlap check.
  public func storageIsDisjoint(fromWork work: UnsafeMutableBufferPointer<Int32>) -> Bool {
    let raw = UnsafeMutableRawBufferPointer(work)
    return storageRegionIsDisjoint(UnsafeRawPointer(raw.baseAddress), raw.count)
  }

  // MARK: Slots

  private func index(of reference: UInt64) -> Int? {
    let low = reference & 0xffff_ffff
    guard low != 0, low <= UInt64(slots.count) else { return nil }
    // The reference is the caller's; a mispredicted range check reads slot
    // zero, never memory past the keyring (section 25.8).
    let index = speculationSafeIndex(Int(low - 1), bound: slots.count)
    let state = slots[index].state
    guard state == slotReady || state == slotLocked,
      UInt64(slots[index].generation) == reference >> 32
    else { return nil }
    return index
  }

  private func readyIndex(of reference: UInt64, _ keyClass: KeyringKeyClass) -> Int? {
    guard let index = index(of: reference), slots[index].state == slotReady,
      slots[index].keyClass == keyClass.rawValue
    else { return nil }
    return index
  }

  private func reference(_ index: Int) -> UInt64 {
    UInt64(slots[index].generation) << 32 | UInt64(index + 1)
  }

  private func material(_ index: Int, _ count: Int) -> UnsafeMutableRawBufferPointer {
    let slot = slots.baseAddress! + index
    return withUnsafeMutablePointer(to: &slot.pointee.material) {
      UnsafeMutableRawBufferPointer(start: UnsafeMutableRawPointer($0), count: count)
    }
  }

  private func wrappedBytes(_ index: Int, _ count: Int) -> UnsafeMutableRawBufferPointer {
    let slot = slots.baseAddress! + index
    return withUnsafeMutablePointer(to: &slot.pointee.wrapped) {
      UnsafeMutableRawBufferPointer(start: UnsafeMutableRawPointer($0), count: count)
    }
  }

  private mutating func take(_ keyClass: KeyringKeyClass) -> Int? {
    guard firstFree != 0 else { return nil }
    let index = Int(firstFree - 1)
    firstFree = slots[index].nextFree
    slots[index].nextFree = 0
    slots[index].state = slotReady
    slots[index].keyClass = keyClass.rawValue
    slots[index].lockable = false
    liveCount += 1
    return index
  }

  private mutating func giveBack(_ index: Int) {
    eraseSecretBytes(material(index, 64))
    eraseSecretBytes(wrappedBytes(index, 72))
    slots[index].keyClass = 0
    slots[index].lockable = false
    liveCount -= 1
    if slots[index].generation == UInt32.max {
      slots[index].state = slotSpent
      return
    }
    slots[index].generation += 1
    slots[index].state = slotFree
    slots[index].nextFree = firstFree
    firstFree = UInt32(index + 1)
  }

  /// A storage pair whose halves are equal is not a storage key: XTS needs
  /// two independent keys.
  private func materialAcceptable(_ index: Int, _ keyClass: KeyringKeyClass) -> Bool {
    guard keyClass == .storagePair else { return true }
    var difference: UInt8 = 0
    for byte in 0..<32 {
      difference |= slots[index].material[byte] ^ slots[index].material[32 + byte]
    }
    return difference != 0
  }

  // MARK: Entry

  /// Move key bytes into the keyring. `material` is exactly the class's
  /// length and is erased whether or not the key is accepted: after this
  /// call the only copy is the keyring's. Nil when the keyring is full or
  /// the bytes do not suit the class. Storage overlapping the keyring's
  /// backing is not a caller copy at all: it is refused before the erasing
  /// boundary is entered, so the refusal cannot erase keyring state.
  public mutating func install(
    material source: UnsafeMutableRawBufferPointer, as keyClass: KeyringKeyClass
  ) -> UInt64? {
    guard storageRegionIsDisjoint(UnsafeRawPointer(source.baseAddress), source.count)
    else { return nil }
    defer { eraseSecretBytes(source) }
    guard source.count == keyClass.byteCount, let index = take(keyClass) else { return nil }
    for byte in 0..<source.count { slots[index].material[byte] = source[byte] }
    guard materialAcceptable(index, keyClass) else {
      giveBack(index)
      return nil
    }
    return reference(index)
  }

  /// Make a new key from the kernel's random source. `fill` writes random
  /// bytes straight into the key's storage and reports whether it filled
  /// all of it; the bytes exist nowhere else.
  public mutating func generate(
    as keyClass: KeyringKeyClass, fill: (UnsafeMutableRawBufferPointer) -> Bool
  ) -> UInt64? {
    guard let index = take(keyClass) else { return nil }
    guard fill(material(index, keyClass.byteCount)), materialAcceptable(index, keyClass) else {
      giveBack(index)
      return nil
    }
    return reference(index)
  }

  /// Derive a new key of class `keyClass` from a derivation key and a
  /// context. The same parent, class and context always give the same key;
  /// changing any of them gives an unrelated one. Nil when the parent is not
  /// a usable derivation key, the keyring is full or the context overlaps
  /// the keyring's backing storage.
  public mutating func derive(
    from parent: UInt64, context: UnsafeRawBufferPointer, as keyClass: KeyringKeyClass
  ) -> UInt64? {
    guard storageIsDisjoint(from: context),
      let parentIndex = readyIndex(of: parent, .derivation), let index = take(keyClass)
    else { return nil }
    var label = keyClass.rawValue
    let derived = withUnsafeBytes(of: &label) { label in
      hkdfSHA256(
        salt: staticBytes(keyringDerivationSalt),
        inputKey: UnsafeRawBufferPointer(material(parentIndex, 32)),
        label: label, context: context, into: material(index, keyClass.byteCount))
    }
    guard derived, materialAcceptable(index, keyClass) else {
      giveBack(index)
      return nil
    }
    return reference(index)
  }

  // MARK: Wrapping

  /// The key that actually wraps a key of class `keyClass` under the
  /// wrapping key at `index`. Binding the class into it means a wrapped key
  /// only ever unwraps as the class it was wrapped as.
  private func withClassWrappingKey<Result>(
    _ index: Int, _ keyClass: KeyringKeyClass, _ body: (UnsafeRawBufferPointer) -> Result
  ) -> Result {
    var effective = InlineArray<32, UInt8>(repeating: 0)
    var label = keyClass.rawValue
    withUnsafeMutableBytes(of: &effective) { effective in
      withUnsafeBytes(of: &label) { label in
        _ = hkdfSHA256(
          salt: staticBytes(keyringWrapSalt),
          inputKey: UnsafeRawBufferPointer(material(index, 32)),
          label: label, context: UnsafeRawBufferPointer(start: nil, count: 0), into: effective)
      }
    }
    let result = withUnsafeBytes(of: &effective) { body($0) }
    withUnsafeMutableBytes(of: &effective) { eraseSecretBytes($0) }
    return result
  }

  /// Byte count of the wrapped form of a key of class `keyClass`.
  public static func wrappedByteCount(_ keyClass: KeyringKeyClass) -> Int {
    keyClass.byteCount + 8
  }

  /// Write the wrapped form of `key` under `wrappingKey`. The output can be
  /// stored anywhere outside the keyring's pinned backing storage; it yields
  /// the key again only through `unwrap` or `installLocked` with the same
  /// wrapping key. False — with no output byte written — when either key is
  /// unusable, `output` is not exactly the wrapped length, or it overlaps the
  /// keyring. The bounded wrapped form is staged first so no refusal can
  /// leave a partial wrapped key.
  public func wrap(
    _ key: UInt64, under wrappingKey: UInt64, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let index = index(of: key), slots[index].state == slotReady,
      let keyClass = KeyringKeyClass(rawValue: slots[index].keyClass),
      let wrappingIndex = readyIndex(of: wrappingKey, .wrapping),
      output.count == Self.wrappedByteCount(keyClass),
      storageIsDisjoint(from: UnsafeRawBufferPointer(output))
    else { return false }
    let wrappedCount = Self.wrappedByteCount(keyClass)
    guard wrappedCount <= 72 else { return false }
    var staged = InlineArray<72, UInt8>(repeating: 0)
    defer { withUnsafeMutableBytes(of: &staged) { eraseSecretBytes($0) } }
    let wrapped = withUnsafeMutableBytes(of: &staged) { scratch in
      withClassWrappingKey(wrappingIndex, keyClass) { effective in
        aesKeyWrap(
          wrappingKey: effective,
          key: UnsafeRawBufferPointer(material(index, keyClass.byteCount)),
          into: UnsafeMutableRawBufferPointer(rebasing: scratch[0..<wrappedCount]))
      }
    }
    guard wrapped else { return false }
    withUnsafeBytes(of: &staged) { stagedBytes in
      for index in 0..<wrappedCount { output[index] = stagedBytes[index] }
    }
    return true
  }

  /// Unwrap `wrapped` into a new key of class `keyClass`. Nil when the bytes
  /// were not wrapped as that class under that wrapping key, were changed or
  /// overlap the keyring's backing storage.
  public mutating func unwrap(
    _ wrapped: UnsafeRawBufferPointer, under wrappingKey: UInt64, as keyClass: KeyringKeyClass
  ) -> UInt64? {
    guard wrapped.count == Self.wrappedByteCount(keyClass), storageIsDisjoint(from: wrapped),
      let wrappingIndex = readyIndex(of: wrappingKey, .wrapping), let index = take(keyClass)
    else { return nil }
    let unwrapped = withClassWrappingKey(wrappingIndex, keyClass) { effective in
      aesKeyUnwrap(
        wrappingKey: effective, wrapped: wrapped, into: material(index, keyClass.byteCount))
    }
    guard unwrapped, materialAcceptable(index, keyClass) else {
      giveBack(index)
      return nil
    }
    return reference(index)
  }

  // MARK: Locked keys

  /// Hold a wrapped key without its wrapping key: the form a per-user key
  /// has before the user's credential is presented. The key is locked and
  /// no operation works on it until `unlock`. Nil when the keyring is full,
  /// `wrapped` is not the wrapped length of the class or it overlaps the
  /// keyring's backing storage.
  public mutating func installLocked(
    wrapped: UnsafeRawBufferPointer, as keyClass: KeyringKeyClass
  ) -> UInt64? {
    guard wrapped.count == Self.wrappedByteCount(keyClass), storageIsDisjoint(from: wrapped),
      let index = take(keyClass)
    else { return nil }
    for byte in 0..<wrapped.count { slots[index].wrapped[byte] = wrapped[byte] }
    slots[index].state = slotLocked
    slots[index].lockable = true
    return reference(index)
  }

  /// Unlock a locked key with the wrapping key derived from the user's
  /// credential. False, with the key still locked, when that is not the key
  /// it was wrapped under.
  public mutating func unlock(_ key: UInt64, under wrappingKey: UInt64) -> Bool {
    guard let index = index(of: key), slots[index].state == slotLocked,
      let keyClass = KeyringKeyClass(rawValue: slots[index].keyClass),
      let wrappingIndex = readyIndex(of: wrappingKey, .wrapping)
    else { return false }
    let count = keyClass.byteCount
    let unwrapped = withClassWrappingKey(wrappingIndex, keyClass) { effective in
      aesKeyUnwrap(
        wrappingKey: effective,
        wrapped: UnsafeRawBufferPointer(wrappedBytes(index, count + 8)),
        into: material(index, count))
    }
    guard unwrapped, materialAcceptable(index, keyClass) else {
      eraseSecretBytes(material(index, 64))
      return false
    }
    slots[index].state = slotReady
    return true
  }

  /// Lock a key that came from `installLocked` again: its clear bytes are
  /// erased and only the wrapped form stays. True when the key is locked on
  /// return. False for a key that has no wrapped form to return to.
  public mutating func lock(_ key: UInt64) -> Bool {
    guard let index = index(of: key), slots[index].lockable else { return false }
    eraseSecretBytes(material(index, 64))
    slots[index].state = slotLocked
    return true
  }

  /// Replace the wrapping of a locked key without ever making it usable.
  ///
  /// This is the atomic custody transition credential rotation and recovery
  /// rewrapping need. The target must already be locked and lockable. Its
  /// stored wrapped form is opened only inside keyring storage under
  /// `currentWrappingKey`, immediately wrapped again under `newWrappingKey`,
  /// and the clear staging bytes are erased before the stored wrapped form is
  /// replaced. The key's state remains locked throughout: there is no instant
  /// at which rewrapping makes cryptographic use of the key possible. Only
  /// after the keyring's own wrapped bytes have changed is the same wrapped
  /// form copied to `output`, which the caller may store as the key's new
  /// at-rest representation.
  ///
  /// False writes no output byte and leaves the stored wrapped form unchanged
  /// when the target is not a locked lockable key, either wrapping key is not
  /// usable, authentication of the existing wrapped form fails, the output is
  /// not exactly the class's wrapped length or the output overlaps keyring
  /// backing. Wrong wrapping bytes are indistinguishable from corruption at
  /// this boundary. Every class length is bounded by the fixed staging area;
  /// no allocation or second keyring slot is needed.
  public mutating func rewrapLocked(
    _ key: UInt64, from currentWrappingKey: UInt64, under newWrappingKey: UInt64,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let index = index(of: key), slots[index].state == slotLocked,
      slots[index].lockable,
      let keyClass = KeyringKeyClass(rawValue: slots[index].keyClass),
      output.count == Self.wrappedByteCount(keyClass),
      storageIsDisjoint(from: UnsafeRawBufferPointer(output)),
      let currentWrappingIndex = readyIndex(of: currentWrappingKey, .wrapping),
      let newWrappingIndex = readyIndex(of: newWrappingKey, .wrapping)
    else { return false }
    let count = keyClass.byteCount
    let wrappedCount = count + 8
    guard wrappedCount <= 72 else { return false }

    var staged = InlineArray<72, UInt8>(repeating: 0)
    defer { withUnsafeMutableBytes(of: &staged) { eraseSecretBytes($0) } }
    let rewrapped = withUnsafeMutableBytes(of: &staged) { stagedBytes in
      let stagedOutput = UnsafeMutableRawBufferPointer(
        rebasing: stagedBytes[0..<wrappedCount])
      let unwrapped = withClassWrappingKey(currentWrappingIndex, keyClass) { effective in
        aesKeyUnwrap(
          wrappingKey: effective,
          wrapped: UnsafeRawBufferPointer(wrappedBytes(index, wrappedCount)),
          into: material(index, count))
      }
      guard unwrapped, materialAcceptable(index, keyClass) else { return false }
      return withClassWrappingKey(newWrappingIndex, keyClass) { effective in
        aesKeyWrap(
          wrappingKey: effective,
          key: UnsafeRawBufferPointer(material(index, count)),
          into: stagedOutput)
      }
    }
    eraseSecretBytes(material(index, 64))
    guard rewrapped else { return false }

    for byte in 0..<wrappedCount {
      slots[index].wrapped[byte] = staged[byte]
      output[byte] = staged[byte]
    }
    return true
  }

  // MARK: Operations

  /// The class of a live key, nil for a reference that names none.
  public func keyClass(of key: UInt64) -> KeyringKeyClass? {
    guard let index = index(of: key) else { return nil }
    return KeyringKeyClass(rawValue: slots[index].keyClass)
  }

  /// The validated backing index of a live or locked key. This is module
  /// internal because it is storage layout evidence for fixed reverse-owner
  /// tables, never authority or a second reference encoding.
  func backingIndex(of key: UInt64) -> Int? {
    index(of: key)
  }

  /// Whether `key` names a key that operations currently work on.
  public func usable(_ key: UInt64) -> Bool {
    guard let index = index(of: key) else { return false }
    return slots[index].state == slotReady
  }

  /// Write the 32-byte HMAC-SHA-256 tag of `message` under an
  /// authentication key. Message and tag storage must be disjoint from each
  /// other and from the keyring's backing; false writes nothing.
  public func authenticate(
    _ message: UnsafeRawBufferPointer, with key: UInt64,
    into tag: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard tag.count == 32, outputDisjoint(from: message, into: tag),
      storageIsDisjoint(from: message), storageIsDisjoint(from: UnsafeRawBufferPointer(tag)),
      let index = readyIndex(of: key, .authentication)
    else { return false }
    return hmacSHA256(
      key: UnsafeRawBufferPointer(material(index, 32)), message: message, into: tag)
  }

  /// Verify the 32-byte HMAC-SHA-256 tag of `message` under an
  /// authentication key and write the canonical one-byte verdict: 1 when the
  /// complete recomputed tag equals `expectedTag`, 0 otherwise. Message and
  /// expected-tag storage are read-only inputs and may share memory; both
  /// must be disjoint from the verdict byte and from the keyring's backing.
  /// The comparison always consumes the whole recomputed tag, the scratch tag
  /// is erased before return, and a malformed shape or unusable key writes no
  /// verdict byte. False means the operation was not admitted, never that the
  /// tag mismatched.
  public func verifyAuthentication(
    _ message: UnsafeRawBufferPointer, tag expectedTag: UnsafeRawBufferPointer,
    with key: UInt64, into verdict: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard expectedTag.count == 32, verdict.count == 1,
      outputDisjoint(from: message, into: verdict),
      outputDisjoint(from: expectedTag, into: verdict),
      storageIsDisjoint(from: message), storageIsDisjoint(from: expectedTag),
      storageIsDisjoint(from: UnsafeRawBufferPointer(verdict)),
      let index = readyIndex(of: key, .authentication)
    else { return false }

    var recomputed = InlineArray<32, UInt8>(repeating: 0)
    let completed = withUnsafeMutableBytes(of: &recomputed) { scratch in
      hmacSHA256(key: UnsafeRawBufferPointer(material(index, 32)), message: message, into: scratch)
    }
    var difference: UInt8 = 0
    if completed {
      for byte in 0..<32 { difference |= expectedTag[byte] ^ recomputed[byte] }
      verdict[0] = difference == 0 ? 1 : 0
    }
    withUnsafeMutableBytes(of: &recomputed) { eraseSecretBytes($0) }
    return completed
  }

  /// Write the 64-byte Ed25519 signature of `message` under a signing key.
  /// Message and signature storage must be disjoint from each other and
  /// from the keyring's backing; false writes nothing.
  public func sign(
    _ message: UnsafeRawBufferPointer, with key: UInt64,
    into signature: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard signature.count == 64, outputDisjoint(from: message, into: signature),
      storageIsDisjoint(from: message),
      storageIsDisjoint(from: UnsafeRawBufferPointer(signature)),
      let index = readyIndex(of: key, .signing)
    else { return false }
    return withEd25519SigningKey(seed: UnsafeRawBufferPointer(material(index, 32))) {
      $0.sign(message, into: signature)
    } ?? false
  }

  /// Write the 32-byte public key of a signing key. The output must be
  /// outside the keyring's backing; false writes nothing.
  public func copyPublicKey(
    of key: UInt64, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard output.count == 32, storageIsDisjoint(from: UnsafeRawBufferPointer(output)),
      let index = readyIndex(of: key, .signing)
    else { return false }
    return withEd25519SigningKey(seed: UnsafeRawBufferPointer(material(index, 32))) {
      $0.copyPublicKey(into: output)
    } ?? false
  }

  /// Write the 3309-byte ML-DSA-65 signature of `message` under `context`
  /// (at most 255 bytes) with a post-quantum signing key. `random` is 32
  /// fresh random bytes (hedged signing) or zeros (deterministic). `work`
  /// is a pinned area of `mldsa65SeedSigningWorkCount` words, erased before
  /// this returns. Inputs may overlap one another, but each input is proved
  /// disjoint from the output and work, output and work are disjoint, and
  /// none overlaps the keyring backing; an overlap refusal writes neither
  /// output nor work.
  public func signPostQuantum(
    _ message: UnsafeRawBufferPointer, context: UnsafeRawBufferPointer, with key: UInt64,
    random: UnsafeRawBufferPointer, into signature: UnsafeMutableRawBufferPointer,
    work: UnsafeMutableBufferPointer<Int32>
  ) -> Bool {
    guard outputDisjoint(from: message, into: signature),
      outputDisjoint(from: context, into: signature),
      outputDisjoint(from: random, into: signature),
      storageIsDisjoint(from: message), storageIsDisjoint(from: context),
      storageIsDisjoint(from: random),
      storageIsDisjoint(from: UnsafeRawBufferPointer(signature)),
      storageIsDisjoint(fromWork: work),
      workIsDisjoint(work, from: message), workIsDisjoint(work, from: context),
      workIsDisjoint(work, from: random), workIsDisjoint(work, from: signature),
      let index = readyIndex(of: key, .postQuantumSigning)
    else { return false }
    return mldsa65Sign(
      seed: UnsafeRawBufferPointer(material(index, 32)), message: message, context: context,
      random: random, into: signature, work: work)
  }

  /// Write the 1952-byte ML-DSA-65 public key of a post-quantum signing
  /// key. `work` is a pinned area of `mldsa65SigningWorkCount` words. Output
  /// and work are proved disjoint from one another and the keyring backing
  /// before key generation; an overlap refusal writes neither output nor work.
  public func copyPostQuantumPublicKey(
    of key: UInt64, into output: UnsafeMutableRawBufferPointer,
    work: UnsafeMutableBufferPointer<Int32>
  ) -> Bool {
    guard storageIsDisjoint(from: UnsafeRawBufferPointer(output)),
      storageIsDisjoint(fromWork: work), workIsDisjoint(work, from: output),
      let index = readyIndex(of: key, .postQuantumSigning)
    else { return false }
    return mldsa65GenerateKey(
      seed: UnsafeRawBufferPointer(material(index, 32)), publicKey: output, secretKey: nil,
      work: work)
  }

  /// Run AES-256-XTS over one whole-block data unit with a storage-pair key,
  /// without exposing either half to the caller. `tweak` is the exact 16-byte
  /// data-unit sequence number; TRFS encodes the partition-relative sector
  /// index there as a 128-bit little-endian integer. Input and tweak are
  /// read-only intervals and may coincide with each other; output must be
  /// disjoint from both, and every interval must be outside the keyring's
  /// pinned backing. The result is false before the first write for
  /// malformed shape, overlap, a missing or locked key, or a key of another
  /// class; once admitted, the fixed-length transform cannot fail.
  ///
  /// This is the canonical kernel operation behind `.storageXTS` authority.
  /// CPU-accelerated storage compositions may still use `withStoragePair` to
  /// expand a pinned cipher once, but they implement the same byte contract.
  public func storageCrypt(
    _ input: UnsafeRawBufferPointer, with key: UInt64,
    tweak: UnsafeRawBufferPointer, into output: UnsafeMutableRawBufferPointer,
    decrypt: Bool
  ) -> Bool {
    guard tweak.count == 16, input.count != 0, input.count % 16 == 0,
      input.count <= aes256XTSMaximumByteCount, output.count == input.count,
      outputDisjoint(from: tweak, into: output),
      outputDisjoint(from: input, into: output),
      storageIsDisjoint(from: input), storageIsDisjoint(from: tweak),
      storageIsDisjoint(from: UnsafeRawBufferPointer(output)),
      let index = readyIndex(of: key, .storagePair)
    else { return false }
    let pair = UnsafeRawBufferPointer(material(index, 64))
    return aes256XTSCrypt(
      tweakKey: UnsafeRawBufferPointer(rebasing: pair[0..<32]),
      dataKey: UnsafeRawBufferPointer(rebasing: pair[32..<64]),
      tweak: tweak, input: input, into: output, decrypt: decrypt)
  }

  /// Lend the two halves of a storage key to the kernel's storage transform
  /// so it can expand its cipher schedules. `body` is kernel code that keys
  /// a cipher and keeps nothing else: the pointers are only valid during the
  /// call, and no system call or driver interface reaches this function.
  /// The first half keys the tweak cipher, the second the data cipher.
  public func withStoragePair<Result>(
    _ key: UInt64,
    _ body: (_ tweakKey: UnsafeRawBufferPointer, _ dataKey: UnsafeRawBufferPointer) -> Result
  ) -> Result? {
    guard let index = readyIndex(of: key, .storagePair) else { return nil }
    let pair = UnsafeRawBufferPointer(material(index, 64))
    return body(
      UnsafeRawBufferPointer(rebasing: pair[0..<32]),
      UnsafeRawBufferPointer(rebasing: pair[32..<64]))
  }

  /// Destroy a key: its bytes are erased and its reference never names a
  /// key again. False when `key` names no live key.
  public mutating func destroy(_ key: UInt64) -> Bool {
    guard let index = index(of: key) else { return false }
    giveBack(index)
    return true
  }

  // MARK: Sealed storage

  /// Seal `plaintext` under a sealing key (Tarwin.md sections 9.4 and 25.7,
  /// decision SE-072). `nonce` is exactly 16 fresh random bytes the caller
  /// drew for this one blob: counter mode reuses no key stream because no
  /// nonce is ever repeated under the same key. `context` binds the blob to
  /// what the caller proves at open time (an installation's canonical
  /// measurement digest, a purpose string or both); a blob sealed under one
  /// context never opens under another. `output` is exactly the plaintext
  /// length plus 32 and receives the ciphertext followed by the tag; it
  /// carries no key material and may be stored anywhere outside the keyring's
  /// pinned backing. False when the key is not a usable sealing key, the
  /// nonce is not 16 bytes, the output is the wrong length, any input byte
  /// interval overlaps the output or any input or output byte interval
  /// overlaps the keyring's pinned backing.
  public func seal(
    _ plaintext: UnsafeRawBufferPointer, with key: UInt64,
    nonce: UnsafeRawBufferPointer, context: UnsafeRawBufferPointer,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let index = readyIndex(of: key, .sealing), nonce.count == 16,
      output.count >= 32, output.count - 32 == plaintext.count,
      outputDisjoint(from: plaintext, into: output),
      outputDisjoint(from: nonce, into: output),
      outputDisjoint(from: context, into: output),
      storageIsDisjoint(from: plaintext), storageIsDisjoint(from: nonce),
      storageIsDisjoint(from: context), storageIsDisjoint(from: UnsafeRawBufferPointer(output))
    else { return false }
    var subkeys = InlineArray<64, UInt8>(repeating: 0)
    let derived = withUnsafeMutableBytes(of: &subkeys) { subkeys in
      sealingSubkeys(of: index, nonce: nonce, context: context, into: subkeys)
    }
    guard derived else {
      withUnsafeMutableBytes(of: &subkeys) { eraseSecretBytes($0) }
      return false
    }
    let encrypted = withUnsafeBytes(of: &subkeys) { keys in
      sealingCrypt(
        plaintext, encryptionKey: UnsafeRawBufferPointer(rebasing: keys[0..<32]),
        nonce: nonce,
        into: UnsafeMutableRawBufferPointer(rebasing: output[0..<plaintext.count]))
    }
    var tag = InlineArray<32, UInt8>(repeating: 0)
    withUnsafeMutableBytes(of: &tag) { tag in
      withUnsafeBytes(of: &subkeys) { keys in
        sealingTag(
          ciphertext: UnsafeRawBufferPointer(rebasing: output[0..<plaintext.count]),
          payloadBytes: plaintext.count, nonce: nonce, context: context,
          authenticationKey: UnsafeRawBufferPointer(rebasing: keys[32..<64]), into: tag)
      }
      for byte in 0..<32 { output[plaintext.count + byte] = tag[byte] }
    }
    withUnsafeMutableBytes(of: &subkeys) { eraseSecretBytes($0) }
    return encrypted
  }

  /// Open a sealed blob under a sealing key. `sealed` is the ciphertext
  /// followed by its tag as `seal` wrote it; `nonce` and `context` are the
  /// same 16 bytes and binding the blob was sealed with. The tag is proved
  /// in constant time before one plaintext byte is written: on any refusal —
  /// an unusable key, a wrong length, a changed byte of the ciphertext or
  /// tag, a different nonce or context, an input byte interval overlapping
  /// the output or any input or output byte interval overlapping the
  /// keyring's pinned backing — `output` is never touched. False on every
  /// refusal.
  public func open(
    _ sealed: UnsafeRawBufferPointer, with key: UInt64,
    nonce: UnsafeRawBufferPointer, context: UnsafeRawBufferPointer,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let index = readyIndex(of: key, .sealing), nonce.count == 16, sealed.count >= 32,
      output.count == sealed.count - 32,
      outputDisjoint(from: sealed, into: output),
      outputDisjoint(from: nonce, into: output),
      outputDisjoint(from: context, into: output),
      storageIsDisjoint(from: sealed), storageIsDisjoint(from: nonce),
      storageIsDisjoint(from: context), storageIsDisjoint(from: UnsafeRawBufferPointer(output))
    else { return false }
    let payloadBytes = sealed.count - 32
    var subkeys = InlineArray<64, UInt8>(repeating: 0)
    let derived = withUnsafeMutableBytes(of: &subkeys) { subkeys in
      sealingSubkeys(of: index, nonce: nonce, context: context, into: subkeys)
    }
    guard derived else {
      withUnsafeMutableBytes(of: &subkeys) { eraseSecretBytes($0) }
      return false
    }
    var expected = InlineArray<32, UInt8>(repeating: 0)
    withUnsafeMutableBytes(of: &expected) { expected in
      withUnsafeBytes(of: &subkeys) { keys in
        sealingTag(
          ciphertext: UnsafeRawBufferPointer(rebasing: sealed[0..<payloadBytes]),
          payloadBytes: payloadBytes, nonce: nonce, context: context,
          authenticationKey: UnsafeRawBufferPointer(rebasing: keys[32..<64]), into: expected)
      }
    }
    var difference: UInt8 = 0
    withUnsafeBytes(of: &expected) { expected in
      for byte in 0..<32 { difference |= sealed[payloadBytes + byte] ^ expected[byte] }
    }
    guard difference == 0 else {
      withUnsafeMutableBytes(of: &subkeys) { eraseSecretBytes($0) }
      return false
    }
    let decrypted = withUnsafeBytes(of: &subkeys) { keys in
      sealingCrypt(
        UnsafeRawBufferPointer(rebasing: sealed[0..<payloadBytes]),
        encryptionKey: UnsafeRawBufferPointer(rebasing: keys[0..<32]),
        nonce: nonce, into: output)
    }
    withUnsafeMutableBytes(of: &subkeys) { eraseSecretBytes($0) }
    return decrypted
  }

  /// The two halves of one blob's key material: the first 32 output bytes
  /// key the counter cipher, the second the authentication tag. Binding the
  /// class byte, the nonce and the context into the derivation means one
  /// blob's keys serve no other blob, no other context and no other use.
  private func sealingSubkeys(
    of index: Int, nonce: UnsafeRawBufferPointer, context: UnsafeRawBufferPointer,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    var label = InlineArray<17, UInt8>(repeating: 0)
    label[0] = KeyringKeyClass.sealing.rawValue
    for byte in 0..<16 { label[1 + byte] = nonce[byte] }
    return withUnsafeBytes(of: &label) { label in
      hkdfSHA256(
        salt: staticBytes(keyringSealSalt),
        inputKey: UnsafeRawBufferPointer(material(index, 32)),
        label: label, context: context, into: output)
    }
  }
}

private let keyringSealSalt: StaticString = "Tarwin sealed storage 1"
private let keyringSealMagic0: UInt8 = 0x54  // T
private let keyringSealMagic1: UInt8 = 0x53  // S
private let keyringSealMagic2: UInt8 = 0x44  // D
private let keyringSealMagic3: UInt8 = 0x31  // 1

/// Copy `input` into `output` under the counter-mode keystream. The copy is
/// made first so the keystream never aliases secret key state with the
/// caller's buffers, and so encryption and decryption are the one operation.
private func sealingCrypt(
  _ input: UnsafeRawBufferPointer, encryptionKey: UnsafeRawBufferPointer,
  nonce: UnsafeRawBufferPointer, into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard output.count == input.count else { return false }
  for byte in 0..<input.count { output[byte] = input[byte] }
  return aes256CounterCrypt(key: encryptionKey, initialCounter: nonce, bytes: output)
}

/// HMAC-SHA-256 over the one canonical sealing transcript: the format magic,
/// the payload length, the nonce, the context length, the context and the
/// ciphertext, in that order. Recomputing this over a blob is the complete
/// proof that the key, nonce, context, length and bytes are the ones `seal`
/// used.
private func sealingTag(
  ciphertext: UnsafeRawBufferPointer, payloadBytes: Int, nonce: UnsafeRawBufferPointer,
  context: UnsafeRawBufferPointer, authenticationKey: UnsafeRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer
) {
  var mac = HMACSHA256(key: authenticationKey)
  var magic = InlineArray<4, UInt8>(repeating: 0)
  magic[0] = keyringSealMagic0
  magic[1] = keyringSealMagic1
  magic[2] = keyringSealMagic2
  magic[3] = keyringSealMagic3
  withUnsafeBytes(of: &magic) { mac.update($0) }
  var payloadLength = UInt64(payloadBytes).littleEndian
  withUnsafeBytes(of: &payloadLength) { mac.update($0) }
  mac.update(nonce)
  var contextLength = UInt32(context.count).littleEndian
  withUnsafeBytes(of: &contextLength) { mac.update($0) }
  mac.update(context)
  mac.update(ciphertext)
  mac.finalize(into: output)
}
