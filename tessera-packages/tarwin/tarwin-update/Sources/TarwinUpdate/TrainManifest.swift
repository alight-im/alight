import TarwinBoot

// The train manifest: what the update service needs to know about a train
// before touching a slot (Tarwin §29.1, §29.2, §33). Decision UP-002 fixes
// this fixed-size little-endian record; its signature is detached and is
// verified against the platform key chain by a `TrainAuthority`.
//
// | Offset | Field |
// | --- | --- |
// | 0 | magic `54 54 52 4E` ("TTRN"), `u8` revision 3, `u8` flags, `u16` zero |
// | 8 | `u8` year, month, week of the train; `u8` window count (1...52) |
// | 12 | `u8` year, month, week of the previous train, or zeros; `u8` slot the train is for (0 A, 1 B) |
// | 16 | `u64` boot set security version |
// | 24 | `u64` boot set archive size |
// | 32 | boot set archive SHA-256 |
// | 64 | kernel image digest |
// | 96 | system-call table digest |
// | 128 | system snapshot root the delta applies to |
// | 160 | system snapshot root the delta produces |
// | 192 | `u64` delta size |
// | 200 | delta SHA-256 |
// | 232 | 52 × (`u8` year, month, week): the trains ending at this one, zero filled |
// | 388 | `u32` size of the boot set's detached signature |
// | 392 | SHA-256 of the boot set's detached signature |
// | 424 | zero to 512 |

public let trainManifestBytes = 512

public struct TrainManifest: Sendable {
  /// The slot this manifest's boot set and delta are for. A boot set's
  /// signed configuration names the slot it boots from and `tarboot` refuses
  /// it in the other one, so a train publishes one manifest for each slot
  /// and a system installs the one for the slot it is not running from.
  public var slot: BootSlot
  /// The train's kernel or LibTessera system-call table differs from the
  /// previous train's (§29.2).
  public var kernelChanged: Bool
  /// The train updates platform firmware (§29.3).
  public var firmwareChanged: Bool
  /// The train updates `tarboot` (§29.3).
  public var tarbootChanged: Bool
  /// The 52 trains ending at this one; its last entry is the train itself.
  public var window: TrainWindow
  public var securityVersion: UInt64
  public var bootSetSize: UInt64
  public var bootSetDigest: Digest256
  /// The detached signature stored beside the archive (§6.3): `tarboot`
  /// reads both objects of a slot, so the train carries both.
  public var bootSetSignatureSize: UInt64
  public var bootSetSignatureDigest: Digest256
  public var kernelDigest: Digest256
  public var systemCallTable: Digest256
  public var baseRoot: Digest256
  public var targetRoot: Digest256
  public var deltaSize: UInt64
  public var deltaDigest: Digest256

  public var train: TarwinTrainVersion { window.current }
  public var previousTrain: TarwinTrainVersion? { window.previous }

  /// The interface LibTessera of this train must match (§33.2).
  public var systemCalls: SystemCallInterface {
    SystemCallInterface(train: train, table: systemCallTable)
  }

  public init?(
    window: TrainWindow, slot: BootSlot, kernelChanged: Bool, firmwareChanged: Bool, tarbootChanged: Bool,
    securityVersion: UInt64, bootSetSize: UInt64, bootSetDigest: Digest256,
    bootSetSignatureSize: UInt64, bootSetSignatureDigest: Digest256,
    kernelDigest: Digest256, systemCallTable: Digest256, baseRoot: Digest256,
    targetRoot: Digest256, deltaSize: UInt64, deltaDigest: Digest256
  ) {
    self.window = window
    self.slot = slot
    self.kernelChanged = kernelChanged
    self.firmwareChanged = firmwareChanged
    self.tarbootChanged = tarbootChanged
    self.securityVersion = securityVersion
    self.bootSetSize = bootSetSize
    self.bootSetDigest = bootSetDigest
    self.bootSetSignatureSize = bootSetSignatureSize
    self.bootSetSignatureDigest = bootSetSignatureDigest
    self.kernelDigest = kernelDigest
    self.systemCallTable = systemCallTable
    self.baseRoot = baseRoot
    self.targetRoot = targetRoot
    self.deltaSize = deltaSize
    self.deltaDigest = deltaDigest
    guard consistent else { return nil }
  }

  /// A first train has no previous kernel to be unchanged from; sizes and
  /// digests are never empty; a delta always changes the snapshot it names.
  /// A zero base root names an empty volume: the delta is a whole image.
  var consistent: Bool {
    if window.count == 1 && !kernelChanged { return false }
    if bootSetSize == 0 || deltaSize < UInt64(systemDeltaHeaderBytes) { return false }
    if bootSetSignatureSize == 0 || bootSetSignatureSize > UInt64(UInt32.max) { return false }
    if bootSetSignatureDigest.isZero { return false }
    if bootSetDigest.isZero || kernelDigest.isZero || systemCallTable.isZero { return false }
    if targetRoot.isZero || deltaDigest.isZero { return false }
    return baseRoot != targetRoot
  }

  /// Decode exactly `trainManifestBytes` bytes. Any unknown flag, nonzero
  /// reserved byte, invalid train, disordered window or inconsistent field
  /// rejects the whole record.
  public init?(decoding bytes: UnsafeRawBufferPointer) {
    guard bytes.count == trainManifestBytes,
      bytes[0] == 0x54, bytes[1] == 0x54, bytes[2] == 0x52, bytes[3] == 0x4e,
      bytes[4] == 3, bytes[5] & 0xf8 == 0, bytes[6] == 0, bytes[7] == 0,
      let slot = BootSlot(rawValue: bytes[15])
    else { return nil }
    for i in 424..<trainManifestBytes where bytes[i] != 0 { return nil }
    let count = Int(bytes[11])
    var packed = InlineArray<52, UInt32>(repeating: 0)
    for i in 0..<TrainWindow.capacity {
      let p = 232 + i * 3
      packed[i] = UInt32(bytes[p]) << 16 | UInt32(bytes[p + 1]) << 8 | UInt32(bytes[p + 2])
    }
    guard let window = TrainWindow(packed: packed, count: count),
      let train = TarwinTrainVersion(year: bytes[8], month: bytes[9], week: bytes[10]),
      window.current == train
    else { return nil }
    if let previous = window.previous {
      guard TarwinTrainVersion(year: bytes[12], month: bytes[13], week: bytes[14]) == previous
      else { return nil }
    } else {
      guard bytes[12] == 0, bytes[13] == 0, bytes[14] == 0 else { return nil }
    }
    self.window = window
    self.slot = slot
    kernelChanged = bytes[5] & 1 != 0
    firmwareChanged = bytes[5] & 2 != 0
    tarbootChanged = bytes[5] & 4 != 0
    securityVersion = littleWord(bytes, at: 16, count: 8)
    bootSetSize = littleWord(bytes, at: 24, count: 8)
    bootSetDigest = Digest256(bytes, at: 32)
    bootSetSignatureSize = littleWord(bytes, at: 388, count: 4)
    bootSetSignatureDigest = Digest256(bytes, at: 392)
    kernelDigest = Digest256(bytes, at: 64)
    systemCallTable = Digest256(bytes, at: 96)
    baseRoot = Digest256(bytes, at: 128)
    targetRoot = Digest256(bytes, at: 160)
    deltaSize = littleWord(bytes, at: 192, count: 8)
    deltaDigest = Digest256(bytes, at: 200)
    guard consistent else { return nil }
  }

  /// Write the record into exactly `trainManifestBytes` bytes; false (and
  /// nothing written) for any other size.
  public func encode(into output: UnsafeMutableRawBufferPointer) -> Bool {
    guard output.count == trainManifestBytes, consistent else { return false }
    for i in 0..<trainManifestBytes { output[i] = 0 }
    output[0] = 0x54
    output[1] = 0x54
    output[2] = 0x52
    output[3] = 0x4e
    output[4] = 3
    output[15] = slot.rawValue
    output[5] = (kernelChanged ? 1 : 0) | (firmwareChanged ? 2 : 0) | (tarbootChanged ? 4 : 0)
    output[8] = train.year
    output[9] = train.month
    output[10] = train.week
    output[11] = UInt8(window.count)
    if let previous = previousTrain {
      output[12] = previous.year
      output[13] = previous.month
      output[14] = previous.week
    }
    putLittle(output, at: 16, count: 8, value: securityVersion)
    putLittle(output, at: 24, count: 8, value: bootSetSize)
    bootSetDigest.write(into: output, at: 32)
    putLittle(output, at: 388, count: 4, value: bootSetSignatureSize)
    bootSetSignatureDigest.write(into: output, at: 392)
    kernelDigest.write(into: output, at: 64)
    systemCallTable.write(into: output, at: 96)
    baseRoot.write(into: output, at: 128)
    targetRoot.write(into: output, at: 160)
    putLittle(output, at: 192, count: 8, value: deltaSize)
    deltaDigest.write(into: output, at: 200)
    for i in 0..<window.count {
      let train = window[i]
      output[232 + i * 3] = train.year
      output[233 + i * 3] = train.month
      output[234 + i * 3] = train.week
    }
    return true
  }
}
