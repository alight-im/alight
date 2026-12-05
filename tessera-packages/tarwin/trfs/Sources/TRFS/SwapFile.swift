import TarwinMM

// The swap file (Tarwin section 13.7): encrypted swap frames in the reserved
// extent of a TRFS file. The memory manager's ledger decides which slot a
// frame takes and encrypts it under the boot's swap key; this store decides
// where a slot lies on the volume and moves its bytes. A slot is a fixed run
// of sectors, so placing one is arithmetic and nothing is searched. Frames go
// through the volume's media, so on an encrypted volume the driver sees them
// encrypted a second time under the volume key, and on any volume it sees no
// plaintext. Nothing here is flushed or published: a swap frame is unreadable
// after the boot that wrote it.

/// Fixed-stride slots over one reserved extent. The mount owner serializes
/// the store with the volume. `staging` is pinned kernel memory of one slot's
/// length and is never driver memory.
@safe
public struct TrfsSwapStore {
  public let extent: TrfsExtent
  /// Slots the extent holds.
  public let slots: Int
  /// Sectors of one slot.
  public let stride: UInt64
  let staging: UnsafeMutableRawBufferPointer

  /// `slotBytes` is the longest frame a slot must hold; the stride is that
  /// rounded up to whole sectors.
  // Invariant: staging is pinned, sector-aligned and large enough; extent arithmetic stays in the reservation.
  @unsafe public init?(extent: TrfsExtent, slotBytes: Int, staging: UnsafeMutableRawBufferPointer) {
    guard slotBytes > 0, slotBytes <= Int.max - 4095, unsafe staging.baseAddress != nil else {
      return nil
    }
    let stride = UInt64((slotBytes + 4095) / 4096)
    let count = extent.sectors / stride
    guard staging.count == Int(stride) * 4096, count != 0, count <= UInt64(Int.max) else {
      return nil
    }
    self.extent = extent
    self.stride = stride
    self.slots = Int(count)
    unsafe self.staging = staging
  }

  /// Tell the device that no slot holds a frame. Called once per boot,
  /// before the first frame is written: what the last boot left in the
  /// extent is unreadable to this one, and a device that knows the sectors
  /// are free neither keeps nor moves them. Advisory; frames are not
  /// discarded one by one as slots are retired, which would put a device
  /// command on every page-in.
  @discardableResult
  public func discardAll<M: TrfsMedia>(on volume: borrowing TrfsVolume<M>) -> Bool {
    volume.discardExtent(extent)
  }

  /// Where the caller builds the ciphertext of `slot` before `commit`, in the
  /// shape of the memory manager's `SwapFrameSink`.
  // Invariant: staging is pinned, sector-aligned and large enough; extent arithmetic stays in the reservation.
  public func stage(_ slot: Int) -> UnsafeMutableBufferPointer<UInt8>? {
    guard slot >= 0, slot < slots else { return nil }
    return unsafe UnsafeMutableBufferPointer(
      start: staging.baseAddress?.assumingMemoryBound(to: UInt8.self), count: staging.count)
  }
  // Invariant: staging is pinned, sector-aligned and large enough; extent arithmetic stays in the reservation.
  private func sectors(_ bytes: Int) -> UInt64? {
    guard bytes > 0, unsafe bytes <= staging.count else { return nil }
    return UInt64((bytes + 4095) / 4096)
  }
  /// Write the first `bytes` staged bytes to `slot`. The rest of the last
  /// sector is written as zeros, never as what an earlier frame staged.
  // Invariant: staging is pinned, sector-aligned and large enough; extent arithmetic stays in the reservation.
  public func commit<M: TrfsMedia>(_ slot: Int, bytes: Int, to volume: borrowing TrfsVolume<M>)
    -> Bool
  {
    // Invariant: staging is pinned, sector-aligned and large enough; extent arithmetic stays in the reservation.
    guard slot >= 0, slot < slots, let count = sectors(bytes), let base = unsafe staging.baseAddress
    else { return false }
    // Invariant: staging is pinned, sector-aligned and large enough; extent arithmetic stays in the reservation.
    for i in bytes..<(Int(count) * 4096) { unsafe staging[i] = 0 }
    for sector in 0..<count {
      // Invariant: staging is pinned, sector-aligned and large enough; extent arithmetic stays in the reservation.
      let source = unsafe UnsafeRawBufferPointer(start: base + Int(sector) * 4096, count: 4096)
      // Invariant: staging is pinned, sector-aligned and large enough; extent arithmetic stays in the reservation.
      guard unsafe volume.writeExtent(extent, sector: UInt64(slot) * stride + sector, from: source)
      else { return false }
    }
    return true
  }
  /// Read the frame of `slot` into `output`, whose length is the frame's.
  /// `output` may be the staging memory itself. A failed read leaves zeros.
  // Invariant: staging is pinned, sector-aligned and large enough; extent arithmetic stays in the reservation.
  public func load<M: TrfsMedia>(
    _ slot: Int, into output: UnsafeMutableRawBufferPointer, from volume: borrowing TrfsVolume<M>
  ) -> Bool {
    guard slot >= 0, slot < slots, let count = sectors(output.count),
      let base = unsafe staging.baseAddress, let target = output.baseAddress
    else { return false }
    for sector in 0..<count {
      let sink = unsafe UnsafeMutableRawBufferPointer(start: base + Int(sector) * 4096, count: 4096)
      guard unsafe volume.readExtent(extent, sector: UInt64(slot) * stride + sector, into: sink) else {
        for i in unsafe staging.indices { unsafe staging[i] = 0 }
        for i in output.indices { unsafe output[i] = 0 }
        return false
      }
    }
    if unsafe target != UnsafeMutableRawPointer(base) { unsafe target.copyMemory(from: base, byteCount: output.count) }
    return true
  }
}

/// Section 13.7 write-out of one compressed frame to the swap file: the
/// ledger allocates the slot, the frame is encrypted into the store's staging
/// memory and written to the slot's sectors. A failed write retires the slot,
/// so the caller keeps the frame in memory.
// Invariant: staging is pinned, sector-aligned and large enough; extent arithmetic stays in the reservation.
public func trfsSwapOut<M: TrfsMedia>(
  volume: borrowing TrfsVolume<M>, store: TrfsSwapStore,
  ledger: inout SwapLedger, key: borrowing BootSwapKey,
  compressed: UnsafeRawBufferPointer, logicalBytes: Int, tagged: Bool, codec: CompressedCodec,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>
) -> Int? {
  guard
    let slot = unsafe swapWriteFrame(
      ledger: &ledger, key: key, compressed: compressed, logicalBytes: logicalBytes,
      tagged: tagged, codec: codec, swapOutput: { unsafe store.stage($0) }, nonceScratch: nonceScratch)
  else { return nil }
  guard store.commit(slot, bytes: compressed.count, to: volume) else {
    let retired = ledger.retire(slot)
    precondition(retired, "new swap slot must remain owned")
    return nil
  }
  return slot
}

/// Section 13.7 read-back of one frame from the swap file into `output`,
/// whose length is the frame's compressed length. The slot stays active; the
/// caller retires it once the frame is resident again.
// Invariant: staging is pinned, sector-aligned and large enough; extent arithmetic stays in the reservation.
public func trfsSwapIn<M: TrfsMedia>(
  volume: borrowing TrfsVolume<M>, store: TrfsSwapStore,
  ledger: borrowing SwapLedger, key: borrowing BootSwapKey, slot: Int,
  output: UnsafeMutableBufferPointer<UInt8>, nonceScratch: UnsafeMutableBufferPointer<UInt8>
) -> (logicalBytes: Int, tagged: Bool, codec: CompressedCodec)? {
  guard let metadata = ledger.metadata(slot), metadata.compressedBytes == output.count,
    let staged = unsafe store.stage(slot), output.count <= staged.count
  else { return nil }
  let frame = unsafe UnsafeMutableRawBufferPointer(start: staged.baseAddress, count: output.count)
  guard unsafe store.load(slot, into: frame, from: volume) else { return nil }
  return unsafe swapReadFrame(
    ledger: ledger, key: key, slot: slot, swapInput: UnsafeRawBufferPointer(frame),
    output: output, nonceScratch: nonceScratch)
}
