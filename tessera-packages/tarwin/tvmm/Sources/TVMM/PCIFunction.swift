// One serialized function per sandboxed VM. The backend retains ring pins until
// reset and must quiesce DMA before returning from a bus-master disable.
public protocol VirtioPCIBackend: AnyObject {
  var ram: GuestAperture { get }
  func pin(queue: Int, layout: SplitQueueLayout) -> Bool
  /// Reset one queue's device-side available/used ownership without touching
  /// the rest of the device. The transport calls this only after
  /// VIRTIO_F_RING_RESET negotiation. False leaves the whole queue unchanged.
  func resetQueue(queue: Int) -> Bool
  func reset() -> Bool
  func setBusMaster(_ enabled: Bool) -> Bool
  func kick(queue: Int, layout: SplitQueueLayout) -> Bool
  func readConfig(offset: Int, width: Int) -> UInt64?
  func writeConfig(offset: Int, width: Int, value: UInt64) -> Bool
  func inject(message: UInt64, data: UInt32) -> Bool
  func setINTx(asserted: Bool)
  /// Read bytes from a shared-memory region. The returned integer is the
  /// little-endian CPU-memory value of exactly `width` bytes. A nil answer is
  /// a device error, never permission to reuse stale backing memory.
  func readSharedMemory(region: Int, offset: UInt64, width: Int) -> UInt64?
  /// Write the low little-endian `width` bytes of `value` to a shared-memory
  /// region. False means no partial write was committed.
  func writeSharedMemory(region: Int, offset: UInt64, width: Int, value: UInt64) -> Bool
  /// Where the guest now has a shared-memory region: its guest-physical
  /// address while the function decodes memory and the region's BAR is
  /// placed, nil while it has no place. Told on every change, so that a
  /// machine which maps the region's memory straight into the guest can
  /// follow it; accesses that still arrive here are served as before.
  func sharedMemoryPlaced(region: Int, at address: UInt64?)
  /// Whether the device can honor the exact requested feature set with all
  /// of its virtio-defined dependencies. Checked before FEATURES_OK is
  /// accepted; false refuses the negotiation without changing the transport.
  func validateFeatures(_ requested: UInt64) -> Bool
  /// Called after the common transport write completes, outside PCICommon's
  /// mutating access. Backends that gate optional virtqueues on negotiated
  /// features snapshot them here rather than reentering `common` during pin.
  func transportStateDidChange()
  /// The device model's own stopped state (its queues' positions and
  /// whatever else a guest could observe), or nil when the model cannot be
  /// snapshotted. Called with every vCPU stopped and no request in flight.
  func stoppedState() -> [UInt8]?
  /// Install such a state into a model no guest has touched, pinning the
  /// queues `queues` has enabled. False leaves the model as `reset` does.
  func restoreStoppedState(_ bytes: [UInt8], queues: [SplitQueueLayout]) -> Bool
}

extension VirtioPCIBackend {
  public func readSharedMemory(region: Int, offset: UInt64, width: Int) -> UInt64? { nil }
  public func sharedMemoryPlaced(region: Int, at address: UInt64?) {}
  public func writeSharedMemory(region: Int, offset: UInt64, width: Int, value: UInt64) -> Bool {
    false
  }
  public func validateFeatures(_ requested: UInt64) -> Bool { true }
  public func resetQueue(queue: Int) -> Bool { false }
  public func transportStateDidChange() {}
  public func stoppedState() -> [UInt8]? { nil }
  public func restoreStoppedState(_ bytes: [UInt8], queues: [SplitQueueLayout]) -> Bool { false }
}

/// One virtio shared-memory region published by a PCI shared-memory capability.
/// The machine places regions in BAR zero after the transport registers, or,
/// for a region with `window`, in a BAR of their own: BAR two, a 64-bit
/// prefetchable one the machine's bridge decodes in its window above 4 GiB.
/// A window region starts on a 2 MiB boundary of guest memory when it is that
/// long, and nothing else is in its BAR: a guest that takes the region as
/// memory of its own (Linux does, for a file system's DAX window) needs both,
/// since the transport's driver holds all of BAR zero. Only region identity,
/// length and form are device inputs; placement is owned here so a backend
/// cannot overlap the control registers or another region.
public struct VirtioSharedMemoryRegion: Equatable, Sendable {
  public let id: Int
  public let length: UInt64
  public let window: Bool

  public init?(id: Int, length: UInt64, window: Bool = false) {
    guard (0...255).contains(id), length != 0 else { return nil }
    self.id = id
    self.length = length
    self.window = window
  }
}

private struct PlacedSharedMemoryRegion {
  let id: Int
  let offset: UInt64
  let length: UInt64
  var window = false
}

private func mask(_ width: Int) -> UInt64 { .max >> (64 - width * 8) }

public final class VirtioPCIFunction {
  public private(set) var common: PCICommon
  let barSize: UInt32
  private(set) var base: UInt32 = 0
  private var command: UInt16 = 0
  var decodes: Bool { command & 2 != 0 }
  /// Whether the PCI command register's bus-master bit is set. Device model
  /// stopped state carries the host-facing half of the same fact; restore
  /// checks the two copies agree rather than accepting a driver-unreachable
  /// combination from input.
  var master: Bool { command & 4 != 0 }
  private var isr: UInt8 = 0
  private var config = [UInt8](repeating: 0, count: 256)
  private var msix: GuestMSIX
  private let backend: any VirtioPCIBackend
  private let configLength, notifyLength, table, pending: Int
  private let sharedMemory: [PlacedSharedMemoryRegion]
  /// The regions of BAR two, and the BAR's size (zero: the function has no
  /// such BAR) and guest address.
  private let windowMemory: [PlacedSharedMemoryRegion]
  let windowSize: UInt64
  private(set) var windowBase: UInt64 = 0
  /// Where each region was last said to be.
  private var told: [Int: UInt64] = [:]

  public init?(
    device: UInt16, classCode: UInt32, features: UInt64, queues: [UInt16],
    vectors: UInt16, configLength: Int, backend: any VirtioPCIBackend,
    sharedMemory requestedSharedMemory: [VirtioSharedMemoryRegion] = []
  ) {
    guard (1...63).contains(device), classCode <= 0xffffff, (0...3840).contains(configLength),
      let common = PCICommon(features: features, sizes: queues, vectors: vectors),
      let msix = GuestMSIX(count: Int(vectors))
    else { return nil }
    self.common = common
    self.msix = msix
    self.backend = backend
    self.configLength = configLength
    notifyLength = queues.count * 4
    table = (4096 + notifyLength + 4095) & ~4095
    pending = table + msix.count * 16

    var seenRegions = Set<Int>()
    var placed: [PlacedSharedMemoryRegion] = []
    var cursor = UInt64(pending + (msix.count + 63) / 64 * 8)
    var inWindow: [PlacedSharedMemoryRegion] = []
    var windowCursor: UInt64 = 0
    for region in requestedSharedMemory {
      guard seenRegions.insert(region.id).inserted else { return nil }
      if region.window {
        let boundary: UInt64 = region.length >= 2 << 20 ? 2 << 20 : 4096
        guard region.length <= 1 << 46, windowCursor <= 1 << 46 else { return nil }
        windowCursor = (windowCursor + boundary - 1) & ~(boundary - 1)
        inWindow.append(
          PlacedSharedMemoryRegion(
            id: region.id, offset: windowCursor, length: region.length, window: true))
        windowCursor += region.length
        continue
      }
      cursor = (cursor + 4095) & ~4095
      guard region.length <= UInt64(UInt32.max),
        cursor <= UInt64(UInt32.max) - region.length + 1
      else { return nil }
      placed.append(PlacedSharedMemoryRegion(id: region.id, offset: cursor, length: region.length))
      cursor += region.length
    }
    sharedMemory = placed
    windowMemory = inWindow
    var windowBar: UInt64 = 0
    if !inWindow.isEmpty {
      windowBar = 4096
      while windowBar < windowCursor { windowBar *= 2 }
    }
    windowSize = windowBar
    var size: UInt64 = 4096
    while size < cursor {
      guard size <= UInt64(UInt32.max) / 2 else { return nil }
      size *= 2
    }
    barSize = UInt32(size)
    let id = UInt32(0x1040) + UInt32(device)
    put(0, 4, id << 16 | 0x1af4)
    put(6, 2, 16)  // capabilities list
    put(8, 4, classCode << 8 | 1)
    put(0x2c, 4, id << 16 | 0x1af4)
    config[0x34] = 0x40
    config[0x3d] = 1
    capability(0x40, next: 0x50, kind: 1, offset: 0, length: 64)
    capability(0x50, next: 0x64, kind: 2, offset: 4096, length: notifyLength)
    put(0x60, 4, 4)
    capability(0x64, next: configLength > 0 ? 0x74 : 0x84, kind: 3, offset: 64, length: 1)
    if configLength > 0 { capability(0x74, next: 0x84, kind: 4, offset: 256, length: configLength) }
    capability(0x84, next: 0x98, kind: 5, offset: 0, length: 0)
    put(0x98, 4, UInt32(msix.count - 1) << 16 | 0xa411)
    put(0x9c, 4, UInt32(table))
    put(0xa0, 4, UInt32(pending))
    put(0xa4, 4, 0x0080_0005)  // 64-bit, single-message MSI
    if windowBar != 0 { put(0x18, 4, 0xc) }  // memory, 64-bit, prefetchable
    let published = placed + inWindow
    if !published.isEmpty {
      // The MSI capability is the end of the usual list. Shared-memory caps
      // are virtio capabilities too, so append them after it rather than
      // moving the architectural MSI/MSI-X layout used by existing machines.
      var capabilityAt = 0xb4
      guard capabilityAt + published.count * 24 <= 256 else { return nil }
      config[0xa5] = UInt8(capabilityAt)
      for (index, region) in published.enumerated() {
        let next = index + 1 == published.count ? 0 : capabilityAt + 24
        sharedCapability(capabilityAt, next: UInt8(next), region: region)
        capabilityAt += 24
      }
    }
  }

  private func put(_ at: Int, _ width: Int, _ value: UInt32) {
    for i in 0..<width { config[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
  }
  private func capability(_ at: Int, next: UInt8, kind: UInt8, offset: Int, length: Int) {
    config[at] = 9
    config[at + 1] = next
    config[at + 2] = kind == 2 || kind == 5 ? 20 : 16
    config[at + 3] = kind
    put(at + 8, 4, UInt32(offset))
    put(at + 12, 4, UInt32(length))
  }

  private func sharedCapability(_ at: Int, next: UInt8, region: PlacedSharedMemoryRegion) {
    config[at] = 9
    config[at + 1] = next
    config[at + 2] = 24
    config[at + 3] = 8
    config[at + 4] = region.window ? 2 : 0  // the BAR it is in
    config[at + 5] = UInt8(region.id)
    put(at + 8, 4, UInt32(truncatingIfNeeded: region.offset))
    put(at + 12, 4, UInt32(truncatingIfNeeded: region.length))
    put(at + 16, 4, UInt32(truncatingIfNeeded: region.offset >> 32))
    put(at + 20, 4, UInt32(truncatingIfNeeded: region.length >> 32))
  }

  private var msi: Bool { config[0xa6] & 1 != 0 }
  private func updateLine() {
    backend.setINTx(asserted: !msix.enabled && !msi && command & 0x400 == 0 && isr != 0)
  }
  private func signal(_ vector: UInt16, bit: UInt8) -> Bool {
    if msix.enabled {
      guard vector != .max else { return true }  // driver explicitly unmapped this event
      return msix.signal(Int(vector), inject: inject)
    }
    isr |= bit
    if msi { return inject(vword(config, 0xa8, 8), UInt32(vword(config, 0xb0, 2))) }
    updateLine()
    return true
  }
  private func inject(_ message: UInt64, _ data: UInt32) -> Bool {
    master && backend.inject(message: message, data: data)
  }
  public func queueInterrupt(_ queue: Int) -> Bool {
    guard common.transport.ready(), common.queues.indices.contains(queue),
      common.queues[queue].enabled
    else { return false }
    return signal(common.queues[queue].vector, bit: 1)
  }
  public func configChanged() -> Bool {
    common.deviceConfigChanged()
    return !common.transport.ready() || signal(common.configVector, bit: 2)
  }

  /// Quiesce, reset and unpin the function for hot removal. Both backend
  /// operations are idempotent and a false result means that operation did not
  /// commit its destructive half; the bridge hides the function while retrying,
  /// so a partial cleanup can never be observed as a live device again.
  func prepareForRemoval() -> Bool {
    guard !master || backend.setBusMaster(false) else { return false }
    guard backend.reset() else { return false }
    command = 0
    isr = 0
    backend.setINTx(asserted: false)
    placeSharedMemory()
    return true
  }

  private func indirect(_ width: Int) -> Int? {
    let offset = Int(vword(config, 0x8c, 4))
    guard config[0x88] == 0, vword(config, 0x90, 4) == UInt64(width),
      offset % width == 0, offset + width <= table
    else { return nil }
    return offset
  }
  func configRead(_ offset: Int, _ width: Int) -> UInt64? {
    if offset == 0x94 {
      guard let at = indirect(width) else { return nil }
      return read(at, width)
    }
    guard offset < 256 else { return 0 }
    return vword(config, offset, width)
  }

  func configWrite(_ offset: Int, _ width: Int, _ value: UInt64) -> Bool {
    if offset == 0x94 {
      guard let at = indirect(width) else { return false }
      return write(at, width, value)
    }
    guard offset < 256 else { return true }
    var nextCommand = UInt32(command)
    var nextBase = base
    var nextWindow = windowBase
    var ctrl = UInt32(vword(config, 0x9a, 2))
    for i in 0..<width {
      let at = offset + i
      let byte = UInt8(truncatingIfNeeded: value >> (8 * i))
      func merge(_ old: UInt32, _ first: Int) -> UInt32 {
        let shift = 8 * (at - first)
        return old & ~(255 << shift) | UInt32(byte) << shift
      }
      switch at {
      case 4...5: nextCommand = merge(nextCommand, 4) & 0x406
      case 16...19: nextBase = merge(nextBase, 16)
      case 0x18...0x1f where windowSize != 0:
        let shift = UInt64(8 * (at - 0x18))
        nextWindow = nextWindow & ~(0xff << shift) | UInt64(byte) << shift
      case 0x3c, 0x88, 0x8c..<0x94, 0xa9...0xb1: config[at] = byte
      case 0xa8: config[at] = byte & 0xfc
      case 0xa6:
        guard !msix.enabled || byte & 1 == 0 else { return false }
        config[at] = 0x80 | byte & 1
        updateLine()
      case 0x9b: ctrl = (ctrl & 0x7ff) | UInt32(byte & 0xc0) << 8
      default: break  // reserved/read-only
      }
    }
    if UInt16(nextCommand) != command {
      let enable = nextCommand & 4 != 0
      guard enable == master || backend.setBusMaster(enable) else { return false }
      command = UInt16(nextCommand)
      put(4, 2, nextCommand)
      updateLine()
    }
    base = nextBase & ~(barSize - 1)
    put(16, 4, base)
    if windowSize != 0 {
      windowBase = nextWindow & ~(windowSize - 1)
      put(0x18, 4, UInt32(truncatingIfNeeded: windowBase) | 0xc)
      put(0x1c, 4, UInt32(truncatingIfNeeded: windowBase >> 32))
    }
    placeSharedMemory()
    if offset <= 0x9b && offset + width > 0x9b {
      let enable = ctrl & 0x8000 != 0
      guard !enable || !msi else { return false }
      put(0x9a, 2, ctrl)
      let delivered = msix.control(enable: enable, mask: ctrl & 0x4000 != 0, inject: inject)
      updateLine()
      return delivered
    }
    return true
  }

  private func sharedRegion(_ at: Int, _ width: Int) -> (PlacedSharedMemoryRegion, UInt64)? {
    guard width > 0, width <= 8, width & (width - 1) == 0 else { return nil }
    let address = UInt64(at)
    for region in sharedMemory {
      guard address >= region.offset else { continue }
      let offset = address - region.offset
      if offset < region.length && UInt64(width) <= region.length - offset {
        return (region, offset)
      }
    }
    return nil
  }

  /// A window BAR's region at `offset` of the BAR, for an access of `width`.
  private func windowRegion(_ at: UInt64, _ width: Int) -> (PlacedSharedMemoryRegion, UInt64)? {
    guard width > 0, width <= 8, width & (width - 1) == 0 else { return nil }
    for region in windowMemory where at >= region.offset {
      let offset = at - region.offset
      if offset < region.length && UInt64(width) <= region.length - offset {
        return (region, offset)
      }
    }
    return nil
  }

  /// An access to BAR two that reached the machine: the part of the BAR
  /// outside every region reads as zero and takes writes without effect.
  func readWindow(_ at: UInt64, _ width: Int) -> UInt64? {
    guard let (region, offset) = windowRegion(at, width) else { return 0 }
    return backend.readSharedMemory(region: region.id, offset: offset, width: width)
  }
  func writeWindow(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    guard let (region, offset) = windowRegion(at, width) else { return true }
    return backend.writeSharedMemory(region: region.id, offset: offset, width: width, value: value)
  }

  /// Tell the backend where its regions are, when that changed.
  private func placeSharedMemory() {
    for region in sharedMemory + windowMemory {
      var address: UInt64?
      if decodes {
        if region.window {
          if windowBase != 0 { address = windowBase + region.offset }
        } else if base != 0 {
          address = UInt64(base) + region.offset
        }
      }
      if told[region.id] != address {
        told[region.id] = address
        backend.sharedMemoryPlaced(region: region.id, at: address)
      }
    }
  }

  func read(_ at: Int, _ width: Int) -> UInt64? {
    if let (region, offset) = sharedRegion(at, width) {
      return backend.readSharedMemory(region: region.id, offset: offset, width: width)
    }
    if at < 64 { return common.read(offset: at, width: width) }
    if at == 64 && width == 1 {
      let old = isr
      isr = 0
      updateLine()
      return UInt64(old)
    }
    if at >= 256 && at + width <= 256 + configLength {
      return backend.readConfig(offset: at - 256, width: width).map { $0 & mask(width) }
    }
    if at >= table && at + width <= pending {
      guard width == 4 || width == 8, let lo = msix.readTable(offset: at - table) else {
        return nil
      }
      return width == 4
        ? UInt64(lo) : UInt64(msix.readTable(offset: at - table + 4)!) << 32 | UInt64(lo)
    }
    if at >= pending, width == 4 || width == 8,
      let word = msix.readPending(word: (at - pending) / 8)
    {
      return word >> ((at - pending) % 8 * 8) & mask(width)
    }
    return nil
  }
  func write(_ at: Int, _ width: Int, _ value: UInt64) -> Bool {
    if let (region, offset) = sharedRegion(at, width) {
      return backend.writeSharedMemory(region: region.id, offset: offset, width: width, value: value)
    }
    if at < 64 {
      let ok = common.write(
        offset: at, width: width, value: value, ram: backend.ram,
        pin: { [backend] in backend.pin(queue: $0, layout: $1) }, reset: backend.reset,
        validateFeatures: backend.validateFeatures,
        resetQueue: { [backend] in backend.resetQueue(queue: $0) })
      if ok && at == 20 && value == 0 {
        isr = 0
        updateLine()
      }
      if ok { backend.transportStateDidChange() }
      return ok
    }
    if at >= 256 && at + width <= 256 + configLength {
      return backend.writeConfig(offset: at - 256, width: width, value: value)
    }
    if at >= 4096 && at < 4096 + notifyLength {
      // Without VIRTIO_F_NOTIFICATION_DATA the doorbell is exactly the 16-bit
      // queue identity. With it the doorbell is a 32-bit value whose low half
      // is that identity (tvmm's notification-config data is the queue index)
      // and whose upper half carries the driver's next avail index and wrap
      // bit. Those upper bits are an optimization hint; the authoritative
      // ring is still in guest memory, so only the identity is consumed here.
      let wide = common.transport.accepted & VirtioPCITransportFeature.notificationData != 0
      guard master, width == (wide ? 4 : 2), at % 4 == 0 else { return false }
      return common.notify(
        slot: UInt16((at - 4096) / 4), queue: UInt16(truncatingIfNeeded: value),
        service: backend.kick)
    }
    if at >= table && at + width <= pending && (width == 4 || width == 8) {
      guard
        msix.writeTable(
          offset: at - table, value: UInt32(truncatingIfNeeded: value), inject: inject)
      else { return false }
      return width == 4
        || msix.writeTable(offset: at - table + 4, value: UInt32(value >> 32), inject: inject)
    }
    return false
  }

  // MARK: Stopped state (VM-046)

  /// The configuration-space bytes a guest can change, besides the command
  /// register, the BAR and the MSI-X control word, which are held decoded.
  private static let guestBytes: [Int] = [0x3c, 0x88] + Array(0x8c..<0x94) + Array(0xa6...0xb1)

  func modelState() -> [UInt8]? { backend.stoppedState() }

  func encodeTransport(into out: inout StateWriter) {
    out.put(UInt64(command), 2)
    out.put(UInt64(base), 4)
    out.put(UInt64(isr), 1)
    for at in Self.guestBytes { out.put(UInt64(config[at]), 1) }
    msix.encodeState(into: &out)
    common.encodeState(into: &out)
  }

  func decodeTransport(from input: inout StateReader) -> Bool {
    let nextCommand = UInt16(input.take(2))
    let nextBase = UInt32(input.take(4))
    let nextIsr = UInt8(input.take(1))
    var nextConfig = config
    for at in Self.guestBytes { nextConfig[at] = UInt8(input.take(1)) }
    let enabled = input.flag()
    let masked = input.flag()
    guard Int(input.take(2)) == msix.count, !input.failed else { return false }
    var entries: [(address: UInt64, data: UInt32, masked: Bool, pending: Bool)] = []
    for _ in 0..<msix.count {
      entries.append((input.take(8), UInt32(input.take(4)), input.flag(), input.flag()))
    }
    let single = nextConfig[0xa6]
    guard nextCommand & ~0x406 == 0, nextBase & (barSize - 1) == 0, nextIsr <= 3,
      single & 0x7e == 0, single & 0x80 != 0, nextConfig[0xa8] & 3 == 0,
      !(enabled && single & 1 != 0),
      let nextCommon = common.decodedState(from: &input, ram: backend.ram)
    else { return false }
    var nextMsix = msix
    guard nextMsix.restore(enabled: enabled, functionMasked: masked, entries: entries) else {
      return false
    }
    command = nextCommand
    base = nextBase
    isr = nextIsr
    config = nextConfig
    put(4, 2, UInt32(nextCommand))
    put(16, 4, nextBase)
    put(0x9a, 2, UInt32(msix.count - 1) | (enabled ? 0x8000 : 0) | (masked ? 0x4000 : 0))
    msix = nextMsix
    common = nextCommon
    return true
  }

  /// What `decodeTransport` replaces, as it stands.
  typealias TransportState = (
    command: UInt16, base: UInt32, isr: UInt8, config: [UInt8], msix: GuestMSIX, common: PCICommon
  )
  var transportState: TransportState { (command, base, isr, config, msix, common) }

  func restoreModel(_ bytes: [UInt8]) -> Bool {
    guard backend.restoreStoppedState(bytes, queues: common.queues) else { return false }
    backend.transportStateDidChange()
    updateLine()
    return true
  }

  /// A refused record leaves nothing of itself: the device model is
  /// reset and the function is as it was before the record, `before`.
  func abandonRestore(to before: TransportState) {
    (command, base, isr, config, msix, common) = before
    _ = backend.reset()
    backend.transportStateDidChange()
    updateLine()
  }
}
