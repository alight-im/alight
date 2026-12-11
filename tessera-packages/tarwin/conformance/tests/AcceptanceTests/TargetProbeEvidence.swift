import Foundation
import Testing

// The LibTessera target probe is the on-target evidence for the no-entry
// user trace surface. This static wiring test keeps the two halves honest:
// the process must write every record kind and the full-ring boundary without
// a gate entry, and the kernel half must independently compare the shared
// bytes rather than trusting the process's verdict.
@Test func libtesseraTargetProbeProvesNoEntryTraceRings() throws {
  let conformance = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // AcceptanceTests
    .deletingLastPathComponent()  // tests
    .deletingLastPathComponent()  // conformance
  let probe = conformance.deletingLastPathComponent()
    .appendingPathComponent("libtessera/Tests/TargetProbe")
  let shared = try String(
    contentsOf: probe.appendingPathComponent("Shared.swift"), encoding: .utf8)
  let user = try String(
    contentsOf: probe.appendingPathComponent("User.swift"), encoding: .utf8)
  let kernel = try String(
    contentsOf: probe.appendingPathComponent("Kernel.swift"), encoding: .utf8)
  let inherited = try String(
    contentsOf: probe.appendingPathComponent("inherited.c"), encoding: .utf8)
  let machine = try String(
    contentsOf: probe.appendingPathComponent("machine.S"), encoding: .utf8)
  let libtessera = probe.deletingLastPathComponent().deletingLastPathComponent()
  let counterAssembly = try String(
    contentsOf: libtessera.appendingPathComponent("Sources/LibTesseraCounter/counter.S"),
    encoding: .utf8)
  let embeddedCheck = try String(
    contentsOf: libtessera.appendingPathComponent("Tests/check-embedded.sh"), encoding: .utf8)

  // The fixed probe pages follow the memory-object backing store inside the
  // two-megabyte user mapping: a 4 KiB enable map, one exact ring for the
  // five record kinds, a second for the capacity boundary and a third for
  // consumed-slot reuse.
  #expect(shared.contains("traceEnableMapOffset: UInt64 = 0x11_4000"))
  #expect(shared.contains("traceEnableMapBytes = 4096"))
  #expect(shared.contains("traceThreadControlBlockOffset: UInt64 = 0x11_5000"))
  #expect(shared.contains("traceRingOffset: UInt64 = 0x11_8000"))
  #expect(shared.contains("traceRingCapacity: UInt64 = 64"))
  #expect(shared.contains("traceRingBytes = 20_480"))
  #expect(shared.contains("traceFullRingOffset: UInt64 = 0x11_d000"))
  #expect(shared.contains("traceReuseRingOffset: UInt64 = 0x12_2000"))
  #expect(shared.contains("traceEventCount: UInt64 = 5"))

  // User evidence exercises initialization and attachment rather than only
  // the writer's storage operations. Every kind crosses the canonical writer:
  // begin with arguments, instant, counter, flow at a nonzero phase and end.
  #expect(user.contains("controlPointer.storeBytes(of: control, toByteOffset: 0, as: UInt64.self)"))
  #expect(user.contains("setThreadPointer(control)"))
  #expect(user.contains("@_extern(c, \"probe_set_thread_pointer\")"))
  #expect(inherited.contains("msr tpidr_el0"))
  #expect(inherited.contains("wrfsbase"))
  #expect(inherited.contains("mv tp"))
  #expect(machine.contains("or $(1 << 16), %rax"))
  #expect(counterAssembly.contains("mrs x0, tpidr_el0"))
  #expect(counterAssembly.contains("movq %fs:0, %rax"))
  #expect(counterAssembly.contains("mv a0, tp"))
  #expect(embeddedCheck.contains(" U libtessera_tarwin_thread_pointer$"))
  #expect(embeddedCheck.contains(" T libtessera_tarwin_thread_pointer$"))
  #expect(user.contains("UserTraceRingLayout.initialize"))
  #expect(user.contains("var trace = ThreadTrace("))
  #expect(user.contains("ringBase: ringBase"))
  #expect(user.contains("var fullTrace = ThreadTrace("))
  #expect(user.contains("ringBase: fullBase"))
  #expect(user.contains("var reuseTrace = ThreadTrace("))
  #expect(user.contains("ringBase: reuseBase"))
  #expect(user.contains("trace.traceBegin("))
  #expect(user.contains("trace.traceInstant("))
  #expect(user.contains("trace.traceCounter("))
  #expect(user.contains("trace.traceFlow("))
  #expect(user.contains("trace.traceEnd(category: category)"))
  #expect(user.contains("phase: .step"))
  #expect(user.contains("trace.traceBegin(category: disabled"))
  #expect(user.contains("trace.traceInstant(category: disabled"))
  #expect(user.contains("setThreadPointer(foreignControl)"))
  #expect(user.contains("foreignInstant == .wrongThread"))
  #expect(user.contains("foreignInvalid == .wrongThread"))
  #expect(user.contains("foreignDisabled == .disabled"))
  #expect(user.contains("setThreadPointer(control)"))
  #expect(user.contains("trace.traceBegin(category: category, name: empty) == .invalid"))
  #expect(user.contains("for _ in 0..<Int(Published.traceRingCapacity)"))
  #expect(user.contains("fullTrace.traceInstant("))
  #expect(user.contains("fullTrace.traceInstant(\n    category: disabled, name: Script.bytes(Script.traceInstantName)) == .disabled"))
  #expect(user.contains("fullTrace.traceBegin(category: category, name: empty) == .invalid"))
  #expect(user.contains("reuseTrace.traceInstant("))
  #expect(user.contains("arguments: Script.bytes(Script.traceArguments)) == .stored"))
  #expect(user.contains("reuseBase + UserTraceRingLayout.tailOffset"))
  #expect(user.contains("Published.traceRingCapacity, ordering: .releasing"))
  #expect(user.contains("kernel.gate.entries == entries"))

  // Kernel evidence is byte-for-byte and independent: its own wire constants
  // rather than LibTessera's implementation, exact control-block tokens,
  // bitmap bits, headers, payloads, zero tails, monotonic ordering and the
  // full-ring dropped count.
  #expect(kernel.contains("enum ProbeTraceWire"))
  #expect(kernel.contains("static let magic: UInt32 = 0x5254_5554"))
  #expect(kernel.contains("func traceThreadControlBlocksValid()"))
  #expect(kernel.contains("func traceEnableMapValid()"))
  #expect(kernel.contains("func traceHeaderValid("))
  #expect(kernel.contains("guard traceHeaderValid(base) else { return false }"))
  #expect(kernel.contains("func traceRecordMatches("))
  #expect(kernel.contains("ringOffset: Published.traceRingOffset"))
  #expect(kernel.contains("ringOffset: Published.traceFullRingOffset"))
  #expect(kernel.contains("ringOffset: Published.traceReuseRingOffset"))
  #expect(kernel.contains("time >= previousTime"))
  #expect(kernel.contains("for index in at..<ProbeTraceWire.recordBytes where record[index] != 0"))
  #expect(kernel.contains("func traceUnusedSlotsZero("))
  #expect(kernel.contains("traceUnusedSlotsZero(base, after: Script.traceEventCount)"))
  #expect(kernel.contains("head == Published.traceRingCapacity, tail == 0, dropped == 1"))
  #expect(kernel.contains("for index in 0..<Published.traceRingCapacity"))
  #expect(kernel.contains("func traceReuseRingValid()"))
  #expect(kernel.contains("for index in 1..<Published.traceRingCapacity"))
  #expect(kernel.contains("head == Published.traceRingCapacity + 1"))
  #expect(kernel.contains("&& traceFullRingValid()"))
  #expect(kernel.contains("&& traceReuseRingValid()"))
  #expect(kernel.contains("guard traceEvidenceValid() else"))
}
