import TarwinSyscallExact

/// Exact wire edges of the file data plane and device-stream calls. These
/// validators cover only operands carried by the trap: vector dimensions,
/// fixed record spans, scalar widths and exact option vocabularies. Handle
/// existence, type, rights, completion-port capacity, file offsets, memory
/// object bounds, stream direction, device state and filesystem policy remain
/// implementation evidence.

private func fileStreamSpanRefusal(
  address: UInt64, byteCount: UInt64, userRange: Range<UInt64>
) -> UserSpanRefusal? {
  switch assessUserByteSpan(address: address, byteCount: byteCount, userRange: userRange) {
  case .valid, .zeroLengthNoAccess:
    return nil
  case .refused(let refusal):
    return refusal
  }
}

public enum FileScatterWireIssue: Equatable, Sendable {
  case tooManyEntries(UInt64)
  case invalidBufferSpan(UserSpanRefusal)
}

public enum FileScatterWireAssessment: Equatable, Sendable {
  case valid(entryCount: UInt64, byteCount: UInt64)
  case refused(FileScatterWireIssue)
}

/// File.read/write carry one byte-granular scatter-list span whose entries
/// are 16-byte (address, length) pairs. The entry-count cap is the complete
/// wire bound proved before multiplication; a zero count performs no access
/// to the list. The buffers named by the copied entries, file offsets and
/// transfer semantics belong to the file implementation.
public func assessFileScatterWire(
  buffersAddress: UInt64, countWord: UInt64, userRange: Range<UInt64>
) -> FileScatterWireAssessment {
  guard countWord <= 1024 else { return .refused(.tooManyEntries(countWord)) }
  let byteCount = countWord * 16
  if let refusal = fileStreamSpanRefusal(
    address: buffersAddress, byteCount: byteCount, userRange: userRange)
  {
    return .refused(.invalidBufferSpan(refusal))
  }
  return .valid(entryCount: countWord, byteCount: byteCount)
}

public enum FileScalarWireIssue: Equatable, Sendable {
  case invalidSyncOption(UInt64)
  case invalidAllocateOptions(UInt64)
  case invalidLockMode(UInt64)
  case sameFileHandles
}

public enum FileScalarWireAssessment: Equatable, Sendable {
  case valid
  case refused(FileScalarWireIssue)
}

/// File.sync's option word is the closed data/all selector.
public func assessFileSyncWire(optionWord: UInt64) -> FileScalarWireAssessment {
  optionWord <= 1 ? .valid : .refused(.invalidSyncOption(optionWord))
}

/// File.allocate's entry validation is its defined punch/zero bit space.
/// Whether a range is empty, whether punch and zero may combine and whether
/// the file's extents admit the operation are data-plane evidence rather
/// than additional facts of the entry registers.
public func assessFileAllocateWire(optionsWord: UInt64) -> FileScalarWireAssessment {
  optionsWord & ~3 == 0 ? .valid : .refused(.invalidAllocateOptions(optionsWord))
}

/// File.lock's mode word is the closed shared/exclusive selector.
public func assessFileLockWire(modeWord: UInt64) -> FileScalarWireAssessment {
  modeWord <= 1 ? .valid : .refused(.invalidLockMode(modeWord))
}

/// File.clone must name two different handle words. Whether either word is
/// a live File with the needed right remains handle evidence, but equality
/// is malformed before either resolution because a file cannot clone onto
/// itself atomically.
public func assessFileCloneWire(file: UInt64, source: UInt64) -> FileScalarWireAssessment {
  file == source ? .refused(.sameFileHandles) : .valid
}

public enum FileInfoWireIssue: Equatable, Sendable {
  case invalidOutputSpan(UserSpanRefusal)
}

public enum FileInfoWireAssessment: Equatable, Sendable {
  case valid
  case refused(FileInfoWireIssue)
}

/// The direct File.info operation writes one fixed 48-byte record. Its
/// output span is wholly validated before object-specific state can produce
/// a partial write.
public func assessFileInfoWire(
  outputAddress: UInt64, userRange: Range<UInt64>
) -> FileInfoWireAssessment {
  if let refusal = fileStreamSpanRefusal(address: outputAddress, byteCount: 48, userRange: userRange) {
    return .refused(.invalidOutputSpan(refusal))
  }
  return .valid
}

public enum DeviceListWireIssue: Equatable, Sendable {
  case unknownDeviceClass(UInt64)
  case capacityNotUInt32(UInt64)
  case invalidOutputSpan(UserSpanRefusal)
}

public enum DeviceListWireAssessment: Equatable, Sendable {
  case valid(capacity: UInt64)
  case refused(DeviceListWireIssue)
}

/// Device.list's class selector is 0...4. The output byte capacity is a
/// UInt32 capacity, not a required record width: zero performs no access and
/// a short buffer remains device-service evidence.
public func assessDeviceListWire(
  deviceClassWord: UInt64, outputAddress: UInt64, capacityWord: UInt64,
  userRange: Range<UInt64>
) -> DeviceListWireAssessment {
  guard deviceClassWord <= 4 else { return .refused(.unknownDeviceClass(deviceClassWord)) }
  guard capacityWord <= UInt64(UInt32.max) else {
    return .refused(.capacityNotUInt32(capacityWord))
  }
  if let refusal = fileStreamSpanRefusal(
    address: outputAddress, byteCount: capacityWord, userRange: userRange)
  {
    return .refused(.invalidOutputSpan(refusal))
  }
  return .valid(capacity: capacityWord)
}

public enum StreamFixedRecordWireIssue: Equatable, Sendable {
  case invalidDescriptorSpan(UserSpanRefusal)
  case invalidPacketSpan(UserSpanRefusal)
}

public enum StreamFixedRecordWireAssessment: Equatable, Sendable {
  case valid
  case refused(StreamFixedRecordWireIssue)
}

/// Stream.open and Stream.reconfigure copy one fixed 96-byte stream
/// descriptor. Descriptor field meaning and format negotiation remain the
/// device boundary's evidence.
public func assessStreamDescriptorWire(
  descriptorAddress: UInt64, userRange: Range<UInt64>
) -> StreamFixedRecordWireAssessment {
  if let refusal = fileStreamSpanRefusal(
    address: descriptorAddress, byteCount: 96, userRange: userRange)
  {
    return .refused(.invalidDescriptorSpan(refusal))
  }
  return .valid
}

/// Stream.enqueue copies one fixed 32-byte packet descriptor. Ring-slot
/// ownership and direction-dependent rights are stream evidence.
public func assessStreamEnqueueWire(
  packetAddress: UInt64, userRange: Range<UInt64>
) -> StreamFixedRecordWireAssessment {
  if let refusal = fileStreamSpanRefusal(address: packetAddress, byteCount: 32, userRange: userRange) {
    return .refused(.invalidPacketSpan(refusal))
  }
  return .valid
}

public enum StreamControlWireIssue: Equatable, Sendable {
  case inputLengthNotUInt32(UInt64)
  case outputLengthNotUInt32(UInt64)
  case invalidInputSpan(UserSpanRefusal)
  case invalidOutputSpan(UserSpanRefusal)
}

public enum StreamControlWireAssessment: Equatable, Sendable {
  case valid(inputLength: UInt64, outputLength: UInt64)
  case refused(StreamControlWireIssue)
}

/// Stream.control has independent optional input and output byte spans.
/// Either length must fit the UInt32 wire width; zero performs no access at
/// any address. The provider does not impose disjointness: the device
/// operation defines whether overlapping input and output are meaningful.
public func assessStreamControlWire(
  inputAddress: UInt64, inputLengthWord: UInt64,
  outputAddress: UInt64, outputLengthWord: UInt64,
  userRange: Range<UInt64>
) -> StreamControlWireAssessment {
  guard inputLengthWord <= UInt64(UInt32.max) else {
    return .refused(.inputLengthNotUInt32(inputLengthWord))
  }
  guard outputLengthWord <= UInt64(UInt32.max) else {
    return .refused(.outputLengthNotUInt32(outputLengthWord))
  }
  if let refusal = fileStreamSpanRefusal(
    address: inputAddress, byteCount: inputLengthWord, userRange: userRange)
  {
    return .refused(.invalidInputSpan(refusal))
  }
  if let refusal = fileStreamSpanRefusal(
    address: outputAddress, byteCount: outputLengthWord, userRange: userRange)
  {
    return .refused(.invalidOutputSpan(refusal))
  }
  return .valid(inputLength: inputLengthWord, outputLength: outputLengthWord)
}
