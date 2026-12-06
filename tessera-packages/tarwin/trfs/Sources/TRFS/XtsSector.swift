/// Two little-endian halves of one AES input/output block.
public struct CipherBlock: Equatable {
  public let low: UInt64, high: UInt64
  public init(low: UInt64, high: UInt64) {
    self.low = low
    self.high = high
  }
  fileprivate func xor(_ b: Self) -> Self { Self(low: low ^ b.low, high: high ^ b.high) }
  fileprivate var nextTweak: Self {
    Self(low: (low << 1) ^ (0x87 & (0 &- (high >> 63))), high: (high << 1) | (low >> 63))
  }
}

/// Kernel-resolved, pinned key object with two distinct AES-256 schedules.
/// No key bytes, schedules or callable cipher capability enter a driver.
public protocol XtsCipher: ~Copyable {
  /// Identity of the nonexportable key object this schedule was expanded from.
  var keyObject: UInt64 { get }
  /// Encrypt one tweak block under the tweak schedule.
  mutating func encryptTweak(_ block: CipherBlock) -> CipherBlock?
  /// Transform one data block under the data schedule in the requested direction.
  mutating func data(_ block: CipherBlock, decrypt: Bool) -> CipherBlock?
  /// Transform one whole data unit of 16-byte blocks; `tweak` is the unit's
  /// number before encryption. The ranges are equal or disjoint. False
  /// leaves the destination unspecified. A cipher that works on many blocks
  /// at once implements this; the default takes one block at a time.
  mutating func unit(
    from source: UnsafeRawBufferPointer, to destination: UnsafeMutableRawBufferPointer,
    tweak: UInt64, decrypt: Bool
  ) -> Bool
}
extension XtsCipher where Self: ~Copyable {
  // Invariant: plaintext and ciphertext pins are disjoint, equal-length and live until DMA retirement.
  public mutating func unit(
    from src: UnsafeRawBufferPointer, to dst: UnsafeMutableRawBufferPointer,
    tweak number: UInt64, decrypt: Bool
  ) -> Bool {
    guard src.count == dst.count, src.count % 16 == 0,
      var tweak = encryptTweak(CipherBlock(low: number, high: 0))
    else { return false }
    var i = 0
    while i < src.count {
      let b = unsafe CipherBlock(
        low: UInt64(littleEndian: src.loadUnaligned(fromByteOffset: i, as: UInt64.self)),
        high: UInt64(littleEndian: src.loadUnaligned(fromByteOffset: i + 8, as: UInt64.self)))
      guard let transformed = data(b.xor(tweak), decrypt: decrypt) else { return false }
      let out = transformed.xor(tweak)
      unsafe dst.storeBytes(of: out.low.littleEndian, toByteOffset: i, as: UInt64.self)
      unsafe dst.storeBytes(of: out.high.littleEndian, toByteOffset: i + 8, as: UInt64.self)
      tweak = tweak.nextTweak
      i += 16
    }
    return true
  }
}

/// Allocator-verified contiguous physical range and its private CPU mapping.
@safe
public struct SectorPin {
  /// Contiguous physical address and private CPU mapping of the same span.
  public let physical: UInt64, bytes: UnsafeMutableRawBufferPointer
  // Invariant: plaintext and ciphertext pins are disjoint, equal-length and live until DMA retirement.
  @unsafe public init?(physical: UInt64, bytes: UnsafeMutableRawBufferPointer) {
    guard unsafe bytes.baseAddress != nil, bytes.count >= 16, bytes.count <= 16 * 1024 * 1024,
      bytes.count % 16 == 0,
      physical <= UInt64.max - UInt64(bytes.count - 1)
    else { return nil }
    self.physical = physical
    unsafe self.bytes = bytes
  }
}
/// Terminal state of one sector-sized encrypted transfer.
///
/// `waiting` means DMA revocation is not yet complete, so both pins remain
/// device-reachable and must not be touched. `failed` is terminal failure,
/// never permission to inspect plaintext or retry the same command as success.
public enum SectorResult: Equatable { case waiting, completed, failed, inactive }

/// A one-shot transfer. Pin the key, cache and ciphertext storage through
/// finish, exclude clients from the cache and serialize callbacks. Only the
/// exact staging range is ever granted to the device. `issue` may report
/// false only if *no* device access occurred or remains possible.
public struct XtsSector: ~Copyable {
  private let unit: EncryptedUnit, cache: SectorPin, stage: SectorPin
  private enum Phase { case fresh, reading, writing, finished }
  private var phase: Phase = .fresh
  private var completion: Bool?
  // Invariant: plaintext and ciphertext pins are disjoint, equal-length and live until DMA retirement.
  /// Construct a transfer only when plaintext and ciphertext pins are disjoint.
  public init?(unit: EncryptedUnit, cache: SectorPin, staging: SectorPin) {
    func separate(_ a: UInt64, _ b: UInt64, _ n: Int) -> Bool {
      (a > b ? a - b : b - a) >= UInt64(n)
    }
    // Invariant: plaintext and ciphertext pins are disjoint, equal-length and live until DMA retirement.
    guard unit.keyObject != 0, unsafe cache.bytes.count == staging.bytes.count,
      unsafe separate(cache.physical, staging.physical, cache.bytes.count),
      unsafe separate(
        UInt64(UInt(bitPattern: cache.bytes.baseAddress)),
        UInt64(UInt(bitPattern: staging.bytes.baseAddress)), cache.bytes.count)
    else { return nil }
    self.unit = unit
    self.cache = cache
    stage = staging
  }
  // Invariant: plaintext and ciphertext pins are disjoint, equal-length and live until DMA retirement.
  private func transform<C: XtsCipher & ~Copyable>(decrypt: Bool, cipher: inout C) -> Bool {
    guard cipher.keyObject == unit.keyObject else { return false }
    return unsafe cipher.unit(
      from: UnsafeRawBufferPointer((decrypt ? stage : cache).bytes),
      to: (decrypt ? cache : stage).bytes, tweak: unit.tweak, decrypt: decrypt)
  }
  // Invariant: plaintext and ciphertext pins are disjoint, equal-length and live until DMA retirement.
  /// Start the one transfer, encrypting plaintext before any device issue.
  ///
  /// The `issue` callback may return false only when no device access occurred
  /// or can remain possible. Once it returns true the completion is owned by
  /// `finish` and must not be substituted or retried as a success.
  public mutating func begin<C: XtsCipher & ~Copyable>(
    read: Bool, cipher: inout C,
    erase: (UnsafeMutableRawBufferPointer) -> Void, issue: (UInt64, UInt64, Int, Bool) -> Bool
  ) -> Bool {
    guard phase == .fresh else { return false }
    phase = .finished
    guard cipher.keyObject == unit.keyObject else {
      unsafe erase(stage.bytes)
      if read { unsafe erase(cache.bytes) }
      return false
    }
    if read {
      unsafe erase(stage.bytes)
    } else if !transform(decrypt: false, cipher: &cipher) {
      unsafe erase(stage.bytes)
      return false
    }
    guard unsafe issue(unit.block, stage.physical, stage.bytes.count, read) else {
      if read { unsafe erase(cache.bytes) }
      unsafe erase(stage.bytes)
      return false
    }
    phase = read ? .reading : .writing
    return true
  }
  /// The first completion is terminal; nil reports an I/O error. Drain
  /// must synchronously revoke DMA and perform required cache maintenance,
  /// including on device loss. False retains both pins without touching them.
  // Invariant: plaintext and ciphertext pins are disjoint, equal-length and live until DMA retirement.
  public mutating func finish<C: XtsCipher & ~Copyable>(
    transferred: Int?, cipher: inout C,
    drain: () -> Bool, erase: (UnsafeMutableRawBufferPointer) -> Void
  ) -> SectorResult {
    guard phase == .reading || phase == .writing else { return .inactive }
    if completion == nil { completion = unsafe transferred == stage.bytes.count }
    guard drain() else { return .waiting }
    var ok = completion == true
    if phase == .reading {
      ok = ok && transform(decrypt: true, cipher: &cipher)
      if !ok { unsafe erase(cache.bytes) }
    }
    unsafe erase(stage.bytes)
    phase = .finished
    return ok ? .completed : .failed
  }
}
