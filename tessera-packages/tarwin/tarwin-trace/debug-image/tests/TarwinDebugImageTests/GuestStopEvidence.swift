import Foundation
import Testing

// The host half of the conformance guest's `trace.stop-all` case
// (conformance/check-stop-guest.sh). LLDB attached to the guest's debugger
// stub over a serial line while the guest held every processor; this holds
// what LLDB printed to what the guest's capture says it stopped: one thread
// per processor, each thread's program counter the one that processor was
// interrupted at, the counting processors inside the counting loop, the
// image's memory as the guest left it and then as LLDB wrote it, and the
// processor that resumed changed the one whose register LLDB wrote. In
// between LLDB set a breakpoint in the counting loop, continued to it,
// stepped one instruction, continued to it again, deleted it and
// interrupted the running machine: each stop LLDB reports is where the
// guest's capture puts the breakpoint and the instruction after it, and the
// guest counted the same stops.

private let evidence = ProcessInfo.processInfo.environment["TARWIN_STOP_EVIDENCE"]

private struct GuestStop {
  var counters: [UInt64] = []
  var cellBefore: UInt64 = 0
  var cellAfter: UInt64 = 0
  var stalledThread: UInt64 = 0
  var site: UInt64 = 0
  var next: UInt64 = 0
  var hits: UInt64 = 0
  var steps: UInt64 = 0
  var interrupts: UInt64 = 0

  /// `stop threads <n> pc <one per thread> cell <before> <after> stalled
  /// <thread> packets <n>` and `break site <address> next <address> hits
  /// <n> steps <n> interrupts <n>`, tab-separated, on the case's serial
  /// capture.
  init?(serial: Data) {
    let text = String(decoding: serial, as: UTF8.self)
    guard
      let row = text.split(separator: "\n").first(where: { $0.hasPrefix("stop\tthreads\t") })
    else { return nil }
    let fields = row.split(separator: "\t").map { $0.trimmingCharacters(in: .whitespaces) }
    guard fields.count >= 4, let threads = Int(fields[2]), fields[3] == "pc",
      fields.count == 4 + threads + 7, fields[4 + threads] == "cell",
      fields[7 + threads] == "stalled"
    else { return nil }
    for field in fields[4..<(4 + threads)] {
      guard let counter = UInt64(field) else { return nil }
      counters.append(counter)
    }
    guard let before = UInt64(fields[5 + threads]), let after = UInt64(fields[6 + threads]),
      let stalled = UInt64(fields[8 + threads])
    else { return nil }
    (cellBefore, cellAfter, stalledThread) = (before, after, stalled)
    guard
      let breaks = text.split(separator: "\n").first(where: { $0.hasPrefix("break\tsite\t") })
    else { return nil }
    let parts = breaks.split(separator: "\t").map { $0.trimmingCharacters(in: .whitespaces) }
    guard parts.count == 11, parts[3] == "next", parts[5] == "hits", parts[7] == "steps",
      parts[9] == "interrupts", let site = UInt64(parts[2]), let next = UInt64(parts[4]),
      let hits = UInt64(parts[6]), let steps = UInt64(parts[8]), let interrupts = UInt64(parts[10])
    else { return nil }
    (self.site, self.next, self.hits, self.steps, self.interrupts) =
      (site, next, hits, steps, interrupts)
  }
}

/// The hexadecimal number after `marker` on `line`.
private func number(after marker: String, in line: Substring) -> UInt64? {
  guard let range = line.range(of: marker) else { return nil }
  let digits = line[range.upperBound...].drop(while: { $0 == " " }).dropFirst(2)
    .prefix(while: \.isHexDigit)
  return UInt64(digits, radix: 16)
}

/// What LLDB printed between two marks of the session's script.
private struct DebuggerPart {
  var threads = 0
  /// Per `register read pc`, in order: the value and the line.
  var counters: [(value: UInt64, line: String)] = []
  var cells: [UInt64] = []
  var stepRegister: UInt64? = nil
  var breakpointStops = 0
  /// What the script printed about the process after its last continue.
  var states: [String] = []

  mutating func read(_ line: Substring, stepRegister name: String) {
    let words = line.split(separator: " ")
    if line.contains("thread #"), line.contains("tid =") {
      threads += 1
    } else if line.contains("thread #"), line.contains("stop reason = breakpoint") {
      breakpointStops += 1
    } else if words.count >= 3, words[1] == "=", words[0] == "pc" || words[0] == "rip" {
      if let value = number(after: "=", in: line) { counters.append((value, String(line))) }
    } else if words.count >= 3, words[1] == "=", words[0] == name {
      stepRegister = number(after: "=", in: line)
    } else if words.count == 2, words[0].hasPrefix("0x"), words[0].hasSuffix(":") {
      if let value = number(after: ":", in: line) { cells.append(value) }
    } else if line == "stopped" || line == "running" {
      states.append(String(line))
    }
  }
}

/// LLDB's log, cut at the `mark <name>` lines its script printed; what
/// precedes the first mark is the part named "attach".
private struct DebuggerSession {
  var parts: [String: DebuggerPart] = [:]

  init(log: String, stepRegister name: String) {
    var current = "attach"
    for line in log.split(separator: "\n") {
      if line.hasPrefix("mark ") {
        current = String(line.dropFirst(5))
      } else {
        parts[current, default: DebuggerPart()].read(line, stepRegister: name)
      }
    }
  }
}

@Test(.enabled(if: evidence != nil))
func guestProcessorsStoppedForLldbAreTheOnesLldbSaw() throws {
  let directory = URL(fileURLWithPath: try #require(evidence))
  let ran = try String(contentsOf: directory.appendingPathComponent("archs.txt"), encoding: .utf8)
    .split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
  let stepRegisters = ["aarch64": "x2", "x64": "rdx", "rv64": "a2"]
  try #require(!ran.isEmpty)
  for arch in ran {
    let label = Comment(rawValue: arch)
    let stop = try #require(
      GuestStop(serial: try Data(contentsOf: directory.appendingPathComponent(arch + ".serial.log"))),
      label)
    let written = try #require(
      UInt64(
        try String(
          contentsOf: directory.appendingPathComponent(arch + ".written.txt"), encoding: .utf8
        ).trimmingCharacters(in: .whitespacesAndNewlines).dropFirst(2), radix: 16), label)
    let session = DebuggerSession(
      log: try String(
        contentsOf: directory.appendingPathComponent(arch + ".lldb.log"), encoding: .utf8),
      stepRegister: try #require(stepRegisters[arch]))

    let attach = try #require(session.parts["attach"], label)
    // One thread per processor, each where the guest interrupted it.
    #expect(attach.threads == stop.counters.count, label)
    #expect(attach.counters.map(\.value) == stop.counters, label)
    // Every processor but the stub's was counting, and LLDB's symbols agree.
    for counter in attach.counters.dropFirst() {
      #expect(counter.line.contains("guest_debug_spin"), label)
    }
    // Memory as the guest left it, then as LLDB wrote it, on both sides.
    #expect(attach.cells == [stop.cellBefore, written], label)
    #expect(stop.cellAfter == written, label)

    // The breakpoint: LLDB's continue ended in a breakpoint stop, with the
    // stopped processor at the address the guest's loop stores its count.
    let breakpoint = try #require(session.parts["breakpoint"], label)
    #expect(breakpoint.breakpointStops == 1, label)
    #expect(breakpoint.counters.map(\.value) == [stop.site], label)
    // One step from there is the instruction after, on both sides.
    let step = try #require(session.parts["step"], label)
    #expect(step.counters.map(\.value) == [stop.next], label)
    #expect(step.breakpointStops == 0, label)
    // The machine ran on into the breakpoint again.
    let again = try #require(session.parts["again"], label)
    #expect(again.breakpointStops == 1, label)
    #expect(again.counters.map(\.value) == [stop.site], label)
    // With the breakpoint deleted, the continue ended only because LLDB
    // interrupted the machine.
    let interrupt = try #require(session.parts["interrupt"], label)
    #expect(interrupt.breakpointStops == 0, label)
    #expect(interrupt.states == ["stopped"], label)
    // The guest stopped as often as LLDB saw it stop, for the same reasons.
    #expect(stop.hits == UInt64(breakpoint.breakpointStops + again.breakpointStops), label)
    #expect(stop.steps >= 1, label)
    #expect(stop.interrupts == 1, label)

    // The register LLDB wrote on thread 2 read back, and that processor is
    // the one that came back changed.
    let register = try #require(session.parts["register"], label)
    #expect(register.stepRegister == 0, label)
    #expect(stop.stalledThread == 2, label)
  }
}
