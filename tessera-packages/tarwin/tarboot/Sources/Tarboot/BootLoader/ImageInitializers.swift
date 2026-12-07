// Validation of the optional `.tirinit` section carried by a native image.
// tarboot never runs initializers; it validates the whole signed image before
// measurement so a malformed initializer table cannot become a later boot-time
// process-start failure. The wire rules are the kernel loader's rules.

/// The first version-one `.tirinit` rule one image violates.
///
/// The cases are wire-contract evidence, not recovery instructions. Validation
/// stops at the first failure in table order, so several simultaneous defects
/// still produce deterministic evidence. Record-content cases describe the
/// first record that failed; carrying the record index would expose no
/// additional policy decision because initializer order itself is part of the
/// proof being validated.
public enum BootImageInitializerRefusal: Equatable, Sendable {
  /// The section inventory entry itself is duplicated, misplaced, overlapping
  /// loaded content or otherwise outside the non-loaded metadata contract.
  case malformedSection
  /// The `TINI` magic, version or reserved header fields are wrong, or the
  /// section is too short to hold the fixed header.
  case malformedHeader
  /// The byte extent is not exactly one header plus the declared number of
  /// tightly packed twenty-byte records.
  case recordCountMismatch
  /// Version one declares zero initializers. An absent `.tirinit` section is
  /// the only encoding of an empty initializer list.
  case emptyRecordCount
  /// The declared count is outside the bounded TVISA initializer namespace.
  case excessiveRecordCount
  /// A record's TVISA type tag is zero.
  case zeroTypeTag
  /// A record's reserved halfword is nonzero.
  case nonzeroReservedRecordField
  /// A record's TVISA global function index is not below 2^28.
  case invalidFunctionIndex
  /// A record's image RVA is not an aligned tagged local function entry of
  /// the same immutable image for its target architecture.
  case invalidEntryPoint
  /// Records are not in canonical strictly ascending `(priority, function
  /// index)` order. Boot admission validates order and never sorts input.
  case unorderedRecords
}

extension ELFReader {
  /// Whether `entry` names a valid aligned local function entry of this image.
  /// The preceding type tag and architecture landing-pad instruction are part
  /// of the entry encoding. `hint` is only a search cache across independent
  /// entries; validation never trusts it without proving the same load
  /// segment and displacement again.
  func validBootLocalEntry(
    _ entry: UInt64, tag: UInt32, machine: UInt16, programs: Range<Int>, hint: inout Int?
  ) -> Bool {
    let before: UInt64 = machine == ElfMachine.x64 ? 5 : 4
    guard entry & 15 == 0, entry >= before else { return false }
    func fileAddress(_ header: Int) -> Int? {
      let virtual = u64(header + 16)
      let start = entry - before
      guard u32(header) == 1, u32(header + 4) == 5, start >= virtual,
        imageContains(u64(header + 32), start - virtual, before + 4)
      else { return nil }
      return Int(u64(header + 8) + (entry - virtual))
    }
    var at = hint.flatMap { fileAddress($0) }
    if at == nil {
      for header in stride(from: programs.lowerBound, to: programs.upperBound, by: 56) {
        if let found = fileAddress(header) {
          at = found
          hint = header
          break
        }
      }
    }
    guard let at, u32(at - 4) == tag else { return false }
    switch machine {
    case ElfMachine.aarch64:
      return u32(at) == 0xd503_245f  // bti c
    case ElfMachine.x64:
      return bytes[at - 5] == 0xb8 && u32(at) == 0xfa1e_0ff3  // mov eax, tag; endbr64
    case ElfMachine.rv64:
      return u32(at) == (tag << 12 | 0x17)  // auipc zero, tag
    default:
      return false
    }
  }
}

/// Validate the optional non-loaded `.tirinit` section of an already
/// structurally inspected native image and return its initializer count.
///
/// Wire format version one is a sixteen-byte `TINI` header followed by tightly
/// packed twenty-byte records: image RVA, nonzero TVISA type tag, priority,
/// zero reserved halfword and TVISA global function index. Records must already
/// be in strictly ascending `(priority, function index)` order; tarboot never
/// sorts attacker-controlled image content. Every RVA must name a valid local
/// function entry of the same immutable image. Absence of the section is a
/// valid empty initializer list, represented as zero. Nil means the section is
/// malformed and the image must not be admitted as boot content; `refusal` then
/// names the first exact wire rule that failed in validation order.
func bootImageInitializerCount(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, machine: UInt16,
  refusal: inout BootImageInitializerRefusal?
) -> Int? {
  refusal = nil
  let reader = ELFReader(bytes: file)
  let extent: Range<Int>
  switch reader.findMetadataSection(".tirinit", programs: image.programHeaders, unloaded: true) {
  case .absent:
    return 0
  case .invalid:
    refusal = .malformedSection
    return nil
  case .found(let found):
    extent = found
  }

  guard extent.count >= 16,
    reader.u32(extent.lowerBound) == 0x494e_4954,  // "TINI"
    reader.u16(extent.lowerBound + 4) == 1,
    reader.u16(extent.lowerBound + 6) == 0,
    reader.u32(extent.lowerBound + 12) == 0
  else {
    refusal = .malformedHeader
    return nil
  }
  guard (extent.count - 16) % 20 == 0 else {
    refusal = .recordCountMismatch
    return nil
  }
  let count = Int(reader.u32(extent.lowerBound + 8))
  guard count != 0 else {
    refusal = .emptyRecordCount
    return nil
  }
  guard count == (extent.count - 16) / 20 else {
    refusal = .recordCountMismatch
    return nil
  }
  guard count < 1 << 28 else {
    refusal = .excessiveRecordCount
    return nil
  }

  var previousPriority: UInt16 = 0
  var previousIndex: UInt32 = 0
  var first = true
  var hint: Int?
  for index in 0..<count {
    let at = extent.lowerBound + 16 + index * 20
    let entry = reader.u64(at)
    let tag = reader.u32(at + 8)
    let priority = reader.u16(at + 12)
    let functionIndex = reader.u32(at + 16)
    guard tag != 0 else {
      refusal = .zeroTypeTag
      return nil
    }
    guard reader.u16(at + 14) == 0 else {
      refusal = .nonzeroReservedRecordField
      return nil
    }
    guard functionIndex < 1 << 28 else {
      refusal = .invalidFunctionIndex
      return nil
    }
    guard reader.validBootLocalEntry(
      entry, tag: tag, machine: machine, programs: image.programHeaders, hint: &hint)
    else {
      refusal = .invalidEntryPoint
      return nil
    }
    if !first {
      guard priority > previousPriority
        || (priority == previousPriority && functionIndex > previousIndex)
      else {
        refusal = .unorderedRecords
        return nil
      }
    }
    first = false
    previousPriority = priority
    previousIndex = functionIndex
  }
  return count
}
