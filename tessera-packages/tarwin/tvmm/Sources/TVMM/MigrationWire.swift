// §24.4 live-migration memory transport. The wire is deliberately small and
// canonical: one machine-independent little-endian frame carries either one
// contiguous dirty-page batch or the terminal memory marker. Authentication,
// ordering of the byte stream itself, durability and the commit/fence decision
// belong to the authenticated migration transport and Checkpoint state machine;
// this layer makes every memory effect exact, validated and replay-proof.

/// One migration frame payload may never become an unbounded memory operation.
/// The value is a transport bound, not a device-DMA contract; senders split
/// longer contiguous dirty runs at this boundary.
public enum MigrationWireLimit {
  public static let bytes: UInt64 = 1_048_576
}

public enum MigrationWireError: Error, Equatable, Sendable {
  case truncated
  case malformed
  case unsupportedVersion
  case trailingBytes
}

public struct MigrationMemoryRun: Equatable, Sendable {
  public let firstPage: UInt64
  /// Always nonzero and small enough that the run's bytes fit one frame.
  public let pageCount: UInt32

  public init?(firstPage: UInt64, pageCount: UInt32) {
    guard pageCount != 0 else { return nil }
    self.firstPage = firstPage
    self.pageCount = pageCount
  }
}

public enum MigrationFrameContent: Equatable, Sendable {
  case memory(MigrationMemoryRun, [UInt8])
  case finish
}

/// One migration-stream frame. `sequence` is the exact stream position. A new
/// epoch starts at zero; a reconnection resumes at the receiver's next position.
/// A receiver never accepts a replay, gap or post-final frame.
public struct MigrationFrame: Equatable, Sendable {
  public let epoch: UInt64
  public let sequence: UInt64
  public let pageShift: UInt8
  public let content: MigrationFrameContent

  public init(
    epoch: UInt64, sequence: UInt64, pageShift: UInt8, content: MigrationFrameContent
  ) {
    self.epoch = epoch
    self.sequence = sequence
    self.pageShift = pageShift
    self.content = content
  }
}

private func migrationShiftValid(_ shift: UInt8) -> Bool {
  shift == 12 || shift == 14
}

private func migrationPageSize(_ shift: UInt8) -> UInt64 {
  UInt64(1) << UInt64(shift)
}

private func migrationMaximumPages(_ shift: UInt8) -> UInt64 {
  MigrationWireLimit.bytes >> UInt64(shift)
}

private func migrationPayloadBytes(_ count: UInt32, _ shift: UInt8) -> UInt64? {
  guard migrationShiftValid(shift), count != 0 else { return nil }
  let pages = UInt64(count)
  guard pages <= migrationMaximumPages(shift) else { return nil }
  return pages << UInt64(shift)
}

private func migrationAppend(_ bytes: inout [UInt8], _ value: UInt64, _ width: Int) {
  for index in 0..<width {
    bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(index * 8)))
  }
}

/// Canonical frame bytes. A memory frame is valid only when its payload is
/// exactly the run's nonzero pages, bounded by the migration transport
/// limit; a finish frame carries no address or payload fields.
public func encodeMigrationFrame(_ frame: MigrationFrame) -> [UInt8]? {
  guard migrationShiftValid(frame.pageShift), frame.sequence != .max else { return nil }
  var bytes: [UInt8] = [0x54, 0x56, 0x4d, 0x4d]  // "TVMM"
  migrationAppend(&bytes, 1, 2)
  let kind: UInt64
  let run: MigrationMemoryRun?
  let payload: [UInt8]
  switch frame.content {
  case .memory(let memoryRun, let memoryBytes):
    guard let expected = migrationPayloadBytes(memoryRun.pageCount, frame.pageShift),
      expected == UInt64(memoryBytes.count)
    else { return nil }
    kind = 1
    run = memoryRun
    payload = memoryBytes
  case .finish:
    kind = 2
    run = nil
    payload = []
  }
  migrationAppend(&bytes, kind, 2)
  migrationAppend(&bytes, frame.epoch, 8)
  migrationAppend(&bytes, frame.sequence, 8)
  migrationAppend(&bytes, run?.firstPage ?? 0, 8)
  migrationAppend(&bytes, UInt64(run?.pageCount ?? 0), 4)
  migrationAppend(&bytes, UInt64(frame.pageShift), 1)
  migrationAppend(&bytes, 0, 1)  // flags: none defined in revision 1
  migrationAppend(&bytes, 0, 2)  // reserved
  migrationAppend(&bytes, UInt64(payload.count), 4)
  bytes.append(contentsOf: payload)
  return bytes
}

private func migrationWord(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<width { value |= UInt64(bytes[at + index]) << UInt64(index * 8) }
  return value
}

/// Decode one frame from the front of a byte stream. The integer result is
/// the consumed byte count, so a stream transport may concatenate frames; it
/// is not permission to ignore malformed trailing bytes at end of stream.
public func decodeMigrationFrame(_ bytes: [UInt8])
  -> Result<(frame: MigrationFrame, consumed: Int), MigrationWireError>
{
  guard bytes.count >= 44 else { return .failure(.truncated) }
  guard bytes[0] == 0x54 && bytes[1] == 0x56 && bytes[2] == 0x4d && bytes[3] == 0x4d
  else { return .failure(.malformed) }
  guard migrationWord(bytes, 4, 2) == 1 else { return .failure(.unsupportedVersion) }
  let kind = migrationWord(bytes, 6, 2)
  let epoch = migrationWord(bytes, 8, 8)
  let sequence = migrationWord(bytes, 16, 8)
  let firstPage = migrationWord(bytes, 24, 8)
  let countBits = migrationWord(bytes, 32, 4)
  let shift = UInt8(migrationWord(bytes, 36, 1))
  guard migrationWord(bytes, 37, 1) == 0, migrationWord(bytes, 38, 2) == 0,
    migrationShiftValid(shift), sequence != .max, countBits <= UInt64(UInt32.max)
  else { return .failure(.malformed) }
  let payloadLength = migrationWord(bytes, 40, 4)
  guard payloadLength <= MigrationWireLimit.bytes, payloadLength <= UInt64(Int.max)
  else { return .failure(.malformed) }
  guard UInt64(bytes.count - 44) >= payloadLength else { return .failure(.truncated) }
  let payloadCount = Int(payloadLength)
  let payload = Array(bytes[44..<(44 + payloadCount)])
  let consumed = 44 + payloadCount
  let count = UInt32(countBits)

  switch kind {
  case 1:
    guard let expected = migrationPayloadBytes(count, shift), expected == payloadLength,
      let run = MigrationMemoryRun(firstPage: firstPage, pageCount: count)
    else { return .failure(.malformed) }
    return .success(
      (
        MigrationFrame(
          epoch: epoch, sequence: sequence, pageShift: shift, content: .memory(run, payload)),
        consumed
      ))
  case 2:
    guard firstPage == 0, count == 0, payloadLength == 0 else { return .failure(.malformed) }
    return .success(
      (MigrationFrame(epoch: epoch, sequence: sequence, pageShift: shift, content: .finish),
       consumed))
  default:
    return .failure(.malformed)
  }
}

/// Decode a frame that must occupy the complete byte array. Snapshot files and
/// the end of a migration stream use this stricter boundary.
public func decodeExactMigrationFrame(_ bytes: [UInt8])
  -> Result<MigrationFrame, MigrationWireError>
{
  switch decodeMigrationFrame(bytes) {
  case .failure(let error): return .failure(error)
  case .success(let decoded):
    guard decoded.consumed == bytes.count else { return .failure(.trailingBytes) }
    return .success(decoded.frame)
  }
}

/// A streaming dirty-bitmap run iterator. The bitmap must have exactly
/// ceil(pageCount / 64) words and zero tail bits outside the declared memory:
/// accepting unknown tail pages would let a memory-size or bitmap-generation
/// mismatch silently migrate the wrong machine. Iteration consumes set bits
/// with word operations and holds only the current run state; cost is
/// proportional to memory words, not to migration or dirty-history length.
public struct MigrationDirtyRunIterator: Sendable {
  private let words: [UInt64]
  private let firstPage: UInt64
  private let maximumPages: UInt64
  private var scanWord = 0
  private var scanBits: UInt64 = 0
  private var pendingPage: UInt64?

  public init?(words: [UInt64], firstPage: UInt64, pageCount: UInt64, pageShift: UInt8) {
    guard migrationShiftValid(pageShift), pageCount != 0,
      firstPage <= UInt64.max - (pageCount - 1)
    else { return nil }
    let wordCount = (pageCount - 1) / 64 + 1
    guard UInt64(words.count) == wordCount else { return nil }
    if pageCount & 63 != 0, let last = words.last {
      let validBits = pageCount & 63
      let tailMask = UInt64.max << UInt64(validBits)
      guard last & tailMask == 0 else { return nil }
    }
    self.words = words
    self.firstPage = firstPage
    maximumPages = migrationMaximumPages(pageShift)
    scanBits = words[0]
  }

  private mutating func scanDirty() -> UInt64? {
    while true {
      if scanBits != 0 {
        let bit = UInt64(scanBits.trailingZeroBitCount)
        scanBits &= scanBits - 1
        return firstPage + UInt64(scanWord) * 64 + bit
      }
      scanWord += 1
      guard scanWord < words.count else { return nil }
      scanBits = words[scanWord]
    }
  }

  private mutating func takeDirty() -> UInt64? {
    if let page = pendingPage {
      pendingPage = nil
      return page
    }
    return scanDirty()
  }

  private mutating func peekDirty() -> UInt64? {
    if pendingPage == nil { pendingPage = scanDirty() }
    return pendingPage
  }

  /// Produce the next contiguous run, split only at the frame payload bound.
  /// Bitmap words are already validated by initialization, so exhaustion is
  /// the only nil result.
  public mutating func nextRun() -> MigrationMemoryRun? {
    guard let first = takeDirty() else { return nil }
    var count: UInt64 = 1
    while count < maximumPages, count <= UInt64.max - first,
      let candidate = peekDirty(), candidate == first + count
    {
      _ = takeDirty()
      count += 1
    }
    return MigrationMemoryRun(firstPage: first, pageCount: UInt32(count))
  }
}

/// Expand a kernel dirty bitmap into contiguous frame-sized runs. Callers that
/// stream large migrations should use `MigrationDirtyRunIterator` directly so
/// the run list itself is not materialized before copying begins.
public func migrationDirtyRuns(
  words: [UInt64], firstPage: UInt64, pageCount: UInt64, pageShift: UInt8
) -> [MigrationMemoryRun]? {
  guard var iterator = MigrationDirtyRunIterator(
    words: words, firstPage: firstPage, pageCount: pageCount, pageShift: pageShift)
  else { return nil }
  var runs: [MigrationMemoryRun] = []
  while let run = iterator.nextRun() { runs.append(run) }
  return runs
}

/// Emit canonical memory frames for one dirty bitmap, one at a time. `read`
/// takes a guest page index and must return exactly one page or nil. Returning
/// false means no frame was emitted for the current run; frames already
/// accepted by the stream remain valid independent migration records and can
/// be followed by a final stop-and-copy round. `firstSequence` is zero for a
/// new epoch or exactly the receiver's acknowledged next position after
/// reconnection. `emit` receives the frame and its canonical wire bytes. No
/// run list or migration-history collection is
/// materialized: only the bitmap shared with the caller and the bounded
/// payload of the current frame exist at once.
public func emitMigrationDirtyFrames(
  epoch: UInt64,
  firstSequence: UInt64,
  words: [UInt64],
  firstPage: UInt64,
  pageCount: UInt64,
  pageShift: UInt8,
  read: (UInt64) -> [UInt8]?,
  emit: (MigrationFrame, [UInt8]) -> Bool
) -> Bool {
  guard firstSequence != .max,
    var iterator = MigrationDirtyRunIterator(
      words: words, firstPage: firstPage, pageCount: pageCount, pageShift: pageShift)
  else { return false }
  var sequence = firstSequence
  let pageSize = Int(migrationPageSize(pageShift))
  while let run = iterator.nextRun() {
    var payload: [UInt8] = []
    payload.reserveCapacity(Int(run.pageCount) * pageSize)
    for index in 0..<UInt64(run.pageCount) {
      guard let page = read(run.firstPage + index), page.count == pageSize else { return false }
      payload.append(contentsOf: page)
    }
    let frame = MigrationFrame(
      epoch: epoch, sequence: sequence, pageShift: pageShift, content: .memory(run, payload))
    guard let encoded = encodeMigrationFrame(frame), emit(frame, encoded) else { return false }
    guard sequence != .max else { return false }
    sequence += 1
  }
  return true
}

/// Emit a complete contiguous guest-memory image, independent of the dirty
/// bitmap. This is the initial precopy image and the stop-and-copy fallback:
/// clean pages must reach the destination even though they never appear in a
/// dirty log. `firstSequence` is zero for a new epoch or exactly the
/// receiver's acknowledged next position after reconnection. Returning false
/// means the current run was not emitted; frames already accepted by the
/// stream remain valid migration records. Like dirty emission, runs are split
/// only at the transport payload bound and no run list or migration-history
/// collection is materialized.
public func emitMigrationMemoryFrames(
  epoch: UInt64,
  firstSequence: UInt64,
  firstPage: UInt64,
  pageCount: UInt64,
  pageShift: UInt8,
  read: (UInt64) -> [UInt8]?,
  emit: (MigrationFrame, [UInt8]) -> Bool
) -> Bool {
  guard migrationShiftValid(pageShift), pageCount != 0, firstSequence != .max,
    firstPage <= UInt64.max - (pageCount - 1)
  else { return false }
  var sequence = firstSequence
  var copiedPages: UInt64 = 0
  let pageSize = Int(migrationPageSize(pageShift))
  let maximumPages = migrationMaximumPages(pageShift)
  while copiedPages < pageCount {
    let batch = min(maximumPages, pageCount - copiedPages)
    guard batch <= UInt64(UInt32.max),
      let run = MigrationMemoryRun(firstPage: firstPage + copiedPages, pageCount: UInt32(batch))
    else { return false }
    var payload: [UInt8] = []
    payload.reserveCapacity(Int(batch) * pageSize)
    for index in 0..<batch {
      guard let page = read(run.firstPage + index), page.count == pageSize else { return false }
      payload.append(contentsOf: page)
    }
    let frame = MigrationFrame(
      epoch: epoch, sequence: sequence, pageShift: pageShift, content: .memory(run, payload))
    guard let encoded = encodeMigrationFrame(frame), emit(frame, encoded) else { return false }
    guard sequence != .max else { return false }
    sequence += 1
    copiedPages += batch
  }
  return true
}

/// The receiving half of the migration memory stream. Validation of the whole
/// frame happens before its single contiguous write callback. A false write
/// answer is therefore required to be definite pre-write backpressure; the
/// sequence number is retained so the sender can retransmit the same frame.
/// Redelivery of a page in a later sequence is valid incremental precopy, while
/// replay within one sequence is not. The final marker is accepted only after
/// every page has been covered at least once: a memory stream that omits clean
/// pages is an incremental snapshot delta, not a complete live-migration image.
/// The coverage bitmap is one bit per guest page, proportional to the memory
/// being migrated and independent of migration history.
public struct MigrationMemoryReceiver: Sendable {
  public let epoch: UInt64
  public let memoryBytes: UInt64
  public let pageShift: UInt8
  public private(set) var nextSequence: UInt64 = 0
  public private(set) var copiedBytes: UInt64 = 0
  public private(set) var finished = false
  private var covered: [UInt64]
  private var coveredPages: UInt64 = 0

  public init?(epoch: UInt64, memoryBytes: UInt64, pageShift: UInt8) {
    guard migrationShiftValid(pageShift), memoryBytes != 0,
      memoryBytes & (migrationPageSize(pageShift) - 1) == 0
    else { return nil }
    self.epoch = epoch
    self.memoryBytes = memoryBytes
    self.pageShift = pageShift
    let pages = memoryBytes >> UInt64(pageShift)
    let words = (pages - 1) / 64 + 1
    guard words <= UInt64(Int.max) else { return nil }
    covered = [UInt64](repeating: 0, count: Int(words))
  }

  public mutating func accept(
    _ frame: MigrationFrame, write: (UInt64, [UInt8]) -> Bool
  ) -> Bool {
    guard !finished, frame.epoch == epoch, frame.sequence == nextSequence,
      frame.sequence != .max, frame.pageShift == pageShift
    else { return false }
    switch frame.content {
    case .memory(let run, let payload):
      guard let payloadBytes = migrationPayloadBytes(run.pageCount, pageShift),
        payloadBytes == UInt64(payload.count)
      else { return false }
      let memoryPages = memoryBytes >> UInt64(pageShift)
      guard run.firstPage < memoryPages,
        UInt64(run.pageCount) <= memoryPages - run.firstPage
      else { return false }
      let offset = run.firstPage << UInt64(pageShift)
      guard write(offset, payload) else { return false }
      for index in 0..<UInt64(run.pageCount) {
        let page = run.firstPage + index
        let word = Int(page / 64)
        let bit = UInt64(1) << UInt64(page % 64)
        if covered[word] & bit == 0 {
          covered[word] |= bit
          coveredPages += 1
        }
      }
      copiedBytes = UInt64.max - copiedBytes < payloadBytes
        ? UInt64.max : copiedBytes + payloadBytes
    case .finish:
      guard coveredPages == memoryBytes >> UInt64(pageShift) else { return false }
      finished = true
    }
    nextSequence += 1
    return true
  }
}
