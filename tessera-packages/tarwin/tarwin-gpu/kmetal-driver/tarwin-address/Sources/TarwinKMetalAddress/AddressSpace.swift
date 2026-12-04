import TarwinKMetal
import LibTesseraNative
import LibTesseraTarwin

/// One driver-managed GPU address space of a client process on Tarwin
/// (Tarwin.md sections 13.9 and 22.1 rule 3; Ember.md sections 8 and 29.3).
///
/// Where the space sits is the kernel's draw, not the driver's or the
/// client's: making one asks `DeviceSlot.reserveAddresses` for a range of
/// the client's GPU region, which shares no address with another GPU address
/// space of that process. What sits where inside it is the driver's:
/// `allocate` gives each KMetal allocation its GPU address from the
/// driver's allocator over the reserved range.
///
/// The range goes back to the kernel with `release`, which the driver calls
/// once every allocation is freed, that is once the device holds no
/// translation in the range. A space that is dropped without it keeps its
/// reservation until the kernel ends it with the driver's device slot or the
/// client's exit.
public struct KMetalTarwinAddressSpace<G: NativeGate>: ~Copyable {
  public var tessera: LibTessera<G>
  public let slot: Handle
  /// The client's `Process` handle as DeviceKit gave it to the driver; it
  /// names the client and carries no authority over it.
  public let client: Handle
  private var allocator: KMetalAddressAllocator
  public private(set) var released = false

  /// Reserve `bytes` of the `client`'s GPU region for a space of the device
  /// behind `slot`. `bytes` is a nonzero multiple of `granuleBytes`, the
  /// power-of-two unit of every address and size in the space (a multiple
  /// of the kernel's own granule, or the kernel refuses). `Busy` when the
  /// kernel's generator has no word ready: ask again.
  public init(
    tessera: LibTessera<G>, slot: Handle, client: Handle, bytes: UInt64, granuleBytes: UInt64,
    slots: UnsafeMutableBufferPointer<KMetalAddressSlot>
  ) throws(TesseraError) {
    // Whether an allocator can stand over such a range is decided before
    // the kernel is asked for one.
    guard
      KMetalAddressAllocator.accepts(bytes: bytes, granuleBytes: granuleBytes, slots: slots)
    else { throw TesseraError(.invalidArgument) }
    var tessera = tessera
    let base = try tessera.deviceSlotReserveAddresses(slot, client: client, length: bytes)
    guard
      let allocator = KMetalAddressAllocator(
        base: base, bytes: bytes, granuleBytes: granuleBytes, slots: slots)
    else {
      // The kernel answered a base the space cannot stand on: nothing is
      // kept.
      try? tessera.deviceSlotReleaseAddresses(slot, client: client, base: base)
      throw TesseraError(.invalidArgument)
    }
    self.tessera = tessera
    self.slot = slot
    self.client = client
    self.allocator = allocator
  }

  public var base: UInt64 { allocator.base }
  public var bytes: UInt64 { allocator.bytes }
  public var granuleBytes: UInt64 { allocator.granuleBytes }
  /// Live allocations.
  public var count: Int { allocator.count }

  /// The GPU address of a new allocation of `bytes`; nil when the space is
  /// released, the size is zero or no free range holds it.
  public mutating func allocate(bytes: UInt64) -> UInt64? {
    released ? nil : allocator.allocate(bytes: bytes)
  }

  /// Run `body` over the driver's allocator of the space. It is how a table
  /// of the contract's core places its objects here: a `KMetalBufferTable`
  /// takes each buffer's GPU address from it and gives it back when the
  /// buffer's translation is gone. nil, without running `body`, once the
  /// space is released.
  public mutating func withAllocator<R>(
    _ body: (inout KMetalAddressAllocator) -> R
  ) -> R? {
    released ? nil : body(&allocator)
  }

  /// The size of the allocation that begins at `address`.
  public func bytes(at address: UInt64) -> UInt64? { allocator.bytes(at: address) }

  /// The base of the live allocation that holds all of
  /// `address ..< address + bytes`; nil when none does.
  public func allocation(holding address: UInt64, bytes: UInt64) -> UInt64? {
    allocator.allocation(holding: address, bytes: bytes)
  }

  /// End the allocation at `address` once the device and its IOMMU hold no
  /// translation of it (`invalidated`); false while they may.
  public mutating func free(_ address: UInt64, invalidated: () -> Bool) -> Bool {
    allocator.free(address, invalidated: invalidated)
  }

  /// Give the range back to the kernel. Refused with `Busy` while an
  /// allocation is live; a kernel refusal leaves the space as it was, to be
  /// released again. A released space allocates nothing.
  public mutating func release() throws(TesseraError) {
    guard !released else { return }
    guard allocator.isEmpty else { throw TesseraError(.busy) }
    try tessera.deviceSlotReleaseAddresses(slot, client: client, base: allocator.base)
    released = true
  }
}
