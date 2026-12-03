import TarwinTrace

public enum TraceSource { case kernelCPU, userThread }
public enum DrainResult: Equatable { case empty, progress, backpressure, invalid }

/// One service-owned cursor per mapped ring. The caller creates the regular
/// track before draining; counterTrack resolves a declared, distinct counter
/// track within this source (never treats a user subject as a track UUID).
public struct TraceDrain: ~Copyable {
  public let source: TraceSource
  public let capacity, track: UInt64
  public private(set) var consumed: UInt64 = 0
  private var lastTime: UInt64 = 0

  public init?(source: TraceSource, capacity: UInt64, track: UInt64) {
    guard track != 0, (64...65536).contains(capacity), capacity.nonzeroBitCount == 1 else {
      return nil
    }
    self.source = source
    self.capacity = capacity
    self.track = track
  }

  private func packet(
    for record: TraceRecord, counterTrack: (UInt64) -> UInt64?
  ) -> [UInt8]? {
    let name: String
    var kind: TrackType = .instant
    var id = track
    switch record.kind {
    case .userBegin: (name, kind) = ("begin", .begin)
    case .userEnd: (name, kind) = ("end", .end)
    case .userInstant: name = "instant"
    case .userCounter:
      guard source == .userThread, let counter = counterTrack(record.subject), counter != 0,
        counter != track
      else { return nil }
      (name, kind, id) = ("counter", .counter, counter)
    case .contextSwitch, .wake, .interrupt, .syscall, .fault, .block, .network, .fence, .power:
      guard source == .kernelCPU, let event = KernelEvent(record) else { return nil }
      let (name, fields) = kernelEventDescription(event)
      return perfettoEvent(
        id, record.monotonicNanos, .instant, "kernel", name, 0, annotations: fields)
    }
    guard source == .userThread else { return nil }
    return perfettoEvent(
      id, record.monotonicNanos, kind, "user", name,
      record.value, subject: record.subject, value: record.value)
  }

  // head was acquired; copy returns a by-value snapshot, or nil on invalid
  // shared bytes. sink accepts a complete packet or none before releaseTail.
  public mutating func step(
    head: UInt64, copy: (UInt64) -> TraceRecord?,
    counterTrack: (UInt64) -> UInt64?, sink: ([UInt8]) -> Bool,
    releaseTail: (UInt64) -> Void
  ) -> DrainResult {
    guard head >= consumed, head - consumed <= capacity else { return .invalid }
    guard head != consumed else { return .empty }
    guard let record = copy(consumed & (capacity - 1)), record.monotonicNanos >= lastTime,
      let packet = packet(for: record, counterTrack: counterTrack)
    else { return .invalid }
    guard sink(packet) else { return .backpressure }
    lastTime = record.monotonicNanos
    consumed += 1
    releaseTail(consumed)
    return .progress
  }

  /// Drain one canonical 32-byte kernel trace record. `copyByte` reads a
  /// snapshot of the shared slot after the service acquired head; malformed or
  /// noncanonical bytes never advance the consumer tail.
  public mutating func stepKernel(
    head: UInt64, copyByte: (UInt64, UInt64) -> UInt8?, sink: ([UInt8]) -> Bool,
    releaseTail: (UInt64) -> Void
  ) -> DrainResult {
    guard source == .kernelCPU, head >= consumed, head - consumed <= capacity else {
      return .invalid
    }
    guard head != consumed else { return .empty }
    let slot = consumed & (capacity - 1)
    var bytes = [UInt8](repeating: 0, count: Int(KernelTraceWireLayout.recordBytes))
    for index in 0..<bytes.count {
      guard let byte = copyByte(slot, UInt64(index)) else { return .invalid }
      bytes[index] = byte
    }
    guard let record = parseKernelTraceRecord({ bytes[Int($0)] }),
      record.monotonicNanos >= lastTime,
      let packet = packet(for: record, counterTrack: { _ in nil })
    else { return .invalid }
    guard sink(packet) else { return .backpressure }
    lastTime = record.monotonicNanos
    consumed += 1
    releaseTail(consumed)
    return .progress
  }

  // Drain one fixed 256-byte LibTessera user record. copyByte reads the slot
  // snapshot after head was acquired. counterTrack interns (category, name) in
  // the trace service and must return a declared counter track distinct from
  // the thread track; malformed shared bytes never advance the tail.
  public mutating func stepUser(
    head: UInt64, copyByte: (UInt64, UInt64) -> UInt8?,
    counterTrack: (String, String) -> UInt64?, sink: ([UInt8]) -> Bool,
    releaseTail: (UInt64) -> Void
  ) -> DrainResult {
    guard source == .userThread, head >= consumed, head - consumed <= capacity else {
      return .invalid
    }
    guard head != consumed else { return .empty }
    let slot = consumed & (capacity - 1)
    var bytes = [UInt8](repeating: 0, count: Int(UserTraceLayout.recordBytes))
    for index in 0..<bytes.count {
      guard let byte = copyByte(slot, UInt64(index)) else { return .invalid }
      bytes[index] = byte
    }
    guard let record = parseUserTraceRecord({ bytes[Int($0)] }),
      record.monotonicNanos >= lastTime
    else { return .invalid }
    let categoryBytes = Array(bytes[Int(record.categoryOffset)..<Int(record.categoryOffset + record.categoryBytes)])
    let nameBytes = Array(bytes[Int(record.nameOffset)..<Int(record.nameOffset + record.nameBytes)])
    guard validUTF8(categoryBytes), validUTF8(nameBytes) else { return .invalid }
    let category = String(decoding: categoryBytes, as: UTF8.self)
    let name = String(decoding: nameBytes, as: UTF8.self)
    let argBytes = Array(bytes[Int(record.argsOffset)..<Int(record.argsOffset + record.argsBytes)])

    var type: TrackType
    var id = track
    var flow: UInt64? = nil
    var terminate = false
    switch record.kind {
    case .begin: type = .begin
    case .end: type = .end
    case .instant: type = .instant
    case .flow:
      type = .instant
      flow = record.value
      terminate = record.phase == 2
    case .counter:
      guard let counter = counterTrack(category, name), counter != 0, counter != track else {
        return .invalid
      }
      type = .counter
      id = counter
    }
    let packet = perfettoEvent(
      id, record.monotonicNanos, type, category, name, record.value,
      flow: flow, terminateFlow: terminate,
      argsHex: argBytes.isEmpty ? nil : hexEncoded(argBytes))
    guard sink(packet) else { return .backpressure }
    lastTime = record.monotonicNanos
    consumed += 1
    releaseTail(consumed)
    return .progress
  }
}

/// The exported name and named fields of one §28.2 kernel event. The phase,
/// direction or operation is part of the name so a trace viewer can filter on
/// it; the identifiers are annotations.
func kernelEventDescription(_ event: KernelEvent) -> (String, [(String, UInt64)]) {
  switch event {
  case .contextSwitch(let previous, let next):
    return ("context switch", [("previous thread", previous), ("next thread", next)])
  case .wakeUp(let thread, let waker):
    return ("wake", [("thread", thread), ("waker thread", waker)])
  case .interrupt(let number, let phase):
    return (phase == .entry ? "interrupt entry" : "interrupt exit", [("interrupt", number)])
  case .systemCall(let thread, let number, let phase, let status):
    if phase == .entry {
      return ("syscall entry", [("thread", thread), ("call", UInt64(number))])
    }
    return (
      "syscall exit", [("thread", thread), ("call", UInt64(number)), ("status", UInt64(status))]
    )
  case .pageFault(let thread, let page, let access, let user):
    let name: String
    switch access {
    case .read: name = "page fault read"
    case .write: name = "page fault write"
    case .execute: name = "page fault execute"
    }
    return (name, [("thread", thread), ("page", page), ("user", user ? 1 : 0)])
  case .block(let device, let request, let operation, let phase):
    let verb: String
    switch operation {
    case .read: verb = "read"
    case .write: verb = "write"
    case .flush: verb = "flush"
    case .discard: verb = "discard"
    case .writeZeroes: verb = "write zeroes"
    case .forcedWrite: verb = "forced write"
    case .zone: verb = "zone"
    case .atomicWrite: verb = "atomic write"
    }
    return (
      "block \(verb) \(phase == .request ? "request" : "completion")",
      [("device", device), ("request", request)]
    )
  case .network(let interface, let direction, let transportProtocol, let byteCount):
    return (
      direction == .ingress ? "network ingress" : "network egress",
      [
        ("interface", interface), ("protocol", UInt64(transportProtocol)), ("bytes", byteCount),
      ]
    )
  case .fenceSignal(let fence, let status):
    return ("fence signal", [("fence", fence), ("status", status)])
  case .powerState(let domain, let previous, let next):
    return (
      "power state",
      [("domain", domain), ("previous state", UInt64(previous)), ("state", UInt64(next))]
    )
  }
}

func validUTF8(_ bytes: [UInt8]) -> Bool {
  var index = 0
  while index < bytes.count {
    let first = bytes[index]
    if first < 0x80 {
      index += 1
      continue
    }
    let count: Int
    let lowest: UInt32
    var value: UInt32
    if first & 0xe0 == 0xc0 {
      (count, lowest, value) = (2, 0x80, UInt32(first & 0x1f))
    } else if first & 0xf0 == 0xe0 {
      (count, lowest, value) = (3, 0x800, UInt32(first & 0x0f))
    } else if first & 0xf8 == 0xf0 {
      (count, lowest, value) = (4, 0x10000, UInt32(first & 0x07))
    } else {
      return false
    }
    if index + count > bytes.count { return false }
    for continuation in 1..<count {
      let byte = bytes[index + continuation]
      if byte & 0xc0 != 0x80 { return false }
      value = (value << 6) | UInt32(byte & 0x3f)
    }
    if value < lowest || value > 0x10ffff || (value >= 0xd800 && value <= 0xdfff) {
      return false
    }
    index += count
  }
  return true
}

func hexEncoded(_ bytes: [UInt8]) -> String {
  let digits = Array("0123456789abcdef".utf8)
  var out: [UInt8] = []
  out.reserveCapacity(bytes.count * 2)
  for byte in bytes {
    out.append(digits[Int(byte >> 4)])
    out.append(digits[Int(byte & 15)])
  }
  return String(decoding: out, as: UTF8.self)
}
