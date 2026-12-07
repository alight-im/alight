import Foundation
import ProcessControl
import QemuExecutionEvidence

struct QemuSuiteAdapterInvocation: Equatable {
  let arch: String
  let serial: String
  let build: String
  let outputRoot: String
  let planPath: String
}

func parseQemuSuiteAdapterInvocation(_ arguments: [String]) -> QemuSuiteAdapterInvocation? {
  guard arguments.count == 6 else { return nil }
  let arch = arguments[0]
  let serial = arguments[1]
  let build = arguments[2]
  let linux = arguments[3]
  guard ["aarch64", "x64", "rv64"].contains(arch), linux.isEmpty,
    qemuSuiteSafeToken(serial), qemuSuiteSafeToken(build),
    serial.lowercased() != "collection.tsv",
    ![".plan.tsv", ".complete.tsv", ".definitions.tsv"].contains(where: {
      serial.lowercased().hasSuffix($0)
    })
  else { return nil }
  return QemuSuiteAdapterInvocation(
    arch: arch, serial: serial, build: build, outputRoot: arguments[4], planPath: arguments[5])
}

struct QemuSuiteFeatureConfiguration: Equatable {
  let nested: Bool
  let confidential: Bool
  let backend: String?
}

private func yesNo(_ value: String?) -> Bool? {
  value == "yes" ? true : value == "no" ? false : nil
}

// Parses the sidecar travelling with one conformance image. Keeping machine
// capabilities in a per-artifact record rather than process-wide environment
// lets one inventory enroll both x64 virtualization backends and both forms of
// an optional facility; the controller invokes this adapter once per machine.
func parseQemuSuiteMachineDescription(
  _ text: String, arch: String
) -> QemuSuiteFeatureConfiguration? {
  var lines = text.components(separatedBy: "\n")
  if lines.last == "" { lines.removeLast() }
  guard lines.first == "tarwin-qemu-machine\tv1",
    lines.last == "end\ttarwin-qemu-machine", lines.count >= 4
  else { return nil }
  var values: [String: String] = [:]
  for line in lines.dropFirst().dropLast() {
    let fields = line.components(separatedBy: "\t")
    guard fields.count == 2, values[fields[0]] == nil else { return nil }
    values[fields[0]] = fields[1]
  }
  guard let nested = yesNo(values["nested"]), let confidential = yesNo(values["confidential"])
  else { return nil }
  if arch == "x64" {
    guard let backend = values["backend"], ["vmx", "svm"].contains(backend), values.count == 3
    else { return nil }
    return QemuSuiteFeatureConfiguration(nested: nested, confidential: confidential, backend: backend)
  }
  guard values["backend"] == nil, values.count == 2 else { return nil }
  return QemuSuiteFeatureConfiguration(nested: nested, confidential: confidential, backend: nil)
}

// The adapter cannot learn the inventory's optional-facility declaration from
// the plan without becoming an echo of the thing it is meant to validate. It
// therefore compares the controller's planned execution/refusal form with the
// machine description that actually selected the QEMU CPU and image.
func qemuSuitePlanMatchesMachine(
  planKeys: [String], machine: QemuSuiteFeatureConfiguration
) -> Bool {
  let keys = Set(planKeys)
  guard keys.contains("hv.nested") == machine.nested,
    keys.contains("hv.reject-nested") != machine.nested,
    keys.contains("hv.confidential-attestation") == machine.confidential,
    keys.contains("hv.reject-confidential") != machine.confidential
  else { return false }
  if let backend = machine.backend {
    let required = backend == "vmx" ? "hv.vmx-ept" : "hv.svm-npt"
    let excluded = backend == "vmx" ? "hv.svm-npt" : "hv.vmx-ept"
    return keys.contains(required) && !keys.contains(excluded)
  }
  return true
}

func qemuSuiteBoundedInteger(
  _ text: String?, default defaultValue: Int, minimum: Int, maximum: Int
) -> Int? {
  guard let text else { return defaultValue }
  guard let value = qemuSuiteDecimal(text), (minimum...maximum).contains(value) else { return nil }
  return value
}

private func qemuSuiteSafeCPUOption(_ value: String) -> Bool {
  !value.isEmpty && value.utf8.count <= 128
    && value.utf8.allSatisfy {
      (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        || [43, 44, 45, 46, 61, 95].contains($0)  // + , - . = _
    }
}

// QEMU spelled the ratified RISC-V hypervisor extension `x-h` before 7.0 and
// `h` afterward. Parsing the emulator's own version keeps one harness usable
// across supported QEMU installations; an explicit override remains available
// for downstream QEMU builds with different feature spellings.
func qemuSuiteRV64CPU(versionOutput: String, override: String?) -> String? {
  if let override {
    return qemuSuiteSafeCPUOption(override) ? override : nil
  }
  guard let versionRange = versionOutput.range(of: "version ") else { return nil }
  let tail = versionOutput[versionRange.upperBound...]
  var majorText = ""
  for character in tail {
    guard character.isNumber else { break }
    majorText.append(character)
  }
  guard let major = Int(majorText) else { return nil }
  return major < 7 ? "max,x-h=true" : "max,h=true"
}

private func qemuVersionOutput(_ executable: String, environment: [String: String]) -> String? {
  let output = Pipe()
  let run = runControlledProcess(
    executable: executable,
    arguments: ["--version"],
    environment: environment,
    nullInput: FileHandle.nullDevice,
    output: output.fileHandleForWriting,
    timeout: 5,
    terminationGrace: 1)
  try? output.fileHandleForWriting.close()
  let data = output.fileHandleForReading.readDataToEndOfFile()
  try? output.fileHandleForReading.close()
  guard !run.expired, run.termination == .exit(0) else { return nil }
  return String(data: data, encoding: .utf8)
}

/// Whether the machine's own firmware writes to the first serial port before
/// the guest image runs. QEMU's rv64 `virt` machine boots the image through
/// supervisor firmware, which prints a banner; the aarch64 and x64 machines
/// enter the image directly.
func qemuSuiteFirmwareOwnsSerialFirst(arch: String) -> Bool { arch == "rv64" }

func qemuSuiteMachineArguments(
  arch: String, backend: String?, rv64CPU: String?
) -> [String]? {
  switch arch {
  case "aarch64":
    return ["-machine", "virt,virtualization=on,gic-version=3", "-cpu", "max"]
  case "x64":
    if backend == "vmx" {
      return ["-machine", "q35", "-cpu", "max,vmx=on"]
    }
    if backend == "svm" {
      return ["-machine", "q35", "-cpu", "max,vendor=AuthenticAMD,svm=on,npt=on"]
    }
    return nil
  case "rv64":
    guard let rv64CPU else { return nil }
    return ["-machine", "virt,aia=aplic-imsic,aia-guests=1", "-cpu", rv64CPU]
  default:
    return nil
  }
}

private func regularFile(_ url: URL) -> Bool {
  guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
    values.isRegularFile == true, values.isSymbolicLink == false
  else { return false }
  return true
}

private func readBoundedFile(_ url: URL, maximum: Int) -> Data? {
  guard regularFile(url),
    let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
    size > 0, size <= maximum,
    let data = try? Data(contentsOf: url)
  else { return nil }
  return data
}

private final class QemuSuiteSerialProbe {
  private enum State {
    case header, control, capture(Int), captureDelimiter, caseEnd, invalid
  }

  private let url: URL
  private var offset: UInt64 = 0
  private var state = State.header
  private var line = Data()
  private var lastCheck = Date.distantPast
  private var matchedAt: Date?

  init(url: URL) { self.url = url }

  private func finishLine(at now: Date) {
    guard let text = String(data: line, encoding: .utf8) else {
      state = .invalid
      return
    }
    switch state {
    case .header:
      if text == "begin\ttarwin-qemu-suite" { state = .control }
    case .control:
      if text == "end\ttarwin-qemu-suite\tcomplete"
        || text == "end\ttarwin-qemu-suite\tincomplete"
      {
        if matchedAt == nil { matchedAt = now }
      } else {
        let fields = text.components(separatedBy: "\t")
        guard fields.count == 4, fields[0] == "case-begin",
          qemuSuiteSafeToken(fields[1]), QemuSuiteCaseResult(rawValue: fields[2]) != nil,
          let bytes = qemuSuiteDecimal(fields[3]), bytes > 0,
          bytes <= qemuSuiteMaximumCaseCaptureBytes
        else {
          state = .invalid
          return
        }
        state = .capture(bytes)
      }
    case .caseEnd:
      state = .control
    case .capture, .captureDelimiter, .invalid:
      state = .invalid
    }
  }

  private func consume(_ byte: UInt8, at now: Date) {
    switch state {
    case .header, .control, .caseEnd:
      if byte == 0x0a {
        finishLine(at: now)
        line.removeAll(keepingCapacity: true)
      } else if line.count < 1024 {
        line.append(byte)
      } else {
        state = .invalid
      }
    case .capture(let remaining):
      let next = remaining - 1
      state = next == 0 ? .captureDelimiter : .capture(next)
    case .captureDelimiter:
      state = byte == 0x0a ? .caseEnd : .invalid
    case .invalid:
      break
    }
  }

  func complete() -> Bool {
    let now = Date()
    guard now.timeIntervalSince(lastCheck) >= 0.1 else { return false }
    lastCheck = now
    guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return false }
    if size > qemuSuiteMaximumTranscriptBytes + 1_024 { return true }
    let size64 = UInt64(size)
    if size64 > offset {
      guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
      defer { try? handle.close() }
      do { try handle.seek(toOffset: offset) } catch { return false }
      let requested = min(size64 - offset, UInt64(8 * 1024 * 1024))
      guard let chunk = try? handle.read(upToCount: Int(requested)), !chunk.isEmpty else { return false }
      offset += UInt64(chunk.count)
      for byte in chunk { consume(byte, at: now) }
    }
    // Captures are binary and may contain the terminator bytes. The probe
    // therefore parses framing instead of scanning raw serial text. A
    // conforming guest powers off after its real terminator; this delayed
    // stop only bounds a guest that failed that shutdown contract.
    guard let matchedAt else { return false }
    return now.timeIntervalSince(matchedAt) >= 5
  }
}

func writeQemuSuiteEvidence(
  root: URL, serial: String, frames: [QemuSuiteCaseFrame], arch: String, build: String
) -> Bool {
  for frame in frames {
    let directory = root.appendingPathComponent(serial).appendingPathComponent(frame.key)
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    } catch { return false }
    let stem = directory.appendingPathComponent("tarwin-1")
    let row = [
      "26.11.1", "qemu-suite", arch, serial, frame.key, "tarwin", build, "1",
      frame.result.rawValue,
    ].joined(separator: "\t") + "\n"
    do {
      try Data(row.utf8).write(to: stem.appendingPathExtension("tsv"), options: .withoutOverwriting)
      try frame.capture.write(to: stem.appendingPathExtension("log"), options: .withoutOverwriting)
    } catch { return false }
  }
  return true
}

private func qemuSuiteArtifact(directory: String, arch: String, build: String) -> URL {
  URL(fileURLWithPath: directory).appendingPathComponent(build + "." + arch + ".elf")
}

private func qemuSuiteMachineDescriptionURL(
  directory: String, arch: String, build: String, serial: String
) -> URL {
  URL(fileURLWithPath: directory)
    .appendingPathComponent(build + "." + arch + "." + serial + ".machine.tsv")
}

private func pathIsQemuOptionSafe(_ path: String) -> Bool {
  // QEMU's -fw_cfg and -serial option tuples use commas internally. Reject a
  // comma-containing evidence path rather than relying on undocumented escape
  // behavior; spaces and other ordinary pathname characters remain safe because
  // every argv element is passed without a shell.
  !path.contains(",")
}

func runQemuSuiteAdapter(
  arguments: [String], environment: [String: String]
) -> Int32 {
  guard let invocation = parseQemuSuiteAdapterInvocation(arguments) else {
    print("qemu-suite-adapter: invalid invocation")
    return 2
  }
  let root = URL(fileURLWithPath: invocation.outputRoot).standardizedFileURL
  let planURL = URL(fileURLWithPath: invocation.planPath).standardizedFileURL
  let definitionsURL = root.appendingPathComponent(invocation.serial + ".definitions.tsv")
  var isDirectory: ObjCBool = false
  guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory),
    isDirectory.boolValue,
    let planData = readBoundedFile(planURL, maximum: 1 << 20),
    let planText = String(data: planData, encoding: .utf8),
    let planKeys = parseQemuSuitePlan(planText),
    let definitionsData = readBoundedFile(definitionsURL, maximum: 1 << 20),
    let definitionsText = String(data: definitionsData, encoding: .utf8),
    let collection = qemuSuiteDefinitionsCollection(definitionsText)
  else {
    print("qemu-suite-adapter: invalid or inconsistent controller inputs")
    return 2
  }

  guard let imageDirectory = environment["TARWIN_QEMU_SUITE_IMAGE_DIR"],
    !imageDirectory.isEmpty
  else {
    print("qemu-suite-adapter: TARWIN_QEMU_SUITE_IMAGE_DIR is not set")
    return 2
  }
  let artifact = qemuSuiteArtifact(
    directory: imageDirectory, arch: invocation.arch, build: invocation.build)
  guard regularFile(artifact) else {
    print("qemu-suite-adapter: missing or non-regular conformance image")
    return 2
  }
  guard pathIsQemuOptionSafe(artifact.path), pathIsQemuOptionSafe(planURL.path),
    pathIsQemuOptionSafe(definitionsURL.path), pathIsQemuOptionSafe(root.path)
  else {
    print("qemu-suite-adapter: comma-containing paths cannot be represented in QEMU options")
    return 2
  }
  guard let imageHashBefore = sha256Hex(contentsOf: artifact) else {
    print("qemu-suite-adapter: unreadable conformance image")
    return 2
  }
  let machineDescriptionURL = qemuSuiteMachineDescriptionURL(
    directory: imageDirectory, arch: invocation.arch, build: invocation.build, serial: invocation.serial)
  guard let machineData = readBoundedFile(machineDescriptionURL, maximum: 4096),
    let machineText = String(data: machineData, encoding: .utf8),
    let machineDescription = parseQemuSuiteMachineDescription(machineText, arch: invocation.arch),
    qemuSuitePlanMatchesMachine(planKeys: planKeys, machine: machineDescription)
  else {
    print("qemu-suite-adapter: missing or plan-inconsistent machine description")
    return 2
  }

  guard let smp = qemuSuiteBoundedInteger(
    environment["TARWIN_QEMU_SMP"], default: 4, minimum: 1, maximum: 64),
    let memory = qemuSuiteBoundedInteger(
      environment["TARWIN_QEMU_MEMORY_MIB"], default: 512, minimum: 64, maximum: 65_536),
    let timeout = qemuSuiteBoundedInteger(
      environment["TARWIN_QEMU_TIMEOUT_SECONDS"], default: 900, minimum: 1, maximum: 7_200)
  else {
    print("qemu-suite-adapter: invalid numeric QEMU configuration")
    return 2
  }
  let path = environment["PATH"] ?? ""
  guard let qemuName = ["aarch64": "qemu-system-aarch64", "x64": "qemu-system-x86_64", "rv64": "qemu-system-riscv64"][invocation.arch],
    let qemu = executableInSearchPath(qemuName, path: path),
    let nice = executableInSearchPath("nice", path: path)
  else {
    print("qemu-suite-adapter: QEMU or nice discovery failed")
    return 2
  }

  var rv64CPU: String?
  if invocation.arch == "rv64" {
    guard let version = qemuVersionOutput(qemu, environment: environment),
      let cpu = qemuSuiteRV64CPU(
        versionOutput: version, override: environment["TARWIN_QEMU_RV64_CPU"])
    else {
      print("qemu-suite-adapter: cannot select the rv64 hypervisor CPU model")
      return 2
    }
    rv64CPU = cpu
  }
  guard let machine = qemuSuiteMachineArguments(
    arch: invocation.arch, backend: machineDescription.backend, rv64CPU: rv64CPU)
  else {
    print("qemu-suite-adapter: cannot compose QEMU machine arguments")
    return 2
  }

  let serialDirectory = root.appendingPathComponent(invocation.serial)
  let qemuDirectory = serialDirectory.appendingPathComponent("qemu")
  let serialURL = qemuDirectory.appendingPathComponent("serial.log")
  let processLogURL = qemuDirectory.appendingPathComponent("process.log")
  let machineCopyURL = qemuDirectory.appendingPathComponent("machine.tsv")
  let executionURL = qemuDirectory.appendingPathComponent("execution.tsv")
  guard !FileManager.default.fileExists(atPath: serialDirectory.path),
    (try? FileManager.default.createDirectory(at: qemuDirectory, withIntermediateDirectories: true)) != nil,
    FileManager.default.createFile(atPath: processLogURL.path, contents: nil),
    let processLog = try? FileHandle(forWritingTo: processLogURL)
  else {
    print("qemu-suite-adapter: cannot create QEMU logs")
    return 2
  }

  // x64 VMX/SVM are architectural CPU evidence, not behavior QEMU may
  // silently omit under TCG. Those suites use KVM so a backend mismatch or
  // unavailable hardware virtualization fails the machine instead of booting
  // an easier CPU model. Cross-architecture aarch64/rv64 machines remain TCG.
  let accelerator = invocation.arch == "x64" ? "kvm" : "tcg"
  let qemuArguments = [
    "-n", "10", qemu,
    "-accel", accelerator,
    "-smp", String(smp),
    "-m", String(memory),
    "-display", "none",
    "-nodefaults",
    "-monitor", "none",
    "-no-reboot",
    "-kernel", artifact.path,
    "-fw_cfg", "name=opt/tarwin/collection,string=" + collection.uuidString,
    "-fw_cfg", "name=opt/tarwin/plan,file=" + planURL.path,
    "-fw_cfg", "name=opt/tarwin/definitions,file=" + definitionsURL.path,
    "-serial", "file:" + serialURL.path,
  ] + machine
  let probe = QemuSuiteSerialProbe(url: serialURL)
  print("qemu-suite-adapter: booting \(invocation.arch) image sha256 \(imageHashBefore)")
  let run = runControlledProcess(
    executable: nice,
    arguments: qemuArguments,
    environment: environment,
    nullInput: FileHandle.nullDevice,
    output: processLog,
    timeout: TimeInterval(timeout),
    terminationGrace: 5,
    stopWhen: { probe.complete() })

  try? processLog.close()
  guard let imageHashAfter = sha256Hex(contentsOf: artifact), imageHashAfter == imageHashBefore else {
    print("qemu-suite-adapter: conformance image changed during execution")
    return 1
  }
  guard let serialData = readBoundedFile(
    serialURL, maximum: qemuSuiteMaximumTranscriptBytes),
    let transcript = parseQemuSuiteTranscript(
      serialData, firmwarePreamble: qemuSuiteFirmwareOwnsSerialFirst(arch: invocation.arch))
  else {
    print("qemu-suite-adapter: missing or malformed guest transcript")
    return 1
  }
  let planHash = sha256Hex(planData)
  let definitionsHash = sha256Hex(definitionsData)
  guard validatedQemuSuiteTranscript(
    transcript,
    arch: invocation.arch,
    build: invocation.build,
    collection: collection,
    planKeys: planKeys,
    planSHA256: planHash,
    definitionsSHA256: definitionsHash,
    processors: smp)
  else {
    print("qemu-suite-adapter: guest transcript does not bind this collection and plan")
    return 1
  }
  // The guest contract ends in machine poweroff, so QEMU itself must exit
  // zero. A SIGTERM following the terminator is a bounded cleanup of a guest
  // that failed that contract, never an alternative successful completion.
  guard !run.expired, run.termination == .exit(0) else {
    print(
      run.expired
        ? "qemu-suite-adapter: QEMU reached its timeout"
        : "qemu-suite-adapter: QEMU did not finish cleanly")
    return 1
  }
  guard let transcriptHash = QemuExecutionEvidenceFormat.sha256Hex(contentsOf: serialURL),
    let processLogHash = QemuExecutionEvidenceFormat.sha256Hex(contentsOf: processLogURL),
    (try? machineData.write(to: machineCopyURL, options: .withoutOverwriting)) != nil
  else {
    print("qemu-suite-adapter: cannot seal QEMU execution artifacts")
    return 1
  }
  let executionRecord = QemuExecutionEvidenceRecord(
    machineProcessors: UInt64(smp), startedProcessors: UInt64(transcript.startedProcessors),
    memoryMiB: UInt64(memory), accelerator: accelerator,
    nested: machineDescription.nested, confidential: machineDescription.confidential,
    backend: machineDescription.backend, imageSHA256: imageHashBefore,
    machineDescriptionSHA256: sha256Hex(machineData), planSHA256: planHash,
    definitionsSHA256: definitionsHash, transcriptSHA256: transcriptHash,
    processLogSHA256: processLogHash)
  let executionText = QemuExecutionEvidenceFormat.artifactText(
    collection: collection, arch: invocation.arch, serial: invocation.serial,
    build: invocation.build, record: executionRecord)
  guard (try? executionText.write(to: executionURL, atomically: false, encoding: .utf8)) != nil,
    writeQemuSuiteEvidence(
      root: root, serial: invocation.serial, frames: transcript.cases,
      arch: invocation.arch, build: invocation.build)
  else {
    print("qemu-suite-adapter: cannot write evidence rows")
    return 1
  }

  print(
    "qemu-suite-adapter: \(transcript.completion.rawValue) transcript with \(transcript.cases.count) cases"
  )
  return transcript.completion == .complete ? 0 : 1
}

public func runQemuSuiteAdapter(_ arguments: [String]) -> Int32 {
  runQemuSuiteAdapter(arguments: arguments, environment: ProcessInfo.processInfo.environment)
}
