// A small kernel that proves message-signalled interrupts on Tarwin's
// aarch64 interrupt controller (Tarwin section 18.1: GICv3 with ITS, LPIs
// for MSI), on QEMU.
//
// One CPU programs the GICv3, gives its redistributor LPI tables, programs
// the ITS (device and collection tables, command queue) and maps two events
// of one device to two LPIs, all through the package's Swift code. Events are
// raised with the ITS's own INT command, which takes the same translation
// path as a device's write to GITS_TRANSLATER. The probe checks, in order:
//
// 1. each event arrives as its own LPI and nothing else arrives;
// 2. an LPI raised while a kcore interrupt-masking spin lock is held is
//    recorded in the pending table and delivered at unlock;
// 3. an LPI disabled in the property table stays pending and is delivered
//    when it is enabled again;
// 4. a pending disabled LPI removed with CLEAR is not delivered when it is
//    enabled again;
// 5. after the device is unmapped its translations are gone: mapped again
//    with a zeroed table, its event is not delivered until it is mapped anew.
//
// A nonzero result of `probe_main`, or the argument of `probe_fail`, is a
// failure number, printed by Boot.S as two letters ('a' is 0): the high and
// low four bits of the number.
import KCore
import TarwinArchAarch64

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}
@_extern(c, "probe_vectors_address") func vectorsAddress() -> UInt64
@_extern(c, "probe_percpu_address") func perCPUAddress() -> UInt64
@_extern(c, "probe_exception_stack_top") func exceptionStackTop() -> UInt64
@_extern(c, "probe_boot_stack_top") func bootStackTop() -> UInt64
@_extern(c, "probe_tables_address") func tablesAddress() -> UInt64
@_extern(c, "probe_stack_pointer") func stackPointer() -> UInt64

// QEMU's virt machine.
let distributorBase: UInt64 = 0x0800_0000
let itsBase: UInt64 = 0x0808_0000
let redistributorBase: UInt64 = 0x080a_0000

let stackBytes: UInt64 = 32768
let block: UInt64 = 65536
let interruptIDBits: UInt8 = 14
let firstLPI: UInt32 = 8192
let device: UInt32 = 1
let collection: UInt16 = 0
let patience: UInt64 = 50_000_000

// The zeroed blocks Boot.S reserves.
func propertyTable() -> UInt64 { tablesAddress() }
func pendingTable() -> UInt64 { tablesAddress() + block }
func commandQueueMemory() -> UInt64 { tablesAddress() + 2 * block }
func translationTable() -> UInt64 { tablesAddress() + 3 * block }
func itsTable(_ index: UInt64) -> UInt64 { tablesAddress() + (4 + index) * block }

// Kernel state. One CPU runs this image; the handler writes these words and
// the boot thread reads them.
nonisolated(unsafe) var deliveries: (UInt64, UInt64) = (0, 0)
nonisolated(unsafe) var strangers: UInt64 = 0

// Invariant: `address` is inside a block Boot.S reserves, aligned for the
// access.
func store(_ address: UInt64, _ offset: Int, _ value: UInt64) {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee = value
}
func storeByte(_ address: UInt64, _ value: UInt8) {
  unsafe UnsafeMutablePointer<UInt8>(bitPattern: UInt(address))!.pointee = value
}
func loadByte(_ address: UInt64) -> UInt8 {
  unsafe UnsafeMutablePointer<UInt8>(bitPattern: UInt(address))!.pointee
}

func spinUntil(_ limit: UInt64, _ done: () -> Bool) -> Bool {
  var spins: UInt64 = 0
  while !done() {
    spins &+= 1
    if spins > limit { return false }
    armSpinPause()
  }
  return true
}
func settle() { _ = spinUntil(200_000, { false }) }

/// Whether the redistributor recorded `interrupt` in the pending table.
func isPending(_ interrupt: UInt32) -> Bool {
  loadByte(pendingTable() + UInt64(interrupt / 8)) & (1 << UInt8(interrupt % 8)) != 0
}

/// Runs on the exception stack with IRQs masked.
@_cdecl("tarwin_aarch64_exception_dispatch")
func dispatch(_ frame: UInt64, _ slot: UInt64) {
  let top = exceptionStackTop()
  let sp = stackPointer()
  guard sp < top, sp >= top - stackBytes else { fail(0x20) }
  guard ArmExceptionVectorSlot(rawValue: UInt8(truncatingIfNeeded: slot)) == .currentSPxIRQ,
    let interrupt = ArmGICGroup1InterruptIO.acknowledge()
  else { fail(0x21) }
  switch interrupt {
  case firstLPI: deliveries.0 &+= 1
  case firstLPI + 1: deliveries.1 &+= 1
  default: strangers &+= 1
  }
  ArmGICGroup1InterruptIO.finish(interrupt)
}

/// No probe step requests thread work.
@_cdecl("tarwin_aarch64_thread_work")
func threadWork(_ frame: UInt64, _ slot: UInt64) { fail(0x26) }

/// The ITS's command queue. One thread uses it, so there is no lock to hold.
func commandQueue() -> ArmGICITSCommandQueue {
  guard let its = ArmGICITSMMIO(base: itsBase),
    let queue = ArmGICITSCommandQueue(
      its: its, queueKernelAddress: commandQueueMemory(), queueBytes: 4096)
  else { fail(0x27) }
  return queue
}
func commandsDrained() -> Bool? { commandQueue().isDrained() }

/// Submit one command and wait until the ITS has taken it.
func run(_ command: ArmITSCommand?) -> Bool {
  guard let command, commandQueue().submit(command) else { return false }
  return spinUntil(1_000_000, { commandsDrained() != false }) && commandsDrained() == true
}

@_cdecl("probe_main")
func main() -> UInt64 {
  let perCPU = perCPUAddress()
  guard let section = ArmPerCPUSection(), let stride = section.blockStride, stride <= 128,
    unsafe section.initializeBlock(
      base: perCPU,
      control: ArmPerCPUControl(
        exceptionStackTop: exceptionStackTop(), speculation: .none,
        threadStackTop: bootStackTop(), processor: 0)),
    armInstallPerCPUBase(perCPU),
    unsafe installArmExceptionVectors(table: vectorsAddress())
  else { return 0x01 }

  guard let distributor = ArmGICDistributorMMIO(base: distributorBase),
    let redistributor = ArmGICRedistributorMMIO(rdBase: redistributorBase),
    let its = ArmGICITSMMIO(base: itsBase)
  else { return 0x02 }
  distributor.write32(.control, ArmGICDistributorControl.tarwinBase)
  guard distributor.waitForRegisterWriteComplete(),
    distributor.read32(.control) & ArmGICDistributorControl.tarwinBase
      == ArmGICDistributorControl.tarwinBase
  else { return 0x03 }
  redistributor.wakeWrite()
  guard spinUntil(1_000_000, { redistributor.wakeReadComplete() }) else { return 0x04 }

  func policy(_ space: ArmGICPrioritySpace) -> ArmGICPseudoNMIPolicy? {
    ArmGICPseudoNMIPolicy(
      space: space, watchdogPriority: 0x20, profilingPriority: 0x30, ordinaryPriority: 0xa0,
      maskOrdinaryInterruptsPMR: 0x40, interruptsOnPMR: 0xf0)
  }
  guard let coarse = ArmGICPrioritySpace(implementedBits: 4), let first = policy(coarse),
    ArmGICCPUInterface.initializeForTarwin(policy: first),
    let space = ArmGICPrioritySpace(controlRegister: ArmGICCPUInterface.readControl()),
    let policy = policy(space), ArmGICCPUInterface.initializeForTarwin(policy: policy)
  else { return 0x05 }

  // The redistributor's LPI tables: every LPI starts disabled (zero bytes)
  // and nothing is pending.
  guard
    let properties = armGICRPropertiesBase(physical: propertyTable(), idBits: interruptIDBits),
    let pending = armGICRPendingBase(physical: pendingTable(), passZero: true),
    redistributor.enableLPIs(propertiesBase: properties, pendingBase: pending)
  else { return 0x10 }
  // Turning them on twice would change tables in use.
  guard !redistributor.enableLPIs(propertiesBase: properties, pendingBase: pending)
  else { return 0x11 }

  // The ITS: a table for each kind it asks for, then the command queue.
  let typer = ArmGICITSTyper(rawValue: its.read64(.typer))
  guard let capabilities = ArmGICITSCapabilities(typer: typer),
    its.read32(.control) & ArmGICITSControl.enable == 0
  else { return 0x12 }
  var tables: UInt64 = 0
  var index: UInt8 = 0
  while index < 8 {
    guard let raw = its.readTableBase(index: index),
      let asked = ArmGICITSTableBaseReadback(rawValue: raw)
    else { return 0x13 }
    if let type = ArmGICITSTableType(rawValue: asked.type), type != .vcpu {
      guard tables < 2,
        let value = armGICITSTableBase(
          type: type, physical: itsTable(tables), entrySize: asked.entrySize,
          pages: UInt16(block / asked.pageSize.bytes), pageSize: asked.pageSize),
        its.writeTableBase(index: index, value: value),
        let after = its.readTableBase(index: index),
        let held = ArmGICITSTableBaseReadback(rawValue: after),
        held.valid, !held.indirect, held.physical == itsTable(tables),
        let entries = held.entryCount, entries > UInt64(device)
      else { return 0x14 }
      tables += 1
    }
    index += 1
  }
  guard tables == 2,
    let commandBase = armGICITSCommandBase(physical: commandQueueMemory(), pages: 1)
  else { return 0x15 }
  its.write64(.commandBase, commandBase)
  its.write64(.commandWrite, 0)
  its.write32(.control, ArmGICITSControl.enable)
  its.synchronize()
  guard its.read32(.control) & ArmGICITSControl.enable != 0,
    commandsDrained() == true
  else { return 0x16 }

  let target: ArmGICITSTarget =
    capabilities.targetsArePhysicalAddresses
    ? .physical(redistributorBase)
    : .processorNumber(armGICRedistributorProcessorNumber(redistributor.read64(.typer)))
  func synchronize() -> Bool {
    run(ArmITSCommand.validatedSynchronize(target: target, capabilities: capabilities))
  }
  /// Write one LPI's property byte and make the redistributor read it.
  func configure(_ interrupt: UInt32, enabled: Bool) -> Bool {
    guard
      let value = ArmGICLPIProperty.value(priority: policy.ordinaryPriority, enabled: enabled),
      let offset = armGICLPIConfigurationOffset(
        interrupt: interrupt, interruptIDBits: interruptIDBits)
    else { return false }
    storeByte(propertyTable() + offset, value)
    return armGICPublishLPIConfigurationByte(
      atKernelVirtualAddress: propertyTable() + offset, requiresPointOfCoherencyClean: true)
      && run(
        ArmITSCommand.validatedInvalidate(
          device: device, event: interrupt - firstLPI, capabilities: capabilities))
      && synchronize()
  }
  func mapDevice(valid: Bool) -> Bool {
    run(
      ArmITSCommand.validatedMapDevice(
        device: device, interruptTranslationTablePhysical: translationTable(), entriesLog2: 1,
        valid: valid, capabilities: capabilities))
  }
  func mapEvent(_ event: UInt32) -> Bool {
    run(
      ArmITSCommand.validatedMapEvent(
        device: device, event: event, physicalInterrupt: firstLPI + event,
        collection: collection, capabilities: capabilities))
  }
  func raise(_ event: UInt32) -> Bool {
    run(ArmITSCommand.validatedInterrupt(device: device, event: event, capabilities: capabilities))
  }

  // A width the ITS does not have is refused before it reaches the queue.
  guard
    ArmITSCommand.validatedMapEvent(
      device: device, event: UInt32(1) << capabilities.interruptIDBits,
      physicalInterrupt: firstLPI, collection: collection, capabilities: capabilities) == nil
      || capabilities.interruptIDBits >= 32
  else { return 0x17 }

  guard mapDevice(valid: true),
    run(
      ArmITSCommand.validatedMapCollection(
        collection: collection, target: target, valid: true, capabilities: capabilities)),
    mapEvent(0), mapEvent(1), synchronize(),
    configure(firstLPI, enabled: true), configure(firstLPI + 1, enabled: true)
  else { return 0x18 }

  armRestoreArchitectedExceptionMask(0)
  settle()
  guard deliveries == (0, 0), strangers == 0 else { return 0x30 }

  // 1. Each event is its own LPI.
  guard raise(0) else { return 0x31 }
  guard spinUntil(patience, { deliveries.0 == 1 }) else { return 0x32 }
  guard raise(1) else { return 0x33 }
  guard spinUntil(patience, { deliveries.1 == 1 }) else { return 0x34 }
  guard deliveries == (1, 1), strangers == 0, !isPending(firstLPI), !isPending(firstLPI + 1)
  else { return 0x35 }

  // 2. An LPI waits for the end of a kcore critical section, and only for
  // that.
  let lock = InterruptMaskingSpinLock(mask: ArmGICOrdinaryInterruptMask(policy: policy))
  let token = lock.lock(pause: { armSpinPause() })
  guard raise(1) else { return 0x40 }
  guard spinUntil(patience, { isPending(firstLPI + 1) }) else { return 0x41 }
  settle()
  guard deliveries == (1, 1) else { return 0x42 }
  lock.unlock(token)
  guard spinUntil(patience, { deliveries.1 == 2 }) else { return 0x43 }
  guard !isPending(firstLPI + 1) else { return 0x44 }

  // 3. A disabled LPI stays pending until it is enabled.
  guard configure(firstLPI + 1, enabled: false), raise(1) else { return 0x50 }
  guard spinUntil(patience, { isPending(firstLPI + 1) }) else { return 0x51 }
  settle()
  guard deliveries == (1, 2) else { return 0x52 }
  // The other event of the device is not affected.
  guard raise(0), spinUntil(patience, { deliveries.0 == 2 }) else { return 0x53 }
  guard deliveries == (2, 2) else { return 0x54 }
  guard configure(firstLPI + 1, enabled: true) else { return 0x55 }
  guard spinUntil(patience, { deliveries.1 == 3 }) else { return 0x56 }

  // 4. CLEAR takes a pending LPI back.
  guard configure(firstLPI + 1, enabled: false), raise(1) else { return 0x60 }
  guard spinUntil(patience, { isPending(firstLPI + 1) }) else { return 0x61 }
  guard
    run(ArmITSCommand.validatedClear(device: device, event: 1, capabilities: capabilities)),
    synchronize()
  else { return 0x62 }
  guard spinUntil(patience, { !isPending(firstLPI + 1) }) else { return 0x63 }
  guard configure(firstLPI + 1, enabled: true) else { return 0x64 }
  settle()
  guard deliveries == (2, 3) else { return 0x65 }

  // 5. Unmapping the device removes its translations: the ITS drops an
  // event of a device mapped again with a zeroed table, and delivers it
  // once the event is mapped anew.
  guard mapDevice(valid: false), synchronize() else { return 0x70 }
  // The table is the kernel's again, and a table given to the ITS is zero.
  var word = 0
  while word < 2 * Int(typer.ittEntrySize) + 8 {
    store(translationTable(), word, 0)
    word += 8
  }
  guard mapDevice(valid: true) else { return 0x76 }
  _ = raise(0)
  settle()
  guard deliveries == (2, 3), !isPending(firstLPI) else { return 0x71 }
  guard commandsDrained() == true else { return 0x72 }
  guard mapEvent(0), synchronize(), raise(0) else { return 0x73 }
  guard spinUntil(patience, { deliveries.0 == 3 }) else { return 0x74 }
  settle()
  guard deliveries == (3, 3), strangers == 0 else { return 0x75 }
  return 0
}
