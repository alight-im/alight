import TarwinProbe
import TarwinSecurity

/// One checked boot-memory layout for live probe train trust.
///
/// The verifier's production trust source needs more than the two revocation
/// wire copies: it also needs two validated-list slots, immutable device
/// public-key halves and the exact device-signer certificate serial. Handing
/// those regions to composition as independent allocations lets a kernel
/// truncate a wire copy, place typed list storage over bytes the directory
/// later copies, or trust key memory that overlaps revocation evidence. This
/// layout computes all of the backing in one pinned extent. It owns no
/// memory; the caller pins the extent and the directory object location for
/// the kernel's life.
@safe
public struct ProbeTrainRevocationStorageLayout: Sendable {
  /// Capacity in bytes of each of the two canonical revocation-wire copies.
  public let capacity: Int
  /// Exact bytes of the device-signer certificate serial, in the canonical
  /// one-through-twenty-byte range admitted by train revocation evidence.
  public let serialBytes: Int
  /// Page-rounded bytes the boot composition must pin for this layout.
  public let totalBytes: Int

  public let firstWireOffset: Int
  public let secondWireOffset: Int
  public let listSlotsOffset: Int
  public let ed25519KeyOffset: Int
  public let mldsa65KeyOffset: Int
  public let deviceSerialOffset: Int

  private static func aligned(_ value: UInt64, to alignment: UInt64) -> UInt64? {
    guard alignment != 0, alignment & (alignment - 1) == 0,
      value <= UInt64.max - (alignment - 1)
    else { return nil }
    return (value + alignment - 1) & ~(alignment - 1)
  }

  private static func section(
    at offset: inout UInt64, bytes: UInt64, alignment: UInt64
  ) -> (offset: UInt64, bytes: UInt64)? {
    guard bytes != 0, let start = aligned(offset, to: alignment),
      start <= UInt64.max - bytes
    else { return nil }
    offset = start + bytes
    return (start, bytes)
  }

  private static func typedSection<Element>(
    at offset: inout UInt64, count: Int, of type: Element.Type
  ) -> (offset: UInt64, bytes: UInt64)? {
    guard count > 0 else { return nil }
    let stride = UInt64(MemoryLayout<Element>.stride)
    let (bytes, overflow) = UInt64(count).multipliedReportingOverflow(by: stride)
    guard !overflow else { return nil }
    return section(
      at: &offset, bytes: bytes, alignment: UInt64(MemoryLayout<Element>.alignment))
  }

  /// Compute the layout, or nil when a capacity or serial length is outside
  /// the trust contract or machine-memory arithmetic overflows. Both wire
  /// copies have exactly `capacity` bytes. The total is page-rounded so the
  /// extent can come directly from boot page allocation; padding remains
  /// layout-owned rather than reusable boot memory.
  public init?(capacity: Int, serialBytes: Int) {
    guard capacity > 0, (1...20).contains(serialBytes) else { return nil }
    var at: UInt64 = 0
    guard let first = Self.section(at: &at, bytes: UInt64(capacity), alignment: 8),
      let second = Self.section(at: &at, bytes: UInt64(capacity), alignment: 8),
      let lists = Self.typedSection(
        at: &at, count: 2, of: ProbeTrainRevocationListSlot.self),
      let ed25519 = Self.section(at: &at, bytes: 32, alignment: 8),
      let mldsa65 = Self.section(at: &at, bytes: 1952, alignment: 8),
      let serial = Self.section(at: &at, bytes: UInt64(serialBytes), alignment: 1),
      let total = Self.aligned(at, to: 4096), total <= UInt64(Int.max),
      first.offset <= UInt64(Int.max), second.offset <= UInt64(Int.max),
      lists.offset <= UInt64(Int.max), ed25519.offset <= UInt64(Int.max),
      mldsa65.offset <= UInt64(Int.max), serial.offset <= UInt64(Int.max)
    else { return nil }

    self.capacity = capacity
    self.serialBytes = serialBytes
    self.totalBytes = Int(total)
    firstWireOffset = Int(first.offset)
    secondWireOffset = Int(second.offset)
    listSlotsOffset = Int(lists.offset)
    ed25519KeyOffset = Int(ed25519.offset)
    mldsa65KeyOffset = Int(mldsa65.offset)
    deviceSerialOffset = Int(serial.offset)
  }

  /// Whether `storage` is aligned for every typed or word-backed region and
  /// at least as large as this layout. Boot page alignment satisfies the
  /// rule, as does any larger alignment.
  public func valid(storage: UnsafeMutableRawBufferPointer) -> Bool {
    guard let base = storage.baseAddress else { return false }
    let alignment = max(8, MemoryLayout<ProbeTrainRevocationListSlot>.alignment)
    return UInt(bitPattern: base) % UInt(alignment) == 0 && storage.count >= totalBytes
  }

  private func raw(
    storage: UnsafeMutableRawBufferPointer, offset: Int, bytes: Int, alignment: Int
  ) -> UnsafeMutableRawBufferPointer? {
    guard unsafe valid(storage: storage), let base = storage.baseAddress else { return nil }
    let address = unsafe base.advanced(by: offset)
    guard UInt(bitPattern: address) % UInt(alignment) == 0 else { return nil }
    return unsafe UnsafeMutableRawBufferPointer(start: address, count: bytes)
  }

  /// The first canonical revocation-wire copy memory, exactly `capacity`
  /// bytes. Until the first update installs it is uninitialized and the
  /// directory remains fail-closed.
  public func firstWire(in storage: UnsafeMutableRawBufferPointer)
    -> UnsafeMutableRawBufferPointer?
  {
    unsafe raw(storage: storage, offset: firstWireOffset, bytes: capacity, alignment: 8)
  }

  /// The second canonical revocation-wire copy memory, exactly `capacity`
  /// bytes and disjoint from the first by construction.
  public func secondWire(in storage: UnsafeMutableRawBufferPointer)
    -> UnsafeMutableRawBufferPointer?
  {
    unsafe raw(storage: storage, offset: secondWireOffset, bytes: capacity, alignment: 8)
  }

  /// The two validated-list slots. `install` initializes them before the
  /// directory is constructed; callers must not use them as independent
  /// object storage afterwards.
  public func listSlots(in storage: UnsafeMutableRawBufferPointer)
    -> UnsafeMutableBufferPointer<ProbeTrainRevocationListSlot>?
  {
    guard unsafe valid(storage: storage), let base = storage.baseAddress else { return nil }
    let address = unsafe base.advanced(by: listSlotsOffset)
    guard UInt(bitPattern: address) % UInt(MemoryLayout<ProbeTrainRevocationListSlot>.alignment) == 0
    else { return nil }
    let start = unsafe address.assumingMemoryBound(to: ProbeTrainRevocationListSlot.self)
    return unsafe UnsafeMutableBufferPointer(start: start, count: 2)
  }

  /// The pinned immutable Ed25519 public-key half. Boot copies exactly 32
  /// bytes here, normally through `copyProbeDeviceVerificationKeys`.
  public func ed25519Key(in storage: UnsafeMutableRawBufferPointer)
    -> UnsafeMutableRawBufferPointer?
  {
    unsafe raw(storage: storage, offset: ed25519KeyOffset, bytes: 32, alignment: 8)
  }

  /// The pinned immutable ML-DSA-65 public-key half. Boot copies exactly
  /// 1,952 bytes here, normally through `copyProbeDeviceVerificationKeys`.
  public func mldsa65Key(in storage: UnsafeMutableRawBufferPointer)
    -> UnsafeMutableRawBufferPointer?
  {
    unsafe raw(storage: storage, offset: mldsa65KeyOffset, bytes: 1952, alignment: 8)
  }

  /// The pinned device-signer certificate serial, exactly `serialBytes`.
  public func deviceSerial(in storage: UnsafeMutableRawBufferPointer)
    -> UnsafeMutableRawBufferPointer?
  {
    unsafe raw(storage: storage, offset: deviceSerialOffset, bytes: serialBytes, alignment: 1)
  }

  /// Copy the device-signer serial into its pinned boot memory. The input
  /// length must be exact and disjoint from the destination; false writes
  /// nothing. Keys are intentionally not copied by this method because their
  /// canonical boundary is the erasing keyring extraction operation.
  @discardableResult
  public func installDeviceSerial(
    in storage: UnsafeMutableRawBufferPointer, serial: UnsafeRawBufferPointer
  ) -> Bool {
    guard serial.count == serialBytes,
      let destination = unsafe deviceSerial(in: storage),
      unsafe !probeTrainRangesOverlap(serial, UnsafeRawBufferPointer(destination))
    else { return false }
    unsafe destination.copyMemory(from: serial)
    return true
  }

  /// Construct the production trust source over this layout's pinned key,
  /// serial and directory memory. Nil means the backing extent is invalid or
  /// the identity lengths no longer satisfy the trust contract; no fallback
  /// or partially trusted source is produced.
  public func trust(
    in storage: UnsafeMutableRawBufferPointer,
    directory: UnsafePointer<ProbeTrainRevocationDirectory>,
    thisDevice: Bool
  ) -> ProbeTrainVerificationTrust? {
    guard let ed25519 = unsafe ed25519Key(in: storage),
      let mldsa65 = unsafe mldsa65Key(in: storage),
      let serial = unsafe deviceSerial(in: storage)
    else { return nil }
    return unsafe ProbeTrainVerificationTrust(
      ed25519Key: UnsafeRawBufferPointer(ed25519),
      mldsa65Key: UnsafeRawBufferPointer(mldsa65),
      deviceKeySerial: UnsafeRawBufferPointer(serial),
      thisDevice: thisDevice,
      directory: directory)
  }

  private static func rangesDisjoint(
    _ first: UInt, _ firstBytes: Int, _ second: UInt, _ secondBytes: Int
  ) -> Bool {
    guard firstBytes > 0, secondBytes > 0,
      first <= UInt.max - UInt(firstBytes), second <= UInt.max - UInt(secondBytes)
    else { return false }
    return first + UInt(firstBytes) <= second || second + UInt(secondBytes) <= first
  }

  private func directoryLocationValid(
    storage: UnsafeMutableRawBufferPointer,
    directory: UnsafeMutablePointer<ProbeTrainRevocationDirectory>
  ) -> Bool {
    guard let base = storage.baseAddress else { return false }
    let storageStart = UInt(bitPattern: base)
    let directoryStart = UInt(bitPattern: directory)
    guard directoryStart % UInt(MemoryLayout<ProbeTrainRevocationDirectory>.alignment) == 0
    else { return false }
    return Self.rangesDisjoint(
      storageStart, storage.count, directoryStart,
      MemoryLayout<ProbeTrainRevocationDirectory>.size)
  }

  /// Initialize one live revocation directory over this layout. `directory`
  /// must be aligned, disjoint from every backing byte, uninitialized object
  /// storage pinned for the kernel's life. False initializes no directory
  /// object. The identity regions are zeroed even on success so a boot that
  /// fails before key extraction cannot mistake uninitialized memory for a
  /// trusted public key or serial.
  // Invariant: The caller's pin and initialization promises, taken once.
  @_semantics("tarwin.context.any")
  public func install(
    storage: UnsafeMutableRawBufferPointer,
    directoryAt directoryStorage: UnsafeMutablePointer<ProbeTrainRevocationDirectory>
  ) -> UnsafeMutablePointer<ProbeTrainRevocationDirectory>? {
    guard unsafe valid(storage: storage),
      unsafe directoryLocationValid(storage: storage, directory: directoryStorage),
      let first = unsafe firstWire(in: storage),
      let second = unsafe secondWire(in: storage),
      let lists = unsafe listSlots(in: storage),
      let ed25519 = unsafe ed25519Key(in: storage),
      let mldsa65 = unsafe mldsa65Key(in: storage),
      let serial = unsafe deviceSerial(in: storage)
    else { return nil }
    unsafe ed25519.initializeMemory(as: UInt8.self, repeating: 0)
    unsafe mldsa65.initializeMemory(as: UInt8.self, repeating: 0)
    unsafe serial.initializeMemory(as: UInt8.self, repeating: 0)
    unsafe lists.initializeElement(at: 0, to: ProbeTrainRevocationListSlot())
    unsafe lists.initializeElement(at: 1, to: ProbeTrainRevocationListSlot())
    guard let directory = unsafe ProbeTrainRevocationDirectory(
      first: first, second: second, listStorage: lists)
    else { return nil }
    unsafe directoryStorage.initialize(to: directory)
    return unsafe directoryStorage
  }
}
