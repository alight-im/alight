import FuzzCore
import HIDInput
import Synchronization
import TarwinDeviceKit
import TarwinIPC

/// An Input ring the harness owns, with the consumer's end and reassembler.
final class InputRingBox {
  let raw: UnsafeMutableRawPointer
  let cells: UnsafeMutableBufferPointer<Atomic<UInt32>>
  let count: UInt32 = 64
  let stride: Int
  var consumer: RingEndpoint
  var reader: InputReportReader
  var popped = 0

  init(stride: Int) {
    self.stride = stride
    let bytes = Int(RingFormat.records) + 2 * Int(count) * stride
    raw = .allocate(byteCount: bytes, alignment: 4096)
    cells = .init(
      start: raw.bindMemory(to: Atomic<UInt32>.self, capacity: bytes / 4), count: bytes / 4)
    for index in cells.indices { cells.initializeElement(at: index, to: Atomic(0)) }
    cells[0].store(RingFormat.magic, ordering: .relaxed)
    cells[1].store(UInt32(RingFormat.version), ordering: .relaxed)
    cells[2].store(count, ordering: .relaxed)
    cells[3].store(UInt32(stride), ordering: .relaxed)
    consumer = RingEndpoint(
      fresh: UnsafeBufferPointer(cells), completion: false, producer: false)!
    reader = InputReportReader(stride: stride)
  }
  deinit {
    cells.deinitialize()
    raw.deallocate()
  }
  func writer(device: UInt16) -> InputReportWriter {
    InputReportWriter(
      ring: RingEndpoint(fresh: UnsafeBufferPointer(cells), completion: false, producer: true)!,
      count: count, stride: stride, device: device)
  }
  /// Takes up to `limit` records off the ring and returns the reports they
  /// complete. `sound` is false when the ring refused its consumer.
  func drain(limit: Int = .max) -> (events: [InputEvent], sound: Bool) {
    var events: [InputEvent] = []
    var record = RingRecord()
    var taken = 0
    while taken < limit {
      switch consumer.pop(into: &record) {
      case .transferred:
        taken += 1
        popped += 1
        if let event = reader.accept(record) { events.append(event) }
      case .wait: return (events, true)
      default: return (events, false)
      }
    }
    return (events, true)
  }
}

/// What a hostile device answers on its control path.
final class HidLog {
  enum Call {
    case descriptor
    case get(HIDReportKind, UInt8, Int, [UInt8]?)
    case set(HIDReportKind, UInt8, [UInt8], Bool)
    case idle
    case reportProtocol
  }
  var calls: [Call] = []
  var removed = false
}

struct HostileHID: HIDTransport {
  let vendor: UInt16 = 0x1209
  let product: UInt16 = 0x0001
  var reportDescriptorLength: Int
  var descriptor: [UInt8]
  var descriptorFails = false
  var usesIDs = false
  /// One byte per call, used in turn and then again from the start.
  var answers: [UInt8]
  var next = 0
  let log: HidLog

  private mutating func answer() -> UInt8 {
    guard !answers.isEmpty else { return 0 }
    defer { next += 1 }
    return answers[next % answers.count]
  }
  private func failure<T>(_ answer: UInt8) -> Result<T, DriverError>? {
    switch answer & 7 {
    case 4: return .failure(.unsupported("stalled"))
    case 5:
      log.removed = true
      return .failure(.deviceRemoved)
    case 7: return .failure(.hardware(UInt32(answer), "transfer error"))
    default: return nil
    }
  }

  mutating func readReportDescriptor() -> Result<[UInt8], DriverError> {
    log.calls.append(.descriptor)
    return descriptorFails ? .failure(.deviceNotResponding) : .success(descriptor)
  }
  mutating func getReport(_ kind: HIDReportKind, reportID: UInt8, length: Int)
    -> Result<[UInt8], DriverError>
  {
    let a = answer()
    if let failed: Result<[UInt8], DriverError> = failure(a) {
      log.calls.append(.get(kind, reportID, length, nil))
      return failed
    }
    var bytes = (0..<max(0, length)).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ Int(a) &* 11) }
    if usesIDs, !bytes.isEmpty { bytes[0] = reportID }
    if a & 7 == 6 {
      // A report that is not the one asked for.
      switch a >> 3 & 3 {
      case 0: bytes = []
      case 1: bytes.removeLast(min(1, bytes.count))
      case 2: if usesIDs, !bytes.isEmpty { bytes[0] = reportID &+ 1 }
      default: bytes = [UInt8](repeating: 0xff, count: length &+ 1)
      }
    } else if a & 0x80 != 0 {
      bytes += [0xaa, 0x55]
    }
    log.calls.append(.get(kind, reportID, length, bytes))
    return .success(bytes)
  }
  mutating func setReport(_ kind: HIDReportKind, reportID: UInt8, _ bytes: [UInt8])
    -> Result<Void, DriverError>
  {
    let a = answer()
    let failed: Result<Void, DriverError>? = failure(a)
    log.calls.append(.set(kind, reportID, bytes, failed == nil))
    return failed ?? .success(())
  }
  mutating func setIdleIndefinite() -> Result<Void, DriverError> {
    log.calls.append(.idle)
    return failure(answer()) ?? .success(())
  }
  mutating func selectReportProtocol() -> Result<Void, DriverError> {
    log.calls.append(.reportProtocol)
    return failure(answer()) ?? .success(())
  }
}

/// Malformed-input harness for the path an input report takes from a device
/// to the input service (Tarwin sections 25.2 and 30).
///
/// Byte 0 picks the surface:
///
///   0  ring records written by a hostile driver process, fed to the
///      reassembler and judged against the harness's own reassembly
///   1  an honest writer on a real ring whose consumer falls behind
///   2  the bus-independent HID driver over a device that answers its
///      control requests with other reports, errors and removal
public enum InputRingFuzz: FuzzTarget {
  public static let name = "input-ring"
  public static let surface = "input-ring-and-hid-device"
  public static let maximumInputBytes = 512
  public static let failureVocabulary = [
    "event-not-from-a-whole-run", "event-bytes-differ", "event-fields-differ",
    "whole-run-not-delivered", "loss-mark-differs", "honest-ring-failed",
    "report-dropped-with-room", "stream-events-differ", "stream-loss-mark-differs",
    "stream-sequence-repeats", "sound-device-refused", "device-published-unread-descriptor",
    "device-descriptor-differs", "device-touched-before-descriptor", "mode-read-undeclared",
    "mode-write-undeclared-or-wrong-size", "mode-write-changed-other-control",
    "device-calls-unbounded", "native-mode-claimed-unset", "mode-written-to-other-device",
    "malformed-report-delivered", "sound-report-refused", "delivered-report-differs",
    "refused-report-on-ring", "declared-report-not-sent", "undeclared-report-sent",
    "undeclared-report-read", "read-length-differs", "read-returned-other-report",
  ]

  public static func seeds() -> [[UInt8]] { InputRingSeeds.seeds() }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var reader = FuzzBytes(input)
    switch reader.u8() % 3 {
    case 0: return records(&reader)
    case 1: return stream(&reader)
    default: return device(&reader)
    }
  }

  // MARK: Hostile records

  private struct Run {
    var sequence: UInt32
    var timestamp: UInt64
    var kind: UInt8
    var length: Int
    var bytes: [UInt8] = []
    var marked: Bool
    var followsLoss: Bool
    /// Every record so far also met the rules only this reader has.
    var clean: Bool
  }

  static func records(_ reader: inout FuzzBytes) -> FuzzEvaluation {
    var result = FuzzEvaluation(outcome: "records")
    result.edge("outcome:records")
    let plan = reader.u8()
    let stride = plan & 1 == 0 ? 64 : 128
    let payload = stride - 20
    var assembler = InputReportReader(stride: stride, deviceLimit: 256)
    var runs: [UInt16: Run] = [:]
    var steps = 0
    while !reader.exhausted, steps < 48 {
      steps += 1
      let shape = reader.u8()
      let device = UInt16(reader.u8() & 3)
      var flags = UInt32(shape & 3) << 24 | UInt32(reader.u8() % 4) << 16
      var sequence = UInt32(reader.u8())
      var length = Int(reader.u8()) * (plan & 2 == 0 ? 1 : 3)
      var offset = Int(reader.u8())
      var timestamp = UInt64(reader.u8()) << 33 | 7
      if shape & 0x80 != 0, let open = runs[device] {
        // Continue the open run as its writer would.
        sequence = open.sequence
        length = open.length
        offset = open.bytes.count
        timestamp = open.timestamp
        flags = UInt32(open.kind) << 16 | (open.marked ? 1 << 26 : 0)
        if offset + payload >= length { flags |= 1 << 25 }
      } else if shape & 0x40 != 0 {
        // Start a run as a writer would.
        offset = 0
        flags = flags & 0x3_0000 | 1 << 24 | (length <= payload ? 1 << 25 : 0)
        if flags >> 16 & 0xff > 2 { flags &= ~UInt32(0x3_0000) }
      }
      if shape & 0x04 != 0 { flags |= 1 << 26 }
      if shape & 0x38 == 0x38 { flags |= UInt32(shape) << 27 }
      var record = RingRecord()
      record.words[0] = UInt32(truncatingIfNeeded: timestamp)
      record.words[1] = UInt32(truncatingIfNeeded: timestamp >> 32)
      record.words[2] = sequence
      record.words[3] = flags | UInt32(length & 0xffff)
      record.words[4] = UInt32(offset & 0xffff) | UInt32(device) << 16
      let fill = reader.u8()
      var carried: [UInt8] = []
      for position in 0..<payload {
        let byte = fill &+ UInt8(truncatingIfNeeded: position &* 13)
        carried.append(byte)
        record.words[5 + position / 4] |= UInt32(byte) << UInt32(8 * (position % 4))
      }

      // The harness's reassembly, from the record layout alone.
      let kind = UInt8(truncatingIfNeeded: flags >> 16)
      let first = flags & 1 << 24 != 0
      let last = flags & 1 << 25 != 0
      let marked = flags & 1 << 26 != 0
      let take = min(payload, max(0, length - offset))
      var whole: Run?
      var current: Run?
      if kind > 2 || offset > length {
        runs[device] = nil
      } else {
        if first {
          if offset == 0 {
            current = Run(
              sequence: sequence, timestamp: timestamp, kind: kind, length: length,
              marked: marked, followsLoss: marked || runs[device] != nil, clean: true)
          }
        } else if let open = runs[device], open.sequence == sequence, open.kind == kind,
          open.length == length, open.timestamp == timestamp, open.bytes.count == offset
        {
          current = open
          if open.marked != marked { current!.clean = false }
        }
        if var run = current {
          run.bytes += carried[0..<take]
          if flags >> 27 != 0 || last != (offset + take == length) { run.clean = false }
          if offset + take == length {
            whole = run
            runs[device] = nil
          } else {
            // A fragment marked last before the report is whole ends the run
            // for any reader: nothing may be completed from it.
            runs[device] = last ? nil : run
          }
        } else {
          runs[device] = nil
        }
      }

      let event = assembler.accept(record)
      if let event {
        guard let whole else {
          result.fail("event-not-from-a-whole-run")
          continue
        }
        result.require(event.report == whole.bytes, "event-bytes-differ")
        result.require(
          event.device == device && event.kind.rawValue == whole.kind
            && event.sequence == whole.sequence && event.timestampNanoseconds == whole.timestamp,
          "event-fields-differ")
        if whole.clean {
          result.require(event.followsLoss == whole.followsLoss, "loss-mark-differs")
        }
        result.edge("event:\(min(whole.bytes.count / max(1, payload), 3)):loss:\(event.followsLoss)")
      } else if let whole, whole.clean {
        result.fail("whole-run-not-delivered")
      } else {
        result.edge(whole != nil ? "discarded:unclean" : current != nil ? "held" : "discarded")
      }
      // A run the reader discarded for a rule of its own is gone for the
      // model too, so that later claims start from the same state.
      if let open = runs[device], !open.clean { runs[device] = nil }
    }
    return result
  }

  // MARK: Honest stream

  static func stream(_ reader: inout FuzzBytes) -> FuzzEvaluation {
    var result = FuzzEvaluation(outcome: "stream")
    result.edge("outcome:stream")
    let plan = reader.u8()
    let box = InputRingBox(stride: plan & 1 == 0 ? 64 : 128)
    let payload = box.stride - 20
    let device = UInt16(plan) << 4 | 9
    var writer = box.writer(device: device)
    struct Sent {
      var bytes: [UInt8]
      var kind: HIDReportKind
      var timestamp: UInt64
      var followsLoss: Bool
    }
    var sent: [Sent] = []
    var got: [InputEvent] = []
    var lossPending = false
    var emptied = true
    var clock: UInt64 = 1 << 40
    var steps = 0
    func take(_ limit: Int) {
      let drained = box.drain(limit: limit)
      got += drained.events
      if !drained.sound { result.fail("honest-ring-failed") }
    }
    while !reader.exhausted, steps < 40 {
      steps += 1
      let op = reader.u8()
      if op & 3 == 0 {
        let limit = op & 4 != 0 ? Int.max : Int(op >> 3)
        take(limit)
        emptied = limit == .max
        continue
      }
      let kind = HIDReportKind(rawValue: op >> 2 % 3)!
      let size = Int(reader.u8())
      let length = op & 0x80 != 0 ? size * 40 : op & 0x40 != 0 ? size * 300 : size
      let fill = reader.u8()
      let bytes = (0..<length).map { fill &+ UInt8(truncatingIfNeeded: $0 &* 7) }
      clock += UInt64(op) + 1
      let needed = max(1, (length + payload - 1) / payload)
      switch writer.deliver(bytes, kind: kind, timestampNanoseconds: clock) {
      case .delivered:
        sent.append(Sent(bytes: bytes, kind: kind, timestamp: clock, followsLoss: lossPending))
        lossPending = false
        result.edge("delivered:\(min(needed, 4))")
      case .dropped:
        result.require(!(emptied && needed <= 32 && length <= 0xffff), "report-dropped-with-room")
        lossPending = true
        result.edge("dropped:\(length > 0xffff ? "size" : needed > 64 ? "ring" : "room")")
      case .failed:
        result.fail("honest-ring-failed")
      }
      emptied = false
    }
    take(.max)
    guard got.count == sent.count else {
      result.fail("stream-events-differ")
      return result
    }
    var previous: UInt32?
    for (event, report) in zip(got, sent) {
      result.require(
        event.report == report.bytes && event.kind == report.kind && event.device == device
          && event.timestampNanoseconds == report.timestamp, "stream-events-differ")
      result.require(event.followsLoss == report.followsLoss, "stream-loss-mark-differs")
      result.require(previous.map { event.sequence &- $0 >= 1 && event.sequence != $0 } ?? true,
        "stream-sequence-repeats")
      previous = event.sequence
    }
    result.edge("events:\(min(got.count, 4))")
    return result
  }

  // MARK: Hostile device

  /// The bits of a feature report body the driver owns: the controls that
  /// select how a touchpad or touch screen reports.
  static func ownedBits(_ d: HIDReportDescriptor, reportID: UInt8, bytes: Int) -> [UInt8] {
    var mask = [UInt8](repeating: 0, count: bytes)
    let owned: Set<UInt32> = [0x000d_0052, 0x000d_0057, 0x000d_0058]
    for field in d.fields
    where field.kind == .feature && field.reportID == reportID && !field.isArray
      && !field.flags.contains(.constant)
    {
      for element in 0..<field.count {
        guard let usage = field.usage(ofElement: element), owned.contains(usage.rawValue) else {
          continue
        }
        for bit in 0..<field.bitSize {
          let position = field.bitOffset + element * field.bitSize + bit
          if position / 8 < bytes { mask[position / 8] |= 1 << UInt8(position % 8) }
        }
      }
    }
    return mask
  }

  /// Judges the control requests a mode selection made, from `start` on.
  static func judgeModeCalls(
    _ log: HidLog, from start: Int, _ d: HIDReportDescriptor, _ result: inout FuzzEvaluation
  ) -> (wroteMode: Bool, writes: Int) {
    let skip = d.usesReportIDs ? 1 : 0
    var current: [UInt8: [UInt8]] = [:]
    var wroteMode = false
    var writes = 0
    for call in log.calls[start...] {
      switch call {
      case .get(let kind, let id, let length, let answer):
        guard kind == .feature,
          let shape = d.reports.first(where: { $0.kind == .feature && $0.reportID == id }),
          length == shape.byteLength + skip
        else {
          result.fail("mode-read-undeclared")
          continue
        }
        current[id] = nil
        if let answer, case .success(let own) = HidFuzz.judge(answer, .feature, d), own.id == id {
          current[id] = own.body
        }
      case .set(let kind, let id, let bytes, let accepted):
        writes += 1
        guard kind == .feature,
          let shape = d.reports.first(where: { $0.kind == .feature && $0.reportID == id }),
          bytes.count == shape.byteLength + skip, skip == 0 || bytes[0] == id
        else {
          result.fail("mode-write-undeclared-or-wrong-size")
          continue
        }
        let body = Array(bytes[skip...])
        let base = current[id] ?? [UInt8](repeating: 0, count: body.count)
        let mask = ownedBits(d, reportID: id, bytes: body.count)
        result.require(
          body.indices.allSatisfy { (body[$0] ^ base[$0]) & ~mask[$0] == 0 },
          "mode-write-changed-other-control")
        result.edge("mode-write:\(current[id] != nil ? "modified" : "fresh"):\(accepted)")
        // The first Input Mode control of the report, read with the
        // harness's own bits.
        let wanted: UInt64 = d.kinds.contains(.touchpad) ? 3 : 2
        search: for field in d.fields
        where field.kind == .feature && field.reportID == id && !field.isArray
          && !field.flags.contains(.constant)
        {
          for element in 0..<field.count
          where field.usage(ofElement: element)?.rawValue == 0x000d_0052 {
            let raw = HidModel.bits(
              body, at: field.bitOffset + element * field.bitSize, count: field.bitSize)
            let mask: UInt64 = field.bitSize >= 64 ? ~0 : (1 << UInt64(field.bitSize)) - 1
            if accepted, raw == wanted & mask { wroteMode = true }
            break search
          }
        }
      default: break
      }
    }
    return (wroteMode, writes)
  }

  static func device(_ reader: inout FuzzBytes) -> FuzzEvaluation {
    var result = FuzzEvaluation(outcome: "device")
    result.edge("outcome:device")
    let plan = reader.u8()
    var bytes: [UInt8]
    switch plan & 7 {
    case 0: bytes = HidSeeds.touchpad
    case 1: bytes = HidSeeds.touchScreen
    case 2: bytes = HidSeeds.keyboard
    case 3: bytes = HidSeeds.mouse
    case 4, 5: bytes = HidWriter.generated(&reader)
    default: bytes = reader.take(Int(reader.u8()))
    }
    if plan & 0x80 != 0, !bytes.isEmpty {
      let at = Int(reader.u8()) % bytes.count
      bytes[at] ^= reader.u8()
    }
    let answers = reader.take(6)
    let log = HidLog()
    var transport = HostileHID(
      reportDescriptorLength: bytes.count, descriptor: bytes, answers: answers, log: log)
    switch plan >> 3 & 7 {
    case 5: transport.reportDescriptorLength += 1
    case 6: transport.descriptor = Array(bytes.dropLast())
    case 7: transport.descriptorFails = true
    default: break
    }
    let parsed = try? HIDReportDescriptor(bytes: bytes)
    transport.usesIDs = parsed?.usesReportIDs ?? false
    let readable =
      transport.reportDescriptorLength >= 1
      && transport.reportDescriptorLength <= HIDLimits.descriptorBytes
      && !transport.descriptorFails && transport.descriptor.count == transport.reportDescriptorLength
      && transport.descriptor == bytes
    let box = InputRingBox(stride: plan & 0x40 == 0 ? 64 : 128)
    let payload = box.stride - 20
    var device: HIDInputDevice<HostileHID>
    do {
      device = try HIDInputDevice(transport: transport, writer: box.writer(device: 3))
    } catch {
      result.edge("refused:\(readable):\(parsed != nil):\(log.removed)")
      result.require(!(readable && parsed != nil) || log.removed, "sound-device-refused")
      if !(readable && parsed != nil) {
        result.require(
          log.calls.allSatisfy {
            if case .descriptor = $0 { return true }
            return false
          }, "device-touched-before-descriptor")
      }
      return result
    }
    guard readable, let d = parsed else {
      result.fail("device-published-unread-descriptor")
      return result
    }
    result.require(device.descriptor == d && device.descriptorBytes == bytes, "device-descriptor-differs")
    let features = d.reports.filter { $0.kind == .feature }.count
    let native = d.kinds.contains(.touchpad) || d.kinds.contains(.touchScreen)
    func judgeMode(from start: Int, _ mode: HIDNativeMode, _ result: inout FuzzEvaluation) {
      let made = judgeModeCalls(log, from: start, d, &result)
      result.require(log.calls.count - start <= 3 + 2 * features, "device-calls-unbounded")
      result.require(native || made.writes == 0, "mode-written-to-other-device")
      result.require(native || mode == .notNeeded, "mode-written-to-other-device")
      result.require(mode != .selected || made.wroteMode, "native-mode-claimed-unset")
      result.edge("mode:\(mode)")
    }
    judgeMode(from: 0, device.nativeMode, &result)

    let skip = d.usesReportIDs ? 1 : 0
    var steps = 0
    var clock: UInt64 = 1000
    while !reader.exhausted, steps < 8 {
      steps += 1
      let op = reader.u8()
      var report: [UInt8]
      var kind = HIDReportKind(rawValue: op >> 2 % 3)!
      if op & 0x40 != 0, !d.reports.isEmpty {
        let shape = d.reports[Int(reader.u8()) % d.reports.count]
        if op & 3 != 0 { kind = shape.kind }
        let wanted = max(0, shape.byteLength + [0, 0, 0, 1, -1, 0, 0, 2][Int(op >> 3 & 7)])
        report = (d.usesReportIDs ? [shape.reportID] : []) + reader.take(wanted)
        if op & 0x80 != 0 { while report.count < wanted + skip { report.append(0) } }
      } else {
        report = reader.take(Int(reader.u8() & 0x3f))
      }
      let before = log.calls.count
      switch op & 3 {
      case 0:
        clock += 17
        let expected = HidFuzz.judge(report, .input, d)
        let outcome = device.received(report, timestampNanoseconds: clock)
        let drained = box.drain()
        if !drained.sound { result.fail("honest-ring-failed") }
        switch outcome {
        case .success:
          if case .failure = expected { result.fail("malformed-report-delivered") }
          result.require(
            drained.events.count == 1 && drained.events[0].report == report
              && drained.events[0].kind == .input && drained.events[0].device == 3
              && drained.events[0].timestampNanoseconds == clock, "delivered-report-differs")
          result.edge("received:delivered")
        case .failure(.malformed(let error)):
          if case .failure(let own) = expected {
            result.require(error == own, "sound-report-refused")
          } else {
            result.fail("sound-report-refused")
          }
          result.require(drained.events.isEmpty, "refused-report-on-ring")
          result.edge("received:\(error)")
        case .failure(.dropped):
          result.require(report.count > 32 * payload, "report-dropped-with-room")
          result.require(drained.events.isEmpty, "refused-report-on-ring")
        case .failure(.ringFailed):
          result.fail("honest-ring-failed")
        }
      case 1:
        var declared = false
        if kind != .input, let first = report.first {
          let id = d.usesReportIDs ? first : 0
          if let shape = d.reports.first(where: { $0.kind == kind && $0.reportID == id }) {
            declared = report.count == shape.byteLength + skip
          }
        }
        let outcome = device.send(report, kind: kind)
        let made = Array(log.calls[before...])
        if declared {
          var passed = false
          if made.count == 1, case .set(let k, let id, let sent, _) = made[0] {
            passed = k == kind && sent == report && id == (d.usesReportIDs ? report[0] : 0)
          }
          result.require(passed, "declared-report-not-sent")
          result.edge("send:passed")
        } else {
          var refused = false
          if case .failure = outcome { refused = true }
          result.require(made.isEmpty && refused, "undeclared-report-sent")
          result.edge("send:refused")
        }
      case 2:
        let id = op & 0x40 != 0 ? report.first ?? 0 : reader.u8()
        let wanted = d.usesReportIDs || op & 0x40 == 0 ? id : 0
        let shape = d.reports.first { $0.kind == kind && $0.reportID == wanted }
        let outcome = device.read(kind, reportID: wanted)
        let made = Array(log.calls[before...])
        guard let shape else {
          var refused = false
          if case .failure = outcome { refused = true }
          result.require(made.isEmpty && refused, "undeclared-report-read")
          result.edge("read:undeclared")
          continue
        }
        var asked = false
        var answered: [UInt8]?
        if made.count == 1, case .get(let k, let i, let length, let answer) = made[0] {
          asked = k == kind && i == wanted && length == shape.byteLength + skip
          answered = answer
        }
        result.require(asked, "read-length-differs")
        if case .success(let read) = outcome {
          var same = read == answered
          if case .success(let own) = HidFuzz.judge(read, kind, d) {
            same = same && own.id == wanted
          } else {
            same = false
          }
          result.require(same, "read-returned-other-report")
          result.edge("read:returned")
        } else {
          result.edge("read:failed")
        }
      default:
        let outcome = device.selectNativeMode()
        if case .failure = outcome {
          result.require(log.removed, "sound-device-refused")
        } else {
          judgeMode(from: before, device.nativeMode, &result)
        }
        result.edge("reselect")
      }
    }
    return result
  }
}

enum InputRingSeeds {
  /// One record for the hostile-record surface.
  static func record(
    _ shape: UInt8, device: UInt8 = 0, kind: UInt8 = 0, sequence: UInt8 = 1, length: UInt8 = 0,
    offset: UInt8 = 0, time: UInt8 = 1, fill: UInt8 = 0x10
  ) -> [UInt8] { [shape, device, kind, sequence, length, offset, time, fill] }

  static func seeds() -> [[UInt8]] {
    var seeds: [[UInt8]] = []
    // Whole reports in one, two and four fragments, on both record sizes.
    seeds.append([0, 0] + record(0x40, length: 8))
    seeds.append([0, 0] + record(0x40, length: 60) + record(0x80))
    seeds.append([0, 1] + record(0x40, length: 200) + record(0x80))
    seeds.append([0, 2] + record(0x40, length: 50) + record(0x80) + record(0x80) + record(0x80))
    seeds.append([0, 0] + record(0x40, length: 0))
    seeds.append([0, 0] + record(0x44, device: 1, length: 90) + record(0x84, device: 1) + record(0x80, device: 1))
    // Two devices interleaved; a run interrupted by a new first fragment.
    seeds.append(
      [0, 0] + record(0x40, device: 0, length: 70) + record(0x40, device: 1, length: 70)
        + record(0x80, device: 0) + record(0x80, device: 1))
    seeds.append([0, 0] + record(0x40, length: 70) + record(0x40, sequence: 2, length: 9))
    // Runs that do not add up.
    seeds.append([0, 0] + record(0x00, length: 9, offset: 3))
    seeds.append([0, 0] + record(0x40, length: 70) + record(0x00, sequence: 2, length: 70, offset: 44))
    seeds.append([0, 0] + record(0x40, length: 70) + record(0x02, sequence: 1, length: 71, offset: 44))
    seeds.append([0, 0] + record(0x01, length: 9, offset: 1))
    seeds.append([0, 0] + record(0x03, kind: 3, length: 4))
    seeds.append([0, 0] + record(0x03, length: 4, offset: 9))
    seeds.append([0, 0] + record(0x40, length: 70) + record(0x02, length: 70, offset: 44, time: 2))
    seeds.append([0, 0] + record(0x3b, length: 4))
    seeds.append([0, 0] + record(0x01, length: 70) + record(0x03, length: 70, offset: 44))
    seeds.append([0, 0] + record(0x03, length: 70))
    // An honest writer: reports of every size, a consumer that falls behind.
    seeds.append([1, 0, 0x01, 8, 1, 0x05, 60, 2, 0x04])
    seeds.append([1, 1, 0x81, 3, 1, 0x04, 0x41, 9, 3, 0x04])
    seeds.append([1, 0] + (0..<30).flatMap { _ in [UInt8(0x81), 5, 7] } + [0x04, 0x01, 4, 4, 0x04])
    seeds.append([1, 0, 0x41, 255, 1, 0x81, 80, 2, 0x01, 1, 1, 0x04])
    seeds.append([1, 0] + (0..<20).flatMap { _ in [UInt8(0x81), 2, 7] } + [0x28, 0x81, 30, 9, 0x01, 1, 1, 0x04])
    seeds.append([1, 0, 0x01, 0, 0, 0x04])
    // The HID driver over a device.
    let honest: [UInt8] = [0, 0, 0, 0, 0, 0]
    seeds.append([2, 0] + honest + [0xc0, 0, 1, 0x34, 0x02, 0xff, 0x0f] + [0xc2, 1] + [0xc1, 1, 3] + [0x03])
    seeds.append([2, 0, 0x80, 0, 0x80, 0, 0, 0] + [0x03])
    seeds.append([2, 0, 4, 0, 4, 0, 0, 0] + [0xc0, 0, 0, 0, 0, 0, 0])
    seeds.append([2, 0, 0, 5, 0, 0, 0, 0])
    seeds.append([2, 0, 6, 0, 0x0e, 0, 0x16, 7] + [0xc2, 1, 0xc2, 2])
    seeds.append([2, 1] + honest + [0xc0, 0, 0, 0, 0, 0, 0] + [0x03])
    seeds.append([2, 2] + honest + [0xc0, 0, 2, 0, 4, 5, 0, 0, 0, 0] + [0xc5, 1, 0x1f] + [0xc5, 0, 1, 2, 3, 4, 5, 6, 7, 8] + [0x00, 3, 1, 2, 3])
    seeds.append([2, 3] + honest + [0xe0, 0, 1, 2, 3] + [0xe0 | 0x18, 0, 1, 2, 3] + [0x4a, 0])
    seeds.append([2, 0x28] + honest)
    seeds.append([2, 0x30] + honest)
    seeds.append([2, 0x38] + honest)
    seeds.append([2, 0x80, 12, 0xff] + honest)
    seeds.append([2, 4, 0x0d, 4, 0x30, 6, 0, 4, 0x31, 1, 2, 6, 3] + honest + [0xc0, 0, 1, 2, 3])
    seeds.append([2, 6, 2, 0x05, 0x01] + honest)
    return seeds
  }
}
