// Virtio 1.3 §5.7 GPU over the modern PCI transport. This profile is the
// exact 2D control/cursor queue transport with optional per-scanout EDID
// display data: no virgl, context, blob or UUID feature is offered, and
// capsets are therefore absent. Cursor commands use ordinary
// controller-owned 64×64 image resources and the same exact response/fence
// rules as control commands.
public struct VirtioGPU {
  public let function: VirtioPCIFunction
  private let backend: GpuBackend

  /// `edid: true` offers VIRTIO_GPU_F_EDID: the device answers GET_EDID with
  /// each scanout's fixed blob, empty for a display without EDID data.
  public init?(
    queueSize: UInt16, vectors: UInt16, memoryLimit: UInt64, maxImages: Int,
    outputs: [Scanout], edid: Bool = false, host: any VirtioGPUHost
  ) {
    guard (1...16).contains(outputs.count), (1...8192).contains(maxImages), memoryLimit != 0
    else { return nil }
    var surfaces = Set<UInt64>()
    for output in outputs {
      guard output.surface != 0, output.width != 0, output.height != 0,
        output.width <= 16384, output.height <= 16384, output.edid.count <= 1024,
        surfaces.insert(output.surface).inserted
      else { return nil }
    }
    let backend = GpuBackend(
      host, controller: DisplayController(
        limit: memoryLimit, maxImages: maxImages, outputs: outputs))
    guard
      let function = VirtioPCIFunction(
        device: 16, classCode: 0x038000,
        features: (1 << 32) | VirtioPCITransportFeature.standardRingFeatures
          | (edid ? 1 << 1 : 0),
        queues: [queueSize, queueSize], vectors: vectors, configLength: 16,
        backend: backend)
    else { return nil }
    self.backend = backend
    self.function = function
    backend.function = function
  }

  /// Called on the serialized VM device loop after a continuation. Control
  /// operations are synchronous: resource exhaustion is an architectural
  /// error reply, never a silently consumed descriptor.
  @discardableResult public func resume(queue: Int) -> Bool {
    guard function.common.transport.ready(), function.common.queues.indices.contains(queue)
    else { return false }
    return backend.kick(queue: queue, layout: function.common.queues[queue])
  }

  /// Publish the display-info-change event and the corresponding virtio
  /// configuration interrupt. The event bit remains set until the driver
  /// clears it, so an interrupt injection failure cannot erase the fact.
  @discardableResult public func displayInfoChanged() -> Bool {
    backend.displayInfoChanged()
  }

  static func transfer(
    queue: Int, segments: [Segment], controller: inout DisplayController,
    ram: GuestAperture, edidNegotiated: Bool = false, host: any VirtioGPUHost
  ) -> QueueTransfer {
    guard queue == 0 || queue == 1 else { return .invalid }
    var commandBytes: UInt64 = 0
    var replyBytes: UInt64 = 0
    var writableSeen = false
    for span in segments {
      guard span.length <= DeviceIoLimit.bytes,
        span.length == 0 || span.length - 1 <= UInt64.max - span.address
      else { return .invalid }
      if span.writable {
        writableSeen = true
        guard span.length <= DeviceIoLimit.bytes - replyBytes else { return .invalid }
        replyBytes += span.length
      } else {
        guard !writableSeen, span.length <= DeviceIoLimit.bytes - commandBytes else {
          return .invalid
        }
        commandBytes += span.length
      }
    }
    guard commandBytes != 0, replyBytes != 0 else { return .invalid }
    return host.withPinnedPayload(segments) {
      guard let command = gatherDeviceRequest(segments, host.readByte) else { return .invalid }
      let reply: [UInt8]
      if queue == 1 {
        guard let cursor = cursorReply(command, controller: &controller, host: host) else {
          return .invalid
        }
        reply = cursor
      } else {
        guard
          let controlReply = controller.control(
            command, replyBytes, ram,
            { format, width, height in
              host.allocateImage(format: format, width: width, height: height)
            },
            { host.destroyImage($0) },
            { host.pinImageBacking($0) },
            { host.unpinImageBacking($0) },
            { image, backing, offset, rect in
              host.transferToImage(image, backing: backing, offset: offset, rect: rect)
            },
            { image, rect in host.flushImage(image, rect: rect) },
            { surface, image, rect in host.setScanout(surface, image: image, rect: rect) },
            edidNegotiated: edidNegotiated)
        else { return .invalid }
        reply = controlReply
      }
      guard scatterDeviceReply(segments, reply, host.writeByte) else { return .invalid }
      return .complete(UInt64(reply.count))
    }
  }
}

/// Execute one cursorq command. Cursor resources are ordinary 64×64 images
/// owned by the same controller; resource zero is invalid because this
/// controller never assigns that identifier. MOVE ignores the update-only
/// fields exactly as virtio requires. Host cursor operations are synchronous
/// and ownership stays with the VM-scoped display service.
private func cursorReply(
  _ command: [UInt8], controller: inout DisplayController, host: any VirtioGPUHost
) -> [UInt8]? {
  guard command.count >= 24 else { return nil }
  guard command.count == 56,
    vword(command, 4, 4) <= 1, vword(command, 16, 4) == 0,
    vword(command, 20, 4) == 0, vword(command, 36, 4) == 0
  else { return gpuReply(0x1205, command) }
  let operation = vword(command, 0, 4)
  guard operation == 0x300 || operation == 0x301 else {
    return gpuReply(0x1205, command)
  }
  let scanout = vword(command, 24, 4)
  guard scanout < UInt64(controller.outputs.count) else { return gpuReply(0x1202, command) }
  let surface = controller.outputs[Int(scanout)].surface
  let x = vword(command, 28, 4)
  let y = vword(command, 32, 4)
  if operation == 0x301 {
    let moved = host.moveCursor(surface, x: x, y: y)
    if moved { controller.hostDisplayStateCommitted = true }
    return gpuReply(moved ? 0x1100 : 0x1200, command)
  }
  guard vword(command, 52, 4) == 0 else { return gpuReply(0x1205, command) }
  let resource = vword(command, 40, 4)
  guard resource != 0, let image = controller.image(resource),
    image.width == 64, image.height == 64
  else { return gpuReply(0x1203, command) }
  let updated = host.updateCursor(
    surface, image: image.image, x: x, y: y,
    hotX: vword(command, 44, 4), hotY: vword(command, 48, 4))
  if updated { controller.hostDisplayStateCommitted = true }
  return gpuReply(updated ? 0x1100 : 0x1200, command)
}

/// One VM's pinned RAM and its grant-scoped MosaicDisplay/GPU service. The
/// implementer owns serialization, pin lifetime and host authorization. Every
/// image operation either completes exactly or returns failure before any
/// partial guest-visible state is committed by DisplayController.
public protocol VirtioGPUHost: AnyObject, PinnedQueueMemory {
  var ram: GuestAperture { get }
  func pin(queue: Int, layout: SplitQueueLayout) -> Bool
  func reset() -> Bool
  func setBusMaster(_ enabled: Bool) -> Bool
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer
  func readByte(_ address: UInt64) -> UInt8
  func writeByte(_ address: UInt64, _ value: UInt8)
  /// Enqueue a device-loop continuation; it must never reenter the kick.
  func schedule(queue: Int)

  func allocateImage(format: UInt64, width: UInt64, height: UInt64) -> UInt64
  func destroyImage(_ image: UInt64) -> Bool
  func pinImageBacking(_ spans: [Segment]) -> UInt64
  func unpinImageBacking(_ token: UInt64)
  func transferToImage(_ image: UInt64, backing: UInt64, offset: UInt64, rect: PixelRect) -> Bool
  func flushImage(_ image: UInt64, rect: PixelRect) -> Bool
  func setScanout(_ surface: UInt64, image: UInt64, rect: PixelRect) -> Bool
  func updateCursor(
    _ surface: UInt64, image: UInt64, x: UInt64, y: UInt64, hotX: UInt64, hotY: UInt64
  ) -> Bool
  func moveCursor(_ surface: UInt64, x: UInt64, y: UInt64) -> Bool

  func inject(message: UInt64, data: UInt32) -> Bool
  func setINTx(asserted: Bool)
}

private final class GpuBackend: VirtioPCIBackend {
  let host: any VirtioGPUHost
  var controller: DisplayController
  weak var function: VirtioPCIFunction?
  var pumps: [QueuePump?] = [nil, nil]
  var master = false
  var events: UInt32 = 0
  var ram: GuestAperture { host.ram }

  init(_ host: any VirtioGPUHost, controller: DisplayController) {
    self.host = host
    self.controller = controller
  }

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard pumps.indices.contains(queue), pumps[queue] == nil,
      host.pin(queue: queue, layout: layout)
    else { return false }
    pumps[queue] = QueuePump(slots: Int(layout.size))
    return true
  }

  func resetQueue(queue: Int) -> Bool {
    guard pumps.indices.contains(queue) else { return false }
    pumps[queue] = nil
    return true
  }

  func reset() -> Bool {
    guard host.reset() else { return false }
    pumps = [nil, nil]
    return true
  }

  func setBusMaster(_ enabled: Bool) -> Bool {
    guard host.setBusMaster(enabled) else { return false }
    master = enabled
    if enabled {
      for queue in pumps.indices where pumps[queue] != nil {
        host.schedule(queue: queue)
      }
    }
    return true
  }

  func kick(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard master, pumps.indices.contains(queue), let function, var pump = pumps[queue]
    else { return false }
    var delivered = true
    let result = pump.notify(
      layout, in: ram,
      eventIndex: (function.common.transport.accepted
        & VirtioPCITransportFeature.eventIndex) != 0,
      indirectDescriptors: (function.common.transport.accepted
        & VirtioPCITransportFeature.indirectDescriptors) != 0,
      memory: host,
      attempt: {
        VirtioGPU.transfer(
          queue: queue, segments: $0, controller: &controller, ram: ram,
          edidNegotiated: function.common.transport.accepted & (1 << 1) != 0, host: host)
      },
      interrupt: { delivered = function.queueInterrupt(queue) })
    pumps[queue] = pump
    if result == .reschedule || result == .waiting { host.schedule(queue: queue) }
    return result != .broken && delivered
  }

  func displayInfoChanged() -> Bool {
    events |= 1
    guard let function else { return false }
    return function.configChanged()
  }

  private func configuration() -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 16)
    for index in 0..<4 {
      bytes[index] = UInt8(truncatingIfNeeded: events >> (index * 8))
      bytes[8 + index] = UInt8(truncatingIfNeeded: UInt64(controller.outputs.count) >> (index * 8))
    }
    return bytes
  }

  func readConfig(offset: Int, width: Int) -> UInt64? {
    let bytes = configuration()
    guard [1, 2, 4, 8].contains(width), offset >= 0, offset + width <= bytes.count
    else { return nil }
    var result: UInt64 = 0
    for byte in 0..<width {
      result |= UInt64(bytes[offset + byte]) << (byte * 8)
    }
    return result
  }

  func writeConfig(offset: Int, width: Int, value: UInt64) -> Bool {
    // events_clear is one atomic little-endian 32-bit write. Fragmentary
    // writes cannot represent a committed clear and are rejected.
    guard offset == 4, width == 4, value <= UInt64(UInt32.max) else { return false }
    events &= ~UInt32(value)
    return true
  }

  // The host display service's half is not part of a queue record: an
  // image's pixels are copies a guest can diverge from their backing memory
  // after every transfer, so no later device state reconstructs them, and a
  // committed scanout or cursor position is the service's state alone. The
  // exact conservative boundary, as for sound (VM-067), is the machine on
  // which the service can hold nothing: no image exists and no scanout or
  // cursor command has committed. The record then carries the transport
  // queues and the pending display-information events, which are the whole
  // guest-visible state of such a device.
  func stoppedState() -> [UInt8]? {
    guard controller.images.isEmpty, !controller.hostDisplayStateCommitted,
      stoppedMasterMatches(master, function: function)
    else { return nil }
    var out = StateWriter()
    out.put(counted: encodeQueues(pumps, master: master))
    out.put(UInt64(events), 4)
    return out.bytes
  }

  func restoreStoppedState(_ bytes: [UInt8], queues: [SplitQueueLayout]) -> Bool {
    var input = StateReader(bytes)
    let positions = input.counted()
    let recordedEvents = input.take(4)
    // Only the display-information bit exists in this profile's events; a
    // record carrying any other bit is not one this device could produce.
    guard input.finished, recordedEvents & ~1 == 0, controller.images.isEmpty,
      !controller.hostDisplayStateCommitted, pumps.allSatisfy({ $0 == nil }),
      let decoded = decodeQueues(positions, count: 2, layouts: queues),
      stoppedMasterMatches(decoded.master, function: function)
    else { return false }
    for (queue, position) in decoded.queues.enumerated() {
      guard let position else { continue }
      guard pin(queue: queue, layout: queues[queue]) else {
        _ = reset()
        return false
      }
      pumps[queue]?.nextAvail = position.nextAvail
      pumps[queue]?.nextUsed = position.nextUsed
      pumps[queue]?.broken = position.broken
    }
    events = UInt32(truncatingIfNeeded: recordedEvents)
    return setBusMaster(decoded.master)
  }

  func inject(message: UInt64, data: UInt32) -> Bool {
    host.inject(message: message, data: data)
  }
  func setINTx(asserted: Bool) { host.setINTx(asserted: asserted) }
}
