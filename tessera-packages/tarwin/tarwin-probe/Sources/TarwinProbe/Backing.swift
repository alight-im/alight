/// Exact fixed-storage requirement for one probe-map kernel object. Object
/// creation, attachment accounting and the backing owners all use this one
/// calculation so a shape cannot have three different byte extents at those
/// boundaries. `cpus` is the machine CPU count; only per-CPU arrays use it.
public struct ProbeMapBackingPlan: Equatable, Sendable {
  public let shape: ProbeMapShape
  public let cpus: UInt64
  public let copies: UInt64
  public let entries: UInt64
  public let bytes: UInt64

  public init?(shape: ProbeMapShape, cpus: UInt64, byteQuota: UInt64) {
    guard cpus != 0 && cpus <= 4096, validMap(shape, cpus, byteQuota) else { return nil }
    let copies = shape.kind == .perCpu ? cpus : UInt64(1)
    // validMap's division form proves copies * capacity * elementSize <=
    // byteQuota without evaluating that product first. capacity is at most
    // 2^24 and copies at most 2^12, so the entry count itself cannot wrap.
    let entries = copies * shape.capacity
    self.shape = shape
    self.cpus = cpus
    self.copies = copies
    self.entries = entries
    self.bytes = entries * shape.elementSize
  }
}

/// Calculate the exact pinned backing extent before the object allocator or
/// owner is invoked. Creation performs no allocation or clearing callback when
/// the declared shape, CPU count or aggregate quota is invalid.
public func planProbeMapBacking(
  _ shape: ProbeMapShape, cpus: UInt64, byteQuota: UInt64
) -> ProbeMapBackingPlan? {
  return ProbeMapBackingPlan(shape: shape, cpus: cpus, byteQuota: byteQuota)
}
