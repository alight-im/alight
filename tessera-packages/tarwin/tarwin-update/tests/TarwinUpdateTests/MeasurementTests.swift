import TRFS
import TarwinBoot
import TarwinUpdate
import Testing

/// A TPM with a SHA-256 bank: PCR_Read and PCR_Extend as TarwinBoot issues them.
struct ModelTpm: TpmPort {
  var buffer = [UInt8](repeating: 0, count: 128)
  var pcrs = [[UInt8]](repeating: [UInt8](repeating: 0, count: 32), count: 24)
  var extensions = 0
  /// Answer this many extensions with a failure, without extending.
  var refusedExtensions = 0
  /// Extend, then lose the reply.
  var losesReply = false

  func byteCount() -> UInt64 { UInt64(buffer.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { buffer[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { buffer[Int(offset)] = value }

  mutating func submit(_ size: UInt64) -> UInt64 {
    let code = buffer[6..<10].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    var reply: [UInt8]
    switch code {
    case 0x17e:
      guard size == 20, buffer[18].nonzeroBitCount == 1 else { return 0 }
      let index = 8 + buffer[18].trailingZeroBitCount
      reply =
        [128, 1, 0, 0, 0, 62, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 1, 0, 11, 3, 0, buffer[18], 0]
        + [0, 0, 0, 1, 0, 32] + pcrs[index]
    case 0x182:
      guard size == 65 else { return 0 }
      if refusedExtensions > 0 {
        refusedExtensions -= 1
        return 0
      }
      let index = Int(buffer[13])
      pcrs[index] = bytes(of: digest(pcrs[index] + Array(buffer[33..<65])))
      extensions += 1
      if losesReply { return 0 }
      reply = [128, 2, 0, 0, 0, 19, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0]
    default: return 0
    }
    buffer.replaceSubrange(0..<reply.count, with: reply)
    return UInt64(reply.count)
  }
}

/// An event log as firmware hands it over: the header naming one SHA-256 bank.
final class MeasuredMachine {
  let log = UnsafeMutableRawBufferPointer.allocate(byteCount: 2048, alignment: 8)
  var measurements: UpdateMeasurements<ModelTpm>
  let header: Int

  init() {
    let spec =
      Array("Spec ID Event03".utf8) + [0] + [0, 0, 0, 0, 0, 2, 0, 2, 1, 0, 0, 0, 11, 0, 32, 0, 0]
    var prefix = [UInt8](repeating: 0, count: 32)
    prefix[4] = 3
    prefix[28] = UInt8(spec.count)
    prefix += spec
    log.initializeMemory(as: UInt8.self, repeating: 0)
    log.copyBytes(from: prefix)
    header = prefix.count
    measurements = UpdateMeasurements(
      port: ModelTpm(), log: log, used: UInt64(prefix.count),
      initialSystemPCR: .init(repeating: 0), initialSoftRebootPCR: .init(repeating: 0))
  }

  deinit { log.deallocate() }

  /// What a verifier computes for `pcr` from the published log alone.
  func replayed(_ pcr: UInt8) -> [UInt8]? {
    let used = UnsafeRawBufferPointer(rebasing: log[0..<Int(measurements.logUsed)])
    guard let value = replayMeasuredPCR(used, index: pcr, initial: .init(repeating: 0)) else {
      return nil
    }
    return (0..<32).map { value[$0] }
  }

  /// The (PCR, digest) pairs the published log holds.
  var events: [(pcr: UInt32, digest: [UInt8])] {
    let used = UnsafeRawBufferPointer(rebasing: log[0..<Int(measurements.logUsed)])
    let format = EventLogFormat(used)!
    var found: [(UInt32, [UInt8])] = []
    var at = format.firstEvent
    while at < used.count, let event = format.event(used, at: at) {
      found.append((event.pcr, Array(used[event.sha256..<(event.sha256 + 32)])))
      at = event.payload.upperBound
    }
    return found
  }

  var live: [[UInt8]] { measurements.port.pcrs }
}

func extended(_ digests: [Digest256]) -> [UInt8] {
  digests.reduce([UInt8](repeating: 0, count: 32)) { bytes(of: digest($0 + bytes(of: $1))) }
}

@Suite struct MeasurementTests {
  @Test func aSoftRebootLeavesPCR12AndTheLogDescribingTheNewBootSet() {
    var world = RebootWorld()
    let machine = MeasuredMachine()
    world.platform.machine = machine
    #expect(world.reboot() == .entered)
    let hash = digest(world.fixture.bootSet)
    #expect(machine.live[12] == extended([hash]))
    #expect(machine.replayed(12) == machine.live[12])
    #expect(machine.events.map(\.pcr) == [12])
    #expect(machine.events.first?.digest == bytes(of: hash))
    // No other register moved.
    for index in 0..<24 where index != 12 {
      #expect(machine.live[index] == [UInt8](repeating: 0, count: 32))
    }
    // The extension precedes quiescing and the jump.
    let order = world.platform.events
    #expect(order.firstIndex(of: "pcr12")! < order.firstIndex(of: "quiesce")!)
  }

  @Test func successiveSoftRebootsAccumulateInOrder() {
    let machine = MeasuredMachine()
    var hashes: [Digest256] = []
    for round in 0..<3 {
      let bootSet = Array("boot set \(round)".utf8)
      let hash = digest(bootSet)
      hashes.append(hash)
      let measured = bootSet.withUnsafeBytes {
        machine.measurements.extendPCR12(bootSet: $0, digest: hash)
      }
      #expect(measured)
      #expect(machine.live[12] == extended(hashes))
      #expect(machine.replayed(12) == machine.live[12])
    }
    #expect(machine.events.map(\.digest) == hashes.map { bytes(of: $0) })
  }

  @Test func aSoftRebootWhoseMeasurementIsUncertainNeedsAFullRebootAndMeasuresNothingMore() {
    for lost in [false, true] {
      var world = RebootWorld()
      let machine = MeasuredMachine()
      machine.measurements.port.refusedExtensions = lost ? 0 : 1
      machine.measurements.port.losesReply = lost
      world.platform.machine = machine
      #expect(world.reboot() == .fullRebootRequired(.measurement))
      #expect(world.platform.enteredAt == nil)
      #expect(!world.platform.events.contains("quiesce"))
      // The published log never names an event the caller was not told of.
      #expect(machine.events.isEmpty && machine.measurements.stopped)
      // Until firmware resets the registers nothing else is measured.
      machine.measurements.port.losesReply = false
      let extensions = machine.measurements.port.extensions
      let again = world.fixture.bootSet.withUnsafeBytes {
        machine.measurements.extendPCR12(bootSet: $0, digest: digest(world.fixture.bootSet))
      }
      #expect(!again)
      let snapshot = machine.measurements.measureSystemRoot(
        expected: world.fixture.targetRoot, observed: world.fixture.targetRoot)
      #expect(!snapshot)
      #expect(machine.measurements.port.extensions == extensions)
    }
  }

  @Test func aRegisterThatDoesNotMatchTheLogIsNeverExtended() {
    // Something extended PCR 12 without publishing an event: the log no
    // longer describes the machine, and adding to it would hide that.
    let machine = MeasuredMachine()
    machine.measurements.port.pcrs[12][5] ^= 1
    let before = machine.live
    let bootSet = Array("boot set".utf8)
    let measured = bootSet.withUnsafeBytes {
      machine.measurements.extendPCR12(bootSet: $0, digest: digest(bootSet))
    }
    #expect(!measured)
    #expect(machine.live == before && machine.events.isEmpty && machine.measurements.stopped)
  }

  @Test func theMeasuredBytesMustBeTheVerifiedBytes() {
    let machine = MeasuredMachine()
    let bootSet = Array("boot set".utf8)
    let measured = bootSet.withUnsafeBytes {
      machine.measurements.extendPCR12(bootSet: $0, digest: digest("another boot set"))
    }
    #expect(!measured)
    #expect(machine.measurements.stopped)
  }

  @Test func aSnapshotIsMeasuredOnlyAsTheRootTheTrainSigned() {
    let machine = MeasuredMachine()
    let signed = digest("signed root")
    let refused = machine.measurements.measureSystemRoot(
      expected: signed, observed: digest("found root"))
    #expect(!refused)
    #expect(machine.measurements.port.extensions == 0 && machine.events.isEmpty)
  }

  @Test func liveActivationMeasuresTheInstalledSnapshotThroughTheTRFSSystemMount() {
    // §29.2 on real TRFS: the installed snapshot is mounted by TRFS's system
    // mount, which extends PCR 11 through the kernel's measurement state.
    let fixture = makeFixture(kernelChanged: false)
    let world = InstallWorld(fixture)
    #expect(world.install(fixture) == .installed(slot: .b, path: .liveActivation))
    let machine = MeasuredMachine()
    var snapshots = LiveSnapshots(bootRoot: fixture.baseRoot)
    let app = snapshots.bindNewProcess()
    var platform = TrfsLivePlatform(disk: world.diskB, machine: machine)
    platform.services = [snapshots.bindNewProcess()]

    // A root no volume publishes is refused with nothing measured.
    var unknown = fixture.decoded
    unknown.targetRoot = digest("not installed")
    #expect(
      activateSystemSnapshot(
        manifest: unknown, path: .liveActivation, snapshots: &snapshots, platform: &platform)
        == .refused)
    #expect(machine.measurements.port.extensions == 0 && snapshots.currentRoot == fixture.baseRoot)

    #expect(
      activateSystemSnapshot(
        manifest: fixture.decoded, path: .liveActivation, snapshots: &snapshots,
        platform: &platform) == .activated)
    #expect(machine.live[11] == extended([fixture.targetRoot]))
    #expect(machine.replayed(11) == machine.live[11])
    #expect(machine.events.map(\.pcr) == [11])
    // Services read the new train's files; the application's binding still
    // names the snapshot it started from.
    #expect(platform.servedInit() == initOfTarget)
    #expect(snapshots.root(of: platform.services[0]) == fixture.targetRoot)
    #expect(snapshots.root(of: app) == fixture.baseRoot)
  }

  @Test func aLiveActivationWhoseMeasurementFailsMountsNothing() {
    let fixture = makeFixture(kernelChanged: false)
    let world = InstallWorld(fixture)
    #expect(world.install(fixture) == .installed(slot: .b, path: .liveActivation))
    let machine = MeasuredMachine()
    machine.measurements.port.refusedExtensions = 1
    var snapshots = LiveSnapshots(bootRoot: fixture.baseRoot)
    var platform = TrfsLivePlatform(disk: world.diskB, machine: machine)
    #expect(
      activateSystemSnapshot(
        manifest: fixture.decoded, path: .liveActivation, snapshots: &snapshots,
        platform: &platform) == .rebootRequired)
    #expect(platform.servedInit() == nil && snapshots.currentRoot == fixture.baseRoot)
    let launched = snapshots.bindNewProcess()
    #expect(snapshots.root(of: launched) == fixture.baseRoot)
  }
}

/// Live activation over a real TRFS volume and the kernel's measurement state.
struct TrfsLivePlatform: ~Copyable, LiveActivationPlatform {
  let disk: RamDisk
  let machine: MeasuredMachine
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  var mounted: TrfsVolume<RamDisk>?
  var services: [SnapshotBinding] = []

  init(disk: RamDisk, machine: MeasuredMachine) {
    self.disk = disk
    self.machine = machine
  }

  deinit { scratch.deallocate() }

  mutating func mountMeasured(_ root: Digest256) -> SnapshotMount {
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    var asked = false
    let machine = machine
    let done = volume.mountSystem(expected: trfsDigest(root)) { found in
      asked = true
      return machine.measurements.measureSystemRoot(expected: root, observed: digest256(found))
    }
    guard done else { return asked ? .failed : .absent }
    mounted = consume volume
    return .mounted
  }

  /// `bin/init` as the mounted snapshot serves it.
  func servedInit() -> [UInt8]? {
    switch mounted {
    case .some(let volume): return readFile(volume, ["bin", "init"])
    case .none: return nil
    }
  }

  mutating func unmountSnapshot(_ root: Digest256) { mounted = nil }

  mutating func restartServices(_ snapshots: inout LiveSnapshots) -> Bool {
    for index in services.indices {
      _ = snapshots.releaseProcess(services[index])
      services[index] = snapshots.bindNewProcess()
    }
    return true
  }

  mutating func retireSnapshot(_ root: Digest256) {}
}
