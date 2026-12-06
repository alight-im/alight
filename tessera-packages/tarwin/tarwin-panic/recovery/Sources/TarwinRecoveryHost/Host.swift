import TarwinPanic
import TarwinPanicRecovery
import TarwinUpdate

// Tarwin §30.3: the host of a device in recovery. The device's program
// (`RecoveryProgram`) takes six requests; this asks them, serves what the
// device asks for in the middle of one (a slot's train, a verdict on an
// exported artifact) and reads the answer (decisions PN-053, PN-054).
//
// The host supplies bytes and keeps bytes. It decides nothing about the
// device: whether a train is installed is the device's verification, and an
// artifact is kept only when it arrived whole with the digest the device
// states.

/// The trains a host has for a device's slots.
public protocol HostTrainSource {
  /// Copy bytes of `artifact` of the train for `slot` (0 A, 1 B) from
  /// `offset` into `buffer`; the number copied. Zero when the artifact ends
  /// at `offset` or the host has no train for the slot; nil when the read
  /// cannot be served now and the recovery should wait to be continued.
  mutating func read(
    _ artifact: TrainArtifact, slot: UInt8, at offset: UInt64,
    into buffer: UnsafeMutableRawBufferPointer
  ) -> Int?
}

/// Where a host keeps the diagnostics a device exports. One artifact is
/// open at a time. Nothing counts as kept before `keep` returns true.
public protocol HostArtifactStore {
  mutating func begin(_ artifact: DiagnosticArtifact, size: UInt64) -> Bool
  mutating func write(_ bytes: UnsafeRawBufferPointer) -> Bool
  /// The open artifact arrived whole and its digest is the device's.
  /// False when it could not be kept after all; the store has dropped it.
  mutating func keep(_ artifact: DiagnosticArtifact) -> Bool
  /// The open artifact is not to be kept.
  mutating func discard(_ artifact: DiagnosticArtifact)
}

/// A host with no train: every slot has to be repairable as it is.
public struct NoHostTrains: HostTrainSource {
  public init() {}

  public mutating func read(
    _ artifact: TrainArtifact, slot: UInt8, at offset: UInt64,
    into buffer: UnsafeMutableRawBufferPointer
  ) -> Int? { 0 }
}

/// Why a request has no answer.
public enum RecoveryHostFailure: Error, Equatable, Sendable {
  /// The device stayed silent or the stream ended.
  case linkLost
  /// What arrived was not a sound frame.
  case damagedFrame
  /// The device refused the frame it was sent.
  case rejected(RecoveryRejection)
  /// A sound frame that has no place in the request; its kind.
  case unexpectedFrame(UInt8)
  /// An answer of the right kind that is not in a layout the host knows.
  case malformedAnswer
  /// The device's frames are longer than this host is set to hold.
  case deviceFramesTooLong
  /// A payload (the credential) longer than the device accepts.
  case payloadTooLong
}

public struct RecoveryHost<S: RecoveryHostStream> {
  public var stream: S
  /// The device's last answer to `status`.
  public private(set) var status: RecoveryDeviceStatus?
  /// Bytes written to and read from the stream.
  public private(set) var bytesSent: UInt64 = 0
  public private(set) var bytesReceived: UInt64 = 0

  /// The longest payload this host holds; a device whose frames are longer
  /// is not served.
  let largestPayload: Int
  /// False while the device may still be inside a request the host gave up
  /// on, or has not been asked anything yet: the next request first brings
  /// both ends back to a known state.
  private var settled = false
  /// Bytes read from the stream and not yet consumed: `inbox[head..<tail]`.
  private var inbox: [UInt8]
  private var head = 0
  private var tail = 0
  /// The frame being sent: a header and a payload area.
  var outbox: [UInt8]

  /// How often `status` is asked again before a device that does not answer
  /// is given up on.
  private var settleAttempts: Int { 3 }

  public init(stream: consuming S, largestPayload: Int = 16 << 20) {
    self.stream = stream
    self.largestPayload = max(largestPayload, recoveryStatusAnswerBytes)
    let first = recoveryFrameHeaderBytes + max(recoveryStatusAnswerBytes, 4096)
    inbox = [UInt8](repeating: 0, count: first)
    outbox = [UInt8](repeating: 0, count: first)
  }

  // MARK: Frames

  private struct Frame {
    var kind: RecoveryFrameKind
    /// Where the payload lies in `inbox`, until the next frame is read.
    var payload: Range<Int>
  }

  /// Have `count` unconsumed bytes in the inbox.
  private mutating func fill(_ count: Int) -> Bool {
    guard count <= inbox.count else { return false }
    if head + count > inbox.count {
      inbox.withUnsafeMutableBytes { bytes in
        // The kept bytes usually overlap the start of the inbox; copying
        // forward inside one buffer is the move, never a copy of undefined
        // overlapping storage.
        let kept = tail - head
        for index in 0..<kept { bytes[index] = bytes[head + index] }
      }
      tail -= head
      head = 0
    }
    while tail - head < count {
      let got = inbox.withUnsafeMutableBytes {
        stream.read(into: UnsafeMutableRawBufferPointer(rebasing: $0[tail...]))
      }
      guard let got, got > 0 else { return false }
      tail += got
      bytesReceived += UInt64(got)
    }
    return true
  }

  /// The next sound frame from the device. Bytes that begin no frame are
  /// passed over; a frame that fails its check is reported once and the
  /// search for the next goes on after its first bytes.
  private mutating func nextFrame() throws(RecoveryHostFailure) -> Frame {
    let headerBytes = recoveryFrameHeaderBytes
    while true {
      guard fill(headerBytes) else { throw .linkLost }
      let header = inbox.withUnsafeBytes {
        readRecoveryFrameHeader(UnsafeRawBufferPointer(rebasing: $0[head..<(head + headerBytes)]))
      }
      guard let header else {
        head += 1
        continue
      }
      let count = Int(header.payloadBytes)
      guard header.wellFormed, count <= inbox.count - headerBytes else {
        head += 4
        throw .damagedFrame
      }
      guard fill(headerBytes + count) else { throw .linkLost }
      let sum = inbox.withUnsafeBytes {
        recoveryFrameChecksum(
          header: UnsafeRawBufferPointer(rebasing: $0[head..<(head + headerBytes)]),
          payload: UnsafeRawBufferPointer(
            rebasing: $0[(head + headerBytes)..<(head + headerBytes + count)]))
      }
      guard sum == header.checksum else {
        head += 4
        throw .damagedFrame
      }
      let payload = (head + headerBytes)..<(head + headerBytes + count)
      head = payload.upperBound
      guard let kind = RecoveryFrameKind(rawValue: header.kind) else {
        throw .unexpectedFrame(header.kind)
      }
      return Frame(kind: kind, payload: payload)
    }
  }

  /// Send a frame whose payload is the first `count` bytes of the outbox's
  /// payload area.
  private mutating func send(_ kind: RecoveryFrameKind, _ count: Int = 0) -> Bool {
    let headerBytes = recoveryFrameHeaderBytes
    guard count <= outbox.count - headerBytes else { return false }
    let ok = outbox.withUnsafeMutableBytes { bytes in
      writeRecoveryFrameHeader(
        kind,
        payload: UnsafeRawBufferPointer(rebasing: bytes[headerBytes..<(headerBytes + count)]),
        into: UnsafeMutableRawBufferPointer(rebasing: bytes[0..<headerBytes]))
        && stream.write(UnsafeRawBufferPointer(rebasing: bytes[0..<(headerBytes + count)]))
    }
    if ok { bytesSent += UInt64(headerBytes + count) }
    return ok
  }

  private func payload<R>(_ frame: Frame, _ body: (UnsafeRawBufferPointer) -> R) -> R {
    inbox.withUnsafeBytes { body(UnsafeRawBufferPointer(rebasing: $0[frame.payload])) }
  }

  private func rejection(_ frame: Frame) -> RecoveryHostFailure {
    payload(frame) { bytes in
      guard bytes.count == 1, let why = RecoveryRejection(rawValue: bytes[0]) else {
        return .malformedAnswer
      }
      return .rejected(why)
    }
  }

  // MARK: Settling

  /// Bring the device to where it awaits a request, and learn its status.
  ///
  /// `status` is asked until it is answered. Whatever else arrives is from
  /// a request the host gave up on: a train read is answered "unavailable"
  /// and an artifact "not kept", so the device leaves that request, and the
  /// rest is passed over. A device that is silent is asked again, since it
  /// may have taken the question for an answer it was waiting for.
  private mutating func settle() throws(RecoveryHostFailure) {
    var last = RecoveryHostFailure.linkLost
    for _ in 0..<settleAttempts {
      guard send(.status) else { throw .linkLost }
      asked: while true {
        let frame: Frame
        do {
          frame = try nextFrame()
        } catch {
          last = error
          if error == .linkLost { break asked }
          continue
        }
        switch frame.kind {
        case .statusAnswer:
          guard let read = payload(frame, { RecoveryDeviceStatus($0) }) else {
            throw .malformedAnswer
          }
          guard read.payloadLimit <= largestPayload else { throw .deviceFramesTooLong }
          let size = recoveryFrameHeaderBytes + max(read.payloadLimit, recoveryStatusAnswerBytes)
          if inbox.count != size {
            var grown = [UInt8](repeating: 0, count: size)
            let left = min(tail - head, size)
            for index in 0..<left { grown[index] = inbox[head + index] }
            inbox = grown
            head = 0
            tail = left
            outbox = [UInt8](repeating: 0, count: size)
          }
          status = read
          settled = true
          return
        case .trainRead:
          guard send(.trainUnavailable) else { throw .linkLost }
        case .artifactEnd:
          outbox[recoveryFrameHeaderBytes] = 0
          guard send(.artifactVerdict, 1) else { throw .linkLost }
        default:
          continue
        }
      }
    }
    throw last
  }

  /// Send a request, settling first when the last one did not end cleanly.
  private mutating func ask(_ kind: RecoveryFrameKind, _ count: Int = 0)
    throws(RecoveryHostFailure)
  {
    if !settled { try settle() }
    settled = false
    guard send(kind, count) else { throw .linkLost }
  }

  /// The frame that ends a request, or one the request has a use for.
  private mutating func reply(to answer: RecoveryFrameKind, or inside: [RecoveryFrameKind] = [])
    throws(RecoveryHostFailure) -> Frame
  {
    var frame = try nextFrame()
    // A `status` asked twice while settling may be answered twice; the
    // second answer says nothing new and belongs to no request.
    while frame.kind == .statusAnswer, answer != .statusAnswer { frame = try nextFrame() }
    if frame.kind == answer {
      settled = true
      return frame
    }
    if frame.kind == .rejected {
      settled = true
      throw rejection(frame)
    }
    guard inside.contains(frame.kind) else { throw .unexpectedFrame(frame.kind.rawValue) }
    return frame
  }

  // MARK: Requests

  /// Ask the device what state it is in. Changes nothing on it.
  public mutating func readStatus() throws(RecoveryHostFailure) -> RecoveryDeviceStatus {
    settled = false
    try settle()
    guard let status else { throw .malformedAnswer }
    return status
  }

  /// Have the device recover both slots, serving the trains it asks for
  /// from `trains`. An interrupted recovery is continued by asking again.
  public mutating func recover<T: HostTrainSource>(trains: inout T)
    throws(RecoveryHostFailure) -> HostRecovery
  {
    try ask(.recover)
    let headerBytes = recoveryFrameHeaderBytes
    while true {
      let frame = try reply(to: .recoverAnswer, or: [.trainRead])
      if frame.kind == .recoverAnswer {
        guard let answer = payload(frame, { HostRecovery($0) }) else {
          settled = false
          throw .malformedAnswer
        }
        return answer
      }
      let read = payload(frame) {
        bytes -> (slot: UInt8, artifact: UInt8, count: Int, offset: UInt64)? in
        guard bytes.count == 16 else { return nil }
        return (bytes[0], bytes[1], Int(word(bytes, 4, 4)), word(bytes, 8, 8))
      }
      guard let read, read.count <= outbox.count - headerBytes else { throw .malformedAnswer }
      var got: Int?
      if let artifact = TrainArtifact(rawValue: read.artifact) {
        got = outbox.withUnsafeMutableBytes {
          trains.read(
            artifact, slot: read.slot, at: read.offset,
            into: UnsafeMutableRawBufferPointer(
              rebasing: $0[headerBytes..<(headerBytes + read.count)]))
        }
      }
      if let got, got <= read.count {
        guard send(.trainData, got) else { throw .linkLost }
      } else {
        guard send(.trainUnavailable) else { throw .linkLost }
      }
    }
  }

  /// Have the device erase itself once its secure element confirms
  /// `credential`. The host's copy of the credential in the frame it sent
  /// is zeroed before this returns; the caller's is the caller's to zero.
  public mutating func erase(credential: UnsafeRawBufferPointer)
    throws(RecoveryHostFailure) -> HostErase
  {
    if !settled { try settle() }
    let headerBytes = recoveryFrameHeaderBytes
    guard credential.count <= outbox.count - headerBytes else { throw .payloadTooLong }
    outbox.withUnsafeMutableBytes {
      UnsafeMutableRawBufferPointer(rebasing: $0[headerBytes...]).copyMemory(from: credential)
    }
    defer {
      for index in 0..<credential.count { outbox[headerBytes + index] = 0 }
    }
    try ask(.erase, credential.count)
    return try eraseAnswer()
  }

  /// Have the device run what is left of an erase a failed step stopped.
  public mutating func continueErase() throws(RecoveryHostFailure) -> HostErase {
    try ask(.continueErase)
    return try eraseAnswer()
  }

  private mutating func eraseAnswer() throws(RecoveryHostFailure) -> HostErase {
    let frame = try reply(to: .eraseAnswer)
    guard let answer = payload(frame, { HostErase($0) }) else {
      settled = false
      throw .malformedAnswer
    }
    return answer
  }

  /// Have the device export its diagnostics into `store`.
  ///
  /// An artifact is kept only when every byte announced arrived and their
  /// SHA-256 is the one the device states; the device is told which were.
  public mutating func export<K: HostArtifactStore>(into store: inout K)
    throws(RecoveryHostFailure) -> HostExport
  {
    try ask(.export)
    var open: OpenArtifact?
    var kept: UInt8 = 0
    func drop(_ open: OpenArtifact?, _ store: inout K) {
      if let open, let artifact = open.artifact, open.begun { store.discard(artifact) }
    }
    while true {
      let frame: Frame
      do {
        frame = try reply(
          to: .exportAnswer, or: [.artifactBegin, .artifactData, .artifactEnd, .artifactAbandon])
      } catch {
        drop(open, &store)
        throw error
      }
      switch frame.kind {
      case .exportAnswer:
        drop(open, &store)
        let sets = payload(frame) { bytes -> (UInt8, UInt8, UInt8, UInt8)? in
          bytes.count == recoveryExportAnswerBytes ? (bytes[0], bytes[1], bytes[2], bytes[3]) : nil
        }
        guard let sets else {
          settled = false
          throw .malformedAnswer
        }
        return HostExport(
          exported: sets.0, absent: sets.1, withheld: sets.2, failed: sets.3, kept: kept)
      case .artifactBegin:
        drop(open, &store)
        let begin = payload(frame) { bytes -> (UInt8, UInt64)? in
          bytes.count == 16 ? (bytes[0], word(bytes, 8, 8)) : nil
        }
        guard let begin else { throw .malformedAnswer }
        var next = OpenArtifact(raw: begin.0, size: begin.1)
        if let artifact = next.artifact {
          next.begun = store.begin(artifact, size: begin.1)
          next.sound = next.begun
        }
        open = next
      case .artifactData:
        guard var current = open else { throw .unexpectedFrame(frame.kind.rawValue) }
        let count = UInt64(frame.payload.count)
        if current.sound, count <= current.size - current.received {
          current.sound = inbox.withUnsafeBytes {
            let bytes = UnsafeRawBufferPointer(rebasing: $0[frame.payload])
            current.hash.update(bytes)
            return store.write(bytes)
          }
          current.received += count
        } else {
          current.sound = false
        }
        open = current
      case .artifactEnd:
        let end = payload(frame) { bytes -> (UInt8, Digest256)? in
          bytes.count == 36 ? (bytes[0], Digest256(bytes, at: 4)) : nil
        }
        guard let end else {
          drop(open, &store)
          throw .malformedAnswer
        }
        var keep = false
        if let current = open, let artifact = current.artifact, current.raw == end.0,
          current.sound, current.received == current.size, current.hash.finish() == end.1
        {
          keep = store.keep(artifact)
          if keep { kept |= 1 << artifact.rawValue }
        } else {
          drop(open, &store)
        }
        open = nil
        outbox[recoveryFrameHeaderBytes] = keep ? 1 : 0
        guard send(.artifactVerdict, 1) else { throw .linkLost }
      default:
        // `artifactAbandon`.
        drop(open, &store)
        open = nil
      }
    }
  }

  /// Ask the device to restart. False when it refuses, which it does while
  /// an erase is unfinished. A device that restarts has to be asked its
  /// status anew, which the next request does.
  public mutating func restart() throws(RecoveryHostFailure) -> Bool {
    try ask(.restart)
    let frame = try reply(to: .restartAnswer)
    let refused = payload(frame) { $0.count == 1 ? $0[0] : nil }
    guard let refused, refused <= 1 else {
      settled = false
      throw .malformedAnswer
    }
    if refused == 0 { settled = false }
    return refused == 0
  }
}

/// An artifact the device is in the middle of sending.
private struct OpenArtifact {
  var raw: UInt8
  var size: UInt64
  var received: UInt64 = 0
  var hash = SHA256()
  /// The store took `begin`, so it has something to keep or discard.
  var begun = false
  /// Every byte so far arrived within the size announced and was stored.
  var sound = false

  var artifact: DiagnosticArtifact? { DiagnosticArtifact(rawValue: raw) }

  init(raw: UInt8, size: UInt64) {
    self.raw = raw
    self.size = size
  }
}
