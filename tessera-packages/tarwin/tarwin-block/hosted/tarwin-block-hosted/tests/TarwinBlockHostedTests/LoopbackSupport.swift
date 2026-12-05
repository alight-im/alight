import TarwinBlock
import TarwinBlockWire
import TarwinDevice
import TarwinIPC

@testable import TarwinBlockHosted

/// Caller-pinned memory standing in for the client's granted DMA regions:
/// data buffers and the wire-format vector lists that name them. The map
/// closure the driver validates against resolves exactly these regions, so
/// a range the test never granted is refused the way the composition's
/// pinning layer would refuse it.
final class LoopbackMemory {
  private var regions: [UnsafeMutableRawBufferPointer] = []

  func allocate(bytes: Int, alignment: Int = 4096) -> UnsafeMutableRawBufferPointer {
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: alignment)
    regions.append(buffer)
    return buffer
  }

  /// Write one vector list in wire format into its own pinned region and
  /// return its base address as the list IOVA the payload carries.
  func vectorList(_ vectors: [(address: UInt64, bytes: UInt32)]) -> UInt64 {
    let list = allocate(bytes: vectors.count * 16, alignment: 16)
    for (index, vector) in vectors.enumerated() {
      let at = index * 16
      for byte in 0..<8 {
        list[at + byte] = UInt8(truncatingIfNeeded: vector.address >> (byte * 8))
      }
      for byte in 0..<4 {
        list[at + 8 + byte] = UInt8(truncatingIfNeeded: vector.bytes >> (byte * 8))
        list[at + 12 + byte] = 0
      }
    }
    return UInt64(UInt(bitPattern: list.baseAddress!))
  }

  func map(_ address: UInt64, _ bytes: UInt64, _ deviceWrites: Bool)
    -> UnsafeMutableRawBufferPointer?
  {
    guard bytes <= UInt64(Int.max) else { return nil }
    for region in regions {
      if UInt64(UInt(bitPattern: region.baseAddress!)) == address && region.count == Int(bytes) {
        return region
      }
    }
    return nil
  }

  deinit {
    for region in regions { region.deallocate() }
  }
}

struct LoopbackRings: ~Copyable {
  var requestWriter: RingEndpoint
  var requestReader: RingEndpoint
  var replyWriter: RingEndpoint
  var replyReader: RingEndpoint

  init?(memory: UnsafeMutableRawBufferPointer) {
    guard let mapping = IoRingMapping(initializing: memory, count: 64, stride: 64),
      let requestWriter = mapping.endpoint(completion: false, producer: true),
      let requestReader = mapping.endpoint(completion: false, producer: false),
      let replyWriter = mapping.endpoint(completion: true, producer: true),
      let replyReader = mapping.endpoint(completion: true, producer: false)
    else { return nil }
    self.requestWriter = requestWriter
    self.requestReader = requestReader
    self.replyWriter = replyWriter
    self.replyReader = replyReader
  }
}

func makeSlots(_ count: Int) -> UnsafeMutableBufferPointer<BlockSlot> {
  let slots = UnsafeMutableBufferPointer<BlockSlot>.allocate(capacity: count)
  for index in slots.indices { slots.baseAddress!.advanced(by: index).initialize(to: BlockSlot()) }
  return slots
}

/// Construct the test scheduler through the same canonical registration a
/// hosted composition hands to its control plane. The queue count and depth
/// are the ring fanout the test wires; every media feature and limit comes
/// from the driver under test rather than a second hand-written copy.
func makeRegisteredQueue(
  driver: HostedBlockDriver, queueCount: UInt32, pendingLimit: Int, depth: UInt32,
  slots: UnsafeMutableBufferPointer<BlockSlot>
) -> BlockQueue? {
  driver.registration(queueCount: queueCount, queueDepth: depth)?
    .makeQueue(pendingLimit: pendingLimit, slots: slots)
}

func makeRegisteredPortQueue(
  driver: HostedBlockDriver, queueCount: UInt32, depth: UInt32,
  slots: UnsafeMutableBufferPointer<BlockSlot>
) -> PortBlockQueue? {
  driver.registration(queueCount: queueCount, queueDepth: depth)?
    .makePortQueue(slots: slots)
}
