import TRFS
import TarwinBoot
import TarwinPanic
import TarwinPanicRecovery
import TarwinUpdate
import Testing

// Tarwin §30.3: the recovery program, asked over its link by a host
// (decision PN-053).

struct RecordingRecoveryAudit: RecoveryAudit {
  var events: [RecoveryAuditEvent] = []
  mutating func note(_ event: RecoveryAuditEvent) { events.append(event) }
}

struct TestMachine: RecoveryMachine {
  var authority: ModelAuthority
  var drivers: ModelDrivers
  var images: TrfsSlotImages<RamDisk>
  var snapshots: TrfsSlotVolumes<RamDisk>
  var bootSets: ModelBootSets
  var slots: ModelSlots
  var element = ModelEraseDevice()
  var diagnostics = ModelDiagnostics()
  var watchdogResetIndication: Bool? = nil
  var carried = ModelSlotTrains()
  var audit = RecordingRecoveryAudit()
}

/// The host at the other end of the cable. It answers what the device asks
/// in the middle of a request and keeps what the device sends.
final class ModelHost: RecoveryLink {
  var toDevice: [UInt8] = []
  var taken = 0
  private var partial: [UInt8] = []
  /// Answers and rejections, in order.
  var answers: [(kind: RecoveryFrameKind, payload: [UInt8])] = []
  /// The trains the host has, by slot.
  var trains: [UInt8: TrainFixture] = [:]
  /// Train reads still served before the host stops serving them.
  var readsBeforeStop: Int?
  /// Each train read asked: slot, artifact, offset.
  var asked: [(slot: UInt8, artifact: UInt8, offset: UInt64)] = []
  /// Artifacts the host kept, and the digest the device gave for each.
  var kept: [UInt8: [UInt8]] = [:]
  var digests: [UInt8: Digest256] = [:]
  var abandoned: [UInt8] = []
  /// An artifact the host will not keep.
  var refusing: UInt8?
  private var open: (artifact: UInt8, size: UInt64, bytes: [UInt8])?
  /// The longest payload the device sent.
  var longestPayload = 0

  static func frame(_ kind: RecoveryFrameKind, _ payload: [UInt8] = []) -> [UInt8] {
    var header = [UInt8](repeating: 0, count: recoveryFrameHeaderBytes)
    let ok = payload.withUnsafeBytes { body in
      header.withUnsafeMutableBytes { writeRecoveryFrameHeader(kind, payload: body, into: $0) }
    }
    precondition(ok)
    return header + payload
  }

  func ask(_ kind: RecoveryFrameKind, _ payload: [UInt8] = []) {
    toDevice += ModelHost.frame(kind, payload)
  }

  func receive(into buffer: UnsafeMutableRawBufferPointer) -> Bool {
    guard toDevice.count - taken >= buffer.count else { return false }
    buffer.copyBytes(from: toDevice[taken..<(taken + buffer.count)])
    taken += buffer.count
    return true
  }

  func send(_ bytes: UnsafeRawBufferPointer) -> Bool {
    partial += Array(bytes)
    while partial.count >= recoveryFrameHeaderBytes {
      guard let header = partial[0..<16].withUnsafeBytes({ readRecoveryFrameHeader($0) }),
        header.wellFormed, let kind = RecoveryFrameKind(rawValue: header.kind)
      else { return false }
      let end = 16 + Int(header.payloadBytes)
      guard partial.count >= end else { break }
      let payload = Array(partial[16..<end])
      let sum = partial[0..<16].withUnsafeBytes { head in
        payload.withUnsafeBytes { recoveryFrameChecksum(header: head, payload: $0) }
      }
      guard sum == header.checksum else { return false }
      partial.removeFirst(end)
      longestPayload = max(longestPayload, payload.count)
      took(kind, payload)
    }
    return true
  }

  private func word(_ bytes: [UInt8], _ at: Int, _ count: Int) -> UInt64 {
    (0..<count).reduce(0) { $0 | UInt64(bytes[at + $1]) << (UInt64($1) * 8) }
  }

  private func took(_ kind: RecoveryFrameKind, _ payload: [UInt8]) {
    switch kind {
    case .trainRead:
      let offset = word(payload, 8, 8)
      asked.append((payload[0], payload[1], offset))
      if let left = readsBeforeStop {
        guard left > 0 else {
          ask(.trainUnavailable)
          return
        }
        readsBeforeStop = left - 1
      }
      guard let train = trains[payload[0]], let artifact = TrainArtifact(rawValue: payload[1])
      else {
        ask(.trainData)
        return
      }
      let all = ModelTrainSource(train).bytes(artifact)
      let count = max(0, min(Int(word(payload, 4, 4)), all.count - Int(offset)))
      ask(.trainData, Array(all[Int(offset)..<(Int(offset) + count)]))
    case .artifactBegin:
      open = (payload[0], word(payload, 8, 8), [])
    case .artifactData:
      open?.bytes += payload
    case .artifactEnd:
      let given = payload.withUnsafeBytes { Digest256($0, at: 4) }
      let whole =
        open.map { $0.artifact == payload[0] && UInt64($0.bytes.count) == $0.size } ?? false
      let keep = whole && digest(open!.bytes) == given && refusing != payload[0]
      if keep {
        kept[payload[0]] = open!.bytes
        digests[payload[0]] = given
      }
      open = nil
      ask(.artifactVerdict, [keep ? 1 : 0])
    case .artifactAbandon:
      abandoned.append(payload[0])
      open = nil
    default:
      answers.append((kind, payload))
    }
  }
}

/// A device in recovery with a host on its link.
final class LinkedDevice {
  let recovery: RecoveryWorld
  let host = ModelHost()
  let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 2 << 20, alignment: 8)
  let frame: UnsafeMutableRawBufferPointer
  var program: RecoveryProgram<TestMachine, ModelHost>

  init(
    _ recovery: RecoveryWorld = RecoveryWorld(), image: KernelImageKind = .release,
    frameBytes: Int = 1024
  ) {
    self.recovery = recovery
    frame = .allocate(byteCount: frameBytes, alignment: 8)
    let machine = TestMachine(
      authority: recovery.world.authority, drivers: recovery.world.drivers,
      images: TrfsSlotImages(
        a: recovery.world.diskA, b: recovery.world.diskB, scratch: recovery.scratch,
        page: recovery.page, work: recovery.work)!,
      snapshots: recovery.world.volumes, bootSets: recovery.world.bootSets,
      slots: recovery.world.slots)
    program = RecoveryProgram(
      bootSlot: .recovery, image: image, machine: machine, link: host, staging: staging,
      frame: frame)!
  }

  deinit {
    staging.deallocate()
    frame.deallocate()
  }

  /// Ask, let the device serve, and return its answer's payload.
  func request(_ kind: RecoveryFrameKind, _ payload: [UInt8] = []) -> (RecoveryServed, [UInt8]) {
    host.ask(kind, payload)
    let served = program.serve()
    return (served, host.answers.last?.payload ?? [])
  }

  /// What `tarboot` would start now.
  func nextBoot() -> ProtectedBootSelection {
    var copy = program.machine.slots
    return selectProtectedBootSlot(&copy, recoveryRequested: false)
  }

  func damageAFile(_ slot: Slot) throws {
    let disk = recovery.disk(slot)
    let at = try #require(firstIndex(of: Array(initOfTarget[4096..<4160]), in: disk.live))
    disk.live[at + 9] ^= 0x04
    disk.stable = disk.live
  }

  /// Whether the frame memory holds `needle` anywhere.
  func frameHolds(_ needle: [UInt8]) -> Bool {
    firstIndex(of: needle, in: Array(UnsafeRawBufferPointer(frame))) != nil
  }
}

private func offset(_ answer: [UInt8]) -> UInt64 {
  (0..<8).reduce(0) { $0 | UInt64(answer[4 + $1]) << (UInt64($1) * 8) }
}

@Suite struct ProgramTests {
  @Test func onlyAKernelBootedFromTheRecoveryBootSetRunsTheProgram() {
    let device = LinkedDevice()
    for slot in [TarwinPanic.BootSlot.a, .b] {
      let machine = device.program.machine
      var made = false
      if RecoveryProgram(
        bootSlot: slot, image: .release, machine: machine, link: ModelHost(),
        staging: device.staging, frame: device.frame) != nil
      {
        made = true
      }
      #expect(!made)
    }
  }

  @Test func statusReportsTheSlotStateTheExportWouldAndChangesNothing() {
    let device = LinkedDevice()
    device.program.machine.watchdogResetIndication = true
    let before = device.recovery.contents
    let (served, answer) = device.request(.status)
    #expect(served == .answered(.status))
    #expect(device.host.answers.last?.kind == .statusAnswer)
    #expect(answer.count == recoveryStatusAnswerBytes)
    #expect(answer[0] == 2)

    var expected = [UInt8](repeating: 0, count: slotStateArtifactBytes)
    var bootSets = device.program.machine.bootSets
    var slots = device.program.machine.slots
    let wrote = expected.withUnsafeMutableBytes {
      writeSlotStateArtifact(
        authority: device.program.machine.authority, bootSets: &bootSets, slots: &slots,
        watchdogResetIndication: true, into: $0)
    }
    #expect(wrote)
    #expect(Array(answer.suffix(slotStateArtifactBytes)) == expected)
    #expect(device.recovery.contentsUnchanged(since: before))
    #expect(device.program.machine.slots.writes == 0)
    // The payload length it states is one it accepts and the next is not.
    let most = Int(answer[4]) | Int(answer[5]) << 8 | Int(answer[6]) << 16 | Int(answer[7]) << 24
    #expect(device.request(.erase, [UInt8](repeating: 1, count: most)).0 == .answered(.erase))
    device.host.toDevice += ModelHost.frame(.erase, [UInt8](repeating: 1, count: most + 1))
    #expect(device.program.serve() == .rejected(.tooLong))
  }


  @Test func requestsAndRejectionsAreWrittenToTheRecoveryAudit() {
    let device = LinkedDevice()
    #expect(device.program.machine.audit.events.map(\.kind) == [.boot])
    let (served, _) = device.request(.status)
    #expect(served == .answered(.status))
    device.host.toDevice += ModelHost.frame(.erase, [UInt8](repeating: 0xa7, count: 2_000))
    #expect(device.program.serve() == .rejected(.tooLong))

    let events = device.program.machine.audit.events
    #expect(events.map(\.kind) == [.boot, .status, .status, .rejected])
    #expect(events[1].outcome == .started)
    #expect(events[1].detail == 0)
    #expect(events[2].outcome == .answered)
    #expect(events[3].outcome == .refused)
    #expect(events[3].subject == UInt64(RecoveryRejection.tooLong.rawValue))
    // The fixed-width event carries the request's length, never its bytes.
    #expect(events.allSatisfy { $0.subject != 0xa7a7a7a7a7a7a7a7 && $0.detail != 0xa7a7a7a7a7a7a7a7 })
  }

  @Test func intactSlotsAreRepairedWithoutAskingTheHostForATrain() {
    let device = LinkedDevice()
    let before = device.recovery.contents
    let (served, answer) = device.request(.recover)
    #expect(served == .answered(.recover))
    #expect(device.host.answers.last?.kind == .recoverAnswer)
    // Finished; slot A, which slot state names active, boots next; both repaired.
    #expect(answer[0] == 0 && answer[1] == Slot.a.rawValue)
    #expect(answer[4] == 0 && answer[12] == 0)
    #expect(device.host.asked.isEmpty)
    #expect(device.recovery.contentsUnchanged(since: before))
    #expect(device.nextBoot() == .slot(.a))
  }

  @Test func aDamagedSlotIsRestoredFromTheHostsTrainAndTheOtherIsNotFetched() throws {
    let device = LinkedDevice()
    try device.damageAFile(.b)
    device.host.trains = [0: device.recovery.forA, 1: device.recovery.forB]
    let volumeA = device.recovery.world.diskA.live
    let (served, answer) = device.request(.recover)
    #expect(served == .answered(.recover))
    #expect(answer[0] == 0 && answer[1] == Slot.a.rawValue)
    #expect(answer[4] == 0)
    // Slot B was restored, and its system image is what was written.
    #expect(answer[12] == 1 && answer[13] == 1)
    #expect(device.host.asked.allSatisfy { $0.slot == Slot.b.rawValue })
    #expect(!device.host.asked.isEmpty)
    #expect(device.recovery.scrub(.b) == .intact)
    #expect(device.recovery.world.diskA.live == volumeA)
  }

  @Test func aSlotTheDeviceCarriesATrainForIsRestoredWithoutTheHost() throws {
    let device = LinkedDevice()
    try device.damageAFile(.b)
    device.program.machine.carried.sources[Slot.b.rawValue] = ModelTrainSource(
      device.recovery.forB)
    let (_, answer) = device.request(.recover)
    #expect(answer[0] == 0 && answer[12] == 1)
    #expect(device.host.asked.isEmpty)
    #expect(device.recovery.scrub(.b) == .intact)
  }

  @Test func aHostWithNoTrainLeavesTheDamagedSlotAndTheDeviceBootsTheOther() throws {
    let device = LinkedDevice()
    try device.damageAFile(.a)
    let volumeA = device.recovery.world.diskA.live
    let (_, answer) = device.request(.recover)
    #expect(answer[0] == 0 && answer[1] == Slot.b.rawValue)
    // Slot A: unrecovered; repair found it damaged, and no train restored it.
    #expect(answer[4] == 2)
    #expect(
      RecoveryReason(class: answer[6], code: answer[7])
        == recoveryReason(SlotRecoveryRefusal.session(.slotDamaged)))
    #expect(answer[8] != 0)
    #expect(answer[12] == 0)
    #expect(device.recovery.world.diskA.live == volumeA)
    #expect(device.nextBoot() == .slot(.b))
  }

  @Test func aHostThatStopsIsToldWhereAndTheNextRequestContinuesFromThere() throws {
    let device = LinkedDevice()
    try device.damageAFile(.b)
    device.host.trains = [1: device.recovery.forB]
    device.host.readsBeforeStop = 6
    let volumeB = device.recovery.world.diskB.live
    let (served, answer) = device.request(.recover)
    #expect(served == .answered(.recover))
    #expect(answer[0] == 1 && answer[1] == Slot.b.rawValue)
    let artifact = answer[2]
    let stoppedAt = offset(answer)
    // Nothing was written to the slot.
    #expect(device.recovery.world.diskB.live == volumeB)
    #expect(device.request(.status).1[3] & 1 == 1)

    let askedBefore = device.host.asked.count
    device.host.readsBeforeStop = nil
    let (_, second) = device.request(.recover)
    #expect(second[0] == 0 && second[12] == 1)
    let first = try #require(device.host.asked.dropFirst(askedBefore).first)
    #expect(first.artifact == artifact && first.offset == stoppedAt)
    // Only the read the host refused was asked twice: nothing the device
    // already held was fetched again.
    var seen: Set<[UInt64]> = []
    var repeated: [[UInt64]] = []
    for read in device.host.asked {
      let key = [UInt64(read.artifact), read.offset]
      if !seen.insert(key).inserted { repeated.append(key) }
    }
    #expect(repeated == [[UInt64(artifact), stoppedAt]])
    #expect(device.recovery.scrub(.b) == .intact)
    #expect(device.request(.status).1[3] & 1 == 0)
  }

  @Test func aTrainTheHostCorruptsIsRefusedAndNothingIsWritten() throws {
    let device = LinkedDevice()
    try device.damageAFile(.b)
    var forged = device.recovery.forB
    forged.delta[forged.delta.count / 2] ^= 1
    device.host.trains = [1: forged]
    let volumeB = device.recovery.world.diskB.live
    let (_, answer) = device.request(.recover)
    #expect(answer[0] == 0 && answer[12] == 2)
    #expect(
      RecoveryReason(class: answer[16], code: answer[17], artifact: answer[18])
        == recoveryReason(TrainDownloadRefusal.corrupt(.delta)))
    #expect(device.recovery.world.diskB.live == volumeB)
  }

  @Test func eraseNeedsTheCredentialAndLeavesNoneOfItInTheFrame() {
    let device = LinkedDevice()
    let wrong = Array("battery staple, battery staple".utf8)
    let (served, refused) = device.request(.erase, wrong)
    #expect(served == .answered(.erase))
    #expect(device.host.answers.last?.kind == .eraseAnswer)
    #expect(refused[0] == 1 && refused[1] == 1)
    #expect(device.program.machine.element.performed.isEmpty)
    #expect(device.program.machine.element.keysPresent)
    #expect(!device.frameHolds(wrong))

    let right = Array("correct horse".utf8)
    let (_, erased) = device.request(.erase, right)
    #expect(erased[0] == 0)
    #expect(
      device.program.machine.element.performed == [.destroyKeys, .removeCredential, .discardUserData])
    #expect(!device.frameHolds(right))
  }

  @Test func aCredentialInAFrameThatIsRefusedIsNotKeptEither() {
    let device = LinkedDevice()
    let secret = Array("correct horse".utf8)
    var frame = ModelHost.frame(.erase, secret)
    frame[frame.count - 1] ^= 0x20
    device.host.toDevice += frame
    #expect(device.program.serve() == .rejected(.checksum))
    #expect(device.program.machine.element.performed.isEmpty)
    #expect(!device.frameHolds(Array(secret.dropLast())))
  }

  @Test func anEraseAStepStoppedIsContinuedAndTheDeviceDoesNotRestartInBetween() {
    let device = LinkedDevice()
    device.program.machine.element.failing = (.discardUserData, 1)
    let (_, stopped) = device.request(.erase, Array("correct horse".utf8))
    #expect(stopped[0] == 3 && stopped[1] == EraseStep.discardUserData.rawValue)
    #expect(device.program.machine.element.userDataPresent)
    #expect(device.request(.status).1[2] == EraseStep.discardUserData.rawValue)

    // Nothing else runs in the middle of an erase, and the device stays.
    let (restart, refusal) = device.request(.restart)
    #expect(restart == .answered(.restart) && refusal == [1])
    #expect(device.request(.recover).1[0] == 2)

    let (_, done) = device.request(.continueErase)
    #expect(done[0] == 0)
    #expect(!device.program.machine.element.userDataPresent)
    #expect(device.request(.status).1[2] == 0xff)
    #expect(device.request(.restart).0 == .restart)
  }

  @Test func anErasedDeviceIsRestoredFromTheHostBeforeItBoots() {
    let device = LinkedDevice()
    device.host.trains = [0: device.recovery.forA, 1: device.recovery.forB]
    #expect(device.request(.erase, Array("correct horse".utf8)).1[0] == 0)
    let (_, answer) = device.request(.recover)
    #expect(answer[0] == 0 && answer[1] != 0xff)
    // The first slot recovered had to come from a train.
    #expect(answer[4] == 1 || answer[12] == 1)
    #expect(!device.host.asked.isEmpty)
    #expect(device.nextBoot() != .recovery)
  }

  @Test func theExportReachesTheHostByteForByteWithItsDigests() {
    let device = LinkedDevice(image: .debug, frameBytes: 400)
    var held: [UInt8: [UInt8]] = [:]
    for (artifact, count) in [
      (DiagnosticArtifact.panicRecord, 10_000), (.kernelDump, 5000), (.measurementLog, 700),
      (.recoveryLog, 64),
    ] {
      held[artifact.rawValue] = (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ count) }
    }
    device.program.machine.diagnostics.held = held
    let before = device.recovery.contents
    let (served, report) = device.request(.export)
    #expect(served == .answered(.export))
    #expect(device.host.answers.last?.kind == .exportAnswer)
    for (artifact, content) in held {
      #expect(device.host.kept[artifact] == content)
      #expect(device.host.digests[artifact] == digest(content))
      #expect(report[0] & (1 << artifact) != 0)
    }
    #expect(device.host.kept[DiagnosticArtifact.slotState.rawValue]?.count == slotStateArtifactBytes)
    #expect(report[1] == 0 && report[2] == 0 && report[3] == 0)
    #expect(device.host.abandoned.isEmpty)
    #expect(device.recovery.contentsUnchanged(since: before))
    // Nothing sent was longer than the payload the device states.
    let status = device.request(.status).1
    let most = Int(status[4]) | Int(status[5]) << 8
    #expect(device.host.longestPayload <= most)
  }

  @Test func aReleaseKernelSendsNoDumpAndAnArtifactTheHostRefusesCostsOnlyItself() {
    let device = LinkedDevice(image: .release)
    device.program.machine.diagnostics.held = [
      DiagnosticArtifact.panicRecord.rawValue: [UInt8](repeating: 7, count: 3000),
      DiagnosticArtifact.kernelDump.rawValue: [UInt8](repeating: 9, count: 3000),
      DiagnosticArtifact.recoveryLog.rawValue: [UInt8](repeating: 5, count: 100),
    ]
    device.host.refusing = DiagnosticArtifact.panicRecord.rawValue
    let (_, report) = device.request(.export)
    let bit = { (artifact: DiagnosticArtifact) -> UInt8 in 1 << artifact.rawValue }
    #expect(report[2] == bit(.kernelDump))
    #expect(report[3] == bit(.panicRecord))
    #expect(report[1] == bit(.measurementLog))
    #expect(report[0] == bit(.slotState) | bit(.recoveryLog))
    #expect(device.host.kept[DiagnosticArtifact.kernelDump.rawValue] == nil)
    #expect(device.host.kept[DiagnosticArtifact.panicRecord.rawValue] == nil)
    #expect(device.host.abandoned == [DiagnosticArtifact.panicRecord.rawValue])
    #expect(device.host.kept[DiagnosticArtifact.recoveryLog.rawValue]?.count == 100)
  }

  @Test func bytesThatAreNotAFrameArePassedOverAndTheFrameAfterThemIsServed() {
    let device = LinkedDevice()
    device.host.toDevice += Array("AT+CGMI\r\nTRC".utf8)
    let (served, _) = device.request(.status)
    #expect(served == .answered(.status))
    #expect(device.host.answers.count == 1)
  }

  @Test func aRejectedFrameLeavesTheLinkFramedForTheNextRequest() {
    let device = LinkedDevice()
    let most = device.request(.status).1.withUnsafeBytes { bytes in
      Int(bytes[4]) | Int(bytes[5]) << 8 | Int(bytes[6]) << 16 | Int(bytes[7]) << 24
    }

    // Too long: its payload is noise the next serve passes over until the
    // real frame, exactly as PN-053's resynchronization rule states.
    device.host.toDevice += ModelHost.frame(.erase, [UInt8](repeating: 0xaa, count: most + 1))
    device.host.ask(.status)
    #expect(device.program.serve() == .rejected(.tooLong))
    #expect(device.program.serve() == .answered(.status))

    // A revision the device does not know is rejected the same way, and a
    // following well-formed request is neither lost nor treated as payload.
    var old = ModelHost.frame(.recover)
    old[5] = 2
    device.host.toDevice += old
    device.host.ask(.status)
    #expect(device.program.serve() == .rejected(.malformed))
    #expect(device.program.serve() == .answered(.status))
  }

  @Test func framesTheDeviceCannotActOnAreRejectedAndChangeNothing() {
    let device = LinkedDevice()
    let before = device.recovery.contents

    var corrupt = ModelHost.frame(.recover)
    corrupt[13] ^= 1
    var revision = ModelHost.frame(.recover)
    revision[5] = 2
    var unknown = ModelHost.frame(.status)
    unknown[4] = 0x7e
    unknown.withUnsafeMutableBytes { bytes in
      let sum = recoveryFrameChecksum(
        header: UnsafeRawBufferPointer(bytes), payload: UnsafeRawBufferPointer(rebasing: bytes[16...]))
      for index in 0..<4 { bytes[12 + index] = UInt8(truncatingIfNeeded: sum >> (index * 8)) }
    }
    let cases: [([UInt8], RecoveryRejection)] = [
      (corrupt, .checksum), (revision, .malformed), (unknown, .unknownKind),
      (ModelHost.frame(.recover, [1]), .malformed),
      (ModelHost.frame(.trainData, [1, 2, 3]), .unexpected),
      (ModelHost.frame(.artifactVerdict, [1]), .unexpected),
      (ModelHost.frame(.recoverAnswer), .unknownKind),
    ]
    for (frame, why) in cases {
      device.host.toDevice += frame
      #expect(device.program.serve() == .rejected(why))
      #expect(device.host.answers.last?.kind == .rejected)
      #expect(device.host.answers.last?.payload == [why.rawValue])
    }
    #expect(device.recovery.contentsUnchanged(since: before))
    #expect(device.program.machine.slots.writes == 0)
    #expect(device.program.machine.element.performed.isEmpty)
    // The link is still framed: the next request is served.
    #expect(device.request(.status).0 == .answered(.status))
  }

  @Test func aFramesChecksumIsCRC32COfItsHeaderAndPayloadAtAnyLength() {
    func reference(_ bytes: [UInt8]) -> UInt32 {
      var crc: UInt32 = ~0
      for byte in bytes {
        crc ^= UInt32(byte)
        for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0x82f6_3b78 : crc >> 1 }
      }
      return ~crc
    }
    // The published check value of CRC-32C.
    #expect(reference(Array("123456789".utf8)) == 0xe306_9283)
    for count in [0, 1, 36, 2047, 2048, 2049, 70_000] {
      let payload = (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 131 &+ count) }
      let frame = ModelHost.frame(.artifactData, payload)
      let stated = (0..<4).reduce(UInt32(0)) { $0 | UInt32(frame[12 + $1]) << ($1 * 8) }
      #expect(stated == reference(Array(frame[0..<12]) + payload))
    }
  }

  @Test func aLongFrameDamagedInTransitIsRefused() {
    let device = LinkedDevice(frameBytes: 8192)
    var frame = ModelHost.frame(.erase, [UInt8](repeating: 0x5a, count: 6000))
    frame[5000] ^= 0x80
    device.host.toDevice += frame
    #expect(device.program.serve() == .rejected(.checksum))
    #expect(device.request(.status).0 == .answered(.status))
  }

  @Test func aSilentLinkIsReportedAndAHalfFrameDoesNothing() {
    let device = LinkedDevice()
    #expect(device.program.serve() == .linkLost)
    device.host.toDevice += ModelHost.frame(.erase, Array("correct horse".utf8)).dropLast(3)
    #expect(device.program.serve() == .linkLost)
    #expect(device.program.machine.element.performed.isEmpty)
    #expect(device.host.answers.isEmpty)
  }

  @Test func aDriverBlockedTrainHasItsOwnDownloadReasonOnTheWire() {
    let driver = RequiredDriver(identifier: 77, api: .first)
    // The reason is the link's fixed-width wire contract (PN-061); the
    // driver's identity stays in the device's local refusal value.
    #expect(
      recoveryReason(TrainDownloadRefusal.driverBlocks(driver))
        == RecoveryReason(class: 5, code: 11))
    #expect(recoveryReason(TrainDownloadRefusal.driverBlocks(driver)).artifact == 0)
  }
}
