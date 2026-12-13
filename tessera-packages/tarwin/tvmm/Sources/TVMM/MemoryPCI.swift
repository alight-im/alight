// Virtio 1.3 §5.15 memory device (virtio-mem) over the modern PCI transport.
// The device-managed memory region itself is composed by the machine layer;
// this device owns the exact plug state of every memory block, the read-only
// configuration generation the driver reads and the validation of every
// guest request. Requests are synchronous state transitions executed at queue
// service time: there is no retained head and no host backpressure, because a
// backend that cannot apply a memory effect answers the architected BUSY
// response in the request's own completion rather than deferring it. A plug
// that would carry plugged_size past requested_size is the architected NACK:
// the request is well formed, but the device has no use for that memory.
// VIRTIO_MEM_F_UNPLUGGED_INACCESSIBLE is not offered: this composition does
// not prove the machine layer revokes access to unplugged memory.

/// The memory-effect service behind one VM-scoped virtio-mem device. Calls
/// are serialized on the VM device loop. Every operation is atomic at this
/// boundary: true means the whole range's effect exists exactly once, false
/// is definite pre-transition refusal and means no block changed ownership or
/// content because of the call.
public protocol MemoryDeviceHost: AnyObject, PinnedQueueMemory {
  var ram: GuestAperture { get }
  func pin(layout: SplitQueueLayout) -> Bool
  func reset() -> Bool
  func setBusMaster(_ enabled: Bool) -> Bool
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer
  func readByte(_ address: UInt64) -> UInt8
  func writeByte(_ address: UInt64, _ value: UInt8)
  /// Apply the plug effect for `count` consecutive blocks at `address`.
  func plugMemoryBlocks(at address: UInt64, count: UInt64) -> Bool
  /// Apply the unplug effect for `count` consecutive blocks at `address`.
  func unplugMemoryBlocks(at address: UInt64, count: UInt64) -> Bool
  /// Apply the unplug effect of one UNPLUG ALL atomically over the plugged
  /// `runs` in ascending address order; false changes no block of any run.
  func unplugAllMemoryBlocks(runs: [(address: UInt64, count: UInt64)]) -> Bool
  func schedule()
  func inject(message: UInt64, data: UInt32) -> Bool
  func setINTx(asserted: Bool)
}

/// The immutable geometry published in the device configuration. `blockSize`
/// is a power of two, `address` is aligned to it and `regionSize` a nonzero
/// multiple of it that neither wraps the guest address space nor overlaps the
/// machine's ordinary RAM aperture.
public struct VirtioMemoryGeometry: Equatable, Sendable {
  public let blockSize: UInt64
  public let address: UInt64
  public let regionSize: UInt64
  public let nodeId: UInt16?

  public init?(blockSize: UInt64, address: UInt64, regionSize: UInt64, nodeId: UInt16? = nil) {
    guard blockSize != 0, blockSize & (blockSize - 1) == 0,
      address & (blockSize - 1) == 0,
      regionSize != 0, regionSize % blockSize == 0,
      regionSize - 1 <= UInt64.max - address,
      regionSize / blockSize <= UInt64(Int.max)
    else { return nil }
    self.blockSize = blockSize
    self.address = address
    self.regionSize = regionSize
    self.nodeId = nodeId
  }
}

/// Validate the block span of one plug, unplug or state request. Nil is the
/// architectural error answer: an address unaligned to the block size, a zero
/// block count or any block outside the usable device-managed memory region.
/// The usable region is a prefix of the device-managed region.
func memoryDeviceSpan(
  geometry: VirtioMemoryGeometry, usableBlocks: UInt64, address: UInt64, blocks: UInt64
) -> (first: UInt64, count: UInt64)? {
  guard address & (geometry.blockSize - 1) == 0, blocks != 0,
    address >= geometry.address
  else { return nil }
  let first = (address - geometry.address) / geometry.blockSize
  guard first < usableBlocks, blocks <= usableBlocks - first else { return nil }
  return (first, blocks)
}

/// Encode one 10-byte response exactly as virtio 1.3 section 5.15.6 lays it
/// out: the type, six reserved zero bytes and the state word, which carries
/// meaning only in the acknowledged answer of a STATE request.
func memoryDeviceResponse(_ type: UInt16, state: UInt16 = 0) -> [UInt8] {
  var bytes: [UInt8] = []
  bytes.append(UInt8(type & 255))
  bytes.append(UInt8(type >> 8))
  for _ in 0..<6 { bytes.append(0) }
  bytes.append(UInt8(state & 255))
  bytes.append(UInt8(state >> 8))
  return bytes
}

/// Decode and execute one exact 24-byte request against the plug state.
/// Padding is ignored everywhere as the device requirements demand. Unknown
/// request types answer VIRTIO_MEM_RESP_ERROR: no response type is defined
/// for them. The block map and plugged count mutate only after the backing
/// effect exists, so a BUSY answer never leaves state behind.
func memoryDeviceExecute(
  request: [UInt8], geometry: VirtioMemoryGeometry, usableBlocks: UInt64,
  requestedSize: UInt64, plugged: inout [Bool], pluggedCount: inout UInt64,
  host: any MemoryDeviceHost
) -> [UInt8] {
  let type = UInt64(request[0]) | UInt64(request[1]) << 8
  var address: UInt64 = 0
  for byte in 0..<8 { address |= UInt64(request[8 + byte]) << UInt64(byte * 8) }
  let blocks = UInt64(request[16]) | UInt64(request[17]) << 8
  func span() -> (first: UInt64, count: UInt64)? {
    memoryDeviceSpan(geometry: geometry, usableBlocks: usableBlocks, address: address, blocks: blocks)
  }
  switch type {
  case 0:  // PLUG
    guard let range = span() else { return memoryDeviceResponse(3) }
    // The requested size is the device's own admission limit: a plug that
    // would make plugged_size exceed it is valid but not useful, which is
    // the architected NACK rather than a backend BUSY or a span ERROR.
    let plugBytes = blocks * geometry.blockSize
    let pluggedBytes = pluggedCount * geometry.blockSize
    // Compare by subtraction: near the top of the guest address space the
    // plugged total and a wide valid span can be representable individually
    // while their sum is not.
    if plugBytes > requestedSize || pluggedBytes > requestedSize - plugBytes {
      return memoryDeviceResponse(1)
    }
    for index in range.first..<(range.first + range.count) where plugged[Int(index)] {
      return memoryDeviceResponse(3)
    }
    guard host.plugMemoryBlocks(at: address, count: blocks) else {
      return memoryDeviceResponse(2)
    }
    for index in range.first..<(range.first + range.count) { plugged[Int(index)] = true }
    pluggedCount += blocks
    return memoryDeviceResponse(0)

  case 1:  // UNPLUG
    guard let range = span() else { return memoryDeviceResponse(3) }
    for index in range.first..<(range.first + range.count) where !plugged[Int(index)] {
      return memoryDeviceResponse(3)
    }
    guard host.unplugMemoryBlocks(at: address, count: blocks) else {
      return memoryDeviceResponse(2)
    }
    for index in range.first..<(range.first + range.count) { plugged[Int(index)] = false }
    pluggedCount -= blocks
    return memoryDeviceResponse(0)

  case 2:  // UNPLUG ALL
    var runs: [(address: UInt64, count: UInt64)] = []
    var index: UInt64 = 0
    while index < usableBlocks {
      guard plugged[Int(index)] else { index += 1; continue }
      var count: UInt64 = 0
      while index < usableBlocks, plugged[Int(index)] { index += 1; count += 1 }
      runs.append((
        address: geometry.address + (index - count) * geometry.blockSize, count: count))
    }
    // With nothing plugged the requested end state already exists exactly;
    // no backend effect is needed and a backend refusal cannot make the
    // vacuous transition busy.
    if !runs.isEmpty, !host.unplugAllMemoryBlocks(runs: runs) {
      return memoryDeviceResponse(2)
    }
    for block in 0..<usableBlocks { plugged[Int(block)] = false }
    pluggedCount = 0
    return memoryDeviceResponse(0)

  case 3:  // STATE
    guard let range = span() else { return memoryDeviceResponse(3) }
    var pluggedInRange: UInt64 = 0
    for index in range.first..<(range.first + range.count) where plugged[Int(index)] {
      pluggedInRange += 1
    }
    let state: UInt16 =
      pluggedInRange == range.count ? 0 : pluggedInRange == 0 ? 1 : 2
    return memoryDeviceResponse(0, state: state)

  default:
    return memoryDeviceResponse(3)
  }
}

/// A virtio-mem PCI function. The device is created with nothing plugged,
/// nothing requested and the whole device-managed region usable; resize
/// requests are the host composition's `requestSize`, never guest input.
public struct VirtioMemoryDevicePCI {
  /// VIRTIO_MEM_F_ACPI_PXM is bit zero; UNPLUGGED_INACCESSIBLE is not
  /// offered because this composition does not prove unplugged memory is
  /// inaccessible to the guest.
  private static let acpiPxmFeature: UInt64 = 1 << 0

  public let function: VirtioPCIFunction
  public let geometry: VirtioMemoryGeometry
  private let backend: MemoryDeviceBackend

  public init?(
    queueSize: UInt16, vectors: UInt16, geometry: VirtioMemoryGeometry,
    host: any MemoryDeviceHost
  ) {
    // The region must not alias ordinary guest RAM: a plugged block is RAM
    // the machine composes for the device, and an overlapping aperture would
    // make one guest-physical byte answer to two owners.
    for extent in host.ram.extents where extent.length != 0 {
      let regionEnd = geometry.address + geometry.regionSize - 1
      let extentEnd = extent.base + extent.length - 1
      guard geometry.address > extentEnd || extent.base > regionEnd else { return nil }
    }
    let backend = MemoryDeviceBackend(host, geometry: geometry)
    var offered: UInt64 = (1 << 32) | VirtioPCITransportFeature.standardRingFeatures
    if geometry.nodeId != nil { offered |= Self.acpiPxmFeature }
    guard
      let function = VirtioPCIFunction(
        device: 24, classCode: 0x050000, features: offered,
        queues: [queueSize], vectors: vectors, configLength: 56, backend: backend)
    else { return nil }
    self.geometry = geometry
    self.backend = backend
    self.function = function
    backend.function = function
  }

  /// Ask the driver to plug or unplug memory toward `size` bytes. The size
  /// must be a multiple of the block size no larger than the region: anything
  /// else is a composition error refused with nil rather than silently
  /// clamped, because the device requirements make the device responsible
  /// for publishing only exact multiples. The boolean is the
  /// configuration-change interrupt's delivery result, not whether the
  /// resize exists: the geometry and configuration are committed when this
  /// returns, exactly as in the console device's resize. Growth of the
  /// request beyond the usable region grows the usable region to cover it
  /// exactly;
  /// the usable region never shrinks here, the specification permitting
  /// shrink only for UNPLUG ALL and system reset, neither of which this
  /// device performs.
  @discardableResult public func requestSize(_ size: UInt64) -> Bool? {
    guard size % geometry.blockSize == 0, size <= geometry.regionSize else { return nil }
    // Reasserting the size the device already publishes is not a
    // configuration change and raises nothing.
    guard size != backend.requestedSize else { return true }
    backend.requestedSize = size
    let usableBlocks = geometry.regionSize / geometry.blockSize
    let requestedBlocks = size / geometry.blockSize
    if requestedBlocks > backend.usableBlocks {
      backend.usableBlocks = min(requestedBlocks, usableBlocks)
    }
    return function.configChanged()
  }

  /// Service the guest-request queue on the serialized VM device loop.
  @discardableResult public func resume() -> Bool {
    guard function.common.transport.ready(), function.common.queues.indices.contains(0)
    else { return false }
    return backend.kick(queue: 0, layout: function.common.queues[0])
  }

  /// Validate and execute one request chain. Every request is exactly one
  /// 24-byte readable command with at least 10 writable response bytes;
  /// execution is synchronous, so the transfer never retains or waits. The
  /// plug state is passed explicitly so the device-visible transition and
  /// its validation are one exact surface, as in every other device here.
  static func transfer(
    segments: [Segment], host: any MemoryDeviceHost, geometry: VirtioMemoryGeometry,
    usableBlocks: UInt64, requestedSize: UInt64, plugged: inout [Bool], pluggedCount: inout UInt64
  ) -> QueueTransfer {
    var inputSize: UInt64 = 0
    var outputSize: UInt64 = 0
    var writableSeen = false
    for span in segments {
      guard span.length <= DeviceIoLimit.bytes,
        span.length == 0 || span.length - 1 <= UInt64.max - span.address,
        !writableSeen || span.writable
      else { return .invalid }
      writableSeen = writableSeen || span.writable
      if span.writable {
        guard span.length <= DeviceIoLimit.bytes - outputSize else { return .invalid }
        outputSize += span.length
      } else {
        guard span.length <= DeviceIoLimit.bytes - inputSize else { return .invalid }
        inputSize += span.length
      }
    }
    guard inputSize == 24, outputSize >= 10 else { return .invalid }

    return host.withPinnedPayload(segments) {
      guard let command = gatherDeviceRequest(segments, host.readByte), command.count == 24
      else { return .invalid }
      let response = memoryDeviceExecute(
        request: command, geometry: geometry, usableBlocks: usableBlocks,
        requestedSize: requestedSize, plugged: &plugged, pluggedCount: &pluggedCount, host: host)
      guard scatterDeviceReply(segments, response, host.writeByte) else { return .invalid }
      return .complete(UInt64(response.count))
    }
  }
}

private final class MemoryDeviceBackend: VirtioPCIBackend {
  let host: any MemoryDeviceHost
  let geometry: VirtioMemoryGeometry
  weak var function: VirtioPCIFunction?
  var pump: QueuePump?
  var master = false
  /// Plug state of every block of the device-managed region. Device reset
  /// must not change it (virtio 1.3 section 5.15.5.2), so neither reset path
  /// below touches it; only executed requests and host composition do.
  var plugged: [Bool]
  var pluggedCount: UInt64 = 0
  var usableBlocks: UInt64
  var requestedSize: UInt64 = 0
  var ram: GuestAperture { host.ram }

  init(_ host: any MemoryDeviceHost, geometry: VirtioMemoryGeometry) {
    self.host = host
    self.geometry = geometry
    let blocks = geometry.regionSize / geometry.blockSize
    plugged = [Bool](repeating: false, count: Int(blocks))
    usableBlocks = blocks
  }

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard queue == 0, pump == nil, host.pin(layout: layout) else { return false }
    pump = QueuePump(slots: Int(layout.size))
    return true
  }

  func resetQueue(queue: Int) -> Bool {
    guard queue == 0, host.reset() else { return false }
    pump = nil
    return true
  }

  func reset() -> Bool {
    guard host.reset() else { return false }
    pump = nil
    return true
  }

  func setBusMaster(_ enabled: Bool) -> Bool {
    guard host.setBusMaster(enabled) else { return false }
    master = enabled
    if enabled && pump != nil { host.schedule() }
    return true
  }

  func kick(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard queue == 0, master, let function, var pump else { return false }
    var delivered = true
    let result = pump.notify(
      layout, in: ram,
      eventIndex: (function.common.transport.accepted
        & VirtioPCITransportFeature.eventIndex) != 0,
      indirectDescriptors: (function.common.transport.accepted
        & VirtioPCITransportFeature.indirectDescriptors) != 0,
      memory: host,
      attempt: { segments in
        VirtioMemoryDevicePCI.transfer(
          segments: segments, host: host, geometry: geometry,
          usableBlocks: usableBlocks, requestedSize: requestedSize,
          plugged: &plugged, pluggedCount: &pluggedCount)
      },
      interrupt: { delivered = function.queueInterrupt(0) })
    self.pump = pump
    if result == .waiting || result == .reschedule { host.schedule() }
    return result != .broken && delivered
  }

  func inject(message: UInt64, data: UInt32) -> Bool {
    host.inject(message: message, data: data)
  }
  func setINTx(asserted: Bool) { host.setINTx(asserted: asserted) }

  func readConfig(offset: Int, width: Int) -> UInt64? {
    guard [1, 2, 4, 8].contains(width), offset >= 0, offset + width <= 56 else { return nil }
    var configuration: [UInt8] = []
    func put64(_ value: UInt64) {
      for byte in 0..<8 { configuration.append(UInt8(truncatingIfNeeded: value >> (byte * 8))) }
    }
    put64(geometry.blockSize)
    configuration.append(UInt8((geometry.nodeId ?? 0) & 255))
    configuration.append(UInt8((geometry.nodeId ?? 0) >> 8))
    for _ in 0..<6 { configuration.append(0) }
    put64(geometry.address)
    put64(geometry.regionSize)
    put64(usableBlocks * geometry.blockSize)
    put64(pluggedCount * geometry.blockSize)
    put64(requestedSize)
    var result: UInt64 = 0
    for byte in 0..<width {
      result |= UInt64(configuration[offset + byte]) << (byte * 8)
    }
    return result
  }

  // Every field of this configuration is read-only to the driver.
  func writeConfig(offset: Int, width: Int, value: UInt64) -> Bool { false }

  // The stopped state carries the exact plug state beside the queue
  // position: the usable-region and requested sizes as the configuration
  // publishes them and every block's plug bit with zero padding, so a record
  // installs into a device of identical geometry or into nothing.
  func stoppedState() -> [UInt8]? {
    guard stoppedMasterMatches(master, function: function) else { return nil }
    var out = StateWriter()
    out.put(counted: encodeQueues([pump], master: master))
    out.put(usableBlocks, 8)
    out.put(requestedSize, 8)
    encodeStateBits(plugged, into: &out)
    return out.bytes
  }

  func restoreStoppedState(_ bytes: [UInt8], queues: [SplitQueueLayout]) -> Bool {
    var input = StateReader(bytes)
    let positions = input.counted()
    let usable = input.take(8)
    let requested = input.take(8)
    let regionBlocks = geometry.regionSize / geometry.blockSize
    guard let bits = decodeStateBits(expectedCount: plugged.count, from: &input),
      input.finished, pump == nil,
      usable <= regionBlocks,
      requested % geometry.blockSize == 0,
      requested <= geometry.regionSize,
      requested <= usable * geometry.blockSize,
      // No request can plug a block outside the usable region and this
      // device never shrinks that region, so a plugged bit beyond it is
      // foreign state rather than a benign trailing detail.
      !bits[Int(usable)...].contains(true),
      let state = decodeQueues(positions, count: 1, layouts: queues),
      stoppedMasterMatches(state.master, function: function)
    else { return false }
    // Pin and position the queue before any memory state is observable. The
    // memory transition itself is pure device state, but enabling bus master
    // can immediately make the queue visible to the machine, so it happens
    // only after that state is whole.
    if let position = state.queues[0] {
      guard pin(queue: 0, layout: queues[0]) else {
        _ = reset()
        return false
      }
      pump?.nextAvail = position.nextAvail
      pump?.nextUsed = position.nextUsed
      pump?.broken = position.broken
    }
    let previousPlugged = plugged
    let previousPluggedCount = pluggedCount
    let previousUsableBlocks = usableBlocks
    let previousRequestedSize = requestedSize
    plugged = bits
    pluggedCount = UInt64(bits.filter { $0 }.count)
    usableBlocks = usable
    requestedSize = requested
    guard setBusMaster(state.master) else {
      _ = reset()
      // Device reset never changes virtio-mem block state, so the refused
      // record's state must be withdrawn explicitly after the queue reset.
      plugged = previousPlugged
      pluggedCount = previousPluggedCount
      usableBlocks = previousUsableBlocks
      requestedSize = previousRequestedSize
      return false
    }
    return true
  }
}
