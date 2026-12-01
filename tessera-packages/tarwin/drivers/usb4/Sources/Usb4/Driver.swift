// The USB4 host router as DeviceKit runs it: the driver of the native host
// interface's PCI function. The driver owns the function's control ring pair,
// discovers the fabric once at start, answers hot-plug events on the interrupt
// round and applies the system service's tunnel policy.

import Synchronization
import TarwinDeviceKit
import UsbHost

/// What the driver's process gives the driver: the resources of the host
/// interface's slot, time, and the tunnel policy backed by the system service.
public protocol Usb4Environment: Sendable {
  /// BAR0 of the USB4 native host interface, mapped as device memory.
  func registers(_ slot: DeviceSlotHandle) -> Result<any MmioRegisterBackend, DriverError>
  /// Memory the interface can reach, confined to the slot's IOMMU domain.
  func memory(_ slot: DeviceSlotHandle) -> Result<any UsbDmaMemory, DriverError>
  /// The interrupt the interface raises for its control rings, unbound.
  func interrupt(_ slot: DeviceSlotHandle) -> Result<InterruptSource, DriverError>
  func delay() -> any UsbDelay
  /// Microseconds on the system monotonic clock.
  func monotonicMicroseconds() -> UInt64
  /// The live tunnel approval policy. The object is asked again whenever the
  /// fabric or the system lock state changes.
  func tunnelPolicy() -> any Usb4TunnelPolicy
}

/// The NHI register block over DeviceKit's volatile MMIO primitive. A mapped
/// device-memory range is not expected to fail once the slot has granted it;
/// a failed read is indistinguishable from a device that answers zero, and a
/// failed write is simply lost with the device.
public final class Usb4MmioRegisterBlock: Usb4RegisterBlock {
  private let backend: any MmioRegisterBackend

  public init(backend: any MmioRegisterBackend) {
    self.backend = backend
  }

  public func read32(_ offset: UInt64) -> UInt32 {
    guard offset + 4 <= backend.byteCount,
      case let .success(value) = backend.load(offset: offset, width: .u32, ordering: .ordered)
    else { return 0 }
    return UInt32(value)
  }

  public func write32(_ offset: UInt64, _ value: UInt32) {
    guard offset + 4 <= backend.byteCount else { return }
    _ = backend.store(offset: offset, width: .u32, value: UInt64(value), ordering: .ordered)
  }
}

/// The running host interface. Everything mutable is behind `lock`: interrupt
/// delivery, power transitions and the unlock notification can arrive from
/// different parts of the driver process, while the channel and connection
/// manager are single-threaded objects.
final class Usb4HostCore: @unchecked Sendable {
  enum Phase: Sendable { case running, suspended, powerless, stopped, removed }

  struct State {
    var phase = Phase.running
    var servicedInterrupts: UInt64 = 0
    var droppedFrames: UInt64 = 0
  }

  let environment: any Usb4Environment
  let registers: Usb4MmioRegisterBlock
  let channel: Usb4ControlChannel
  let manager: Usb4ConnectionManager
  let interrupt: InterruptSource
  let log: any DriverLog
  let hopCount: Int
  private let state = Mutex(State())

  /// Reset a version 2 or later host router before programming its rings.
  /// Earlier interfaces predate the host-router reset bit. The reset is given
  /// the specification's settling time and then half a second to clear.
  static func resetHostInterface(
    registers: Usb4MmioRegisterBlock, delay: any UsbDelay
  ) -> Result<Void, DriverError> {
    let capabilities = registers.read32(Usb4Registers.capabilities)
    guard (capabilities >> 16) & 0xff >= Usb4Registers.capabilitiesVersion2 else {
      return .success(())
    }
    registers.write32(Usb4Registers.reset, Usb4Registers.hostRouterReset)
    delay.wait(microseconds: 100_000)
    var waited: UInt64 = 0
    while waited < 500_000 {
      if registers.read32(Usb4Registers.reset) & Usb4Registers.hostRouterReset == 0 {
        return .success(())
      }
      delay.wait(microseconds: 20)
      waited += 20
    }
    return .failure(.deviceNotResponding)
  }

  init(
    environment: any Usb4Environment, registers: Usb4MmioRegisterBlock,
    channel: Usb4ControlChannel, manager: Usb4ConnectionManager,
    interrupt: InterruptSource, log: any DriverLog, hopCount: Int
  ) {
    self.environment = environment
    self.registers = registers
    self.channel = channel
    self.manager = manager
    self.interrupt = interrupt
    self.log = log
    self.hopCount = hopCount
  }

  /// Clear the control rings' interrupt status. Legacy MSI status is
  /// clear-on-read in the transmit, receive and overflow notify bitfields;
  /// the interface raises a new legacy interrupt only after every one of
  /// those registers has been read, including banks holding no enabled ring.
  /// Per-vector status is cleared explicitly in the clear bitfields. Doing
  /// both is deliberate: the slot abstraction does not expose which interrupt
  /// shape firmware and the kernel chose, and each is harmless to the other.
  func clearControlInterruptStatus() {
    let notifyBanks = (31 + 3 * hopCount) / 32
    for bank in 0..<notifyBanks {
      _ = registers.read32(Usb4Registers.ringNotifyBase + UInt64(bank * 4))
    }
    registers.write32(Usb4Registers.ringInterruptClearBase, 1)
    registers.write32(
      Usb4Registers.ringInterruptClearBase + UInt64((hopCount / 32) * 4),
      UInt32(1) << UInt32(hopCount % 32))
  }

  /// Enable or disable exactly the transmit and receive control-ring bits.
  /// No other rings exist in this driver yet, so the remaining bits are zero.
  func setControlInterruptsEnabled(_ enabled: Bool) {
    let banks = max(1, (2 * hopCount + 31) / 32)
    var masks = [Int: UInt32]()
    if enabled {
      masks[0, default: 0] |= 1
      masks[hopCount / 32, default: 0] |= UInt32(1) << UInt32(hopCount % 32)
    }
    for bank in 0..<banks {
      registers.write32(
        Usb4Registers.ringInterruptBase + UInt64(bank * 4), masks[bank] ?? 0)
    }
  }

  /// Services the fabric when the driver is running. Returns what the round
  /// changed for the log; a suspended or stopped driver leaves the fabric
  /// exactly as it is.
  private func serviceFabric() -> (events: Int, tunnels: Int, dropped: Int)? {
    state.withLock { state in
      guard state.phase == .running else { return nil }
      var now = environment.monotonicMicroseconds()
      let result = channel.service(now: now)
      let established = manager.handle(events: result.plugEvents, now: &now)
      state.servicedInterrupts += 1
      state.droppedFrames += UInt64(result.dropped)
      return (result.plugEvents.count, established.count, result.dropped)
    }
  }

  private func logFabric(_ work: (events: Int, tunnels: Int, dropped: Int)?) {
    if let work, work.events != 0 || work.tunnels != 0 {
      log.write(
        level: .info, category: "fabric",
        message: "plug events \(work.events), tunnels established \(work.tunnels)")
    }
  }

  /// One interrupt round: take the channel's receive frames, answer plug
  /// events through the connection manager, then let the kernel unmask.
  func service() {
    let phase = state.withLock { $0.phase }
    if phase != .removed, phase != .powerless {
      clearControlInterruptStatus()
    }
    let work = serviceFabric()
    if case .failure(let error) = interrupt.complete() {
      log.write(level: .error, category: "interrupt", message: "interrupt not completed: \(error)")
    }
    logFabric(work)
  }

  /// The system left the locked state: approval questions that were deferred
  /// are asked again. Plug events do not repeat by themselves.
  func systemUnlocked() {
    let established = state.withLock { state -> Int in
      guard state.phase == .running else { return 0 }
      var now = environment.monotonicMicroseconds()
      return manager.retryPending(now: &now).count
    }
    if established != 0 {
      log.write(level: .info, category: "fabric", message: "approval retry established \(established)")
    }
  }

  /// The host router stays powered through sleep: it owns wake on cable and
  /// device changes, and its fabric state is the machine's continuity state.
  /// While the driver is suspended interrupt rounds are completed without
  /// touching the fabric; resume services what accumulated.
  func suspend() -> Result<Void, DriverError> {
    state.withLock { state in
      guard state.phase != .removed else { return .failure(.deviceRemoved) }
      guard state.phase == .running else {
        return .failure(.invalidRequest("driver is not running"))
      }
      state.phase = .suspended
      return .success(())
    }
  }

  /// A power state that removes the host interface's power. While the
  /// hardware is still alive the manager tears down every tunnel in force,
  /// so a device router that keeps its own power through the machine's
  /// sleep holds no enabled entries of the machine's tunnels; then the
  /// rings are stopped and every driver-side ring, request and event fact
  /// is forgotten, since none of it describes the interface that comes
  /// back. Interrupt rounds while powerless are completed without touching
  /// hardware that is not there.
  func suspendPowerless() -> Result<Void, DriverError> {
    state.withLock { state in
      guard state.phase != .removed else { return .failure(.deviceRemoved) }
      guard state.phase == .running else {
        return .failure(.invalidRequest("driver is not running"))
      }
      var now = environment.monotonicMicroseconds()
      manager.tearDownForPowerDown(now: &now)
      setControlInterruptsEnabled(false)
      channel.stop()
      channel.resetAfterPowerLoss()
      state.phase = .powerless
      return .success(())
    }
  }

  /// The powerless half of resume. The interface that comes back is fresh
  /// hardware: it is reset again (a warm return may carry a partially
  /// powered host router's leftover state), the control rings are
  /// programmed into it and the fabric is read and connected anew. What
  /// arrived or left while the machine slept needs no events: the fresh
  /// enumeration is the fabric exactly as it is now.
  private func resumePowerless() -> Result<Void, DriverError> {
    state.withLock { state in
      let delay = environment.delay()
      if case .failure(let error) = Self.resetHostInterface(registers: registers, delay: delay) {
        return .failure(error)
      }
      do throws(DriverError) { try channel.start() } catch { return .failure(error) }
      setControlInterruptsEnabled(true)
      var now = environment.monotonicMicroseconds()
      let established = manager.restart(now: &now)
      state.phase = .running
      if !established.isEmpty {
        log.write(
          level: .info, category: "fabric",
          message: "powered resume established \(established.count) tunnels")
      }
      return .success(())
    }
  }

  func resume() -> Result<Void, DriverError> {
    let phase = state.withLock { state -> Phase? in
      guard state.phase != .removed else { return nil }
      guard state.phase == .suspended || state.phase == .powerless else { return nil }
      return state.phase
    }
    guard let phase else {
      return state.withLock { state in
        state.phase == .removed
          ? .failure(.deviceRemoved) : .failure(.invalidRequest("driver is not suspended"))
      }
    }
    if phase == .powerless {
      let result = resumePowerless()
      guard case .success = result else { return result }
    } else {
      state.withLock { state in
        if state.phase == .suspended { state.phase = .running }
      }
    }
    clearControlInterruptStatus()
    logFabric(serviceFabric())
    return .success(())
  }

  func close(removed: Bool, stopHardware: Bool) {
    var wasPowerless = false
    let closeHardware = state.withLock { state -> Bool in
      guard state.phase != .stopped, state.phase != .removed else { return false }
      wasPowerless = state.phase == .powerless
      state.phase = removed ? .removed : .stopped
      return true
    }
    guard closeHardware, stopHardware, !wasPowerless else { return }
    setControlInterruptsEnabled(false)
    channel.stop()
  }

  func summary() -> String {
    state.withLock { state in
      let tunneling = manager.tunneling
      return
        "\(state.phase), routers \(manager.topology.routers.count)"
        + ", inaccessible \(manager.topology.inaccessible.count)"
        + ", usb3 tunnels \(tunneling.usb3Tunnels.count)"
        + ", pcie tunnels \(tunneling.pciTunnels.count)"
        + ", pending approval \(manager.tunnelManager.pendingApproval.count)"
        + ", interrupts \(state.servicedInterrupts), dropped frames \(state.droppedFrames)"
    }
  }
}

/// The driver of a USB4 host router's native host interface. The process's
/// port loop calls `interruptDelivered()` when the key bound for the
/// interface's interrupt arrives, and `systemUnlocked()` when the system
/// leaves the locked state.
public final class Usb4HostDriver: Driver {
  private let environment: any Usb4Environment
  private let port: UInt64
  private let key: UInt64
  private let running = Mutex<Usb4HostCore?>(nil)

  /// `port` is the driver process's completion port and `key` the key its
  /// loop will see for the interface's interrupt.
  public init(environment: any Usb4Environment, port: UInt64, key: UInt64) {
    self.environment = environment
    self.port = port
    self.key = key
  }

  /// The PCI class code of a USB4 host interface: serial bus, USB, USB4.
  static let classCode: UInt64 = 0x0c_03_40

  public static let manifestEntry = DriverManifestEntry(
    name: "Usb4Host", executable: "Usb4Host.Main",
    matchDictionaries: [
      MatchDictionary(forms: [("pci.class", .scalar(.u64(classCode)))], score: 300)!
    ],
    familiesOffered: [], familiesUsed: [],
    power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: ["usb4"]))

  public func probe(node: NodeInfo) async -> ProbeResult {
    node.properties["pci.class"] == .u64(Self.classCode)
      ? .accept(0) : .decline("node is not a USB4 host interface")
  }

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    let node = context.node()
    guard node.properties["pci.class"] == .u64(Self.classCode) else {
      return .failure(.unsupported("node is not a USB4 host interface"))
    }
    guard let slot = context.slot() else {
      return .failure(.invalidRequest("host interface node has no device slot"))
    }
    let backend: any MmioRegisterBackend
    let memory: any UsbDmaMemory
    let interrupt: InterruptSource
    do throws(DriverError) {
      backend = try environment.registers(slot).get()
      memory = try environment.memory(slot).get()
      interrupt = try environment.interrupt(slot).get()
    } catch { return .failure(error) }

    let registers = Usb4MmioRegisterBlock(backend: backend)
    let delay = environment.delay()
    if case .failure(let error) = Usb4HostCore.resetHostInterface(
      registers: registers, delay: delay)
    {
      return .failure(error)
    }
    let capabilities = registers.read32(Usb4Registers.capabilities)
    let hopCount = Int(capabilities & 0x7ff)
    guard hopCount > 0 else {
      return .failure(.deviceNotResponding)
    }
    guard let channel = Usb4ControlChannel(registers: registers, memory: memory) else {
      return .failure(.outOfMemory)
    }
    do throws(DriverError) { try channel.start() } catch { return .failure(error) }

    let manager = Usb4ConnectionManager(
      channel: channel, delay: delay, policy: environment.tunnelPolicy())
    var now = environment.monotonicMicroseconds()
    manager.begin(now: &now)
    let core = Usb4HostCore(
      environment: environment, registers: registers, channel: channel, manager: manager,
      interrupt: interrupt, log: context.log(), hopCount: hopCount)
    if case .failure(let error) = interrupt.bind(port: port, key: key) {
      channel.stop()
      return .failure(error)
    }
    core.setControlInterruptsEnabled(true)
    core.clearControlInterruptStatus()
    context.setProperty(key: "power.wakeCapable", value: .bool(true))
    running.withLock { $0 = core }
    context.log().write(
      level: .info, category: "lifecycle",
      message: "started: " + core.summary() + (restart.map { ", restart \($0.count)" } ?? ""))
    return .success(())
  }

  /// One delivery of the host interface's interrupt.
  public func interruptDelivered() {
    guard let core = running.withLock({ $0 }), core.interrupt.noteDelivery() == .pending
    else { return }
    core.service()
  }

  /// The system left the locked state: PCIe tunnels whose approval could not
  /// be asked while locked are considered again.
  public func systemUnlocked() {
    running.withLock({ $0 })?.systemUnlocked()
  }

  public func stop(reason: StopReason) async -> Result<Void, DriverError> {
    let core = running.withLock { running in
      let core = running
      running = nil
      return core
    }
    core?.close(removed: reason == .removed, stopHardware: reason != .removed)
    return .success(())
  }

  public func suspend(target: NodePowerState) async -> Result<Void, DriverError> {
    guard target != .on else { return .failure(.invalidRequest("on is not a suspended state")) }
    guard let core = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    return target == .off ? core.suspendPowerless() : core.suspend()
  }

  public func resume() async -> Result<Void, DriverError> {
    guard let core = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    return core.resume()
  }

  public func prepareForRemoval() async -> Result<Void, DriverError> {
    running.withLock({ $0 })?.close(removed: true, stopHardware: true)
    return .success(())
  }

  public func diagnostics(topic: String) -> String {
    guard topic == "state", let core = running.withLock({ $0 }) else { return "" }
    return core.summary()
  }
}
