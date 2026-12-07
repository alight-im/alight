import TarwinTrace

// The service-side composition boundary between the canonical shared kernel
// evidence rings and Perfetto packets. Each value owns one ring cursor and one
// track declaration. The declaration is emitted exactly before that track's
// first accepted event, including when the event itself is backpressured, so
// output never contains an event whose track the consumer has not seen and a
// retry never duplicates a declaration already accepted.

/// One canonical per-CPU kernel trace ring as a Perfetto track.
///
/// Output backpressure is propagated into `KernelTraceServiceRing`: the
/// shared tail moves only after the complete event packet is accepted. A
/// record that is not a valid kernel event, or whose timestamp goes backwards
/// on this CPU's track, is invalid evidence and is neither exported nor
/// consumed.
public struct PerfettoKernelTraceRing: ~Copyable {
  private var ring: KernelTraceServiceRing
  public let declaration: PerfettoTrackDeclaration
  public private(set) var declared = false
  private var lastTime: UInt64 = 0
  private var loss = PerfettoLossExportState()

  public var cpu: UInt64 { ring.view.cpu }
  public var consumed: UInt64 { ring.drain.consumed }
  public var lost: UInt64 { ring.view.lost }
  /// Whether this ring's trace-service sleeping indication remains published.
  public var waiting: Bool { ring.view.waiting }

  /// Publish this ring's trace-service sleeping indication before the
  /// service's final empty scan across every source.
  public func announceWaiting() { ring.view.announceWaiting() }

  /// Take `mapping` as one kernel trace ring and allocate its track from
  /// the service's one allocator. Nil when the mapping is not canonical or
  /// the allocator cannot declare the track.
  public init?(
    mapping: UnsafeMutableRawBufferPointer,
    allocator: inout PerfettoTrackAllocator,
    label: String
  ) {
    guard let ring = KernelTraceServiceRing(mapping: mapping),
      let declaration = allocator.declareTrack(label)
    else { return nil }
    self.ring = ring
    self.declaration = declaration
  }

  /// Export at most one record, or one sequence-level marker for ring loss
  /// not yet present in the output stream. `sink` either accepts a complete
  /// packet or returns false without consuming it; the caller serializes use
  /// of this value and the output stream. Loss-marker backpressure is retried
  /// before record output, and a regression of the ring's monotonic loss
  /// count is invalid shared evidence.
  public mutating func step(sink: ([UInt8]) -> Bool) -> DrainResult {
    let lossResult = loss.step(current: ring.view.lost, sink: sink)
    if lossResult != .empty { return lossResult }
    var emittedDeclaration = declared
    var malformed = false
    var acceptedTime: UInt64?
    let declarationPacket = declaration.packet
    let track = declaration.uuid
    let previousTime = lastTime
    let ringResult = ring.step { record in
      guard record.monotonicNanos >= previousTime, let event = KernelEvent(record)
      else {
        malformed = true
        return false
      }
      let (name, fields) = kernelEventDescription(event)
      let packet = perfettoEvent(
        track, record.monotonicNanos, .instant, "kernel", name, 0, annotations: fields)
      if !emittedDeclaration {
        guard sink(declarationPacket) else { return false }
        emittedDeclaration = true
      }
      guard sink(packet) else { return false }
      acceptedTime = record.monotonicNanos
      return true
    }
    declared = emittedDeclaration
    if malformed { return .invalid }
    if let acceptedTime { lastTime = acceptedTime }
    switch ringResult {
    case .empty: return .empty
    case .progress: return .progress
    case .backpressure: return .backpressure
    case .invalid: return .invalid
    }
  }
}

func kernelCategoryName(_ category: KernelCategory) -> String {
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

func kernelLogLevelName(_ level: KernelLogLevel) -> String {
  switch level {
  case .trace: return "trace"
  case .debug: return "debug"
  case .info: return "info"
  case .notice: return "notice"
  case .warning: return "warning"
  case .error: return "error"
  case .fault: return "fault"
  }
}

/// The packet of one validated kernel log entry on `track`. Valid UTF-8
/// message bytes export as text exactly once; byte sequences that are not
/// valid UTF-8 (including a message truncated in the middle of a scalar) are
/// exported losslessly as lowercase hex instead. Category, level and the
/// truncation bit remain numeric annotations even when the message is text.
func perfettoKernelLogPacket(_ entry: borrowing KernelLogEntry, track: UInt64) -> [UInt8] {
  var messageBytes = [UInt8]()
  messageBytes.reserveCapacity(Int(entry.length))
  var byteIndex = 0
  while byteIndex < Int(entry.length) {
    messageBytes.append(entry.bytes[byteIndex])
    byteIndex += 1
  }
  let textAnnotation: (String, String)
  if validUTF8(messageBytes) {
    textAnnotation = ("message", String(decoding: messageBytes, as: UTF8.self))
  } else {
    textAnnotation = ("message hex", hexEncoded(messageBytes))
  }
  return perfettoEvent(
    track, entry.monotonicNanos, .instant,
    "tessera.kernel." + kernelCategoryName(entry.category),
    kernelLogLevelName(entry.level), 0,
    annotations: [
      ("category", UInt64(entry.category.rawValue)),
      ("level", UInt64(entry.level.rawValue)),
      ("truncated", entry.truncated ? 1 : 0),
    ],
    textAnnotations: [textAnnotation])
}

/// The canonical kernel log ring as one Perfetto track.
///
/// As in the trace composition, the shared tail moves only after the complete
/// event packet is accepted. Timestamp regression is invalid evidence rather
/// than a reordering the exporter may silently repair.
public struct PerfettoKernelLogRing: ~Copyable {
  private var ring: KernelLogServiceRing
  public let declaration: PerfettoTrackDeclaration
  public private(set) var declared = false
  private var lastTime: UInt64 = 0
  private var loss = PerfettoLossExportState()

  public var consumed: UInt64 { ring.drain.consumed }
  public var lost: UInt64 { ring.view.lost }
  /// Whether the log ring's logger-service sleeping indication remains published.
  public var waiting: Bool { ring.view.waiting }

  /// Publish the log ring's logger-service sleeping indication before the
  /// service's final empty scan across every source.
  public func announceWaiting() { ring.view.announceWaiting() }

  /// Take `mapping` as the kernel log ring and allocate its track from the
  /// service's one allocator. Nil when the mapping is not canonical or the
  /// allocator cannot declare the track.
  public init?(
    mapping: UnsafeMutableRawBufferPointer,
    allocator: inout PerfettoTrackAllocator,
    label: String
  ) {
    guard let ring = KernelLogServiceRing(mapping: mapping),
      let declaration = allocator.declareTrack(label)
    else { return nil }
    self.ring = ring
    self.declaration = declaration
  }

  /// Export at most one entry, or one still-unreported ring-loss marker,
  /// under the same whole-packet backpressure contract as
  /// `PerfettoKernelTraceRing.step`.
  public mutating func step(sink: ([UInt8]) -> Bool) -> DrainResult {
    let lossResult = loss.step(current: ring.view.lost, sink: sink)
    if lossResult != .empty { return lossResult }
    var emittedDeclaration = declared
    var malformed = false
    var acceptedTime: UInt64?
    let declarationPacket = declaration.packet
    let track = declaration.uuid
    let previousTime = lastTime
    let ringResult = ring.step { entry in
      guard entry.monotonicNanos >= previousTime else {
        malformed = true
        return false
      }
      let packet = perfettoKernelLogPacket(entry, track: track)
      if !emittedDeclaration {
        guard sink(declarationPacket) else { return false }
        emittedDeclaration = true
      }
      guard sink(packet) else { return false }
      acceptedTime = entry.monotonicNanos
      return true
    }
    declared = emittedDeclaration
    if malformed { return .invalid }
    if let acceptedTime { lastTime = acceptedTime }
    switch ringResult {
    case .empty: return .empty
    case .progress: return .progress
    case .backpressure: return .backpressure
    case .invalid: return .invalid
    }
  }
}
