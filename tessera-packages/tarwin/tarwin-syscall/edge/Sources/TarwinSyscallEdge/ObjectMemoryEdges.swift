import TarwinSyscallExact

/// Exact wire edges of the object and memory-object calls of LibTessera
/// sections 3 and 6. These validators cover only facts user operands carry;
/// object existence, type, rights, quota, backing and architecture-specific
/// page facts remain production-kernel evidence.

/// RFC 3629 validation of one already copied textual wire field. Syscall
/// providers validate the kernel snapshot rather than user memory that a
/// racing thread can still mutate. Overlong encodings, surrogate halves,
/// truncated sequences and scalars above U+10FFFF are malformed.
// Invariant: `index` advances only after the continuation bytes of that
// sequence were proved present, so every read is inside `bytes`.
public func utf8WireValid(_ bytes: UnsafeRawBufferPointer) -> Bool {
  var index = 0
  while index < bytes.count {
    let first = unsafe bytes[index]
    if first < 0x80 {
      index += 1
    } else if first >= 0xc2 && first <= 0xdf {
      guard index + 1 < bytes.count, unsafe bytes[index + 1] & 0xc0 == 0x80 else { return false }
      index += 2
    } else if first >= 0xe0 && first <= 0xef {
      guard index + 2 < bytes.count else { return false }
      let second = unsafe bytes[index + 1]
      let third = unsafe bytes[index + 2]
      guard third & 0xc0 == 0x80 else { return false }
      switch first {
      case 0xe0:
        guard second >= 0xa0 && second <= 0xbf else { return false }
      case 0xed:
        guard second >= 0x80 && second <= 0x9f else { return false }
      default:
        guard second & 0xc0 == 0x80 else { return false }
      }
      index += 3
    } else if first >= 0xf0 && first <= 0xf4 {
      guard index + 3 < bytes.count else { return false }
      let second = unsafe bytes[index + 1]
      guard unsafe bytes[index + 2] & 0xc0 == 0x80,
        unsafe bytes[index + 3] & 0xc0 == 0x80
      else { return false }
      switch first {
      case 0xf0:
        guard second >= 0x90 && second <= 0xbf else { return false }
      case 0xf4:
        guard second >= 0x80 && second <= 0x8f else { return false }
      default:
        guard second & 0xc0 == 0x80 else { return false }
      }
      index += 4
    } else {
      return false
    }
  }
  return true
}

public enum ObjectNameWireIssue: Equatable, Sendable {
  case nameTooLong
  case invalidSpan(UserSpanRefusal)
  case malformedUTF8
  case copyFailed
}

public enum ObjectNameWireAssessment: Equatable, Sendable {
  case valid
  case refused(ObjectNameWireIssue)
}

/// The common edge of the 64-byte object and process names. `copied` is the
/// immutable kernel snapshot of exactly the bytes in the named span; nil
/// models a copy failure, which is InvalidArgument rather than malformed
/// UTF-8. Length is judged before span or contents because the ABI names that
/// error independently.
public func assessObjectNameWire(
  address: UInt64, byteCount: UInt64, copied: UnsafeRawBufferPointer?,
  userRange: Range<UInt64>
) -> ObjectNameWireAssessment {
  guard byteCount <= 64 else { return .refused(.nameTooLong) }
  switch assessUserByteSpan(address: address, byteCount: byteCount, userRange: userRange) {
  case .valid:
    break
  case .zeroLengthNoAccess:
    guard byteCount == 0 else { return .refused(.invalidSpan(.emptyUserRange)) }
  case .refused(let refusal):
    return .refused(.invalidSpan(refusal))
  }
  guard let copied = unsafe copied, copied.count == Int(byteCount) else {
    return .refused(.copyFailed)
  }
  guard unsafe utf8WireValid(copied) else { return .refused(.malformedUTF8) }
  return .valid
}

public enum HandleRightsOperation: Equatable, Sendable {
  case duplicate
  case replace
}

public enum HandleRightsWireIssue: Equatable, Sendable {
  case sameNotPermitted
  case reservedBits(UInt64)
}

public enum HandleRightsWireAssessment: Equatable, Sendable {
  case valid
  case refused(HandleRightsWireIssue)
}

/// Handle.duplicate admits the all-ones `same` sentinel; Handle.replace does
/// not. Every other word must be a subset of the 32 low generic/type right
/// bits. Whether a nominally valid mask exceeds the source handle is object
/// evidence rather than wire shape.
public func assessHandleRightsWire(
  _ rights: UInt64, operation: HandleRightsOperation
) -> HandleRightsWireAssessment {
  if rights == UInt64.max {
    return operation == .duplicate ? .valid : .refused(.sameNotPermitted)
  }
  let reserved = rights & ~UInt64(0xffff_ffff)
  guard reserved == 0 else { return .refused(.reservedBits(reserved)) }
  return .valid
}

public enum ObjectWaitWireIssue: Equatable, Sendable {
  case maskNotUInt32
  case emptyMask
  case unknownOption(UInt64)
}

public enum ObjectWaitWireAssessment: Equatable, Sendable {
  case valid(mask: UInt32)
  case refused(ObjectWaitWireIssue)
}

/// The generic synchronous Object.wait wire edge: the mask is a nonzero
/// UInt32. Which bits are waitable is object-kind evidence checked by the
/// object layer, not a fact this validator invents.
public func assessObjectWaitWire(_ maskWord: UInt64) -> ObjectWaitWireAssessment {
  guard let mask = UInt32(exactly: maskWord) else { return .refused(.maskNotUInt32) }
  guard mask != 0 else { return .refused(.emptyMask) }
  return .valid(mask: mask)
}

/// The generic Object.waitAsync wire edge. Options are LibTessera's Once,
/// Repeat and Edge ordinal values 0, 1 and 2. Unlike a synchronous wait, an
/// asynchronous zero mask is valid wire input: it can never be satisfied but
/// still occupies, cancels, migrates and destroys exactly one observer.
/// Width and option shape remain independent of object-kind vocabulary.
public func assessObjectWaitAsyncWire(
  maskWord: UInt64, optionWord: UInt64
) -> ObjectWaitWireAssessment {
  guard let mask = UInt32(exactly: maskWord) else { return .refused(.maskNotUInt32) }
  guard optionWord <= 2 else { return .refused(.unknownOption(optionWord)) }
  return .valid(mask: mask)
}

public enum ObjectInfoWireIssue: Equatable, Sendable {
  case topicNotUInt32
  case versionNotUInt32
  case invalidOutputSpan(UserSpanRefusal)
}

public enum ObjectInfoWireShape: Equatable, Sendable {
  case valid(topic: UInt32, version: UInt32, byteCount: UInt64)
  case refused(ObjectInfoWireIssue)
}

/// Object.info carries width-exact topic and version words plus the entire
/// caller-declared output span. Topic/type matching, whether a version is
/// served and whether the capacity is sufficient are object-owner evidence;
/// a zero capacity performs no user access and is valid wire input even at an
/// arbitrary address.
public func assessObjectInfoWire(
  topicWord: UInt64, versionWord: UInt64,
  address: UInt64, byteCount: UInt64,
  userRange: Range<UInt64>
) -> ObjectInfoWireShape {
  guard let topic = UInt32(exactly: topicWord) else { return .refused(.topicNotUInt32) }
  guard let version = UInt32(exactly: versionWord) else { return .refused(.versionNotUInt32) }
  switch assessUserByteSpan(address: address, byteCount: byteCount, userRange: userRange) {
  case .valid, .zeroLengthNoAccess:
    return .valid(topic: topic, version: version, byteCount: byteCount)
  case .refused(let refusal):
    return .refused(.invalidOutputSpan(refusal))
  }
}

public enum MemoryIOWireIssue: Equatable, Sendable {
  /// The object byte interval cannot be represented in the machine Int
  /// geometry the memory object implementation uses. Production classifies
  /// this fixed interval failure as OutOfRange before object lookup; object
  /// bounds proper remain owner evidence.
  case objectExtentNotRepresentable
  case invalidUserSpan(UserSpanRefusal)
}

public enum MemoryIOWireAssessment: Equatable, Sendable {
  case valid(byteCount: UInt64)
  case refused(MemoryIOWireIssue)
}

/// The user-memory half of Memory.read and Memory.write. Direction does not
/// change the wire-span rule. The object interval itself first has to be
/// representable in the machine Int geometry the production object calls use;
/// object bounds are still memory-owner evidence rather than wire shape. The
/// entire byte-address operand must then be a user span. A zero byte count
/// performs no user access and is valid at any address, but it does not make
/// an unrepresentable object interval representable.
public func assessMemoryIOWire(
  objectOffset: UInt64, address: UInt64, byteCount: UInt64, userRange: Range<UInt64>
) -> MemoryIOWireAssessment {
  let machineMax = UInt64(Int.max)
  guard objectOffset <= machineMax, byteCount <= machineMax,
    objectOffset <= machineMax - byteCount
  else { return .refused(.objectExtentNotRepresentable) }
  switch assessUserByteSpan(address: address, byteCount: byteCount, userRange: userRange) {
  case .valid, .zeroLengthNoAccess:
    return .valid(byteCount: byteCount)
  case .refused(let refusal):
    return .refused(.invalidUserSpan(refusal))
  }
}

public enum MemoryObjectWireField: Equatable, Sendable {
  case size
  case offset
  case length
}

public enum MemoryObjectWireIssue: Equatable, Sendable {
  case invalidMachinePageSize(UInt64)
  case zeroSize
  case zeroLength
  case notWholePages(MemoryObjectWireField)
  case notMachineRepresentable(MemoryObjectWireField)
  case unknownCreateOptions(UInt64)
  case unknownSliceOptions(UInt64)
}

public enum MemoryObjectWireAssessment: Equatable, Sendable {
  case valid
  case refused(MemoryObjectWireIssue)
}

private func memoryPageSizeValid(_ pageSize: UInt64) -> Bool {
  pageSize >= 4096 && pageSize & (pageSize - 1) == 0
}

/// Memory.create is a nonzero number of whole pages of the machine on which
/// the call executes. The five option bits are exactly Resizable,
/// Contiguous, DeviceShareable, Discardable and NoCommit.
public func assessMemoryCreateWire(
  size: UInt64, options: UInt64, machinePageSize: UInt64
) -> MemoryObjectWireAssessment {
  guard memoryPageSizeValid(machinePageSize) else {
    return .refused(.invalidMachinePageSize(machinePageSize))
  }
  guard size != 0 else { return .refused(.zeroSize) }
  guard size % machinePageSize == 0 else { return .refused(.notWholePages(.size)) }
  guard size / machinePageSize <= UInt64(Int.max) else {
    return .refused(.notMachineRepresentable(.size))
  }
  let unknown = options & ~UInt64(0x1f)
  guard unknown == 0 else { return .refused(.unknownCreateOptions(unknown)) }
  return .valid
}

/// Memory.resize uses whole machine pages. Unlike creation, zero is a valid
/// shrinking edge and object resizability remains Manage/backing evidence.
public func assessMemoryResizeWire(
  size: UInt64, machinePageSize: UInt64
) -> MemoryObjectWireAssessment {
  guard memoryPageSizeValid(machinePageSize) else {
    return .refused(.invalidMachinePageSize(machinePageSize))
  }
  guard size % machinePageSize == 0 else { return .refused(.notWholePages(.size)) }
  guard size / machinePageSize <= UInt64(Int.max) else {
    return .refused(.notMachineRepresentable(.size))
  }
  return .valid
}

/// Memory.slice names a nonempty whole-page window whose offset+length is
/// representable. Object bounds are OutOfRange evidence, so they are not
/// collapsed into this malformed-wire result. Slice options are Shared (0)
/// or CopyOnWrite (1).
public func assessMemorySliceWire(
  offset: UInt64, length: UInt64, options: UInt64, machinePageSize: UInt64
) -> MemoryObjectWireAssessment {
  guard memoryPageSizeValid(machinePageSize) else {
    return .refused(.invalidMachinePageSize(machinePageSize))
  }
  guard length != 0 else { return .refused(.zeroLength) }
  guard offset % machinePageSize == 0 else { return .refused(.notWholePages(.offset)) }
  guard length % machinePageSize == 0 else { return .refused(.notWholePages(.length)) }
  guard offset <= UInt64(Int.max) else { return .refused(.notMachineRepresentable(.offset)) }
  guard length <= UInt64(Int.max) else { return .refused(.notMachineRepresentable(.length)) }
  let unknown = options & ~UInt64(1)
  guard unknown == 0 else { return .refused(.unknownSliceOptions(unknown)) }
  return .valid
}
