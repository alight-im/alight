import TarwinBlockWire
import TarwinIPC

/// The device-DMA interface a hosted composition wires beneath the block
/// driver. `deviceRead` copies client memory at an I/O virtual address into
/// the supplied buffer (a transfer toward the device); `deviceWrite` copies
/// the supplied bytes into client memory (a transfer from the device). Each
/// returns the bytes moved, ending short at the first translation or access
/// refusal. The driver requires the whole requested count before it treats a
/// vector as present.
public struct HostedBlockDma {
  public typealias Read = (UInt64, UnsafeMutableRawBufferPointer) -> Int
  public typealias Write = (UInt64, UnsafeRawBufferPointer) -> Int

  public let deviceRead: Read
  public let deviceWrite: Write

  public init(deviceRead: @escaping Read, deviceWrite: @escaping Write) {
    self.deviceRead = deviceRead
    self.deviceWrite = deviceWrite
  }
}

/// Serves the Tarwin block driver protocol against a hosted disk image.
/// tarwind gives it each request and the private snapshot of its DMA vector
/// list; `map` turns one granted range (address, bytes, deviceWrites),
/// including the vector list itself, into host memory already pinned for
/// that direction, or nil to refuse. The driver still validates the complete
/// wire shape before touching memory: a kernel boundary and a device must
/// each be able to stand behind the same refusal. Where `dma` is supplied,
/// client-memory movement itself goes through that device-DMA unit rather
/// than dereferencing the validation evidence, so exact IOMMU direction and
/// invalidation behaviour is part of the served request.
public final class HostedBlockDriver: @unchecked Sendable {
  public let device: HostedBlockDevice
  public let limits: BlockLimits
  public let dma: HostedBlockDma?
  public typealias Map = (UInt64, UInt64, Bool) -> UnsafeMutableRawBufferPointer?

  private enum TransferResult {
    case ok, unsupported, media
  }

  public init(device: HostedBlockDevice, maxVectors: UInt32 = 256, dma: HostedBlockDma? = nil) {
    self.device = device
    self.dma = dma
    limits = BlockLimits(
      capacity: device.blocks, blockBytes: UInt32(HostedBlockDevice.blockBytes),
      maxVectors: maxVectors, flush: true, fua: true,
      discard: !device.readOnly && device.zoneBlocks == 0,
      zero: !device.readOnly, readOnly: device.readOnly,
      atomicUnit: device.readOnly ? 0 : device.atomicUnit,
      zoneBlocks: device.zoneBlocks,
      physicalBlockBytes: UInt32(HostedBlockDevice.blockBytes),
      optimalTransferBlocks: min(128, device.blocks),
      writeCache: .writeBack,
      zoneModel: device.zoneBlocks == 0 ? .none : .hostManaged,
      inlineEncryption: .none, inlineKeySlots: 0)!
  }

  /// A truthful hosted health report for generation `generation`. A sparse
  /// host file has no physical wear counter, no media temperature sensor, no
  /// device media-error counter and no embedded self-test. The report says so
  /// with the wire's unknown sentinels rather than manufacturing healthy
  /// physical evidence from successful file I/O.
  public func health(generation: UInt64) -> BlockDeviceHealth? {
    BlockDeviceHealth(
      generation: generation, wearMilliPercent: .max, temperatureMilliKelvin: 0,
      mediaErrors: .max, selfTest: .unknown)
  }

  /// The canonical control-plane registration of this hosted device when the
  /// composition wires `queueCount` ring pairs at `queueDepth` each. The media
  /// features and geometry come only from the driver's validated limits, so a
  /// scheduler built from the returned registration cannot drift from the
  /// shape this driver enforces on the wire.
  public func registration(queueCount: UInt32, queueDepth: UInt32) -> BlockDeviceRegistration? {
    BlockDeviceRegistration(limits: limits, queueCount: queueCount, queueDepth: queueDepth)
  }

  public func serve(
    _ r: BlockRequest, vectors: UnsafeBufferPointer<BlockDmaVector>, map: Map
  ) -> BlockCompletion {
    BlockCompletion(id: r.id, epoch: r.epoch, queue: r.queue, status: run(r, vectors, map))
  }

  private func run(
    _ r: BlockRequest, _ vectors: UnsafeBufferPointer<BlockDmaVector>, _ map: Map
  ) -> BlockStatus {
    guard limits.supports(r) else { return .unsupported }
    switch r.op {
    case .flush: return device.flush() ? .ok : .media
    case .discard: return device.discard(r.lba, count: r.blocks) ? .ok : .media
    case .zero:
      var zonedWrite = false
      if device.zoneBlocks != 0 {
        switch device.zoneWriteIntent(lba: r.lba, count: r.blocks, requestID: r.id, epoch: r.epoch) {
        case .unsupported: return .unsupported
        case .duplicate:
          switch verifyZonedZeroDuplicate(r) {
          case .ok: return .ok
          case .unsupported: return .unsupported
          case .media: return .media
          }
        case .write: zonedWrite = true
        }
      }
      guard device.zero(r.lba, count: r.blocks) else { return .media }
      if zonedWrite,
        !device.finishZoneWrite(lba: r.lba, count: r.blocks, requestID: r.id, epoch: r.epoch)
      { return .media }
      return .ok
    case .zone:
      switch device.zone(r.lba, count: r.blocks, action: r.payload.zone) {
      case .ok: return .ok
      case .unsupported: return .unsupported
      case .media: return .media
      }
    case .read, .write, .fua, .atomic:
      guard vectors.count == Int(r.payload.vectors), validVectors(r, vectors, map)
      else { return .unsupported }
      var zonedWrite = false
      if device.zoneBlocks != 0 && r.op != .read {
        switch device.zoneWriteIntent(lba: r.lba, count: r.blocks, requestID: r.id, epoch: r.epoch) {
        case .unsupported: return .unsupported
        case .duplicate:
          // Identity and end-of-pointer position are replay evidence only
          // when the payload is byte-identical. Identical bytes are already
          // the result the write asked for, while different bytes remain the
          // random rewrite that zoned media must refuse.
          switch verifyZonedDuplicate(r, vectors, map) {
          case .ok:
            // A forced-unit-access replay must repeat its durable barrier even
            // though the data transfer itself is already complete; the lost
            // completion may have happened before the original barrier.
            return r.op != .fua || device.flush() ? .ok : .media
          case .unsupported: return .unsupported
          case .media: return .media
          }
        case .write: zonedWrite = true
        }
      }
      let transferred: TransferResult
      if r.op == .atomic {
        transferred = transferAtomic(r, vectors, map)
      } else {
        let blockBytes = UInt64(HostedBlockDevice.blockBytes)
        var wholeBlocks = true
        for vector in vectors {
          wholeBlocks = wholeBlocks && UInt64(vector.bytes) % blockBytes == 0
        }
        transferred =
          wholeBlocks
          ? transferWholeBlocks(r, vectors, map) : transferSplitVectors(r, vectors, map)
      }
      guard transferred == .ok else { return transferred == .media ? .media : .unsupported }
      if zonedWrite,
        !device.finishZoneWrite(lba: r.lba, count: r.blocks, requestID: r.id, epoch: r.epoch)
      { return .media }
      if r.op == .fua && !device.flush() { return .media }
      return .ok
    }
  }

  /// Decode one wire request record, snapshot its vector list once and serve
  /// exactly that snapshot. Nil means the record itself was malformed: it has
  /// no trusted request identity to answer. A valid request whose vector list
  /// cannot be read, or whose elements violate the wire shape, receives an
  /// unsupported completion rather than partial media access.
  public func serveRecord(
    _ record: borrowing RingRecord, epoch: UInt64, queue: UInt32, map: Map
  ) -> BlockCompletion? {
    guard let request = BlockRequest(record: record, epoch: epoch, queue: queue) else { return nil }
    return BlockCompletion(
      id: request.id, epoch: request.epoch, queue: request.queue,
      status: serveValidRequest(request, map: map))
  }

  /// Serve one already decoded, epoch/queue-authenticated wire request and
  /// return only its media status. This is the backend boundary used by
  /// `BlockDriverRingPair`: the ring owner constructs completion identity
  /// from the request, while this operation owns exactly one snapshot of the
  /// vector list and all media effects. Unsupported shape, unreadable vector
  /// memory or invalid grants are ordinary `.unsupported` media status, never
  /// a silently dropped request.
  public func serveValidRequest(_ request: BlockRequest, map: Map) -> BlockStatus {
    // Bound the vector count by registration before allocating or copying the
    // list snapshot; the complete validation in `run` then rechecks shape.
    guard limits.supports(request) else { return .unsupported }
    switch request.op {
    case .read, .write, .fua, .atomic:
      guard let vectors = snapshotVectors(of: request, map: map) else { return .unsupported }
      return vectors.withUnsafeBufferPointer { run(request, $0, map) }
    default:
      return run(
        request, UnsafeBufferPointer<BlockDmaVector>(start: nil, count: 0), map)
    }
  }

  /// Copy the pinned vector list before inspecting it. The list is shared
  /// memory, so every field comes from this one private copy; in particular
  /// the reserved u32 of every element must be zero before the logical
  /// vectors can be trusted by the grant validation below.
  private func snapshotVectors(
    of request: BlockRequest, map: Map
  ) -> [BlockDmaVector]? {
    let listBytes64 = UInt64(request.payload.vectors) * 16
    guard listBytes64 <= UInt64(Int.max) else { return nil }
    let listBytes = Int(listBytes64)
    let wire: [UInt8]
    if let dma {
      var copied = [UInt8](repeating: 0, count: listBytes)
      let moved = copied.withUnsafeMutableBytes {
        dma.deviceRead(request.payload.list, $0)
      }
      guard moved == listBytes else { return nil }
      wire = copied
    } else {
      guard let memory = map(request.payload.list, listBytes64, false), memory.count == listBytes
      else { return nil }
      wire = Array(UnsafeRawBufferPointer(memory))
    }
    var vectors: [BlockDmaVector] = []
    vectors.reserveCapacity(Int(request.payload.vectors))
    for index in 0..<Int(request.payload.vectors) {
      let at = index * 16
      var address: UInt64 = 0
      for byte in 0..<8 { address |= UInt64(wire[at + byte]) << UInt64(byte * 8) }
      var bytes: UInt32 = 0
      for byte in 0..<4 { bytes |= UInt32(wire[at + 8 + byte]) << UInt32(byte * 8) }
      var reserved: UInt32 = 0
      for byte in 0..<4 { reserved |= UInt32(wire[at + 12 + byte]) << UInt32(byte * 8) }
      guard reserved == 0 else { return nil }
      vectors.append(BlockDmaVector(address: address, bytes: bytes))
    }
    return vectors
  }

  /// The exact grant validation of the wire contract. `map` is the host
  /// kernel's evidence that a range is pinned in the right direction; asking
  /// it here also proves the vector-list grant rather than trusting the
  /// private snapshot's provenance. Disjointness matters even in user space:
  /// overlapping ranges would let one logical byte be written from, or read
  /// into, two different positions of the client's memory image.
  private func validVectors(
    _ r: BlockRequest, _ vectors: UnsafeBufferPointer<BlockDmaVector>, _ map: Map
  ) -> Bool {
    let scratch = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: vectors.count)
    defer { scratch.deallocate() }
    let validate: (UInt64, UInt64, Bool) -> Bool = { address, bytes, deviceWrites in
      guard bytes <= UInt64(Int.max), let memory = map(address, bytes, deviceWrites),
        memory.count == Int(bytes)
      else { return false }
      return true
    }
    return limits.checkDisjointVectors(
      r, snapshot: vectors, scratch: scratch, validate: validate)
  }

  /// Verify the duplicate edge of a write-zeroes operation. Zero output is
  /// deterministic, so the medium itself carries enough evidence: every
  /// block of the range must still read as zero before the replay can be
  /// acknowledged without moving the write pointer again.
  private func verifyZonedZeroDuplicate(_ r: BlockRequest) -> TransferResult {
    let blockBytes = HostedBlockDevice.blockBytes
    let block = UnsafeMutableRawBufferPointer.allocate(byteCount: blockBytes, alignment: 4096)
    defer { block.deallocate() }
    for index in 0..<Int(r.blocks) {
      guard device.read(r.lba + UInt64(index), into: block) else { return .media }
      if block.contains(where: { $0 != 0 }) { return .unsupported }
    }
    return .ok
  }

  /// Verify that a zoned end-of-write-pointer operation is the byte-exact
  /// replay of the transfer already on the medium. This runs only on the
  /// rare duplicate edge, never on the sequential fast path. The comparison
  /// follows the logical vector order one image block at a time through two
  /// bounded staging buffers, so split vectors and DMA-unit memory obey the
  /// same byte order and access direction as the original transfer.
  private func verifyZonedDuplicate(
    _ r: BlockRequest, _ vectors: UnsafeBufferPointer<BlockDmaVector>, _ map: Map
  ) -> TransferResult {
    let blockBytes = HostedBlockDevice.blockBytes
    let media = UnsafeMutableRawBufferPointer.allocate(byteCount: blockBytes, alignment: 4096)
    let client = UnsafeMutableRawBufferPointer.allocate(byteCount: blockBytes, alignment: 4096)
    defer {
      media.deallocate()
      client.deallocate()
    }
    guard media.baseAddress != nil, let clientBase = client.baseAddress
    else { return .unsupported }
    var vectorIndex = 0
    var vectorOffset = 0
    var current: UnsafeMutableRawBufferPointer?
    for block in 0..<Int(r.blocks) {
      let lba = r.lba + UInt64(block)
      guard device.read(lba, into: media) else { return .media }
      var done = 0
      while done < blockBytes {
        if vectorIndex < vectors.count, vectorOffset == Int(vectors[vectorIndex].bytes) {
          vectorIndex += 1
          vectorOffset = 0
          current = nil
        }
        guard vectorIndex < vectors.count else { return .unsupported }
        let vector = vectors[vectorIndex]
        if dma == nil, current == nil {
          guard let memory = map(vector.address, UInt64(vector.bytes), false),
            memory.count == Int(vector.bytes)
          else { return .unsupported }
          current = memory
        }
        let amount = min(Int(vector.bytes) - vectorOffset, blockBytes - done)
        if let dma {
          let moved = dma.deviceRead(
            vector.address + UInt64(vectorOffset),
            UnsafeMutableRawBufferPointer(start: clientBase + done, count: amount))
          guard moved == amount else { return .unsupported }
        } else {
          guard let memory = current, let memoryBase = memory.baseAddress else { return .unsupported }
          UnsafeMutableRawBufferPointer(start: clientBase + done, count: amount)
            .copyMemory(from: UnsafeRawBufferPointer(start: memoryBase + vectorOffset, count: amount))
        }
        vectorOffset += amount
        done += amount
      }
      for index in 0..<blockBytes where media[index] != client[index] {
        return .unsupported
      }
    }
    return .ok
  }

  /// One atomic unit. The vectors are gathered in their logical order into
  /// one contiguous staging buffer — the unit is at most a small bounded
  /// number of blocks and the journal wants exactly one contiguous image —
  /// and the device performs the crash-atomic write. The gather copies in
  /// the same byte order the split-vector path preserves, so a vector
  /// boundary anywhere inside the unit cannot reorder the payload. The
  /// journal sequence ends on durable storage, so no separate flush follows.
  private func transferAtomic(
    _ r: BlockRequest, _ vectors: UnsafeBufferPointer<BlockDmaVector>, _ map: Map
  ) -> TransferResult {
    let total = Int(r.blocks) * HostedBlockDevice.blockBytes
    let stage = UnsafeMutableRawBufferPointer.allocate(byteCount: total, alignment: 4096)
    defer { stage.deallocate() }
    guard let stageBase = stage.baseAddress else { return .unsupported }
    var done = 0
    for vector in vectors {
      let count = Int(vector.bytes)
      if let dma {
        let moved = dma.deviceRead(
          vector.address,
          UnsafeMutableRawBufferPointer(start: stageBase + done, count: count))
        guard moved == count else { return .unsupported }
      } else {
        guard let memory = map(vector.address, UInt64(vector.bytes), false),
          memory.count == count, let memoryBase = memory.baseAddress
        else { return .unsupported }
        UnsafeMutableRawBufferPointer(start: stageBase + done, count: count)
          .copyMemory(from: UnsafeRawBufferPointer(start: memoryBase, count: count))
      }
      done += count
    }
    guard done == total else { return .unsupported }
    return device.writeAtomic(r.lba, from: .init(stage)) ? .ok : .media
  }

  /// Fast path for the ordinary kernel submission, whose vector boundaries
  /// already fall on blocks. Without a DMA unit each vector names a
  /// contiguous run of the image and no staging copy is needed. Through a
  /// unit, one bounded staging run still moves whole blocks at a time while
  /// the unit performs every client-memory access.
  private func transferWholeBlocks(
    _ r: BlockRequest, _ vectors: UnsafeBufferPointer<BlockDmaVector>, _ map: Map
  ) -> TransferResult {
    let blockBytes = UInt64(HostedBlockDevice.blockBytes)
    var lba = r.lba
    if dma != nil { return transferDmaWholeBlocks(r, vectors) }
    for vector in vectors {
      guard let memory = map(vector.address, UInt64(vector.bytes), r.op == .read),
        memory.count == Int(vector.bytes)
      else { return .unsupported }
      let ok =
        r.op == .read
        ? device.read(lba, into: memory) : device.write(lba, from: .init(memory))
      guard ok else { return .media }
      lba += UInt64(vector.bytes) / blockBytes
    }
    return .ok
  }

  /// Whole-block transfer through the composition's DMA unit. The staging
  /// buffer is bounded independently of request size and always a whole
  /// number of image blocks; vector validation has already proved the total
  /// shape, so each chunk is exactly filled before the media access it
  /// feeds or drains.
  private func transferDmaWholeBlocks(
    _ r: BlockRequest, _ vectors: UnsafeBufferPointer<BlockDmaVector>
  ) -> TransferResult {
    guard let dma else { return .unsupported }
    let blockBytes = HostedBlockDevice.blockBytes
    var largestVector = 0
    for vector in vectors { largestVector = max(largestVector, Int(vector.bytes)) }
    let chunkBytes = min(1 << 20, largestVector)
    guard chunkBytes > 0 else { return .unsupported }
    let stage = UnsafeMutableRawBufferPointer.allocate(byteCount: chunkBytes, alignment: 4096)
    defer { stage.deallocate() }
    guard let stageBase = stage.baseAddress else { return .unsupported }
    var lba = r.lba
    for vector in vectors {
      var done = 0
      while done < Int(vector.bytes) {
        let amount = min(chunkBytes, Int(vector.bytes) - done)
        guard amount % blockBytes == 0 else { return .unsupported }
        let address = vector.address + UInt64(done)
        let chunk = UnsafeMutableRawBufferPointer(start: stageBase, count: amount)
        if r.op == .read {
          guard device.read(lba, into: chunk) else { return .media }
          let moved = dma.deviceWrite(address, UnsafeRawBufferPointer(chunk))
          guard moved == amount else { return .unsupported }
        } else {
          let moved = dma.deviceRead(address, chunk)
          guard moved == amount else { return .unsupported }
          guard device.write(lba, from: UnsafeRawBufferPointer(chunk)) else { return .media }
        }
        done += amount
        lba += UInt64(amount / blockBytes)
      }
    }
    return .ok
  }

  /// General scatter/gather path. Vector boundaries are wire-level byte
  /// ranges and need not coincide with image blocks, so a vector can start
  /// or end inside a block. Move one block at a time through one-block scratch,
  /// preserving the logical byte order of the vector list exactly; ordinary
  /// block-aligned requests keep the direct path above.
  private func transferSplitVectors(
    _ r: BlockRequest, _ vectors: UnsafeBufferPointer<BlockDmaVector>, _ map: Map
  ) -> TransferResult {
    let blockBytes = HostedBlockDevice.blockBytes
    let stage = UnsafeMutableRawBufferPointer.allocate(byteCount: blockBytes, alignment: 16)
    defer { stage.deallocate() }
    guard let stageBase = stage.baseAddress else { return .unsupported }
    var vectorIndex = 0
    var vectorOffset = 0
    var current: UnsafeMutableRawBufferPointer?
    for block in 0..<Int(r.blocks) {
      let lba = r.lba + UInt64(block)
      if r.op == .read {
        guard device.read(lba, into: stage) else { return .media }
      }
      var done = 0
      while done < blockBytes {
        if vectorIndex < vectors.count, vectorOffset == Int(vectors[vectorIndex].bytes) {
          vectorIndex += 1
          vectorOffset = 0
          current = nil
        }
        guard vectorIndex < vectors.count else { return .unsupported }
        let vector = vectors[vectorIndex]
        if dma == nil, current == nil {
          guard let memory = map(vector.address, UInt64(vector.bytes), r.op == .read),
            memory.count == Int(vector.bytes)
          else { return .unsupported }
          current = memory
        }
        let amount = min(Int(vector.bytes) - vectorOffset, blockBytes - done)
        if let dma {
          let address = vector.address + UInt64(vectorOffset)
          if r.op == .read {
            let moved = dma.deviceWrite(
              address, UnsafeRawBufferPointer(start: stageBase + done, count: amount))
            guard moved == amount else { return .unsupported }
          } else {
            let moved = dma.deviceRead(
              address, UnsafeMutableRawBufferPointer(start: stageBase + done, count: amount))
            guard moved == amount else { return .unsupported }
          }
        } else {
          guard let memory = current, let memoryBase = memory.baseAddress else { return .unsupported }
          if r.op == .read {
            UnsafeMutableRawBufferPointer(start: memoryBase + vectorOffset, count: amount)
              .copyMemory(from: UnsafeRawBufferPointer(start: stageBase + done, count: amount))
          } else {
            UnsafeMutableRawBufferPointer(start: stageBase + done, count: amount)
              .copyMemory(from: UnsafeRawBufferPointer(start: memoryBase + vectorOffset, count: amount))
          }
        }
        vectorOffset += amount
        done += amount
      }
      if r.op != .read {
        guard device.write(lba, from: .init(stage)) else { return .media }
      }
    }
    return .ok
  }
}
