/// Fixed-capacity array and per-CPU-array probe-map backing. The storage is
/// supplied and pinned by the kernel object owner; probe code never receives
/// or constructs a raw pointer to it. Element zeroing happens before the map
/// can be exposed to a probe.
public struct ProbeElementMap: ~Copyable {
  public let shape: ProbeMapShape
  public let cpus: UInt64
  private let slots: UnsafeMutableRawBufferPointer

  public init?(shape: ProbeMapShape, cpus: UInt64, byteQuota: UInt64, slots: UnsafeMutableRawBufferPointer) {
    guard let plan = ProbeMapBackingPlan(shape: shape, cpus: cpus, byteQuota: byteQuota),
      shape.kind == .arrayMap || shape.kind == .perCpu, slots.baseAddress != nil,
      UInt64(slots.count) == plan.bytes
    else { return nil }
    self.shape = shape
    self.cpus = cpus
    self.slots = slots
    for index in slots.indices { slots[index] = 0 }
  }

  private func byteOffset(
    hook: ProbeHook, cpu: UInt64, index: UInt64, elementOffset: UInt64, width: UInt64,
    writing: Bool
  ) -> UInt64? {
    guard effectAllowed(hook, writing ? .mapAccess : .mapRead), width != 0,
      elementOffset < shape.elementSize, width <= shape.elementSize - elementOffset
    else { return nil }
    let base = mapOffset(shape, cpu, cpus, index, 0xffff_ffff_ffff_ffff)
    guard base != 0xffff_ffff_ffff_ffff, base < UInt64(slots.count),
      elementOffset <= UInt64(slots.count) - base,
      width <= UInt64(slots.count) - base - elementOffset
    else { return nil }
    return base + elementOffset
  }

  /// Copy bytes out of one element. `write` receives a zero-based output
  /// index, never the map address. No byte is emitted unless the whole range
  /// is inside the element and the hook allows map access.
  public func load(
    hook: ProbeHook, cpu: UInt64, index: UInt64, elementOffset: UInt64, width: UInt64,
    write: (UInt64, UInt8) -> Void
  ) -> Bool {
    guard let start = byteOffset(
      hook: hook, cpu: cpu, index: index, elementOffset: elementOffset, width: width,
      writing: false)
    else { return false }
    var offset: UInt64 = 0
    while offset < width {
      write(offset, slots[Int(start + offset)])
      offset += 1
    }
    return true
  }

  /// Copy bytes into one element after validating the complete range. Input
  /// bytes are read only after validation, so a malformed access cannot become
  /// a partial map mutation or a callback side effect.
  public mutating func store(
    hook: ProbeHook, cpu: UInt64, index: UInt64, elementOffset: UInt64, width: UInt64,
    read: (UInt64) -> UInt8
  ) -> Bool {
    guard let start = byteOffset(
      hook: hook, cpu: cpu, index: index, elementOffset: elementOffset, width: width,
      writing: true)
    else { return false }
    var offset: UInt64 = 0
    while offset < width {
      slots[Int(start + offset)] = read(offset)
      offset += 1
    }
    return true
  }
}
