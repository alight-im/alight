import Darwin
import Foundation
import TRFS
import TRFSHosted
import TarwindKernel
import TarwinTaskTransport

private final class PreflightHost: TarwindSystemVolumeVerifier, @unchecked Sendable {
  // Pin of trfs/tests/fixtures/make-system-image.swift; never an app or boot signer.
  private let fixtureRoot: [UInt8] = [
    0xac, 0xf8, 0xe3, 0x29, 0xe9, 0x80, 0xf5, 0xea, 0x25, 0x30, 0xad, 0x42, 0xc2, 0x9d, 0x53, 0x43,
    0xb0, 0x5a, 0x73, 0x39, 0xf3, 0x18, 0x83, 0xc6, 0xd6, 0x09, 0x81, 0xd3, 0x6e, 0x23, 0x21, 0xe3,
  ]
  private static let preMeasurementStages = ["time", "objects", "memory", "syscalls", "storage"]
  private static let bootStages = preMeasurementStages + ["network", "scheduler", "ready"]
  private let systemPath: String
  private let lock = NSLock()
  private var stages: [String] = []
  private var rootRequests: [String] = []
  private var measurementCount = 0
  private var measurementAfterStorage = false
  private var measured = false
  private var readyCount = 0
  private var readyAfterReadyStage = false
  init(systemPath: String) { self.systemPath = systemPath }
  var isReady: Bool {
    lock.withLock {
      measured && measurementCount == 1 && measurementAfterStorage && rootRequests == [systemPath]
        && readyCount == 1 && readyAfterReadyStage && stages == Self.bootStages
    }
  }
  func systemVolumeRoot(path: String) throws -> [UInt8] {
    lock.withLock { rootRequests.append(path) }
    return fixtureRoot
  }
  func measureSystemVolume(root: [UInt8]) -> Bool {
    lock.withLock {
      measurementCount += 1
      measurementAfterStorage = stages == Self.preMeasurementStages
      measured = root == fixtureRoot
      return measured
    }
  }
  func bootStage(_ name: String) {
    lock.withLock { stages.append(name) }
    print("stage:", name)
  }
  func ready() {
    lock.withLock {
      readyCount += 1
      readyAfterReadyStage = stages.last == "ready"
    }
  }
  func console(_ line: String) { print("kernel:", line) }
  func panic(record: [UInt8]) { FileHandle.standardError.write(Data("kernel panic\n".utf8)); exit(1) }
}

private enum RunnerError: Error {
  case didNotBoot, terminateRejected, abnormalExit, timeout, dataWriteFailed, dataDidNotPersist
  case damagedDataBooted, damagedDataOverwritten, concurrentBootAccepted, independentBootRefused
}

private func boot(data: String, system: String, task: String, panic: String) throws -> (Tarwind, PreflightHost) {
  let host = PreflightHost(systemPath: system)
  let kernel = try Tarwind.boot(TarwindConfig(diskPath: data, systemImagePath: system,
    panicRecordPath: panic, taskExecutablePath: task), host: host)
  guard host.isReady else {
    kernel.shutdown()
    throw RunnerError.didNotBoot
  }
  return (kernel, host)
}

private func proveTaskLifecycle(task: String) throws {
  let child = try TaskSpawner.spawn(executable: task)
  var reaped = false
  defer {
    if !reaped {
      kill(child.pid, SIGKILL)
      while waitpid(child.pid, nil, 0) == -1 && errno == EINTR {}
    }
  }
  guard try child.command(.terminate).get().status == KERN_SUCCESS else {
    throw RunnerError.terminateRejected
  }
  let deadline = DispatchTime.now().uptimeNanoseconds + 2_000_000_000
  while DispatchTime.now().uptimeNanoseconds < deadline {
    var status: Int32 = -1
    let pid = waitpid(child.pid, &status, WNOHANG)
    if pid == child.pid {
      reaped = true
      guard status == 0 else { throw RunnerError.abnormalExit }
      return
    }
    if pid < 0 && errno != EINTR {
      if errno == ECHILD { reaped = true }
      throw RunnerError.abnormalExit
    }
    usleep(1000)
  }
  throw RunnerError.timeout
}

private func preflight(task: String, system: String) throws {
  let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
    attributes: [.posixPermissions: 0o700])
  defer { try? FileManager.default.removeItem(at: dir) }
  let data = dir.appending(path: "data.trfs").path
  let panic = dir.appending(path: "panic").path
  let (first, _) = try boot(data: data, system: system, task: task, panic: panic)
  var firstRunning = true
  defer { if firstRunning { first.shutdown() } }

  try proveTaskLifecycle(task: task)

  // While the first kernel holds the data image, a concurrent boot of the
  // same image must be refused: two writers of one TRFS volume would corrupt
  // its commit ordering. Only the media-lock refusal satisfies this check;
  // any other boot error propagates as a harness failure. The identical boot
  // below succeeds once this kernel has shut down and released the lock.
  var concurrentRefused = false
  do {
    let concurrent = try boot(data: data, system: system, task: task, panic: panic)
    concurrent.0.shutdown()
  } catch HostedTrfsError.disk(.locked) {
    concurrentRefused = true
  }
  guard concurrentRefused else { throw RunnerError.concurrentBootAccepted }

  // The refusal above is media exclusion only if it is scoped to the held
  // image: a boot of a different data image while the first kernel still runs
  // must succeed. Without this control a global one-kernel-per-process limit
  // would produce the same refusal and the same-image evidence would prove
  // nothing about the media lock.
  let independentData = dir.appending(path: "independent.trfs").path
  let independentPanic = dir.appending(path: "independent-panic").path
  do {
    let independent = try boot(data: independentData, system: system, task: task, panic: independentPanic)
    independent.0.shutdown()
  } catch {
    throw RunnerError.independentBootRefused
  }

  let markerName = Array("preflight-warm-boot".utf8)
  var generator = SystemRandomNumberGenerator()
  let marker = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
  let written = try first.withDataVolume { volume -> Bool in
    guard let file = volume.create(1, name: markerName, kind: .file) else { return false }
    let stored = marker.withUnsafeBytes { volume.writePage(file, index: 0, bytes: $0) }
    return stored && volume.flush()
  }
  guard written else { throw RunnerError.dataWriteFailed }
  first.shutdown()
  firstRunning = false

  // The second boot must remount the existing data volume rather than format
  // or replace it. Shutdown releasing its exclusive media lock is part of the
  // evidence: without that release this boot cannot succeed.
  let (second, _) = try boot(data: data, system: system, task: task, panic: panic)
  var secondRunning = true
  defer { if secondRunning { second.shutdown() } }
  let persisted = try second.withDataVolume { volume -> Bool in
    guard let root = volume.snapshot,
      case .file(let file) = volume.lookup(1, name: markerName, in: root),
      volume.length(file, in: root) == UInt64(marker.count)
    else { return false }
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { bytes.deallocate() }
    guard volume.readPage(file, index: 0, in: root, into: bytes) == marker.count else { return false }
    return bytes.prefix(marker.count).elementsEqual(marker)
  }
  guard persisted else { throw RunnerError.dataDidNotPersist }
  second.shutdown()
  secondRunning = false

  // A data volume whose anchors are both damaged must be refused, never
  // reformatted: silently formatting would destroy every committed byte the
  // warm-remount proof just confirmed. Both anchor slots are zeroed because
  // either one alone still mounts the volume. The exclusive media lock is
  // released by the shutdowns above, so this boot observes exactly what a
  // power-cut victim's reboot would.
  let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: data))
  try handle.write(contentsOf: Data(repeating: 0, count: 8192))
  try handle.synchronize()
  try handle.close()
  var refused = false
  do {
    let damaged = try boot(data: data, system: system, task: task, panic: panic)
    damaged.0.shutdown()
  } catch {
    refused = true
  }
  guard refused else { throw RunnerError.damagedDataBooted }
  // The refused boot must have left the damaged image untouched: a write to
  // the anchor slots is a reformat in disguise, not a refusal.
  let probe = try FileHandle(forReadingFrom: URL(fileURLWithPath: data))
  defer { try? probe.close() }
  guard let anchors = try probe.read(upToCount: 8192), anchors.count == 8192,
    anchors.allSatisfy({ $0 == 0 }) else { throw RunnerError.damagedDataOverwritten }
}

let args = Array(CommandLine.arguments.dropFirst())
if args.first == "run" {
  FileHandle.standardError.write(Data("NOT RUN: no verified application launch/exit adapter on this revision.\n".utf8))
  exit(69)
}
guard args.count == 3 && args[0] == "preflight" else {
  FileHandle.standardError.write(Data("usage: hosted-io-e2e preflight TASK_EXECUTABLE SYSTEM_IMAGE\n".utf8))
  exit(64)
}
do {
  try preflight(task: args[1], system: args[2])
  print("Preflight: ordered kernel boot witnessed; concurrent boot of the held data image refused while an independent image booted; data persisted across warm remount; damaged data volume refused without reformatting; task checked in and exited. No guest application was launched.")
} catch {
  FileHandle.standardError.write(Data("preflight failed: \(error)\n".utf8))
  exit(1)
}
