// Tarwin §30.1 and TVISA §17.10: the kernel image's `.tirtrap` table as the
// panic path reads it. The loader validates user images when it installs
// them; a kernel image has no process loader behind it when one of its trap
// instructions runs. This type is therefore the kernel composition's one
// table owner: it validates the exact table shape and the architecture's
// trap-instruction bytes once at boot, then answers program-counter lookups
// by binary search without allocation.

/// The instruction encoding a kernel `.tirtrap` entry names.
public enum KernelTrapArchitecture: UInt8, Sendable, Equatable {
  case aarch64 = 1
  case x64 = 2
  case rv64 = 3
}

/// One validated kernel trap-site table.
///
/// `imageBase` is the runtime address corresponding to image offset zero and
/// `imageBytes` is the image byte extent the composition keeps mapped. The
/// table itself is inside that extent at `tableOffset`. Construction reads
/// the whole table and every trap instruction it names; lookup then reads
/// only the table. The image memory must be immutable, readable and pinned
/// for the life of the value, exactly as the kernel image's read-only load
/// segments are. Holes elsewhere in the extent are not read: only the table
/// and the exact instruction bytes named by valid entries are touched.
///
/// The table format is TVISA's `.tirtrap` format: a little-endian u32 count,
/// then that many eight-byte entries of u32 image offset, u16 code and zero
/// u16 padding. Offsets must strictly increase and the section must have no
/// trailing bytes. A malformed table yields no cursor at all; panic code
/// never falls back to scanning or trusting a prefix.
public struct KernelTrapTable: Sendable {
  /// Runtime address of image offset zero.
  public let imageBase: UInt64
  /// Bytes in the image extent used for bounds decisions.
  public let imageBytes: UInt64
  /// Image offset of the first table byte.
  public let tableOffset: UInt64
  /// Bytes of the whole table, including its count.
  public let tableBytes: UInt64
  /// Number of validated entries.
  public let entryCount: Int
  private let architecture: KernelTrapArchitecture

  /// Validate and adopt the table. Nil when the table is outside the image,
  /// has a malformed length, count, ordering or padding, or when any entry's
  /// instruction bytes are not exactly the architecture's encoding of the
  /// entry's code.
  // Invariant: for the life of the table, imageBase plus every offset below
  // imageBytes that construction or lookup reads names immutable readable
  // memory. The caller establishes that invariant from the loaded kernel
  // image; this type can check arithmetic and content, not page presence.
  @_semantics("tarwin.context.any")
  public init?(
    architecture: KernelTrapArchitecture, imageBase: UInt64, imageBytes: UInt64,
    tableOffset: UInt64, tableBytes: UInt64
  ) {
    guard tableBytes >= 4,
      tableOffset <= imageBytes,
      tableBytes <= imageBytes - tableOffset,
      let countBytes = Self.read32(imageBase: imageBase, imageBytes: imageBytes, offset: tableOffset)
    else { return nil }
    let entries = UInt64(countBytes)
    guard tableBytes == 4 + entries * 8 else { return nil }

    var previous: UInt32? = nil
    var index: UInt64 = 0
    while index < entries {
      let entry = tableOffset + 4 + index * 8
      guard let offset = Self.read32(
        imageBase: imageBase, imageBytes: imageBytes, offset: entry),
        let code = Self.read16(
          imageBase: imageBase, imageBytes: imageBytes, offset: entry + 4),
        let padding = Self.read16(
          imageBase: imageBase, imageBytes: imageBytes, offset: entry + 6),
        padding == 0,
        previous.map({ offset > $0 }) ?? true,
        Self.validInstruction(
          architecture: architecture, imageBase: imageBase, imageBytes: imageBytes,
          offset: UInt64(offset), code: code)
      else { return nil }
      previous = offset
      index += 1
    }

    self.architecture = architecture
    self.imageBase = imageBase
    self.imageBytes = imageBytes
    self.tableOffset = tableOffset
    self.tableBytes = tableBytes
    entryCount = Int(countBytes)
  }

  /// The section 35 trap code of the instruction at runtime program counter
  /// `pc`, or nil when `pc` is outside this image's u32 trap offsets or is
  /// not a validated trap site. Lookup is binary and performs no allocation.
  // Invariant: the pinned immutable image memory validated at construction
  // remains readable and unchanged; only table bytes are read here.
  @_semantics("tarwin.context.any")
  public func code(at pc: UInt64) -> UInt16? {
    guard pc >= imageBase else { return nil }
    let displacement = pc - imageBase
    guard displacement <= UInt64(UInt32.max) else { return nil }
    let wanted = UInt32(displacement)
    var low = 0
    var high = entryCount
    while low < high {
      let middle = low + (high - low) / 2
      let entry = tableOffset + 4 + UInt64(middle) * 8
      guard let found = Self.read32(
        imageBase: imageBase, imageBytes: imageBytes, offset: entry)
      else { return nil }
      if found < wanted {
        low = middle + 1
      } else if found > wanted {
        high = middle
      } else {
        return Self.read16(imageBase: imageBase, imageBytes: imageBytes, offset: entry + 4)
      }
    }
    return nil
  }

  @_semantics("tarwin.context.any")
  private static func address(imageBase: UInt64, imageBytes: UInt64, offset: UInt64) -> UInt64? {
    guard offset < imageBytes, imageBase <= UInt64.max - offset else { return nil }
    return imageBase + offset
  }

  // Invariant: the caller checked that the image offset is inside the
  // declared extent; the composition guarantees the addressed byte is
  // readable immutable image memory. Unaligned access is avoided by reading
  // every multibyte value one byte at a time.
  @_semantics("tarwin.context.any")
  private static func read8(imageBase: UInt64, imageBytes: UInt64, offset: UInt64) -> UInt8? {
    guard let value = address(imageBase: imageBase, imageBytes: imageBytes, offset: offset),
      let bits = UInt(exactly: value),
      let pointer = unsafe UnsafeRawPointer(bitPattern: bits)
    else { return nil }
    return unsafe pointer.load(as: UInt8.self)
  }

  @_semantics("tarwin.context.any")
  private static func read16(imageBase: UInt64, imageBytes: UInt64, offset: UInt64) -> UInt16? {
    guard offset < imageBytes, 2 <= imageBytes - offset,
      let low = read8(imageBase: imageBase, imageBytes: imageBytes, offset: offset),
      let high = read8(imageBase: imageBase, imageBytes: imageBytes, offset: offset + 1)
    else { return nil }
    return UInt16(low) | UInt16(high) << 8
  }

  @_semantics("tarwin.context.any")
  private static func read32(imageBase: UInt64, imageBytes: UInt64, offset: UInt64) -> UInt32? {
    guard offset < imageBytes, 4 <= imageBytes - offset else { return nil }
    var value: UInt32 = 0
    var index: UInt64 = 0
    while index < 4 {
      guard let byte = read8(
        imageBase: imageBase, imageBytes: imageBytes, offset: offset + index)
      else { return nil }
      value |= UInt32(byte) << UInt32(index * 8)
      index += 1
    }
    return value
  }

  @_semantics("tarwin.context.any")
  private static func instruction32(
    imageBase: UInt64, imageBytes: UInt64, offset: UInt64
  ) -> UInt32? {
    read32(imageBase: imageBase, imageBytes: imageBytes, offset: offset)
  }

  /// Whether the bytes at the entry's image offset are exactly the target
  /// architecture's trap sequence for `code`. These encodings are TVISA
  /// §17.10's and intentionally match the user-image validator of
  /// tarwin-loader byte for byte.
  @_semantics("tarwin.context.any")
  private static func validInstruction(
    architecture: KernelTrapArchitecture, imageBase: UInt64, imageBytes: UInt64,
    offset: UInt64, code: UInt16
  ) -> Bool {
    switch architecture {
    case .aarch64:
      guard let instruction = instruction32(
        imageBase: imageBase, imageBytes: imageBytes, offset: offset)
      else { return false }
      return instruction == 0xd420_0000 | (UInt32(code) << 5)
    case .x64:
      guard offset < imageBytes, 7 <= imageBytes - offset,
        let first = read8(imageBase: imageBase, imageBytes: imageBytes, offset: offset),
        let second = read8(imageBase: imageBase, imageBytes: imageBytes, offset: offset + 1),
        let third = read8(imageBase: imageBase, imageBytes: imageBytes, offset: offset + 2),
        let immediate = read32(
          imageBase: imageBase, imageBytes: imageBytes, offset: offset + 3)
      else { return false }
      return first == 0x0f && second == 0xb9 && third == 0x80
        && immediate == UInt32(code)
    case .rv64:
      let value = UInt32(code)
      if value < 2048 {
        guard offset >= 4,
          let materialize = instruction32(
            imageBase: imageBase, imageBytes: imageBytes, offset: offset - 4),
          let trap = instruction32(
            imageBase: imageBase, imageBytes: imageBytes, offset: offset)
        else { return false }
        return materialize == (value << 20 | 0x293) && trap == 0x0010_0073
      }
      guard offset >= 8,
        let highInstruction = instruction32(
          imageBase: imageBase, imageBytes: imageBytes, offset: offset - 8),
        let lowInstruction = instruction32(
          imageBase: imageBase, imageBytes: imageBytes, offset: offset - 4),
        let trap = instruction32(
          imageBase: imageBase, imageBytes: imageBytes, offset: offset)
      else { return false }
      let high = (value + 0x800) >> 12
      let low = value &- (high << 12)
      return highInstruction == (high << 12 | 0x2b7)
        && lowInstruction == ((low & 0xfff) << 20 | 5 << 15 | 0x29b)
        && trap == 0x0010_0073
    }
  }
}
