import Synchronization

/// The client half of a granted `tessera.tvgpu` doorbell page: one aligned
/// 32-bit store at offset zero (MosaicDisplay, "Doorbell page").
///
/// The value is part of no protocol; zero is stored because the contract
/// ignores it. The store is release-ordered so a command slot that was
/// release-published to its ring cannot become visible after the edge that
/// tells the device to look. This type deliberately does not read the page,
/// probe it, cache-coerce it or remember an edge count: on a conforming
/// mapping every access is the device's trap, and any read would fault.
///
/// Construction validates only the local facts a client can know without a
/// load: the pointer exists and is aligned for the word. The driver service
/// owns the mapping's lifetime, page size, device epoch and uncached/NX
/// enforcement. The value is move-only so that ownership cannot be copied
/// into a second serialized submitter, and must be destroyed before the page
/// is unmapped.
public struct TvGpuDoorbellStore: ~Copyable, TvGpuDoorbellHook {
  private let edge: UnsafeMutablePointer<Atomic<UInt32>>

  public init?(page: UnsafeMutableRawPointer) {
    guard MemoryLayout<Atomic<UInt32>>.size == 4,
      MemoryLayout<Atomic<UInt32>>.alignment <= 4,
      UInt(bitPattern: page) % 4 == 0
    else { return nil }
    edge = page.assumingMemoryBound(to: Atomic<UInt32>.self)
  }

  public mutating func ring() {
    edge.pointee.store(0, ordering: .releasing)
  }
}
