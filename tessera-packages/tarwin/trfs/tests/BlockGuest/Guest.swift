import TRFS
import TRFSBlock
import TRFSCpuAes
import TRFSKeys
import TarwinBlock
import TarwinBlockWire
import TarwinIPC
import TarwinMM
import TarwinSecurity

// Runs on the bare processor, without a heap: the kernel's volume, sector
// encryption, block channel, scheduler and A.4 rings over a virtio-blk disk
// that QEMU backs with a file. Each boot runs one stage, named by the first
// byte of the disk, which lies outside the partition:
//
//   1  provision and format an encrypted volume, fill it, reserve the swap
//      extent, discard it for the boot, swap a frame out and in, mount it again
//   2  mount what the first boot left, check it, find the swap extent
//      again, discard it for this boot and write more
//   3  mount what the second boot left and check it
//   4  the control: the same writes on a volume stored in the clear, which
//      the driver and the disk do see
//   5  the power-loss writer: format a fresh encrypted volume, then write one
//      numbered page per transaction to a stream file, acknowledging each on
//      the serial line only after the write's anchor is durable, until the
//      check script kills the virtual machine with SIGKILL
//   6  the power-loss verifier: mount what the killed boot left, require the
//      stream to be a prefix of the numbered writes with every page intact,
//      and report how many pages the durable state holds
//
// The check script searches the disk for the plaintext between boots, waits
// for the writer's ready line before a random kill delay, and requires every
// acknowledged write to be present in the verifier's count.

private let pages = 36
private func tag(_ text: StaticString) -> UnsafeRawBufferPointer {
  UnsafeRawBufferPointer(start: text.utf8Start, count: text.utf8CodeUnitCount)
}
private let fileMarker: StaticString = "TARWIN-PLAINTXT!"
private let swapMarker: StaticString = "SWAPPED-PLAINTXT"
private func fill(_ bytes: UnsafeMutableRawBufferPointer, _ marker: StaticString, flip: UInt8 = 0) {
  let text = tag(marker)
  for i in 0..<bytes.count { bytes[i] = text[i & 15] ^ flip }
}
private func holds(_ bytes: UnsafeRawBufferPointer, _ marker: StaticString, from: Int, flip: UInt8 = 0)
  -> Bool
{
  let text = tag(marker)
  for i in 0..<bytes.count where bytes[i] != text[(from + i) & 15] ^ flip { return false }
  return true
}

private struct Memory {
  let base: UnsafeMutableRawPointer
  func page(_ index: Int, count: Int = 1) -> UnsafeMutableRawBufferPointer {
    .init(start: base + index * 4096, count: count * 4096)
  }
  func pin(_ index: Int, bytes: Int = 4096) -> SectorPin? {
    SectorPin(
      physical: UInt64(UInt(bitPattern: base + index * 4096)),
      bytes: .init(start: base + index * 4096, count: bytes))
  }
  var scratch: UnsafeMutableRawBufferPointer { page(0) }
  var merge: UnsafeMutableRawBufferPointer { page(3) }
  var output: UnsafeMutableRawBufferPointer { page(4) }
  var keys: UnsafeMutableRawBufferPointer { page(5) }
  var source: UnsafeMutableRawBufferPointer { page(6, count: 4) }
}

#if arch(arm64)
  private typealias GuestCipher = TrfsCpuAesXtsCipher<TrfsOwnedVectorState>
#else
  private typealias GuestCipher = TrfsAes256XtsCipher
#endif

/// Key one encrypted volume exactly as kernel composition does: the boot's
/// hardware root enters the kernel keyring, the security service derivation
/// binds the trusted partition geometry and epoch, and only the keyring's
/// lent halves expand a cipher in pinned storage. The raw root material is
/// erased by installation; no XTS half exists as a freestanding copy.
private func keyedMedia(
  _ memory: Memory, io: TrfsBlockIO<GuestLink>, partition: TrfsPartitionIdentity,
  cache: SectorPin, staging: SectorPin
) -> TrfsEncryptedMedia<TrfsBlockIO<GuestLink>, GuestCipher>? {
  let keySlots = 4
  guard MemoryLayout<KeyringSlot>.stride * keySlots <= 4096,
    MemoryLayout<GuestCipher>.stride <= 4096,
    64 + filesystemVolumeKeyContextByteCount() <= 4096
  else { return nil }
  let slotMemory = memory.page(32).baseAddress!.bindMemory(to: KeyringSlot.self, capacity: keySlots)
  guard var keyring = KernelKeyring(storage: .init(start: slotMemory, count: keySlots))
  else { return nil }

  // The guest stands in for the boot platform by installing a deterministic
  // hardware root. Production receives that backend reference already held;
  // even here the clear bytes are erased by `install` before derivation.
  let secret = memory.page(34)
  let rootMaterial = UnsafeMutableRawBufferPointer(rebasing: secret[0..<32])
  for index in 0..<32 { rootMaterial[index] = UInt8(truncatingIfNeeded: index &* 73 &+ 11) }
  guard let rootReference = keyring.install(material: rootMaterial, as: .derivation),
    let parent = KernelKey(id: 1, kind: .hardwareRoot, reference: rootReference),
    let identity = FilesystemVolumeIdentity(
      partitionLow: partition.low, partitionHigh: partition.high,
      firstSector: firstVolumeSector, sectorCount: io.blocks, keyEpoch: 1)
  else { return nil }
  let contextCount = filesystemVolumeKeyContextByteCount()
  let context = UnsafeMutableRawBufferPointer(rebasing: secret[64..<(64 + contextCount)])
  guard
    let volumeKey = deriveFilesystemVolumeKey(
      parent: parent, identity: identity, objectID: 0x40, contextStorage: context,
      keyring: &keyring)
  else { return nil }

  let cipher = memory.page(33).baseAddress!.bindMemory(to: GuestCipher.self, capacity: 1)
  #if arch(arm64)
    return TrfsVolumeKey.cpuMedia(
      io: io, cipher: cipher, with: volumeKey, mounting: identity, keyring: keyring,
      bracket: TrfsOwnedVectorState(), privatePage: cache, ciphertext: staging)
  #else
    return TrfsVolumeKey.portableMedia(
      io: io, cipher: cipher, with: volumeKey, mounting: identity, keyring: keyring,
      privatePage: cache, ciphertext: staging)
  #endif
}

private let firstLBA: UInt64 = 64
// The key identity's geometry is in the volume's 4,096-byte sectors, not in
// the device's 512-byte logical blocks: device block 64 is volume sector 8.
private let firstVolumeSector: UInt64 = 8
private let fileStart = 96
private let fileBytes = 3 * 4096 + 80
private let swapSectors: UInt64 = 16
private let frameBytes = 4096 + 304

/// The swap file: its extent, a frame out and the same frame back.
private func swap<M: TrfsMedia>(
  _ volume: inout TrfsVolume<M>, _ memory: Memory, expectFirst: UInt64?
) -> UInt64? {
  let keyBytes = UnsafeMutableBufferPointer(
    start: (memory.keys.baseAddress! + 256).assumingMemoryBound(to: UInt8.self), count: 32)
  let nonce = UnsafeMutableBufferPointer(
    start: (memory.keys.baseAddress! + 320).assumingMemoryBound(to: UInt8.self), count: 24)
  for i in 0..<32 { keyBytes[i] = UInt8(truncatingIfNeeded: i &* 29 &+ 3) }
  let slots = UnsafeMutableBufferPointer(
    start: memory.page(27).baseAddress!.bindMemory(to: SwapSlot.self, capacity: 8), count: 8)
  let frame = UnsafeMutableRawBufferPointer(rebasing: memory.page(28, count: 2)[0..<frameBytes])
  fill(frame, swapMarker)
  let before = volume.snapshot
  guard let key = BootSwapKey(key: keyBytes),
    let extent = volume.openExtent(in: 1, nameBytes: tag("swap"), sectors: swapSectors),
    let store = TrfsSwapStore(extent: extent, slotBytes: 8192, staging: memory.page(25, count: 2))
  else { return nil }
  if let expectFirst {
    // The last boot's extent, and finding it published nothing.
    guard extent.first == expectFirst, volume.snapshot == before else { return nil }
  }
  // One boot's first use of the extent tells the device that nothing the
  // last boot left there is needed. In this guest the command must reach a
  // device that negotiated discard; absence is a configuration failure, not
  // something the volume works around.
  guard store.discardAll(on: volume) else { return nil }
  var ledger = SwapLedger(slots: slots)
  guard
    let slot = trfsSwapOut(
      volume: volume, store: store, ledger: &ledger, key: key, compressed: .init(frame),
      logicalBytes: 16384, tagged: false, codec: .lz4Reclaim, nonceScratch: nonce)
  else { return nil }
  for i in 0..<frameBytes { frame[i] = 0 }
  let restored = UnsafeMutableBufferPointer(
    start: frame.baseAddress!.assumingMemoryBound(to: UInt8.self), count: frameBytes)
  guard
    let metadata = trfsSwapIn(
      volume: volume, store: store, ledger: ledger, key: key, slot: slot, output: restored,
      nonceScratch: nonce), metadata.logicalBytes == 16384,
    holds(.init(frame), swapMarker, from: 0)
  else { return nil }
  return extent.first
}

/// What the first boot leaves, read from a mounted volume.
private func checkFirst<M: TrfsMedia>(_ volume: borrowing TrfsVolume<M>, _ memory: Memory)
  -> (file: UInt64, extent: UInt64)?
{
  guard let root = volume.snapshot,
    case .directory(let directory) = volume.lookup(1, nameBytes: tag("plain-directory"), in: root),
    case .file(let file) = volume.lookup(directory, nameBytes: tag("plain-moved"), in: root),
    volume.lookup(1, nameBytes: tag("plain-name"), in: root) == .absent,
    case .symlink = volume.lookup(1, nameBytes: tag("plain-link"), in: root),
    case .file(let note) = volume.lookup(1, nameBytes: tag("extent"), in: root),
    volume.length(file, in: root) == UInt64(fileStart + fileBytes),
    volume.readPage(note, index: 0, in: root, into: memory.output) == 8
  else { return nil }
  let extent = UInt64(littleEndian: memory.output.loadUnaligned(as: UInt64.self))
  return (file, extent)
}
private func checkPages<M: TrfsMedia>(
  _ volume: borrowing TrfsVolume<M>, _ memory: Memory, file: UInt64, flipped: Int?
) -> Bool {
  guard let root = volume.snapshot else { return false }
  for index in 0..<4 {
    guard let valid = volume.readPage(file, index: UInt64(index), in: root, into: memory.output),
      valid == min(4096, fileStart + fileBytes - index * 4096)
    else { return false }
    let start = index == 0 ? fileStart : 0
    for i in 0..<start where memory.output[i] != 0 { return false }
    let bytes = UnsafeRawBufferPointer(rebasing: memory.output[start..<valid])
    guard holds(bytes, fileMarker, from: 0, flip: index == flipped ? 0xff : 0) else { return false }
  }
  return true
}

private func first<M: TrfsMedia>(_ media: M, _ memory: Memory, swaps: Bool) -> UInt64 {
  for i in 0..<4096 { memory.output[i] = 0 }
  // Provision the blank anchors as plaintext zeros, then format.
  guard media.write(0, from: .init(memory.output)), media.write(1, from: .init(memory.output)),
    var volume = TrfsVolume(media: media, scratch: memory.scratch), volume.formatBlank()
  else { return 20 }
  guard let directory = volume.create(1, nameBytes: tag("plain-directory"), kind: .directory),
    let file = volume.create(1, nameBytes: tag("plain-name"), kind: .file)
  else { return 21 }
  let source = UnsafeMutableRawBufferPointer(rebasing: memory.source[0..<fileBytes])
  fill(source, fileMarker)
  guard
    TrfsFileData.write(
      volume: &volume, file: file, offset: UInt64(fileStart), bytes: .init(source),
      mergePage: memory.merge) == fileBytes
  else { return 22 }
  guard
    volume.moveFile(1, nameBytes: tag("plain-name"), to: directory, asBytes: tag("plain-moved")),
    volume.createSymlink(
      1, nameBytes: tag("plain-link"), targetBytes: tag("plain-directory/plain-moved")) != nil
  else { return 23 }
  var extent = UInt64(0)
  if swaps {
    guard let reserved = swap(&volume, memory, expectFirst: nil) else { return 24 }
    extent = reserved
  }
  memory.source.storeBytes(of: extent.littleEndian, as: UInt64.self)
  guard let note = volume.create(1, nameBytes: tag("extent"), kind: .file),
    TrfsFileData.write(
      volume: &volume, file: note, offset: 0,
      bytes: UnsafeRawBufferPointer(rebasing: memory.source[0..<8]), mergePage: memory.merge) == 8,
    volume.flush()
  else { return 25 }
  // A second mount in the same boot reads what the device holds.
  guard var again = TrfsVolume(media: media, scratch: memory.scratch), again.mount(),
    let found = checkFirst(again, memory), found.file == file, found.extent == extent,
    checkPages(again, memory, file: file, flipped: nil)
  else { return 26 }
  return 0
}

private func second<M: TrfsMedia>(_ media: M, _ memory: Memory) -> UInt64 {
  guard var volume = TrfsVolume(media: media, scratch: memory.scratch), volume.mount() else {
    return 30
  }
  guard let found = checkFirst(volume, memory),
    checkPages(volume, memory, file: found.file, flipped: nil)
  else { return 31 }
  guard swap(&volume, memory, expectFirst: found.extent) != nil else { return 32 }
  let page = UnsafeMutableRawBufferPointer(rebasing: memory.source[0..<4096])
  fill(page, fileMarker, flip: 0xff)
  guard
    TrfsFileData.write(
      volume: &volume, file: found.file, offset: 4096, bytes: .init(page),
      mergePage: memory.merge) == 4096,
    volume.create(1, nameBytes: tag("plain-second"), kind: .file) != nil, volume.flush()
  else { return 33 }
  return 0
}

private func third<M: TrfsMedia>(_ media: M, _ memory: Memory) -> UInt64 {
  guard var volume = TrfsVolume(media: media, scratch: memory.scratch), volume.mount(),
    let root = volume.snapshot
  else { return 40 }
  guard let found = checkFirst(volume, memory),
    checkPages(volume, memory, file: found.file, flipped: 1),
    case .file = volume.lookup(1, nameBytes: tag("plain-second"), in: root)
  else { return 41 }
  // The volume still takes writes after two boots that swapped on it.
  guard volume.create(1, nameBytes: tag("plain-third"), kind: .file) != nil, volume.flush() else {
    return 42
  }
  return 0
}

// The power-loss stream: 600 numbered one-page writes, each its own anchor
// transaction. Under emulation a transaction costs far more processor time
// than the kill window leaves, so the machine is always killed mid-stream.
private let streamChunks: UInt64 = 600

private func streamByte(_ index: UInt64, _ at: Int) -> UInt8 {
  if at < 8 { return UInt8(truncatingIfNeeded: index &>> UInt64(at * 8)) }
  return UInt8(truncatingIfNeeded: index &* 131 &+ UInt64(at / 256) &+ 17)
}

private func printHexLine(_ prefix: StaticString, _ value: UInt64) {
  print(prefix)
  var shift = 60
  while shift >= 0 {
    let nibble = UInt8(truncatingIfNeeded: value &>> UInt64(shift)) & 0xf
    console(nibble + (nibble < 10 ? 0x30 : 0x57))
    shift -= 4
  }
  console(0x0a)
}

private func crashWrite<M: TrfsMedia>(_ media: M, _ memory: Memory) -> UInt64 {
  for i in 0..<4096 { memory.output[i] = 0 }
  // Provision the blank anchors as plaintext zeros, then format.
  guard media.write(0, from: .init(memory.output)), media.write(1, from: .init(memory.output)),
    var volume = TrfsVolume(media: media, scratch: memory.scratch), volume.formatBlank()
  else { return 60 }
  guard let file = volume.create(1, nameBytes: tag("stream"), kind: .file) else { return 61 }
  // The script kills the machine only after this line, so the verifier boot
  // always has a formatted volume with the stream file in it.
  print("BLOCKGUEST READY ")
  console(0x0a)
  let page = UnsafeMutableRawBufferPointer(rebasing: memory.source[0..<4096])
  var index = UInt64(0)
  while index < streamChunks {
    for i in 0..<4096 { page[i] = streamByte(index, i) }
    guard
      TrfsFileData.write(
        volume: &volume, file: file, offset: index * 4096, bytes: .init(page),
        mergePage: memory.merge) == 4096
    else { return 62 }
    // The write returned, so its anchor is durable: the write is acknowledged.
    printHexLine("ACK ", index)
    index += 1
  }
  return 0
}

private func crashVerify<M: TrfsMedia>(_ media: M, _ memory: Memory) -> UInt64 {
  guard var volume = TrfsVolume(media: media, scratch: memory.scratch), volume.mount(),
    let root = volume.snapshot
  else { return 70 }
  guard case .file(let file) = volume.lookup(1, nameBytes: tag("stream"), in: root)
  else { return 71 }
  // Every write was one whole page at the end of the file in one transaction,
  // so a correct length is a whole number of pages, and the pages are a
  // prefix of the numbered stream: no gaps, no tears, no partial contents.
  guard let length = volume.length(file, in: root), length % 4096 == 0 else { return 72 }
  let count = length / 4096
  var index = UInt64(0)
  while index < count {
    guard volume.readPage(file, index: index, in: root, into: memory.output) == 4096
    else { return 73 }
    var i = 0
    while i < 4096 {
      guard memory.output[i] == streamByte(index, i) else { return 74 }
      i += 1
    }
    index += 1
  }
  printHexLine("STREAM ", count)
  return 0
}

private func run(_ base: UnsafeMutableRawPointer) -> (stage: UInt64, step: UInt64) {
  let memory = Memory(base: base)
  for i in 0..<(pages * 4096) { (base + i).storeBytes(of: 0, as: UInt8.self) }
  // The driver's device, and the ring pair between it and the kernel.
  guard let device = VirtioBlock(memory: memory.page(19).baseAddress!) else { return (0, 1) }
  guard device.capacity > firstLBA + 64,
    let limits = BlockLimits(
      capacity: device.capacity, blockBytes: 512, maxVectors: 1, flush: device.flush, fua: false,
      discard: device.discard, zero: false, readOnly: false),
    let mapping = RingMapping(initializing: memory.page(10, count: 3), count: 64, stride: 64),
    let driverRequests = mapping.endpoint(completion: false, producer: false),
    let driverCompletions = mapping.endpoint(completion: true, producer: true),
    let requests = mapping.endpoint(completion: false, producer: true),
    let completions = mapping.endpoint(completion: true, producer: false)
  else { return (0, 2) }
  let slotCount = 4
  guard MemoryLayout<BlockSlot>.stride * slotCount <= 2048,
    MemoryLayout<TrfsBlockSubmission>.stride * slotCount <= 2048,
    MemoryLayout<TrfsBlockChannel<GuestLink>>.stride <= 4 * 4096
  else { return (0, 3) }
  let slots = memory.page(14).baseAddress!.bindMemory(to: BlockSlot.self, capacity: slotCount)
  for index in 0..<slotCount { (slots + index).initialize(to: BlockSlot()) }
  guard
    let scheduler = BlockQueue(
      limits: limits, queueCount: 1, pendingLimit: slotCount, depth: UInt32(slotCount),
      slots: .init(start: slots, count: slotCount)),
    let list = memory.pin(13, bytes: 16 * slotCount),
    let made = TrfsBlockChannel(
      scheduler: scheduler, rings: TrfsBlockRings(requests: requests, completions: completions),
      link: GuestLink(
        device: device, requests: driverRequests, completions: driverCompletions, limits: limits),
      vectorList: list,
      submissions: .init(
        start: memory.page(14).baseAddress!.advanced(by: 2048).bindMemory(
          to: TrfsBlockSubmission.self, capacity: slotCount), count: slotCount))
  else { return (0, 4) }
  let channel = memory.page(15, count: 4).baseAddress!.bindMemory(
    to: TrfsBlockChannel<GuestLink>.self, capacity: 1)
  channel.initialize(to: made)

  // The stage, from the sector before the partition.
  let boot = memory.page(31)
  guard
    channel.pointee.run(
      BlockCommand(op: .read, lba: 0, blocks: 8, qos: .standard, queue: 0),
      data: UInt64(UInt(bitPattern: boot.baseAddress)), bytes: 4096) == .ok
  else { return (0, 5) }
  let stage = UInt64(boot[0])
  let before = channel.pointee.link.served
  channel.pointee.link.lowest = .max
  channel.pointee.link.highest = 0

  guard let partition = TrfsPartitionIdentity(low: 7, high: 9),
    let io = TrfsBlockIO(
      channel: channel, partition: partition, firstLBA: firstLBA,
      lbaCount: device.capacity - firstLBA, qos: .utility, queue: 0),
    let cache = memory.pin(1), let staging = memory.pin(2)
  else { return (stage, 6) }

  var step: UInt64
  if stage == 4 {
    guard let media = TrfsPlainBlockMedia(io: io, staging: staging) else { return (stage, 7) }
    step = first(media, memory, swaps: false)
    // The control has to see what the other stages must not.
    if step == 0, channel.pointee.link.plaintext == 0 { step = 50 }
  } else {
    guard let media = keyedMedia(memory, io: io, partition: partition, cache: cache, staging: staging)
    else { return (stage, 8) }
    switch stage {
    case 1: step = first(media, memory, swaps: true)
    case 2: step = second(media, memory)
    case 3: step = third(media, memory)
    case 5: step = crashWrite(media, memory)
    case 6: step = crashVerify(media, memory)
    default: step = 10
    }
    if step == 0, channel.pointee.link.plaintext != 0 { step = 51 }
  }
  guard step == 0 else { return (stage, step) }
  // The driver served the volume, refused nothing, and was never asked for a
  // block outside the partition.
  let link = channel.pointee.link.served
  // Stage 1 formats (one whole-volume discard) and starts swap (one extent
  // discard), stage 2 starts swap on the existing extent, stage 4 formats
  // the clear control, stage 5 formats the power-loss volume, and stages 3
  // and 6 issue no discard.
  let expectedDiscards: UInt64 = stage == 1 ? 2 : stage == 2 || stage == 4 || stage == 5 ? 1 : 0
  guard link > before, channel.pointee.link.refused == 0,
    channel.pointee.link.discards == expectedDiscards,
    channel.pointee.link.lowest >= firstLBA,
    channel.pointee.link.highest < device.capacity, !channel.pointee.removed
  else { return (stage, 52) }
  return (stage, 0)
}

private func print(_ text: StaticString) {
  for byte in tag(text) { console(byte) }
}

@_cdecl("block_guest") public func blockGuest(_ memory: UnsafeMutableRawPointer) {
  let result = run(memory)
  print(result.step == 0 ? "BLOCKGUEST PASS " : "BLOCKGUEST FAIL ")
  console(0x30 + UInt8(truncatingIfNeeded: result.stage % 10))
  console(0x20)
  console(0x30 + UInt8(truncatingIfNeeded: result.step / 10 % 10))
  console(0x30 + UInt8(truncatingIfNeeded: result.step % 10))
  console(0x0a)
}
