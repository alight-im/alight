import KCore

public enum UserTagCheckMode: UInt8, Equatable, Sendable {
  case synchronous = 1
  case asymmetric = 2
}

/// §13.11 process-class policy on an MTE CPU. A development build uses the
/// synchronous mode even when the process is otherwise an application; without
/// MTE there is no user tag mode to enable.
public func userTagCheckMode(
  mte: Bool, systemProcess: Bool, driver: Bool, developmentBuild: Bool
) -> UserTagCheckMode? {
  guard mte else { return nil }
  if systemProcess || driver || developmentBuild { return .synchronous }
  return .asymmetric
}

/// Validate every 16-byte granule touched by a kernel copy to or from user
/// memory. The architecture copy routine supplies the memory tag for each
/// granule address; the logical pointer tag is in bits 56...59. Validation is
/// all-or-nothing here: a mismatched granule reports a tag fault before any
/// byte is copied by the caller.
public func userCopyTagsValid(
  pointer: UInt, length: Int, memoryTagAt: (UInt64) -> UInt8?
) -> Bool {
  guard length >= 0 else { return false }
  if length == 0 { return true }
  let address = UInt64(HeapTags.untag(pointer))
  let count = UInt64(length)
  guard validExtent(address, length: count) else { return false }
  let first = address & ~UInt64(15)
  let last = (address + count - 1) & ~UInt64(15)
  let expected = HeapTags.tagOf(pointer)
  var granule = first
  while true {
    guard let actual = memoryTagAt(granule), actual & 15 == expected else { return false }
    if granule == last { return true }
    granule += 16
  }
}
