import Foundation
import TRFS
import TarwinBoot
import TarwinPanic
import TarwinPanicRecovery
import TarwinUpdate
import Testing

@testable import TarwinRecoveryHost

// Tarwin §30.3: the host's end of the recovery cable (decision PN-054),
// against the recovery program at the other end of a real byte stream.

#if canImport(Darwin)
  private let streamSocket = SOCK_STREAM
#else
  private let streamSocket = Int32(SOCK_STREAM.rawValue)
#endif

/// A device in recovery whose program serves one end of a socket pair on a
/// thread of its own. The device's parts are set up before `start` and
/// looked at after `stop`.
final class WiredDevice: @unchecked Sendable {
  let recovery: RecoveryWorld
  let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 2 << 20, alignment: 8)
  let frame: UnsafeMutableRawBufferPointer
  var program: RecoveryProgram<TestMachine, FileDescriptorStream>
  /// What each call of `serve` did, but for the waits in which nothing came.
  private(set) var served: [RecoveryServed] = []
  private let deviceEnd: Int32
  private var hostEnd: Int32
  private let finished = DispatchSemaphore(value: 0)
  private var running = false

  /// `cable` is the device's end of a stream something else holds the
  /// other end of; without it the device makes a socket pair and `start`
  /// hands out the host's end.
  init(image: KernelImageKind = .release, frameBytes: Int = 1024, cable: Int32? = nil) {
    recovery = RecoveryWorld()
    frame = .allocate(byteCount: frameBytes, alignment: 8)
    if let cable {
      deviceEnd = cable
      hostEnd = -1
    } else {
      var ends: [Int32] = [0, 0]
      precondition(socketpair(AF_UNIX, streamSocket, 0, &ends) == 0)
      deviceEnd = ends[0]
      hostEnd = ends[1]
    }
    let machine = TestMachine(
      authority: recovery.world.authority, drivers: recovery.world.drivers,
      images: TrfsSlotImages(
        a: recovery.world.diskA, b: recovery.world.diskB, scratch: recovery.scratch,
        page: recovery.page, work: recovery.work)!,
      snapshots: recovery.world.volumes, bootSets: recovery.world.bootSets,
      slots: recovery.world.slots)
    program = RecoveryProgram(
      bootSlot: .recovery, image: image, machine: machine,
      link: FileDescriptorStream(descriptor: deviceEnd, waitMilliseconds: 50), staging: staging,
      frame: frame)!
  }

  deinit {
    stop()
    close(deviceEnd)
    staging.deallocate()
    frame.deallocate()
  }

  /// Start serving; the host's end of the cable.
  func start(waitMilliseconds: Int32 = 20_000) -> FileDescriptorStream {
    running = true
    Thread.detachNewThread { [self] in
      while true {
        let did = program.serve()
        if did == .linkLost {
          if program.link.ended { break }
          continue
        }
        served.append(did)
        if did == .restart { break }
      }
      finished.signal()
    }
    return FileDescriptorStream(descriptor: hostEnd, waitMilliseconds: waitMilliseconds)
  }

  /// Unplug the cable and wait for the device to notice.
  func stop() {
    guard running else {
      if hostEnd >= 0 { close(hostEnd) }
      hostEnd = -1
      return
    }
    running = false
    if hostEnd >= 0 { close(hostEnd) }
    hostEnd = -1
    finished.wait()
  }

  func damageAFile(_ slot: Slot) throws {
    let disk = recovery.disk(slot)
    let at = try #require(firstIndex(of: Array(initOfTarget[4096..<4160]), in: disk.live))
    disk.live[at + 9] ^= 0x04
    disk.stable = disk.live
  }

  func nextBoot() -> ProtectedBootSelection {
    var copy = program.machine.slots
    return selectProtectedBootSlot(&copy, recoveryRequested: false)
  }
}

/// A directory that is removed when the test is done with it.
final class Scratch {
  let path: String

  init() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      "tarwin-recover-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    path = url.path
  }

  deinit { try? FileManager.default.removeItem(atPath: path) }

  /// Lay a train out as the files the host tool reads.
  func train(_ name: String, _ fixture: TrainFixture) throws -> String {
    let directory = path + "/" + name
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    let source = ModelTrainSource(fixture)
    for artifact in [TrainArtifact.manifest, .signature, .bootSet, .bootSetSignature, .delta] {
      try Data(source.bytes(artifact)).write(
        to: URL(fileURLWithPath: directory + "/" + trainFileName(artifact)))
    }
    return directory
  }

  func file(_ name: String) -> [UInt8]? {
    FileManager.default.contents(atPath: path + "/" + name).map { Array($0) }
  }

  var names: [String] { (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [] }
}

/// The cable with a fault in it: one bit of what the device sends flipped,
/// or bytes that are no frame ahead of what it sends.
struct FaultyCable: RecoveryHostStream {
  var cable: FileDescriptorStream
  /// The byte, counted from the first the host receives, to damage.
  var flipAt: UInt64?
  var noise: [UInt8] = []
  private var received: UInt64 = 0

  init(_ cable: FileDescriptorStream) { self.cable = cable }

  mutating func read(into buffer: UnsafeMutableRawBufferPointer) -> Int? {
    if !noise.isEmpty {
      let count = min(noise.count, buffer.count)
      buffer.copyBytes(from: noise[0..<count])
      noise.removeFirst(count)
      return count
    }
    guard let count = cable.read(into: buffer) else { return nil }
    if let at = flipAt, at >= received, at < received + UInt64(count) {
      buffer[Int(at - received)] ^= 0x10
      flipAt = nil
    }
    received += UInt64(count)
    return count
  }

  mutating func write(_ bytes: UnsafeRawBufferPointer) -> Bool { cable.write(bytes) }
}

/// A cable that deliberately returns only a few bytes to each read, forcing
/// the host to compact and refill its receive window while frames span it.
struct DribblingCable: RecoveryHostStream {
  var cable: FileDescriptorStream
  var most: Int

  mutating func read(into buffer: UnsafeMutableRawBufferPointer) -> Int? {
    let count = min(most, buffer.count)
    return cable.read(into: UnsafeMutableRawBufferPointer(rebasing: buffer[0..<count]))
  }

  mutating func write(_ bytes: UnsafeRawBufferPointer) -> Bool { cable.write(bytes) }
}

/// A train source that stops serving after some reads, and says what it
/// was asked.
struct StoppingTrains: HostTrainSource {
  var trains: TrainDirectories
  var readsBeforeStop: Int?
  var asked: [(slot: UInt8, artifact: TrainArtifact, offset: UInt64)] = []

  mutating func read(
    _ artifact: TrainArtifact, slot: UInt8, at offset: UInt64,
    into buffer: UnsafeMutableRawBufferPointer
  ) -> Int? {
    asked.append((slot, artifact, offset))
    if let left = readsBeforeStop {
      guard left > 0 else { return nil }
      readsBeforeStop = left - 1
    }
    return trains.read(artifact, slot: slot, at: offset, into: buffer)
  }
}

/// A store that keeps artifacts in memory and will not keep one of them.
struct PickyStore: HostArtifactStore {
  var refusing: DiagnosticArtifact?
  var kept: [UInt8: [UInt8]] = [:]
  var discarded: [DiagnosticArtifact] = []
  private var open: [UInt8] = []

  // Explicit because the private packet buffer makes the memberwise
  // initializer inaccessible outside the type.
  init(refusing: DiagnosticArtifact? = nil) { self.refusing = refusing }

  mutating func begin(_ artifact: DiagnosticArtifact, size: UInt64) -> Bool {
    open = []
    return true
  }
  mutating func write(_ bytes: UnsafeRawBufferPointer) -> Bool {
    open += Array(bytes)
    return true
  }
  mutating func keep(_ artifact: DiagnosticArtifact) -> Bool {
    guard artifact != refusing else { return false }
    kept[artifact.rawValue] = open
    return true
  }
  mutating func discard(_ artifact: DiagnosticArtifact) { discarded.append(artifact) }
}

private func diagnostics() -> [UInt8: [UInt8]] {
  var held: [UInt8: [UInt8]] = [:]
  for (artifact, count) in [
    (DiagnosticArtifact.panicRecord, 10_000), (.kernelDump, 5000), (.measurementLog, 700),
    (.recoveryLog, 64),
  ] {
    held[artifact.rawValue] = (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ count) }
  }
  return held
}

/// Why `body` has no answer; nil when it has one.
private func failure<R>(_ body: () throws(RecoveryHostFailure) -> R) -> RecoveryHostFailure? {
  do {
    _ = try body()
    return nil
  } catch {
    return error
  }
}

private func bit(_ artifact: DiagnosticArtifact) -> UInt8 { 1 << artifact.rawValue }

@Suite struct RecoveryHostTests {
  @Test func statusOverTheCableIsWhatTheDeviceHolds() throws {
    let device = WiredDevice(image: .debug)
    device.program.machine.watchdogResetIndication = true
    let before = device.recovery.contents
    var host = RecoveryHost(stream: device.start())
    let status = try host.readStatus()
    device.stop()
    var slots = device.program.machine.slots
    #expect(status.slotState.slots == slots.read())
    #expect(status.slotState.securityFloor == device.program.machine.authority.securityFloor())
    #expect(status.slotState.versionA != nil && status.slotState.versionB != nil)
    #expect(status.slotState.watchdogReset == true)
    #expect(status.debugImage)
    #expect(status.pendingEraseStep == nil && !status.recoveryWaiting)
    #expect(device.recovery.contentsUnchanged(since: before))
    #expect(device.served == [.answered(.status)])
  }

  @Test func aRevisionOneStatusAnswerRemainsReadableWithoutWatchdogEvidence() throws {
    let device = WiredDevice(image: .debug)
    var artifact = [UInt8](repeating: 0, count: slotStateArtifactBytes)
    var bootSets = device.program.machine.bootSets
    var slots = device.program.machine.slots
    let wrote = artifact.withUnsafeMutableBytes {
      writeSlotStateArtifact(
        authority: device.program.machine.authority, bootSets: &bootSets, slots: &slots, into: $0)
    }
    #expect(wrote)
    var legacyArtifact = Array(artifact.prefix(48))
    legacyArtifact[4] = 1
    var bytes = [UInt8](repeating: 0, count: 8 + legacyArtifact.count)
    bytes[0] = 1
    bytes[1] = 1
    bytes[2] = 0xff
    bytes[4] = 0x00
    bytes[5] = 0x04
    bytes.replaceSubrange(8..<bytes.count, with: legacyArtifact)
    let status = bytes.withUnsafeBytes { RecoveryDeviceStatus($0) }
    #expect(status != nil)
    #expect(status?.payloadLimit == 1024)
    #expect(status?.slotState.watchdogReset == nil)
  }

  @Test func aDamagedSlotIsRestoredFromItsTrainDirectoryAndTheIntactSlotsTrainIsNotRead()
    throws
  {
    let device = WiredDevice()
    try device.damageAFile(.b)
    let scratch = try Scratch()
    var trains = TrainDirectories(
      a: try scratch.train("a", device.recovery.forA),
      b: try scratch.train("b", device.recovery.forB))
    var slotsRead: Set<UInt8> = []
    trains.progress = { slot, _, _ in slotsRead.insert(slot) }
    let volumeA = device.recovery.world.diskA.live
    var host = RecoveryHost(stream: device.start())
    let answer = try host.recover(trains: &trains)
    device.stop()
    guard case .finished(let a, let b, let next, _) = answer else {
      Issue.record("\(answer)")
      return
    }
    #expect(a == .repaired)
    guard case .restored(let systemImage, _) = b else {
      Issue.record("\(b)")
      return
    }
    #expect(systemImage)
    #expect(next == Slot.a.rawValue)
    #expect(slotsRead == [Slot.b.rawValue])
    #expect(trains.bytesServed > 0)
    #expect(device.recovery.scrub(.b) == .intact)
    #expect(device.recovery.world.diskA.live == volumeA)
    #expect(device.nextBoot() == .slot(.a))
  }

  @Test func aHostWithoutATrainLeavesTheDamagedSlotAndSaysWhy() throws {
    let device = WiredDevice()
    try device.damageAFile(.a)
    let volumeA = device.recovery.world.diskA.live
    var host = RecoveryHost(stream: device.start())
    var trains = NoHostTrains()
    let answer = try host.recover(trains: &trains)
    device.stop()
    guard case .finished(.unrecovered(let repair, let restore), .repaired, let next, _) = answer
    else {
      Issue.record("\(answer)")
      return
    }
    #expect(repair == recoveryReason(SlotRecoveryRefusal.session(.slotDamaged)))
    #expect(restore.class != 0)
    #expect(next == Slot.b.rawValue)
    #expect(device.recovery.world.diskA.live == volumeA)
    #expect(device.nextBoot() == .slot(.b))
  }

  @Test func aTrainWithAShortFileIsRefusedByTheDeviceAndNothingIsWritten() throws {
    let device = WiredDevice()
    try device.damageAFile(.b)
    let scratch = try Scratch()
    let directory = try scratch.train("b", device.recovery.forB)
    let delta = directory + "/" + trainFileName(.delta)
    let whole = try #require(FileManager.default.contents(atPath: delta))
    try whole.prefix(whole.count / 2).write(to: URL(fileURLWithPath: delta))
    var trains = TrainDirectories(a: nil, b: directory)
    let volumeB = device.recovery.world.diskB.live
    var host = RecoveryHost(stream: device.start())
    let answer = try host.recover(trains: &trains)
    device.stop()
    guard case .finished(.repaired, .unrecovered(_, let restore), _, _) = answer else {
      Issue.record("\(answer)")
      return
    }
    #expect(restore == recoveryReason(TrainDownloadRefusal.truncated(.delta)))
    #expect(device.recovery.world.diskB.live == volumeB)
  }

  @Test func aTrainThatStopsArrivingIsContinuedFromWhereItStopped() throws {
    let device = WiredDevice()
    try device.damageAFile(.b)
    let scratch = try Scratch()
    var trains = StoppingTrains(
      trains: TrainDirectories(a: nil, b: try scratch.train("b", device.recovery.forB)),
      readsBeforeStop: 6)
    var host = RecoveryHost(stream: device.start())
    let first = try host.recover(trains: &trains)
    guard case .interrupted(let slot, let artifact, let offset) = first else {
      Issue.record("\(first)")
      device.stop()
      return
    }
    #expect(slot == Slot.b.rawValue)
    #expect(try host.readStatus().recoveryWaiting)
    let askedBefore = trains.asked.count
    trains.readsBeforeStop = nil
    let second = try host.recover(trains: &trains)
    let after = try host.readStatus()
    device.stop()
    guard case .finished(.repaired, .restored, _, _) = second else {
      Issue.record("\(second)")
      return
    }
    let resumed = try #require(trains.asked.dropFirst(askedBefore).first)
    #expect(resumed.artifact == artifact && resumed.offset == offset)
    #expect(!after.recoveryWaiting)
    #expect(device.recovery.scrub(.b) == .intact)
  }

  @Test func anExportIsSavedAsFilesThatHoldWhatTheDeviceHolds() throws {
    let device = WiredDevice(image: .debug, frameBytes: 400)
    let held = diagnostics()
    device.program.machine.diagnostics.held = held
    let before = device.recovery.contents
    let scratch = try Scratch()
    var store = try #require(ExportDirectory(scratch.path))
    var host = RecoveryHost(stream: device.start())
    let report = try host.export(into: &store)
    device.stop()
    for (raw, content) in held {
      let artifact = try #require(DiagnosticArtifact(rawValue: raw))
      #expect(scratch.file(diagnosticFileName(artifact)) == content)
    }
    let slotState = try #require(scratch.file(diagnosticFileName(.slotState)))
    var slots = device.program.machine.slots
    #expect(slotState.withUnsafeBytes { readSlotStateArtifact($0) }?.slots == slots.read())
    #expect(report.kept == report.exported)
    #expect(report.failed == 0 && report.absent == 0 && report.withheld == 0)
    // Nothing but the artifacts is left in the directory.
    #expect(scratch.names.count == held.count + 1)
    #expect(device.recovery.contentsUnchanged(since: before))
  }

  @Test func anArtifactTheHostDoesNotKeepIsNotCountedAsExportedByTheDevice() throws {
    let device = WiredDevice(image: .release)
    device.program.machine.diagnostics.held = diagnostics()
    var store = PickyStore(refusing: .panicRecord)
    var host = RecoveryHost(stream: device.start())
    let report = try host.export(into: &store)
    device.stop()
    #expect(report.failed == bit(.panicRecord))
    #expect(report.withheld == bit(.kernelDump))
    #expect(report.exported == bit(.measurementLog) | bit(.slotState) | bit(.recoveryLog))
    #expect(report.kept == report.exported)
    #expect(store.kept[DiagnosticArtifact.panicRecord.rawValue] == nil)
    #expect(store.kept[DiagnosticArtifact.kernelDump.rawValue] == nil)
    #expect(store.kept[DiagnosticArtifact.recoveryLog.rawValue] == diagnostics()[4])
  }

  @Test func anArtifactDamagedOnTheCableIsNotKeptAndTheNextExportSavesItWhole() throws {
    let device = WiredDevice(image: .release, frameBytes: 400)
    let held = diagnostics()
    device.program.machine.diagnostics.held = held
    let scratch = try Scratch()
    var store = try #require(ExportDirectory(scratch.path))
    var host = RecoveryHost(stream: FaultyCable(device.start(waitMilliseconds: 1500)))
    _ = try host.readStatus()
    // Inside the panic record's data, the first artifact sent.
    host.stream.flipAt = host.bytesReceived + 1000
    #expect(failure { () throws(RecoveryHostFailure) in try host.export(into: &store) } == .damagedFrame)
    #expect(scratch.file(diagnosticFileName(.panicRecord)) == nil)
    #expect(scratch.names.allSatisfy { !$0.hasSuffix(".partial") })
    // The host finds the device again, whatever it was in the middle of.
    let report = try host.export(into: &store)
    device.stop()
    #expect(report.kept == report.exported)
    #expect(report.contains(report.kept, .panicRecord))
    #expect(scratch.file(diagnosticFileName(.panicRecord)) == held[0])
    #expect(scratch.names.allSatisfy { !$0.hasSuffix(".partial") })
  }

  @Test func bytesThatAreNotAFrameAheadOfAnAnswerArePassedOver() throws {
    let device = WiredDevice()
    var cable = FaultyCable(device.start())
    cable.noise = Array("\r\nrecovery ready\r\nTRC".utf8)
    var host = RecoveryHost(stream: cable)
    let status = try host.readStatus()
    device.stop()
    var slots = device.program.machine.slots
    #expect(status.slotState.slots == slots.read())
  }

  @Test func fragmentedFramesAreReassembledExactlyAcrossInboxCompaction() throws {
    let device = WiredDevice(image: .debug, frameBytes: 400)
    let held = diagnostics()
    device.program.machine.diagnostics.held = held
    var store = PickyStore()
    var host = RecoveryHost(
      stream: DribblingCable(cable: device.start(), most: 17))
    let report = try host.export(into: &store)
    device.stop()
    #expect(report.failed == 0 && report.kept == report.exported)
    for (raw, content) in held {
      #expect(store.kept[raw] == content)
    }
  }

  @Test func aFullCableWriteWaitsOnlyTheStreamsDeadline() throws {
    var ends: [Int32] = [0, 0]
    #expect(socketpair(AF_UNIX, streamSocket, 0, &ends) == 0)
    defer {
      close(ends[0])
      close(ends[1])
    }
    var sendBytes: Int32 = 4_096
    #expect(
      setsockopt(
        ends[0], SOL_SOCKET, SO_SNDBUF, &sendBytes, socklen_t(MemoryLayout<Int32>.size)) == 0)
    var stream = FileDescriptorStream(descriptor: ends[0], waitMilliseconds: 50)
    let payload = [UInt8](repeating: 0x5a, count: 1 << 20)
    let started = Date()
    let written = payload.withUnsafeBytes { stream.write($0) }
    #expect(!written)
    #expect(Date().timeIntervalSince(started) < 2)
  }

  @Test func eraseNeedsTheCredentialAndTheHostKeepsNoneOfIt() throws {
    let device = WiredDevice()
    var host = RecoveryHost(stream: device.start())
    let wrong = Array("battery staple, battery staple".utf8)
    let refused = try wrong.withUnsafeBytes { bytes throws(RecoveryHostFailure) in
      try host.erase(credential: bytes)
    }
    #expect(refused == .credentialRejected)
    #expect(firstIndex(of: wrong, in: host.outbox) == nil)
    let right = Array("correct horse".utf8)
    let erased = try right.withUnsafeBytes { bytes throws(RecoveryHostFailure) in
      try host.erase(credential: bytes)
    }
    #expect(erased == .erased)
    #expect(firstIndex(of: right, in: host.outbox) == nil)
    device.stop()
    #expect(
      device.program.machine.element.performed == [.destroyKeys, .removeCredential, .discardUserData])
  }

  @Test func aCredentialLongerThanTheDeviceTakesIsNotSent() throws {
    let device = WiredDevice()
    var host = RecoveryHost(stream: device.start())
    let limit = try host.readStatus().payloadLimit
    let long = [UInt8](repeating: 0x61, count: limit + 1)
    let refused = long.withUnsafeBytes { bytes in
      failure { () throws(RecoveryHostFailure) in try host.erase(credential: bytes) }
    }
    #expect(refused == .payloadTooLong)
    device.stop()
    #expect(device.served == [.answered(.status)])
    #expect(device.program.machine.element.attemptsLeft == 3)
  }

  @Test func anEraseAStepStoppedIsContinuedAndOnlyThenDoesTheDeviceRestart() throws {
    let device = WiredDevice()
    device.program.machine.element.failing = (.discardUserData, 1)
    var host = RecoveryHost(stream: device.start())
    let right = Array("correct horse".utf8)
    let stopped = try right.withUnsafeBytes { bytes throws(RecoveryHostFailure) in
      try host.erase(credential: bytes)
    }
    #expect(stopped == .stopped(.discardUserData))
    #expect(try host.readStatus().pendingEraseStep == .discardUserData)
    #expect(try host.restart() == false)
    var trains = NoHostTrains()
    #expect(try host.recover(trains: &trains) == .refused(code: recoveryCode(.busy)))
    #expect(try host.continueErase() == .erased)
    #expect(try host.readStatus().pendingEraseStep == nil)
    #expect(try host.restart())
    device.stop()
    #expect(device.served.last == .restart)
    #expect(!device.program.machine.element.userDataPresent)
  }

  @Test func aDeviceWhoseFramesTheHostCannotHoldIsNotServed() throws {
    let device = WiredDevice(frameBytes: 4096)
    var host = RecoveryHost(stream: device.start(), largestPayload: 512)
    #expect(failure { () throws(RecoveryHostFailure) in try host.readStatus() } == .deviceFramesTooLong)
    device.stop()
  }

  @Test func aDeviceThatIsGoneIsReportedAndNotWaitedOnForever() throws {
    let device = WiredDevice()
    let cable = device.start(waitMilliseconds: 200)
    // The device's end stops serving: the cable is there, nothing answers.
    var ends: [Int32] = [0, 0]
    #expect(socketpair(AF_UNIX, streamSocket, 0, &ends) == 0)
    defer {
      close(ends[0])
      close(ends[1])
    }
    var silent = RecoveryHost(
      stream: FileDescriptorStream(descriptor: ends[0], waitMilliseconds: 100))
    #expect(failure { () throws(RecoveryHostFailure) in try silent.readStatus() } == .linkLost)
    // And a cable that was pulled.
    var host = RecoveryHost(stream: cable)
    _ = try host.readStatus()
    close(ends[1])
    ends[1] = -1
    var pulled = RecoveryHost(
      stream: FileDescriptorStream(descriptor: ends[0], waitMilliseconds: 100))
    #expect(failure { () throws(RecoveryHostFailure) in try pulled.readStatus() } == .linkLost)
    device.stop()
  }

  /// The tool itself, run as a process against a device on a Unix socket.
  @Test func theToolAsksADeviceOnASocketAndSavesItsExport() throws {
    let scratch = try Scratch()
    let socketPath = scratch.path + "/cable"
    let listener = socket(AF_UNIX, streamSocket, 0)
    try #require(listener >= 0)
    defer { close(listener) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let name = Array(socketPath.utf8)
    try #require(name.count < MemoryLayout.size(ofValue: address.sun_path))
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: name) }
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    try #require(bound == 0 && listen(listener, 1) == 0)
    let tool = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
      .appendingPathComponent("tarwin-recover")
    try #require(FileManager.default.isExecutableFile(atPath: tool.path))
    let exports = scratch.path + "/exports"
    try FileManager.default.createDirectory(atPath: exports, withIntermediateDirectories: true)
    let held = diagnostics()

    func run(_ arguments: [String], damage: Bool = false) throws -> (Int32, WiredDevice) {
      let process = Process()
      process.executableURL = tool
      process.arguments = ["unix:" + socketPath, "--wait", "20"] + arguments
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      process.standardInput = FileHandle.nullDevice
      try process.run()
      let accepted = accept(listener, nil, nil)
      try #require(accepted >= 0)
      let device = WiredDevice(cable: accepted)
      device.program.machine.diagnostics.held = held
      if damage { try device.damageAFile(.a) }
      _ = device.start()
      process.waitUntilExit()
      device.stop()
      return (process.terminationStatus, device)
    }

    let (status, asked) = try run(["status"])
    #expect(status == 0)
    #expect(asked.served == [.answered(.status)])

    let (exported, _) = try run(["export", exports])
    #expect(exported == 0)
    #expect(
      FileManager.default.contents(atPath: exports + "/" + diagnosticFileName(.panicRecord))
        .map { Array($0) } == held[DiagnosticArtifact.panicRecord.rawValue])

    // A slot that cannot be repaired and has no train: the tool says so in
    // its exit status, and the device was asked to recover.
    let (unrecovered, device) = try run(["recover"], damage: true)
    #expect(unrecovered == 1)
    #expect(device.served.contains(.answered(.recover)))
    #expect(device.nextBoot() == .slot(.b))

    // With the slot's train the same request recovers it.
    let train = try scratch.train("a", RecoveryWorld().forA)
    let (recovered, restored) = try run(["recover", "--train-a", train], damage: true)
    #expect(recovered == 0)
    #expect(restored.recovery.scrub(.a) == .intact)

    // A command line the tool does not know reaches no device.
    let wrong = Process()
    wrong.executableURL = tool
    wrong.arguments = ["unix:" + socketPath, "format"]
    wrong.standardOutput = FileHandle.nullDevice
    wrong.standardError = FileHandle.nullDevice
    try wrong.run()
    wrong.waitUntilExit()
    #expect(wrong.terminationStatus == 2)
  }
}
