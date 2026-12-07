import TarwinBlockWire

/// DeviceKit supplies ordered BAR access and coherent, retained DMA mappings.
public protocol UFSAccess: AnyObject {
  var barBytes: UInt64 { get }
  func register(_ offset: UInt32) -> UInt32
  func setRegister(_ offset: UInt32, _ value: UInt32)
  func copyToDMA(_ address: UInt64, _ bytes: [UInt8]) -> Bool
  func copyFromDMA(_ address: UInt64, count: Int) -> [UInt8]?
  func acquire()
  func release()
  func nowNs() -> UInt64
  func pause()
}

public enum UFSError: Error, Equatable {
  case configuration, busy, timeout, device, malformed, command, suspended
}

/// The caller must keep the controller and DMA grants isolated until a
/// platform reset and domain drain. A thrown error is not a DMA completion.
public struct UFSStartupQuarantine: Error {
  public let cause: UFSError
  public let stopFailure: UFSError?
}

public struct UFSPages {
  let list: UInt64, command: UInt64
  /// One private 4 KiB command page per legacy transfer-request slot this
  /// composition can use, in slot order. `command` is slot zero's page.
  let commandSlots: [UInt64]
  /// `additionalCommandPages` supplies the pages of slots one and upward.
  /// With none the composition is exactly the original single-slot one.
  public init?(
    transferList: UInt64, command: UInt64, additionalCommandPages: [UInt64] = []
  ) {
    let commands = [command] + additionalCommandPages
    guard additionalCommandPages.count <= 31, transferList != 0,
      commands.allSatisfy({ $0 != 0 && $0 & 4095 == 0 }), transferList & 4095 == 0,
      Set(commands + [transferList]).count == commands.count + 1
    else { return nil }
    list = transferList
    self.command = command
    commandSlots = commands
  }
  func permits(_ a: UInt64, _ n: UInt64) -> Bool {
    guard a != 0, n != 0, n - 1 <= UInt64.max - a else { return false }
    return ([list] + commandSlots).allSatisfy { a >= $0 ? a - $0 >= 4096 : $0 - a >= n }
  }
}

extension Array where Element == UInt8 {
  func be(_ at: Int, _ count: Int) -> UInt64 {
    self[at..<at + count].reduce(0) { ($0 << 8) | UInt64($1) }
  }
  mutating func field(_ at: Int, _ value: UInt64, _ n: Int, big: Bool = false) {
    for i in 0..<n {
      self[at + (big ? n - 1 - i : i)] = UInt8(truncatingIfNeeded: value >> (8 * i))
    }
  }
}

enum Reg {
  static let cap: UInt32 = 0, version: UInt32 = 8, autoHibernate: UInt32 = 0x18,
    status: UInt32 = 0x20,
    interruptEnable: UInt32 = 0x24,
    host: UInt32 = 0x30, enable: UInt32 = 0x34, listBase: UInt32 = 0x50, bell: UInt32 = 0x58,
    listClear: UInt32 = 0x5c, run: UInt32 = 0x60,
    completed: UInt32 = 0x64, uic: UInt32 = 0x90, uicArgument1: UInt32 = 0x94,
    uicArgument2: UInt32 = 0x98, uicArgument3: UInt32 = 0x9c
  // UIC error/link loss, device, UTP, controller, system bus or crypto fault.
  static let faults: UInt32 = 0x71884
}

enum InterruptStatus {
  static let powerMode: UInt32 = 0x10
  static let hibernateExit: UInt32 = 0x20
  static let hibernateEnter: UInt32 = 0x40
  static let linkStartup: UInt32 = 0x100
  static let uicCommandComplete: UInt32 = 0x400
}

enum UICCommand {
  static let dmeGet: UInt32 = 0x01
  static let dmeSet: UInt32 = 0x02
  static let dmePeerGet: UInt32 = 0x03
  static let hibernateEnter: UInt32 = 0x17
  static let hibernateExit: UInt32 = 0x18
}

func mibArgument(_ attribute: UInt32, selector: UInt16 = 0) throws -> UInt32 {
  guard attribute <= 0xffff else { throw UFSError.configuration }
  return attribute << 16 | UInt32(selector)
}

/// Exclusively owns the supplied legacy transfer-request slots in
/// single-doorbell mode. A malformed completion or timeout permanently stops
/// reuse, including reuse of every command page. Flush ordering is enforced
/// one layer above by admitting no other work beside a flush.
final class Transfer {
  struct Active {
    let type: UInt8, lun: UInt8, bytes: UInt64, start: UInt64
  }
  let io: any UFSAccess, pages: UFSPages, timeoutNs: UInt64
  private var active: [Int: Active] = [:]
  private var slots: Int
  private(set) var stopped = false
  private(set) var claimed = false
  /// The serialized driver's best exact link state. Manual transitions update
  /// it only after their final UniPro effect; automatic Hibern8 interrupt
  /// evidence updates it before the next UTP admission or poll.
  private(set) var linkHibern8 = false
  init(_ io: any UFSAccess, _ pages: UFSPages, _ timeout: UInt64) {
    self.io = io
    self.pages = pages
    timeoutNs = timeout
    slots = pages.commandSlots.count
  }
  private var slotMask: UInt32 {
    slots == 32 ? .max : (UInt32(1) << UInt32(slots)) - 1
  }
  private func commandPage(_ slot: Int) -> UInt64 { pages.commandSlots[slot] }
  /// Narrow the usable slots after discovery, while no command is live. A
  /// logical-unit queue depth of zero means the device permits the host's
  /// maximum, so zero is never passed here.
  func limitSlots(_ count: Int) {
    precondition(count > 0 && active.isEmpty)
    slots = min(slots, count)
  }
  func wait(_ probe: () -> Bool) throws {
    let start = io.nowNs()
    while true {
      if io.register(Reg.status) & Reg.faults != 0 { throw UFSError.device }
      if probe() { return }
      guard io.nowNs() &- start < timeoutNs else { throw UFSError.timeout }
      io.pause()
    }
  }

  /// Recovery deliberately polls through the fatal bits that motivated it.
  /// Those bits are evidence for refusing further trust, not proof that the
  /// doorbell-clear or host-enable machinery stopped moving. Each caller still
  /// requires positive terminal evidence before ownership changes hands.
  private func waitForHardwareDuringRecovery(_ probe: () -> Bool) throws {
    let start = io.nowNs()
    while !probe() {
      guard io.nowNs() &- start < timeoutNs else { throw UFSError.timeout }
      io.pause()
    }
  }
  func startLink() throws {
    let cap = io.register(Reg.cap)
    guard timeoutNs > 0, io.barBytes >= 0xa0, io.register(Reg.version) >> 8 == 4,
      cap & (1 << 29) == 0, io.register(Reg.enable) & 1 == 0
    else { throw UFSError.configuration }
    // CAP's low five bits are the zero-based number of legacy transfer
    // request slots. Use no more than the controller says it has, however
    // many command pages the composition supplied.
    slots = min(slots, Int(cap & 31) + 1)
    if cap & (1 << 24) == 0
      && (pages.commandSlots + [pages.list]).contains(where: { $0 > UInt32.max })
    {
      throw UFSError.configuration
    }
    claimed = true
    io.setRegister(Reg.enable, 1)
    try wait { io.register(Reg.enable) & 1 != 0 && io.register(Reg.host) & 8 != 0 }
    try beginLink()
  }

  /// Raise the UniPro link and start the already-programmed transfer list.
  /// This is shared by cold start and fatal-fault recovery; the caller must
  /// already have enabled the host controller and proved its device-present
  /// bit. The list may be published only after the link-startup response has
  /// positive completion evidence.
  private func beginLink() throws {
    io.setRegister(Reg.interruptEnable, 0)
    io.setRegister(Reg.status, 1 << 10)
    for at: UInt32 in [0x94, 0x98, 0x9c] { io.setRegister(at, 0) }
    io.setRegister(Reg.uic, 0x16)
    try wait { io.register(Reg.status) & InterruptStatus.linkStartup != 0 }
    guard io.register(Reg.uicArgument2) & 255 == 0, io.register(Reg.host) & 3 == 3,
      io.register(Reg.bell) == 0, io.register(Reg.run) & 1 == 0
    else { throw UFSError.device }
    io.setRegister(Reg.status, InterruptStatus.linkStartup)
    io.setRegister(Reg.listBase, UInt32(truncatingIfNeeded: pages.list))
    io.setRegister(Reg.listBase + 4, UInt32(pages.list >> 32))
    io.setRegister(Reg.run, 1)
    try wait { io.register(Reg.run) & 1 == 1 }
  }

  /// Consume automatic Hibern8 entry/exit evidence before ordinary UTP use.
  /// Manual power transitions clear their own effects atomically at success;
  /// observing both directions together is ambiguous ordering evidence and
  /// closes the transport rather than guessing which state is current.
  private func observeAutomaticHibern8() throws {
    let bits = io.register(Reg.status)
      & (InterruptStatus.hibernateEnter | InterruptStatus.hibernateExit)
    guard bits != 0 else { return }
    guard bits & InterruptStatus.hibernateEnter == 0
      || bits & InterruptStatus.hibernateExit == 0
    else {
      stopped = true
      throw UFSError.malformed
    }
    linkHibern8 = bits & InterruptStatus.hibernateEnter != 0
    io.setRegister(Reg.status, bits)
  }

  /// Send one ordinary UIC command and wait for UIC command completion.
  /// Every argument register is written even when its value is zero, so no
  /// stale attribute, selector or value can leak into this command. A result
  /// outside the architectural one-byte result field is malformed controller
  /// evidence; a nonzero architectural refusal leaves the link usable.
  @discardableResult
  private func uicCommand(opcode: UInt32, argument1: UInt32 = 0, argument3: UInt32 = 0) throws
    -> UInt32
  {
    guard !stopped, active.isEmpty else { throw UFSError.busy }
    try observeAutomaticHibern8()
    guard !linkHibern8 else { throw UFSError.suspended }
    guard io.register(Reg.status) & Reg.faults == 0,
      io.register(Reg.host) & 0xb == 0xb
    else {
      stopped = true
      throw UFSError.device
    }
    io.setRegister(Reg.status, InterruptStatus.uicCommandComplete)
    io.setRegister(Reg.uicArgument1, argument1)
    io.setRegister(Reg.uicArgument2, 0)
    io.setRegister(Reg.uicArgument3, argument3)
    io.setRegister(Reg.uic, opcode)
    do {
      try wait { io.register(Reg.status) & InterruptStatus.uicCommandComplete != 0 }
    } catch {
      // The command may still be in flight. Neither the link nor the encoded
      // attribute mutation has a positive terminal owner after a timeout.
      stopped = true
      throw error
    }
    let result = io.register(Reg.uicArgument2)
    let value = io.register(Reg.uicArgument3)
    io.setRegister(Reg.status, InterruptStatus.uicCommandComplete)
    guard result & 0xffff_ff00 == 0 else {
      stopped = true
      throw UFSError.malformed
    }
    guard result == 0 else { throw UFSError.command }
    return value
  }

  /// Execute a UIC power-control primitive and wait both for its command
  /// completion and for the final UniPro effect bit. The latter is essential:
  /// DME_HIBERNATE_ENTER/EXIT and PA_PWRMODE are not complete merely because
  /// the local command doorbell has been accepted.
  private func uicPowerControl(
    opcode: UInt32, argument1: UInt32 = 0, argument3: UInt32 = 0, effect: UInt32
  ) throws {
    guard !stopped, active.isEmpty else { throw UFSError.busy }
    try observeAutomaticHibern8()
    // Automatic Hibern8 evidence serialized just before this primitive can
    // already prove the requested final state. Issuing the opposite-direction
    // manual command in that case would create exactly the ordering ambiguity
    // the serialized state exists to prevent.
    if opcode == UICCommand.hibernateEnter && linkHibern8 { return }
    if opcode == UICCommand.hibernateExit && !linkHibern8 { return }
    guard io.register(Reg.status) & Reg.faults == 0,
      io.register(Reg.host) & 0xb == 0xb
    else {
      stopped = true
      throw UFSError.device
    }
    // Before a new request the power-mode-change result must be idle or a
    // previously successful local transition. Busy or terminal error states
    // are not safe evidence on which to stack another transition.
    let initialPowerStatus = (io.register(Reg.host) >> 8) & 7
    guard initialPowerStatus == 0 || initialPowerStatus == 1 else {
      stopped = true
      throw UFSError.device
    }
    io.setRegister(Reg.status, effect | InterruptStatus.uicCommandComplete)
    io.setRegister(Reg.uicArgument1, argument1)
    io.setRegister(Reg.uicArgument2, 0)
    io.setRegister(Reg.uicArgument3, argument3)
    io.setRegister(Reg.uic, opcode)

    let start = io.nowNs()
    var commandComplete = false
    var effectComplete = false
    while true {
      if io.register(Reg.status) & Reg.faults != 0 {
        stopped = true
        throw UFSError.device
      }
      let interrupts = io.register(Reg.status)
      if interrupts & InterruptStatus.uicCommandComplete != 0, !commandComplete {
        commandComplete = true
        let result = io.register(Reg.uicArgument2)
        guard result & 0xffff_ff00 == 0 else {
          stopped = true
          throw UFSError.malformed
        }
        // An architectural UIC refusal is exact pre-change evidence. It is
        // safe to continue using the link in its previous mode.
        guard result == 0 else {
          io.setRegister(Reg.status, InterruptStatus.uicCommandComplete)
          throw UFSError.command
        }
      }
      effectComplete = effectComplete || interrupts & effect != 0
      if commandComplete && effectComplete { break }
      guard io.nowNs() &- start < timeoutNs else {
        stopped = true
        throw UFSError.timeout
      }
      io.pause()
    }
    let powerStatus = (io.register(Reg.host) >> 8) & 7
    io.setRegister(Reg.status, effect | InterruptStatus.uicCommandComplete)
    // PWR_LOCAL is the only successful terminal power-mode-change status.
    // PWR_OK means no final local transition happened; every higher value is
    // busy/capability/fatal evidence. In either case the current link mode is
    // not positive enough for further UTP ownership.
    guard powerStatus == 1 else {
      stopped = true
      throw UFSError.device
    }
  }

  /// Read a local or peer MIB attribute through DME_GET or DME_PEER_GET.
  /// The returned argument-three word is the complete attribute value.
  func dmeGet(_ attribute: UInt32, selector: UInt16 = 0, peer: Bool = false) throws -> UInt32 {
    try uicCommand(
      opcode: peer ? UICCommand.dmePeerGet : UICCommand.dmeGet,
      argument1: mibArgument(attribute, selector: selector))
  }

  /// Write a local MIB attribute through DME_SET. This ordinary command is
  /// used for configuration attributes; PA_PWRMODE itself goes through
  /// `uicPowerControl` because its final effect is asynchronous.
  func dmeSet(_ attribute: UInt32, value: UInt32, selector: UInt16 = 0) throws {
    _ = try uicCommand(
      opcode: UICCommand.dmeSet, argument1: mibArgument(attribute, selector: selector),
      argument3: value)
  }

  /// Program the auto-Hibern8 idle timer. The register write is exact and
  /// read back; software never assumes support merely because the register
  /// accepts a value.
  func configureAutoHibern8(_ setting: UFSAutoHibern8) throws {
    guard !stopped else { throw UFSError.device }
    guard io.register(Reg.cap) & (1 << 23) != 0 else { throw UFSError.configuration }
    io.setRegister(Reg.autoHibernate, setting.registerValue)
    guard io.register(Reg.autoHibernate) == setting.registerValue else {
      stopped = true
      throw UFSError.device
    }
  }

  /// Enter Hibern8 only when no UTP command is live. Successful completion
  /// means the final host/device link effect, not just local UIC acceptance.
  func enterHibern8() throws {
    guard !linkHibern8 else { return }
    try uicPowerControl(opcode: UICCommand.hibernateEnter, effect: InterruptStatus.hibernateEnter)
    linkHibern8 = true
  }

  /// Exit Hibern8. This is the one UIC primitive valid while the serialized
  /// link state is Hibern8; ordinary UTP and DME operations remain suspended
  /// until its final exit effect is observed.
  func exitHibern8() throws {
    guard linkHibern8 else { return }
    try uicPowerControl(opcode: UICCommand.hibernateExit, effect: InterruptStatus.hibernateExit)
    linkHibern8 = false
  }

  /// Reset the host controller after a fatal fault while preserving exact DMA
  /// ownership evidence. Live transfer slots are first cleared through UTRLCLR
  /// while the transfer list is still running: UFSHCI's positive-clearing
  /// register uses a zero bit to select the slot and requires the controller
  /// to drop its doorbell bit immediately. Only after every active doorbell is
  /// observed clear does software consider the hardware's DMA ownership ended;
  /// responses are never inspected because their command outcomes are exactly
  /// what replay must resolve. The controller is then stopped, disabled and
  /// re-enabled before a fresh link startup. A timeout anywhere leaves the
  /// transport stopped: guessing that a slot is free is how reset recovery
  /// becomes double DMA ownership.
  func resetForFatalRecovery() throws {
    guard claimed else { throw UFSError.configuration }
    var activeMask: UInt32 = 0
    for slot in active.keys { activeMask |= UInt32(1) << UInt32(slot) }
    if activeMask != 0 {
      guard io.register(Reg.run) & 1 == 1 else {
        stopped = true
        throw UFSError.device
      }
      io.setRegister(Reg.listClear, ~activeMask)
      do {
        try waitForHardwareDuringRecovery { io.register(Reg.bell) & activeMask == 0 }
      } catch {
        stopped = true
        throw error
      }
      // The doorbell bits are positive hardware evidence that every selected
      // slot's resources are free. Stale completion bits do not reacquire DMA
      // ownership and are cleared after the list is stopped below.
      active.removeAll(keepingCapacity: true)
    }

    io.setRegister(Reg.run, 0)
    do {
      try waitForHardwareDuringRecovery {
        io.register(Reg.run) & 1 == 0 && io.register(Reg.bell) & slotMask == 0
      }
    } catch {
      stopped = true
      throw error
    }
    guard io.register(Reg.bell) & ~slotMask == 0,
      io.register(Reg.completed) & ~slotMask == 0
    else {
      stopped = true
      throw UFSError.malformed
    }
    let staleCompletions = io.register(Reg.completed) & slotMask
    if staleCompletions != 0 {
      io.setRegister(Reg.completed, staleCompletions)
      do {
        try waitForHardwareDuringRecovery { io.register(Reg.completed) & slotMask == 0 }
      } catch {
        stopped = true
        throw error
      }
    }

    io.setRegister(Reg.enable, 0)
    do {
      try waitForHardwareDuringRecovery { io.register(Reg.enable) & 1 == 0 }
    } catch {
      stopped = true
      throw error
    }
    io.setRegister(Reg.enable, 1)
    do {
      try waitForHardwareDuringRecovery {
        io.register(Reg.enable) & 1 != 0 && io.register(Reg.host) & 8 != 0
      }
    } catch {
      stopped = true
      throw error
    }
    // A host-controller reset that cannot clear its fatal interrupt evidence
    // has not reset the faulting machinery far enough to own new DMA.
    guard io.register(Reg.status) & Reg.faults == 0 else {
      stopped = true
      throw UFSError.device
    }
    linkHibern8 = false
    stopped = false
    do { try beginLink() } catch {
      stopped = true
      throw error
    }
  }

  /// Apply a complete UniPro PA power configuration in specification order.
  /// Configuration attributes are written first and cannot affect the live
  /// mode until the final PA_PWRMODE power-control primitive succeeds.
  func changeLinkPowerMode(_ mode: UFSLinkPowerMode) throws {
    guard !linkHibern8 else { throw UFSError.suspended }
    try dmeSet(UFSMibAttribute.rxGear, value: UInt32(mode.receiveGear))
    try dmeSet(UFSMibAttribute.activeRxDataLanes, value: UInt32(mode.receiveLanes))
    try dmeSet(
      UFSMibAttribute.rxTermination, value: mode.receivePower.highSpeed ? 1 : 0)
    try dmeSet(UFSMibAttribute.txGear, value: UInt32(mode.transmitGear))
    try dmeSet(UFSMibAttribute.activeTxDataLanes, value: UInt32(mode.transmitLanes))
    try dmeSet(
      UFSMibAttribute.txTermination, value: mode.transmitPower.highSpeed ? 1 : 0)
    if let series = mode.highSpeedSeries {
      try dmeSet(UFSMibAttribute.hsSeries, value: UInt32(series.rawValue))
    }
    // UniPro's default power-mode timeout userdata. These attributes are part
    // of the mode contract; omitting them leaves peer timers from an older
    // mode in force under a new gear or lane shape.
    try dmeSet(UFSMibAttribute.powerModeUserData0, value: 8191)
    try dmeSet(UFSMibAttribute.powerModeUserData1, value: 65535)
    try dmeSet(UFSMibAttribute.powerModeUserData2, value: 32767)
    try dmeSet(UFSMibAttribute.powerModeUserData3, value: 8191)
    try dmeSet(UFSMibAttribute.powerModeUserData4, value: 65535)
    try dmeSet(UFSMibAttribute.powerModeUserData5, value: 32767)
    try dmeSet(UFSMibAttribute.localFC0ProtectionTimeout, value: 8191)
    try dmeSet(UFSMibAttribute.localTC0ReplayTimeout, value: 65535)
    try dmeSet(UFSMibAttribute.localAFC0RequestTimeout, value: 32767)
    try uicPowerControl(
      opcode: UICCommand.dmeSet,
      argument1: mibArgument(UFSMibAttribute.paPowerMode),
      argument3: mode.paPowerModeValue,
      effect: InterruptStatus.powerMode)
  }

  /// Probe the maximum interoperable link mode using the same direction
  /// rule as the UniPro endpoint ownership contract: the local receive limit
  /// configures host reception, while the peer's receive limit configures
  /// host transmission. Asymmetric connected lanes are malformed firmware or
  /// link evidence rather than a mode this driver may invent.
  func probeMaximumLinkPowerMode() throws -> UFSLinkPowerMode {
    let receiveLanes = try dmeGet(UFSMibAttribute.connectedRxDataLanes)
    let transmitLanes = try dmeGet(UFSMibAttribute.connectedTxDataLanes)
    guard receiveLanes == transmitLanes, (1...2).contains(receiveLanes) else {
      throw UFSError.malformed
    }

    var receivePower = UFSLinkLanePower.fast
    var receiveGear = try dmeGet(UFSMibAttribute.maxRxHsGear)
    if receiveGear == 0 {
      receiveGear = try dmeGet(UFSMibAttribute.maxRxPwmGear)
      receivePower = .slow
    }

    var transmitPower = UFSLinkLanePower.fast
    var transmitGear = try dmeGet(UFSMibAttribute.maxRxHsGear, peer: true)
    if transmitGear == 0 {
      transmitGear = try dmeGet(UFSMibAttribute.maxRxPwmGear, peer: true)
      transmitPower = .slow
    }

    guard receiveGear != 0, transmitGear != 0, receiveGear <= 255, transmitGear <= 255,
      let mode = UFSLinkPowerMode(
        receiveGear: UInt8(receiveGear), transmitGear: UInt8(transmitGear),
        receiveLanes: UInt8(receiveLanes), transmitLanes: UInt8(transmitLanes),
        receivePower: receivePower, transmitPower: transmitPower,
        highSpeedSeries: receivePower.highSpeed || transmitPower.highSpeed ? .b : nil)
    else { throw UFSError.malformed }
    return mode
  }

  @discardableResult
  func submit(_ req: [UInt8], expect: UInt8, spans: [BlockDmaVector] = []) throws -> Int {
    try post(req, expect: expect, spans: spans)
  }
  /// Publish one request on a free legacy slot and answer its slot number.
  /// Each slot owns an independent descriptor and command page, so completed
  /// work awaiting a client poll never serializes publication on the others.
  private func post(
    _ req: [UInt8], expect: UInt8, spans: [BlockDmaVector], controlData: [UInt8]? = nil
  ) throws -> Int {
    guard !stopped else { throw UFSError.device }
    try observeAutomaticHibern8()
    guard !linkHibern8 else { throw UFSError.suspended }
    guard active.count < slots else { throw UFSError.busy }
    // The transport assigns the task tag. In legacy slot mode a request's
    // tag is its slot, so concurrent commands can never share tag zero.
    guard req.count == 32, req[3] == 0, spans.count <= 32,
      controlData == nil || spans.isEmpty
    else {
      throw UFSError.configuration
    }
    guard io.register(Reg.status) & Reg.faults == 0,
      io.register(Reg.run) & 1 == 1, io.register(Reg.host) & 3 == 3
    else {
      stopped = true
      throw UFSError.device
    }
    let bell = io.register(Reg.bell), completed = io.register(Reg.completed)
    guard bell & ~slotMask == 0, completed & ~slotMask == 0 else {
      stopped = true
      throw UFSError.malformed
    }
    var chosen: Int?
    for slot in 0..<slots {
      let bit = UInt32(1) << UInt32(slot)
      if active[slot] != nil { continue }
      // The startup inventory was empty. A bit in a slot this driver never
      // published is foreign hardware evidence, never a slot to reuse.
      guard bell & bit == 0, completed & bit == 0 else {
        stopped = true
        throw UFSError.malformed
      }
      if chosen == nil { chosen = slot }
    }
    guard let slot = chosen else { throw UFSError.busy }
    let command = commandPage(slot)
    var wire = req
    wire[3] = UInt8(slot)
    var transferSpans = spans
    if let controlData {
      transferSpans = [
        BlockDmaVector(address: command + 2048, bytes: UInt32(controlData.count))
      ]
    }
    var desc = [UInt8](repeating: 0, count: 32)
    desc[3] = 0x11 | (wire[1] & 0x60) >> 4  // command type, interrupt, data direction
    desc[8] = 15
    desc.field(16, command, 8)
    desc.field(24, 128, 2)
    desc.field(26, 128, 2)  // 512-byte response at byte 512
    desc.field(28, UInt64(transferSpans.count), 2)
    desc.field(30, 256, 2)
    var prdt = [UInt8](repeating: 0, count: 16 * transferSpans.count)
    for (i, v) in transferSpans.enumerated() {
      guard v.address & 3 == 0, v.bytes & 3 == 0, v.bytes > 0, v.bytes <= 262144,
        controlData != nil
          ? transferSpans.count == 1 && v.address == command + 2048 && v.bytes <= 2048
          : pages.permits(v.address, UInt64(v.bytes)),
        io.register(Reg.cap) & (1 << 24) != 0 || v.address + UInt64(v.bytes - 1) <= UInt32.max
      else { throw UFSError.configuration }
      prdt.field(i * 16, v.address, 8)
      prdt.field(i * 16 + 12, UInt64(v.bytes - 1), 4)
    }
    if let controlData {
      guard io.copyToDMA(command + 2048, controlData) else { throw UFSError.configuration }
    }
    guard io.copyToDMA(command, wire),
      io.copyToDMA(command + 512, .init(repeating: 0, count: 512)),
      prdt.isEmpty || io.copyToDMA(command + 1024, prdt),
      io.copyToDMA(pages.list + UInt64(slot * 32), desc)
    else { throw UFSError.configuration }
    active[slot] = Active(type: expect, lun: req[2], bytes: wire.be(12, 4), start: io.nowNs())
    io.release()
    io.setRegister(Reg.bell, UInt32(1) << UInt32(slot))
    return slot
  }
  /// Poll every live legacy slot once. Completion order is hardware order
  /// as far as the register bits expose it; the block layer keys completions
  /// by request identifier rather than requiring submission order.
  func poll() throws -> (slot: Int, response: [UInt8])? {
    guard !stopped else { throw UFSError.device }
    try observeAutomaticHibern8()
    if linkHibern8 {
      // Hibern8 during live UTP work is contradictory device behavior: the
      // completion or loss of that work can no longer be owned exactly.
      if active.isEmpty { return nil }
      stopped = true
      throw UFSError.malformed
    }
    guard !active.isEmpty else { return nil }
    guard io.register(Reg.status) & Reg.faults == 0, io.register(Reg.host) & 3 == 3,
      io.register(Reg.run) & 1 == 1
    else {
      stopped = true
      throw UFSError.device
    }
    let bell = io.register(Reg.bell), completed = io.register(Reg.completed)
    guard bell & ~slotMask == 0, completed & ~slotMask == 0 else {
      stopped = true
      throw UFSError.malformed
    }
    // The startup inventory was empty. Before trusting any completion,
    // every inactive slot must still be free of foreign hardware evidence.
    for slot in 0..<slots where active[slot] == nil {
      let bit = UInt32(1) << UInt32(slot)
      guard bell & bit == 0, completed & bit == 0 else {
        stopped = true
        throw UFSError.malformed
      }
    }
    var expired = false
    for slot in 0..<slots {
      guard let a = active[slot] else { continue }
      let bit = UInt32(1) << UInt32(slot)
      if bell & bit != 0 {
        if io.nowNs() &- a.start >= timeoutNs { expired = true }
        continue
      }
      guard completed & bit != 0 else {
        stopped = true
        throw UFSError.malformed
      }
      io.acquire()
      let command = commandPage(slot)
      guard let status = io.copyFromDMA(pages.list + UInt64(slot * 32) + 8, count: 4),
        status.count == 4, status[0] & 15 == 0,
        let r = io.copyFromDMA(command + 512, count: 512), r.count == 512, r[0] == a.type,
        r[2] == a.lun, r[3] == UInt8(slot),
        r[8] == 0, r.be(10, 2) <= 480,
        a.type != 0x20 || r.be(10, 2) == 0,
        a.type != 0x21 || validSCSIResponse(r, expectedBytes: a.bytes)
      else {
        stopped = true
        throw UFSError.malformed
      }
      active.removeValue(forKey: slot)
      io.setRegister(Reg.completed, bit)
      io.setRegister(Reg.status, 1)
      return (slot, r)
    }
    if expired {
      stopped = true
      throw UFSError.timeout
    }
    return nil
  }
  private func validSCSIResponse(_ r: [UInt8], expectedBytes: UInt64) -> Bool {
    let residual = r.be(12, 4)
    let flags = r[1] & 0x60
    // Underflow is a possible short command; overflow is never safe for
    // the bounded DMA grants advertised by this driver.
    guard flags == 0 && residual == 0 || flags == 0x20 && residual > 0 && residual <= expectedBytes,
      r[6] <= 1
    else { return false }
    switch r[7] {
    case 0x00, 0x02, 0x04, 0x08, 0x10, 0x14, 0x18, 0x22, 0x28, 0x30, 0x40: break
    default: return false
    }
    let length = r.be(10, 2)
    if length == 0 || length == 2 + r.be(32, 2) { return true }
    // Some targets reserve a zero-filled sense area even on GOOD, notably
    // the q35 reporting LU. It contains no sense bytes to interpret.
    return r[6] == 0 && r[7] == 0 && length >= 2
      && r[32..<(32 + Int(length))].allSatisfy { $0 == 0 }
  }
  func sync(_ req: [UInt8], expect: UInt8) throws -> [UInt8] {
    try submit(req, expect: expect)
    return try collect()
  }
  private func collect() throws -> [UInt8] {
    while true {
      if let answer = try poll() { return answer.response }
      io.pause()
    }
  }
  // Controller discovery reads into an otherwise unused slice of the private
  // command page of whichever slot carries the command, after the response
  // and every possible PRD entry.
  /// Data-out through the same private slice (UNMAP's parameter list). The
  /// exact bytes the device consumes are written before publication; no
  /// client buffer is mapped and nothing but the PRD byte count is readable.
  @discardableResult
  func submitControl(lun: UInt8, cdb: [UInt8], dataOut: [UInt8]) throws -> Int {
    guard !dataOut.isEmpty, dataOut.count <= 2048, dataOut.count & 3 == 0 else {
      throw UFSError.configuration
    }
    return try post(
      scsiRequest(lun: lun, cdb: cdb, bytes: UInt32(dataOut.count), read: false), expect: 0x21,
      spans: [], controlData: dataOut)
  }
  func readControl(lun: UInt8, cdb: [UInt8], bytes: UInt32) throws -> (
    response: [UInt8], data: [UInt8]
  ) {
    guard bytes > 0, bytes <= 2048, bytes & 3 == 0 else { throw UFSError.configuration }
    let slot = try post(
      scsiRequest(lun: lun, cdb: cdb, bytes: bytes, read: true), expect: 0x21,
      spans: [], controlData: [UInt8](repeating: 0, count: Int(bytes)))
    let response = try collect()
    let address = commandPage(slot) + 2048
    guard let data = io.copyFromDMA(address, count: Int(bytes)), data.count == Int(bytes) else {
      throw UFSError.device
    }
    return (response, data)
  }
  func stop() throws {
    guard !stopped, active.isEmpty else { throw UFSError.busy }
    try observeAutomaticHibern8()
    guard !linkHibern8 else { throw UFSError.suspended }
    stopped = true
    guard io.register(Reg.status) & Reg.faults == 0, io.register(Reg.bell) == 0,
      io.register(Reg.completed) == 0
    else { throw UFSError.device }
    io.setRegister(Reg.run, 0)
    try wait { io.register(Reg.run) & 1 == 0 && io.register(Reg.bell) == 0 }
    io.setRegister(Reg.enable, 0)
    try wait { io.register(Reg.enable) & 1 == 0 }
  }
}
