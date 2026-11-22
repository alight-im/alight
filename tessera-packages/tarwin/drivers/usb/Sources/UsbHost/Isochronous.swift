import TarwinDeviceKit

// Isochronous transfers (DeviceKit.md section 10.2). A transfer is a run of
// packets, one per service interval, each its own transfer descriptor that
// reports its own outcome: isochronous data is never retried, an endpoint
// never halts, and a packet the controller could not schedule is `missed`.

extension TRBType {
  static let isochronous: UInt32 = 5
}
extension Completion {
  static let missedService: UInt32 = 23
}

extension XHCIController {
  /// Queues an isochronous transfer of `packetBytes.count` packets, sent or
  /// received in consecutive service intervals starting as soon as the
  /// controller can schedule them. For OUT, `data` holds the packets one
  /// after another; for IN, each packet may bring up to its length. The
  /// completion comes back from `service()` carrying `tag` once the last
  /// packet's interval has passed, with every packet's outcome.
  public func submitIsochronous(
    slot: UInt8, endpoint: UInt8, _ data: UsbTransferData, packetBytes: [Int], tag: UInt64
  ) -> Result<Void, DriverError> {
    guard let slot = slots[slot] else { return .failure(.deviceRemoved) }
    do throws(DriverError) {
      try enqueueIsochronous(slot, endpoint: endpoint, data: data, packetBytes: packetBytes, tag: tag)
      return .success(())
    } catch { return .failure(error) }
  }

  private func enqueueIsochronous(
    _ slot: Slot, endpoint: UInt8, data: UsbTransferData, packetBytes: [Int], tag: UInt64
  ) throws(DriverError) {
    let dci = Self.dci(endpoint)
    guard dci != 1, var ring = slot.rings[dci], let description = slot.endpoints[endpoint & 0x8f],
      description.transferType == .isochronous
    else { throw .invalidRequest("not an isochronous endpoint") }
    let length: Int
    let isInput: Bool
    switch data {
    case .input(let count):
      length = count
      isInput = true
    case .output(let bytes):
      length = bytes.count
      isInput = false
    }
    guard description.isInput == isInput else {
      throw .invalidRequest("transfer direction does not match the endpoint")
    }
    let (burst, payload) = Self.serviceShape(description, speed: slot.speed)
    guard !packetBytes.isEmpty, packetBytes.count <= UsbHostLimits.isochronousPackets else {
      throw .invalidRequest("isochronous transfer has an impossible packet count")
    }
    // Lay the packets out so that none crosses a 64 KiB boundary: each is
    // then one TRB, and its event's residual is the packet's own.
    var packets: [IsochronousPacket] = []
    packets.reserveCapacity(packetBytes.count)
    var dataOffset = 0
    var bufferOffset = 0
    for bytes in packetBytes {
      guard bytes >= 0, bytes <= Int(payload), bytes <= 0xffff else {
        throw .invalidRequest("packet exceeds what the endpoint moves in one service interval")
      }
      if bufferOffset >> 16 != (bufferOffset + max(bytes, 1) - 1) >> 16 {
        bufferOffset = (bufferOffset + 0xffff) & ~0xffff
      }
      packets.append(
        IsochronousPacket(bufferOffset: bufferOffset, dataOffset: dataOffset, length: bytes))
      dataOffset += bytes
      bufferOffset += bytes
    }
    guard dataOffset == length, length <= UsbHostLimits.transferBytes else {
      throw .invalidRequest("packet lengths do not add up to the transfer")
    }
    guard ring.hasRoom(packets.count) else { throw .outOfMemory }
    let (buffer, bufferBytes) = try takeBuffer(bufferOffset)
    if case .output(let bytes) = data, !bytes.isEmpty {
      var image = bytes
      if bufferOffset != length {
        image = [UInt8](repeating: 0, count: bufferOffset)
        for packet in packets where packet.length > 0 {
          image.replaceSubrange(
            packet.bufferOffset..<packet.bufferOffset + packet.length,
            with: bytes[packet.dataOffset..<packet.dataOffset + packet.length])
        }
      }
      if case .failure(let error) = memory.write(buffer, image) {
        releaseBuffer(buffer, bufferBytes)
        throw error
      }
    }
    let perPacket = max(1, UInt32(description.maxPacketBytes))
    var index: [UInt64: Int] = [:]
    var last: UInt64 = 0
    do throws(DriverError) {
      for (position, packet) in packets.enumerated() {
        // Transfer burst count and the packets in the last burst (xHCI 1.2
        // section 4.11.2.3), so the controller splits the packet as the
        // device expects.
        let count = max(1, (UInt32(packet.length) + perPacket - 1) / perPacket)
        let bursts = (count + burst) / (burst + 1) - 1
        let remainder = count % (burst + 1)
        let lastBurst = remainder == 0 ? burst : remainder - 1
        last = try ring.push(
          TRB(
            parameter: buffer + UInt64(packet.bufferOffset), status: UInt32(packet.length),
            type: TRBType.isochronous,
            flags: 1 << 5 | (isInput ? 1 << 2 : 0) | (bursts & 3) << 7 | (lastBurst & 0xf) << 16
              | 1 << 31), chain: false, memory: memory)
        index[last] = position
      }
    } catch {
      releaseBuffer(buffer, bufferBytes)
      dead = true
      throw error
    }
    slot.rings[dci] = ring
    let id = nextTransfer
    nextTransfer += 1
    slot.pending[dci, default: []].append(
      PendingTransfer(
        id: id, tag: tag, synchronous: false, endpoint: endpoint, isInput: isInput,
        isControl: false, buffer: buffer, bufferBytes: bufferBytes, length: length, dataTRBs: [],
        lastTRB: last, setupTRB: nil, trbCount: packets.count, shortTransferred: nil,
        packets: packets, packetIndex: index))
    try write32(doorbells + 4 * UInt64(slot.id), UInt32(dci))
  }

  /// A transfer event naming packet `packet` of the transfer at `position`
  /// in the endpoint's queue.
  func isochronousEvent(
    _ slot: Slot, dci: UInt8, position: Int, packet: Int, code: UInt32, residual: Int,
    microframe: UInt64
  ) throws(DriverError) {
    // The bus runs in order: whatever lies before this packet without an
    // outcome was skipped. Earlier transfers are over.
    if position > 0 {
      let skipped = Array(slot.pending[dci]![..<position])
      slot.pending[dci]!.removeFirst(position)
      for transfer in skipped {
        try finish(transfer, slot: slot, dci: dci, status: .completed, moved: 0, microframe: microframe)
      }
    }
    var transfer = slot.pending[dci]![0]
    for earlier in 0..<packet where transfer.packets[earlier].status == nil {
      transfer.packets[earlier].status = .missed
    }
    let length = transfer.packets[packet].length
    let moved = length - min(residual, length)
    var stopped = false
    switch code {
    case Completion.success, Completion.shortPacket:
      transfer.packets[packet].status = .completed
      transfer.packets[packet].moved = moved
    case Completion.missedService:
      transfer.packets[packet].status = .missed
    case Completion.babble:
      transfer.packets[packet].status = .babble
    case Completion.transaction:
      transfer.packets[packet].status = .transactionError
    case Completion.stopped, Completion.stoppedLengthInvalid:
      // The endpoint was stopped inside this packet; whoever stopped it
      // completes the transfer.
      transfer.packets[packet].status = .cancelled
      if code == Completion.stopped { transfer.packets[packet].moved = moved }
      stopped = true
    default:
      transfer.packets[packet].status = .controller(code)
    }
    if packet == transfer.packets.count - 1, !stopped {
      slot.pending[dci]!.removeFirst()
      try finish(transfer, slot: slot, dci: dci, status: .completed, moved: 0, microframe: microframe)
    } else {
      slot.pending[dci]![0] = transfer
    }
  }
}
