// §24 machine runtime: the serialized ownership point that connects the
// hypervisor's stopped-vCPU exits to tvmm's PCI machine and platform control
// planes. It deliberately does not link tarwin-hv's kernel internals. The
// native backend adapts the §23 syscall ABI to TvmmCpuBackend; hosted tests use
// the same boundary. Unsupported architectural services fail closed rather
// than receiving invented answers.

public enum TvmmCpuExitReason: Equatable, Sendable {
  case mmio
  case portIo
  case hypercall
  case systemRegister
  case wait
  case exception
  case debug
  case shutdown
  case reset
  case canceled
}

public enum TvmmHypercallKind: Equatable, Sendable {
  case hvc
  case vmcall
  case vmmcall
  case sbiEcall
}

public struct TvmmHypercallExit: Equatable, Sendable {
  public let kind: TvmmHypercallKind
  public let immediate: UInt64
  public let aarch32: Bool

  public init?(kind: TvmmHypercallKind, immediate: UInt64, aarch32: Bool) {
    guard immediate <= 0xffff else { return nil }
    if kind != .hvc {
      guard immediate == 0, !aarch32 else { return nil }
    }
    self.kind = kind
    self.immediate = immediate
    self.aarch32 = aarch32
  }
}

public struct TvmmPortIOExit: Equatable, Sendable {
  public let port: UInt16
  public let width: UInt8
  public let input: Bool
  public let string: Bool
  public let repeated: Bool
  public let immediatePort: Bool
  public let count: UInt64
  public let memoryAddress: UInt64
  public let data: UInt64

  public init?(
    port: UInt16, width: UInt8, input: Bool, string: Bool, repeated: Bool,
    immediatePort: Bool, count: UInt64, memoryAddress: UInt64, data: UInt64
  ) {
    guard width == 1 || width == 2 || width == 4, count != 0,
      string || memoryAddress == 0, !immediatePort || port <= 0xff,
      !input || data == 0, !string || data == 0, string || count == 1,
      !(string && immediatePort)
    else { return nil }
    self.port = port
    self.width = width
    self.input = input
    self.string = string
    self.repeated = repeated
    self.immediatePort = immediatePort
    self.count = count
    self.memoryAddress = memoryAddress
    self.data = data
  }
}

/// One stopped-vCPU exit in the shape §23.3 defines. This is a transport
/// representation only: servicing uses the serialized backend object for the
/// same vCPU, so a completion cannot be applied to a later or different exit.
public struct TvmmCpuExit: Equatable, Sendable {
  public let reason: TvmmCpuExitReason
  public let address: UInt64
  public let width: UInt64
  public let write: Bool
  public let data: UInt64
  public let registerIndex: UInt64
  public let portIO: TvmmPortIOExit?
  public let hypercall: TvmmHypercallExit?

  public init?(
    reason: TvmmCpuExitReason, address: UInt64, width: UInt64, write: Bool,
    data: UInt64, registerIndex: UInt64,
    portIO: TvmmPortIOExit? = nil, hypercall: TvmmHypercallExit? = nil
  ) {
    guard (portIO == nil) == (reason != .portIo),
      (hypercall == nil) == (reason != .hypercall)
    else { return nil }
    if let portIO {
      guard UInt64(portIO.port) == address, UInt64(portIO.width) == width,
        portIO.input != write, portIO.input || portIO.string || portIO.data == data
      else { return nil }
    }
    self.reason = reason
    self.address = address
    self.width = width
    self.write = write
    self.data = data
    self.registerIndex = registerIndex
    self.portIO = portIO
    self.hypercall = hypercall
  }
}

/// Backend boundary implemented by the owner of one vCPU handle. Every method
/// is called on tvmm's serialized machine lane and applies to the stopped exit
/// currently being serviced. False means no completion or power transition was
/// committed; partial vCPU-register or entry state is backend corruption.
public protocol TvmmCpuBackend: AnyObject {
  func integerRegister(_ index: Int) -> UInt64?
  func writeIntegerRegister(_ index: Int, value: UInt64) -> Bool

  /// Complete an MMIO load by storing the exact low-width value in the exit's
  /// target register and advancing the stopped instruction. The backend owns
  /// architecture-specific sign extension and PC advancement because those are
  /// facts of the trapped instruction, not of the device transaction.
  func completeMmioRead(register: Int, width: Int, value: UInt64) -> Bool
  /// Complete a retired MMIO store and advance the trapped instruction.
  func completeMmioWrite(width: Int, data: UInt64) -> Bool

  func completePortInput(port: UInt16, width: Int, value: UInt64) -> Bool
  func completePortOutput(port: UInt16, width: Int, data: UInt64) -> Bool

  /// Publish the hypercall's architectural return value and resume after the
  /// trapped call instruction. For aarch64 SMCCC this is x0.
  func completeHypercall(returnValue: UInt64) -> Bool

  /// Start this vCPU at one already validated firmware entry with its opaque
  /// architecture context. Used only for a CPU that is present and off.
  func start(entry: UInt64, context: UInt64) -> Bool
  /// Quiesce this vCPU after CPU_OFF. Successful CPU_OFF has no architectural
  /// return; the machine may restart it only through CPU_ON.
  func stop() -> Bool
}

public enum TvmmMachineFault: Equatable, Sendable {
  case unknownCpu(Int)
  case invalidMmioAccess(address: UInt64, width: UInt64)
  case unmappedMmio(address: UInt64, width: UInt64, write: Bool)
  case ambiguousMmio(address: UInt64, width: UInt64)
  case deviceMmioFailure(address: UInt64, width: UInt64, write: Bool)
  case completionFailure
  case missingRegisterBank
  case unsupportedPortIO(port: UInt64, string: Bool)
  case unsupportedHypercall(TvmmHypercallKind)
  case unsupportedSystemRegister(address: UInt64, write: Bool)
  case unexpectedExit(TvmmCpuExitReason)
}

public enum TvmmExitAction: Equatable, Sendable {
  /// The stopped vCPU was completed successfully and may be entered again.
  case resume
  /// The guest executed wait-for-interrupt with nothing pending. The outer
  /// loop decides whether the machine is still running; if it is, it enters
  /// the vCPU again and the kernel holds that entry until its interrupt
  /// controller has something for the guest or an exit is requested. The
  /// interrupts and timers are the kernel's (section 23.4), so only it
  /// knows when the wait is over.
  case park
  /// CPU_OFF committed. The backend has already quiesced this vCPU.
  case stoppedCpu(Int)
  /// A canceled run did not enter or complete guest work.
  case canceled(Int)
  case shutdown
  /// Architectural warm reset. Type zero/cookie zero is legacy SYSTEM_RESET
  /// or a hypervisor-reported reset request; SYSTEM_RESET2 preserves both.
  case reset(type: UInt32, cookie: UInt64)
  /// No honest completion exists. The machine owner must stop the VM rather
  /// than retry an access whose device or completion state is uncertain.
  case fault(TvmmMachineFault)
}

private func tvmmAccessWidth(_ width: UInt64) -> Int? {
  guard width != 0, width <= 8, width & (width - 1) == 0 else { return nil }
  return Int(width)
}

private func tvmmMask(width: Int) -> UInt64 {
  UInt64.max >> (64 - width * 8)
}

/// One coherent virtual machine's exit-dispatch state. Memory and MMIO
/// apertures are admitted together here even though the same facts are also
/// published in firmware: a device-tree edit can never make the runtime decode
/// RAM as a device or make two machine windows alias.
public final class TvmmMachineRuntime {
  public let topology: MachineCpuTopology
  public let ram: GuestAperture
  public let ecam: GuestAperture
  public let pciMemory: GuestAperture
  public let bridge: VirtioPCIBridge
  public private(set) var psci: ArmPsciMachine?
  /// rv64: the SBI 2.0 hart/system power-control plane the hypervisor's
  /// VS-mode ECALL exits are dispatched to.
  public private(set) var rvSbi: RvSbiMachine?
  /// x64: the ACPI power-control registers the firmware tables publish.
  /// Without them the machine has no port-I/O device at all.
  public let power: TvmmX64PowerControl?
  /// The machine's virtual TPM, at `TvmmTpmWindow.aperture`.
  public let tpm: TvmmTpmWindow?
  /// x64: the I/O APIC and the event registers (VM-063), at
  /// `TvmmX64Events.ioApic` and `.registers`. A machine without them has
  /// no processor hot-plug.
  public let events: TvmmX64Events?

  private var cpus: [(any TvmmCpuBackend)?]

  public init?(
    topology: MachineCpuTopology,
    ram: GuestAperture,
    ecam: GuestAperture,
    pciMemory: GuestAperture,
    executable: [GuestAperture],
    bridge: VirtioPCIBridge,
    bootCpus: [any TvmmCpuBackend],
    power: TvmmX64PowerControl? = nil,
    tpm: TvmmTpmWindow? = nil,
    events: TvmmX64Events? = nil
  ) {
    let tpmWindow = TvmmTpmWindow.aperture
    let fixed = [TvmmX64Events.ioApic, TvmmX64Events.registers]
    guard power == nil || topology.architecture == .x64,
      events == nil
        || (topology.architecture == .x64 && events?.processorLimit == topology.maximumCount
          && (0..<topology.maximumCount).allSatisfy {
            events?.processorIsPresent($0) == ($0 < topology.bootCount)
          }
          && events?.pciPresentMask == bridge.presentSlotMask
          && fixed.allSatisfy { window in
            !machineAperturesOverlap(ram, window) && !machineAperturesOverlap(ecam, window)
              && !machineAperturesOverlap(pciMemory, window)
              && !(bridge.window.map { machineAperturesOverlap($0, window) } ?? false)
          }),
      tpm == nil
        || (!machineAperturesOverlap(ram, tpmWindow) && !machineAperturesOverlap(ecam, tpmWindow)
          && !machineAperturesOverlap(pciMemory, tpmWindow)
          && !(bridge.window.map { machineAperturesOverlap($0, tpmWindow) } ?? false)),
      topology.identifiersAreUnique(), bootCpus.count == topology.bootCount,
      machineApertureValid(ram), machineApertureValid(ecam),
      machineApertureValid(pciMemory), ecam.length == 1 << 20,
      pciMemory.base == bridge.aperture.base,
      pciMemory.length == bridge.aperture.length,
      !machineAperturesOverlap(ram, ecam), !machineAperturesOverlap(ram, pciMemory),
      !machineAperturesOverlap(ecam, pciMemory),
      bridge.window.map({ machineApertureValid($0) && !machineAperturesOverlap(ram, $0) }) ?? true
    else { return nil }

    var owners = Set<ObjectIdentifier>()
    for backend in bootCpus {
      guard owners.insert(ObjectIdentifier(backend)).inserted else { return nil }
    }

    self.topology = topology
    self.ram = ram
    self.ecam = ecam
    self.pciMemory = pciMemory
    self.bridge = bridge
    self.power = power
    self.tpm = tpm
    self.events = events
    cpus = [(any TvmmCpuBackend)?](repeating: nil, count: topology.maximumCount)
    for (index, backend) in bootCpus.enumerated() { cpus[index] = backend }

    switch topology.architecture {
    case .aarch64:
      guard let control = ArmPsciMachine(topology: topology, executable: executable)
      else { return nil }
      psci = control
      rvSbi = nil
    case .rv64:
      guard let control = RvSbiMachine(topology: topology, executable: executable)
      else { return nil }
      psci = nil
      rvSbi = control
    case .x64:
      psci = nil
      rvSbi = nil
    }
  }

  public func cpuIsInstalled(_ index: Int) -> Bool {
    index >= 0 && index < cpus.count && cpus[index] != nil
  }

  /// Install already-created hot-plug backing before making the CPU visible
  /// to the platform control plane. The CpuHotplugController uses this as its
  /// publication half; because the backing object is an input, no partial
  /// backing state can be published when visibility admission fails.
  public func installCpu(index: Int, backend: any TvmmCpuBackend) -> Bool {
    // An x64 machine without the event registers has no firmware-visible
    // hot-plug path. Installing backing there would make a vCPU runnable
    // without the firmware visibility the operation promises. aarch64 and
    // rv64 publish through their PSCI/SBI control planes below.
    guard index >= topology.bootCount, index >= 0, index < cpus.count, cpus[index] == nil
    else { return false }
    for existing in cpus {
      if let existing, existing === backend { return false }
    }
    if topology.architecture == .x64 {
      // The guest finds the processor present in the event registers, is
      // interrupted to look, and starts it with a startup message.
      guard let events, events.addProcessor(index) else { return false }
      cpus[index] = backend
      return true
    }

    if topology.architecture == .aarch64 {
      guard var control = psci, control.terminalEvent == nil,
        !control.cpuIsPresent(index)
      else { return false }
      cpus[index] = backend
      guard control.publishCpu(index) else {
        cpus[index] = nil
        return false
      }
      psci = control
      return true
    }

    guard topology.architecture == .rv64, var control = rvSbi,
      control.terminalEvent == nil, !control.hartIsPresent(index)
    else { return false }
    cpus[index] = backend
    guard control.publishHart(index) else {
      cpus[index] = nil
      return false
    }
    rvSbi = control
    return true
  }

  /// Install a hot-plugged PCI function on the serialized machine lane.
  /// Firmware publication is the x64 event registers' definite atomic half:
  /// the function becomes visible only after the guest can observe its slot.
  /// Other architectures do not yet have a firmware hot-plug control plane,
  /// so they refuse rather than creating an invisible device. Dynamic PCI
  /// devices are machine state: the machine embedder must include them in
  /// snapshot shape/device coverage and migration admission exactly as it
  /// does boot-time functions.
  public func installPciFunction(_ function: VirtioPCIFunction, slot: Int) -> Bool {
    guard topology.architecture == .x64, let events else { return false }
    return bridge.install(function, slot: slot) { events.addPci(slot: $0) }
  }

  /// Remove a hot-plugged or boot-time PCI function. Publication and hiding
  /// are atomic through the bridge; a backend cleanup failure leaves the slot
  /// invisible and quarantined for a later retry, never visible again.
  public func removePciFunction(slot: Int) -> Bool {
    guard topology.architecture == .x64, let events else { return false }
    let removed = bridge.remove(slot: slot) { events.withdrawPci(slot: $0) }
    if removed { events.clearPciEjectRequest(slot: slot) }
    return removed
  }

  /// Carry out every pending guest eject request. A request for a slot with
  /// no live function is stale and clears; one whose first cleanup failed
  /// remains requested, so writing it again (or the next event-register write)
  /// retries the removal without publishing a duplicate withdrawal.
  private func servicePciEjectRequests() {
    guard let events else { return }
    var requests = events.pciEjectRequestMask
    while requests != 0 {
      let slot = requests.trailingZeroBitCount
      requests &= requests - 1
      let bit = UInt32(1) << UInt32(slot)
      if bridge.presentSlotMask & bit == 0, !bridge.isQuarantined(slot: slot) {
        events.clearPciEjectRequest(slot: slot)
        continue
      }
      _ = removePciFunction(slot: slot)
    }
  }

  /// The processor power-control plane's canonical snapshot payload, paired
  /// with the device number the state stream must name. x64 has no such
  /// in-runtime control-plane payload: its architectural hot-plug evidence
  /// belongs to `TvmmX64Events`, whose state is serialized separately.
  public func processorPowerControlStoppedState() -> (device: Int, state: [UInt8])? {
    if let psci { return (ArmPsciMachine.snapshotDevice, psci.stoppedState()) }
    if let rvSbi { return (RvSbiMachine.snapshotDevice, rvSbi.stoppedState()) }
    return nil
  }

  /// Install the processor power-control payload of this machine's own
  /// architecture. The device number is checked before decode so an aarch64
  /// record can never be reinterpreted as rv64 or vice versa. False changes
  /// no runtime control-plane state.
  public func restoreProcessorPowerControlStoppedState(device: Int, state: [UInt8]) -> Bool {
    if topology.architecture == .aarch64 {
      guard device == ArmPsciMachine.snapshotDevice, var control = psci,
        control.restoreStoppedState(state)
      else { return false }
      psci = control
      return true
    }
    if topology.architecture == .rv64 {
      guard device == RvSbiMachine.snapshotDevice, var control = rvSbi,
        control.restoreStoppedState(state)
      else { return false }
      rvSbi = control
      return true
    }
    return false
  }

  /// Program boot vCPU 0 with one already installed direct-boot entry. The
  /// runtime's serialized lane is the only place that can pair the machine's
  /// architecture with the handoff argument state; the backend then owns the
  /// architectural mode, cache, MMU and secondary-CPU facts section 6.6 assigns
  /// to entry preparation. False means no initial entry was committed.
  public func prepareInitialBoot(
    entry: UInt64, state: TarwinBootEntryState, system: TvmmX64SystemState? = nil
  ) -> Bool {
    let architectureMatches: Bool
    switch (topology.architecture, state) {
    case (.aarch64, .aarch64), (.rv64, .rv64):
      architectureMatches = system == nil
    case (.x64, .x64):
      // Long mode with an identity map is not something a backend can
      // assume: without the composed system state there is no entry.
      architectureMatches = system != nil
    default:
      architectureMatches = false
    }
    guard architectureMatches, cpus.indices.contains(0),
      let bootCpu = cpus[0] as? TvmmInitialBootCpuBackend
    else { return false }
    return bootCpu.prepareInitialBoot(entry: entry, state: state, system: system)
  }

  /// Program boot vCPU 0 from one installer-produced direct boot. Accepting
  /// only the installer result keeps the entry address and handoff argument
  /// state tied to the exact bytes admitted into guest memory.
  public func prepareInitialBoot(_ install: TvmmDirectBootInstall) -> Bool {
    prepareInitialBoot(
      entry: install.kernelEntry, state: install.entryState, system: install.system)
  }

  /// Reset the machine-owned firmware device and CPU power control plane after
  /// the machine owner has completed the architectural reset of memory and
  /// host-backed devices. Until that call a terminal transition remains
  /// latched, so an early re-entry cannot continue the pre-reset machine by
  /// mistake.
  public func controlPlaneDidReset() {
    tpm?.machineReset()
    psci?.machineDidReset()
    rvSbi?.machineDidReset()
  }

  private func systemAction(_ event: ArmPsciSystemEvent) -> TvmmExitAction {
    switch event {
    case .shutdown:
      return .shutdown
    case .systemReset:
      return .reset(type: 0, cookie: 0)
    case .systemReset2(let type, let cookie):
      return .reset(type: type, cookie: cookie)
    }
  }

  private func systemAction(_ event: RvSbiSystemEvent) -> TvmmExitAction {
    switch event {
    case .shutdown:
      return .shutdown
    case .reset(let type, let reason):
      return .reset(type: type, cookie: UInt64(reason))
    }
  }

  private func completion(_ ok: Bool) -> TvmmExitAction {
    ok ? .resume : .fault(.completionFailure)
  }

  private func serviceMmio(
    _ exit: TvmmCpuExit, cpu: any TvmmCpuBackend
  ) -> TvmmExitAction {
    guard let width = tvmmAccessWidth(exit.width), let register = Int(exactly: exit.registerIndex)
    else { return .fault(.invalidMmioAccess(address: exit.address, width: exit.width)) }

    let byteCount = UInt64(width)
    guard exit.address % byteCount == 0 else {
      return .fault(.invalidMmioAccess(address: exit.address, width: exit.width))
    }
    if exit.write {
      let committed: Bool
      if containsSpan(ecam, exit.address, byteCount) {
        guard width <= 4, exit.address % byteCount == 0 else {
          return .fault(.invalidMmioAccess(address: exit.address, width: exit.width))
        }
        committed = bridge.configWrite(
          offset: exit.address - ecam.base, width: width, value: exit.data)
      } else if bridge.decodes(address: exit.address, byteCount: byteCount) {
        switch bridge.writeDecoding(address: exit.address, width: width, value: exit.data) {
        case .hole, .completed:
          // A hot-removal or never-decoded BAR hole ignores writes, as the
          // PCI bus does. A failure from an actual decoder is not a hole.
          committed = true
        case .failure:
          committed = false
        case .ambiguous:
          return .fault(.ambiguousMmio(address: exit.address, width: exit.width))
        case .invalid:
          return .fault(.invalidMmioAccess(address: exit.address, width: exit.width))
        }
      } else if let tpm, containsSpan(TvmmTpmWindow.aperture, exit.address, byteCount) {
        tpm.write(
          offset: exit.address - TvmmTpmWindow.aperture.base, width: width, value: exit.data)
        committed = true
      } else if let events,
        let window = TvmmX64Events.window(address: exit.address, byteCount: byteCount)
      {
        events.write(window, offset: exit.address - window.base, width: width, value: exit.data)
        if window.base == TvmmX64Events.registers.base { servicePciEjectRequests() }
        committed = true
      } else {
        return .fault(.unmappedMmio(address: exit.address, width: exit.width, write: true))
      }
      guard committed else {
        return .fault(.deviceMmioFailure(address: exit.address, width: exit.width, write: true))
      }
      return completion(cpu.completeMmioWrite(width: width, data: exit.data))
    }

    let value: UInt64
    if containsSpan(ecam, exit.address, byteCount) {
      guard width <= 4, exit.address % byteCount == 0 else {
        return .fault(.invalidMmioAccess(address: exit.address, width: exit.width))
      }
      guard let read = bridge.configRead(offset: exit.address - ecam.base, width: width)
      else {
        return .fault(.deviceMmioFailure(address: exit.address, width: exit.width, write: false))
      }
      value = read & tvmmMask(width: width)
    } else if bridge.decodes(address: exit.address, byteCount: byteCount) {
      switch bridge.readDecoding(address: exit.address, width: width) {
      case .hole:
        value = tvmmMask(width: width)
      case .value(let read):
        value = read & tvmmMask(width: width)
      case .failure:
        return .fault(.deviceMmioFailure(address: exit.address, width: exit.width, write: false))
      case .ambiguous:
        return .fault(.ambiguousMmio(address: exit.address, width: exit.width))
      case .invalid:
        return .fault(.invalidMmioAccess(address: exit.address, width: exit.width))
      }
    } else if let tpm, containsSpan(TvmmTpmWindow.aperture, exit.address, byteCount) {
      value = tpm.read(offset: exit.address - TvmmTpmWindow.aperture.base, width: width)
    } else if let events,
      let window = TvmmX64Events.window(address: exit.address, byteCount: byteCount)
    {
      value = events.read(window, offset: exit.address - window.base, width: width)
    } else {
      return .fault(.unmappedMmio(address: exit.address, width: exit.width, write: false))
    }
    return completion(cpu.completeMmioRead(register: register, width: width, value: value))
  }

  private func servicePort(
    _ exit: TvmmCpuExit, cpu: any TvmmCpuBackend
  ) -> TvmmExitAction {
    guard let port = exit.portIO else { return .fault(.unexpectedExit(exit.reason)) }
    // The only port-I/O devices are the ACPI power-control registers (when
    // the machine has them). Every other scalar port is a hole with ordinary
    // x86 bus semantics (writes ignored, reads all ones). String I/O requires
    // architectural memory iteration and remains unsupported rather than
    // receiving a partial or scalar answer.
    guard !port.string, port.count == 1 else {
      return .fault(.unsupportedPortIO(port: exit.address, string: port.string))
    }
    // A REP prefix on scalar IN/OUT is architecturally non-iterative. VMX
    // preserves that encoding fact in `repeated`, but count one means the
    // scalar hole semantics below are exact.
    let width = Int(port.width)
    if port.input {
      let owned = power?.owns(port: port.port) == true && width == 1
      return completion(
        cpu.completePortInput(
          port: port.port, width: width, value: owned ? 0 : tvmmMask(width: width)))
    }
    switch power?.effect(port: port.port, width: width, data: port.data) ?? .none {
    case .powerOff: return .shutdown
    case .reset: return .reset(type: 0, cookie: 0)
    case .none: break
    }
    return completion(
      cpu.completePortOutput(port: port.port, width: width, data: port.data))
  }

  private func serviceArmHypercall(
    cpuIndex: Int, cpu: any TvmmCpuBackend
  ) -> TvmmExitAction {
    // SMCCC calls use HVC #0. A nonzero immediate is not one of tvmm's
    // architectural services and cannot be reinterpreted as PSCI.
    guard var control = psci else { return .fault(.unsupportedHypercall(.hvc)) }
    guard let x0 = cpu.integerRegister(0), let x1 = cpu.integerRegister(1),
      let x2 = cpu.integerRegister(2), let x3 = cpu.integerRegister(3)
    else { return .fault(.missingRegisterBank) }

    let reply = control.call(
      function: UInt32(truncatingIfNeeded: x0), cpu: cpuIndex,
      argument1: x1, argument2: x2, argument3: x3,
      startCpu: { [self] target, entry, context in
        guard target >= 0, target < cpus.count, let targetCpu = cpus[target]
        else { return false }
        return targetCpu.start(entry: entry, context: context)
      },
      stopCpu: { target in
        // CPU_OFF architecturally stops the calling CPU. Accepting a backend
        // transition for another index would desynchronize the control plane.
        guard target == cpuIndex else { return false }
        return cpu.stop()
      },
      acceptSystem: { _, erroneousResumeValue in
        cpu.writeIntegerRegister(0, value: erroneousResumeValue)
      })
    psci = control

    switch reply {
    case .return(let value):
      return completion(cpu.completeHypercall(returnValue: value))
    case .cpuPoweredOff(let index):
      return .stoppedCpu(index)
    case .terminal(let event, _):
      return systemAction(event)
    }
  }

  private func serviceRvHypercall(
    cpuIndex: Int, cpu: any TvmmCpuBackend
  ) -> TvmmExitAction {
    guard var control = rvSbi else { return .fault(.unsupportedHypercall(.sbiEcall)) }
    var arguments = [UInt64](repeating: 0, count: 8)
    for index in arguments.indices {
      guard let value = cpu.integerRegister(10 + index) else {
        return .fault(.missingRegisterBank)
      }
      arguments[index] = value
    }

    let reply = control.call(
      extensionID: arguments[7], functionID: arguments[6], cpu: cpuIndex,
      argument0: arguments[0], argument1: arguments[1], argument2: arguments[2],
      argument3: arguments[3], argument4: arguments[4], argument5: arguments[5],
      startHart: { [self] target, entry, context in
        guard target >= 0, target < cpus.count, let targetCpu = cpus[target]
        else { return false }
        return targetCpu.start(entry: entry, context: context)
      },
      stopHart: { target in
        // HART_STOP architecturally stops the calling hart. Accepting a
        // backend transition for another index would desynchronize the plane.
        guard target == cpuIndex else { return false }
        return cpu.stop()
      })
    rvSbi = control

    switch reply {
    case .return(let error, let value):
      // SBI returns a pair: error in a0, value in a1. Program a1 before
      // completing the call so a failure cannot produce a resumed hart with
      // half of the architectural pair.
      guard cpu.writeIntegerRegister(11, value: value) else {
        return .fault(.completionFailure)
      }
      return completion(cpu.completeHypercall(returnValue: error))
    case .hartStopped(let index):
      return .stoppedCpu(index)
    case .terminal(let event):
      return systemAction(event)
    }
  }

  private func serviceHypercall(
    _ exit: TvmmCpuExit, cpuIndex: Int, cpu: any TvmmCpuBackend
  ) -> TvmmExitAction {
    guard let hypercall = exit.hypercall else { return .fault(.unexpectedExit(exit.reason)) }
    switch (topology.architecture, hypercall.kind) {
    case (.aarch64, .hvc) where hypercall.immediate == 0:
      return serviceArmHypercall(cpuIndex: cpuIndex, cpu: cpu)
    case (.rv64, .sbiEcall):
      return serviceRvHypercall(cpuIndex: cpuIndex, cpu: cpu)
    default:
      return .fault(.unsupportedHypercall(hypercall.kind))
    }
  }

  /// Service one exact stopped-vCPU exit on the serialized machine lane. A
  /// returned `.resume` means the architectural instruction/hypercall was
  /// completed; a fault never means “retry the same exit”.
  public func service(exit: TvmmCpuExit, cpuIndex: Int) -> TvmmExitAction {
    guard cpuIndex >= 0, cpuIndex < cpus.count, let cpu = cpus[cpuIndex]
    else { return .fault(.unknownCpu(cpuIndex)) }

    if let terminal = psci?.terminalEvent {
      return systemAction(terminal)
    }
    if let terminal = rvSbi?.terminalEvent {
      return systemAction(terminal)
    }

    switch exit.reason {
    case .mmio:
      return serviceMmio(exit, cpu: cpu)
    case .portIo:
      return servicePort(exit, cpu: cpu)
    case .hypercall:
      return serviceHypercall(exit, cpuIndex: cpuIndex, cpu: cpu)
    case .wait:
      return .park
    case .shutdown:
      return .shutdown
    case .reset:
      return .reset(type: 0, cookie: 0)
    case .canceled:
      return .canceled(cpuIndex)
    case .systemRegister:
      return .fault(.unsupportedSystemRegister(address: exit.address, write: exit.write))
    case .exception, .debug:
      return .fault(.unexpectedExit(exit.reason))
    }
  }
}
