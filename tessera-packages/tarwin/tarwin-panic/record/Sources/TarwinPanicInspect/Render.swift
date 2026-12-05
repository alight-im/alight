import TarwinPanic
import TarwinPanicRecord
import TarwinTrace

// Host rendering of the canonical panic-evidence reader. This target is not
// part of the kernel record writer: it may allocate, and its output is for
// the operator diagnosing a boot failure. Bytes whose meaning is
// architecture- or payload-specific are rendered exactly as hexadecimal
// rather than interpreted by a second, divergent decoder.

private let panicInspectHex: [Character] = [
  "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "a", "b", "c", "d", "e", "f",
]

private func panicInspectHexString(_ count: Int, _ byte: (Int) -> UInt8) -> String {
  var output = String()
  output.reserveCapacity(count * 2)
  for index in 0..<count {
    let value = byte(index)
    output.append(panicInspectHex[Int(value >> 4)])
    output.append(panicInspectHex[Int(value & 15)])
  }
  return lines.joined(separator: "\n") + "\n"
}

private func panicInspectHex(_ value: UInt64) -> String {
  "0x" + String(value, radix: 16)
}

private func panicInspectStatus(_ status: PanicCaptureStatus) -> String {
  switch status {
  case .captured(.panicking): return "captured-panicking"
  case .captured(.interrupt): return "captured-stop-interrupt"
  case .captured(.nonMaskable): return "captured-nonmaskable"
  case .captured(.concurrentPanic): return "captured-concurrent-panic"
  case .offline: return "offline"
  case .unresponsive: return "unresponsive"
  }
}

private func panicInspectCause(_ diagnostic: TarwinDiagnostic) -> String {
  var bytes: [UInt8] = []
  diagnostic.writeCode { bytes.append($0) }
  return String(decoding: bytes, as: UTF8.self)
}

/// Render one committed panic record through `readPanicEvidence`, or nil when
/// the record is not exact evidence. Every delivered CPU, complete log entry
/// and non-placeholder trace item appears in the same canonical order as the
/// reader emits them. Register bytes and log payloads are hexadecimal so the
/// rendering is evidence-preserving on every architecture and for every
/// payload encoding.
public func renderPanicEvidence(
  capacity: UInt64, byte: (UInt64) -> UInt8
) -> String? {
  var cpus: [PanicRecordCPU] = []
  var logEntries: [KernelLogEntry] = []
  var traceItems: [PanicTraceTailItem] = []
  guard
    let summary = readPanicEvidence(
      capacity,
      byte: byte,
      cpu: { cpus.append($0) },
      logEntry: { logEntries.append($0) },
      traceItem: { traceItems.append($0) })
  else { return nil }

  var lines = [
    "panic-record bytes=\(summary.length) cpus=\(summary.cpuCount) cause=\(panicInspectCause(summary.cause))"
  ]
  for cpu in cpus {
    let registers = panicInspectHexString(Int(cpu.registerByteCount)) {
      cpu.registerByte(UInt64($0), recordByte: byte)
    }
    lines.append("cpu \(cpu.cpu) status=\(panicInspectStatus(cpu.status)) registers=\(registers)")
    for index in 0..<cpu.frameCount {
      lines.append(
        "cpu \(cpu.cpu) frame \(index)=\(panicInspectHex(cpu.frame(index, recordByte: byte)))")
    }
  }
  for entry in logEntries {
    let payload = panicInspectHexString(Int(entry.length)) { entry.bytes[$0] }
    lines.append(
      "log time=\(entry.monotonicNanos) category=\(entry.category) level=\(entry.level) truncated=\(entry.truncated) payload=\(payload)")
  }
  for item in traceItems {
    let record = item.record
    lines.append(
      "trace time=\(record.monotonicNanos) cpu=\(item.cpu) kind=\(record.kind) subject=\(panicInspectHex(record.subject)) value=\(panicInspectHex(record.value))")
  }
  return lines.joined(separator: "\n") + "\n"
}
