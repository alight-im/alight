import KCore

// TPM 2.0 part 3: HashSequenceStart(TPM_ALG_NULL), SequenceUpdate,
// EventSequenceComplete. The TPM hashes the entire pinned input and extends
// PCR 10; the log receives the digests returned by that same transaction.
private func emptyPW<P: TpmPort>(_ p: inout P, _ at: UInt64) {
  putField(&p, p: at, bytes: 4, value: 0x4000_0009, big: true)
  putField(&p, p: at + 4, bytes: 5, value: 0, big: true)
}

private func emptyAuth<P: TpmPort>(_ p: P, at: UInt64) -> Bool {
  big(p, p: at, n: 2) == 0 && p.byteAt(at + 2) <= 1 && big(p, p: at + 3, n: 2) == 0
}

/// Byte-source view of a compile-time measurement label. Runtime member-path
/// labels use the same `ByteSource` boundary inside the measurement engine,
/// while the public compatibility operations keep their static-label form.
struct StaticStringLabelBytes: ByteSource {
  let label: StaticString

  func byteCount() -> UInt64 { UInt64(label.utf8CodeUnitCount) }
  func byteAt(_ offset: UInt64) -> UInt8 { label.utf8Start[Int(offset)] }
}

func disjointBootBuffers(
  _ input: UnsafeRawBufferPointer, destination: UnsafeMutableRawBufferPointer
) -> Bool {
  func extent(_ base: UnsafeRawPointer?, _ count: Int) -> Range<UInt>? {
    if count == 0 { return 0..<0 }
    guard let base else { return nil }
    let start = UInt(bitPattern: base)
    guard UInt(count) <= UInt.max - start else { return nil }
    return start..<(start + UInt(count))
  }
  guard let source = extent(input.baseAddress, input.count),
    let destination = extent(UnsafeRawPointer(destination.baseAddress), destination.count)
  else { return false }
  return !source.overlaps(destination)
}

/// The caller supplies the verifier's hash of the entire signed image and
/// a trusted SHA-256 PCR replay, independent of this TPM's command replies.
@available(macOS 26, *)
public struct PCR10Expectation {
  let image: InlineArray<32, UInt8>
  let before: InlineArray<32, UInt8>
  let after: InlineArray<32, UInt8>

  public init(
    imageSHA256: InlineArray<32, UInt8>, previousPCR: InlineArray<32, UInt8>,
    replayedPCR: InlineArray<32, UInt8>
  ) {
    image = imageSHA256
    before = previousPCR
    after = replayedPCR
  }
}

/// Derive PCR 10 expectations from the complete log and exact image bytes.
///
/// The caller authenticates, bounds and pins the same immutable image, supplies the
/// trusted initial PCR value and complete protected log, validates the log's
/// event policy, and serializes access through measurement. This does not
/// authorize the image or compare against the live TPM.
@available(macOS 26, *)
public func processMeasurementExpectation(
  image: UnsafeRawBufferPointer, log: UnsafeRawBufferPointer,
  initialPCR: borrowing InlineArray<32, UInt8>
) -> PCR10Expectation? {
  guard validMeasurementInput(image),
    let before = replayMeasuredPCR(log, index: 10, initial: initialPCR)
  else { return nil }
  let digest = firmwareSHA256(image)
  let after = extendSHA256PCR(previous: before, event: digest)
  return PCR10Expectation(imageSHA256: digest, previousPCR: before, replayedPCR: after)
}

/// Compare one live measured-boot PCR against an independently replayed value.
/// The caller protects and serializes the TPM access path and validates events.
@available(macOS 26, *)
public func matchesBootPCR<P: TpmPort>(_ port: inout P, index: UInt8,
  expected: borrowing InlineArray<32, UInt8>)
  -> Bool
{
  guard index >= 8, index <= 12, port.byteCount() >= 62 else { return false }
  let mask = UInt8(1) << (index - 8)
  var command: InlineArray<20, UInt8> = [
    128, 1, 0, 0, 0, 20, 0, 0, 1, 126, 0, 0, 0, 1, 0, 11, 3, 0, 4, 0,
  ]
  var selection: InlineArray<16, UInt8> = [0, 0, 0, 1, 0, 11, 3, 0, 0, 0, 0, 0, 0, 1, 0, 32]
  command[18] = mask
  selection[8] = mask
  for i in 0..<20 { port.putByte(UInt64(i), value: command[i]) }
  let n = port.submit(20)
  guard n == 62, tpmSuccess(port, n, tag: 0x8001) else { return false }
  for i in 0..<16 where port.byteAt(UInt64(i + 14)) != selection[i] { return false }
  for i in 0..<32 where port.byteAt(UInt64(i + 30)) != expected[i] { return false }
  return true
}

/// A single TPM2_PCR_Read snapshot; reject a partial selection even if one digest matches.
@available(macOS 26, *)
public func matchesFirmwarePCRs<P: TpmPort>(_ port: inout P,
  archive: borrowing InlineArray<32, UInt8>, configuration: borrowing InlineArray<32, UInt8>) -> Bool {
  guard port.byteCount() >= 96 else { return false }
  let cmd: InlineArray<20, UInt8> = [128, 1, 0, 0, 0, 20, 0, 0, 1, 126, 0, 0, 0, 1, 0, 11, 3, 0, 3, 0]
  for i in 0..<20 { port.putByte(UInt64(i), value: cmd[i]) }
  let n = port.submit(20)
  let selection: InlineArray<16, UInt8> = [0, 0, 0, 1, 0, 11, 3, 0, 3, 0, 0, 0, 0, 2, 0, 32]
  guard n == 96, tpmSuccess(port, n, tag: 0x8001), big(port, p: 62, n: 2) == 32 else { return false }
  for i in 0..<16 where port.byteAt(UInt64(i + 14)) != selection[i] { return false }
  for i in 0..<32 {
    guard port.byteAt(UInt64(i + 30)) == archive[i],
      port.byteAt(UInt64(i + 64)) == configuration[i] else { return false }
  }
  return true
}

/// Measure one process into a log whose complete prefix and digest-bank
/// format have already been validated by its owner. This is the composition
/// continuation's operation: ownership of the continuation memory makes a
/// second parse of immutable prefix bytes unnecessary, so appending one
/// measurement does not become linear in boot history. The ownership and
/// terminal-failure rules are exactly those of `measureEarlyProcess`.
@available(macOS 26, *)
@unsafe func measureEarlyProcessInValidatedLog<P: TpmPort, L: ByteSource>(
  _ image: UnsafeRawBufferPointer, expected: borrowing PCR10Expectation, port: inout P,
  state: inout MeasurementLog,
  log: UnsafeMutableRawBufferPointer, label: L,
  banks: UInt32, digestListBytes: Int
) -> Bool {
  guard !state.stopped else { return false }
  state.stopped = true
  let labelBytes = label.byteCount()
  guard validMeasurementInput(image), disjointBootBuffers(image, destination: log),
    port.byteCount() >= 256,
    state.used <= UInt64(log.count), labelBytes >= 1, labelBytes <= 256
  else { return false }
  let start = Int(state.used)
  // Reserve the exact Event2 size before any TPM command. Policy-member paths
  // are bounded at 256 bytes, so this addition cannot overflow after the
  // label check above.
  let listBytes = digestListBytes
  let recordSize = 12 + listBytes + Int(labelBytes)
  guard recordSize <= log.count - start, matchesBootPCR(&port, index: 10, expected: expected.before)
  else { return false }
  tpmHeader(&port, 0x8001, 0x186, 14)
  putField(&port, p: 10, bytes: 4, value: 0x10, big: true)
  let began = port.submit(14)
  guard began == 14, tpmSuccess(port, began, tag: 0x8001), port.byteAt(10) == 0x80 else { return false }
  let handle = big(port, p: 10, n: 4)
  var consumed = 0
  let chunk = Int(min(1024, port.byteCount() - 42))
  while consumed < image.count {
    let size = min(chunk, image.count - consumed)
    let last = size == image.count - consumed
    let at: UInt64 = last ? 42 : 29
    let n = at + UInt64(size)
    tpmHeader(&port, 0x8002, last ? 0x185 : 0x15c, n)
    if last { putField(&port, p: 10, bytes: 4, value: 10, big: true) }
    let s: UInt64 = last ? 14 : 10
    putField(&port, p: s, bytes: 4, value: handle, big: true)
    putField(&port, p: s + 4, bytes: 4, value: last ? 18 : 9, big: true)
    emptyPW(&port, s + 8)
    if last { emptyPW(&port, s + 17) }
    putField(&port, p: at - 2, bytes: 2, value: UInt64(size), big: true)
    for i in 0..<size { port.putByte(at + UInt64(i), value: image[consumed + i]) }
    consumed += size
    let received = port.submit(n)
    guard tpmSuccess(port, received, tag: 0x8002) else { return false }
    if last {
      guard received >= 28 else { return false }
      let parameters = big(port, p: 10, n: 4)
      let end = 14 + parameters
      let count = big(port, p: 14, n: 4)
      guard parameters >= 4, end + 10 == received, (1...5).contains(count),
        emptyAuth(port, at: end), emptyAuth(port, at: end + 5)
      else { return false }
      func le(_ value: UInt32, _ offset: Int) {
        for byte in 0..<4 {
          log[offset + byte] = UInt8(truncatingIfNeeded: value >> UInt32(byte * 8))
        }
      }
      le(10, start)
      le(13, start + 4)
      le(UInt32(banks.nonzeroBitCount), start + 8)
      var idx: UInt64 = 18
      var out = start + 12
      var seen: UInt32 = 0
      // Event sequences can return supported hashes for inactive PCR banks.
      for _ in 0..<count {
        guard end - idx >= 2 else { return false }
        let id = UInt16(big(port, p: idx, n: 2))
        guard let b = EventLogFormat.bank(id), seen & b.mask == 0,
          UInt64(b.size) <= end - idx - 2
        else { return false }
        seen |= b.mask
        if b.mask & banks != 0 {
          log[out] = UInt8(truncatingIfNeeded: id)
          log[out + 1] = UInt8(id >> 8)
          for i in 0..<b.size {
            let value = port.byteAt(idx + 2 + UInt64(i))
            if id == 11 {
              guard value == expected.image[i] else { return false }
            }
            log[out + 2 + i] = value
          }
          out += b.size + 2
        }
        idx += UInt64(b.size + 2)
      }
      guard idx == end, seen & banks == banks,
        matchesBootPCR(&port, index: 10, expected: expected.after)
      else { return false }
      le(UInt32(labelBytes), out)
      for i in 0..<Int(labelBytes) { log[out + 4 + i] = label.byteAt(UInt64(i)) }
      state.used += UInt64(recordSize)
      state.stopped = false
      return true
    }
    guard validResponse(port, received: received) else { return false }
  }
  return false
}

/// Measure but do not authorize or enter a process. The caller must supply
/// the exact immutable authorized image bounded by platform policy, a disjoint private event log with
/// exclusive spare capacity, and serialized TPM access. Never retry after
/// failure. The original log prefix and published end remain unchanged.
///
/// This compatibility form validates the complete mutable prefix on every
/// call because the caller, not a composition artifact, owns the log memory.
/// Production early-boot measurement uses `BootMeasurementLog`, whose
/// ownership makes the one admission-time parse sufficient.
@available(macOS 26, *)
@unsafe public func measureEarlyProcess<P: TpmPort>(
  _ image: UnsafeRawBufferPointer, expected: borrowing PCR10Expectation, port: inout P,
  state: inout MeasurementLog,
  log: UnsafeMutableRawBufferPointer, label: StaticString
) -> Bool {
  guard !state.stopped, state.used <= UInt64(log.count) else { return false }
  let start = Int(state.used)
  let prefix = UnsafeRawBufferPointer(rebasing: UnsafeRawBufferPointer(log)[..<start])
  guard let format = EventLogFormat(prefix) else {
    state.stopped = true
    return false
  }
  var pos = format.firstEvent
  while pos < start {
    guard let event = format.event(prefix, at: pos) else {
      state.stopped = true
      return false
    }
    pos = event.payload.upperBound
  }
  return measureEarlyProcessInValidatedLog(
    image, expected: expected, port: &port, state: &state, log: log,
    label: StaticStringLabelBytes(label: label), banks: format.banks,
    digestListBytes: format.digestListBytes)
}
