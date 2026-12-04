import TarwinBoot
import TarwinPanic
import TarwinUpdate

// Tarwin §30.3: the recovery boot set "can repair or reinstall both slots,
// erase the device after confirming the user's credential, and export
// diagnostics". Something has to ask it to. This is the cable: the frames a
// host and the recovery kernel exchange (decision PN-053), the train source
// that fetches a slot's train from the host, and the diagnostic sink that
// streams an export to it.
//
// A frame is a 16-byte header and a payload. All integers are little-endian.
//
//      0  4 bytes  "TRCV"
//      4  u8       kind (`RecoveryFrameKind`)
//      5  u8       revision, 1
//      6  u16      zero
//      8  u32      payload bytes
//     12  u32      CRC-32C of bytes 0..<12 and the payload
//
// The host asks; the device answers each request with exactly one answer
// frame, or `rejected`. Inside a `recover` request the device may ask the
// host for train bytes (`trainRead`, answered by `trainData` or
// `trainUnavailable`); inside an `export` request it sends each artifact as
// `artifactBegin`, `artifactData`..., `artifactEnd` (answered by
// `artifactVerdict`) or `artifactAbandon`.

/// An ordered byte stream to a host: a USB function, a serial port. The
/// stream need not be reliable: every frame is checked.
public protocol RecoveryLink {
  /// Fill `buffer` with the next bytes from the host. False when the link
  /// is gone or the host stayed silent for longer than the link waits.
  mutating func receive(into buffer: UnsafeMutableRawBufferPointer) -> Bool
  /// Send every byte of `bytes`.
  mutating func send(_ bytes: UnsafeRawBufferPointer) -> Bool
}

public enum RecoveryFrameKind: UInt8, Sendable, Equatable {
  // Host to device: requests. None but `erase` has a payload.
  case status = 0x01
  case recover = 0x02
  /// Payload: the credential the user entered.
  case erase = 0x03
  case continueErase = 0x04
  case export = 0x05
  case restart = 0x06
  // Host to device, inside a request.
  /// Payload: bytes of the artifact from the offset asked, at most the count
  /// asked; none when the artifact ends there or the host has no train.
  case trainData = 0x10
  /// The host cannot serve the read now; the recovery may be continued.
  case trainUnavailable = 0x11
  /// Payload: one byte, 1 when the host kept the artifact.
  case artifactVerdict = 0x12
  // Device to host: answers.
  case statusAnswer = 0x81
  case recoverAnswer = 0x82
  /// Answers `erase` and `continueErase`.
  case eraseAnswer = 0x83
  case exportAnswer = 0x85
  case restartAnswer = 0x86
  /// Payload: one byte, a `RecoveryRejection`.
  case rejected = 0x8f
  // Device to host, inside a request.
  /// Payload: slot u8, `TrainArtifact` u8, u16 zero, count u32, offset u64.
  case trainRead = 0x90
  /// Payload: `DiagnosticArtifact` u8, 7 bytes zero, size u64.
  case artifactBegin = 0xa0
  case artifactData = 0xa1
  /// Payload: `DiagnosticArtifact` u8, 3 bytes zero, the SHA-256 of the data.
  case artifactEnd = 0xa2
  /// Payload: `DiagnosticArtifact` u8. The open artifact is not to be kept.
  case artifactAbandon = 0xa3
}

/// Why a frame from the host was not acted on.
public enum RecoveryRejection: UInt8, Sendable, Equatable {
  /// The header's revision or reserved field, or the payload's size for the
  /// request, is not one this device knows.
  case malformed = 1
  /// The payload is longer than the device accepts (`statusAnswer` says how
  /// long that is).
  case tooLong = 2
  case checksum = 3
  case unknownKind = 4
  /// A frame that answers the device, when the device had asked nothing.
  case unexpected = 5
}

public var recoveryFrameHeaderBytes: Int { 16 }

private func recoveryCRCStep(_ value: UInt32) -> UInt32 {
  var value = value
  for _ in 0..<8 { value = (value >> 1) ^ (0x82f6_3b78 & (0 &- (value & 1))) }
  return value
}

// Invariant: `count` bytes at `bytes` are valid to read.
private func recoveryCRCAdd(
  _ crc: UInt32, _ bytes: UnsafeRawBufferPointer, _ count: Int
) -> UInt32 {
  var crc = crc
  for index in 0..<count { crc = unsafe recoveryCRCStep(crc ^ UInt32(bytes[index])) }
  return crc
}

/// The CRC-32C (Castagnoli, reflected) of a frame: its first twelve header
/// bytes, then its payload.
public func recoveryFrameChecksum(
  header: UnsafeRawBufferPointer, payload: UnsafeRawBufferPointer
) -> UInt32 {
  var crc: UInt32 = ~0
  // A long payload pays for a table of the 256 byte steps; a short frame is
  // done before the table would be.
  if payload.count >= 2048 {
    var table = InlineArray<256, UInt32>(repeating: 0)
    for index in 0..<256 { table[index] = recoveryCRCStep(UInt32(index)) }
    for index in 0..<min(header.count, 12) {
      let byte = unsafe header[index]  // Invariant: the buffer range is valid and bounded by its checked count.
      let step = table[Int((crc ^ UInt32(byte)) & 0xff)]
      crc = (crc >> 8) ^ step
    }
    for index in 0..<payload.count {
      let byte = unsafe payload[index]  // Invariant: the buffer range is valid and bounded by its checked count.
      let step = table[Int((crc ^ UInt32(byte)) & 0xff)]
      crc = (crc >> 8) ^ step
    }
    return ~crc
  }
  crc = unsafe recoveryCRCAdd(crc, header, min(header.count, 12))  // Invariant: the buffer range is valid and bounded by its checked count.
  crc = unsafe recoveryCRCAdd(crc, payload, payload.count)  // Invariant: the buffer range is valid and bounded by its checked count.
  return ~crc
}

/// Write the header of a frame of `kind` whose payload is `payload` into
/// `header` (16 bytes). False when `header` is another size or the payload
/// is longer than a frame can state.
// Invariant: frame, payload and control memory is caller-owned, valid for its count, and every subscript or rebasing stays inside the bounded area.
public func writeRecoveryFrameHeader(
  _ kind: RecoveryFrameKind, payload: UnsafeRawBufferPointer,
  into header: UnsafeMutableRawBufferPointer
) -> Bool {
  guard header.count == recoveryFrameHeaderBytes, UInt64(payload.count) <= UInt64(UInt32.max)
  else { return false }
  unsafe header[0] = 0x54  // T
  unsafe header[1] = 0x52  // R
  unsafe header[2] = 0x43  // C
  unsafe header[3] = 0x56  // V
  unsafe header[4] = kind.rawValue
  unsafe header[5] = 1
  unsafe header[6] = 0
  unsafe header[7] = 0
  unsafe put32(header, 8, UInt32(payload.count))
  unsafe put32(header, 12, recoveryFrameChecksum(header: UnsafeRawBufferPointer(header), payload: payload))
  return true
}

/// What a frame's header says, before its payload has been read.
public struct RecoveryFrameHeader: Equatable, Sendable {
  /// The kind byte; it may be one this revision does not know.
  public let kind: UInt8
  /// The revision is 1 and the reserved field zero.
  public let wellFormed: Bool
  public let payloadBytes: UInt32
  public let checksum: UInt32
}

/// Read a header. Nil when `header` is not 16 bytes that begin "TRCV".
// Invariant: frame, payload and control memory is caller-owned, valid for its count, and every subscript or rebasing stays inside the bounded area.
public func readRecoveryFrameHeader(_ header: UnsafeRawBufferPointer) -> RecoveryFrameHeader? {
  guard header.count == recoveryFrameHeaderBytes, unsafe header[0] == 0x54, unsafe header[1] == 0x52,
    unsafe header[2] == 0x43, unsafe header[3] == 0x56
  else { return nil }
  return unsafe RecoveryFrameHeader(
    kind: header[4], wellFormed: header[5] == 1 && header[6] == 0 && header[7] == 0,
    payloadBytes: get32(header, 8), checksum: get32(header, 12))
}

// Invariant: frame, payload and control memory is caller-owned, valid for its count, and every subscript or rebasing stays inside the bounded area.
func put32(_ bytes: UnsafeMutableRawBufferPointer, _ offset: Int, _ value: UInt32) {
  for index in 0..<4 { unsafe bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
}

// Invariant: frame, payload and control memory is caller-owned, valid for its count, and every subscript or rebasing stays inside the bounded area.
func put64(_ bytes: UnsafeMutableRawBufferPointer, _ offset: Int, _ value: UInt64) {
  for index in 0..<8 { unsafe bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
}

// Invariant: frame, payload and control memory is caller-owned, valid for its count, and every subscript or rebasing stays inside the bounded area.
func get32(_ bytes: UnsafeRawBufferPointer, _ offset: Int) -> UInt32 {
  var value: UInt32 = 0
  for index in 0..<4 {
    let byte = unsafe bytes[offset + index]
    value |= UInt32(byte) << (index * 8)
  }
  return value
}

/// The memory a device frames in: a header and a payload area.
@safe struct FrameArea {
  let memory: UnsafeMutableRawBufferPointer

  // Invariant: frame, payload and control memory is caller-owned, valid for its count, and every subscript or rebasing stays inside the bounded area.
  var header: UnsafeMutableRawBufferPointer {
    unsafe UnsafeMutableRawBufferPointer(rebasing: memory[0..<recoveryFrameHeaderBytes])
  }
  // Invariant: frame, payload and control memory is caller-owned, valid for its count, and every subscript or rebasing stays inside the bounded area.
  var payload: UnsafeMutableRawBufferPointer {
    unsafe UnsafeMutableRawBufferPointer(rebasing: memory[recoveryFrameHeaderBytes...])
  }
  // Invariant: frame, payload and control memory is caller-owned, valid for its count, and every subscript or rebasing stays inside the bounded area.
  var capacity: Int { unsafe memory.count - recoveryFrameHeaderBytes }

  /// Send a frame whose payload is the first `count` bytes of the payload
  /// area, as one piece.
  // Invariant: frame, payload and control memory is caller-owned, valid for its count, and every subscript or rebasing stays inside the bounded area.
  func send<L: RecoveryLink>(_ kind: RecoveryFrameKind, _ count: Int, on link: inout L) -> Bool {
    guard count <= capacity else { return false }
    let whole = unsafe UnsafeMutableRawBufferPointer(
      rebasing: memory[0..<(recoveryFrameHeaderBytes + count)])
    guard
      unsafe writeRecoveryFrameHeader(
        kind, payload: UnsafeRawBufferPointer(rebasing: whole[recoveryFrameHeaderBytes...]),
        into: header)
    else { return false }
    return unsafe link.send(UnsafeRawBufferPointer(whole))
  }

  /// Receive the frame the device is waiting for, of `kind`, with its
  /// payload in the payload area; nil for anything else. A payload that fits
  /// is taken off the link whatever the frame is, so the stream stays framed.
  // Invariant: frame, payload and control memory is caller-owned, valid for its count, and every subscript or rebasing stays inside the bounded area.
  func receive<L: RecoveryLink>(_ kind: RecoveryFrameKind, on link: inout L) -> Int? {
    guard unsafe link.receive(into: header),
      let read = unsafe readRecoveryFrameHeader(UnsafeRawBufferPointer(header)),
      UInt64(read.payloadBytes) <= UInt64(capacity)
    else { return nil }
    let count = Int(read.payloadBytes)
    let body = unsafe UnsafeMutableRawBufferPointer(rebasing: payload[0..<count])
    guard unsafe link.receive(into: body), read.wellFormed, read.kind == kind.rawValue,
      unsafe recoveryFrameChecksum(
        header: UnsafeRawBufferPointer(header), payload: UnsafeRawBufferPointer(body))
        == read.checksum
    else { return nil }
    return count
  }
}

/// The bytes of a control frame's area: a header and the longest payload a
/// device sends or awaits outside its data (`artifactEnd`, 36 bytes).
var controlAreaBytes: Int { recoveryFrameHeaderBytes + 48 }

/// A slot's train fetched from the host, one `trainRead` at a time. The
/// bytes arrive in the caller's buffer; nothing is copied.
struct HostTrains<L: RecoveryLink> {
  var link: L
  let control: FrameArea
  /// The most bytes asked for at once.
  let most: Int

  // Invariant: frame, payload and control memory is caller-owned, valid for its count, and every subscript or rebasing stays inside the bounded area.
  mutating func read(
    _ artifact: TrainArtifact, for slot: TarwinBoot.BootSlot, at offset: UInt64,
    into buffer: UnsafeMutableRawBufferPointer
  ) -> Int? {
    let count = min(buffer.count, most)
    let ask = unsafe control.payload
    unsafe ask[0] = slot.rawValue
    unsafe ask[1] = artifact.rawValue
    unsafe ask[2] = 0
    unsafe ask[3] = 0
    unsafe put32(ask, 4, UInt32(count))
    unsafe put64(ask, 8, offset)
    guard control.send(.trainRead, 16, on: &link), unsafe link.receive(into: control.header),
      let read = unsafe readRecoveryFrameHeader(UnsafeRawBufferPointer(control.header))
    else { return nil }
    let header = unsafe UnsafeRawBufferPointer(control.header)
    guard read.wellFormed, read.kind == RecoveryFrameKind.trainData.rawValue,
      UInt64(read.payloadBytes) <= UInt64(count)
    else {
      // Whatever it is, take what fits off the link so the next frame is
      // found where it starts.
      if UInt64(read.payloadBytes) <= UInt64(control.capacity) {
        _ = unsafe link.receive(
          into: UnsafeMutableRawBufferPointer(
            rebasing: control.payload[0..<Int(read.payloadBytes)]))
      }
      return nil
    }
    let data = unsafe UnsafeMutableRawBufferPointer(rebasing: buffer[0..<Int(read.payloadBytes)])
    guard unsafe link.receive(into: data),
      unsafe recoveryFrameChecksum(header: header, payload: UnsafeRawBufferPointer(data))
        == read.checksum
    else { return nil }
    return data.count
  }
}

/// The trains of a recovery: what the device carries, and the host for a
/// slot the device carries nothing for.
struct ProgramTrains<C: SlotTrainSource, L: RecoveryLink>: SlotTrainSource {
  var carried: C
  var host: HostTrains<L>
  /// Slots whose train the device does not carry, as `1 << slot`.
  var fromHost: UInt8

  // Invariant: frame, payload and control memory is caller-owned, valid for its count, and every subscript or rebasing stays inside the bounded area.
  mutating func read(
    _ artifact: TrainArtifact, for slot: TarwinBoot.BootSlot, at offset: UInt64,
    into buffer: UnsafeMutableRawBufferPointer
  ) -> Int? {
    let bit: UInt8 = 1 << slot.rawValue
    let first = artifact == .manifest && offset == 0
    if first { fromHost &= ~bit }
    if fromHost & bit == 0 {
      let count = unsafe carried.read(artifact, for: slot, at: offset, into: buffer)
      guard first, count == 0 else { return count }
      fromHost |= bit
    }
    return unsafe host.read(artifact, for: slot, at: offset, into: buffer)
  }
}

/// A device that carries no train: every slot's comes from the host.
public struct NoCarriedTrains: SlotTrainSource {
  public init() {}

  public mutating func read(
    _ artifact: TrainArtifact, for slot: TarwinBoot.BootSlot, at offset: UInt64,
    into buffer: UnsafeMutableRawBufferPointer
  ) -> Int? { 0 }
}

/// An export streamed to the host. Data that is already in `data`'s payload
/// area is framed where it lies.
struct HostSink<L: RecoveryLink>: DiagnosticSink {
  var link: L
  let data: FrameArea
  let control: FrameArea

  // Invariant: frame, payload and control memory is caller-owned, valid for its count, and every subscript or rebasing stays inside the bounded area.
  mutating func begin(_ artifact: DiagnosticArtifact, size: UInt64) -> Bool {
    let payload = unsafe control.payload
    for index in 0..<8 { unsafe payload[index] = 0 }
    unsafe payload[0] = artifact.rawValue
    unsafe put64(payload, 8, size)
    return control.send(.artifactBegin, 16, on: &link)
  }

  // Invariant: frame, payload and control memory is caller-owned, valid for its count, and every subscript or rebasing stays inside the bounded area.
  mutating func write(_ bytes: UnsafeRawBufferPointer) -> Bool {
    if bytes.count <= data.capacity, unsafe bytes.baseAddress == UnsafeRawPointer(data.payload.baseAddress)
    {
      return data.send(.artifactData, bytes.count, on: &link)
    }
    var offset = 0
    while offset < bytes.count {
      let count = min(bytes.count - offset, data.capacity)
      unsafe UnsafeMutableRawBufferPointer(rebasing: data.payload[0..<count]).copyMemory(
        from: UnsafeRawBufferPointer(rebasing: bytes[offset..<(offset + count)]))
      guard data.send(.artifactData, count, on: &link) else { return false }
      offset += count
    }
    return true
  }

  // Invariant: frame, payload and control memory is caller-owned, valid for its count, and every subscript or rebasing stays inside the bounded area.
  mutating func end(_ artifact: DiagnosticArtifact, digest: Digest256) -> Bool {
    let payload = unsafe control.payload
    for index in 0..<4 { unsafe payload[index] = 0 }
    unsafe payload[0] = artifact.rawValue
    unsafe digest.write(into: payload, at: 4)
    guard control.send(.artifactEnd, 36, on: &link),
      control.receive(.artifactVerdict, on: &link) == 1
    else { return false }
    return unsafe control.payload[0] == 1
  }

  // Invariant: frame, payload and control memory is caller-owned, valid for its count, and every subscript or rebasing stays inside the bounded area.
  mutating func abandon(_ artifact: DiagnosticArtifact) {
    unsafe control.payload[0] = artifact.rawValue
    _ = control.send(.artifactAbandon, 1, on: &link)
  }
}
