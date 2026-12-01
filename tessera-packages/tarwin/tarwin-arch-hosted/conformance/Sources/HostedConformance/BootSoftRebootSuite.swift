import KCore
import Tarboot
import TarbootSet
import TarwinArchHostedMachine
import TarwinBoot
import TarwinImage
import TarwinImageLink
import TarwinUpdate
import TarwinUpdateAuthority
import TarwinUpdateHosted

#if os(macOS)
  import Foundation
#elseif os(Linux)
  import Glibc
#endif

// `boot.soft-reboot`: Tarwin §29.3 over real hosted virtual CPUs. The boot
// set is a canonical archive around a kernel image linked by the production
// kernel-image linker; the sequence, kernel admission, image placement,
// measurement, handoff, processor parking and arrival validation are the
// production tarwin-update and tarwin-boot paths. The train authority is a
// small conformance key chain: cryptographic platform enrollment is boot
// policy evidence elsewhere, while the behavior under test here is the
// soft-reboot state machine and its machine boundary.

private func hostedSoftRebootDigest(_ bytes: [UInt8]) -> Digest256 {
  bytes.withUnsafeBytes { SHA256.hash($0) }
}

private func hostedSoftRebootDigestBytes(_ digest: Digest256) -> [UInt8] {
  (0..<32).map { digest.byte($0) }
}

private func hostedSoftRebootTrain(_ year: UInt8, _ month: UInt8, _ week: UInt8) -> TarwinTrainVersion? {
  TarwinTrainVersion(year: year, month: month, week: week)
}

/// A static position-independent link shaped like the linker's input for a
/// kernel: executable, read-only, relocated and writable data, zero-fill and
/// the dynamic relocation records `linkKernelImage` consumes.
private func hostedSoftRebootStaticKernelLink(_ architecture: KernelImageArchitecture) -> [UInt8] {
  func little<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
    (0..<MemoryLayout<T>.size).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
  }
  let page = imagePage(architecture.machine)
  let relative: UInt32 = architecture == .aarch64 ? 1027 : architecture == .x64 ? 8 : 3
  let slots = 64
  let codeBytes = 4096
  let codeAt = page
  let codePages = (UInt64(codeBytes) + page - 1) / page
  let readOnlyAt = codeAt + codePages * page
  let relocatedAt = readOnlyAt + page
  let dataAt = relocatedAt + 2 * page
  let zeroFillAt = dataAt + UInt64(slots * 8)
  let dynamicAt = (zeroFillAt + 20000 + 2 * page) / page * page
  var file = [UInt8](repeating: 0, count: 64)
  var names: [UInt8] = [0]
  var headers: [[UInt8]] = [[UInt8](repeating: 0, count: 64)]
  func add(
    _ name: String, type: UInt32, flags: UInt64, address: UInt64, content: [UInt8],
    size: UInt64? = nil, entrySize: UInt64 = 0
  ) {
    let nameAt = UInt32(names.count)
    names += Array(name.utf8) + [0]
    while file.count % 16 != 0 { file.append(0) }
    let offset = UInt64(file.count)
    file += content
    headers.append(
      little(nameAt) + little(type) + little(flags) + little(address) + little(offset)
        + little(size ?? UInt64(content.count)) + little(UInt32(0)) + little(UInt32(0))
        + little(UInt64(8)) + little(entrySize))
  }
  add(
    ".text", type: 1, flags: 6, address: codeAt,
    content: (0..<codeBytes).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 1) })
  add(
    ".rodata", type: 1, flags: 2, address: readOnlyAt,
    content: (0..<128).map { UInt8(truncatingIfNeeded: $0 &* 3 &+ 5) })
  add(
    ".data.rel.ro", type: 1, flags: 3, address: relocatedAt,
    content: [UInt8](repeating: 0xee, count: slots * 8))
  add(".data", type: 1, flags: 3, address: dataAt, content: [UInt8](repeating: 0x11, count: slots * 8))
  add(".bss", type: 8, flags: 3, address: zeroFillAt, content: [], size: 20000)
  var table: [UInt8] = []
  for slot in 0..<slots {
    table += little(relocatedAt + UInt64(slot * 8)) + little(UInt64(relative))
    table += little(codeAt + UInt64(slot * 8 % codeBytes))
    table += little(dataAt + UInt64(slot * 8)) + little(UInt64(relative)) + little(readOnlyAt + 8)
  }
  add(".rela.dyn", type: 4, flags: 2, address: dynamicAt, content: table, entrySize: 24)
  add(
    ".dynamic", type: 6, flags: 3, address: dynamicAt + page * 2,
    content: [UInt8](repeating: 0, count: 32), entrySize: 16)
  add(".comment", type: 1, flags: 0x30, address: 0, content: Array("linker".utf8))
  let namesAt = UInt32(names.count)
  names += Array(".shstrtab".utf8) + [0]
  while file.count % 16 != 0 { file.append(0) }
  let namesOffset = UInt64(file.count)
  file += names
  headers.append(
    little(namesAt) + little(UInt32(3)) + little(UInt64(0)) + little(UInt64(0)) + little(namesOffset)
      + little(UInt64(names.count)) + little(UInt32(0)) + little(UInt32(0)) + little(UInt64(1))
      + little(UInt64(0)))
  while file.count % 8 != 0 { file.append(0) }
  let tableOffset = UInt64(file.count)
  for header in headers { file += header }
  var head: [UInt8] = [0x7f, 0x45, 0x4c, 0x46, 2, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0]
  head += little(UInt16(3)) + little(architecture.machine) + little(UInt32(1)) + little(codeAt + 16)
  head += little(UInt64(0)) + little(tableOffset) + little(UInt32(0)) + little(UInt16(64))
  head += little(UInt16(56)) + little(UInt16(0)) + little(UInt16(64)) + little(UInt16(headers.count))
  head += little(UInt16(headers.count - 1))
  file.replaceSubrange(0..<64, with: head)
  return file
}

// The canonical public test chain of tarwin-image, embedded because the
// conformance package does not depend on a test bundle resource. Only the
// chain structure is used: signature verification remains the authority
// boundary represented by `HostedSoftRebootAuthority`.
private let hostedSoftRebootSigningChain = "{\"ed25519\":[\"MIIBezCCAS2gAwIBAgIUNlLYjEQGO5fAr5SiwyWS8cWd00gwBQYDK2VwMCExHzAdBgNVBAMMFlRhcndpbiBJbWFnZSBUZXN0IFJvb3QwHhcNMjYxMjA1MDMwNzI2WhcNMjcwNjAzMDMwNzI2WjAjMSEwHwYDVQQDDBhUYXJ3aW4gSW1hZ2UgVGVzdCBTaWduZXIwKjAFBgMrZXADIQB5ajgP3HWboB0AmbMfKsgMg0Fzn8hgYGh6aMAjKZS6ZKN1MHMwDAYDVR0TAQH/BAIwADAOBgNVHQ8BAf8EBAMCB4AwEwYDVR0lBAwwCgYIKwYBBQUHAwMwHQYDVR0OBBYEFOk3JLflpL+JnpOd5fTNEH28uSNeMB8GA1UdIwQYMBaAFPVJJlPE7llnuQYcuc7oS2dB5cbOMAUGAytlcANBAJ92NB5UEgrIUK2Fji/ouuADtZOHCDUvlz3G+t8k3x0fRRr0wvepTyZqMB95Ial9n3MMT69dvi0FsvN3S7diowk=\",\"MIIBSDCB+6ADAgECAhRZKRW7+HyHfYA599TUpXXbFqUBmzAFBgMrZXAwITEfMB0GA1UEAwwWVGFyd2luIEltYWdlIFRlc3QgUm9vdDAeFw0yNjEyMDUwMzA3MjVaFw0zNjEyMDIwMzA3MjVaMCExHzAdBgNVBAMMFlRhcndpbiBJbWFnZSBUZXN0IFJvb3QwKjAFBgMrZXADIQDB8+KsiCurQzsvKXySw3Nf22tYP4wXwqgQw5sLBBDGoKNFMEMwHQYDVR0OBBYEFPVJJlPE7llnuQYcuc7oS2dB5cbOMBIGA1UdEwEB/wQIMAYBAf8CAQAwDgYDVR0PAQH/BAQDAgEGMAUGAytlcANBAM5bumLYVe1IrVBpUSRo/PfH5G/GTMbHI6fNmtLxL23ied2xj9JnutGWCbkpQ1NlNqfzyOcVh3VgpoRlE/aUrAo=\"],\"mldsa65\":[\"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\"]}"

/// One linked x64 kernel image of the new train. It carries the production
/// signature-note structure and a conformance chain, while the hybrid values
/// are zero because `SoftRebootAuthority.kernelImageSigned` is the explicit
/// image-policy boundary the conformance authority below answers. Every
/// architectural, train, target, placement and relocation check is still the
/// production check.
private func hostedSoftRebootKernelImage(train: TarwinTrainVersion) -> [UInt8]? {
  let version = KernelImageVersion(year: train.year, month: train.month, week: train.week)
  guard
    let metadata = KernelImageMetadata.baseline(
      .x64, buildTrain: version, tirVersion: version, expiryTrain: version),
    let linked = try? linkKernelImage(
      hostedSoftRebootStaticKernelLink(.x64), architecture: .x64, metadata: metadata),
    let prepared = try? prepareImageSignature(
      linked.bytes, architecture: .x64, chain: Array(hostedSoftRebootSigningChain.utf8))
  else { return nil }
  // The zeroed hybrid values are deliberate: note structure, placement,
  // build identifier and chain bytes are production artifacts, while the
  // conformance authority below is the image-policy endpoint that admits
  // them. Production signature verification is platform-key evidence, not
  // the soft-reboot behavior under test.
  return prepared.bytes
}

private struct HostedSoftRebootFixture {
  var bootSet: [UInt8]
  var bootSetSignature: [UInt8]
  var manifest: TrainManifest
  var running: RunningSystem
  var claims: BootSetClaims
}

private func hostedSoftRebootSignature(_ archive: [UInt8]) -> [UInt8] {
  hostedSoftRebootDigestBytes(hostedSoftRebootDigest(archive + [0x53]))
}

private func makeHostedSoftRebootFixture() -> HostedSoftRebootFixture? {
  guard let oldTrain = hostedSoftRebootTrain(26, 11, 1),
    let newTrain = hostedSoftRebootTrain(26, 11, 2),
    let kernel = hostedSoftRebootKernelImage(train: newTrain)
  else { return nil }
  let trains = [oldTrain, newTrain]
  guard let window = trains.withUnsafeBufferPointer({ TrainWindow(history: $0) }) else { return nil }

  let rootDigest = hostedSoftRebootDigest(Array("hosted soft reboot system root".utf8))
  let rootBytes = hostedSoftRebootDigestBytes(rootDigest)
  let configuration = "{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":7,\"slot\":\"B\"}"
  guard
    let bootSet = try? packCompleteBootSetArchive(
      [
        BootSetMember(path: "kernel", bytes: kernel),
        BootSetMember(path: "boot.json", bytes: Array(configuration.utf8)),
        BootSetMember(path: "tessera.init", bytes: [5, 6, 7]),
        BootSetMember(path: "devicekit.manager", bytes: [8, 9]),
        BootSetMember(path: "LibTessera", bytes: [10, 11]),
        BootSetMember(path: "system.trfs.root", bytes: rootBytes),
        BootSetMember(path: "drivers/nvme", bytes: [12, 13, 14]),
      ], driverNames: ["drivers/nvme"])
  else { return nil }
  let signature = hostedSoftRebootSignature(bootSet)
  guard let kernelDigest = bootSet.withUnsafeBytes({ kernelImageDigest(ofBootSet: $0) }) else {
    return nil
  }
  let delta = (0..<systemDeltaHeaderBytes).map { UInt8(truncatingIfNeeded: $0 &* 19 &+ 1) }
  let baseRoot = hostedSoftRebootDigest(Array("formatted empty base".utf8))
  guard
    let manifest = TrainManifest(
      window: window, slot: .b, kernelChanged: true, firmwareChanged: false,
      tarbootChanged: false, securityVersion: 7,
      bootSetSize: UInt64(bootSet.count), bootSetDigest: hostedSoftRebootDigest(bootSet),
      bootSetSignatureSize: UInt64(signature.count),
      bootSetSignatureDigest: hostedSoftRebootDigest(signature),
      kernelDigest: kernelDigest,
      systemCallTable: hostedSoftRebootDigest(Array("new system call table".utf8)),
      baseRoot: baseRoot, targetRoot: rootDigest,
      deltaSize: UInt64(delta.count), deltaDigest: hostedSoftRebootDigest(delta)),
    let runningKernel = Optional(hostedSoftRebootDigest(Array("running kernel".utf8))),
    let runningTable = Optional(hostedSoftRebootDigest(Array("running system call table".utf8)))
  else { return nil }
  let running = RunningSystem(
    train: oldTrain, slot: .a, kernelDigest: runningKernel, systemCallTable: runningTable,
    softRebootAvailable: true)
  let claims = BootSetClaims(
    securityVersion: 7, systemRoot: rootDigest, slot: .b, kernel: kernelDigest,
    kernelOptions: 0, debugImage: false)
  return HostedSoftRebootFixture(
    bootSet: bootSet, bootSetSignature: signature, manifest: manifest,
    running: running, claims: claims)
}

/// The conformance key chain. Its detached signature is a digest of the
/// archive plus a domain byte; verification is exact and tamper-evident, but
/// makes no claim to be platform enrollment. The claims returned are read
/// from the fixture authenticated by that signature.
private struct HostedSoftRebootAuthority: SoftRebootAuthority {
  var claims: BootSetClaims
  var floor: UInt64 = 5

  func manifestAuthentic(
    _ manifest: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer
  ) -> Bool {
    var bytes = Array(manifest)
    bytes.append(0x4d)
    return Array(signature) == hostedSoftRebootDigestBytes(hostedSoftRebootDigest(bytes))
  }

  func authenticateBootSet(_ bootSet: BootSetObjects) -> BootSetClaims? {
    let archive = Array(bootSet.archive)
    guard Array(bootSet.signature) == hostedSoftRebootSignature(archive) else { return nil }
    return claims
  }

  func securityFloor() -> UInt64 { floor }

  func kernelImageSigned(kernel: UnsafeRawBufferPointer, bootSet: BootSetObjects) -> Bool {
    true
  }
}

private struct HostedSoftRebootSlots: ProtectedSlotStore {
  var configuration: ProtectedSlotConfiguration?
  var writes = 0

  mutating func read() -> ProtectedSlotConfiguration? { configuration }

  mutating func write(_ configuration: ProtectedSlotConfiguration) -> Bool {
    self.configuration = configuration
    writes &+= 1
    return true
  }
}

private struct HostedSoftRebootBootSets: BootSetStore {
  var archive: [UInt8]
  var signature: [UInt8]

  mutating func write(_ bootSet: BootSetObjects, slot: BootSlot) -> Bool {
    guard slot == .b else { return false }
    archive = Array(bootSet.archive)
    signature = Array(bootSet.signature)
    return true
  }

  mutating func read(slot: BootSlot, _ body: (BootSetObjects) -> Bool) -> Bool {
    guard slot == .b else { return false }
    return archive.withUnsafeBytes { archiveBytes in
      signature.withUnsafeBytes { signatureBytes in
        body(BootSetObjects(archive: archiveBytes, signature: signatureBytes))
      }
    }
  }
}

private struct HostedSoftRebootLifecycle: SoftRebootLifecycle {
  let machine: HostedMachine
  var pending = 2
  var stopped = false
  var deadline: UInt64?

  mutating func deliverTermination(deadline: UInt64) { self.deadline = deadline }
  func applicationsPending() -> Bool { pending > 0 }
  mutating func waitForApplications(until deadline: UInt64) {
    _ = machine.advanceCounter(by: 1_000_000)
    pending &-= 1
  }
  mutating func stopProcesses() { stopped = true }
  mutating func resumeProcesses() -> Bool {
    stopped = false
    return true
  }
}

private struct HostedSoftRebootDevices: SoftRebootDevices {
  var quiesced = false
  mutating func quiesceDevices() -> Bool {
    quiesced = true
    return true
  }
  mutating func resumeDevices() -> Bool {
    quiesced = false
    return true
  }
}

private final class HostedSoftRebootControl: @unchecked Sendable {
  private let done = KernelAtomicUInt64(0)
  private let running = KernelAtomicUInt64(0)
  private let work = KernelAtomicUInt64(0)

  func finish() { done.storeSeqCst(1) }
  var finished: Bool { done.loadSeqCst() != 0 }
  func cpuRunning() { _ = running.wrappingAddAcquire(1) }
  var runningCount: UInt64 { running.loadSeqCst() }
  func cpuWorked() { _ = work.wrappingAddAcquire(1) }
  var workCount: UInt64 { work.loadSeqCst() }
}

private func hostedSoftRebootEncodeMap(_ entries: [(base: UInt64, length: UInt64, kind: UInt32)]) -> [UInt8] {
  var bytes: [UInt8] = []
  for entry in entries {
    for word in [entry.base, entry.length, UInt64(entry.kind), UInt64(0)] {
      for index in 0..<8 { bytes.append(UInt8(truncatingIfNeeded: word >> UInt64(index * 8))) }
    }
  }
  return bytes
}

private func hostedSoftRebootCarriedBootInfo(_ producer: TarwinTrainVersion) -> BootInfo {
  var info = emptyBootInfo()
  info.year = producer.year
  info.month = producer.month
  info.week = producer.week
  info.mapAddress = 0x20_1000
  info.mapCount = 6
  info.rsdp = 0xe_0000
  info.uefiTable = 0xf_0000
  info.framebuffer = 0xc000_0000
  info.width = 1920
  info.height = 1080
  info.stride = 7680
  info.format = 1
  info.bootSet = 0x21_0000
  info.bootSetSize = 500
  info.entropy0 = 1
  info.entropy1 = 2
  info.entropy7 = 3
  info.logAddress = 0x1f_0000
  info.logSize = 0
  info.kernelVirtual = 0xffff_ffff_8000_0000
  info.kernelPhysical = 0x10_0000
  info.options = 1
  info.panicRecord = 0x1234_5000
  info.slot = BootSlot.a.rawValue
  info.security = 0b1001
  return info
}

private struct HostedSoftRebootRunResult {
  var outcome: SoftRebootOutcome?
  var lifecycle: HostedSoftRebootLifecycle?
  var devices: HostedSoftRebootDevices?
  var slots: HostedSoftRebootSlots?
  var placedKernel: PlacedSoftRebootKernel?
  var refusal: HostedKernelEntryRefusal?
  var kernelRefusal: SoftRebootKernelRefusal?
  var logUsed: UInt64 = 0
  var measurementStopped = true
}

/// The four-processor hosted system the old kernel soft-reboots from.
private final class HostedSoftRebootSystem {
  static let memoryBase: UInt64 = 0x10_0000
  static let reserved = PhysicalExtent(base: 0x100_0000, length: 0x100_0000)
  static let ownImage = PhysicalExtent(base: 0x10_0000, length: 0x8_0000)
  static let logAddress: UInt64 = 0x1f_0000
  static let logCapacity: UInt64 = 0x8000
  static let bootTime: UInt64 = 5_000_000_000

  let machine: HostedMachine
  let memory: HostedPhysicalMemory
  let fixture: HostedSoftRebootFixture
  var carried: BootInfo
  let features: UnsafeMutableRawBufferPointer
  let control = HostedSoftRebootControl()
  var threads: [HostedCPUThread] = []

  init?(machine: HostedMachine, fixture: HostedSoftRebootFixture) {
    self.machine = machine
    self.fixture = fixture
    guard let memory = HostedPhysicalMemory(domain: machine.resetDomain, base: Self.memoryBase)
    else { return nil }
    self.memory = memory
    features = UnsafeMutableRawBufferPointer.allocate(
      byteCount: baselineCPUFeatureSetByteCount(ElfMachine.x64), alignment: 8)
    guard writeBaselineCPUFeatureSet(ElfMachine.x64, into: features) == features.count else {
      return nil
    }

    let map = hostedSoftRebootEncodeMap([
      (0, 0x10_0000, 1),
      (0x10_0000, 0x10_0000, 1),
      (0x20_0000, 0x2000, 8),
      (0x20_2000, 0xe000, 0),
      (0x21_0000, 0x1_0000, 7),
      (0x22_0000, 0x1de_0000, 0),
    ])
    guard let mapRoom = memory.bytes(PhysicalExtent(base: 0x20_1000, length: UInt64(map.count))),
      let logRoom = memory.bytes(PhysicalExtent(base: Self.logAddress, length: Self.logCapacity)),
      let initialLog = beginSoCEventLog(logRoom)
    else { return nil }
    mapRoom.copyBytes(from: map)
    carried = hostedSoftRebootCarriedBootInfo(fixture.running.train)
    carried.logSize = initialLog.used
  }

  deinit { features.deallocate() }

  func startSecondaryCPUs() -> Bool {
    for cpu in 1...3 {
      let started = machine.start(cpu: cpu) { [machine, control] in
        machine.restoreInterrupts(0)
        control.cpuRunning()
        while !control.finished {
          control.cpuWorked()
          machine.pollInterrupts()
        }
      }
      guard let thread = started else { return false }
      threads.append(thread)
    }
    while control.runningCount < 3 { usleep(100) }
    return true
  }

  func reboot() -> HostedSoftRebootRunResult {
    var result = HostedSoftRebootRunResult()
    var slots = HostedSoftRebootSlots(
      configuration: ProtectedSlotConfiguration(
        active: BootSlot.b.rawValue,
        a: SlotState(tries: 0, confirmed: true),
        b: SlotState(tries: 3, confirmed: false)))
    let store = HostedSoftRebootBootSets(
      archive: fixture.bootSet, signature: fixture.bootSetSignature)
    var scratchBytes = [UInt8](repeating: 0, count: 4096)
    machine.restoreInterrupts(0)
    scratchBytes.withUnsafeMutableBytes { scratch in
      let window = HostedTPMWindow(machine.resetDomain.rootOfTrust)
      guard var port = TPMFIFO(registers: window, scratch: scratch, pollLimit: 4096),
        startSoCTPM(&port),
        var platform = HostedSoftRebootPlatform(
          machine: machine, memory: memory, reserved: Self.reserved, carried: carried,
          ownImage: Self.ownImage, pageSize: 4096,
          bootSetSize: fixture.manifest.bootSetSize, logCapacity: Self.logCapacity,
          processor: SoftRebootProcessor(
            machine: ElfMachine.x64, trustedFeatures: UnsafeRawBufferPointer(features),
            baselineSupported: true, processVScale: bootVectorScale(machine: ElfMachine.x64)),
          port: port, initialSystemPCR: .init(repeating: 0),
          initialSoftRebootPCR: .init(repeating: 0),
          lifecycle: HostedSoftRebootLifecycle(machine: machine),
          devices: HostedSoftRebootDevices(), store: store)
      else { return }
      let outcome = softReboot(
        manifest: fixture.manifest, path: .softReboot, target: .b,
        running: fixture.running, carried: carried, terminationBudget: 100_000_000,
        authority: HostedSoftRebootAuthority(claims: fixture.claims),
        slots: &slots, platform: &platform)
      result.outcome = outcome
      result.lifecycle = platform.lifecycle
      result.devices = platform.devices
      result.placedKernel = platform.placedKernel
      result.refusal = platform.refusal
      result.kernelRefusal = platform.kernelRefusal
      result.logUsed = platform.measurements.logUsed
      result.measurementStopped = platform.measurements.stopped
    }
    result.slots = slots
    return result
  }

  func shutdown() {
    control.finish()
    _ = machine.powerOff()
    for thread in threads { thread.join() }
  }
}

private struct HostedSoftRebootChecks {
  private(set) var failures: [String] = []
  mutating func expect(_ condition: Bool, _ name: String) {
    if !condition { failures.append(name) }
  }
}

private func runHostedBootSoftReboot(context: HostedCaseContext) -> HostedCaseOutcome {
  guard let fixture = makeHostedSoftRebootFixture() else {
    return .notVerified("the linked kernel boot-set fixture could not be produced")
  }
  guard let system = HostedSoftRebootSystem(machine: context.machine, fixture: fixture) else {
    return .notVerified("the hosted machine refused the soft-reboot memory or processor geometry")
  }
  defer { system.shutdown() }
  guard system.startSecondaryCPUs() else {
    return .notVerified("the hosted machine refused a secondary cpu")
  }

  var checks = HostedSoftRebootChecks()
  var completed = false
  guard let run = context.onCPU(0, { system.reboot() }) else {
    return .notVerified("the machine refused the rebooting cpu entry")
  }

  checks.expect(run.outcome == .entered, "sequence-entered-\(String(describing: run.outcome))")
  checks.expect(run.refusal == nil, "machine-jump-accepted")
  checks.expect(system.machine.hasEnteredNextKernel, "jump-without-firmware")
  checks.expect(!system.machine.isReset, "firmware-not-invoked")
  checks.expect(system.machine.resetDomain.takeResetIndication() == nil, "no-reset-indication")
  checks.expect(run.lifecycle?.pending == 0, "applications-terminated")
  checks.expect(run.lifecycle?.stopped == true, "processes-stopped")
  checks.expect(run.devices?.quiesced == true, "devices-quiesced")
  checks.expect(run.measurementStopped == false, "measurement-log-committed")
  checks.expect(run.logUsed > system.carried.logSize, "pcr12-event-published")
  checks.expect(
    run.kernelRefusal == nil,
    "kernel-image-admitted-\(String(describing: run.kernelRefusal))")
  if let slots = run.slots?.configuration {
    checks.expect(
      slots.active == BootSlot.b.rawValue && slots.b.tries == 2 && !slots.b.confirmed,
      "slot-try-consumed")
  } else {
    checks.expect(false, "slot-state-readable")
  }
  for cpu in 1...3 {
    var spins = 0
    while !system.machine.isStopped(cpu), spins < 1_000 {
      usleep(100)
      spins &+= 1
    }
    checks.expect(system.machine.isStopped(cpu), "secondary-\(cpu)-held")
  }
  let haltedWork = system.control.workCount
  usleep(2_000)
  checks.expect(system.control.workCount == haltedWork, "held-cpus-execute-nothing")

  let jumped = system.machine.counter()
  guard
    let next = HostedMachine(
      cpuCount: 4, counter: .manual(start: jumped), resetDomain: system.machine.resetDomain)
  else {
    checks.expect(false, "next-machine-attached")
    return HostedCaseOutcome(
      status: .fail,
      summary: checks.failures.joined(separator: ","),
      rows: ["boot-update-behavior\tsoft-reboot\tcompleted-failed"])
  }

  var arrivalPCR = InlineArray<32, UInt8>(repeating: 0)
  var measurementBound = false
  if run.logUsed <= HostedSoftRebootSystem.logCapacity,
    let log = system.memory.bytes(PhysicalExtent(base: HostedSoftRebootSystem.logAddress, length: run.logUsed)),
    let replayed = replayMeasuredPCR(
      UnsafeRawBufferPointer(log), index: 12, initial: .init(repeating: 0))
  {
    arrivalPCR = replayed
    var scratchBytes = [UInt8](repeating: 0, count: 4096)
    measurementBound = scratchBytes.withUnsafeMutableBytes { scratch in
      let window = HostedTPMWindow(system.machine.resetDomain.rootOfTrust)
      guard var port = TPMFIFO(registers: window, scratch: scratch, pollLimit: 4096) else {
        return false
      }
      return matchesBootPCR(&port, index: 12, expected: replayed)
    }
  }
  checks.expect(measurementBound, "hosted-tpm-pcr12-matches-replayed-log")

  var arrivalAccepted = false
  var entryOnce = false
  var handoffExact = false
  var kernelPlaced = false
  var targetMet = false
  fixture.manifest.window.withHistory { history in
    switch acceptHostedSoftReboot(
      memory: system.memory, machine: ElfMachine.x64,
      currentTrain: fixture.manifest.train, trainHistory: history,
      softRebootPCR: arrivalPCR, initialPCR: .init(repeating: 0))
    {
    case .accepted(let arrival):
      arrivalAccepted = true
      entryOnce = arrival.entry.cpu == 0 && arrival.entry.heldCPUs == 3
        && arrival.entry.quiesceStarted <= jumped
      handoffExact = arrival.info.slot == BootSlot.b.rawValue
        && arrival.info.bootSetSize == UInt64(fixture.bootSet.count)
        && arrival.info.security & 0x10 != 0
        && arrival.info.panicRecord == 0
      if let placed = run.placedKernel {
        kernelPlaced = arrival.kernel == placed.physical
          && arrival.info.kernelPhysical == placed.physical.base
          && arrival.info.kernelVirtual == placed.virtualBase
          && HostedSoftRebootSystem.reserved.contains(arrival.kernel)
      }
      _ = next.advanceCounter(by: 400_000_000)
      targetMet = arrival.withinTarget(servicesRunning: next.counter())
      _ = next.advanceCounter(by: softRebootServicesBudget)
      targetMet = targetMet && !arrival.withinTarget(servicesRunning: next.counter())
    case .refused:
      arrivalAccepted = false
    }
  }
  checks.expect(arrivalAccepted, "next-kernel-accepts-entry")
  checks.expect(entryOnce, "entry-state-read-once")
  checks.expect(handoffExact, "tarboot-equivalent-handoff")
  checks.expect(kernelPlaced, "kernel-placed-and-identified")
  checks.expect(targetMet, "services-budget-accounting")
  checks.expect(
    system.machine.resetDomain.takeKernelEntry() == nil
      && system.machine.resetDomain.kernelEntryCount == 1,
    "entry-consumed")
  _ = next.powerOff()

  completed = checks.failures.isEmpty
  return HostedCaseOutcome(
    status: completed ? .pass : .fail,
    summary: completed
      ? "soft reboot entered the next kernel without firmware and the arrival was accepted"
      : checks.failures.joined(separator: ","),
    rows: [
      "boot-update-behavior\tsoft-reboot\t\(completed ? "completed-passed" : "completed-failed")"
    ])
}

/// The acceptance-keyed hosted soft-reboot case.
func makeBootSoftRebootCase() -> HostedCase {
  HostedCase(
    key: "boot.soft-reboot", suite: HostedSuiteName.bootUpdate,
    title: "production soft reboot, measurement, processor hold and next-kernel arrival",
    cpuCount: 4, counter: .manual(start: HostedSoftRebootSystem.bootTime),
    reservedBytes: 0x1f0_0000
  ) { context in
    var outcome = runHostedBootSoftReboot(context: context)
    if context.machine.frameFaultCount != 0 {
      outcome = HostedCaseOutcome(
        status: .fail,
        summary: "machine-frame-faults:\(context.machine.frameFaultCount)",
        rows: outcome.rows)
    }
    return outcome
  }
}
