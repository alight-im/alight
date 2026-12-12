#if os(Linux) && arch(x86_64)
import Glibc
import Synchronization
import TVMM
import TarwinBoot

// One x64 machine on a Linux host: tvmm's machine (the runtime, the PCI
// bridge, the virtio devices, the vCPU backend and the machine owner) over
// a host call gate (KVM, or Tarwin's own hypervisor code in the VMX machine
// monitor). What is booted in it is the caller's: `HostMachine.run` builds
// the machine, has the caller install its boot image in guest memory, and
// runs it.
//
// The machine: RAM from zero, the precise-time clock in slot 0, a virtio
// console in slot 1, virtio disks from slot 2, the virtio-fs devices of its
// folders after them, its virtio-input devices after those and the optional
// virtio-sound and virtio-gpu functions after those, a virtio
// socket device in slot 28 when the guest has sockets with its host,
// virtio-pmem in slot 27 when the machine has persistent memory, a
// virtio memory balloon in slot 29, a virtio entropy device in slot 30, a
// virtio network device on tvmm's NAT in slot 31 when the guest has a
// network, the ECAM segment and the PCI memory window below 4 GiB, the
// in-kernel local APIC, and ACPI power control. Nothing else exists: no
// legacy platform devices, no interrupt lines.

/// What every guest of the machine configures.
public struct HostMachineConfiguration {
  public var memoryBytes: UInt64
  public var cpus = 1
  /// The processors the machine can have (§24.4 CPU hot-plug, VM-063): the
  /// guest starts with `cpus` of them and `HostMachineControl.addCpu` adds
  /// the others. Nil: no more than it starts with.
  public var maximumCpus: Int?
  /// The processor feature groups the guest has, of those the host has
  /// (§24.2, VM-052); nil: every group the host has.
  public var cpuFeatures: TvmmX64Features?
  /// The monitor-owned opaque machine-creation description admitted into
  /// migration machine identity (§24.4). Typed migration admission already
  /// carries architecture, memory, topology, features and device shape; these
  /// bytes must exactly distinguish every remaining creation input whose
  /// meaning this composer understands, such as firmware choice and backing
  /// placement. Nil means the composer has not supplied that exact evidence,
  /// so the running machine cannot produce a migration admission plan.
  public var migrationCreationConfiguration: [UInt8]?
  /// Disk image paths, in attach order.
  public var disks: [String] = []
  /// The machine's persistent-memory backing (§24.3 virtio-pmem), or nil
  /// for no such device.
  public var persistentMemory: HostMachinePersistentMemory?
  /// The host folders the guest was granted (§24.3 virtio-fs), each a
  /// device the guest mounts by the folder's tag. A folder's device has
  /// a stopped-state record while the guest holds no session on it, so a
  /// machine with folders is snapshotted while every one is idle, and a
  /// capture is refused with the machine unchanged while one is live.
  public var folders: [HostMachineFolder] = []
  /// The guest's input devices and the socket of their router (§24.3
  /// virtio-input; nil: no input device).
  public var input: HostMachineInput?
  /// The guest's audio service attachment (§24.3 virtio-sound; nil: no
  /// sound device). The service is VM-scoped and remains owned by the
  /// embedder; the machine only composes the virtio boundary around it.
  public var sound: HostMachineSound?
  /// The guest's display service attachment (§24.3 virtio-gpu; nil: no
  /// display device). The service owns host images, scanout surfaces and
  /// cursors for this machine alone.
  public var display: HostMachineDisplay?
  /// The guest's network attachment (nil: no network device).
  public var network: HostMachineNetwork?
  /// The guest's sockets with its host (nil: no socket device).
  public var sockets: HostMachineSockets?
  /// Persistent attestation keys provisioned into the machine's TPM. They
  /// are VM-image machine inputs: the embedder owns their private-key
  /// custody and chooses stable handles, public areas, qualified names and
  /// authorization values for the machine. Key operations run on the
  /// machine's concurrency domain, so machine composition admits only
  /// sendable custody objects. Empty: the TPM implements the Quote command
  /// but has no object that can answer it.
  public var tpmAttestationKeys: [any VirtualTPMAttestationKey & Sendable] = []
  /// The initial platform-hierarchy credential provisioned into the TPM.
  /// The control plane may rotate it with TPM2_HierarchyChangeAuth; after
  /// that only the rotated current credential is valid. Empty: the
  /// architectural empty initial authValue.
  public var tpmPlatformAuthorization: [UInt8] = []
  /// The vendor firmware-version evidence TPM2_Quote places in TPMS_ATTEST.
  public var tpmFirmwareVersion: UInt64 = 0
  /// Where the guest's console writes, and where it reads (nil: no input).
  /// The columns and rows are the size its virtio console publishes when
  /// the machine starts. A running machine's size changes through
  /// `HostMachineControl.resizeConsole`, and that host input survives device
  /// reset.
  public var consoleOutput: Int32 = 1
  public var consoleInput: Int32?
  public var consoleColumns: UInt16 = 80
  public var consoleRows: UInt16 = 25
  /// The embedder's hold on the running machine, if it wants one.
  public var control: HostMachineControl?
  /// Start from this snapshot instead of a boot image (§24.4). The
  /// configuration must be the one the snapshot was taken from; each disk
  /// the guest can write is made to hold what it held at the snapshot.
  public var restore: HostMachineRestore?

  public init(memoryBytes: UInt64) { self.memoryBytes = memoryBytes }
}

/// A host file backing the guest's virtio-pmem memory (§24.3). The file
/// is the memory: a new or empty file is made `bytes` long, an existing
/// file must already have exactly that length, and the guest writes it
/// in place. Snapshots carry the memory's bytes with the machine (VM-069)
/// and a restore puts them back, discarding what it holds now.
public struct HostMachinePersistentMemory: Sendable {
  public var path: String
  public var bytes: UInt64
  public init(path: String, bytes: UInt64) {
    self.path = path
    self.bytes = bytes
  }
}

/// A machine's virtio-sound attachment. Stream identifiers are their
/// configuration indexes: output streams come first, input streams after
/// them. The fixed reference profile is mono/stereo interleaved S16 at
/// 48 kHz in message transport, with no jacks, channel maps, controls or
/// event generation (VM-014).
public struct HostMachineSound {
  public var service: any VirtioSoundService
  public var outputStreams: Int
  public var inputStreams: Int
  /// The largest PCM buffer either direction may configure, in bytes.
  public var streamBufferBytes: UInt64

  public init(
    service: any VirtioSoundService, outputStreams: Int = 1, inputStreams: Int = 1,
    streamBufferBytes: UInt64 = 65536
  ) {
    self.service = service
    self.outputStreams = outputStreams
    self.inputStreams = inputStreams
    self.streamBufferBytes = streamBufferBytes
  }
}

/// A machine's virtio-gpu attachment. Each scanout's `surface` is the
/// display-service surface granted to this VM; surface handles never enter
/// the virtio wire. The non-VGA 2D profile has control and cursor queues,
/// no VIRGL, blobs, UUIDs, EDID or capsets (VM-021).
public struct HostMachineDisplay {
  public var service: any VirtioDisplayService
  public var scanouts: [Scanout]
  /// Total pixel memory the device charges to live images, in bytes.
  public var memoryBytes: UInt64
  public var imageLimit: Int

  public init(
    service: any VirtioDisplayService, scanouts: [Scanout],
    memoryBytes: UInt64 = 256 << 20, imageLimit: Int = 256
  ) {
    self.service = service
    self.scanouts = scanouts
    self.memoryBytes = memoryBytes
    self.imageLimit = imageLimit
  }
}

/// A virtio-net device and how its host link is attached (§24.3). A NAT
/// in this process gives the guest what the host reaches from the host's
/// address. A TAP interface is the administrator's bridge boundary: frames
/// cross it as they are, with addressing, routing and firewall policy owned
/// outside the VM.
public struct HostMachineNetwork: Sendable {
  public enum Attachment: Sendable {
    case nat(TvmmNatConfiguration)
    case tap(interface: String)
  }

  /// The guest's station address: six bytes, not a group address.
  public var mac: [UInt8]
  public var attachment: Attachment

  /// NAT configuration, for callers that compose the original attachment.
  public var nat: TvmmNatConfiguration {
    get {
      guard case .nat(let configuration) = attachment else { return TvmmNatConfiguration() }
      return configuration
    }
    set {
      guard case .nat = attachment else { return }
      attachment = .nat(newValue)
    }
  }

  public init(mac: [UInt8]) {
    self.mac = mac
    attachment = .nat(TvmmNatConfiguration())
  }

  public init(mac: [UInt8], tap interface: String) {
    self.mac = mac
    attachment = .tap(interface: interface)
  }

  /// A locally administered station address for the instance of this name.
  public static func mac(instance: String) -> [UInt8] {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in instance.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
    return [0x52, 0x54] + (0..<4).map { UInt8(truncatingIfNeeded: hash >> ($0 * 8 + 16)) }
  }
}

/// A committed snapshot in a snapshot directory. The volume is used by
/// the thread that builds the machine, and only until the machine runs.
public struct HostMachineRestore: @unchecked Sendable {
  public var volume: any TvmmSnapshotVolume
  public var identifier: UInt64
  public init(volume: any TvmmSnapshotVolume, identifier: UInt64) {
    self.volume = volume
    self.identifier = identifier
  }
}

/// An embedder's hold on a machine from outside its vCPU threads: it can
/// read guest memory and stop the machine while `HostMachine.run` runs it.
/// Before the machine runs and after it ended, reads return nil and `stop`
/// does nothing.
public final class HostMachineControl: Sendable {
  private struct Attached: @unchecked Sendable {
    var machine: TvmmNativeMachine?
    var ram: GuestRam?
    var snapshot: Snapshot?
    var lane: Lane?
    var balloon: MemoryBalloon?
    var addCpu: (() -> Bool)?
    var announceNetwork: (() -> Bool)?
    var resizeConsole: ((UInt16, UInt16) -> Bool)?
    var dirtySample: DirtySample?
    var migrationCapture: MigrationCapture?
    var migrationStorage: HostMigrationStorageSet?
    var migrationPlan: (() -> MigrationMachinePlan?)?
    var migrationEpoch: UInt64?
    var migrationPrecopyActive = false
    var migrationStorageActive = false
    var migrationTerminalCapture = false
    var migrationDirtyTracking = false
    var migrationDirtyLogConsumed = false
    var snapshotActive = false
  }
  private let attached = Mutex(Attached())

  public init() {}

  typealias Snapshot = (UInt64, UInt64, Bool, any TvmmSnapshotVolume, () -> Bool) -> Result<
    TvmmSnapshotManifest, TvmmSnapshotError
  >
  /// Sample the hypervisor's destructive dirty log in bounded chunks. The
  /// merge callback receives the memory-relative first page and chunk words.
  typealias DirtySample = (((UInt64, [UInt64]) -> Bool) -> Bool)
  /// Run terminal migration capture with the machine held stopped. The
  /// arguments are the confidential connection, the caller's cumulative
  /// precopy controller, destination memory durability evidence and
  /// cancellation. The controller is mutated while destructive backend dirty
  /// evidence is consumed so even a failed capture retains it for retry.
  typealias MigrationCapture = (
    MigrationNetworkSourceConnection, inout MigrationPrecopyController, Bool, () -> Bool
  ) -> Bool

  func attach(
    machine: TvmmNativeMachine, ram: GuestRam, lane: Lane, balloon: MemoryBalloon,
    addCpu: @escaping () -> Bool, announceNetwork: (() -> Bool)?,
    resizeConsole: ((UInt16, UInt16) -> Bool)?,
    dirtySample: @escaping DirtySample, migrationCapture: @escaping MigrationCapture,
    migrationStorage: HostMigrationStorageSet,
    migrationPlan: @escaping () -> MigrationMachinePlan?, snapshot: @escaping Snapshot
  ) {
    attached.withLock {
      $0 = Attached(
        machine: machine, ram: ram, snapshot: snapshot, lane: lane, balloon: balloon,
        addCpu: addCpu, announceNetwork: announceNetwork, resizeConsole: resizeConsole,
        dirtySample: dirtySample,
        migrationCapture: migrationCapture, migrationStorage: migrationStorage,
        migrationPlan: migrationPlan)
    }
  }

  /// Lane-visible migration shape ownership for the hot-plug implementation.
  /// This is deliberately separate from the public preflight in `addCpu`:
  /// the serialized addition checks it again so an addition cannot cross the
  /// exact lane point at which migration freezes the admitted population.
  fileprivate var migrationShapeIsFrozen: Bool {
    attached.withLock { $0.migrationDirtyTracking }
  }

  /// Add a processor to the running machine (§24.4 CPU hot-plug, VM-063):
  /// the next of those it can have and does not have yet. The guest is told
  /// and brings it online when it chooses to. Called from a thread that
  /// runs none of the machine's vCPUs. False when no machine is running,
  /// it has every processor it can have, a live-migration attempt owns the
  /// admitted machine shape, or the vCPU could not be made. Migration freezes
  /// the present population because that population is part of the admitted
  /// transfer; cancellation releases the freeze only with the dirty-log owner.
  @discardableResult public func addCpu() -> Bool {
    let held = attached.withLock { ($0.addCpu, $0.migrationDirtyTracking) }
    guard let add = held.0, !held.1 else { return false }
    return add()
  }

  /// Ask the guest to announce itself on its virtio network, normally after
  /// the host moved its link or completed a migration. This raises the
  /// virtio announcement status bit and sends its configuration-change
  /// interrupt; the guest's acknowledgement clears the bit. False when the
  /// machine has no running network, its driver did not negotiate the
  /// feature or interrupt injection failed. Called from a thread that runs
  /// none of the machine's vCPUs.
  @discardableResult public func requestNetworkAnnouncement() -> Bool {
    guard let announce = attached.withLock({ $0.announceNetwork }) else { return false }
    return announce()
  }

  /// Change the size the machine's virtio console publishes (§24.3). The
  /// device configuration changes on the machine lane before its
  /// configuration-change interrupt is raised for a ready driver. False
  /// means no machine is running or interrupt injection failed; in the
  /// second case the size has still changed. The dimensions are device
  /// configuration values and are not otherwise interpreted here. Called
  /// from a thread that runs none of the machine's vCPUs.
  @discardableResult public func resizeConsole(columns: UInt16, rows: UInt16) -> Bool {
    guard let resize = attached.withLock({ $0.resizeConsole }) else { return false }
    return resize(columns, rows)
  }

  /// Ask the guest to give up `bytes` of its memory, a multiple of 4096
  /// less than the machine's RAM (§24.2 ballooning): its balloon driver
  /// takes pages out of use until that many are the host's, or returns
  /// pages when the amount is lowered. The guest decides how fast and
  /// how far it follows; `memory` says where it stands. False when no
  /// machine is running or the amount is not one the machine has.
  @discardableResult public func setBalloon(bytes: UInt64) -> Bool {
    let held = attached.withLock { ($0.lane, $0.balloon, $0.ram) }
    guard let lane = held.0, let balloon = held.1, let ram = held.2, bytes % 4096 == 0,
      bytes < ram.aperture.size
    else { return false }
    return lane.serialized { balloon.device?.setTargetPages(UInt32(bytes >> 12)) ?? false }
  }

  /// Begin exclusive migration ownership of this running machine's destructive
  /// dirty log and present-CPU shape. The control plane calls this before it
  /// admits a migration shape; while the ownership exists `addCpu` is refused
  /// because hot-plug would make the running machine differ from that admitted
  /// shape. `endMigrationDirtyTracking` releases it for an attempt that ends
  /// before terminal capture. Successful migration never releases it because
  /// the captured source machine is fenced forever. False means no machine is
  /// running, migration already owns the log/shape or a mutually exclusive
  /// memory operation is active.
  @discardableResult public func beginMigrationDirtyTracking(epoch: UInt64) -> Bool {
    guard epoch != 0, epoch != .max,
      let lane = attached.withLock({ $0.lane })
    else { return false }
    // Taking the machine lane first quiesces any hot-plug already serialized
    // on it. Only then is present-CPU population stable enough to freeze as
    // the shape a migration admission plan will name.
    return lane.serialized {
      attached.withLock { state in
        guard state.ram != nil, !state.migrationDirtyTracking,
          !state.migrationPrecopyActive, !state.migrationStorageActive,
          !state.migrationTerminalCapture, !state.snapshotActive
        else { return false }
        state.migrationDirtyTracking = true
        state.migrationEpoch = epoch
        return true
      }
    }
  }

  /// The exact machine plan migration admission may offer for the running
  /// machine. Nil means the machine is not running or its composer did not
  /// supply `migrationCreationConfiguration`. The plan's present CPU count is
  /// read on the machine lane; callers that begin migration dirty tracking
  /// before admission therefore observe a population hot-plug can no longer
  /// change. The opaque creation bytes are evidence supplied by the embedder,
  /// not interpreted here.
  public func migrationMachinePlan() -> MigrationMachinePlan? {
    // The closure is read under the attachment lock but run outside it:
    // it takes the machine lane for the population it names, and the lane
    // is always entered before the attachment lock, never the reverse.
    let plan = attached.withLock { state in
      state.migrationDirtyTracking ? state.migrationPlan : nil
    }
    return plan?()
  }

  /// Begin one migration attempt's machine-shape ownership and return its
  /// source admission offer in the same operation. This is the ordering the
  /// migration contract requires: the present-CPU population is frozen before
  /// the offer names it, so a concurrent hot-plug cannot make the running
  /// machine diverge from admitted evidence. If no exact plan or valid offer
  /// can be made the ownership is released again because no attempt exists.
  /// A nonnil result is an undecided admission; the caller carries its offer
  /// bytes on the authenticated host control channel and must end dirty
  /// tracking if the attempt is abandoned before terminal migration success.
  public func beginMigrationAdmission(epoch: UInt64) -> MigrationSourceAdmission? {
    guard beginMigrationDirtyTracking(epoch: epoch) else { return nil }
    guard let plan = migrationMachinePlan(),
      let offer = MigrationMachineOffer(epoch: epoch, plan: plan)
    else {
      _ = endMigrationDirtyTracking()
      return nil
    }
    return MigrationSourceAdmission(offer: offer)
  }

  /// A convergence controller for this running machine's exact memory shape.
  /// Nil when no machine is running or the shape cannot be represented. The
  /// caller keeps the controller across retries: it is the cumulative dirty
  /// generation owner, not a per-attempt temporary.
  public func migrationPrecopyController(
    policy: MigrationPrecopyPolicy
  ) -> MigrationPrecopyController? {
    guard let ram = attached.withLock({ $0.ram }) else { return nil }
    return MigrationPrecopyController(pageCount: ram.aperture.size >> 12, policy: policy)
  }

  /// Whether one source connection is exactly the admitted epoch and typed
  /// machine shape while migration ownership is held. The opaque creation
  /// configuration is not in the data-plane transfer; admission and keying
  /// carry that identity separately. This check is the machine adapter's
  /// final typed-shape boundary before destructive dirty evidence is consumed.
  private func migrationConnectionHasAdmittedShape(
    _ connection: MigrationNetworkSourceConnection
  ) -> Bool {
    // The plan closure is read under the attachment lock but run outside
    // it: it enters the machine lane, which is always taken before the
    // attachment lock, never the reverse.
    let held = attached.withLock { state
      -> (epoch: UInt64, makePlan: () -> MigrationMachinePlan?)?
    in
      guard state.migrationDirtyTracking, let epoch = state.migrationEpoch,
        let makePlan = state.migrationPlan
      else { return nil }
      return (epoch, makePlan)
    }
    guard let held, let plan = held.makePlan() else { return false }
    let epoch = held.epoch
    return connection.inspectEndpoint {
      let transfer = $0.endpoint.session.transfer
      return transfer.epoch == epoch
        && transfer.memoryBytes == plan.memoryBytes
        && transfer.pageShift == plan.pageShift
        && transfer.cpuCount == plan.presentCpus
        && transfer.requiredDevices == plan.requiredDevices
    }
  }

  /// Drive live memory precopy over an already admitted confidential network
  /// connection. This machine adapter supplies the exact destructive
  /// hypervisor dirty-log sampler and one-page guest-memory reader. Before
  /// the first initial-image attempt it consumes and discards one backend
  /// generation solely to activate/align logging; copying every page makes
  /// that generation redundant, while every later write remains cumulative.
  /// The method never stops vCPUs, drains devices, migrates storage or commits
  /// ownership: its success is only permission to enter terminal stop-and-copy
  /// with the controller outcome's dirty pages. Call from a thread that runs
  /// none of the machine's vCPUs; memory reads and dirty-log ioctls are safe
  /// concurrently with guest execution. Nil means no machine is running or
  /// the controller belongs to another memory shape, or migration admission
  /// has not begun dirty-log/shape ownership.
  public func driveMigrationPrecopy(
    over connection: MigrationNetworkSourceConnection,
    controller: inout MigrationPrecopyController,
    cancellation: @escaping () -> Bool = { false }
  ) -> Result<MigrationPrecopyOutcome, MigrationPrecopyFailure>? {
    guard migrationConnectionHasAdmittedShape(connection) else { return nil }
    let held = attached.withLock { state -> (GuestRam?, DirtySample?, Bool) in
      guard state.migrationDirtyTracking,
        !state.migrationPrecopyActive, !state.migrationStorageActive,
        !state.migrationTerminalCapture, !state.snapshotActive
      else { return (nil, nil, false) }
      state.migrationPrecopyActive = true
      return (state.ram, state.dirtySample, true)
    }
    guard held.2 else { return nil }
    defer {
      attached.withLock { $0.migrationPrecopyActive = false }
    }
    guard let ram = held.0, let dirtySample = held.1 else { return nil }
    let pageCount = ram.aperture.size >> 12
    guard controller.cumulative.pageCount == pageCount,
      var discarded = MigrationDirtyBitmap(pageCount: pageCount)
    else { return nil }
    // Dirty logging is a single destructive backend stream. Migration
    // admission has already owned it, so snapshots cannot consume it too:
    // either consumer would clear pages the other still needs.
    return connection.drivePrecopy(
      controller: &controller,
      sampleDirty: { merge in dirtySample(merge) },
      read: { page in ram.image(offset: page << 12, count: 4096) },
      cancellation: cancellation,
      beforeInitialCopy: {
        // Even a failed destructive sample may already have consumed chunks.
        // Conservatively invalidate older incremental chains before starting;
        // the next successful full snapshot becomes the new baseline because
        // it contains every byte of memory anyway.
        attached.withLock { $0.migrationDirtyLogConsumed = true }
        return dirtySample { firstPage, words in
          discarded.merge(firstPage: firstPage, words: words)
        }
      })
  }

  /// Run terminal stop-and-copy for an admitted live migration. The machine
  /// is held with every vCPU out of the guest and settled while the final
  /// destructive dirty-log generation, VMM-written pages, stopped vCPU
  /// records and required device records are emitted through `connection`.
  /// `controller` must be the cumulative dirty-generation owner used for
  /// precopy. This method merges the final generation sampled after the stop
  /// directly into it and never discards or reinterprets earlier evidence,
  /// even when a later backend sample or emission fails. A successful capture
  /// is terminal for this source machine: its guest never runs again, which
  /// is the local fencing evidence a later commit passes as `sourceFenced`.
  /// A failed or cancelled capture resumes the guest with migration positions
  /// still exact, so the attempt
  /// may be retried or aborted by the control plane. False means no machine
  /// is running, migration admission has not begun dirty-log/shape ownership,
  /// another memory/storage operation is active, a terminal capture already
  /// completed, the bitmap is foreign to the machine shape, machine stop or
  /// backend evidence failed,
  /// or the transfer did not finish. After true, `emitMigrationStorage` is
  /// the machine adapter for the explicit backing-object stream; commit,
  /// abort and durability policy remain control-plane operations around both.
  @discardableResult public func stopAndCaptureMigration(
    over connection: MigrationNetworkSourceConnection,
    controller: inout MigrationPrecopyController,
    destinationMemoryDurable: Bool,
    cancellation: @escaping () -> Bool = { false }
  ) -> Bool {
    guard migrationConnectionHasAdmittedShape(connection) else { return false }
    let held = attached.withLock { state -> (MigrationCapture?, Bool) in
      guard state.migrationDirtyTracking,
        !state.migrationPrecopyActive, !state.migrationStorageActive,
        !state.migrationTerminalCapture, !state.snapshotActive
      else { return (nil, false) }
      state.migrationPrecopyActive = true
      return (state.migrationCapture, true)
    }
    guard held.1 else { return false }
    defer {
      attached.withLock { $0.migrationPrecopyActive = false }
    }
    guard let capture = held.0 else { return false }
    // Once terminal sampling may have consumed either the hypervisor log or
    // the device-write bitmap, earlier incremental snapshots are no longer a
    // complete dirty chain. A successful full snapshot re-establishes one.
    attached.withLock { $0.migrationDirtyLogConsumed = true }
    let result = capture(connection, &controller, destinationMemoryDurable, cancellation)
    if result {
      attached.withLock { $0.migrationTerminalCapture = true }
    }
    return result
  }

  /// The exact non-RAM backing objects of this running machine in canonical
  /// migration-plan order. Writable disk images and virtio-pmem backing are
  /// machine storage; read-only disks are machine-creation inputs and are
  /// intentionally absent. Nil means no machine is running. The returned plan
  /// is evidence for admission and endpoint construction, not proof that any
  /// byte has moved.
  public func migrationStoragePlan() -> MigrationStoragePlan? {
    attached.withLock { $0.migrationStorage?.plan }
  }

  /// Emit the machine's explicit storage stream after a successful terminal
  /// stop-and-capture and before commit. The endpoint itself enforces the
  /// captured checkpoint and its exact admitted plan; this adapter supplies
  /// only the Linux backing object's sparse extents and bounded reads.
  /// Emission uses connection-owned output backpressure, so true means every
  /// data, zero, object-finish and stream-finish frame was accepted by the
  /// connection. False is definite non-completion with migration positions
  /// unchanged except for frames already accepted exactly once; retry or
  /// reconnection resumes from those positions. Cancellation is terminal to
  /// the endpoint's storage source, matching the memory transfer's rule.
  @discardableResult public func emitMigrationStorage(
    over connection: MigrationNetworkSourceConnection,
    cancellation: @escaping () -> Bool = { false }
  ) -> Bool {
    let held = attached.withLock { state -> (HostMigrationStorageSet?, Bool) in
      guard state.migrationTerminalCapture,
        !state.migrationPrecopyActive, !state.migrationStorageActive
      else {
        return (nil, false)
      }
      state.migrationStorageActive = true
      return (state.migrationStorage, true)
    }
    guard held.1, let storage = held.0 else { return false }
    defer {
      attached.withLock { $0.migrationStorageActive = false }
    }
    return connection.emitStorageBlocking(
      extents: { object in storage.extents(for: object) },
      read: { object, offset, count in storage.read(object: object, offset: offset, count: count) },
      cancellation: cancellation)
  }

  /// Compose a destination network connection with this machine's exact
  /// backing-object set. Memory and stopped-state installation remain inputs
  /// because they belong to the not-yet-run destination machine access being
  /// composed by the caller; storage dispatch, exact object identity and the
  /// wire's bounded write/zero operations are supplied here rather than
  /// exposing the backing descriptors for embedders to reimplement.
  public func makeMigrationDestinationConnection(
    endpoint: MigrationConfidentialDestinationEndpoint,
    stream: MigrationNetworkStream,
    writeMemory: @escaping @Sendable (UInt64, [UInt8]) -> Bool,
    applyState: @escaping @Sendable (MigrationStateFrameContent) -> Bool,
    outputCapacity: Int = migrationNetworkDefaultOutputCapacity
  ) -> MigrationNetworkDestinationConnection? {
    guard let storage = attached.withLock({ $0.migrationStorage }) else { return nil }
    return MigrationNetworkDestinationConnection(
      endpoint: endpoint,
      stream: stream,
      writeMemory: writeMemory,
      applyState: applyState,
      storage: storage,
      outputCapacity: outputCapacity)
  }

  /// Synchronize every non-RAM backing object in canonical plan order on a
  /// migration destination. True is whole-plan durability evidence for all
  /// storage writes already accepted before this call; false means another
  /// local backing operation is active, no machine is running, or some object's
  /// host durability operation failed. The control plane still decides when
  /// that evidence participates in commit; this method does not inspect or
  /// advance migration stream positions.
  @discardableResult public func synchronizeMigrationStorage() -> Bool {
    let held = attached.withLock { state -> (HostMigrationStorageSet?, Bool) in
      guard !state.migrationStorageActive, !state.migrationPrecopyActive else {
        return (nil, false)
      }
      state.migrationStorageActive = true
      return (state.migrationStorage, true)
    }
    guard held.1, let storage = held.0 else { return false }
    defer {
      attached.withLock { $0.migrationStorageActive = false }
    }
    return storage.synchronize()
  }

  /// End dirty-log ownership for a migration attempt the control plane has
  /// aborted. This does not undo destination state and must be called only
  /// after the attempt can no longer be retried or committed. Until then every
  /// snapshot is refused, because snapshot dirty sampling would destructively
  /// clear writes the migration generation still needs. Ending ownership marks
  /// pre-existing incremental snapshot chains invalid; a later successful full
  /// snapshot is the new baseline. False means no migration attempt owns the
  /// log or a migration operation is still in progress.
  @discardableResult public func endMigrationDirtyTracking() -> Bool {
    attached.withLock { state in
      guard state.migrationDirtyTracking,
        !state.migrationPrecopyActive, !state.migrationStorageActive
      else { return false }
      state.migrationDirtyTracking = false
      state.migrationEpoch = nil
      state.migrationDirtyLogConsumed = true
      return true
    }
  }

  /// Where the machine's memory stands; nil when no machine is running.
  public var memory: HostMachineMemory? {
    let held = attached.withLock { ($0.lane, $0.balloon, $0.ram) }
    guard let lane = held.0, let balloon = held.1, let ram = held.2 else { return nil }
    let (target, actual, released) = lane.serialized {
      (
        UInt64(balloon.device?.targetPages ?? 0) << 12,
        UInt64(balloon.device?.actualPages ?? 0) << 12, balloon.releasedBytes
      )
    }
    return HostMachineMemory(
      balloonTargetBytes: target, balloonBytes: actual, releasedBytes: released,
      residentBytes: ram.residentBytes())
  }

  /// Take snapshot `identifier` of the running machine into `volume`
  /// (§24.4): the machine is held stopped while its memory, vCPUs and
  /// devices are written, and runs on afterwards. Called from a thread
  /// that runs none of its vCPUs, one snapshot at a time. `.machine` when
  /// no machine is running or it could not be stopped.
  ///
  /// With `parent`, the snapshot is incremental: only the pages written
  /// since snapshot `parent` are stored over a clone of it. `parent` must
  /// be the last snapshot this control took of this machine, in the same
  /// volume (`.mismatch` otherwise): that is the one the machine's dirty
  /// state is relative to. With `stopping`, a machine whose snapshot was
  /// taken ends there as stopped, so that the snapshot is its last state.
  /// What each disk the guest can write holds at that instant is part of
  /// the snapshot.
  ///
  /// Migration precopy and snapshots share the hypervisor's destructive dirty
  /// log, so one never runs inside the other. While a migration attempt owns
  /// that log every snapshot answers `.mismatch`: even a full snapshot would
  /// clear writes the migration generation still needs. After the control
  /// plane aborts the attempt with `endMigrationDirtyTracking`, an incremental
  /// chain from before it is invalid and answers `.mismatch`; the next
  /// successful full snapshot becomes the new baseline because it contains
  /// every byte of memory anyway.
  ///
  /// `cancellation` is consulted at bounded memory, state and file boundaries
  /// until the manifest rename commits the snapshot. It may be the answer of
  /// a thread-safe cancellation token owned by the caller. `.cancelled` means
  /// the machine runs on with no snapshot published; once the atomic commit
  /// has happened the answer is the committed snapshot.
  public func snapshot(
    identifier: UInt64, parent: UInt64 = 0, stopping: Bool = false,
    to volume: any TvmmSnapshotVolume, cancellation: () -> Bool = { false }
  ) -> Result<TvmmSnapshotManifest, TvmmSnapshotError> {
    let held = attached.withLock { state -> (Snapshot?, Int) in
      guard !state.migrationPrecopyActive, !state.snapshotActive else { return (nil, 1) }
      guard !state.migrationDirtyTracking,
        !(parent != 0 && state.migrationDirtyLogConsumed)
      else { return (nil, 2) }
      state.snapshotActive = true
      return (state.snapshot, 0)
    }
    defer {
      if held.1 == 0 { attached.withLock { $0.snapshotActive = false } }
    }
    guard held.1 != 1 else { return .failure(.machine) }
    guard held.1 != 2 else { return .failure(.mismatch) }
    guard let take = held.0 else { return .failure(.machine) }
    let taken = take(identifier, parent, stopping, volume, cancellation)
    if parent == 0, case .success = taken {
      attached.withLock { $0.migrationDirtyLogConsumed = false }
    }
    return taken
  }
  func detach() { attached.withLock { $0 = Attached() } }

  /// `count` bytes of guest memory at `guestAddress`; nil when the machine
  /// is not running or the range is not all RAM.
  public func read(guestAddress: UInt64, count: Int) -> [UInt8]? {
    attached.withLock { state in
      guard let ram = state.ram, count > 0, ram.pointer(guestAddress, UInt64(count)) != nil
      else { return nil }
      return ram.read(guestAddress, count: count)
    }
  }

  /// End the machine: `HostMachine.run` returns `.stopped` unless something
  /// ended it first. False when no machine is running.
  @discardableResult public func stop() -> Bool {
    attached.withLock { state in
      guard let machine = state.machine else { return false }
      machine.stop()
      return true
    }
  }
}

/// A machine's memory as the host sees it (§24.2).
public struct HostMachineMemory: Sendable, Equatable {
  /// What the guest was asked to give up, and what its driver says it has.
  public var balloonTargetBytes: UInt64
  public var balloonBytes: UInt64
  /// Everything the guest gave back since the machine started, through
  /// the balloon and by reporting free pages; memory given back twice
  /// counts twice.
  public var releasedBytes: UInt64
  /// How much of the guest's RAM the host holds storage for.
  public var residentBytes: UInt64
}

/// Strong runtime owner for a media device while `HostMachine.run` is on
/// the stack. Device-held continuation closures capture this box weakly,
/// preventing the device/service boundary from becoming a reference cycle.
private final class SoundRuntime {
  var device: VirtioSound?
}
private final class DisplayRuntime {
  var device: VirtioGPU?
}

/// What the machine's builder gives the boot-image installer.
struct HostMachineParts {
  let ram: GuestRam
  /// Where the machine's functions have their 64-bit BARs, when it has a
  /// device with one (a folder's DAX window, VM-060).
  let pciWindow: GuestAperture?
  let topology: MachineCpuTopology
  let power: TvmmX64PowerControl
  /// Installation access for a live-migration destination. The devices and
  /// RAM exist before the installer runs, but no vCPU does; the target
  /// therefore accepts memory and device state immediately and retains CPU
  /// records until machine startup validates and installs them. Nil means
  /// the machine's migration backing view could not be constructed; ordinary
  /// boot does not depend on that view, while migration installation is
  /// impossible rather than merely degraded.
  let migrationTarget: MigrationDestinationMachine?
}

/// How the machine starts after its installer returns.
enum HostMachineStart {
  /// An ordinary boot-image entry convention.
  case boot(HostMachineEntry)
  /// The installer accepted a complete live-migration machine image through
  /// `HostMachineParts.migrationTarget` and observed its authenticated
  /// ownership commit, normally by `waitForMachineStart`; vCPU state is
  /// already in that target and is installed by the machine itself before
  /// any vCPU runs.
  case migrated
}

/// How the first vCPU enters the guest.
struct HostMachineEntry {
  var entry: UInt64
  var state: TarwinBootEntryState
  var system: TvmmX64SystemState?
  /// Integer registers the entry convention sets besides `state`.
  var registers: [(index: Int, value: UInt64)] = []
  /// What the boot loader of this boot measures into the machine's TPM
  /// before the guest runs (section 6.4 rule 1), in order.
  var measurements: [TvmmBootMeasurement] = []
}

enum HostMachine {
  /// The machine's devices have the last 512 MiB below 4 GiB: the PCI
  /// configuration segment and the device registers, and above them the
  /// processors' interrupt controllers. RAM that would reach the window
  /// continues above it, at 4 GiB (VM-055).
  static var deviceWindow: GuestAperture { .init(base: 0xe000_0000, length: 0x2000_0000) }
  /// As much RAM as a machine may have: with the window, 1 TiB of guest
  /// addresses, which every processor with nested paging can translate.
  static let memoryLimit: UInt64 = (1 << 40) - deviceWindow.length - pciWindow.length
  /// The last 32 GiB of those addresses are where the functions' 64-bit
  /// BARs are placed: the folders' DAX windows (VM-060).
  static var pciWindow: GuestAperture { .init(base: (1 << 40) - (32 << 30), length: 32 << 30) }
  /// The 64-bit BAR a window of `bytes` is in.
  static func windowBar(_ bytes: UInt64) -> UInt64 {
    var size: UInt64 = 4096
    while size < bytes { size *= 2 }
    return size
  }
  /// Where a machine with `bytes` of RAM has it.
  static func ramAperture(bytes: UInt64) -> GuestAperture? {
    guard bytes > deviceWindow.base else { return GuestAperture(base: 0, length: bytes) }
    return GuestAperture(base: 0, length: bytes + deviceWindow.length, gap: deviceWindow)
  }
  static var ecam: GuestAperture { .init(base: 0xe000_0000, length: 1 << 20) }
  static var pciMemory: GuestAperture { .init(base: 0xe010_0000, length: 0x0ff0_0000) }
  static let queueSize: UInt16 = 256
  /// The clock has slot 0; the console slot 1. Disks, then folders, then
  /// input devices take slots 2…26; slot 27 is persistent memory's whether
  /// one is present or not, and the socket device, the balloon, the entropy
  /// device and the network device have the last four.
  static let clockSlot = 0
  /// The directly addressed persistent memory starts above every other
  /// machine aperture, at 1 TiB; slot 27 is its flush device's.
  static let persistentMemoryBase: UInt64 = 1 << 40
  static let persistentMemorySlot = VirtioPmem.fixedPCISlot
  static let socketSlot = 28
  static let balloonSlot = 29
  static let entropySlot = 30
  static let networkSlot = 31
  /// The most one request for entropy is given; a guest that wants more
  /// asks again.
  static let entropyQuota: UInt64 = 4096

  /// Build the machine, have `install` either put a boot image in its memory
  /// or accept a complete migration destination image, and run it on the
  /// calling thread until the machine ends.
  static func run<Gate: TvmmHostGate>(
    _ configuration: HostMachineConfiguration, gate: Gate,
    install: (HostMachineParts) -> Result<HostMachineStart, LinuxGuestError>
  ) -> Result<TvmmMachineEnd, LinuxGuestError> {
    // RAM starts at zero and passes over the device window. Every vCPU has
    // an xAPIC identifier, which bounds their number.
    guard configuration.memoryBytes % 4096 == 0, configuration.memoryBytes >= 64 << 20,
      configuration.memoryBytes <= memoryLimit,
      let ramAperture = ramAperture(bytes: configuration.memoryBytes)
    else {
      return .failure(.configuration("memory must be 64 MiB to \(memoryLimit >> 20) MiB"))
    }
    guard configuration.cpus >= 1, configuration.cpus <= 254 else {
      return .failure(.configuration("1 to 254 vCPUs"))
    }
    guard configuration.tpmPlatformAuthorization.count <= 64 else {
      return .failure(.configuration("TPM platform authorization is at most 64 bytes"))
    }
    let kinds = configuration.input?.devices ?? []
    guard Set(kinds).count == kinds.count else {
      return .failure(.configuration("an input device of each kind at most"))
    }
    if let sound = configuration.sound {
      guard sound.outputStreams >= 0, sound.inputStreams >= 0,
        sound.outputStreams <= VirtioSound.streamLimit,
        sound.inputStreams <= VirtioSound.streamLimit
      else {
        return .failure(.configuration("sound has 1 to 64 streams with a bounded PCM buffer"))
      }
      let streams = sound.outputStreams + sound.inputStreams
      guard (1...VirtioSound.streamLimit).contains(streams),
        sound.streamBufferBytes >= 2, sound.streamBufferBytes <= DeviceIoLimit.bytes
      else {
        return .failure(.configuration("sound has 1 to 64 streams with a bounded PCM buffer"))
      }
    }
    if let display = configuration.display {
      guard (1...16).contains(display.scanouts.count), (1...8192).contains(display.imageLimit),
        display.memoryBytes != 0,
        display.scanouts.allSatisfy({
          $0.surface != 0 && $0.width != 0 && $0.height != 0 && $0.width <= 16384
            && $0.height <= 16384
        }),
        Set(display.scanouts.map(\.surface)).count == display.scanouts.count
      else {
        return .failure(.configuration("display scanouts are unique granted surfaces"))
      }
    }
    // Slot 27 stays persistent memory's even in a machine without one, so
    // that bit of a snapshot shape's required devices never names an ordinary
    // dynamic device (VM-069).
    let mediaCount = (configuration.sound == nil ? 0 : 1) + (configuration.display == nil ? 0 : 1)
    let lastDynamicSlot = persistentMemorySlot
    guard
      configuration.disks.count + configuration.folders.count + kinds.count + mediaCount
        <= lastDynamicSlot - 2
    else {
      return .failure(
        .configuration("at most \(lastDynamicSlot - 2) disks, folders, input and media devices"))
    }
    if let backing = configuration.persistentMemory {
      // The direct aperture begins at 1 TiB and, with the machine's
      // 48-bit guest physical addresses, may be as large as 1 TiB.
      guard backing.bytes != 0, backing.bytes % 4096 == 0, backing.bytes <= 1 << 40
      else {
        return .failure(.configuration("persistent memory is 4 KiB-aligned and at most 1 TiB"))
      }
    }
    for (index, folder) in configuration.folders.enumerated() {
      // A tag is how the guest names the folder: one device has it.
      guard !folder.tag.isEmpty, folder.tag.utf8.count <= 36, !folder.tag.utf8.contains(0),
        !configuration.folders[..<index].contains(where: { $0.tag == folder.tag })
      else {
        return .failure(.configuration("a folder's tag is 1 to 36 bytes and no other folder's"))
      }
      guard folder.windowBytes % (2 << 20) == 0, folder.windowBytes <= pciWindow.length else {
        return .failure(.configuration("a folder's window is a multiple of 2 MiB"))
      }
    }
    // Every window's BAR has a place in the 64-bit PCI window, whatever
    // order the guest places them in.
    let windowed = gate.showsFiles && configuration.folders.contains { $0.windowBytes != 0 }
    if windowed {
      let bars = configuration.folders.reduce(UInt64(0)) {
        $0 + ($1.windowBytes == 0 ? 0 : windowBar($1.windowBytes))
      }
      guard bars <= pciWindow.length else {
        return .failure(
          .configuration("the folders' windows are at most \(pciWindow.length >> 30) GiB together"))
      }
    }
    if let sockets = configuration.sockets {
      guard sockets.guestCid >= 3, sockets.guestCid < 0xffff_ffff else {
        return .failure(.configuration("the guest's socket address is 3 or above"))
      }
    }
    // The guest has at most the host's processors and of their features
    // those the configuration selects (§24.2, VM-052). Each vCPU is a core
    // of one socket, as the host's processors are taken to be.
    let count = configuration.cpus
    let limit = configuration.maximumCpus ?? count
    let hostCount = gate.hostCpuCount
    let hostFeatures = TvmmX64Features(rawValue: gate.hostCpuFeatures)
    guard count >= 1, limit >= count, limit <= hostCount,
      limit <= Int(TvmmX64Events.ioApicIdentifier)
    else {
      return .failure(.configuration("this host has \(hostCount) processors for vCPUs"))
    }
    let features = configuration.cpuFeatures ?? hostFeatures
    guard TvmmX64Features(word: features.rawValue) != nil else {
      return .failure(.configuration("a processor feature without the one it needs"))
    }
    guard hostFeatures.contains(features) else {
      return .failure(.configuration("a processor feature this host does not have"))
    }
    guard
      let geometry = MachineCpuGeometry(sockets: 1, coresPerSocket: limit, threadsPerCore: 1),
      let hostGeometry = MachineCpuGeometry(
        sockets: 1, coresPerSocket: hostCount, threadsPerCore: 1),
      let topology = MachineCpuTopology(
        architecture: .x64, hostCount: hostCount, hostGeometry: hostGeometry,
        hostCommonFeatures: hostFeatures.rawValue, geometry: geometry, bootCount: count,
        selectedFeatures: features.rawValue),
      let power = TvmmX64PowerControl(sleepControlPort: 0x600, resetPort: 0x604),
      let bridge = VirtioPCIBridge(aperture: pciMemory, window: windowed ? pciWindow : nil)
    else { return .failure(.host) }

    let hypervisor = TvmmNativeHypervisor(gate: gate)
    let machineHandle: UInt64
    switch hypervisor.createMachine(
      TvmmMachineConfiguration(
        architecture: .x64, addressBits: 48, cpuFeatures: features.rawValue, nested: false,
        confidential: false))
    {
    case .failure(let error): return .failure(.hypervisor(error))
    case .success(let handle): machineHandle = handle
    }
    var handles = [machineHandle]
    defer { for handle in handles.reversed() { gate.close(handle: handle) } }

    // One memory object, each part of RAM mapped from where the part
    // before it ends.
    guard let memoryHandle = gate.createMemory(length: ramAperture.size),
      let bytes = gate.bytes(ofMemory: memoryHandle)
    else { return .failure(.host) }
    handles.append(memoryHandle)
    var mapped: UInt64 = 0
    for part in ramAperture.extents {
      if case .failure(let error) = hypervisor.map(
        machine: machineHandle, memory: memoryHandle, offset: mapped, length: part.length,
        guestAddress: part.base, permissions: [.read, .write, .execute])
      {
        return .failure(.hypervisor(error))
      }
      mapped += part.length
    }
    let ram = GuestRam(aperture: ramAperture, base: bytes.baseAddress!) { offset, length in
      gate.discard(memory: memoryHandle, offset: offset, length: length)
    }

    let lane = Lane()
    func deliver(slot: Int) -> (UInt64, UInt32) -> Bool {
      { message, data in
        let interrupt = TvmmInterrupt.message(
          first: message, second: UInt64(data), third: UInt64(slot) << 3)
        if case .success = hypervisor.inject(machine: machineHandle, interrupt) { return true }
        return false
      }
    }

    // Devices. Every machine has the precise-time clock (§24.3 "PTP
    // clock"): UTC and monotonic physical time, each with host-generated
    // alarms. Where the host's clocksource is the machine's invariant x86
    // counter, KVM can sample physical time and the host counter at one
    // instant, and tvmm translates that counter into the first vCPU's.
    // Both clocks then offer the cross-timestamp virtio permits; monotonic
    // readings are the same machine clock the pair carries, so a guest can
    // compare them without a hidden epoch change. A realtime field read at
    // the same instant is part of the same KVM sample when KVM has one.
    // The machine's monotonic clock is needed even when the host cannot
    // pair it with a counter: snapshot restore puts an origin in KVM's clock.
    let machineClock: (() -> TvmmHostTimeSample?)? =
      gate.machineClockSample(machine: machineHandle) == nil
      ? nil
      : { gate.machineClockSample(machine: machineHandle) }
    let counterClock: (() -> TvmmHostClockSample?)? =
      gate.offersCounterClockSamples ? { gate.counterClockSample(machine: machineHandle) } : nil
    guard
      let utc = VirtioRTCClock(
        kind: .utc, alarm: true,
        crossCounters: counterClock == nil ? [] : [.x86Tsc]),
      let monotonic = VirtioRTCClock(
        kind: .monotonic, alarm: true,
        crossCounters: counterClock == nil ? [] : [.x86Tsc])
    else { return .failure(.host) }
    let clock = PrecisionClock(
      memory: ram, lane: lane, deliver: deliver(slot: clockSlot),
      machineClock: machineClock, counterClock: counterClock)
    guard
      let clockDevice = VirtioRTC(
        queueSize: queueSize, vectors: 3, clocks: [utc, monotonic], host: clock),
      bridge.install(clockDevice.function, slot: clockSlot)
    else { return .failure(.host) }
    clock.device = clockDevice
    defer { lane.serialized { clock.device = nil } }
    defer { clock.stopAlarms() }

    let console = ConsolePort(
      memory: ram, lane: lane, output: configuration.consoleOutput, deliver: deliver(slot: 1))
    guard
      let consoleDevice = VirtioConsole(
        queueSize: queueSize, vectors: 3, host: console,
        columns: configuration.consoleColumns, rows: configuration.consoleRows),
      bridge.install(consoleDevice.function, slot: 1)
    else { return .failure(.host) }
    console.device = consoleDevice
    defer { console.stop() }
    var disks: [DiskImage] = []
    defer { for disk in disks { disk.device = nil } }
    for (index, path) in configuration.disks.enumerated() {
      let slot = 2 + index
      guard
        let disk = DiskImage(path: path, memory: ram, lane: lane, deliver: deliver(slot: slot))
      else { return .failure(.disk(path)) }
      // A request queue for each processor the guest has (§24.3
      // "Multi-queue", VM-051), each with its own interrupt.
      let queues = min(count, VirtioBlock.queueLimit)
      guard
        let device = VirtioBlock(
          queueSize: queueSize, queues: queues, vectors: UInt16(queues + 1),
          backing: disk.features, host: disk),
        bridge.install(device.function, slot: slot)
      else { return .failure(.host) }
      disk.device = device
      disks.append(disk)
    }

    // The folders the guest was granted (§24.3 virtio-fs, VM-058), each
    // served from this process by the folder service.
    var folders: [FolderPort] = []
    defer { for folder in folders { folder.stop() } }
    for (index, folder) in configuration.folders.enumerated() {
      let slot = 2 + disks.count + index
      // The DAX window (VM-060): a memory object of the window's length
      // that shows the files the guest maps, mapped in the guest where
      // the guest places the window's BAR. A host whose memory objects
      // cannot show files has the device without a window.
      var window: FolderWindow?
      let windowBytes = gate.showsFiles ? folder.windowBytes : 0
      if windowBytes != 0 {
        guard let object = gate.createMemory(length: windowBytes) else { return .failure(.host) }
        handles.append(object)
        var at: UInt64?
        window = FolderWindow(
          length: windowBytes,
          show: { descriptor, fileOffset, writable, offset, length in
            guard let descriptor else {
              return gate.showNothing(inMemory: object, offset: offset, length: length)
            }
            return gate.show(
              file: descriptor, fileOffset: fileOffset, writable: writable, inMemory: object,
              offset: offset, length: length)
          },
          place: { address in
            if let old = at {
              _ = hypervisor.unmap(machine: machineHandle, guestAddress: old, length: windowBytes)
              at = nil
            }
            // Only inside the bridge's window is the BAR decoded at all.
            guard let address, address >= pciWindow.base,
              windowBytes <= pciWindow.base + pciWindow.length - address,
              case .success = hypervisor.map(
                machine: machineHandle, memory: object, offset: 0, length: windowBytes,
                guestAddress: address, permissions: [.read, .write])
            else { return false }
            at = address
            return true
          })
      }
      guard
        let port = FolderPort(
          folder: folder, memory: ram, lane: lane, window: window, deliver: deliver(slot: slot))
      else { return .failure(.folder(folder.path)) }
      // One request queue: requests complete on the machine's lane, one
      // at a time. The window holds as many ranges as it has 2 MiB pieces,
      // up to what the device keeps.
      guard
        let device = VirtioFS(
          queueSize: queueSize, requestQueues: 1, vectors: 3, tag: Array(folder.tag.utf8),
          host: port, daxWindowSize: windowBytes,
          daxExtentLimit: Int(min(4096, max(256, windowBytes >> 21))), daxWindowBar: true)
      else { return .failure(.configuration("a folder's tag is 1 to 36 bytes of UTF-8")) }
      guard bridge.install(device.function, slot: slot) else { return .failure(.host) }
      port.device = device
      folders.append(port)
    }

    // The guest's input devices (§24.3 virtio-input, VM-062), fed by the
    // machine's input router through its socket.
    var inputs: [InputPort] = []
    var inputRouter: InputRouter?
    defer { inputRouter?.stop() }
    if let input = configuration.input {
      for (index, kind) in kinds.enumerated() {
        let slot = 2 + disks.count + folders.count + index
        guard let port = InputPort(kind: kind, memory: ram, lane: lane, deliver: deliver(slot: slot)),
          let device = VirtioInput(
            queueSize: 64, vectors: 3, description: kind.description, host: port),
          bridge.install(device.function, slot: slot)
        else { return .failure(.host) }
        port.device = device
        inputs.append(port)
      }
      guard let router = InputRouter(path: input.path, lane: lane, ports: inputs) else {
        return .failure(.input)
      }
      inputRouter = router
    }

    // The optional media devices occupy the next dynamic slots. Their
    // services are external grants, but the queue-memory/pinning and PCI
    // interrupt boundary is composed here exactly as for every other device.
    let mediaBase = 2 + disks.count + folders.count + inputs.count
    var soundRuntime: SoundRuntime?
    var soundDevice: VirtioSound?
    var soundService: (any VirtioSoundService)?
    var displayRuntime: DisplayRuntime?
    var displayDevice: VirtioGPU?
    // Keep the strong runtime owners alive for the whole machine run; the
    // devices' continuation closures capture them only weakly.
    defer {
      _ = soundRuntime
      _ = displayRuntime
    }
    defer { soundService?.setSoundReadinessHandler(nil) }
    if let sound = configuration.sound {
      let slot = mediaBase
      let runtime = SoundRuntime()
      let transport = DeviceHost(memory: ram, lane: lane, deliver: deliver(slot: slot))
      let operations = VirtioServiceOperations(
        pinQueue: { transport.pin(queue: $0, layout: $1) },
        resetQueues: { true },
        setBusMaster: { transport.setBusMaster($0) },
        validatePayload: { ram.pointer($0.address, $0.length) != nil },
        readByte: { transport.readByte($0) },
        writeByte: { transport.writeByte($0, $1) },
        scheduleContinuation: { queue in
          lane.later { [weak runtime] in
            guard let device = runtime?.device else { return }
            _ = device.resume(queue: queue)
          }
        },
        injectInterrupt: { transport.inject(message: $0, data: $1) },
        setInterruptLine: { transport.setINTx(asserted: $0) })
      let host = VirtioSoundServiceHost(
        ram: ram.aperture, memory: transport, operations: operations, service: sound.service,
        readiness: { [weak runtime] in
          // Audio readiness is ordinarily signalled from a host service
          // thread. Re-enter the machine lane before touching the device.
          lane.serialized {
            guard let device = runtime?.device else { return }
            for queue in [0, 2, 3] { _ = device.resume(queue: queue) }
          }
        })
      var streams: [PcmStream] = []
      for index in 0..<sound.outputStreams {
        streams.append(
          PcmStream(id: UInt64(index), maxBuffer: sound.streamBufferBytes, input: false))
      }
      for index in 0..<sound.inputStreams {
        streams.append(
          PcmStream(
            id: UInt64(sound.outputStreams + index), maxBuffer: sound.streamBufferBytes,
            input: true))
      }
      guard
        let device = VirtioSound(queueSize: queueSize, vectors: 5, streams: streams, host: host),
        bridge.install(device.function, slot: slot)
      else { return .failure(.host) }
      runtime.device = device
      soundRuntime = runtime
      soundDevice = device
      soundService = sound.service
    }

    if let display = configuration.display {
      let slot = mediaBase + (configuration.sound == nil ? 0 : 1)
      let runtime = DisplayRuntime()
      let transport = DeviceHost(memory: ram, lane: lane, deliver: deliver(slot: slot))
      let operations = VirtioServiceOperations(
        pinQueue: { transport.pin(queue: $0, layout: $1) },
        resetQueues: { true },
        setBusMaster: { transport.setBusMaster($0) },
        validatePayload: { ram.pointer($0.address, $0.length) != nil },
        readByte: { transport.readByte($0) },
        writeByte: { transport.writeByte($0, $1) },
        scheduleContinuation: { queue in
          lane.later { [weak runtime] in
            guard let device = runtime?.device else { return }
            _ = device.resume(queue: queue)
          }
        },
        injectInterrupt: { transport.inject(message: $0, data: $1) },
        setInterruptLine: { transport.setINTx(asserted: $0) })
      let host = VirtioDisplayServiceHost(
        ram: ram.aperture, memory: transport, operations: operations, service: display.service)
      guard
        let device = VirtioGPU(
          queueSize: queueSize, vectors: 3, memoryLimit: display.memoryBytes,
          maxImages: display.imageLimit, outputs: display.scanouts, host: host),
        bridge.install(device.function, slot: slot)
      else { return .failure(.host) }
      runtime.device = device
      displayRuntime = runtime
      displayDevice = device
    }

    // The machine's persistent memory (§24.3 virtio-pmem, VM-068): one
    // memory object whose whole extent is the backing file's shared pages,
    // directly mapped at 1 TiB. The PCI device is only its flush control.
    var persistent: PersistentMemory?
    defer { lane.serialized { persistent?.device = nil } }
    // A flush owns the backing file and its memory object's pages; it is
    // finished before those are torn down.
    defer { persistent?.stopFlushes() }
    if let backing = configuration.persistentMemory {
      let aperture = GuestAperture(base: Self.persistentMemoryBase, length: backing.bytes)
      guard gate.showsFiles,
        let object = gate.createMemory(length: backing.bytes),
        let objectBytes = gate.bytes(ofMemory: object),
        let objectBase = objectBytes.baseAddress
      else { return .failure(.persistentMemory) }
      handles.append(object)
      guard
        let port = PersistentMemory(
          path: backing.path, bytes: backing.bytes, base: objectBase, aperture: aperture,
          memory: ram, lane: lane, deliver: deliver(slot: persistentMemorySlot)),
        gate.show(
          file: port.fileDescriptor, fileOffset: 0, writable: true, inMemory: object,
          offset: 0, length: backing.bytes)
      else { return .failure(.persistentMemory) }
      switch hypervisor.map(
        machine: machineHandle, memory: object, offset: 0, length: backing.bytes,
        guestAddress: aperture.base, permissions: [.read, .write])
      {
      case .failure(let error): return .failure(.hypervisor(error))
      case .success: break
      }
      guard
        let device = VirtioPmem(
          queueSize: queueSize, vectors: 2, pageSize: 4096, host: port),
        bridge.install(device.function, slot: persistentMemorySlot)
      else { return .failure(.host) }
      port.device = device
      persistent = port
    }

    // The guest's sockets with its host (§24.3 virtio-vsock, VM-054): the
    // switch's streams end in the configuration's directory.
    var socketLink: SocketLink?
    defer { socketLink?.stop() }
    if let sockets = configuration.sockets {
      guard
        let made = SocketLink(
          sockets: sockets, memory: ram, lane: lane, deliver: deliver(slot: socketSlot)),
        let device = VirtioVsock(
          queueSize: queueSize, vectors: 4, guestCid: sockets.guestCid, seqpacket: true,
          host: made)
      else { return .failure(.sockets) }
      socketLink = made
      made.device = device
      guard bridge.install(device.function, slot: socketSlot) else { return .failure(.host) }
    }

    // Every machine's memory can be asked back and is given back when the
    // guest has no use for it (§24.2, §24.3 virtio-balloon, VM-053).
    let balloon = MemoryBalloon(memory: ram, lane: lane, deliver: deliver(slot: balloonSlot))
    guard let balloonDevice = VirtioBalloon(queueSize: queueSize, vectors: 4, host: balloon),
      bridge.install(balloonDevice.function, slot: balloonSlot)
    else { return .failure(.host) }
    balloon.device = balloonDevice
    defer { lane.serialized { balloon.device = nil } }

    // Every machine has the host's entropy (§24.3 virtio-rng, VM-050).
    let entropy = EntropySource(memory: ram, lane: lane, deliver: deliver(slot: entropySlot))
    guard
      let entropyDevice = VirtioRNG(
        queueSize: queueSize, vectors: 2, quota: entropyQuota, host: entropy),
      bridge.install(entropyDevice.function, slot: entropySlot)
    else { return .failure(.host) }
    entropy.device = entropyDevice
    defer { entropy.stop() }

    // A queue pair for each processor the guest has, which is as many as
    // it can use at once (VM-049); the guest says how many it takes.
    let pairs = min(count, VirtioNet.pairLimit)
    var link: (any NetworkDeviceLink)?
    var announceNetwork: (() -> Bool)?
    defer { link?.stop() }
    if let network = configuration.network {
      var made: (any NetworkDeviceLink)?
      var mtu = UInt64(network.nat.mtu)
      var receivesOffloads = true
      var hostEcn = false
      switch network.attachment {
      case .nat(let configuration):
        made = NatLink(
          configuration: configuration, memory: ram, lane: lane,
          deliver: deliver(slot: networkSlot))
        mtu = UInt64(configuration.mtu)
      case .tap(let interface):
        let tap = TapLink(
          interface: interface, memory: ram, lane: lane, deliver: deliver(slot: networkSlot))
        if let tap, tap.start() { made = tap }
        mtu = TapLink.mtu(interface: interface)
        receivesOffloads = false
        // The TAP path segments ECN-marked large sends byte-exactly; the
        // NAT terminates its connections in host sockets and cannot
        // prove ECN propagation through them.
        hostEcn = true
      }
      guard let made else { return .failure(.network) }
      link = made
      guard
        let device = VirtioNet(
          queueSize: queueSize, vectors: UInt16(pairs * 2 + 2),
          profile: VirtioNetProfile(
            // TCP is a byte stream to both attachments: the NAT consumes
            // a large send's whole superframe exactly as one segment's
            // bytes, and the TAP boundary is family-neutral Ethernet
            // where tvmm divides a large send into whole frames. The
            // guest may use the offload for TCP/IPv6 exactly as for IPv4.
            mac: network.mac, mtu: mtu, pairs: pairs, checksum: true,
            tso4: true, tso6: true, receiveChecksum: receivesOffloads,
            receiveTso4: receivesOffloads, receiveTso6: receivesOffloads,
            receiveUso4: receivesOffloads, receiveUso6: receivesOffloads, mergeable: true,
            hostUso: true,
            hostEcn: hostEcn,
            // Configurable RSS and hash reporting are device-local steering
            // and packet-evidence state: every host link can carry packets
            // selected or annotated by them, so the reference machine offers
            // both on NAT and TAP attachments. Because RSS is present, its
            // control command is also the hash parameter surface.
            rss: true, hashReport: true),
          host: made)
      else { return .failure(.network) }
      made.device = device
      guard bridge.install(device.function, slot: networkSlot) else { return .failure(.host) }
      announceNetwork = { lane.serialized { device.requestGuestAnnouncement() } }
    }

    // What a snapshot holds of this machine: its RAM, every vCPU and the
    // function in each occupied slot.
    var functions: [(slot: Int, function: VirtioPCIFunction)] = [
      (clockSlot, clockDevice.function), (1, consoleDevice.function),
    ]
    for (index, disk) in disks.enumerated() {
      if let device = disk.device { functions.append((2 + index, device.function)) }
    }
    // A folder's device is in the machine's shape like any other
    // function: its record is the device's own queue state, exact while
    // the guest holds no session on it. What the guest holds of the
    // folder itself is files of the host's, which a snapshot does not
    // hold, so a capture taken while a session is live is refused by the
    // device answering no state — a definite refusal that changes
    // nothing, never a snapshot the restore could not carry on from.
    for (index, folder) in folders.enumerated() {
      if let device = folder.device {
        functions.append((2 + disks.count + index, device.function))
      }
    }
    for (index, port) in inputs.enumerated() {
      if let device = port.device {
        functions.append((2 + disks.count + folders.count + index, device.function))
      }
    }
    if let device = soundDevice { functions.append((mediaBase, device.function)) }
    if let device = displayDevice {
      functions.append((mediaBase + (configuration.sound == nil ? 0 : 1), device.function))
    }
    if let device = persistent?.device { functions.append((persistentMemorySlot, device.function)) }
    if let device = socketLink?.device { functions.append((socketSlot, device.function)) }
    functions.append((balloonSlot, balloonDevice.function))
    functions.append((entropySlot, entropyDevice.function))
    if let device = link?.device { functions.append((networkSlot, device.function)) }
    // A disk the guest can write is captured with it; one it can only read
    // is the same under every snapshot.
    var captured: UInt64 = 0
    for (index, disk) in disks.enumerated() where !disk.features.readOnly {
      captured |= UInt64(1) << UInt64(index)
    }
    // The processors it has are part of its shape: a snapshot taken after
    // processors were added is restored into a machine that starts with
    // that many. The visible PCI population is read where the shape is
    // asked for, never frozen at creation: a function the guest ejected
    // (or one hot-plugged after boot) is not in the static function list's
    // population any more (or yet), and a snapshot or migration image must
    // name exactly the population the machine had when it was captured.
    // Restore and migration admission require exact shape equality, so an
    // image whose population has holes or additions is refused by a machine
    // built with the static configuration rather than resurrecting or
    // dropping a device.
    let fixedDevices =
      UInt64(1) << UInt64(TvmmTpmWindow.snapshotDevice)
      | UInt64(1) << UInt64(TvmmX64Events.snapshotDevice)
    func shapeOf(cpus: Int) -> TvmmSnapshotShape? {
      TvmmSnapshotShape(
        memoryBytes: ramAperture.size, pageShift: 12, cpuCount: cpus,
        requiredDevices: fixedDevices | UInt64(bridge.presentSlotMask),
        disks: captured, cpuFeatures: features.rawValue)
    }
    guard let shape = shapeOf(cpus: count) else { return .failure(.host) }

    // The platform events (VM-063): the I/O APIC and the event registers.
    // An interrupt of the I/O APIC is a message like any device's.
    guard
      let events = TvmmX64Events(
        processorLimit: limit, bootProcessors: count,
        initialPciSlots: functions.reduce(0) { $0 | UInt32(1) << UInt32($1.slot) },
        deliver: { address, data in
          let interrupt = TvmmInterrupt.message(first: address, second: UInt64(data), third: 0)
          if case .success = hypervisor.inject(machine: machineHandle, interrupt) { return true }
          return false
        })
    else { return .failure(.host) }

    // The machine's TPM (§24.2 Firmware, VM-061): its random numbers are the
    // host's, its monotonic clock is CLOCK_MONOTONIC, and it has no NV
    // indexes. Attestation keys and the firmware evidence value are explicit
    // machine inputs, never synthesized host facts. Nothing reaches the TPM
    // but through the runtime and the snapshot paths, all on the lane.
    guard let model = VirtualTPM(
      entropy: TpmEntropy(), clock: TpmClock(),
      platformAuthorization: configuration.tpmPlatformAuthorization, indexes: [],
      attestationKeys: configuration.tpmAttestationKeys.map { $0 as any VirtualTPMAttestationKey },
      firmwareVersion: configuration.tpmFirmwareVersion)
    else {
      return .failure(.configuration("invalid TPM attestation key provisioning"))
    }
    let tpm = TvmmTpmWindow(tpm: model)

    // The mutable backing objects whose bytes are part of this machine's
    // migration image. They exist before the installer runs so a migration
    // destination can accept storage while the machine is still stopped;
    // when this machine later runs and becomes a migration source, exactly
    // the same object set is also its source-side backing view.
    var migrationStorageObjects: [any MigrationStorageBacking] = []
    var migrationStorageFailure: LinuxGuestError?
    for (index, disk) in disks.enumerated() where !disk.features.readOnly {
      if let object = disk.migrationStorageObject(index: index) {
        migrationStorageObjects.append(object)
      } else {
        migrationStorageFailure = .host
        break
      }
    }
    if migrationStorageFailure == nil, let persistent {
      if let object = persistent.migrationStorageObject() {
        migrationStorageObjects.append(object)
      } else {
        migrationStorageFailure = .persistentMemory
      }
    }
    var migrationStorage: HostMigrationStorageSet?
    if migrationStorageFailure == nil {
      migrationStorage = HostMigrationStorageSet(objects: migrationStorageObjects)
      if migrationStorage == nil { migrationStorageFailure = .host }
    }

    // One device-record installation path is shared by snapshot restore and
    // live migration. The lane serializes access to the quiescent device
    // models; migration additionally serializes its own endpoint input.
    func installDeviceState(_ slot: Int, _ state: [UInt8]) -> Bool {
      lane.serialized {
        if slot == TvmmTpmWindow.snapshotDevice { return tpm.restoreStoppedState(state) }
        if slot == TvmmX64Events.snapshotDevice {
          return events.restoreStoppedState(state, processors: count)
        }
        return bridge.function(slot: slot)?.restoreStoppedState(state) ?? false
      }
    }

    // Migration installation access for the installer. The closure offset is
    // the contiguous RAM-image offset used by the migration wire, not the
    // guest physical address after the device-window gap is inserted.
    let migrationTarget = migrationStorage.flatMap { storage in
      MigrationDestinationMachine(
        shape: shape,
        storage: storage,
        writeMemory: { offset, bytes in ram.writeImage(offset: offset, bytes) },
        installDevice: installDeviceState)
    }

    // The boot image, unless the machine starts from a snapshot or the
    // installer accepts a complete live-migration destination image.
    var start: HostMachineStart?
    var restored: [[UInt8]?] = [[UInt8]?](repeating: nil, count: count)
    if let restore = configuration.restore {
      let target = TvmmSnapshotTarget(
        writeMemory: { page, bytes in ram.fill(offset: page << 12, bytes) },
        applyCpu: { index, state in
          guard index < count else { return false }
          restored[index] = state
          return true
        },
        applyDevice: installDeviceState,
        applyDisk: { index, name in
          index < disks.count && disks[index].revert(from: restore.volume, name: name)
        },
        applyPersistentMemory: { name in
          persistent?.revert(from: restore.volume, name: name) ?? false
        })
      let store = TvmmSnapshotStore(volume: restore.volume)
      if case .failure(let error) = store.restore(
        identifier: restore.identifier, shape: shape, target: target)
      {
        return .failure(.snapshot(error))
      }
    } else {
      switch install(HostMachineParts(
        ram: ram, pciWindow: bridge.window, topology: topology, power: power,
        migrationTarget: migrationTarget)) {
      case .failure(let error): return .failure(error)
      case .success(let machineStart): start = machineStart
      }
    }

    var boot: HostMachineEntry?
    var migratedStart = false
    if let start {
      switch start {
      case .boot(let entry):
        boot = entry
      case .migrated:
        migratedStart = true
        // The installer may choose the migration spelling only after the exact
        // machine image is complete. In particular, prepared/commit ownership
        // evidence is control-plane evidence, not permission to omit one vCPU
        // or required device record. Memory coverage itself is proved by the
        // migration memory receiver before the installer returns this start.
        // Most importantly, preparation alone is not execution ownership:
        // the target must have observed the authenticated commit transition.
        guard let migrationTarget, migrationTarget.installationComplete,
          migrationTarget.ownershipIsCommitted
        else {
          return .failure(.migration)
        }
        for index in 0..<count {
          guard let state = migrationTarget.cpuState(index) else { return .failure(.migration) }
          restored[index] = state
        }
      }
    }

    // The machine. Its first vCPU belongs to this thread; each other one
    // to a thread of its own, which makes it, waits for the runtime, and
    // runs it. The guest starts those CPUs itself.
    let machine = TvmmNativeMachine(
      hypervisor: hypervisor, handle: machineHandle, topology: topology, lane: lane)
    let cpu: TvmmNativeCpu
    switch machine.makeCpu(index: 0) {
    case .failure(let error): return .failure(.hypervisor(error))
    case .success(let made): cpu = made
    }
    handles.append(cpu.handle)

    let others = Others()
    var threads: [HostThread] = []
    // Registered after the handles' release, so it runs before it: no
    // vCPU is closed under a thread that still runs it.
    defer {
      lane.serialized {
        if others.phase == .making { others.phase = .abandoned }
        lane.wakeAll()
      }
      for thread in threads { thread.join() }
    }
    // The machine serializes itself on the lane, so its threads share it.
    let shared = Shared(machine)
    for index in 1..<count {
      let thread = HostThread {
        let machine = shared.machine
        let made = machine.makeCpu(index: index)
        let run: Bool = lane.serialized {
          if case .success(let cpu) = made { others.handles.append(cpu.handle) }
          others.answered += 1
          lane.wakeAll()
          while others.phase == .making { lane.sleep() }
          guard case .success(let cpu) = made, others.phase == .running else { return false }
          // A machine that starts from a snapshot: this thread owns the
          // vCPU, so it installs the vCPU's state.
          if let state = others.restore?[index] {
            guard cpu.restoreStoppedState(state) else {
              others.refused = true
              others.restoredCount += 1
              lane.wakeAll()
              return false
            }
          }
          others.restoredCount += 1
          lane.wakeAll()
          while others.phase == .running, !others.released { lane.sleep() }
          return others.phase == .running && !others.refused
        }
        if run { _ = machine.runCpu(index: index) }
      }
      guard let thread else { return .failure(.host) }
      threads.append(thread)
    }
    lane.serialized { while others.answered < threads.count { lane.sleep() } }
    handles.append(contentsOf: lane.serialized { others.handles })
    guard let bootCpus = machine.bootCpus(),
      let runtime = TvmmMachineRuntime(
        topology: topology, ram: ramAperture, ecam: ecam, pciMemory: pciMemory, executable: [],
        bridge: bridge, bootCpus: bootCpus, power: power, tpm: tpm, events: events)
    else { return .failure(.host) }
    if let boot {
      let prepared = lane.serialized {
        tpm.startAndMeasure(boot.measurements)
          && runtime.prepareInitialBoot(entry: boot.entry, state: boot.state, system: boot.system)
          && boot.registers.allSatisfy { cpu.writeIntegerRegister($0.index, value: $0.value) }
      }
      guard prepared else { return .failure(.host) }
    } else {
      guard let state = restored[0], lane.serialized({ cpu.restoreStoppedState(state) }) else {
        return .failure(migratedStart ? .migration : .snapshot(.machine))
      }
    }
    guard machine.attach(runtime) else { return .failure(.host) }
    // Every vCPU has its state before any of them runs.
    let refused: Bool = lane.serialized {
      if boot == nil { others.restore = restored }
      others.phase = .running
      lane.wakeAll()
      while others.restoredCount < threads.count { lane.sleep() }
      if others.refused { others.phase = .abandoned }
      others.released = true
      lane.wakeAll()
      return others.refused
    }
    guard !refused else { return .failure(migratedStart ? .migration : .snapshot(.machine)) }
    // The connections a restored guest had were to streams of the machine
    // the snapshot was taken of: it is told they are gone, now that its
    // processors have the state the interrupt is delivered into.
    if boot == nil, let socketLink { lane.serialized { socketLink.engine.transportReset() } }
    // A migrated guest's network identity moved with it. Ask for the virtio
    // announcement as soon as its restored device state exists; where the
    // guest did not negotiate or finish initializing that feature there is
    // no announcement edge to raise, so the advisory request is simply absent.
    if migratedStart { _ = announceNetwork?() }

    if let input = configuration.consoleInput, !console.read(from: input) {
      return .failure(.host)
    }
    // The router is heard once the devices have the state they start from.
    if let inputRouter, !inputRouter.start() { return .failure(.host) }
    // The processors added while the machine runs. Registered after the
    // handles' release, so it runs before it: their threads have returned
    // before any vCPU is closed.
    let added = Added(present: count)
    defer {
      machine.stop()
      lane.serialized { added.closed = true }
      for thread in added.threads { thread.join() }
      for handle in added.handles.reversed() { gate.close(handle: handle) }
    }
    if let control = configuration.control {
      // A control object exposes migration source operations as part of its
      // contract. Unlike an ordinary boot installer, it therefore cannot be
      // attached without the exact backing-object view those operations use.
      guard let migrationStorage else {
        return .failure(migrationStorageFailure ?? .host)
      }
      let hold = Shared(machine)
      // The snapshot the machine's dirty state is relative to.
      var last: UInt64 = 0
      let addCpu: () -> Bool = { [weak control] in
        // One at a time: the lane is held from the choice of the processor
        // until its thread has it running, and the new thread is on the
        // lane only while this one sleeps on it.
        lane.serialized {
          guard let control, !control.migrationShapeIsFrozen,
            !added.closed, hold.machine.endedOnLane == nil, added.present < limit
          else {
            return false
          }
          let index = added.present
          added.answer = nil
          let thread = HostThread {
            let machine = shared.machine
            let made = machine.makeCpu(index: index)
            lane.serialized {
              if case .success(let cpu) = made {
                added.handles.append(cpu.handle)
                added.answer = true
              } else {
                added.answer = false
              }
              lane.wakeAll()
            }
            if case .success = made { _ = machine.runCpu(index: index) }
          }
          guard let thread else { return false }
          added.threads.append(thread)
          while added.answer == nil { lane.sleep() }
          guard added.answer == true else { return false }
          added.present += 1
          // A stop of the machine needs the vCPU's thread to be running it.
          while hold.machine.endedOnLane == nil, !hold.machine.everyCpuRuns { lane.sleep() }
          return true
        }
      }
      // The live-migration dirty sampler is a machine adapter over the same
      // destructive hypervisor log snapshots use. Chunks are translated to
      // memory-relative pages here, including unaligned chunk starts and the
      // discontinuity of RAM extents around the device window.
      let dirtySample: HostMachineControl.DirtySample = { merge in
        var before: UInt64 = 0
        var merged = true
        for part in ramAperture.extents {
          let start = before
          let sampled = hypervisor.dirtyLog(
            machine: machineHandle, guestAddress: part.base, length: part.length,
            pageSize: 4096
          ) { address, words in
            if merged {
              let firstPage = (start + (address - part.base)) >> 12
              merged = merge(firstPage, Array(words))
            }
          }
          guard case .success = sampled, merged else { return false }
          before += part.length
        }
        // Device-model writes are not hypervisor guest writes. They are
        // machine-lane state, so drain them after the destructive backend
        // sample in the same generation. The first call starts tracking;
        // before the initial image those older bytes are already covered by
        // the complete copy, and every later device write is cumulative.
        if merged, let written = lane.serialized({ ram.takeWritten() }) {
          merged = merge(0, written)
        }
        return merged
      }
      // Terminal migration capture uses the same stopped-machine boundary as
      // a snapshot, but its memory emission is the migration transfer's final
      // dirty round and its stopped CPU/device records are the migration
      // state stream. Dirty evidence is merged directly into the caller's
      // controller as each destructive backend chunk is consumed: a capture
      // failure can be retried without losing pages the hypervisor no longer
      // reports. Success is terminal for this source machine, so the guest
      // cannot run ahead of the ownership transfer it just captured.
      let migrationCapture: HostMachineControl.MigrationCapture = {
        connection, controller, destinationMemoryDurable, cancellation in
        let pageCount = ramAperture.size >> 12
        guard controller.cumulative.pageCount == pageCount, controller.initialCopyComplete
        else { return false }
        var states = [[UInt8]?](repeating: nil, count: limit)
        let result = hold.machine.withStoppedCpus(
          perCpu: { cpu in
            states[cpu.index] = cpu.stoppedState()
            return states[cpu.index] != nil
          },
          endAfter: { (captured: Bool) in captured }
        ) {
          let cpus = added.present
          let (admittedCpus, admittedDevices) = connection.inspectEndpoint {
            ($0.endpoint.session.transfer.cpuCount, $0.endpoint.session.transfer.requiredDevices)
          }
          // Present CPU and PCI populations are part of the admitted
          // migration shape. Hot-plug before this hold must not let terminal
          // capture silently omit a processor or function the destination
          // transfer never agreed to install, nor one the guest ejected
          // after admission; refusal resumes the source while ownership and
          // positions remain exact.
          guard cpus == admittedCpus,
            let shape = shapeOf(cpus: cpus), shape.pageCount == pageCount,
            shape.requiredDevices == admittedDevices
          else { return false }

          // The guest is stopped here. Sample the hypervisor's final
          // destructive generation before reading memory, then add writes made
          // by the device models themselves. Every successfully consumed chunk
          // remains in the caller's controller even when a later chunk fails.
          var sampling = true
          var before: UInt64 = 0
          for part in ramAperture.extents {
            let start = before
            let sampled = hypervisor.dirtyLog(
              machine: machineHandle, guestAddress: part.base, length: part.length,
              pageSize: 4096
            ) { address, words in
              if sampling {
                let firstPage = (start + (address - part.base)) >> 12
                sampling = controller.mergeDestructiveDirty(
                  firstPage: firstPage, words: Array(words))
              }
            }
            guard case .success = sampled, sampling else { return false }
            before += part.length
          }
          guard let written = ram.takeWritten(),
            controller.mergeDestructiveDirty(firstPage: 0, words: written)
          else { return false }

          return connection.stopAndCaptureBlocking(
            cpusExited: true,
            dmaDrained: true,
            inputsFrozen: true,
            dirtyWords: controller.cumulative.words,
            irqTimerSaved: true,
            destinationMemoryDurable: destinationMemoryDurable,
            readMemory: { page in
              let bytes = ram.image(offset: page << 12, count: 4096)
              return bytes.count == 4096 ? bytes : nil
            },
            cpuState: { $0 < cpus ? states[$0] : nil },
            deviceState: { slot in
              if slot == TvmmTpmWindow.snapshotDevice { return tpm.stoppedState() }
              if slot == TvmmX64Events.snapshotDevice { return events.stoppedState() }
              return bridge.function(slot: slot)?.stoppedState()
            },
            cancellation: cancellation)
        }
        return result ?? false
      }
      let migrationCreationConfiguration = configuration.migrationCreationConfiguration
      let migrationPlan: () -> MigrationMachinePlan? = {
        // This closure is used only while migration dirty/shape ownership is
        // held. That ownership was taken after quiescing hot-plug on the lane,
        // and it refuses later processor additions. The populations it names
        // are lane state, so they are read on the lane: the guest's own PCI
        // eject requests run there and cannot be frozen, and a read anywhere
        // else could tear a bridge mutation. An eject after the offer still
        // makes terminal capture refuse the exact mismatch rather than
        // migrate a machine that diverged from what was admitted.
        guard let migrationCreationConfiguration else { return nil }
        return lane.serialized {
          MigrationMachinePlan(
            architecture: .x64, memoryBytes: ramAperture.size, pageShift: 12,
            sockets: 1, coresPerSocket: limit, threadsPerCore: 1,
            presentCpus: added.present, featureMask: features.rawValue,
            requiredDevices: fixedDevices | UInt64(bridge.presentSlotMask),
            configuration: migrationCreationConfiguration)
        }
      }
      let resizeConsole: (UInt16, UInt16) -> Bool = { columns, rows in
        lane.serialized { console.device?.resize(columns: columns, rows: rows) ?? false }
      }
      control.attach(
        machine: machine, ram: ram, lane: lane, balloon: balloon, addCpu: addCpu,
        announceNetwork: announceNetwork, resizeConsole: resizeConsole, dirtySample: dirtySample,
        migrationCapture: migrationCapture, migrationStorage: migrationStorage,
        migrationPlan: migrationPlan
      ) { identifier, parent, stopping, volume, cancellation in
        guard parent == 0 || parent == last else { return .failure(.mismatch) }
        var states = [[UInt8]?](repeating: nil, count: limit)
        let result = hold.machine.withStoppedCpus(
          perCpu: { cpu in
            states[cpu.index] = cpu.stoppedState()
            return states[cpu.index] != nil
          },
          endAfter: { (taken: Result<TvmmSnapshotManifest, TvmmSnapshotError>) in
            if case .success = taken { return stopping }
            return false
          }
        ) { () -> Result<TvmmSnapshotManifest, TvmmSnapshotError> in
          // Stopped: every vCPU is out of the guest and settled, the
          // devices complete their requests inside the calls that made
          // them, and nothing else is on the lane.
          let cpus = added.present
          guard let shape = shapeOf(cpus: cpus) else { return .failure(.machine) }
          var checkpoint = Checkpoint(
            epoch: identifier, requiredDevices: shape.requiredDevices, requiredCpus: UInt64(cpus))
          guard checkpoint.start(identifier), checkpoint.stopped(true, true, true) else {
            return .failure(.machine)
          }
          // What was written since the last snapshot: by the guest (the
          // hypervisor's log) and by the device models (the VMM's own).
          // Both are read, and start anew, at every snapshot.
          // A page's bit is at its place in the memory: each part of RAM
          // follows the one before it. Hypervisor chunks are not promised to
          // begin on a 64-page memory boundary, so they use the same exact
          // unaligned bitmap merge as migration rather than word arithmetic.
          guard var bitmap = MigrationDirtyBitmap(pageCount: shape.pageCount) else {
            return .failure(.machine)
          }
          var logged: Result<Void, TvmmHypervisorError> = .success(())
          var merging = true
          var before: UInt64 = 0
          for part in ramAperture.extents {
            let start = before
            if case .success = logged {
              logged = hypervisor.dirtyLog(
                machine: machineHandle, guestAddress: part.base, length: part.length,
                pageSize: 4096
              ) { address, words in
                if merging {
                  merging = bitmap.merge(
                    firstPage: (start + address - part.base) >> 12,
                    words: Array(words))
                }
              }
            }
            before += part.length
          }
          let written = ram.takeWritten()
          last = 0
          guard case .success = logged, merging else { return .failure(.machine) }
          if parent != 0 {
            guard let written, bitmap.merge(firstPage: 0, words: written) else {
              return .failure(.machine)
            }
          }
          let dirty = bitmap.words
          let source = TvmmSnapshotSource(
            readMemory: { page, pages in
              ram.image(offset: UInt64(page) << 12, count: Int(pages) << 12)
            },
            cpuState: { $0 < cpus ? states[$0] : nil },
            deviceState: { slot in
              if slot == TvmmTpmWindow.snapshotDevice { return tpm.stoppedState() }
              if slot == TvmmX64Events.snapshotDevice { return events.stoppedState() }
              return bridge.function(slot: slot)?.stoppedState()
            },
            captureDisk: { index, name in
              index < disks.count && disks[index].capture(into: volume, as: name)
            },
            capturePersistentMemory: { name in
              persistent?.capture(into: volume, as: name) ?? false
            })
          let taken = TvmmSnapshotStore(volume: volume).capture(
            identifier: identifier, shape: shape, parent: parent,
            dirty: parent == 0 ? nil : dirty, checkpoint: &checkpoint, source: source,
            cancellation: cancellation)
          if case .success = taken { last = identifier }
          return taken
        }
        return result ?? .failure(.machine)
      }
    }
    // Before the vCPU threads are joined and the memory is released.
    defer { configuration.control?.detach() }
    switch machine.runCpu(index: 0) {
    case .machine(let end): return .success(end)
    case .notRunnable: return .failure(.host)
    }
  }
}

private final class Shared: @unchecked Sendable {
  let machine: TvmmNativeMachine
  init(_ machine: TvmmNativeMachine) { self.machine = machine }
}

/// The processors added to the running machine; lane state.
private final class Added: @unchecked Sendable {
  var present: Int
  var closed = false
  var answer: Bool?
  var threads: [HostThread] = []
  var handles: [UInt64] = []
  init(present: Int) { self.present = present }
}

/// What the first vCPU's thread and the others agree on, on the lane.
private final class Others: @unchecked Sendable {
  enum Phase { case making, running, abandoned }
  var phase = Phase.making
  var answered = 0
  var handles: [UInt64] = []
  /// The vCPU states of the snapshot the machine starts from, if any.
  var restore: [[UInt8]?]?
  var restoredCount = 0
  var refused = false
  /// Every vCPU has its state: the threads may run.
  var released = false
}
#endif
