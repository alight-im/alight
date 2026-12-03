import FuzzCore
import TVMM

/// Malformed-input harness for the destination and the source of a tvmm live
/// migration (section 24.4; wire of decision VM-024). The destination takes
/// memory frames, stopped-state frames and their authenticated envelopes
/// from another host over a network, so every byte of them is hostile; the
/// source turns a dirty bitmap the kernel gave it and callbacks that may
/// fail into frames.
///
/// The first four bytes compose the destination: page size and memory size,
/// CPU count, required devices, epoch. Operations follow, ten bytes each:
///
///   0  kind (low nibble) and transport (high nibble)
///   1  a   memory: first page; state: object index; source: bitmap pattern
///   3  b   memory: page count; state: payload length; source: where a
///          callback fails
///   5  position: 0 the receiver's next, else a signed distance from it
///   6  flags (see `Flag`)
///   7  tamper: what is done to the bytes after they are built
///   8  where
///
/// Kinds 8 to 11 take the `a & 127` bytes after the operation as the frame,
/// the envelope or the bitmap itself.
public enum TvmmMigrationFuzz: FuzzTarget {
  public static let name = "tvmm-migration"
  public static let surface = "tvmm-migration-streams"
  public static let maximumInputBytes = 512
  public static let failureVocabulary = [
    "sound-frame-refused", "malformed-frame-accepted", "frame-differs", "consumed-differs",
    "prefix-not-truncated", "trailing-bytes-accepted", "other-revision-not-named",
    "encoding-differs", "unencodable-frame-encoded", "forged-envelope-accepted",
    "sound-envelope-refused", "seal-differs", "unsealable-envelope-sealed", "key-accepted",
    "sound-key-refused",
    "receiver-accepted-unsound", "receiver-refused-sound", "write-for-refused-frame",
    "write-twice", "write-outside-memory", "write-differs", "write-missing",
    "refusal-moved-receiver", "position-differs", "finished-differs", "copied-bytes-differ",
    "apply-for-refused-frame", "apply-twice", "apply-differs", "apply-missing",
    "accepted-objects-differ", "receiver-composed-unsound", "sound-receiver-refused",
    "runs-differ", "bitmap-accepted-unsound", "sound-bitmap-refused",
    "emitted-frames-differ", "emit-result-differs", "read-outside-dirty-pages",
    "emitted-bytes-differ", "emitted-after-refusal",
  ]

  public static func seeds() -> [[UInt8]] { MigrationSeeds.all() }

  enum Flag {
    static let otherEpoch: UInt8 = 1
    static let otherShift: UInt8 = 2
    /// The destination's write or apply callback answers no.
    static let refuse: UInt8 = 4
    static let otherKey: UInt8 = 8
    static let otherStream: UInt8 = 16
    static let otherDirection: UInt8 = 32
    /// The envelope states another position than the frame inside it.
    static let transplant: UInt8 = 64
    /// Source: a failing read gives a page of the wrong size, not nothing.
    static let wrongSize: UInt8 = 128
  }

  enum Transport: UInt8 {
    case values = 0
    case exact = 1
    case stream = 2
    case envelope = 3
  }

  static let key = (0..<32).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) }
  static let otherKey = (0..<32).map { UInt8(truncatingIfNeeded: $0 &* 5 &+ 1) }
  static let pageChoices = [1, 2, 3, 7, 64, 65, 257, 300]
  static let cpuChoices = [1, 2, 3, 4, 8, 64, 511, 512]
  static let deviceChoices: [UInt64] = [0, 1, 0b101, 1 << 63 | 2]
  /// Payload bytes one execution may build; operations beyond it are skipped
  /// so that the cost of an execution is bounded by its input.
  static let payloadBudget = 4 << 20

  /// The bytes of a guest page: its number, then a tag of page and
  /// generation, so a page written to another place or from another round
  /// is seen.
  static func page(_ index: UInt64, generation: UInt8, size: Int) -> [UInt8] {
    var bytes = [UInt8](
      repeating: UInt8(truncatingIfNeeded: index &* 37 &+ UInt64(generation) &* 101 &+ 1),
      count: size)
    for i in 0..<8 { bytes[i] = UInt8(truncatingIfNeeded: index >> UInt64(8 * i)) }
    bytes[8] = generation
    return bytes
  }

  static func statePayload(kind: UInt16, index: UInt32, count: Int) -> [UInt8] {
    var bytes = [UInt8](repeating: UInt8(truncatingIfNeeded: index &* 13 &+ 5), count: count)
    if count > 0 { bytes[0] = UInt8(truncatingIfNeeded: kind) }
    if count > 1 { bytes[count - 1] = UInt8(truncatingIfNeeded: count) }
    return bytes
  }

  static let stateLengths = [0, 1, 7, 64, 300, 4096, 1 << 20, (1 << 20) + 1]

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var reader = FuzzBytes(input)
    let shape = reader.u8()
    let cpus = cpuChoices[Int(reader.u8() & 7)]
    let devices = deviceChoices[Int(reader.u8() & 3)]
    let epoch = UInt64(reader.u8())
    var run = MigrationRun(
      shift: shape & 1 == 0 ? 12 : 14, pages: pageChoices[Int(shape >> 1 & 7)], cpus: cpus,
      devices: devices, epoch: epoch)
    guard run.compose() else { return run.result }
    var operations = 0
    while !reader.exhausted, operations < 48 {
      operations += 1
      let head = reader.u8()
      let a = reader.u16()
      let b = reader.u16()
      let position = Int8(bitPattern: reader.u8())
      let flags = reader.u8()
      let tamper = reader.u8()
      let place = reader.u16()
      let transport = Transport(rawValue: head >> 4 & 3) ?? .values
      let operation = MigrationRun.Operation(
        a: a, b: b, position: position, flags: flags, tamper: tamper, place: place,
        transport: transport)
      switch head & 15 {
      case 0: run.memoryFrame(operation, finish: false)
      case 1: run.memoryFrame(operation, finish: true)
      case 2: run.stateFrame(operation, kind: 1)
      case 3: run.stateFrame(operation, kind: 2)
      case 4: run.stateFrame(operation, kind: 3)
      case 5: run.emitMemory(operation, dirty: true)
      case 6: run.emitMemory(operation, dirty: false)
      case 7: run.emitState(operation)
      case 8: run.memoryBytes(reader.take(Int(a & 127)), operation)
      case 9: run.stateBytes(reader.take(Int(a & 127)), operation)
      case 10: run.envelopeBytes(reader.take(Int(a & 127)), operation)
      case 11: run.bitmap(reader.take(Int(a & 127)), operation)
      default: run.result.edge("operation:none")
      }
    }
    run.close()
    return run.result
  }
}

/// One destination with the harness's model of it beside it.
struct MigrationRun {
  struct Operation {
    var a: UInt16
    var b: UInt16
    var position: Int8
    var flags: UInt8
    var tamper: UInt8
    var place: UInt16
    var transport: TvmmMigrationFuzz.Transport

    func has(_ flag: UInt8) -> Bool { flags & flag != 0 }
  }

  var result = FuzzEvaluation(outcome: "ran")
  let shift: UInt8
  let pages: Int
  let cpus: Int
  let devices: UInt64
  let epoch: UInt64
  var budget = TvmmMigrationFuzz.payloadBudget
  var generation: UInt8 = 0

  // The receivers under test.
  var memory: MigrationMemoryReceiver?
  var state: MigrationStateReceiver?
  var sessionKey: MigrationAuthenticationKey?

  // What the destination must be.
  var memoryNext: UInt64 = 0
  var memoryFinished = false
  var covered: [Bool]
  var coveredCount = 0
  var copied: UInt64 = 0
  var stateNext: UInt64 = 0
  var stateFinished = false
  var cpuDone: [Bool]
  var cpuCount = 0
  var devicesDone: UInt64 = 0

  init(shift: UInt8, pages: Int, cpus: Int, devices: UInt64, epoch: UInt64) {
    self.shift = shift
    self.pages = pages
    self.cpus = cpus
    self.devices = devices
    self.epoch = epoch
    covered = [Bool](repeating: false, count: pages)
    cpuDone = [Bool](repeating: false, count: cpus)
  }

  var pageSize: Int { 1 << Int(shift) }
  var mostPages: Int { MigrationReference.payloadLimit >> Int(shift) }

  mutating func compose() -> Bool {
    memory = MigrationMemoryReceiver(
      epoch: epoch, memoryBytes: UInt64(pages) << UInt64(shift), pageShift: shift)
    state = MigrationStateReceiver(epoch: epoch, cpuCount: cpus, requiredDevices: devices)
    sessionKey = MigrationAuthenticationKey(TvmmMigrationFuzz.key)
    result.require(memory != nil && state != nil, "sound-receiver-refused")
    result.require(sessionKey != nil, "sound-key-refused")
    // Receivers and keys that cannot be: memory that is no whole number of
    // pages, a page size the mapping layer has not, no CPU, a short key.
    result.require(
      MigrationMemoryReceiver(
        epoch: epoch, memoryBytes: (UInt64(pages) << UInt64(shift)) + 1, pageShift: shift) == nil
        && MigrationMemoryReceiver(epoch: epoch, memoryBytes: 0, pageShift: shift) == nil
        && MigrationMemoryReceiver(
          epoch: epoch, memoryBytes: UInt64(pages) << 13, pageShift: 13) == nil
        && MigrationStateReceiver(epoch: epoch, cpuCount: 0, requiredDevices: devices) == nil
        && MigrationStateReceiver(epoch: epoch, cpuCount: 513, requiredDevices: devices) == nil,
      "receiver-composed-unsound")
    result.require(
      MigrationAuthenticationKey(Array(TvmmMigrationFuzz.key.dropLast())) == nil
        && MigrationAuthenticationKey(TvmmMigrationFuzz.key + [0]) == nil, "key-accepted")
    return memory != nil && state != nil && sessionKey != nil
  }

  mutating func spend(_ bytes: Int) -> Bool {
    guard bytes <= budget else {
      result.edge("budget")
      return false
    }
    budget -= bytes
    return true
  }

  func sequence(_ next: UInt64, _ operation: Operation) -> UInt64 {
    if operation.position == -128 { return .max }
    return next &+ UInt64(bitPattern: Int64(operation.position))
  }

  /// The bytes after the operation's tamper: one byte changed, the tail cut
  /// off, or bytes added.
  func tampered(_ bytes: [UInt8], _ operation: Operation) -> [UInt8] {
    var out = bytes
    let place = bytes.isEmpty ? 0 : Int(operation.place) % bytes.count
    switch operation.tamper & 3 {
    case 1: if !out.isEmpty { out[place] ^= operation.tamper >> 2 | 1 }
    case 2: out.removeSubrange(place...)
    case 3: out += [UInt8](repeating: operation.tamper, count: Int(operation.tamper >> 2) + 1)
    default: break
    }
    return out
  }

  // MARK: Memory stream

  mutating func memoryFrame(_ operation: Operation, finish: Bool) {
    var fields = MemoryFields()
    fields.kind = finish ? 2 : 1
    fields.epoch = operation.has(TvmmMigrationFuzz.Flag.otherEpoch) ? epoch &+ 1 : epoch
    fields.sequence = sequence(memoryNext, operation)
    fields.shift = operation.has(TvmmMigrationFuzz.Flag.otherShift) ? shift ^ 2 : shift
    if !finish {
      fields.firstPage = UInt64(operation.a)
      if operation.a == 0xffff { fields.firstPage = UInt64.max - 1 }
      fields.pageCount = UInt32(operation.b)
      // A run over the frame limit needs no more bytes than one page past
      // the limit to be refused.
      let size = 1 << Int(fields.shift)
      let count = min(Int(operation.b), MigrationReference.payloadLimit / size + 1)
      guard spend(count * size) else { return }
      generation &+= 1
      fields.payload.reserveCapacity(count * size)
      for index in 0..<count {
        fields.payload += TvmmMigrationFuzz.page(
          fields.firstPage &+ UInt64(index), generation: generation, size: size)
      }
    }
    let refuse = operation.has(TvmmMigrationFuzz.Flag.refuse)
    switch operation.transport {
    case .values:
      // A frame handed over as values can state what the wire cannot: a
      // payload that is not its run.
      switch finish ? 0 : operation.tamper & 3 {
      case 1: if !fields.payload.isEmpty { fields.payload.removeLast() }
      case 2: fields.payload += [UInt8](repeating: 0, count: pageSize)
      case 3: fields.payload = []
      default: break
      }
      memoryValues(fields, refuse: refuse)
    case .exact, .stream:
      let sound = MigrationReference.write(fields)
      checkEncoding(fields, sound)
      memoryWire(tampered(sound, operation), exact: operation.transport == .exact, refuse: refuse)
    case .envelope:
      let inner = MigrationReference.write(fields)
      memoryEnvelope(
        tampered(sealed(inner, stream: 1, fields.epoch, fields.sequence, operation), operation),
        refuse: refuse)
    }
  }

  func sealed(
    _ inner: [UInt8], stream: UInt16, _ epoch: UInt64, _ sequence: UInt64, _ operation: Operation
  ) -> [UInt8] {
    let transplant = operation.has(TvmmMigrationFuzz.Flag.transplant)
    let envelope = MigrationReference.Envelope(
      stream: operation.has(TvmmMigrationFuzz.Flag.otherStream) ? stream ^ 3 : stream,
      direction: operation.has(TvmmMigrationFuzz.Flag.otherDirection) ? 2 : 1,
      epoch: transplant && operation.place & 1 == 0 ? epoch &+ 1 : epoch,
      sequence: transplant && operation.place & 1 == 1 ? sequence &+ 1 : sequence,
      payload: inner)
    return MigrationReference.seal(
      envelope,
      key: operation.has(TvmmMigrationFuzz.Flag.otherKey)
        ? TvmmMigrationFuzz.otherKey : TvmmMigrationFuzz.key)
  }

  func frame(_ fields: MemoryFields) -> MigrationFrame? {
    if fields.kind == 2 {
      return MigrationFrame(
        epoch: fields.epoch, sequence: fields.sequence, pageShift: fields.shift, content: .finish)
    }
    guard let run = MigrationMemoryRun(firstPage: fields.firstPage, pageCount: fields.pageCount)
    else { return nil }
    return MigrationFrame(
      epoch: fields.epoch, sequence: fields.sequence, pageShift: fields.shift,
      content: .memory(run, fields.payload))
  }

  func fields(_ frame: MigrationFrame) -> MemoryFields {
    var fields = MemoryFields()
    fields.epoch = frame.epoch
    fields.sequence = frame.sequence
    fields.shift = frame.pageShift
    switch frame.content {
    case .finish: fields.kind = 2
    case .memory(let run, let payload):
      fields.firstPage = run.firstPage
      fields.pageCount = run.pageCount
      fields.payload = payload
    }
    return fields
  }

  /// The package's encoder against the reference's bytes.
  mutating func checkEncoding(_ fields: MemoryFields, _ bytes: [UInt8]) {
    guard let frame = frame(fields) else { return }
    let encoded = encodeMigrationFrame(frame)
    if MigrationReference.fault(fields, declaredBytes: UInt64(fields.payload.count)) == nil {
      result.require(encoded == bytes, "encoding-differs")
    } else {
      result.require(encoded == nil, "unencodable-frame-encoded")
    }
  }

  /// Whether the destination may take this frame, before its write.
  func memoryAdmits(_ f: MemoryFields) -> Bool {
    guard !memoryFinished, f.epoch == epoch, f.sequence == memoryNext, f.shift == shift,
      MigrationReference.fault(f, declaredBytes: UInt64(f.payload.count)) == nil
    else { return false }
    if f.kind == 2 { return coveredCount == pages }
    return f.firstPage < UInt64(pages) && UInt64(f.pageCount) <= UInt64(pages) - f.firstPage
  }

  /// Hand one frame to the receiver and hold what happens against the model.
  mutating func memoryValues(_ f: MemoryFields, refuse: Bool) {
    guard let frame = frame(f), var receiver = memory else {
      result.edge("memory:unstatable")
      return
    }
    let admitted = memoryAdmits(f)
    let writes = admitted && f.kind == 1
    let expected = admitted && !(writes && refuse)
    var calls = 0
    var sound = true
    var inside = true
    let limit = UInt64(pages) << UInt64(shift)
    let accepted = receiver.accept(frame) { offset, bytes in
      calls += 1
      if offset > limit || UInt64(bytes.count) > limit - offset { inside = false }
      if offset != f.firstPage << UInt64(shift) || bytes != f.payload { sound = false }
      return !refuse
    }
    memory = receiver
    result.edge(
      "memory:\(f.kind == 2 ? "finish" : "run"):\(admitted):\(expected)")
    result.require(calls <= 1, "write-twice")
    result.require(inside, "write-outside-memory")
    if writes {
      result.require(calls >= 1, "write-missing")
      result.require(sound, "write-differs")
    } else {
      result.require(calls == 0, "write-for-refused-frame")
    }
    if accepted && !expected { result.fail("receiver-accepted-unsound") }
    if !accepted && expected { result.fail("receiver-refused-sound") }
    if expected {
      memoryNext += 1
      if f.kind == 2 {
        memoryFinished = true
      } else {
        for index in 0..<Int(f.pageCount) where !covered[Int(f.firstPage) + index] {
          covered[Int(f.firstPage) + index] = true
          coveredCount += 1
        }
        copied += UInt64(f.payload.count)
      }
    }
    checkMemory(moved: expected)
  }

  mutating func checkMemory(moved: Bool) {
    guard let receiver = memory else { return }
    let same = receiver.nextSequence == memoryNext && receiver.finished == memoryFinished
      && receiver.copiedBytes == copied
    if !moved { result.require(same, "refusal-moved-receiver") }
    result.require(receiver.nextSequence == memoryNext, "position-differs")
    result.require(receiver.finished == memoryFinished, "finished-differs")
    result.require(receiver.copiedBytes == copied, "copied-bytes-differ")
  }

  /// Bytes from the peer: read by the package and by the reference, and a
  /// frame both read goes on to the receiver.
  mutating func memoryWire(_ bytes: [UInt8], exact: Bool, refuse: Bool) {
    let reference = MigrationReference.memory(bytes)
    result.edge("memory-wire:\(reference.reason)")
    var read: MigrationFrame?
    if exact {
      switch decodeExactMigrationFrame(bytes) {
      case .success(let frame): read = frame
      case .failure: break
      }
      if case .frame(_, let consumed) = reference {
        if consumed == bytes.count {
          result.require(read != nil, "sound-frame-refused")
        } else {
          result.require(read == nil, "trailing-bytes-accepted")
          result.edge("memory-wire:trailing")
          read = nil
        }
      } else {
        result.require(read == nil, "malformed-frame-accepted")
      }
    } else {
      switch decodeMigrationFrame(bytes) {
      case .success(let decoded):
        read = decoded.frame
        if case .frame(_, let consumed) = reference {
          result.require(decoded.consumed == consumed, "consumed-differs")
        } else {
          result.fail("malformed-frame-accepted")
        }
      case .failure(let error):
        if case .frame = reference { result.fail("sound-frame-refused") }
        if reference == .refused("version") {
          result.require(error == .unsupportedVersion, "other-revision-not-named")
        }
        // A frame that has not all arrived is to be waited for, not thrown
        // away: the header is whole and sound, the payload is still coming.
        if reference == .short, bytes.count >= 44 {
          result.require(error == .truncated, "prefix-not-truncated")
        }
      }
    }
    guard case .frame(let expected, _) = reference, let read else { return }
    result.require(fields(read) == expected, "frame-differs")
    result.require(encodeMigrationFrame(read) == MigrationReference.write(expected), "encoding-differs")
    memoryValues(expected, refuse: refuse)
  }

  mutating func memoryEnvelope(_ bytes: [UInt8], refuse: Bool) {
    guard let key = sessionKey, var receiver = memory else { return }
    let reference = MigrationReference.memoryEnvelope(bytes, key: TvmmMigrationFuzz.key)
    result.edge("memory-envelope:\(reference.reason)")
    let opened = openAuthenticatedMigrationMemoryFrame(key: key, bytes: bytes)
    switch (reference, opened) {
    case (.frame(let expected, let consumed), .success(let decoded)):
      result.require(fields(decoded.frame) == expected, "frame-differs")
      result.require(decoded.consumed == consumed, "consumed-differs")
      let exact = openExactAuthenticatedMigrationMemoryFrame(key: key, bytes: bytes)
      if consumed == bytes.count {
        if case .failure = exact { result.fail("sound-envelope-refused") }
      } else if case .success = exact {
        result.fail("trailing-bytes-accepted")
      }
    case (.frame, .failure): result.fail("sound-envelope-refused")
    case (_, .success): result.fail("forged-envelope-accepted")
    case (.short, .failure(let error)):
      if bytes.count >= 64 { result.require(error == .truncated, "prefix-not-truncated") }
    default: break
    }
    // The composed operation: nothing the reference does not open reaches
    // the receiver.
    guard case .frame(let expected, let consumed) = reference else {
      var calls = 0
      let answer = acceptAuthenticatedMigrationMemoryEnvelope(
        key: key, bytes: bytes, receiver: &receiver
      ) { _, _ in
        calls += 1
        return !refuse
      }
      memory = receiver
      if case .success = answer { result.fail("forged-envelope-accepted") }
      result.require(calls == 0, "write-for-refused-frame")
      checkMemory(moved: false)
      return
    }
    let admitted = memoryAdmits(expected)
    let writes = admitted && expected.kind == 1
    let accepts = admitted && !(writes && refuse)
    var calls = 0
    var sound = true
    let answer = acceptAuthenticatedMigrationMemoryEnvelope(
      key: key, bytes: bytes, receiver: &receiver
    ) { offset, payload in
      calls += 1
      if offset != expected.firstPage << UInt64(shift) || payload != expected.payload {
        sound = false
      }
      return !refuse
    }
    memory = receiver
    result.edge("memory-envelope:\(admitted):\(accepts)")
    result.require(calls <= 1, "write-twice")
    result.require(calls == (writes ? 1 : 0), writes ? "write-missing" : "write-for-refused-frame")
    result.require(sound, "write-differs")
    switch answer {
    case .success(let taken):
      result.require(accepts, "receiver-accepted-unsound")
      result.require(taken == consumed, "consumed-differs")
    case .failure: result.require(!accepts, "receiver-refused-sound")
    }
    if accepts {
      memoryNext += 1
      if expected.kind == 2 {
        memoryFinished = true
      } else {
        for index in 0..<Int(expected.pageCount)
        where !covered[Int(expected.firstPage) + index] {
          covered[Int(expected.firstPage) + index] = true
          coveredCount += 1
        }
        copied += UInt64(expected.payload.count)
      }
    }
    checkMemory(moved: accepts)
  }

  mutating func memoryBytes(_ bytes: [UInt8], _ operation: Operation) {
    switch operation.transport {
    case .envelope: memoryEnvelope(bytes, refuse: operation.has(TvmmMigrationFuzz.Flag.refuse))
    default:
      memoryWire(
        bytes, exact: operation.transport == .exact,
        refuse: operation.has(TvmmMigrationFuzz.Flag.refuse))
    }
  }

  // MARK: Stopped-state stream

  func content(_ f: StateFields) -> MigrationStateFrameContent? {
    switch f.kind {
    case 1: return f.index <= 0xffff ? .cpu(index: UInt16(f.index), payload: f.payload) : nil
    case 2: return f.index <= 0xffff ? .device(index: UInt16(f.index), payload: f.payload) : nil
    case 3: return .finish
    default: return nil
    }
  }

  func fields(_ frame: MigrationStateFrame) -> StateFields {
    var fields = StateFields()
    fields.epoch = frame.epoch
    fields.sequence = frame.sequence
    switch frame.content {
    case .cpu(let index, let payload):
      fields.kind = 1
      fields.index = UInt32(index)
      fields.payload = payload
    case .device(let index, let payload):
      fields.kind = 2
      fields.index = UInt32(index)
      fields.payload = payload
    case .finish: fields.kind = 3
    }
    return fields
  }

  mutating func stateFrame(_ operation: Operation, kind: UInt16) {
    var fields = StateFields()
    fields.kind = kind
    fields.epoch = operation.has(TvmmMigrationFuzz.Flag.otherEpoch) ? epoch &+ 1 : epoch
    fields.sequence = sequence(stateNext, operation)
    if kind != 3 {
      fields.index = UInt32(operation.a)
      let count = TvmmMigrationFuzz.stateLengths[Int(operation.b & 7)]
      guard spend(count) else { return }
      fields.payload = TvmmMigrationFuzz.statePayload(kind: kind, index: fields.index, count: count)
    }
    let refuse = operation.has(TvmmMigrationFuzz.Flag.refuse)
    switch operation.transport {
    case .values: stateValues(fields, refuse: refuse)
    case .exact, .stream:
      let sound = MigrationReference.write(fields)
      if let content = content(fields) {
        let encoded = encodeMigrationStateFrame(
          MigrationStateFrame(epoch: fields.epoch, sequence: fields.sequence, content: content))
        if MigrationReference.fault(fields, declaredBytes: UInt64(fields.payload.count)) == nil {
          result.require(encoded == sound, "encoding-differs")
        } else {
          result.require(encoded == nil, "unencodable-frame-encoded")
        }
      }
      stateWire(tampered(sound, operation), exact: operation.transport == .exact, refuse: refuse)
    case .envelope:
      let inner = MigrationReference.write(fields)
      stateEnvelope(
        tampered(sealed(inner, stream: 2, fields.epoch, fields.sequence, operation), operation),
        refuse: refuse)
    }
  }

  func stateAdmits(_ f: StateFields) -> Bool {
    guard !stateFinished, f.epoch == epoch, f.sequence == stateNext,
      MigrationReference.fault(f, declaredBytes: UInt64(f.payload.count)) == nil
    else { return false }
    switch f.kind {
    case 1: return Int(f.index) < cpus && !cpuDone[Int(f.index)]
    case 2:
      let bit = UInt64(1) << UInt64(f.index)
      return devices & bit != 0 && devicesDone & bit == 0
    default: return cpuCount == cpus && devicesDone == devices
    }
  }

  mutating func stateSettle(_ f: StateFields, accepts: Bool) {
    if accepts {
      stateNext += 1
      switch f.kind {
      case 1:
        cpuDone[Int(f.index)] = true
        cpuCount += 1
      case 2: devicesDone |= UInt64(1) << UInt64(f.index)
      default: stateFinished = true
      }
    }
    guard let receiver = state else { return }
    let same = receiver.nextSequence == stateNext && receiver.finished == stateFinished
      && receiver.acceptedCpus == cpuCount && receiver.acceptedDevices == devicesDone
    if !accepts { result.require(same, "refusal-moved-receiver") }
    result.require(receiver.nextSequence == stateNext, "position-differs")
    result.require(receiver.finished == stateFinished, "finished-differs")
    result.require(
      receiver.acceptedCpus == cpuCount && receiver.acceptedDevices == devicesDone,
      "accepted-objects-differ")
  }

  mutating func stateValues(_ f: StateFields, refuse: Bool) {
    guard let content = content(f), var receiver = state else {
      result.edge("state:unstatable")
      return
    }
    let admitted = stateAdmits(f)
    let accepts = admitted && !refuse
    var calls = 0
    var sound = true
    let accepted = receiver.accept(
      MigrationStateFrame(epoch: f.epoch, sequence: f.sequence, content: content)
    ) { applied in
      calls += 1
      if applied != content { sound = false }
      return !refuse
    }
    state = receiver
    result.edge("state:\(f.kind):\(admitted):\(accepts)")
    result.require(calls <= 1, "apply-twice")
    if admitted {
      result.require(calls >= 1, "apply-missing")
      result.require(sound, "apply-differs")
    } else {
      result.require(calls == 0, "apply-for-refused-frame")
    }
    if accepted && !accepts { result.fail("receiver-accepted-unsound") }
    if !accepted && accepts { result.fail("receiver-refused-sound") }
    stateSettle(f, accepts: accepts)
  }

  mutating func stateWire(_ bytes: [UInt8], exact: Bool, refuse: Bool) {
    let reference = MigrationReference.state(bytes)
    result.edge("state-wire:\(reference.reason)")
    var read: MigrationStateFrame?
    if exact {
      if case .success(let frame) = decodeExactMigrationStateFrame(bytes) { read = frame }
      if case .frame(_, let consumed) = reference {
        if consumed == bytes.count {
          result.require(read != nil, "sound-frame-refused")
        } else {
          result.require(read == nil, "trailing-bytes-accepted")
          result.edge("state-wire:trailing")
          read = nil
        }
      } else {
        result.require(read == nil, "malformed-frame-accepted")
      }
    } else {
      switch decodeMigrationStateFrame(bytes) {
      case .success(let decoded):
        read = decoded.frame
        if case .frame(_, let consumed) = reference {
          result.require(decoded.consumed == consumed, "consumed-differs")
        } else {
          result.fail("malformed-frame-accepted")
        }
      case .failure(let error):
        if case .frame = reference { result.fail("sound-frame-refused") }
        if reference == .refused("version") {
          result.require(error == .unsupportedVersion, "other-revision-not-named")
        }
        if reference == .short, bytes.count >= 36 {
          result.require(error == .truncated, "prefix-not-truncated")
        }
      }
    }
    guard case .frame(let expected, _) = reference, let read else { return }
    result.require(fields(read) == expected, "frame-differs")
    result.require(
      encodeMigrationStateFrame(read) == MigrationReference.write(expected), "encoding-differs")
    stateValues(expected, refuse: refuse)
  }

  mutating func stateEnvelope(_ bytes: [UInt8], refuse: Bool) {
    guard let key = sessionKey, var receiver = state else { return }
    let reference = MigrationReference.stateEnvelope(bytes, key: TvmmMigrationFuzz.key)
    result.edge("state-envelope:\(reference.reason)")
    let opened = openAuthenticatedMigrationStateFrame(key: key, bytes: bytes)
    switch (reference, opened) {
    case (.frame(let expected, let consumed), .success(let decoded)):
      result.require(fields(decoded.frame) == expected, "frame-differs")
      result.require(decoded.consumed == consumed, "consumed-differs")
      let exact = openExactAuthenticatedMigrationStateFrame(key: key, bytes: bytes)
      if consumed == bytes.count {
        if case .failure = exact { result.fail("sound-envelope-refused") }
      } else if case .success = exact {
        result.fail("trailing-bytes-accepted")
      }
    case (.frame, .failure): result.fail("sound-envelope-refused")
    case (_, .success): result.fail("forged-envelope-accepted")
    case (.short, .failure(let error)):
      if bytes.count >= 64 { result.require(error == .truncated, "prefix-not-truncated") }
    default: break
    }
    var expected: StateFields?
    var consumed = 0
    if case .frame(let frame, let taken) = reference {
      expected = frame
      consumed = taken
    }
    let admitted = expected.map { stateAdmits($0) } ?? false
    let accepts = admitted && !refuse
    var calls = 0
    var sound = true
    let wanted = expected.flatMap { content($0) }
    let answer = acceptAuthenticatedMigrationStateEnvelope(
      key: key, bytes: bytes, receiver: &receiver
    ) { applied in
      calls += 1
      if applied != wanted { sound = false }
      return !refuse
    }
    state = receiver
    result.edge("state-envelope:\(admitted):\(accepts)")
    result.require(calls <= 1, "apply-twice")
    result.require(calls == (admitted ? 1 : 0), admitted ? "apply-missing" : "apply-for-refused-frame")
    result.require(sound, "apply-differs")
    switch answer {
    case .success(let taken):
      if expected == nil { result.fail("forged-envelope-accepted") }
      result.require(accepts, "receiver-accepted-unsound")
      result.require(taken == consumed, "consumed-differs")
    case .failure: result.require(!accepts, "receiver-refused-sound")
    }
    if let expected {
      stateSettle(expected, accepts: accepts)
    } else {
      stateSettle(StateFields(), accepts: false)
    }
  }

  mutating func stateBytes(_ bytes: [UInt8], _ operation: Operation) {
    switch operation.transport {
    case .envelope: stateEnvelope(bytes, refuse: operation.has(TvmmMigrationFuzz.Flag.refuse))
    default:
      stateWire(
        bytes, exact: operation.transport == .exact,
        refuse: operation.has(TvmmMigrationFuzz.Flag.refuse))
    }
  }

  /// Arbitrary bytes as an envelope of either stream, and the package's
  /// sealing against the reference's.
  mutating func envelopeBytes(_ bytes: [UInt8], _ operation: Operation) {
    guard let key = sessionKey else { return }
    if operation.b & 1 == 0 {
      memoryEnvelope(bytes, refuse: operation.has(TvmmMigrationFuzz.Flag.refuse))
    } else {
      stateEnvelope(bytes, refuse: operation.has(TvmmMigrationFuzz.Flag.refuse))
    }
    // Any payload up to the limit may be sealed; the bytes are the layout's.
    let sequence = sequence(memoryNext, operation)
    let stream: MigrationAuthenticatedStream = operation.b & 1 == 0 ? .memory : .stoppedState
    let direction: MigrationAuthenticationDirection =
      operation.b & 2 == 0 ? .sourceToDestination : .destinationToSource
    let made = MigrationAuthentication.seal(
      key: key, stream: stream, direction: direction, epoch: epoch, sequence: sequence,
      payload: bytes)
    if sequence == .max {
      result.require(made == nil, "unsealable-envelope-sealed")
      return
    }
    let wanted = MigrationReference.seal(
      MigrationReference.Envelope(
        stream: stream.rawValue, direction: direction.rawValue, epoch: epoch, sequence: sequence,
        payload: bytes), key: TvmmMigrationFuzz.key)
    result.require(made == wanted, "seal-differs")
    result.edge("seal:\(stream.rawValue):\(direction.rawValue)")
    guard let made else { return }
    // What was sealed opens, for its stream and direction and no other.
    for other in [MigrationAuthenticatedStream.memory, .stoppedState] {
      for way in [MigrationAuthenticationDirection.sourceToDestination, .destinationToSource] {
        let opened = MigrationAuthentication.openExact(
          key: key, stream: other, direction: way, bytes: made)
        if other == stream && way == direction {
          if case .success(let inside) = opened {
            result.require(
              inside.payload == bytes && inside.epoch == epoch && inside.sequence == sequence,
              "frame-differs")
          } else {
            result.fail("sound-envelope-refused")
          }
        } else if case .success = opened {
          result.fail("forged-envelope-accepted")
        }
      }
    }
  }

  // MARK: The source

  /// The dirty bitmap an operation stands for, sound or not.
  func bitmap(_ pattern: UInt16) -> [UInt64] {
    var words = [UInt64](repeating: 0, count: (pages + 63) / 64)
    func set(_ page: Int) { words[page / 64] |= UInt64(1) << UInt64(page % 64) }
    let detail = Int(pattern >> 3)
    switch pattern & 7 {
    case 0: for page in 0..<pages { set(page) }
    case 1: break
    case 2: for page in stride(from: 0, to: pages, by: 2) { set(page) }
    case 3: for page in 0..<pages where detail >> (page % 13) & 1 != 0 { set(page) }
    case 4: set(pages - 1)
    case 5: for page in 0..<pages where page != detail % pages { set(page) }
    case 6:
      for page in 0..<pages { set(page) }
      if pages % 64 != 0 { set(pages) } else { words.append(1) }
    default:
      for page in 0..<pages { set(page) }
      words.removeLast()
    }
    return words
  }

  mutating func emitMemory(_ operation: Operation, dirty: Bool) {
    guard let key = sessionKey else { return }
    let words = dirty ? bitmap(operation.a) : []
    let runs: [(first: UInt64, count: UInt32)]?
    if dirty {
      runs = MigrationReference.runs(
        words: words, firstPage: 0, pageCount: UInt64(pages), shift: shift)
    } else {
      var whole: [(first: UInt64, count: UInt32)] = []
      var at = 0
      while at < pages {
        let count = min(mostPages, pages - at)
        whole.append((UInt64(at), UInt32(count)))
        at += count
      }
      runs = whole
    }
    let total = (runs ?? []).reduce(0) { $0 + Int($1.count) } * pageSize
    guard spend(total) else { return }
    generation &+= 1
    let round = generation
    let failRead = Int(operation.b & 0xff)
    let failEmit = Int(operation.b >> 8)
    let wrongSize = operation.has(TvmmMigrationFuzz.Flag.wrongSize)
    let first = sequence(memoryNext, operation)
    let size = pageSize
    var dirtyPages = [Bool](repeating: !dirty, count: pages)
    for run in runs ?? [] where dirty {
      for index in 0..<Int(run.count) { dirtyPages[Int(run.first) + index] = true }
    }

    // What the source must emit: the runs in order, up to the first run a
    // read fails in or the frame the transport refuses.
    var wanted: [MemoryFields] = []
    var complete = runs != nil && first != .max
    if complete, let runs {
      var reads = 0
      var position = first
      for run in runs {
        if failRead != 0, reads + Int(run.count) >= failRead {
          complete = false
          break
        }
        reads += Int(run.count)
        var fields = MemoryFields()
        fields.epoch = epoch
        fields.sequence = position
        fields.shift = shift
        fields.firstPage = run.first
        fields.pageCount = run.count
        for index in 0..<UInt64(run.count) {
          fields.payload += TvmmMigrationFuzz.page(run.first + index, generation: round, size: size)
        }
        // No frame can be sent at the end of the sequence space.
        if MigrationReference.fault(fields, declaredBytes: UInt64(fields.payload.count)) != nil {
          complete = false
          break
        }
        wanted.append(fields)
        if failEmit != 0, wanted.count == failEmit {
          wanted.removeLast()
          complete = false
          break
        }
        position &+= 1
      }
    }

    var reads = 0
    var outside = false
    var emitted: [(MigrationFrame, [UInt8])] = []
    var refused = false
    var afterRefusal = false
    let read: (UInt64) -> [UInt8]? = { page in
      reads += 1
      if page >= UInt64(dirtyPages.count) || !dirtyPages[Int(page)] { outside = true }
      if failRead != 0, reads == failRead {
        return wrongSize ? [UInt8](repeating: 0, count: size - 1) : nil
      }
      return TvmmMigrationFuzz.page(page, generation: round, size: size)
    }
    let emit: (MigrationFrame, [UInt8]) -> Bool = { frame, bytes in
      if refused { afterRefusal = true }
      if failEmit != 0, emitted.count + 1 == failEmit {
        refused = true
        return false
      }
      emitted.append((frame, bytes))
      return true
    }
    let sealedFrames = operation.transport == .envelope
    let done: Bool
    switch (dirty, sealedFrames) {
    case (true, false):
      done = emitMigrationDirtyFrames(
        epoch: epoch, firstSequence: first, words: words, firstPage: 0,
        pageCount: UInt64(pages), pageShift: shift, read: read, emit: emit)
    case (true, true):
      done = emitAuthenticatedMigrationDirtyFrames(
        epoch: epoch, firstSequence: first, words: words, firstPage: 0,
        pageCount: UInt64(pages), pageShift: shift, key: key, read: read, emit: emit)
    case (false, false):
      done = emitMigrationMemoryFrames(
        epoch: epoch, firstSequence: first, firstPage: 0, pageCount: UInt64(pages),
        pageShift: shift, read: read, emit: emit)
    case (false, true):
      done = emitAuthenticatedMigrationMemoryFrames(
        epoch: epoch, firstSequence: first, firstPage: 0, pageCount: UInt64(pages),
        pageShift: shift, key: key, read: read, emit: emit)
    }
    result.edge(
      "source:\(dirty ? "dirty" : "whole"):\(runs == nil ? "unsound" : "sound"):\(complete):\(min(wanted.count, 3))")
    if runs == nil {
      result.require(!done && emitted.isEmpty && reads == 0, "bitmap-accepted-unsound")
      return
    }
    result.require(done == complete, "emit-result-differs")
    result.require(!outside, "read-outside-dirty-pages")
    result.require(!afterRefusal, "emitted-after-refusal")
    result.require(emitted.map { fields($0.0) } == wanted, "emitted-frames-differ")
    for (index, sent) in emitted.enumerated() where index < wanted.count {
      let inner = MigrationReference.write(wanted[index])
      let bytes = sealedFrames
        ? MigrationReference.seal(
          MigrationReference.Envelope(
            stream: 1, direction: 1, epoch: epoch, sequence: wanted[index].sequence,
            payload: inner), key: TvmmMigrationFuzz.key) : inner
      result.require(sent.1 == bytes, "emitted-bytes-differ")
    }
    // The destination takes what the source sent.
    let refuse = operation.has(TvmmMigrationFuzz.Flag.refuse)
    for sent in emitted {
      if sealedFrames {
        memoryEnvelope(tampered(sent.1, operation), refuse: refuse)
      } else {
        memoryWire(tampered(sent.1, operation), exact: true, refuse: refuse)
      }
    }
  }

  mutating func emitState(_ operation: Operation) {
    // Small states, but as many frames as the machine has CPUs and devices:
    // they count against what one execution may build.
    guard let key = sessionKey, spend(cpus * 2048) else { return }
    let failCpu = Int(operation.b & 0xff)
    let failDevice = Int(operation.b >> 8 & 0x7f)
    let empty = operation.has(TvmmMigrationFuzz.Flag.wrongSize)
    let failEmit = Int(operation.a & 0x3ff)
    let first = sequence(stateNext, operation)
    var wanted: [StateFields] = []
    var complete = first != .max
    if complete {
      var position = first
      func next(_ kind: UInt16, _ index: Int) -> Bool {
        var fields = StateFields()
        fields.kind = kind
        fields.epoch = epoch
        fields.sequence = position
        fields.index = UInt32(index)
        if kind != 3 {
          fields.payload = TvmmMigrationFuzz.statePayload(
            kind: kind, index: UInt32(index), count: 24 + index % 9)
        }
        guard MigrationReference.fault(fields, declaredBytes: UInt64(fields.payload.count)) == nil
        else { return false }
        if failEmit != 0, wanted.count + 1 == failEmit { return false }
        wanted.append(fields)
        position &+= 1
        return true
      }
      build: do {
        for cpu in 0..<cpus {
          if failCpu != 0, cpu + 1 == failCpu { complete = false; break build }
          guard next(1, cpu) else { complete = false; break build }
        }
        var ordinal = 0
        for device in 0..<64 where devices >> UInt64(device) & 1 != 0 {
          ordinal += 1
          if failDevice != 0, ordinal == failDevice { complete = false; break build }
          guard next(2, device) else { complete = false; break build }
        }
        if !next(3, 0) { complete = false }
      }
    }
    var emitted: [(MigrationStateFrame, [UInt8])] = []
    var refused = false
    var afterRefusal = false
    var devicesAsked = 0
    let cpuState: (Int) -> [UInt8]? = { cpu in
      if failCpu != 0, cpu + 1 == failCpu { return empty ? [] : nil }
      return TvmmMigrationFuzz.statePayload(kind: 1, index: UInt32(cpu), count: 24 + cpu % 9)
    }
    let deviceState: (Int) -> [UInt8]? = { device in
      devicesAsked += 1
      if failDevice != 0, devicesAsked == failDevice { return nil }
      return TvmmMigrationFuzz.statePayload(kind: 2, index: UInt32(device), count: 24 + device % 9)
    }
    let emit: (MigrationStateFrame, [UInt8]) -> Bool = { frame, bytes in
      if refused { afterRefusal = true }
      if failEmit != 0, emitted.count + 1 == failEmit {
        refused = true
        return false
      }
      emitted.append((frame, bytes))
      return true
    }
    let sealedFrames = operation.transport == .envelope
    let done = sealedFrames
      ? emitAuthenticatedMigrationStateFrames(
        epoch: epoch, firstSequence: first, cpuCount: cpus, requiredDevices: devices, key: key,
        cpuState: cpuState, deviceState: deviceState, emit: emit)
      : emitMigrationStateFrames(
        epoch: epoch, firstSequence: first, cpuCount: cpus, requiredDevices: devices,
        cpuState: cpuState, deviceState: deviceState, emit: emit)
    result.edge("source:state:\(complete):\(min(wanted.count, 3))")
    result.require(done == complete, "emit-result-differs")
    result.require(!afterRefusal, "emitted-after-refusal")
    result.require(emitted.map { fields($0.0) } == wanted, "emitted-frames-differ")
    for (index, sent) in emitted.enumerated() where index < wanted.count {
      let inner = MigrationReference.write(wanted[index])
      let bytes = sealedFrames
        ? MigrationReference.seal(
          MigrationReference.Envelope(
            stream: 2, direction: 1, epoch: epoch, sequence: wanted[index].sequence,
            payload: inner), key: TvmmMigrationFuzz.key) : inner
      result.require(sent.1 == bytes, "emitted-bytes-differ")
    }
    let refuse = operation.has(TvmmMigrationFuzz.Flag.refuse)
    for sent in emitted {
      if sealedFrames {
        stateEnvelope(tampered(sent.1, operation), refuse: refuse)
      } else {
        stateWire(tampered(sent.1, operation), exact: true, refuse: refuse)
      }
    }
  }

  /// Arbitrary words as the dirty bitmap of arbitrary memory.
  mutating func bitmap(_ bytes: [UInt8], _ operation: Operation) {
    var words: [UInt64] = []
    var at = 0
    while at + 8 <= bytes.count {
      words.append(MigrationReference.word(bytes, at, 8))
      at += 8
    }
    let count = UInt64(operation.b)
    let first: UInt64 = operation.has(TvmmMigrationFuzz.Flag.otherEpoch)
      ? UInt64.max - UInt64(operation.place) : UInt64(operation.place)
    let pageShift: UInt8 = operation.has(TvmmMigrationFuzz.Flag.otherShift) ? shift ^ 2 : shift
    let wanted = MigrationReference.runs(
      words: words, firstPage: first, pageCount: count, shift: pageShift)
    let made = migrationDirtyRuns(
      words: words, firstPage: first, pageCount: count, pageShift: pageShift)
    result.edge("bitmap:\(wanted == nil ? "unsound" : "runs:\(min(wanted?.count ?? 0, 3))")")
    guard let wanted else {
      result.require(made == nil, "bitmap-accepted-unsound")
      return
    }
    guard let made else {
      result.fail("sound-bitmap-refused")
      return
    }
    result.require(
      made.count == wanted.count
        && !zip(made, wanted).contains { $0.firstPage != $1.first || $0.pageCount != $1.count },
      "runs-differ")
  }

  /// At the end the receivers stand where the model does.
  mutating func close() {
    checkMemory(moved: true)
    stateSettle(StateFields(), accepts: false)
    result.edge("end:memory:\(memoryFinished):state:\(stateFinished)")
  }
}
