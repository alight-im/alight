import TRFS

// Runs on the bare processor after the cipher comparison: a writable
// encrypted volume on a memory disk, without a heap. The instruction cipher
// formats and fills it; the portable cipher with the same keys mounts what
// was written and reads it back, then writes, and the instruction cipher
// reads that. The disk is searched for plaintext in between.

private struct MemoryDisk: TrfsRetiredBlockIO {
  let base: UnsafeMutableRawPointer
  let blocks: UInt64
  let partition: TrfsPartitionIdentity
  // The guest runs unmapped, so a pin's device address is its address.
  func transfer(_ block: UInt64, physical: UInt64, count: Int, read: Bool) -> Int? {
    guard block < blocks, count == 4096,
      let pin = UnsafeMutableRawPointer(bitPattern: UInt(physical))
    else { return nil }
    let sector = base + Int(block) * 4096
    if read {
      pin.copyMemory(from: sector, byteCount: 4096)
    } else {
      sector.copyMemory(from: pin, byteCount: 4096)
    }
    return 4096
  }
  func flush() -> Bool { true }
  func erase(_ bytes: UnsafeMutableRawBufferPointer) {
    for i in 0..<bytes.count { bytes[i] = 0 }
  }
}

private func content(_ offset: Int) -> UInt8 {
  UInt8(truncatingIfNeeded: offset &* 131 &+ (offset >> 12) &* 17 &+ 5)
}

let volumeGuestSectors = 256
/// Pages of storage `volumeGuest` needs.
let volumeGuestPages = 10 + volumeGuestSectors

/// Zero when every step held; otherwise the number of the step that did not.
func volumeGuest(_ memory: UnsafeMutableRawPointer) -> UInt64 {
  func page(_ index: Int) -> UnsafeMutableRawBufferPointer {
    .init(start: memory + index * 4096, count: 4096)
  }
  let scratch = page(0)
  let merge = page(3)
  let output = page(4)
  let names = page(5)
  let source = UnsafeMutableRawBufferPointer(start: memory + 6 * 4096, count: 4 * 4096)
  let disk = memory + 10 * 4096
  for i in 0..<(volumeGuestPages * 4096) { (memory + i).storeBytes(of: 0, as: UInt8.self) }
  // Keys at 0, then the names "d", "a", "b", "l" and the link target "d/b".
  for i in 0..<64 { names[i] = UInt8(truncatingIfNeeded: i &* 73 &+ 11) }
  names[64] = 0x64
  names[65] = 0x61
  names[66] = 0x62
  names[67] = 0x6c
  names[68] = 0x64
  names[69] = 0x2f
  names[70] = 0x62
  func name(_ at: Int, _ count: Int = 1) -> UnsafeRawBufferPointer {
    UnsafeRawBufferPointer(rebasing: names[at..<(at + count)])
  }
  let tweakKey = name(0, 32)
  let dataKey = name(32, 32)
  guard let partition = TrfsPartitionIdentity(low: 7, high: 9),
    let cache = SectorPin(physical: UInt64(UInt(bitPattern: page(1).baseAddress)), bytes: page(1)),
    let stage = SectorPin(physical: UInt64(UInt(bitPattern: page(2).baseAddress)), bytes: page(2)),
    let binding = TrfsVolumeCryptoBinding(
      partition: partition, keyEpoch: 1, keyObject: 3, blocks: UInt64(volumeGuestSectors)),
    var cpu = TrfsCpuAesXtsCipher(
      keyObject: 3, tweakKey: tweakKey, dataKey: dataKey, bracket: TrfsOwnedVectorState(),
      riscvScalarCrypto: true),
    var portable = TrfsAes256XtsCipher(keyObject: 3, tweakKey: tweakKey, dataKey: dataKey)
  else { return 10 }
  let io = MemoryDisk(base: disk, blocks: UInt64(volumeGuestSectors), partition: partition)
  let start = 100
  let count = 3 * 4096 + 77
  for i in 0..<count { source[i] = content(start + i) }
  var file = UInt64(0)

  let written: UInt64 = withUnsafeMutablePointer(to: &cpu) { cipher in
    guard
      let media = TrfsEncryptedMedia(
        io: io, cipher: cipher, privatePage: cache, ciphertext: stage, binding: binding)
    else { return 11 }
    // Provision the blank anchors as plaintext zeros, then format.
    guard media.write(0, from: .init(output)), media.write(1, from: .init(output)),
      var volume = TrfsVolume(media: media, scratch: scratch), volume.formatBlank()
    else { return 12 }
    guard let directory = volume.create(1, nameBytes: name(64), kind: .directory),
      let created = volume.create(1, nameBytes: name(65), kind: .file)
    else { return 13 }
    file = created
    guard
      TrfsFileData.write(
        volume: &volume, file: file, offset: UInt64(start),
        bytes: UnsafeRawBufferPointer(rebasing: source[0..<count]), mergePage: merge) == count
    else { return 14 }
    guard volume.moveFile(1, nameBytes: name(65), to: directory, asBytes: name(66)),
      volume.createSymlink(1, nameBytes: name(67), targetBytes: name(68, 3)) != nil,
      volume.create(directory, nameBytes: name(65), kind: .file) != nil,
      volume.unlinkFile(directory, nameBytes: name(65)), volume.flush()
    else { return 15 }
    return 0
  }
  guard written == 0 else { return written }

  // Nothing the volume holds is on the disk in the clear: no sector is a
  // page of the file, and no sector starts with the anchor or record magic.
  for sector in 0..<volumeGuestSectors {
    let bytes = UnsafeRawBufferPointer(start: disk + sector * 4096, count: 4096)
    if bytes[0] == 0x54, bytes[1] == 0x52, bytes[2] == 0x46 { return 16 }
    var pageOne = true
    var pageTwo = true
    for i in 0..<4096 {
      if bytes[i] != content(4096 + i) { pageOne = false }
      if bytes[i] != content(8192 + i) { pageTwo = false }
    }
    if pageOne || pageTwo { return 17 }
  }

  let reread: UInt64 = withUnsafeMutablePointer(to: &portable) { cipher in
    guard
      let media = TrfsEncryptedMedia(
        io: io, cipher: cipher, privatePage: cache, ciphertext: stage, binding: binding),
      var volume = TrfsVolume(media: media, scratch: scratch), volume.mount(),
      let root = volume.snapshot
    else { return 18 }
    guard case .directory(let directory) = volume.lookup(1, nameBytes: name(64), in: root),
      volume.lookup(directory, nameBytes: name(66), in: root) == .file(file),
      volume.lookup(1, nameBytes: name(65), in: root) == .absent,
      volume.lookup(directory, nameBytes: name(65), in: root) == .absent,
      case .symlink = volume.lookup(1, nameBytes: name(67), in: root)
    else { return 19 }
    guard volume.length(file, in: root) == UInt64(start + count) else { return 20 }
    for index in 0..<4 {
      guard let valid = volume.readPage(file, index: UInt64(index), in: root, into: output),
        valid == min(4096, start + count - index * 4096)
      else { return 21 }
      for i in 0..<valid {
        let offset = index * 4096 + i
        if output[i] != (offset < start ? 0 : content(offset)) { return 22 }
      }
    }
    // The portable cipher writes; the instruction cipher reads it below.
    for i in 0..<4096 { source[i] = content(i) ^ 0xff }
    guard
      TrfsFileData.write(
        volume: &volume, file: file, offset: 4096,
        bytes: UnsafeRawBufferPointer(rebasing: source[0..<4096]), mergePage: merge) == 4096,
      volume.flush()
    else { return 23 }
    return 0
  }
  guard reread == 0 else { return reread }

  return withUnsafeMutablePointer(to: &cpu) { cipher in
    guard
      let media = TrfsEncryptedMedia(
        io: io, cipher: cipher, privatePage: cache, ciphertext: stage, binding: binding),
      var volume = TrfsVolume(media: media, scratch: scratch), volume.mount(),
      let root = volume.snapshot,
      volume.readPage(file, index: 1, in: root, into: output) == 4096
    else { return 24 }
    for i in 0..<4096 where output[i] != content(i) ^ 0xff { return 25 }
    guard volume.readPage(file, index: 2, in: root, into: output) == 4096 else { return 26 }
    for i in 0..<4096 where output[i] != content(8192 + i) { return 27 }
    return 0
  }
}
