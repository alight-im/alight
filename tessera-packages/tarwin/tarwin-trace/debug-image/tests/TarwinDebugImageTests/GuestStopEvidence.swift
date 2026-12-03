import Foundation
import Testing

// The host half of the conformance guest's `trace.stop-all` case
// (conformance/check-stop-guest.sh). LLDB attached to the guest's debugger
// stub over a serial line while the guest held every processor; this holds
// what LLDB printed to what the guest's capture says it stopped: one thread
// per processor, each thread's program counter the one that processor was
// interrupted at, the counting processors inside the counting loop, the
// image's memory as the guest left it and then as LLDB wrote it, and the
// processor that resumed changed the one whose register LLDB wrote.

private let evidence = ProcessInfo.processInfo.environment["TARWIN_STOP_EVIDENCE"]

private struct GuestStop {
  var counters: [UInt64] = []
  var cellBefore: UInt64 = 0
  var cellAfter: UInt64 = 0
  var stalledThread: UInt64 = 0

  /// `stop threads <n> pc <one per thread> cell <before> <after> stalled
  /// <thread> packets <n>`, tab-separated, on the case's serial capture.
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
  }
}

/// The hexadecimal number after `marker` on `line`.
private func number(after marker: String, in line: Substring) -> UInt64? {
  guard let range = line.range(of: marker) else { return nil }
  let digits = line[range.upperBound...].drop(while: { $0 == " " }).dropFirst(2)
    .prefix(while: \.isHexDigit)
  return UInt64(digits, radix: 16)
}

private struct DebuggerSession {
  var threads = 0
  /// Per `register read pc`, in thread order: the value and the line.
  var counters: [(value: UInt64, line: String)] = []
  var cells: [UInt64] = []
  var stepRegister: UInt64? = nil

  init(log: String, stepRegister name: String) {
    for line in log.split(separator: "\n") {
      let words = line.split(separator: " ")
      if line.contains("thread #"), line.contains("tid =") {
        threads += 1
      } else if words.count >= 3, words[1] == "=", words[0] == "pc" || words[0] == "rip" {
        if let value = number(after: "=", in: line) { counters.append((value, String(line))) }
      } else if words.count >= 3, words[1] == "=", words[0] == name {
        stepRegister = number(after: "=", in: line)
      } else if words.count == 2, words[0].hasPrefix("0x"), words[0].hasSuffix(":") {
        if let value = number(after: ":", in: line) { cells.append(value) }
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

    // One thread per processor, each where the guest interrupted it.
    #expect(session.threads == stop.counters.count, label)
    #expect(session.counters.map(\.value) == stop.counters, label)
    // Every processor but the stub's was counting, and LLDB's symbols agree.
    for counter in session.counters.dropFirst() {
      #expect(counter.line.contains("guest_debug_spin"), label)
    }
    // Memory as the guest left it, then as LLDB wrote it, on both sides.
    #expect(session.cells == [stop.cellBefore, written], label)
    #expect(stop.cellAfter == written, label)
    // The register LLDB wrote on thread 2 read back, and that processor is
    // the one that came back changed.
    #expect(session.stepRegister == 0, label)
    #expect(stop.stalledThread == 2, label)
  }
}
