import BootChainEvidence
import Foundation

// Host evaluator of the end-to-end boot harness.
//
//   tarwin-boot-e2e evaluate <architecture> <configuration> <console capture> [<ledger>] [--record]
//   tarwin-boot-e2e kernel-entry <architecture> <configuration> <outcome> [<ledger>] [--record]
//   tarwin-boot-e2e tarboot <architecture> <configuration> <build outcome> <console capture|-> <kernel stage> [<ledger>] [--record]
//   tarwin-boot-e2e tarboot-state <console capture>
//   tarwin-boot-e2e ledger-check <ledger> <architecture>:<configuration>...
//   tarwin-boot-e2e composition-check [--report <tsv>] <ledger> <architecture>:<configuration>:<build outcome>...
//   tarwin-boot-e2e w0-check [--report <tsv>] <ledger> <architecture>:signed-w0:<builds|unbuildable>...
//   tarwin-boot-e2e staged-kernel <architecture> <configuration> <build outcome> <kernel stage> <exceptions> [<ledger>] [--record]
//   tarwin-boot-e2e kernel-probe <architecture> <configuration> <build outcome> <preempt|panic|observe|guard|shootdown|lockup> <kernel stage> <previous panic word> <panic tails word> <panic code digits> <exceptions> [<ledger>] [--record]
//   tarwin-boot-e2e kernel-stage <monitor socket> <scratch file> <ram base> <ram bytes> [--quit]
//   tarwin-boot-e2e counter <monitor socket>
//   tarwin-boot-e2e end-machine <monitor socket>
//   tarwin-boot-e2e benchmark [<megabytes>]
//
// `evaluate` reads the firmware console capture of one QEMU boot, prints where
// the section 6 chain stopped and, given a ledger, compares it with the
// recorded boundary. `kernel-entry` does the same for the outcome of the
// signed kernel entry, which `run.sh` establishes. `tarboot` evaluates a boot
// through one of tarboot's own images from its console and the stage the
// kernel published (`kernel-stage` reads that out of the running machine);
// `staged-kernel` a composed kernel entered directly, and `kernel-probe` one
// of its conformance variants (the previous panic word, panic tails word and
// panic code digits are the hexadecimal words the kernel published for the
// panic record it found, or `unreadable`). A kernel stage is `none`, the
// kernel's name for the stage or the published word in hexadecimal; the
// kernel's stage numbers are read from its declaration, the file
// `TARWIN_KERNEL_STAGES` names. All
// exit 0 when they agree (or the boot was recorded
// with `--record`), 1 when they differ and 2 when it could not run.

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data(("tarwin-boot-e2e: " + message + "\n").utf8))
  exit(2)
}

func describe(_ result: ChainResult) -> String {
  guard let boundary = result.boundary else { return "complete boot chain" }
  let reached = result.reached.map { "reached " + $0.rawValue } ?? "reached nothing"
  return reached + ", stopped before " + boundary.rawValue + " ("
    + result.reasons.map(\.rawValue).joined(separator: ", ") + ")"
}

let ledgerHeader = """
  # Recorded boundary of each end-to-end QEMU boot (see README.md).
  # architecture, firmware configuration, last stage reached, boundary stage, reasons.
  # Written by `run.sh --record`; do not edit by hand.

  """

/// Compare `result` with the ledger at `path`, or record it there.
func settle(_ result: ChainResult, for key: BoundaryLedger.Key, ledger path: String, record: Bool)
  -> Never
{
  var ledger = BoundaryLedger()
  if let existing = FileManager.default.contents(atPath: path) {
    do { ledger = try BoundaryLedger(text: String(decoding: existing, as: UTF8.self)) } catch {
      fail("malformed ledger " + path + ": \(error)")
    }
  } else if !record {
    fail("cannot read ledger " + path)
  }
  if record {
    ledger.record(result, for: key)
    do {
      try Data((ledgerHeader + ledger.text).utf8).write(
        to: URL(fileURLWithPath: path), options: .atomic)
    } catch { fail("cannot write ledger " + path + ": \(error)") }
    print("recorded")
    exit(0)
  }
  switch ledger.compare(result, for: key) {
  case .agrees:
    print("agrees with the recorded boundary")
    exit(0)
  case .advanced(let from):
    print("ADVANCED past the recorded boundary: was " + describe(from))
  case .regressed(let from):
    print("REGRESSED from the recorded boundary: was " + describe(from))
  case .reasonsChanged(let from):
    print("REASONS CHANGED at the recorded boundary: was " + describe(from))
  case .unrecorded:
    print("UNRECORDED: the ledger has no entry for this boot")
  }
  exit(1)
}

func split(_ arguments: [String]) -> (positional: [String], record: Bool) {
  (arguments.filter { $0 != "--record" }, arguments.contains("--record"))
}

/// Fail fast when the ledger does not record every boot a run is about to
/// make. `run.sh` passes its selected architecture/configuration pairs; a
/// missing entry is a harness inconsistency, not a boot verdict.
func ledgerCheck(_ arguments: [String]) -> Never {
  guard arguments.count >= 2, let bytes = FileManager.default.contents(atPath: arguments[0])
  else { fail("usage: ledger-check <ledger> <architecture>:<configuration>...") }
  let ledger: BoundaryLedger
  do { ledger = try BoundaryLedger(text: String(decoding: bytes, as: UTF8.self)) } catch {
    fail("malformed ledger " + arguments[0] + ": \(error)")
  }
  var keys: [BoundaryLedger.Key] = []
  for argument in arguments.dropFirst() {
    let parts = argument.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 2, let architecture = Architecture(rawValue: String(parts[0])),
      !parts[1].isEmpty
    else { fail("usage: ledger-check <ledger> <architecture>:<configuration>...") }
    keys.append(.init(architecture: architecture, configuration: String(parts[1])))
  }
  let missing = ledger.missing(keys)
  guard missing.isEmpty else {
    for key in missing {
      print("unrecorded boot: " + key.architecture.rawValue + " " + key.configuration)
    }
    exit(1)
  }
  print("every selected boot is recorded")
  exit(0)
}

/// Split a leading `--report <path>` option from a check's arguments. The
/// report is the machine-readable evidence the host-suite runner preserves
/// out of the checker's scratch work directory.
func splitReport(_ arguments: [String]) -> (report: String?, rest: [String]) {
  if arguments.count >= 2, arguments[0] == "--report" {
    return (arguments[1], Array(arguments.dropFirst(2)))
  }
  return (nil, arguments)
}

/// Write the check's machine-readable rows when the run was given a report
/// path. A report that cannot be written is missing evidence, so the check
/// is unavailable rather than passed.
func writeReport(_ report: BoundaryValidationReport, to path: String?) {
  guard let path else { return }
  do {
    try Data(report.text.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
  } catch { fail("cannot write report " + path + ": \(error)") }
}

/// Check the composition outcomes a bootless artifact run established against
/// the direct-kernel entries of the ledger. This never boots anything and
/// therefore never advances a boundary itself: when a composition that was
/// unbuildable now builds, the run fails until the QEMU boot is performed and
/// the new boundary is recorded in the same change.
func compositionCheck(_ arguments: [String]) -> Never {
  let (reportPath, positional) = splitReport(arguments)
  guard positional.count >= 2, let bytes = FileManager.default.contents(atPath: positional[0])
  else { fail("usage: composition-check [--report <tsv>] <ledger> <architecture>:<configuration>:<build outcome>...") }
  let ledger: BoundaryLedger
  do { ledger = try BoundaryLedger(text: String(decoding: bytes, as: UTF8.self)) } catch {
    fail("malformed ledger " + positional[0] + ": \(error)")
  }
  var failures = 0
  var report = BoundaryValidationReport()
  for argument in positional.dropFirst() {
    let parts = argument.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 3, let architecture = Architecture(rawValue: String(parts[0])),
      let build = BuildOutcome(rawValue: String(parts[2]))
    else { fail("usage: composition-check [--report <tsv>] <ledger> <architecture>:<configuration>:<build outcome>...") }
    let key = BoundaryLedger.Key(architecture: architecture, configuration: String(parts[1]))
    let consistency: CompositionConsistency
    do { consistency = try ledger.compositionConsistency(for: key, build: build) } catch {
      fail("composition-check: \(key.configuration) is not a direct kernel configuration")
    }
    let name = key.architecture.rawValue + " " + key.configuration
    var verdict: BoundaryValidationReport.Verdict = .agrees
    var detail = "-"
    switch consistency {
    case .agrees:
      print(name + ": composition evidence agrees with the recorded boundary")
    case .unrecorded:
      print(name + ": UNRECORDED: the ledger has no entry for this boot")
      verdict = .unrecorded
      failures += 1
    case .compositionRegressed(let recorded):
      print(name + ": REGRESSED: the composition no longer builds; the ledger records " + describe(recorded))
      verdict = .regressed
      detail = describe(recorded)
      failures += 1
    case .compositionBoundaryStale(let recorded, let build):
      print(
        name + ": STALE: the composition is " + build.rawValue
          + "; the ledger still records " + describe(recorded)
          + ". Boot it under QEMU and record the new boundary")
      verdict = .stale
      detail = describe(recorded)
      failures += 1
    case .partialMarkerMissing(let recorded):
      print(name + ": INCONSISTENT: a partial composition's partial marker is missing from " + describe(recorded))
      verdict = .inconsistent
      detail = describe(recorded)
      failures += 1
    case .partialMarkerStale(let recorded):
      print(name + ": INCONSISTENT: a complete composition is recorded with the partial marker in " + describe(recorded))
      verdict = .inconsistent
      detail = describe(recorded)
      failures += 1
    }
    report.record(
      architecture: key.architecture.rawValue, configuration: key.configuration,
      verdict: verdict, detail: detail)
  }
  writeReport(report, to: reportPath)
  exit(failures == 0 ? 0 : 1)
}

/// Check signed W0 artifact facts established without a machine against the
/// ledger. A newly assembling image makes only the exact unbuildable boundary
/// stale; boundaries past it already imply that the image assembled.
func w0Check(_ arguments: [String]) -> Never {
  let (reportPath, positional) = splitReport(arguments)
  guard positional.count >= 2, let bytes = FileManager.default.contents(atPath: positional[0])
  else { fail("usage: w0-check [--report <tsv>] <ledger> <architecture>:signed-w0:<builds|unbuildable>...") }
  let ledger: BoundaryLedger
  do { ledger = try BoundaryLedger(text: String(decoding: bytes, as: UTF8.self)) } catch {
    fail("malformed ledger " + positional[0] + ": \(error)")
  }
  var failures = 0
  var report = BoundaryValidationReport()
  for argument in positional.dropFirst() {
    let parts = argument.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 3, let architecture = Architecture(rawValue: String(parts[0])),
      parts[2] == "builds" || parts[2] == "unbuildable"
    else { fail("usage: w0-check [--report <tsv>] <ledger> <architecture>:signed-w0:<builds|unbuildable>...") }
    let key = BoundaryLedger.Key(architecture: architecture, configuration: String(parts[1]))
    let consistency: W0Consistency
    do {
      consistency = try ledger.w0Consistency(for: key, imageBuildable: parts[2] == "builds")
    } catch {
      fail("w0-check: \(key.configuration) is not the signed W0 configuration")
    }
    let name = key.architecture.rawValue + " " + key.configuration
    var verdict: BoundaryValidationReport.Verdict = .agrees
    var detail = "-"
    switch consistency {
    case .agrees:
      print(name + ": W0 artifact evidence agrees with the recorded boundary")
    case .unrecorded:
      print(name + ": UNRECORDED: the ledger has no entry for this boot")
      verdict = .unrecorded
      failures += 1
    case .imageRegressed(let recorded):
      print(name + ": REGRESSED: the signed W0 artifact no longer assembles; the ledger records " + describe(recorded))
      verdict = .regressed
      detail = describe(recorded)
      failures += 1
    case .imageBoundaryStale(let recorded):
      print(
        name + ": STALE: the signed W0 artifact assembles; the ledger still records "
          + describe(recorded) + ". Boot it under QEMU and record the new boundary")
      verdict = .stale
      detail = describe(recorded)
      failures += 1
    }
    report.record(
      architecture: key.architecture.rawValue, configuration: key.configuration,
      verdict: verdict, detail: detail)
  }
  writeReport(report, to: reportPath)
  exit(failures == 0 ? 0 : 1)
}

func evaluate(_ arguments: [String]) -> Never {
  let (positional, record) = split(arguments)
  guard positional.count == 3 || positional.count == 4,
    let architecture = Architecture(rawValue: positional[0])
  else { fail("usage: evaluate <aarch64|x64|rv64> <configuration> <console> [<ledger>] [--record]") }
  let key = BoundaryLedger.Key(architecture: architecture, configuration: positional[1])
  guard let console = FileManager.default.contents(atPath: positional[2]) else {
    fail("cannot read console capture " + positional[2])
  }
  let report = GuestReport(console: console)
  let result = report.chainResult()
  for marker in report.markers {
    print("  " + marker.name + (marker.value.map { " 0x" + String($0, radix: 16) } ?? ""))
  }
  print(key.architecture.rawValue + " " + key.configuration + ": " + describe(result))
  guard positional.count == 4 else { exit(0) }
  settle(result, for: key, ledger: positional[3], record: record)
}

func kernelEntry(_ arguments: [String]) -> Never {
  let (positional, record) = split(arguments)
  guard positional.count == 3 || positional.count == 4,
    let architecture = Architecture(rawValue: positional[0]),
    let outcome = KernelEntryOutcome(rawValue: positional[2])
  else {
    fail(
      "usage: kernel-entry <aarch64|x64|rv64> <configuration> <"
        + KernelEntryOutcome.allCases.map(\.rawValue).joined(separator: "|")
        + "> [<ledger>] [--record]")
  }
  let key = BoundaryLedger.Key(architecture: architecture, configuration: positional[1])
  print(key.architecture.rawValue + " " + key.configuration + ": " + describe(outcome.chainResult))
  guard positional.count == 4 else { exit(0) }
  settle(outcome.chainResult, for: key, ledger: positional[3], record: record)
}

/// The kernel's stage numbers, from the declaration the environment names
/// (`TARWIN_KERNEL_STAGES`: the kernel composition's `BootRecord.swift`).
func kernelStageTable() -> KernelStageTable {
  guard let path = ProcessInfo.processInfo.environment["TARWIN_KERNEL_STAGES"] else {
    fail("TARWIN_KERNEL_STAGES does not name the kernel's stage declaration")
  }
  guard let source = FileManager.default.contents(atPath: path),
    let table = KernelStageTable(declaration: String(decoding: source, as: UTF8.self))
  else { fail("no kernel stage declaration in " + path) }
  return table
}

/// The kernel stage an argument names; `.some(nil)` for `none`. A stage is
/// the kernel's name for it, the published word in hexadecimal, or what
/// `kernel-stage` prints for a stage this harness does not know (`<number>`
/// or `<name>=<number>`).
func stageArgument(_ text: String) -> KernelStage?? {
  if text == "none" || text == "unreadable" { return .some(nil) }
  if let stage = KernelStage(name: text) { return stage }
  if text.count == 16, let word = UInt64(text, radix: 16) {
    return KernelStage(word: word, table: kernelStageTable())
  }
  let parts = text.split(separator: "=", omittingEmptySubsequences: false)
  guard parts.count <= 2, let last = parts.last, let number = UInt8(last), number != 0 else {
    return nil
  }
  return .other(number, name: parts.count == 2 ? String(parts[0]) : nil)
}

func tarboot(_ arguments: [String]) -> Never {
  let leftMemory = arguments.contains("--left-memory")
  let (positional, record) = split(arguments.filter { $0 != "--left-memory" })
  guard positional.count == 5 || positional.count == 6,
    let architecture = Architecture(rawValue: positional[0]),
    let build = BuildOutcome(rawValue: positional[2]), let stage = stageArgument(positional[4])
  else {
    fail(
      "usage: tarboot <aarch64|x64|rv64> <configuration> <"
        + BuildOutcome.allCases.map(\.rawValue).joined(separator: "|")
        + "> <console|-> <kernel stage> [<ledger>] [--record] [--left-memory]")
  }
  let key = BoundaryLedger.Key(architecture: architecture, configuration: positional[1])
  var console = TarbootConsole()
  if positional[3] != "-" {
    guard let capture = FileManager.default.contents(atPath: positional[3]) else {
      fail("cannot read console capture " + positional[3])
    }
    console = TarbootConsole(console: capture)
    // On the Secure Boot chains that use the platform stand-in, tarboot can
    // otherwise print exactly the same admission refusal whether firmware
    // started the stand-in or bypassed it and started tarboot directly.
    if positional[1] == "secure-uefi" {
      do {
        try TarbootConsole.validateSecureUEFIStart(console: console)
      } catch {
        fail("secure-uefi reached tarboot without the platform stand-in")
      }
    }
    for code in console.diagnostics { print("  TARWIN-B" + String(format: "%04d", code)) }
    if let refusal = console.refusal { print("  tarboot: " + refusal) }
  }
  let result = console.chainResult(build: build, stage: stage, leftMemory: leftMemory)
  print(key.architecture.rawValue + " " + key.configuration + ": " + describe(result))
  guard positional.count == 6 else { exit(0) }
  settle(result, for: key, ledger: positional[5], record: record)
}

/// What a tarboot console shows so far, for a runner deciding whether to keep
/// waiting: `running`, `admitted` (the platform is admitted and nothing is
/// refused or installed yet), `refused` or `installed`.
func tarbootState(_ arguments: [String]) -> Never {
  guard arguments.count == 1 else { fail("usage: tarboot-state <console capture>") }
  let console = TarbootConsole(console: FileManager.default.contents(atPath: arguments[0]) ?? Data())
  print(
    console.kernelInstalled
      ? "installed" : console.finished ? "refused" : console.platformAdmitted ? "admitted" : "running")
  exit(0)
}

func stagedKernel(_ arguments: [String]) -> Never {
  let (positional, record) = split(arguments)
  guard positional.count == 5 || positional.count == 6,
    let architecture = Architecture(rawValue: positional[0]),
    let build = BuildOutcome(rawValue: positional[2]), let stage = stageArgument(positional[3]),
    let exceptions = Int(positional[4]), exceptions >= 0
  else {
    fail(
      "usage: staged-kernel <aarch64|x64|rv64> <configuration> <"
        + BuildOutcome.allCases.map(\.rawValue).joined(separator: "|")
        + "> <kernel stage> <exceptions> [<ledger>] [--record]")
  }
  let key = BoundaryLedger.Key(architecture: architecture, configuration: positional[1])
  let result = stagedKernelResult(build: build, stage: stage, exceptions: exceptions)
  print(key.architecture.rawValue + " " + key.configuration + ": " + describe(result))
  guard positional.count == 6 else { exit(0) }
  settle(result, for: key, ledger: positional[5], record: record)
}

func kernelProbe(_ arguments: [String]) -> Never {
  let (positional, record) = split(arguments)
  guard positional.count == 9 || positional.count == 10,
    let architecture = Architecture(rawValue: positional[0]),
    let build = BuildOutcome(rawValue: positional[2]),
    let probe = KernelProbe(rawValue: positional[3]), let stage = stageArgument(positional[4]),
    positional[5] == "unreadable" || UInt64(positional[5], radix: 16) != nil,
    positional[6] == "unreadable" || UInt64(positional[6], radix: 16) != nil,
    positional[7] == "unreadable" || UInt64(positional[7], radix: 16) != nil,
    let exceptions = Int(positional[8]), exceptions >= 0
  else {
    fail(
      "usage: kernel-probe <aarch64|x64|rv64> <configuration> <"
        + BuildOutcome.allCases.map(\.rawValue).joined(separator: "|") + "> <"
        + KernelProbe.allCases.map(\.rawValue).joined(separator: "|")
        + "> <kernel stage> <previous panic word|unreadable> <panic tails word|unreadable> <panic code digits|unreadable> <exceptions> [<ledger>] [--record]"
    )
  }
  let key = BoundaryLedger.Key(architecture: architecture, configuration: positional[1])
  let result = kernelProbeResult(
    build: build, probe: probe, stage: stage, previousPanic: UInt64(positional[5], radix: 16),
    tails: UInt64(positional[6], radix: 16), panicDigits: UInt64(positional[7], radix: 16),
    exceptions: exceptions)
  print(key.architecture.rawValue + " " + key.configuration + ": " + describe(result))
  guard positional.count == 10 else { exit(0) }
  settle(result, for: key, ledger: positional[9], record: record)
}

/// Reading a console capture is one pass over its bytes: the time per byte
/// does not grow with the capture. Measures two sizes and reports both rates.
func benchmark(_ arguments: [String]) -> Never {
  let megabytes = arguments.first.flatMap { Int($0) } ?? 64
  guard megabytes >= 2 else { fail("benchmark needs at least 2 megabytes") }
  func capture(_ bytes: Int) -> [UInt8] {
    // Firmware chatter with a marker line every few hundred bytes, and many
    // partial prefix matches (the worst case for the scanner).
    let noise = Array("\u{1b}[2J\u{1b}[01;01HBdsDxe: loading Boot0001 TARWIN-E TARWIN-E2 T\r\n".utf8)
    let marker = Array("TARWIN-E2E uefi-revision 20046\r\n".utf8)
    var out: [UInt8] = []
    out.reserveCapacity(bytes + noise.count * 4 + marker.count)
    while out.count < bytes {
      for _ in 0..<4 { out.append(contentsOf: noise) }
      out.append(contentsOf: marker)
    }
    return out
  }
  var rates: [Double] = []
  for size in [megabytes / 2, megabytes] {
    let bytes = capture(size << 20)
    let clock = ContinuousClock()
    var count = 0
    let elapsed = clock.measure { count = GuestReport(console: bytes).markers.count }
    let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    let rate = Double(bytes.count) / seconds / 1_048_576
    rates.append(rate)
    print("\(size) MiB capture, \(count) markers: \(String(format: "%.3f", seconds)) s, \(String(format: "%.0f", rate)) MiB/s")
  }
  // Linear: doubling the capture must not halve the rate.
  if rates[1] < rates[0] / 2 {
    print("FAIL: rate fell from \(Int(rates[0])) to \(Int(rates[1])) MiB/s as the capture doubled")
    exit(1)
  }
  print("rate holds as the capture doubles")

  // A tarboot console is read the same way, a line at a time.
  func measure(_ what: String, _ sizes: [Int], _ body: (Int) -> Void) {
    var rates: [Double] = []
    for size in sizes {
      let clock = ContinuousClock()
      let elapsed = clock.measure { body(size) }
      let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
      let rate = Double(size) / seconds
      rates.append(rate)
      print("\(what), \(size) MiB: \(String(format: "%.4f", seconds)) s, \(String(format: "%.0f", rate)) MiB/s")
    }
    if rates[1] < rates[0] / 2 {
      print("FAIL: \(what) rate fell as the input doubled")
      exit(1)
    }
  }
  let consoles = [megabytes / 2, megabytes].map { capture($0 << 20) }
  var next = 0
  measure("tarboot console", [megabytes / 2, megabytes]) { _ in
    let console = TarbootConsole(console: consoles[next])
    next += 1
    if console.started { print("FAIL: firmware chatter read as tarboot's start"); exit(1) }
  }
  // The stage word is found by one read per page: the cost is the page
  // count of the span, far below reading it. Spans of 256 MiB and more,
  // with the word in the last page.
  let pages = [megabytes * 8, megabytes * 16]
  let table = KernelStageTable(declaration: "enum BootStage: UInt8 {\n  case memory = 1\n}\n")!
  measure("kernel stage word", pages) { size in
    let bytes = size << 20
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 4096)
    defer { memory.deallocate() }
    memory.initializeMemory(as: UInt8.self, repeating: 0)
    memory.storeBytes(
      of: (KernelStage.mark | 1).littleEndian,
      toByteOffset: bytes - KernelStage.pageGranule + KernelStage.wordOffsetInPage, as: UInt64.self)
    guard let found = KernelStage.find(inPages: UnsafeRawBufferPointer(memory), table: table),
      found.stage == .memory
    else { print("FAIL: the stage word was not found"); exit(1) }
  }
  exit(0)
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "evaluate": evaluate(Array(arguments.dropFirst()))
case "kernel-entry": kernelEntry(Array(arguments.dropFirst()))
case "tarboot": tarboot(Array(arguments.dropFirst()))
case "tarboot-state": tarbootState(Array(arguments.dropFirst()))
case "ledger-check": ledgerCheck(Array(arguments.dropFirst()))
case "composition-check": compositionCheck(Array(arguments.dropFirst()))
case "w0-check": w0Check(Array(arguments.dropFirst()))
case "staged-kernel": stagedKernel(Array(arguments.dropFirst()))
case "kernel-probe": kernelProbe(Array(arguments.dropFirst()))
case "kernel-stage": kernelStage(Array(arguments.dropFirst()))
case "counter": programCounter(Array(arguments.dropFirst()))
case "end-machine": endMachine(Array(arguments.dropFirst()))
case "benchmark": benchmark(Array(arguments.dropFirst()))
default: fail("usage: tarwin-boot-e2e evaluate|kernel-entry|tarboot|tarboot-state|ledger-check|composition-check|w0-check|staged-kernel|kernel-probe|kernel-stage|counter|end-machine|benchmark …")
}
