/// Sleepable trusted block binding. Return from transfer ONLY after terminal
/// completion, DMA revocation and cache maintenance, even on errors or unplug.
/// Until then it owns the pins; no timeout can substitute for a drain.
/// The driver receives a ciphertext pin, never a CPU pointer or a key.
///
/// `partition` is asserted by the trusted block layer, never by bytes on the
/// volume. It lets the encrypted-media adapters reject a key/geometry binding
/// attached to the wrong partition before any key is used.
public protocol TrfsRetiredBlockIO {
  /// Number of 4 KiB sectors in the exact partition view.
  var blocks: UInt64 { get }
  /// Trusted partition identity asserted outside volume-controlled bytes.
  var partition: TrfsPartitionIdentity { get }
  /// Move one terminally retired ciphertext transfer to or from a physical span.
  ///
  /// The result is a byte count only after DMA retirement, revocation and cache
  /// maintenance. Nil means failure or uncertainty; retrying inside the media
  /// adapter is forbidden because it cannot know the device did not complete it.
  func transfer(_ block: UInt64, physical: UInt64, count: Int, read: Bool) -> Int?
  /// Make prior writes stable before returning true.
  func flush() -> Bool
  /// Erase a private plaintext or ciphertext span without exposing it to the driver.
  func erase(_ bytes: UnsafeMutableRawBufferPointer)
  /// A write of one sector that returns its length only once the sector is
  /// on stable media, with the same retirement rule as `transfer`.
  func transferDurable(_ block: UInt64, physical: UInt64, count: Int) -> Int?
  /// Tell the device that `count` sectors from `first` hold nothing. No
  /// memory is granted. False when the device was not told.
  func discard(_ first: UInt64, count: UInt64) -> Bool
}

extension TrfsRetiredBlockIO {
  public func transferDurable(_ block: UInt64, physical: UInt64, count: Int) -> Int? {
    guard let done = transfer(block, physical: physical, count: count, read: false), flush()
    else { return nil }
    return done
  }
  public func discard(_ first: UInt64, count: UInt64) -> Bool { false }
}

/// Serialize all uses of this binding. The cipher and both 4 KiB pins are
/// kernel-owned, disjoint from the volume's private scratch and client spans,
/// and remain live until the last operation returns.
@safe
public struct TrfsEncryptedMedia<IO: TrfsRetiredBlockIO, C: XtsCipher>: TrfsMedia {
  private let io: IO, cipher: UnsafeMutablePointer<C>, cache: SectorPin, stage: SectorPin
  /// The trusted geometry/key binding admitted at construction. Exposing the
  /// opaque facts lets the mount owner audit epoch rotation without making the
  /// key reference transferable or exportable.
  public let binding: TrfsVolumeCryptoBinding
  /// Number of sectors visible to TRFS after geometry binding.
  public var blocks: UInt64 { io.blocks }
  // Invariant: the cipher object and disjoint pinned 4 KiB buffers stay live until DMA retirement.
  @unsafe public init?(
    io: IO, cipher: UnsafeMutablePointer<C>, privatePage: SectorPin, ciphertext: SectorPin,
    binding: TrfsVolumeCryptoBinding
  ) {
    guard binding.matches(io), unsafe cipher.pointee.keyObject == binding.keyObject,
      unsafe privatePage.bytes.count == 4096, unsafe ciphertext.bytes.count == 4096,
      XtsSector(
        unit: .init(block: 0, tweak: 0, keyObject: binding.keyObject), cache: privatePage,
        staging: ciphertext)
        != nil
    else { return nil }
    self.io = io
    unsafe self.cipher = cipher
    self.cache = privatePage
    self.stage = ciphertext
    self.binding = binding
  }
  // Invariant: the cipher object and disjoint pinned 4 KiB buffers stay live until DMA retirement.
  private func valid(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard bytes.count == 4096, let address = bytes.baseAddress else { return false }
    let a = UInt(bitPattern: address)
    for base in (0..<2) {
      let b = unsafe UInt(bitPattern: base == 0 ? cache.bytes.baseAddress : stage.bytes.baseAddress)
      if (a > b ? a - b : b - a) < 4096 { return false }
    }
    return true
  }
  // Invariant: the cipher object and disjoint pinned 4 KiB buffers stay live until DMA retirement.
  private func operate(_ block: UInt64, read: Bool, durable: Bool = false) -> Bool {
    guard block < blocks,
      var t = XtsSector(
        unit: .init(block: block, tweak: block, keyObject: binding.keyObject),
        cache: cache, staging: stage)
    else { return false }
    var transferred: Int?
    let ok = unsafe t.begin(read: read, cipher: &cipher.pointee, erase: { unsafe io.erase($0) }) {
      block, pin, n, direction in
      transferred =
        durable && !direction
        ? io.transferDurable(block, physical: pin, count: n)
        : io.transfer(block, physical: pin, count: n, read: direction)
      return true  // including a terminal short/error completion
    }
    guard ok else { return false }
    return unsafe t.finish(
      transferred: transferred, cipher: &cipher.pointee, drain: { true }, erase: { unsafe io.erase($0) })
      == .completed
  }
  // Invariant: the cipher object and disjoint pinned 4 KiB buffers stay live until DMA retirement.
  public func read(_ block: UInt64, into dst: UnsafeMutableRawBufferPointer) -> Bool {
    guard unsafe valid(.init(dst)) else { return false }
    defer { unsafe io.erase(cache.bytes) }
    guard operate(block, read: true) else { return false }
    unsafe dst.copyMemory(from: .init(cache.bytes))
    return true
  }
  // Invariant: the cipher object and disjoint pinned 4 KiB buffers stay live until DMA retirement.
  public func write(_ block: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    guard unsafe valid(bytes) else { return false }
    defer { unsafe io.erase(cache.bytes) }
    unsafe cache.bytes.copyMemory(from: bytes)
    return operate(block, read: false)
  }
  public func flush() -> Bool { io.flush() }
  // Invariant: the cipher object and disjoint pinned 4 KiB buffers stay live until DMA retirement.
  public func writeDurable(_ block: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    guard unsafe valid(bytes) else { return false }
    defer { unsafe io.erase(cache.bytes) }
    unsafe cache.bytes.copyMemory(from: bytes)
    return operate(block, read: false, durable: true)
  }
  @discardableResult public func discard(_ first: UInt64, count: UInt64) -> Bool {
    io.discard(first, count: count)
  }
}

/// TRFS media over controller inline encryption with a hardware-wrapped key.
/// The programmer runs once while the trusted mount is constructed and must
/// install `binding.keyObject` — already hardware-wrapped and nonexportable —
/// in the controller keyslot selected for this partition and epoch. TRFS never
/// possesses wrapped-key bytes, raw-key bytes or a keyslot primitive it can
/// hand to the driver.
///
/// The one pinned plaintext frame remains kernel-owned. It is mapped to the
/// controller only for one terminally retired transfer; user drivers receive
/// no CPU mapping, key, or authority over the pin. Software encryption above
/// remains mandatory unless the platform's inline-encryption contract proves
/// this isolation and hardware-wrapped-key use.
@safe
public struct TrfsInlineEncryptedMedia<IO: TrfsRetiredBlockIO>: TrfsMedia {
  private let io: IO, pin: SectorPin
  public let binding: TrfsVolumeCryptoBinding
  /// Number of sectors visible to TRFS after controller geometry binding.
  public var blocks: UInt64 { io.blocks }

  // Invariant: the cipher object and disjoint pinned 4 KiB buffers stay live until DMA retirement.
  @unsafe public init?(
    io: IO, plaintext pin: SectorPin, binding: TrfsVolumeCryptoBinding,
    programWrappedKey: (TrfsVolumeCryptoBinding) -> Bool
  ) {
    guard unsafe pin.bytes.count == 4096, binding.matches(io), programWrappedKey(binding)
    else { return nil }
    self.io = io
    self.pin = pin
    self.binding = binding
  }

  // Invariant: the cipher object and disjoint pinned 4 KiB buffers stay live until DMA retirement.
  private func valid(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard bytes.count == 4096, let a = bytes.baseAddress, let b = unsafe pin.bytes.baseAddress
    else { return false }
    let x = UInt(bitPattern: a), y = UInt(bitPattern: b)
    return (x > y ? x - y : y - x) >= 4096
  }

  // Invariant: the cipher object and disjoint pinned 4 KiB buffers stay live until DMA retirement.
  public func read(_ block: UInt64, into dst: UnsafeMutableRawBufferPointer) -> Bool {
    guard block < blocks, unsafe valid(.init(dst)) else { return false }
    unsafe io.erase(pin.bytes)
    defer { unsafe io.erase(pin.bytes) }
    guard io.transfer(block, physical: pin.physical, count: 4096, read: true) == 4096
    else { return false }
    unsafe dst.copyMemory(from: .init(pin.bytes))
    return true
  }

  // Invariant: the cipher object and disjoint pinned 4 KiB buffers stay live until DMA retirement.
  public func write(_ block: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    guard block < blocks, unsafe valid(bytes) else { return false }
    unsafe pin.bytes.copyMemory(from: bytes)
    defer { unsafe io.erase(pin.bytes) }
    return io.transfer(block, physical: pin.physical, count: 4096, read: false) == 4096
  }

  public func flush() -> Bool { io.flush() }

  // Invariant: the cipher object and disjoint pinned 4 KiB buffers stay live until DMA retirement.
  public func writeDurable(_ block: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    guard block < blocks, unsafe valid(bytes) else { return false }
    unsafe pin.bytes.copyMemory(from: bytes)
    defer { unsafe io.erase(pin.bytes) }
    return io.transferDurable(block, physical: pin.physical, count: 4096) == 4096
  }
  @discardableResult public func discard(_ first: UInt64, count: UInt64) -> Bool {
    io.discard(first, count: count)
  }
}
