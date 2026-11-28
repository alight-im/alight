import TarwinBlockWire

/// Serves the Tarwin block driver protocol against a hosted disk image.
/// tarwind gives it each request and the private snapshot of its DMA vector
/// list; `map` turns one granted range (address, bytes, deviceWrites),
/// including the vector list itself, into host memory already pinned for
/// that direction, or nil to refuse. The driver still validates the complete
/// wire shape before touching memory: a kernel boundary and a device must
/// each be able to stand behind the same refusal.
public final class HostedBlockDriver: @unchecked Sendable {
  public let device: HostedBlockDevice
  public let limits: BlockLimits
  public typealias Map = (UInt64, UInt64, Bool) -> UnsafeMutableRawBufferPointer?

  private enum TransferResult {
    case ok, unsupported, media
  }

  public init(device: HostedBlockDevice, maxVectors: UInt32 = 256) {
    self.device = device
    limits = BlockLimits(
      capacity: device.blocks, blockBytes: UInt32(HostedBlockDevice.blockBytes),
      maxVectors: maxVectors, flush: true, fua: true, discard: !device.readOnly,
      zero: !device.readOnly, readOnly: device.readOnly)!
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
    case .zero: return device.zero(r.lba, count: r.blocks) ? .ok : .media
    case .read, .write, .fua:
      guard vectors.count == Int(r.payload.vectors), validVectors(r, vectors, map)
      else { return .unsupported }
      let blockBytes = UInt64(HostedBlockDevice.blockBytes)
      var wholeBlocks = true
      for vector in vectors {
        wholeBlocks = wholeBlocks && UInt64(vector.bytes) % blockBytes == 0
      }
      let transferred =
        wholeBlocks
        ? transferWholeBlocks(r, vectors, map) : transferSplitVectors(r, vectors, map)
      guard transferred == .ok else { return transferred == .media ? .media : .unsupported }
      if r.op == .fua && !device.flush() { return .media }
      return .ok
    default: return .unsupported
    }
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

  /// Fast path for the ordinary kernel submission, whose vector boundaries
  /// already fall on blocks. Each vector then names a contiguous run of the
  /// image and no staging copy is needed.
  private func transferWholeBlocks(
    _ r: BlockRequest, _ vectors: UnsafeBufferPointer<BlockDmaVector>, _ map: Map
  ) -> TransferResult {
    let blockBytes = UInt64(HostedBlockDevice.blockBytes)
    var lba = r.lba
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
        if current == nil {
          guard let memory = map(vector.address, UInt64(vector.bytes), r.op == .read),
            memory.count == Int(vector.bytes)
          else { return .unsupported }
          current = memory
        }
        guard let memory = current, let memoryBase = memory.baseAddress else { return .unsupported }
        let amount = min(Int(vector.bytes) - vectorOffset, blockBytes - done)
        if r.op == .read {
          UnsafeMutableRawBufferPointer(start: memoryBase + vectorOffset, count: amount)
            .copyMemory(from: UnsafeRawBufferPointer(start: stageBase + done, count: amount))
        } else {
          UnsafeMutableRawBufferPointer(start: stageBase + done, count: amount)
            .copyMemory(from: UnsafeRawBufferPointer(start: memoryBase + vectorOffset, count: amount))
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
