// A small one-hart kernel that proves rv64 wired interrupts through the
// APLIC/IMSIC path on QEMU (Tarwin section 18).
//
// The firmware delegates APLIC sources 1, 2 and the real-time clock's source
// 11 to this supervisor domain. This composition configures the two numbered
// sources as edge interrupts through the package's exact APLIC encoders and
// the clock as a level-high `RvWiredMSI` route. Every interrupt arrives as an
// MSI in the hart's supervisor interrupt file, enters through the production
// trap-entry object, is classified by the production exception disposition
// and is claimed with the production stopei primitive. Source 2 deliberately
// owns identity 65 and source 1 identity 66: injecting source 1 first proves
// that priority follows the architectural identity order rather than the
// injection order. Before enabling external interrupts the probe uses genmsi
// exactly as the architecture's ordering evidence: Busy clears after the
// extempore MSI leaves the APLIC, and its dedicated identity then becomes pending in this
// file. A contiguous four-vector device MSI run then proves the package's
// exact IMSIC address/data serialization on the real interrupt file: writes of
// vector three before vector one are claimed in architectural identity order.
// The probe finally holds identity 66 behind the file's priority threshold and
// takes the clock's delegated level interrupt.
//
// A nonzero result of `probe_main`, or the argument of `probe_fail`, is a
// failure number printed by Boot.S as two letters ('a' is 0): the high and
// low four bits of the number.
import TarwinArchRv64

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}
@_extern(c, "probe_unexpected") func reportUnexpected(_ cause: UInt64, _ pc: UInt64)
@_extern(c, "probe_trap_entry_address") func trapEntryAddress() -> UInt64
@_extern(c, "probe_percpu_address") func perCPUAddress(_ hart: UInt64) -> UInt64
@_extern(c, "probe_thread_stack_top") func threadStackTop(_ hart: UInt64) -> UInt64
@_extern(c, "probe_exception_stack_top") func exceptionStackTop(_ hart: UInt64) -> UInt64
@_extern(c, "probe_device_address") func deviceAddress(_ physical: UInt64) -> UInt64
@_extern(c, "probe_stack_pointer") func stackPointer() -> UInt64

let stackBytes: UInt64 = 32768
let patience: UInt64 = 100_000_000
let supervisorAPLIC: UInt64 = 0x0d00_0000
let goldfishRTC: UInt64 = 0x10_1000
let sourceCount: UInt32 = 96

let highEdgeSource: UInt32 = 1
let lowEdgeSource: UInt32 = 2
let rtcSource: UInt32 = 11
let lowEdgeIdentity: UInt32 = 65
let highEdgeIdentity: UInt32 = 66
let rtcIdentity: UInt32 = 67
let synchronizationIdentity: UInt32 = 68
let deviceMSIFirstIdentity: UInt32 = 72
let deviceMSIVectorCount: UInt32 = 4
let supervisorInterruptFile: UInt64 = 0x2800_0000

nonisolated(unsafe) var externalTraps: UInt64 = 0
nonisolated(unsafe) var claimCount: UInt64 = 0
nonisolated(unsafe) var claimOrder: UInt64 = 0
nonisolated(unsafe) var rtcClaims: UInt64 = 0

func load(_ address: UInt64, _ offset: Int) -> UInt64 {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee
}

func spinUntil(_ limit: UInt64, _ done: () -> Bool) -> Bool {
  var spins: UInt64 = 0
  while !done() {
    spins &+= 1
    if spins > limit { return false }
    rv64SpinPause()
  }
  return true
}

func pauseSome() {
  _ = spinUntil(100_000, { false })
}

func resetEvidence() {
  externalTraps = 0
  claimCount = 0
  claimOrder = 0
  rtcClaims = 0
}

/// One ordered 32-bit access in the supervisor interrupt-controller domain.
func aplicRead(_ offset: UInt32) -> UInt32 {
  guard let value = rv64MMIORead32(address: deviceAddress(supervisorAPLIC + UInt64(offset)))
  else { fail(0x10) }
  return value
}

func aplicWrite(_ offset: UInt32, _ value: UInt32) {
  guard rv64MMIOWrite32(address: deviceAddress(supervisorAPLIC + UInt64(offset)), value: value)
  else { fail(0x11) }
}

func writeDeviceMSI(_ message: RvIMSICMessage) {
  guard rv64MMIOWrite32(address: deviceAddress(message.address), value: message.data)
  else { fail(0x18) }
}

func rtcWrite(_ offset: UInt64, _ value: UInt32) {
  guard rv64MMIOWrite32(address: deviceAddress(goldfishRTC + offset), value: value)
  else { fail(0x12) }
}

func rtcRead(_ offset: UInt64) -> UInt32 {
  guard let value = rv64MMIORead32(address: deviceAddress(goldfishRTC + offset))
  else { fail(0x13) }
  return value
}

func sourceEnable(_ source: UInt32, _ enabled: Bool) {
  aplicWrite(
    enabled ? RvAPLICRegister.setIENumber : RvAPLICRegister.clearIENumber,
    source)
}

func injectEdge(_ source: UInt32) {
  aplicWrite(RvAPLICRegister.setIPNumber, source)
}

func clearSourcePending(_ source: UInt32) {
  aplicWrite(RvAPLICRegister.clearIPNumber, source)
}

func sourcePending(_ source: UInt32) -> Bool {
  guard
    let indexed = RvAPLICRegister.indexedOffset(
      base: RvAPLICRegister.setIPBase, source: source, sources: sourceCount)
  else { fail(0x14) }
  return aplicRead(indexed.offset) & indexed.mask != 0
}

func filePending(_ identity: UInt32) -> Bool {
  guard let select = RvIMSIC.pendingSelect(for: identity),
    let bit = RvIMSIC.bit(for: identity),
    let value = rvIMSICReadIndirect(select: select)
  else { fail(0x15) }
  return value & bit != 0
}

func fileEnabled(_ identity: UInt32) -> Bool {
  guard let select = RvIMSIC.enableSelect(for: identity),
    let bit = RvIMSIC.bit(for: identity),
    let value = rvIMSICReadIndirect(select: select)
  else { fail(0x16) }
  return value & bit != 0
}

func setFileIdentity(_ identity: UInt32, enabled: Bool) {
  guard rvIMSICSetIdentityEnabled(identity, enabled: enabled) else { fail(0x17) }
}

func setFileThreshold(_ threshold: UInt64) {
  guard rvIMSICWriteIndirect(select: RvIMSIC.thresholdSelect, value: threshold)
  else { fail(0x19) }
}

func fileThreshold() -> UInt64 {
  guard let value = rvIMSICReadIndirect(select: RvIMSIC.thresholdSelect)
  else { fail(0x1a) }
  return value
}

func clearFilePending(_ identity: UInt32) -> Bool {
  guard let select = RvIMSIC.pendingSelect(for: identity),
    let bit = RvIMSIC.bit(for: identity),
    let current = rvIMSICReadIndirect(select: select)
  else { return false }
  return rvIMSICWriteIndirect(select: select, value: current & ~bit)
}

/// Clear the dedicated file, then let the production kernel-IPI installation
/// own its exact delivery, pending, enable and threshold sequence.
func prepareInterruptFile() -> Bool {
  guard rvIMSICWriteIndirect(
    select: RvIMSIC.deliverySelect, value: UInt64(RvIMSIC.deliveryDisable))
  else { return false }
  for index in 0..<4 {
    let select = UInt32(index) * 2
    guard rvIMSICWriteIndirect(select: RvIMSIC.pendingSelectBase + select, value: 0),
      rvIMSICWriteIndirect(select: RvIMSIC.enableSelectBase + select, value: 0)
    else { return false }
  }
  guard rvInstallKernelIPIs() else { return false }
  guard let delivery = rvIMSICReadIndirect(select: RvIMSIC.deliverySelect),
    let pending0 = rvIMSICReadIndirect(select: RvIMSIC.pendingSelectBase),
    let enable0 = rvIMSICReadIndirect(select: RvIMSIC.enableSelectBase)
  else { return false }
  return delivery == UInt64(RvIMSIC.deliveryEnable)
    && pending0 & RvKernelIPI.registerMask == 0
    && enable0 & RvKernelIPI.registerMask == RvKernelIPI.registerMask
    && fileThreshold() == UInt64(RvIMSIC.thresholdEnable)
}

/// Configure one edge source in the child domain with the package's register
/// and MSI-target encoders. Its APLIC enable bit stays off until the test
/// that owns the source explicitly unmasks it.
func configureEdgeSource(_ source: UInt32, identity: UInt32) -> Bool {
  guard let config = RvAPLICRegister.sourceConfigOffset(source: source, sources: sourceCount),
    let targetOffset = RvAPLICRegister.targetOffset(source: source, sources: sourceCount),
    let target = rvAPLICMSITarget(hartIndex: 0, identity: identity)
  else { return false }
  guard aplicRead(config) == 0, aplicRead(targetOffset) == 0 else { return false }
  aplicWrite(config, RvAPLICSourceMode.edgeRising.rawValue)
  aplicWrite(targetOffset, target)
  return aplicRead(config) == RvAPLICSourceMode.edgeRising.rawValue
    && aplicRead(targetOffset) == target
}

/// Build the cold child domain: the production level-high route for the RTC
/// first, then the two edge routes while every source enable remains zero.
func configureRoutes() -> Bool {
  guard let rtc = RvWiredMSI(
    source: rtcSource, sources: sourceCount, hartIndex: 0,
    identity: rtcIdentity, identities: 255)
  else { return false }
  guard let highConfig = RvAPLICRegister.sourceConfigOffset(
    source: highEdgeSource, sources: sourceCount),
    let lowConfig = RvAPLICRegister.sourceConfigOffset(
      source: lowEdgeSource, sources: sourceCount),
    aplicRead(highConfig) == 0, aplicRead(lowConfig) == 0,
    rtc.installMasked(read: aplicRead, write: aplicWrite),
    configureEdgeSource(highEdgeSource, identity: highEdgeIdentity),
    configureEdgeSource(lowEdgeSource, identity: lowEdgeIdentity)
  else { return false }
  return true
}

func rtcRoute() -> RvWiredMSI {
  guard let route = RvWiredMSI(
    source: rtcSource, sources: sourceCount, hartIndex: 0,
    identity: rtcIdentity, identities: 255)
  else { fail(0x1b) }
  return route
}

/// Stop the clock's line. This is the device-service half of its level
/// interrupt, performed by dispatch before the interrupt can be complete.
func serviceRTC() {
  rtcWrite(0x10, 0)  // interrupt enable
  rtcWrite(0x14, 1)  // clear alarm
  rtcWrite(0x1c, 1)  // clear interrupt
  rv64MMIOOrder()
}

/// Arm an already due alarm. Writing the low half arms the device, as the
/// Goldfish contract requires; enabling its interrupt then raises the level.
func armDueRTCAlarm() {
  rtcWrite(0x10, 0)
  rtcWrite(0x14, 1)
  rtcWrite(0x1c, 1)
  rtcWrite(0x0c, 0)
  rtcWrite(0x08, 0)
  rv64MMIOOrder()
  rtcWrite(0x10, 1)
  rv64MMIOOrder()
}

func appendClaim(_ identity: UInt32) {
  let index = claimCount
  claimCount &+= 1
  if index < 8 {
    claimOrder |= UInt64(identity) << (index * 8)
  }
  if identity == rtcIdentity { rtcClaims &+= 1 }
}

func runsOnExceptionStack() -> Bool {
  let top = exceptionStackTop(0)
  let sp = stackPointer()
  return sp < top && sp >= top - stackBytes
}

/// Composition-owned dispatch: classify the production frame as an interrupt,
/// then drain exactly what stopei can claim. The order stopei returns is the
// architectural priority evidence this probe records.
@_cdecl("tarwin_rv64_exception_dispatch")
func dispatch(_ frame: UInt64) {
  guard runsOnExceptionStack() else { fail(0x20) }
  let causeValue = load(frame, Rv64TrapLayout.scause)
  let cause = RvTrapCause(rawValue: causeValue)
  guard cause == RvTrapCause.supervisorExternalInterrupt,
    load(frame, Rv64TrapLayout.fromUser) == 0,
    load(frame, Rv64TrapLayout.sstatus) & Rv64SStatus.spie != 0,
    rvExceptionDisposition(
      cause: cause, trapValue: load(frame, Rv64TrapLayout.stval),
      exceptionPC: load(frame, Rv64TrapLayout.sepc), fromUser: false,
      copyFaults: .empty) == .interrupt
  else {
    reportUnexpected(causeValue, load(frame, Rv64TrapLayout.sepc))
    while true {}
  }

  externalTraps &+= 1
  var claimedHere: UInt64 = 0
  while let identity = rvClaimExternalInterrupt() {
    appendClaim(identity)
    claimedHere &+= 1
    if identity == rtcIdentity { serviceRTC() }
  }
  guard claimedHere != 0 else { fail(0x21) }
}

/// No probe step requests thread work.
@_cdecl("tarwin_rv64_thread_work")
func threadWork(_ frame: UInt64) {
  fail(0x22)
}

/// A pending file bit whose identity is disabled must not interrupt. Enabling
/// that one bit is the only change that makes the trapped claim possible.
func checkFileEnableBit() -> UInt64 {
  resetEvidence()
  setFileIdentity(highEdgeIdentity, enabled: false)
  clearSourcePending(highEdgeSource)
  sourceEnable(highEdgeSource, true)
  injectEdge(highEdgeSource)
  guard spinUntil(patience, { filePending(highEdgeIdentity) }) else { return 0x40 }
  pauseSome()
  guard externalTraps == 0, claimCount == 0, !fileEnabled(highEdgeIdentity) else { return 0x41 }
  setFileIdentity(highEdgeIdentity, enabled: true)
  guard spinUntil(patience, { claimCount == 1 }) else { return 0x42 }
  guard externalTraps == 1, claimOrder == UInt64(highEdgeIdentity),
    !filePending(highEdgeIdentity)
  else { return 0x43 }
  setFileIdentity(highEdgeIdentity, enabled: false)
  return 0
}

/// Inject the numerically higher identity first. With both file bits already
/// pending when delivery resumes, stopei must claim identity 65 before 66.
func checkPriorityOrder() -> UInt64 {
  resetEvidence()
  setFileIdentity(lowEdgeIdentity, enabled: false)
  setFileIdentity(highEdgeIdentity, enabled: false)
  clearSourcePending(highEdgeSource)
  clearSourcePending(lowEdgeSource)
  sourceEnable(highEdgeSource, true)
  sourceEnable(lowEdgeSource, true)

  let token = rv64MaskInterrupts()
  injectEdge(highEdgeSource)
  injectEdge(lowEdgeSource)
  guard spinUntil(patience, {
    filePending(highEdgeIdentity) && filePending(lowEdgeIdentity)
  }) else {
    rv64RestoreInterrupts(token)
    return 0x50
  }
  setFileIdentity(lowEdgeIdentity, enabled: true)
  setFileIdentity(highEdgeIdentity, enabled: true)
  resetEvidence()
  rv64RestoreInterrupts(token)

  let expected = UInt64(lowEdgeIdentity) | UInt64(highEdgeIdentity) << 8
  guard spinUntil(patience, { claimCount == 2 }) else { return 0x51 }
  pauseSome()
  guard externalTraps == 1, claimCount == 2, claimOrder == expected,
    !filePending(lowEdgeIdentity), !filePending(highEdgeIdentity)
  else { return 0x52 }
  return 0
}

/// A nonzero threshold admits only lower-numbered identities. Identity 65 is
/// claimed while 66 remains pending behind threshold 66; opening the
/// threshold is what makes the second interrupt possible.
func checkPriorityThreshold() -> UInt64 {
  let token = rv64MaskInterrupts()
  clearSourcePending(highEdgeSource)
  clearSourcePending(lowEdgeSource)
  injectEdge(highEdgeSource)
  injectEdge(lowEdgeSource)
  guard spinUntil(patience, {
    filePending(highEdgeIdentity) && filePending(lowEdgeIdentity)
  }) else {
    rv64RestoreInterrupts(token)
    return 0x60
  }
  setFileThreshold(UInt64(highEdgeIdentity))
  resetEvidence()
  rv64RestoreInterrupts(token)

  guard spinUntil(patience, { claimCount == 1 }) else { return 0x61 }
  pauseSome()
  guard externalTraps == 1, claimCount == 1, claimOrder == UInt64(lowEdgeIdentity),
    !filePending(lowEdgeIdentity), filePending(highEdgeIdentity), fileThreshold() == UInt64(highEdgeIdentity)
  else { return 0x62 }

  setFileThreshold(UInt64(RvIMSIC.thresholdEnable))
  guard spinUntil(patience, { claimCount == 2 }) else { return 0x63 }
  let expected = UInt64(lowEdgeIdentity) | UInt64(highEdgeIdentity) << 8
  guard externalTraps == 2, claimOrder == expected, !filePending(highEdgeIdentity)
  else { return 0x64 }
  return 0
}

/// genmsi is the APLIC's ordering evidence: the command leaves the domain,
/// Busy clears when the extempore MSI has been emitted, and exactly that
/// message's identity then becomes pending in the supervisor interrupt file.
/// Supervisor external interrupts stay masked here, so the pending bit itself
/// is the architectural arrival evidence. This one-hart probe is the domain's
/// only genmsi user, so the production mutual-exclusion lock has nothing to
/// exclude here.
func checkGenerateMSISynchronization() -> UInt64 {
  resetEvidence()
  guard clearFilePending(synchronizationIdentity), !filePending(synchronizationIdentity),
    let command = RvAPLICGenerateMSI.value(hartIndex: 0, identity: synchronizationIdentity)
  else { return 0x30 }
  aplicWrite(RvAPLICRegister.generateMSI, command)
  guard spinUntil(patience, {
    !RvAPLICGenerateMSI.isBusy(aplicRead(RvAPLICRegister.generateMSI))
  }) else { return 0x31 }
  let completion = aplicRead(RvAPLICRegister.generateMSI)
  guard spinUntil(patience, { filePending(synchronizationIdentity) }) else { return 0x32 }
  guard externalTraps == 0, claimCount == 0,
    RvAPLICGenerateMSI.hartIndex(of: completion) == 0,
    RvAPLICGenerateMSI.identity(of: completion) == synchronizationIdentity,
    clearFilePending(synchronizationIdentity), !filePending(synchronizationIdentity)
  else { return 0x33 }
  return 0
}

/// The contiguous device-MSI run this probe owns. QEMU's one-hart machine has
/// no guest or group index and only hart index zero, so the layout's widths are
/// the empty architectural form and the run's file address is the supervisor
/// file base itself. Identity 72 is exactly aligned for its four-vector run.
func deviceMSIRun() -> RvIMSICDeviceMSI {
  guard
    let layout = RvIMSICInterruptFileLayout(
      base: supervisorInterruptFile,
      guestIndexBits: 0,
      hartIndexBits: 0,
      groupIndexBits: 0,
      groupIndexShift: 12),
    let run = RvIMSICDeviceMSI(
      firstIdentity: deviceMSIFirstIdentity,
      vectorCount: deviceMSIVectorCount,
      implementedIdentities: 255,
      layout: layout,
      hartIndex: 0)
  else { fail(0x1c) }
  return run
}

/// Device MSI and MSI-X program exactly the pair RvIMSICDeviceMSI serializes:
/// the target interrupt-file address and the vector's identity. Writing vector
/// three and then vector one while interrupts are masked leaves both messages
/// pending in the real file; when delivery resumes the production stopei claim
/// drains them in architectural priority order, proving both the contiguous
/// identity encoding and the shared file address on hardware.
func checkDeviceMSIRoute() -> UInt64 {
  resetEvidence()
  let run = deviceMSIRun()
  var vector: UInt32 = 0
  while vector < run.vectorCount {
    guard let identity = run.identity(vector: vector) else { return 0x90 }
    setFileIdentity(identity, enabled: true)
    vector += 1
  }
  guard
    let lateVector = run.identity(vector: 3),
    let earlyVector = run.identity(vector: 1),
    let lateMessage = run.message(vector: 3),
    let earlyMessage = run.message(vector: 1),
    lateMessage.address == supervisorInterruptFile,
    earlyMessage.address == supervisorInterruptFile,
    lateMessage.data == lateVector,
    earlyMessage.data == earlyVector
  else { return 0x91 }

  let token = rv64MaskInterrupts()
  writeDeviceMSI(lateMessage)
  writeDeviceMSI(earlyMessage)
  guard spinUntil(patience, {
    filePending(lateVector) && filePending(earlyVector)
  }) else {
    rv64RestoreInterrupts(token)
    return 0x92
  }
  resetEvidence()
  rv64RestoreInterrupts(token)

  let expected = UInt64(earlyVector) | UInt64(lateVector) << 8
  guard spinUntil(patience, { claimCount == 2 }) else { return 0x93 }
  pauseSome()
  guard externalTraps == 1, claimCount == 2, claimOrder == expected,
    !filePending(earlyVector), !filePending(lateVector)
  else { return 0x94 }

  vector = 0
  while vector < run.vectorCount {
    guard let identity = run.identity(vector: vector) else { return 0x95 }
    setFileIdentity(identity, enabled: false)
    vector += 1
  }
  return 0
}

/// The clock is wired to the machine domain and reaches this child domain
/// only because firmware delegated source 11 and programmed its MSI address.
/// Its high level is asserted before the source is unmasked, so only the
/// architecture's setipnum resampling can preserve that assertion; servicing
/// the device must then lower the line again.
func checkRTCLevelRoute() -> UInt64 {
  resetEvidence()
  let route = rtcRoute()
  route.mask(write: aplicWrite)
  serviceRTC()
  clearSourcePending(rtcSource)
  setFileIdentity(rtcIdentity, enabled: true)
  armDueRTCAlarm()
  guard spinUntil(patience, { route.rectifiedInput(read: aplicRead) }) else { return 0x74 }
  clearSourcePending(rtcSource)
  route.unmask(write: aplicWrite)

  guard spinUntil(patience, { rtcClaims != 0 }) else { return 0x70 }
  guard claimOrder & 0xff == UInt64(rtcIdentity) else { return 0x71 }
  guard spinUntil(patience, { !sourcePending(rtcSource) }) else { return 0x72 }
  guard rtcRead(0x10) == 0 else { return 0x73 }
  route.mask(write: aplicWrite)
  setFileIdentity(rtcIdentity, enabled: false)
  return 0
}

@_cdecl("probe_main")
func main() -> UInt64 {
  let perCPU = perCPUAddress(0)
  let words = unsafe UnsafeMutableBufferPointer<UInt64>(
    start: UnsafeMutablePointer<UInt64>(bitPattern: UInt(perCPU)), count: 16)
  guard
    unsafe initializeRv64PerCPUControlBlock(
      words, exceptionStackTop: exceptionStackTop(0), kernelSSP: exceptionStackTop(0) - 8),
    unsafe installRv64PerCPUBase(perCPU)
  else { return 0x01 }
  guard unsafe installRv64TrapVector(address: trapEntryAddress()),
    unsafe rv64PublishThreadStackTop(threadStackTop(0))
  else { return 0x02 }
  guard prepareInterruptFile() else { return 0x03 }
  guard configureRoutes() else { return 0x04 }

  var result = checkGenerateMSISynchronization()
  guard result == 0 else { return result }

  rv64EnableInterruptSources(Rv64InterruptEnable.external)
  rv64UnmaskInterrupts()

  result = checkFileEnableBit()
  guard result == 0 else { return result }
  result = checkPriorityOrder()
  guard result == 0 else { return result }
  result = checkPriorityThreshold()
  guard result == 0 else { return result }
  result = checkDeviceMSIRoute()
  guard result == 0 else { return result }
  result = checkRTCLevelRoute()
  guard result == 0 else { return result }

  _ = rv64MaskInterrupts()
  sourceEnable(highEdgeSource, false)
  sourceEnable(lowEdgeSource, false)
  guard load(perCPU, Rv64PerCPULayout.exceptionNesting) == 0,
    load(perCPU, Rv64PerCPULayout.threadWork) == 0
  else { return 0x80 }
  return 0
}
