import KCore

/// The decoded fields of a revision-1 Tarwin boot information block (TBIB).
///
/// Appendix A.1 defines the TBIB as a 4 KiB little-endian byte protocol. This
/// Swift value is only the decoded field representation: its in-memory layout is
/// not the wire format, and neither encoding nor decoding transfers ownership of
/// the physical objects named by these addresses. All address fields are physical
/// addresses unless their names say otherwise.
public struct BootInfo {
  /// The nonzero two-digit year (`YY`) of the producing Tarwin train.
  public var year: UInt8
  /// The calendar month (`1...12`) of the producing Tarwin train.
  public var month: UInt8
  /// The week (`1...5`) within the producing train's month.
  public var week: UInt8
  /// Physical base address of the immutable memory-map byte extent.
  ///
  /// The extent contains `mapCount` consecutive 32-byte revision-1 memory
  /// descriptors. A valid block never leaves this zero.
  public var mapAddress: UInt64
  /// Number of 32-byte memory descriptors at `mapAddress`.
  ///
  /// The count must be nonzero and its multiplication by 32 must be representable
  /// as a physical extent.
  public var mapCount: UInt64
  /// Physical address of the ACPI root system description pointer, or zero when
  /// no ACPI root is handed off.
  ///
  /// A valid revision-1 block supplies at least one of this root and
  /// `deviceTree`; deep alignment, backing and ownership checks belong to the
  /// handoff admission layer.
  public var rsdp: UInt64
  /// Physical base address of the flattened device tree, or zero when no device
  /// tree is handed off.
  public var deviceTree: UInt64
  /// Physical base address of the fixed 64-bit UEFI system table, or zero when
  /// the boot does not hand one to the kernel.
  public var uefiTable: UInt64
  /// Physical base address of the linear framebuffer aperture, or zero when the
  /// boot describes no framebuffer.
  ///
  /// A nonzero base is meaningful only together with the dimension, stride and
  /// format fields below; the aperture is physical memory and is not mapped by
  /// decoding the block.
  public var framebuffer: UInt64
  /// Physical base address of the selected boot-set byte extent.
  ///
  /// A valid block never leaves this zero. The extent identifies bytes whose
  /// ownership and measurement are proven separately.
  public var bootSet: UInt64
  /// Byte length of the boot-set extent at `bootSet`.
  ///
  /// A valid block requires a nonzero, representable extent.
  public var bootSetSize: UInt64
  /// Bytes 0...7 of the 64-byte boot entropy seed, in little-endian word order.
  public var entropy0: UInt64
  /// Bytes 8...15 of the 64-byte boot entropy seed, in little-endian word order.
  public var entropy1: UInt64
  /// Bytes 16...23 of the 64-byte boot entropy seed, in little-endian word order.
  public var entropy2: UInt64
  /// Bytes 24...31 of the 64-byte boot entropy seed, in little-endian word order.
  public var entropy3: UInt64
  /// Bytes 32...39 of the 64-byte boot entropy seed, in little-endian word order.
  public var entropy4: UInt64
  /// Bytes 40...47 of the 64-byte boot entropy seed, in little-endian word order.
  public var entropy5: UInt64
  /// Bytes 48...55 of the 64-byte boot entropy seed, in little-endian word order.
  public var entropy6: UInt64
  /// Bytes 56...63 of the 64-byte boot entropy seed, in little-endian word order.
  public var entropy7: UInt64
  /// Physical base address of the measured-boot event log, or zero when no log
  /// is handed off.
  ///
  /// This value is zero exactly when `logSize` is zero in a structurally valid
  /// block.
  public var logAddress: UInt64
  /// Byte length of the optional measured-boot event log at `logAddress`.
  ///
  /// A nonzero length must form a representable physical extent.
  public var logSize: UInt64
  /// Randomized upper-half virtual base address of the kernel image.
  ///
  /// A valid block requires this nonzero and at least 4 KiB aligned. It is a
  /// virtual address unlike the physical object addresses around it.
  public var kernelVirtual: UInt64
  /// Randomized physical base address of the kernel image.
  ///
  /// A valid block requires at least 4 KiB alignment. Zero remains representable
  /// because physical placement is random among suitable memory.
  public var kernelPhysical: UInt64
  /// Revision-1 boot option bits carried opaquely by this package.
  ///
  /// Structural TBIB validation does not constrain this word; consumers apply the
  /// meanings assigned by the architecture and boot protocol layers that own them.
  public var options: UInt64
  /// Physical base address of a preserved previous-panic record, or zero when no
  /// record is handed off.
  ///
  /// When nonzero, ownership admission requires this to be the base of a memory
  /// map extent of the panic-record kind, not merely an address inside one.
  public var panicRecord: UInt64
  /// Visible width of the framebuffer in pixels, or zero with the other display
  /// fields when no framebuffer is described.
  public var width: UInt32
  /// Visible height of the framebuffer in pixel rows, or zero with the other
  /// display fields when no framebuffer is described.
  public var height: UInt32
  /// Framebuffer row stride in pixels, including any padding after `width`.
  public var stride: UInt32
  /// Framebuffer pixel channel ordering.
  ///
  /// Format 0 places red in a pixel's low byte; format 1 places blue there. Other
  /// values are not valid revision-1 display descriptions.
  public var format: UInt32
  /// Boot slot selected by tarboot: 0 or 1 for the normal slots, or 2 for the
  /// independently verified recovery boot.
  public var slot: UInt8
  /// Boot security-state bits defined by the boot protocol.
  ///
  /// The low five bits may be nonzero in a valid revision-1 block; the top three
  /// bits must be zero. Structural validation preserves the value without deciding
  /// the security policy attached to individual bits.
  public var security: UInt8
}

/// Return the all-zero decoded TBIB value used as a producer or decoder starting
/// point.
///
/// The result is intentionally not a valid boot handoff: callers populate the
/// required train, memory, boot-set and kernel fields before validation.
public func emptyBootInfo() -> BootInfo {
  return BootInfo(
    year: 0,
    month: 0,
    week: 0,
    mapAddress: 0,
    mapCount: 0,
    rsdp: 0,
    deviceTree: 0,
    uefiTable: 0,
    framebuffer: 0,
    bootSet: 0,
    bootSetSize: 0,
    entropy0: 0,
    entropy1: 0,
    entropy2: 0,
    entropy3: 0,
    entropy4: 0,
    entropy5: 0,
    entropy6: 0,
    entropy7: 0,
    logAddress: 0,
    logSize: 0,
    kernelVirtual: 0,
    kernelPhysical: 0,
    options: 0,
    panicRecord: 0,
    width: 0,
    height: 0,
    stride: 0,
    format: 0,
    slot: 0,
    security: 0)
}

/// Return whether a 4 KiB TBIB can occupy the start of the byte capacity at
/// `address`.
///
/// The block must be 4 KiB aligned, at least 4 KiB of capacity must be present,
/// and the extent arithmetic must be representable. This is checked address
/// arithmetic only; it neither maps nor takes ownership of the memory.
///
/// - Parameters:
///   - address: Physical base address proposed for the block.
///   - capacity: Bytes independently known to be available at `address`.
public func bootBlockFits(_ address: UInt64, capacity: UInt64) -> Bool {
  return capacity >= 4096 && alignedTo(address, alignment: 4096)
    && validExtent(address, length: 4096)
}

func validBootMapping(_ bytes: UnsafeRawBufferPointer) -> Bool {
  guard !bytes.isEmpty, let base = bytes.baseAddress else { return false }
  return UInt(bytes.count) <= UInt.max - UInt(bitPattern: base)
}

/// Return whether decoded fields satisfy the revision-1 structural invariants.
///
/// Validation covers the nonzero release-train shape, memory-map and boot-set
/// extents, optional event-log pairing and extent arithmetic, randomized kernel
/// base placement, slot number and representable security bits. It deliberately
/// does not prove train-window acceptance, authenticate measurements, validate
/// the memory-map entries themselves, or establish ownership of the external
/// physical spans those fields name; handoff admission layers those proofs over
/// this byte-level check. Address arithmetic here does not confer ownership of
/// external memory.
public func validBootInfo(_ info: BootInfo) -> Bool {
  if info.mapAddress == 0 || info.mapCount == 0
    || info.mapCount > UInt64(0xffff_ffff_ffff_ffff) / 32
  {
    return false
  }
  if !validExtent(info.mapAddress, length: info.mapCount * 32) { return false }
  if info.rsdp == 0 && info.deviceTree == 0 { return false }
  if info.bootSet == 0 || info.bootSetSize == 0
    || !validExtent(info.bootSet, length: info.bootSetSize)
  { return false }
  if (info.logAddress == 0) != (info.logSize == 0) { return false }
  if info.logSize != 0 && !validExtent(info.logAddress, length: info.logSize) { return false }
  // BO-018: a bootable revision-1 block carries a valid nonzero YY.M.W train
  // and the randomized kernel bases. The virtual base is nonzero upper-half;
  // both bases are at least 4 KiB aligned, while a physical base of zero
  // remains representable because placement is random among suitable memory.
  if info.year == 0 || info.week > 5 { return false }
  if info.kernelVirtual == 0 || info.kernelVirtual & (UInt64(1) << 63) == 0
    || info.kernelVirtual & 4095 != 0 || info.kernelPhysical & 4095 != 0
  { return false }
  return info.slot <= 2 && (info.security & 0xe0) == 0 && info.month >= 1 && info.month <= 12
    && info.week >= 1
}

func packedBootWord(_ info: BootInfo, offset: UInt64) -> UInt64 {
  if offset == 0 {
    return UInt64(0x4249_4254) | (UInt64(info.year) << 32) | (UInt64(info.month) << 40)
      | (UInt64(info.week) << 48) | (UInt64(1) << 56)
  }
  if offset == 8 { return 4096 }
  if offset == 64 { return UInt64(info.width) | (UInt64(info.height) << 32) }
  if offset == 72 { return UInt64(info.stride) | (UInt64(info.format) << 32) }
  if offset == 176 { return UInt64(info.slot) | (UInt64(info.security) << 8) }
  if offset == 16 { return info.mapAddress }
  if offset == 24 { return info.mapCount }
  if offset == 32 { return info.rsdp }
  if offset == 40 { return info.deviceTree }
  if offset == 48 { return info.uefiTable }
  if offset == 56 { return info.framebuffer }
  if offset == 80 { return info.bootSet }
  if offset == 88 { return info.bootSetSize }
  if offset == 96 { return info.entropy0 }
  if offset == 104 { return info.entropy1 }
  if offset == 112 { return info.entropy2 }
  if offset == 120 { return info.entropy3 }
  if offset == 128 { return info.entropy4 }
  if offset == 136 { return info.entropy5 }
  if offset == 144 { return info.entropy6 }
  if offset == 152 { return info.entropy7 }
  if offset == 160 { return info.logAddress }
  if offset == 168 { return info.logSize }
  if offset == 184 { return info.kernelVirtual }
  if offset == 192 { return info.kernelPhysical }
  if offset == 200 { return info.options }
  if offset == 208 { return info.panicRecord }
  return 0
}

/// Emit one little-endian byte of the 4 KiB revision-1 wire encoding.
///
/// Offsets `0..<4096` form the complete block. Reserved bytes and bytes outside
/// defined fields encode as zero. Producers are expected to validate the block
/// with `validBootInfo` and its placement with `bootBlockFits` before emission;
/// this function performs byte serialization only and does not make an invalid
/// value bootable.
///
/// - Parameters:
///   - info: Decoded fields to serialize.
///   - offset: Byte offset in the TBIB wire block.
public func bootInfoByte(_ info: BootInfo, offset: UInt64) -> UInt8 {
  let word = packedBootWord(info, offset: offset & UInt64(0xffff_ffff_ffff_fff8))
  return UInt8((word >> ((offset & 7) * 8)) & 255)
}

func unpackBootWord(_ info: inout BootInfo, offset: UInt64, value: UInt64) -> Bool {
  if offset == 0 {
    if (value & 0xffff_ffff) != 0x4249_4254 || value >> 56 != 1 { return false }
    info.year = UInt8((value >> 32) & 255)
    info.month = UInt8((value >> 40) & 255)
    info.week = UInt8((value >> 48) & 255)
  } else if offset == 8 {
    return value == 4096
  } else if offset == 64 {
    info.width = UInt32(value & 0xffff_ffff)
    info.height = UInt32(value >> 32)
  } else if offset == 72 {
    info.stride = UInt32(value & 0xffff_ffff)
    info.format = UInt32(value >> 32)
  } else if offset == 176 {
    if value >> 16 != 0 { return false }
    info.slot = UInt8(value & 255)
    info.security = UInt8(value >> 8)
  } else if offset == 16 {
    info.mapAddress = value
  } else if offset == 24 {
    info.mapCount = value
  } else if offset == 32 {
    info.rsdp = value
  } else if offset == 40 {
    info.deviceTree = value
  } else if offset == 48 {
    info.uefiTable = value
  } else if offset == 56 {
    info.framebuffer = value
  } else if offset == 80 {
    info.bootSet = value
  } else if offset == 88 {
    info.bootSetSize = value
  } else if offset == 96 {
    info.entropy0 = value
  } else if offset == 104 {
    info.entropy1 = value
  } else if offset == 112 {
    info.entropy2 = value
  } else if offset == 120 {
    info.entropy3 = value
  } else if offset == 128 {
    info.entropy4 = value
  } else if offset == 136 {
    info.entropy5 = value
  } else if offset == 144 {
    info.entropy6 = value
  } else if offset == 152 {
    info.entropy7 = value
  } else if offset == 160 {
    info.logAddress = value
  } else if offset == 168 {
    info.logSize = value
  } else if offset == 184 {
    info.kernelVirtual = value
  } else if offset == 192 {
    info.kernelPhysical = value
  } else if offset == 200 {
    info.options = value
  } else if offset == 208 {
    info.panicRecord = value
  } else {
    return value == 0
  }
  return true
}

/// Incremental decoder for exactly one 4 KiB revision-1 TBIB wire block.
///
/// Bytes must be supplied in order through `acceptBootByte`. The decoder checks
/// fixed header bytes, the revision number and reserved words as each little-endian
/// word completes. A structural error or an extra byte permanently invalidates the
/// state; no later byte can make it valid again. Decoding is byte processing only
/// and does not dereference or acquire the physical objects named by the block.
public struct BootDecoder {
  fileprivate var info: BootInfo
  fileprivate var nextByte: UInt64
  fileprivate var pending: UInt64
  fileprivate var invalid: Bool

  /// The decoded handoff fields once exactly 4,096 well-formed bytes have been
  /// accepted and the result passes `validBootInfo`, or `nil` before then.
  public var decoded: BootInfo? { completeBootInfo(self) ? info : nil }
}

/// Begin decoding a TBIB whose producer places it at `address` within `capacity`
/// available bytes.
///
/// The initial placement is checked with `bootBlockFits`. If it cannot hold the
/// block, the returned decoder is already invalid and rejects every byte.
///
/// - Parameters:
///   - address: Physical base address of the block being decoded.
///   - capacity: Bytes independently known to be available at that address.
public func beginBootInfo(_ address: UInt64, capacity: UInt64) -> BootDecoder {
  return BootDecoder(
    info: emptyBootInfo(), nextByte: 0, pending: 0,
    invalid: !bootBlockFits(address, capacity: capacity))
}

/// Consume the next wire byte in block order.
///
/// The function returns `false` when the byte completes a malformed word, when
/// the decoder was already invalid, or when more than 4,096 bytes are supplied.
/// Failure is sticky so a corrupted prefix cannot be reinterpreted by continuing
/// the stream.
///
/// - Parameters:
///   - state: Decoder state to advance.
///   - byte: The next byte at the decoder's current block offset.
/// - Returns: Whether the decoder remains structurally valid after this byte.
public func acceptBootByte(_ state: inout BootDecoder, byte: UInt8) -> Bool {
  if state.invalid || state.nextByte >= 4096 {
    state.invalid = true
    return false
  }
  let index = state.nextByte & 7
  state.pending = state.pending | (UInt64(byte) << (index * 8))
  state.nextByte += 1
  if index == 7 {
    state.invalid = !unpackBootWord(&state.info, offset: state.nextByte - 8, value: state.pending)
    state.pending = 0
  }
  return !state.invalid
}

/// Return whether the decoder has accepted exactly one complete, structurally
/// valid revision-1 block.
///
/// Completion is not handoff admission. The caller still checks the producing
/// train against the approved 52-entry release history and validates all external
/// physical spans and their ownership before handing them to memory management.
public func completeBootInfo(_ state: BootDecoder) -> Bool {
  return !state.invalid && state.nextByte == 4096 && validBootInfo(state.info)
}
