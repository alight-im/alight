import TarwinPanic
import TarwinPanicRecord
import TarwinTrace

// Host rendering of the canonical panic-evidence reader. This target is not
// part of the kernel record writer: it may allocate, and its output is for
// the operator diagnosing a boot failure. Architecture-specific register
// bytes remain hexadecimal; panic causes, diagnostic-report payloads and
// kernel trace words are decoded only through their canonical format-owner
// parsers, with the raw evidence preserved beside the decoded fields.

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
  return output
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

private func panicInspectResponse(_ response: TarwinDiagnosticResponse) -> String {
  switch response {
  case .buildError: return "build-error"
  case .terminateProcess: return "terminate-process"
  case .refuseOperation: return "refuse-operation"
  case .jetsamProcess: return "jetsam-process"
  case .rejectBootSet: return "reject-boot-set"
  case .fallBackToOtherSlot: return "fall-back-to-other-slot"
  case .refuseBoot: return "refuse-boot"
  case .refuseDeviceGrant: return "refuse-device-grant"
  case .restartDriver: return "restart-driver"
  case .reportFeatureUnavailable: return "report-feature-unavailable"
  case .panicKernel: return "panic-kernel"
  }
}

private func panicInspectDriverRestartCause(_ cause: DriverRestartCause) -> String {
  switch cause {
  case .processTerminated: return "process-terminated"
  case .watchdogHung: return "watchdog-hung"
  case .dmaFault: return "dma-fault"
  }
}

private func panicInspectPanicCode(_ code: PanicCode) -> String {
  var bytes = [UInt8](repeating: 0, count: PanicCode.spellingLength)
  code.spell { index, byte in bytes[index] = byte }
  return String(decoding: bytes, as: UTF8.self)
}

private func panicInspectPanicReason(_ reason: PanicReason) -> String {
  switch reason {
  case .kernelFault: return "kernel-fault"
  case .kernelTrap: return "kernel-trap"
  case .assertion: return "assertion"
  case .tagCheck: return "tag-check"
  case .allocatorCorruption: return "allocator-corruption"
  case .lockOrderCycle: return "lock-order-cycle"
  case .criticalProcessExited: return "critical-process-exited"
  case .criticalServiceNotRestarted: return "critical-service-not-restarted"
  case .criticalProcessJetsam: return "critical-process-jetsam"
  case .softLockup: return "soft-lockup"
  case .hardLockup: return "hard-lockup"
  case .uncorrectableMemoryError: return "uncorrectable-memory-error"
  case .stackGuard: return "stack-guard"
  }
}

private func panicInspectEventPhase(_ phase: KernelEventPhase) -> String {
  switch phase {
  case .entry: return "entry"
  case .exit: return "exit"
  }
}

private func panicInspectIOPhase(_ phase: KernelIOPhase) -> String {
  switch phase {
  case .request: return "request"
  case .completion: return "completion"
  }
}

private func panicInspectFaultAccess(_ access: KernelFaultAccess) -> String {
  switch access {
  case .read: return "read"
  case .write: return "write"
  case .execute: return "execute"
  }
}

private func panicInspectBlockOperation(_ operation: KernelBlockOperation) -> String {
  switch operation {
  case .read: return "read"
  case .write: return "write"
  case .flush: return "flush"
  case .discard: return "discard"
  case .writeZeroes: return "write-zeroes"
  case .forcedWrite: return "forced-write"
  case .zone: return "zone"
  case .atomicWrite: return "atomic-write"
  }
}

private func panicInspectNetworkDirection(_ direction: KernelNetworkDirection) -> String {
  switch direction {
  case .ingress: return "ingress"
  case .egress: return "egress"
  }
}

/// The exact kernel-event meaning of one raw trace subject/value pair, when
/// the pair is one an emitter can produce. The raw words remain on the line;
/// this decoding is additional evidence, never a replacement for them.
private func panicInspectEvent(_ record: TraceRecord) -> String? {
  guard let event = KernelEvent(record) else { return nil }
  switch event {
  case .contextSwitch(let previousThread, let nextThread):
    return
      " event=context-switch previous-thread=\(panicInspectHex(previousThread)) next-thread=\(panicInspectHex(nextThread))"
  case .wakeUp(let thread, let wakerThread):
    return
      " event=wake-up thread=\(panicInspectHex(thread)) waker-thread=\(panicInspectHex(wakerThread))"
  case .interrupt(let number, let phase):
    return
      " event=interrupt number=\(panicInspectHex(number)) phase=\(panicInspectEventPhase(phase))"
  case .systemCall(let thread, let number, let phase, let status):
    return
      " event=system-call thread=\(panicInspectHex(thread)) number=\(panicInspectHex(UInt64(number))) phase=\(panicInspectEventPhase(phase)) status=\(panicInspectHex(UInt64(status)))"
  case .pageFault(let thread, let page, let access, let user):
    return
      " event=page-fault thread=\(panicInspectHex(thread)) page=\(panicInspectHex(page)) access=\(panicInspectFaultAccess(access)) user=\(user)"
  case .block(let device, let request, let operation, let phase):
    return
      " event=block device=\(panicInspectHex(device)) request=\(panicInspectHex(request)) operation=\(panicInspectBlockOperation(operation)) phase=\(panicInspectIOPhase(phase))"
  case .network(let interface, let direction, let transportProtocol, let byteCount):
    return
      " event=network interface=\(panicInspectHex(interface)) direction=\(panicInspectNetworkDirection(direction)) transport-protocol=\(panicInspectHex(UInt64(transportProtocol))) byte-count=\(panicInspectHex(byteCount))"
  case .fenceSignal(let fence, let status):
    return
      " event=fence-signal fence=\(panicInspectHex(fence)) status=\(panicInspectHex(status))"
  case .powerState(let domain, let previous, let next):
    return
      " event=power-state domain=\(panicInspectHex(domain)) previous=\(panicInspectHex(UInt64(previous))) next=\(panicInspectHex(UInt64(next)))"
  }
}

/// Render one committed panic record through `readPanicEvidence`, or nil when
/// the record is not exact evidence. Every delivered CPU, complete log entry
/// and non-placeholder trace item appears in the same canonical order as the
/// reader emits them. Register bytes and log payloads are hexadecimal so the
/// rendering is evidence-preserving on every architecture and for every
/// payload encoding; payloads and trace words the format owners can prove are
/// canonical panic causes, diagnostics or kernel events carry their decoded
/// fields beside those raw bytes.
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
    var line =
      "log time=\(entry.monotonicNanos) category=\(entry.category) level=\(entry.level) truncated=\(entry.truncated) payload=\(payload)"
    if let report = entry.diagnosticReport {
      line +=
        " diagnostic=\(panicInspectCause(report.diagnostic)) subject=\(panicInspectHex(report.subject)) detail=\(panicInspectHex(report.detail)) response=\(panicInspectResponse(report.diagnostic.response))"
      if let cause = report.driverRestartCause {
        line += " driver-restart-cause=\(panicInspectDriverRestartCause(cause))"
      }
    } else if !entry.truncated,
      let terminal = PanicCauseEncoding.decode(
        byteCount: Int(entry.length), { entry.bytes[$0] })
    {
      let cause = terminal.cause
      line +=
        " panic-cause=\(panicInspectPanicCode(cause.code)) reason=\(panicInspectPanicReason(cause.reason)) cpu=\(cause.cpu) panic-time=\(terminal.time) pc=\(panicInspectHex(cause.pc)) address=\(panicInspectHex(cause.address)) subject=\(panicInspectHex(cause.subject)) detail=\(panicInspectHex(cause.detail))"
    }
    lines.append(line)
  }
  for item in traceItems {
    let record = item.record
    var line =
      "trace time=\(record.monotonicNanos) cpu=\(item.cpu) kind=\(record.kind) subject=\(panicInspectHex(record.subject)) value=\(panicInspectHex(record.value))"
    if let event = panicInspectEvent(record) {
      line += event
    }
    lines.append(line)
  }
  return lines.joined(separator: "\n") + "\n"
}
