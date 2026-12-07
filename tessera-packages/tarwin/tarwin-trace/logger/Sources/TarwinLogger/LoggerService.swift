import TarwinDiagnosticsKernel
import TarwinTrace

/// The transport source of one normalized logger event.
public enum LoggerEventSource: Equatable, Sendable {
  /// A fixed kernel-log ring entry. Process and thread are zero because the
  /// kernel log record does not authenticate a userspace subject.
  case kernel
  /// A kernel-stamped `Log.write` record from the user-log ring.
  case user
}

/// Reusable normalized event storage passed to the logger's output sink.
///
/// The service uses one fixed box so draining does not allocate or copy into
/// unbounded per-event objects. Bytes are valid only for the duration of the
/// sink call; a sink that persists or forwards the event must copy what it
/// needs. Accessors are bounds-checked, so bytes before the current event or
/// after its declared fields can never leak into output.
public final class LoggerEventBox {
  private var payload = [UInt8](repeating: 0, count: 64 + 64 + 4096)

  public private(set) var source: LoggerEventSource = .kernel
  public private(set) var level: KernelLogLevel = .info
  public private(set) var monotonicNanos: UInt64 = 0
  public private(set) var process: UInt64 = 0
  public private(set) var thread: UInt64 = 0
  /// User-ring sequence evidence. Kernel entries have no per-caller sequence.
  public private(set) var sequence: UInt64? = nil
  /// User ring index. Kernel entries do not belong to a user-log CPU ring.
  public private(set) var userRing: Int? = nil
  /// Whether the kernel record says its message was cut to fit its fixed slot.
  public private(set) var truncated = false
  /// Whether the message bytes in this box are redacted rather than the
  /// producer's original private user message.
  public private(set) var messageIsRedacted = false
  public private(set) var subsystemBytes = 0
  public private(set) var categoryBytes = 0
  public private(set) var messageBytes = 0

  public init() {}

  private func copyIntoPayload(
    _ count: Int, at start: Int, byte: (Int) -> UInt8
  ) -> Bool {
    guard count >= 0, start >= 0, count <= payload.count - start else { return false }
    var index = 0
    while index < count {
      payload[start + index] = byte(index)
      index += 1
    }
    return true
  }

  /// Byte `index` of the subsystem, or nil outside the current event.
  public func subsystemByte(_ index: Int) -> UInt8? {
    guard index >= 0, index < subsystemBytes else { return nil }
    return payload[index]
  }

  /// Byte `index` of the category, or nil outside the current event.
  public func categoryByte(_ index: Int) -> UInt8? {
    guard index >= 0, index < categoryBytes else { return nil }
    return payload[64 + index]
  }

  /// Byte `index` of the persisted message form, or nil outside the current event.
  public func messageByte(_ index: Int) -> UInt8? {
    guard index >= 0, index < messageBytes else { return nil }
    return payload[128 + index]
  }

  private func fillIdentifiers(
    subsystemCount: Int, subsystemByte: (Int) -> UInt8,
    categoryCount: Int, categoryByte: (Int) -> UInt8
  ) -> Bool {
    guard subsystemCount <= 64, categoryCount <= 64,
      copyIntoPayload(subsystemCount, at: 0, byte: subsystemByte),
      copyIntoPayload(categoryCount, at: 64, byte: categoryByte)
    else { return false }
    subsystemBytes = subsystemCount
    categoryBytes = categoryCount
    return true
  }

  /// Replace the box with one validated kernel entry. The subsystem is the
  /// specification's fixed `tessera.kernel`; the category is its canonical
  /// enumeration spelling rather than a numeric-only label.
  func fillKernel(_ entry: KernelLogEntry) -> Bool {
    let subsystem = [UInt8]("tessera.kernel".utf8)
    let category = [UInt8](loggerKernelCategoryName(entry.category).utf8)
    guard fillIdentifiers(
      subsystemCount: subsystem.count,
      subsystemByte: { subsystem[$0] },
      categoryCount: category.count,
      categoryByte: { category[$0] })
    else { return false }
    guard copyIntoPayload(
      Int(entry.length), at: 128,
      byte: { index in
        index < Int(entry.length) ? entry.bytes[index] : 0
      })
    else { return false }
    source = .kernel
    level = entry.level
    monotonicNanos = entry.monotonicNanos
    process = 0
    thread = 0
    sequence = nil
    userRing = nil
    truncated = entry.truncated
    messageIsRedacted = false
    messageBytes = Int(entry.length)
    return true
  }

  /// Replace the box with one validated user record. `redact` is the image's
  /// persistence boundary: when true, only the canonical redaction marker is
  /// stored as message content and the original bytes are not copied into the
  /// persisted-event box at all.
  func fillUser(
    ring: Int,
    record: UserLogRecord,
    buffer: UnsafeRawBufferPointer,
    redact: Bool
  ) -> Bool {
    guard let base = buffer.baseAddress,
      record.subsystem.upperBound <= buffer.count,
      record.category.upperBound <= buffer.count,
      record.message.upperBound <= buffer.count,
      let level = KernelLogLevel(rawValue: record.level)
    else { return false }
    let subsystemCount = record.subsystem.count
    let categoryCount = record.category.count
    guard fillIdentifiers(
      subsystemCount: subsystemCount,
      subsystemByte: { base.load(fromByteOffset: record.subsystem.lowerBound + $0, as: UInt8.self) },
      categoryCount: categoryCount,
      categoryByte: { base.load(fromByteOffset: record.category.lowerBound + $0, as: UInt8.self) })
    else { return false }

    let storedMessageCount = redact ? LoggerPrivacyMarker.bytes.count : record.message.count
    guard copyIntoPayload(
      storedMessageCount, at: 128,
      byte: { index in
        if redact { return LoggerPrivacyMarker.bytes[index] }
        return base.load(fromByteOffset: record.message.lowerBound + index, as: UInt8.self)
      })
    else { return false }
    source = .user
    self.level = level
    monotonicNanos = record.monotonicNanos
    process = record.process
    thread = record.thread
    sequence = record.sequence
    userRing = ring
    truncated = false
    messageIsRedacted = redact
    messageBytes = storedMessageCount
    return true
  }
}

func loggerKernelCategoryName(_ category: KernelCategory) -> String {
  switch category {
  case .boot: return "boot"
  case .sched: return "sched"
  case .vm: return "vm"
  case .alloc: return "alloc"
  case .ipc: return "ipc"
  case .loader: return "loader"
  case .security: return "security"
  case .device: return "device"
  case .block: return "block"
  case .trfs: return "trfs"
  case .net: return "net"
  case .gpu: return "gpu"
  case .hypervisor: return "hypervisor"
  case .power: return "power"
  case .thermal: return "thermal"
  case .probe: return "probe"
  case .panic: return "panic"
  }
}

/// What the composition did with the crash-report-style capture triggered by
/// a Fault user log record.
public enum LoggerFaultCaptureOutcome: Equatable, Sendable {
  /// A capture transaction was accepted by the crash-report pipeline.
  case captured
  /// The capture was attempted but the pipeline definitively refused or
  /// failed it. The logger counts this evidence and continues rather than
  /// blocking every later log behind one damaged process.
  case failed
  /// Capture output cannot currently accept the transaction. Nothing is
  /// consumed; the same log record and capture are retried together.
  case backpressure
}

/// One bounded step of the system logger core.
public enum SystemLoggerStepResult: Equatable, Sendable {
  case empty
  case progress
  case backpressure
  case invalid
}

/// The canonical service-side core of Tarwin logging.
///
/// This value fairly joins the kernel log ring and the per-CPU user `Log.write`
/// rings, normalizes evidence into one fixed event box, applies release/debug
/// privacy at the persistence boundary, triggers fault capture before a Fault
/// record can be consumed, and maintains the bounded `Log.kernelText` journal.
/// It deliberately does not own storage, IPC or process-introspection objects:
/// those remain service-composition concerns. The persist sink must copy any
/// event bytes it keeps, and returning false is exact output backpressure.
///
/// The service is serialized by its owner. User-ring positions commit only
/// after persistence accepts the complete normalized event. Kernel-ring tails
/// follow the same rule through `KernelLogServiceRing`. Capture backpressure
/// is part of persistence backpressure; a capture already accepted for the
/// same ring sequence is remembered per ring so retrying a backpressured log
/// record cannot submit a duplicate capture.
public struct SystemLoggerService: ~Copyable {
  private var kernel: KernelLogServiceRing
  private var users: LoggerUserLogFanIn
  private let eventBox = LoggerEventBox()
  /// The bounded kernel text history drained so far. Read it with
  /// `writeNewest`/`newest`; mutating it outside the service would break the
  /// acceptance ordering of the drain.
  public private(set) var kernelText: KernelLogTextJournal
  public let image: LoggerImageKind
  private var preferUser = false
  private var faultCaptureSequences: [UInt64]
  private var faultCaptureValid: [Bool]
  /// Fault user records whose capture transaction was accepted.
  public private(set) var faultCaptures: UInt64 = 0
  /// Fault user records whose capture was definitively attempted and failed.
  public private(set) var faultCaptureFailures: UInt64 = 0

  /// Bind the canonical kernel and user log mappings. Nil when either is not
  /// its canonical self-describing region. `kernelText` is fixed service
  /// storage sized by the composition; the mappings must outlive this value.
  public init?(
    kernelMapping: UnsafeMutableRawBufferPointer,
    userMapping: UnsafeMutableRawBufferPointer,
    image: LoggerImageKind,
    kernelText: KernelLogTextJournal
  ) {
    guard let kernel = KernelLogServiceRing(mapping: kernelMapping),
      let users = LoggerUserLogFanIn(mapping: userMapping)
    else { return nil }
    let maximumLine = kernelLogTextLineBytes(
      monotonicNanos: UInt64.max, level: .fault,
      messageCount: Int(KernelLogWireLayout.payloadBytes), messageByte: { _ in 0xff })
    guard maximumLine <= kernelText.scratchBytes, maximumLine <= kernelText.byteCapacity
    else { return nil }
    self.kernel = kernel
    self.users = users
    self.image = image
    self.kernelText = kernelText
    faultCaptureSequences = [UInt64](repeating: 0, count: users.rings)
    faultCaptureValid = [Bool](repeating: false, count: users.rings)
  }

  /// Transport loss counted while reading the user-log rings.
  public var userTransportLoss: UInt64 { users.lostRecords }

  /// Announce both kernel-backed reader sleeping indications. Call only after
  /// a drain reached empty, then perform one final empty step before sleeping.
  public func announceWaiting() {
    kernel.view.announceWaiting()
    users.announceWaiting()
  }

  private mutating func stepKernel(
    persist: (LoggerEventBox) -> Bool
  ) -> SystemLoggerStepResult {
    var journal = kernelText
    let box = eventBox
    var configurationInvalid = false
    let result = kernel.step { entry in
      guard box.fillKernel(entry), persist(box) else { return false }
      guard journal.append(
        monotonicNanos: entry.monotonicNanos, level: entry.level,
        messageCount: Int(entry.length),
        messageByte: { index in
          index < Int(entry.length) ? entry.bytes[index] : 0
        })
      else {
        configurationInvalid = true
        return false
      }
      return true
    }
    if configurationInvalid { return .invalid }
    switch result {
    case .progress:
      kernelText = journal
      return .progress
    case .empty: return .empty
    case .backpressure: return .backpressure
    case .invalid: return .invalid
    }
  }

  private mutating func stepUser(
    scratch: UnsafeMutableRawBufferPointer,
    captureFault: (UInt64, UInt64) -> LoggerFaultCaptureOutcome,
    persist: (LoggerEventBox) -> Bool
  ) -> SystemLoggerStepResult {
    var captureSequences = faultCaptureSequences
    var captureValid = faultCaptureValid
    var captures: UInt64 = 0
    var captureFailures: UInt64 = 0
    let box = eventBox
    let redact = !image.mayPersistUserCleartext
    var malformedUserRecord = false
    let result = users.step(scratch: scratch) { ring, record, buffer in
      if record.level == KernelLogLevel.fault.rawValue {
        let alreadyCaptured = captureValid[ring] && captureSequences[ring] == record.sequence
        if !alreadyCaptured {
          switch captureFault(record.process, record.thread) {
          case .backpressure:
            return false
          case .captured:
            captureSequences[ring] = record.sequence
            captureValid[ring] = true
            captures += 1
          case .failed:
            captureSequences[ring] = record.sequence
            captureValid[ring] = true
            captureFailures += 1
          }
        }
      }
      guard box.fillUser(ring: ring, record: record, buffer: buffer, redact: redact)
      else {
        malformedUserRecord = true
        return false
      }
      return persist(box)
    }
    faultCaptureSequences = captureSequences
    faultCaptureValid = captureValid
    if captures != 0 {
      faultCaptures = faultCaptures > UInt64.max - captures ? UInt64.max : faultCaptures + captures
    }
    if captureFailures != 0 {
      faultCaptureFailures = faultCaptureFailures > UInt64.max - captureFailures
        ? UInt64.max : faultCaptureFailures + captureFailures
    }
    if malformedUserRecord { return .invalid }
    switch result {
    case .empty: return .empty
    case .progress: return .progress
    case .backpressure: return .backpressure
    case .invalid: return .invalid
    }
  }

  /// Drain at most one event from the fair kernel/user fan-in.
  ///
  /// `captureFault` is invoked only for a Fault user record and before that
  /// record can be consumed. `persist` receives the normalized event after
  /// capture ordering and privacy transformation. Returning false from either
  /// is backpressure: no user position, kernel tail, fault-capture state or
  /// kernel-text journal entry is committed for unaccepted output. A capture
  /// that was accepted before persist backpressure is remembered for exactly
  /// that ring sequence, so the retry does not duplicate it.
  public mutating func step(
    scratch: UnsafeMutableRawBufferPointer,
    captureFault: (UInt64, UInt64) -> LoggerFaultCaptureOutcome,
    persist: (LoggerEventBox) -> Bool
  ) -> SystemLoggerStepResult {
    if preferUser {
      let user = stepUser(scratch: scratch, captureFault: captureFault, persist: persist)
      if user != .empty {
        if user == .progress { preferUser = false }
        return user
      }
      let kernelResult = stepKernel(persist: persist)
      if kernelResult == .progress { preferUser = true }
      return kernelResult
    }
    let kernelResult = stepKernel(persist: persist)
    if kernelResult != .empty {
      if kernelResult == .progress { preferUser = true }
      return kernelResult
    }
    let user = stepUser(scratch: scratch, captureFault: captureFault, persist: persist)
    if user == .progress { preferUser = false }
    return user
  }
}
