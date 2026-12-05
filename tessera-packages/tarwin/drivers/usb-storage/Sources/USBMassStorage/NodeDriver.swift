// The mass-storage class driver as a DeviceKit driver (DeviceKit.md
// sections 6.4, 8.2 and 11.1): the driver of the node of a mass-storage
// interface. It opens a `UsbDevice` session on that node, scans the
// interface's logical units, brings one `USBDisk` up per served unit and
// answers the kernel block layer's ring requests through `USBBlockService`.
//
// Unlike the turn-based class drivers (network, serial, DFU), the SCSI
// command contract is synchronous: the worker executes one block request
// at a time and the session pump parks it while a transfer is on the wire.
// One worker serves every unit of the interface, because the contract is
// serialized across all of them; requests of other units wait in their
// rings, never on the wire.

import Synchronization
import TarwinBlockWire
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbHostDriver

/// The memory of the `UsbDevice` session: a fresh A.4 ring pair of 64-byte
/// records and the transfer region, both shared with the USB host driver.
public struct USBMassStorageSessionMemory: Sendable {
  public let ring: UsbRingMapping
  public let region: UsbTransferRegion
  public init(ring: UsbRingMapping, region: UsbTransferRegion) {
    self.ring = ring
    self.region = region
  }
}

/// One unit's block device as the kernel block layer granted it: the fresh
/// A.4 ring pair of its queue zero, the epoch every record carries, and
/// the access to the client pages the block layer pins into this process
/// for each request.
public struct USBMassStorageBlockGrant: @unchecked Sendable {
  public let ring: UnsafeBufferPointer<Atomic<UInt32>>
  public let grants: any USBBlockGrants & Sendable
  public let epoch: UInt64
  public init(
    ring: UnsafeBufferPointer<Atomic<UInt32>>, grants: any USBBlockGrants & Sendable,
    epoch: UInt64
  ) {
    self.ring = ring
    self.grants = grants
    self.epoch = epoch
  }
}

/// What the driver's process gives the driver. The driver runtime
/// implements it. Every mapping stays alive until `released()`.
public protocol USBMassStorageEnvironment: Sendable {
  /// Memory for the session, the region at least `regionBytes` long.
  func sessionMemory(regionBytes: Int) -> Result<USBMassStorageSessionMemory, DriverError>
  /// The clock the transport deadlines count, in microseconds.
  var microseconds: UInt64 { get }
  /// Tells the USB host the session's ring has news where it must be told,
  /// parks the worker on the session's signal, and returns no later than
  /// the deadline.
  func awaitSession(deadlineMicroseconds deadline: UInt64)
  /// Registers one unit as a block device with the kernel block layer
  /// (Tarwin.md section 20.1): queue zero's ring pair, the epoch and the
  /// pinned-page access of the grant come back, the geometry goes in.
  func registerBlockDevice(unit: UInt8, limits: BlockLimits)
    -> Result<USBMassStorageBlockGrant, DriverError>
  /// The kernel sleeps on the unit's completion ring: wake it. A signal,
  /// never a call back into the driver.
  func signalBlockLayer(unit: UInt8)
  /// The session is closed and neither ring nor region is touched again.
  func released()
}

/// The tunables of one driver instance.
public struct USBMassStorageConfiguration: Sendable {
  /// The transfer region's size: the fixed lanes below 4096 and one
  /// maximum-length data phase above them.
  public var regionBytes: Int
  public init(regionBytes: Int = 4096 + 1024 * 1024) {
    self.regionBytes = regionBytes
  }
}

/// The environment as the session's pump: the same wait the driver
/// process's runtime provides, in the shape the ring transports take.
private final class Pump: UsbRingStoragePump {
  let environment: any USBMassStorageEnvironment
  init(_ environment: any USBMassStorageEnvironment) { self.environment = environment }
  var microseconds: UInt64 { environment.microseconds }
  func awaitSession(deadlineMicroseconds deadline: UInt64) {
    environment.awaitSession(deadlineMicroseconds: deadline)
  }
}

/// One served logical unit: its disk behind the serialized contract, its
/// block service and its ends of queue zero's rings. Everything mutable
/// here is the one worker's; the draining discipline below serializes it.
private final class Unit: @unchecked Sendable {
  let lun: UInt8
  var service: USBBlockService
  var consume: RingEndpoint
  var reply: RingEndpoint
  let grants: any USBBlockGrants & Sendable

  init(
    lun: UInt8, disk: consuming USBDisk, grant: USBMassStorageBlockGrant
  ) throws {
    guard grant.epoch != 0,
      let consume = RingEndpoint(fresh: grant.ring, completion: false, producer: false),
      let reply = RingEndpoint(fresh: grant.ring, completion: true, producer: true)
    else { throw StorageError.bounds }
    self.lun = lun
    service = try USBBlockService(consume disk, epoch: grant.epoch)
    self.consume = consume
    self.reply = reply
    grants = grant.grants
  }
}

/// The driver's state, under one lock: the phase, and the draining
/// discipline that keeps the worker single.
private final class Core: Sendable {
  enum Phase { case running, suspended, leaving, stopped, removed }

  struct State {
    var phase = Phase.running
    var draining = false
    var needsDrain = false
    var closed = false
  }

  let usb: any UsbDeviceEndpoint
  let session: UInt16
  let environment: any USBMassStorageEnvironment
  let log: any DriverLog
  let state = Mutex(State())
  /// Set once at start, never mutated afterwards; the objects inside are
  /// the worker's.
  let units: [Unit]

  init(
    usb: any UsbDeviceEndpoint, session: UInt16, environment: any USBMassStorageEnvironment,
    log: any DriverLog, units: [Unit]
  ) {
    self.usb = usb
    self.session = session
    self.environment = environment
    self.log = log
    self.units = units
  }

  func phase() -> Phase { state.withLock { $0.phase } }

  /// The kernel posted requests on a unit's ring. One thread drains at a
  /// time; a call that finds the worker busy leaves its news in
  /// `needsDrain`, which the worker re-checks under the same lock before
  /// it may leave, so no signal is lost between the rings' own idle
  /// protocol and this entry point.
  func drain() {
    let leader = state.withLock { state in
      if state.draining {
        state.needsDrain = true
        return false
      }
      state.draining = true
      return true
    }
    guard leader else { return }
    while true {
      serve()
      let again = state.withLock { state in
        if state.needsDrain {
          state.needsDrain = false
          return true
        }
        state.draining = false
        return false
      }
      if !again { return }
    }
  }

  /// One pass over the units, one request each, until a full pass starts
  /// nothing. Only a running driver executes; anything else leaves the
  /// records in their rings, where the block layer keeps them.
  private func serve() {
    while phase() == .running {
      var progress = false
      for unit in units where phase() == .running {
        if serveOne(unit) { progress = true }
      }
      if !progress { return }
    }
  }

  /// Executes the ring's oldest request when one is there. True when a
  /// request was taken. A malformed record is dropped without a
  /// completion, as the service itself decides; a completion the ring
  /// cannot take means the kernel side of the ring is broken, which ends
  /// the device rather than losing the answer silently.
  private func serveOne(_ unit: Unit) -> Bool {
    var record = RingRecord()
    switch unit.consume.pop(into: &record) {
    case .transferred:
      break
    default:
      return false
    }
    guard let completion = unit.service.execute(record, grants: unit.grants) else {
      return true
    }
    let step = unit.reply.push(completion.record())
    switch step {
    case .transferred(let notify):
      if notify { environment.signalBlockLayer(unit: unit.lun) }
    default:
      let failed = state.withLock { state in
        if state.phase == .running {
          state.phase = .leaving
          return true
        }
        return false
      }
      if failed {
        log.write(
          level: .error, category: "block",
          message: "unit \(unit.lun)'s completion ring is broken; the device is failed")
      }
    }
    return true
  }

  /// Ends the driver's use of the session. Closing cancels what the
  /// session has on the bus, which ends a command in flight within the
  /// transport's own timeout; the package's doctrine never replays an
  /// ambiguous write, and the block layer resubmits what it kept. The
  /// worker has to be out of the rings before the environment may reuse
  /// their memory, so the close waits it out: the drain leaves at the
  /// first command boundary after the phase change because `serve` runs
  /// only while the driver is running. The wait is bounded by the
  /// transport's time limit and is short in practice, because a cancelled
  /// command fails fast.
  func close(to phase: Phase) async {
    let first = state.withLock { state in
      if state.closed { return false }
      state.closed = true
      state.phase = phase
      return true
    }
    guard first else { return }
    usb.close(session: session)
    while state.withLock({ $0.draining }) {
      await Task.yield()
    }
    environment.released()
  }

  func summary() -> String {
    let phase: String
    switch self.phase() {
    case .running: phase = "running"
    case .suspended: phase = "suspended"
    case .leaving: phase = "leaving"
    case .stopped: phase = "stopped"
    case .removed: phase = "removed"
    }
    return "\(phase), \(units.count) unit(s)"
  }
}

/// The driver of one mass-storage interface's node. The process's port
/// loop calls `blockRingSignalled()` when the kernel block layer posts
/// requests; the worker that runs inside it parks in the session pump
/// while a transfer is on the wire.
public final class USBMassStorageNodeDriver: Driver {
  private let environment: any USBMassStorageEnvironment
  private let configuration: USBMassStorageConfiguration
  private let running = Mutex<Core?>(nil)

  public init(
    environment: any USBMassStorageEnvironment,
    configuration: USBMassStorageConfiguration = USBMassStorageConfiguration()
  ) {
    self.environment = environment
    self.configuration = configuration
  }

  public static var manifestEntry: DriverManifestEntry {
    DriverManifestEntry(
      name: "USBMassStorage", executable: "USBMassStorage.Main",
      matchDictionaries: [0x50, 0x62].map { wireProtocol in
        MatchDictionary(
          forms: [
            ("usb.interfaceClass", .scalar(.u64(8))),
            ("usb.interfaceSubclass", .scalar(.u64(6))),
            ("usb.interfaceProtocol", .scalar(.u64(UInt64(wireProtocol)))),
          ], score: 400)!
      },
      familiesOffered: ["Block"], familiesUsed: [UsbDeviceFamily.familyName],
      power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0))
  }

  /// The interface number and protocol of a node that is a mass-storage
  /// interface, or nil.
  private static func interface(of node: NodeInfo) -> (number: UInt8, uas: Bool)? {
    guard node.properties["usb.interfaceClass"]?.numeric == 8,
      node.properties["usb.interfaceSubclass"]?.numeric == 6,
      let proto = node.properties["usb.interfaceProtocol"]?.numeric,
      proto == 0x50 || proto == 0x62,
      let number = node.properties["usb.interfaceNumber"]?.numeric, number <= 0xff
    else { return nil }
    return (UInt8(number), proto == 0x62)
  }

  public func probe(node: NodeInfo) async -> ProbeResult {
    Self.interface(of: node) == nil
      ? .decline("node is not a mass-storage interface") : .accept(0)
  }

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    let node = context.node()
    guard let interface = Self.interface(of: node) else {
      return .failure(.unsupported("node is not a mass-storage interface"))
    }
    guard let own = NodeHandle(rawValue: node.id) else {
      return .failure(.invalidRequest("device node has no handle"))
    }
    let usb: any UsbDeviceEndpoint
    switch await context.connect(node: own, as: UsbDeviceFamily.self) {
    case .failure(let error): return .failure(error)
    case .success(let endpoint): usb = endpoint
    }
    if case .interfaces(let reach) = usb.scope, !reach.contains(interface.number) {
      return .failure(.unsupported("the node does not reach the interface"))
    }

    let memory: USBMassStorageSessionMemory
    switch environment.sessionMemory(regionBytes: configuration.regionBytes) {
    case .failure(let error): return .failure(error)
    case .success(let granted): memory = granted
    }
    guard memory.region.count >= configuration.regionBytes else {
      environment.released()
      return .failure(.invalidRequest("the session memory is smaller than the region"))
    }
    let session: UInt16
    switch usb.open(ring: memory.ring, region: memory.region) {
    case .failure(let error):
      environment.released()
      return .failure(error)
    case .success(let opened): session = opened
    }

    func abandon() -> Result<Void, DriverError> {
      usb.close(session: session)
      environment.released()
      return .failure(.deviceNotResponding)
    }

    // Bring-up is synchronous: every command's wait is the pump's, and the
    // scan is a bounded number of bounded commands. A device that never
    // answers inside the transport's time limits fails start.
    let pump = Pump(environment)
    var units: [Unit] = []
    do {
      if interface.uas {
        guard let client = UsbDeviceRingClient(ring: memory.ring.words) else {
          return abandon()
        }
        // REPORT LUNS discovers the target's units over the shared ring
        // transport. Every served unit then gets a logical channel of the
        // one open session; the shared transport serializes the wire
        // contract across them, as it does across Bulk-Only units.
        let transport = try UsbRingUASTransport(
          client: consume client, region: memory.region, device: usb.device,
          interfaceNumber: interface.number, lun: 0, pump: pump)
        var reporting: any SCSICommandTransport = transport
        let scan = try USBMassStorageUnits.scanUAS(probe: &reporting) { lun in
          transport.logicalUnit(lun)
        }
        guard !scan.diskLUNs.isEmpty else { throw StorageError.unsupported }
        for lun in scan.diskLUNs {
          let disk = try USBDisk(scsiTransport: transport.logicalUnit(lun))
          units.append(try makeUnit(lun: lun, disk: disk))
        }
      } else {
        guard let client = UsbDeviceRingClient(ring: memory.ring.words) else {
          return abandon()
        }
        let pipes = UsbRingStoragePipes(
          client: consume client, region: memory.region, pump: pump)
        let bulk = try BulkInterface(
          configuration: usb.device.configurationBytes, number: interface.number)
        let scan = try USBMassStorageUnits(pipes: pipes, interface: bulk)
        guard !scan.diskLUNs.isEmpty else { throw StorageError.unsupported }
        for lun in scan.diskLUNs {
          let disk = try USBDisk(pipes: pipes, interface: bulk, lun: lun)
          units.append(try makeUnit(lun: lun, disk: disk))
        }
      }
    } catch {
      return abandon()
    }

    let log = context.log()
    let core = Core(
      usb: usb, session: session, environment: environment, log: log, units: units)
    running.withLock { $0 = core }
    log.write(
      level: .info, category: "lifecycle",
      message: "started: " + core.summary()
        + (restart.map { ", restart \($0.count)" } ?? ""))
    // Records the kernel posted while registration ran are due now.
    core.drain()
    return .success(())
  }

  /// Registers one disk with the block layer and boxes it as a worker
  /// unit.
  private func makeUnit(lun: UInt8, disk: consuming USBDisk) throws -> Unit {
    guard
      let limits = BlockLimits(
        capacity: disk.blocks, blockBytes: UInt32(disk.blockBytes), maxVectors: 32,
        flush: true, fua: disk.forceUnitAccess && !disk.readOnly,
        discard: disk.maxDiscardBlocks != 0, zero: false, readOnly: disk.readOnly)
    else { throw StorageError.unsupported }
    let grant = try environment.registerBlockDevice(unit: lun, limits: limits).get()
    return try Unit(lun: lun, disk: consume disk, grant: grant)
  }

  /// The kernel block layer posted requests on a unit's ring.
  public func blockRingSignalled() {
    guard let core = running.withLock({ $0 }) else { return }
    core.drain()
  }

  public func stop(reason: StopReason) async -> Result<Void, DriverError> {
    let taken = running.withLock { running in
      let core = running
      running = nil
      return core
    }
    guard let core = taken else { return .success(()) }
    await core.close(to: reason == .removed ? .removed : .stopped)
    return .success(())
  }

  /// Suspend is refused while the worker has a command on the wire: the
  /// serialized contract cannot freeze a command half-done, and an
  /// interrupted write is never replayed. The power service quiesces the
  /// block layer before it asks, so a refusal is the rare case, and it is
  /// the honest one. Otherwise the phase change alone quiesces the driver:
  /// nothing of it is on the bus between commands, and the USB host
  /// suspends the link itself when the controller sleeps.
  public func suspend(target: NodePowerState) async -> Result<Void, DriverError> {
    guard let core = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    guard target != .on else { return .failure(.invalidRequest("on is not a suspended state")) }
    switch core.phase() {
    case .removed: return .failure(.deviceRemoved)
    case .stopped, .leaving: return .failure(.invalidRequest("driver is not running"))
    case .suspended: return .success(())
    case .running: break
    }
    let moved = core.state.withLock { state in
      guard state.phase == .running else { return false }
      if state.draining { return false }
      state.phase = .suspended
      return true
    }
    guard moved else {
      return .failure(.invalidRequest("a command is in flight"))
    }
    return .success(())
  }

  public func resume() async -> Result<Void, DriverError> {
    guard let core = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    let moved = core.state.withLock { state in
      guard state.phase == .suspended else { return false }
      state.phase = .running
      return true
    }
    guard moved else {
      return .failure(.invalidRequest("driver is not suspended"))
    }
    // Requests the kernel posted while the device slept are due now.
    core.drain()
    return .success(())
  }

  /// The device is going: new commands stop now, and closing the session
  /// ends the one in flight with its transfers cancelled.
  public func prepareForRemoval() async -> Result<Void, DriverError> {
    guard let core = running.withLock({ $0 }) else { return .success(()) }
    await core.close(to: .removed)
    return .success(())
  }

  public func diagnostics(topic: String) -> String {
    guard let core = running.withLock({ $0 }) else { return "not started" }
    return core.summary()
  }
}
