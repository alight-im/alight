import KCore

// The storage controller of section 5.2 (Tarwin.md): a PCI NVM Express 1.4
// controller, the boot device of every machine that is not a phone. It is a
// `HostedDeviceRegisters` register block behind the first base address
// register of an endpoint in the hosted PCI Express hierarchy, it fetches
// its submission queues, moves its data and writes its completions by DMA
// through the machine's IOMMU under its function's requester identity, as
// the hardware does, and it interrupts through the function's MSI-X table
// or interrupt pin. The backing store is sparse: an unwritten or
// deallocated block reads as zero and costs nothing.
//
// Commands execute in the controller's time on the machine counter, in
// submission order: the completion order the driver sees is one hardware
// is allowed to produce, and a completion is never visible before its data
// is in memory or on the medium. Everything a driver can observe is
// register and memory behavior: queue entries it wrote, completions it
// reads, doorbells it rings. Register offsets and command encodings are
// NVMe 1.4's.

/// Where the controller's DMA goes. `HostedIOMMU` conforms without another
/// word: a transfer is what the device's own domain maps, anything else
/// ends short and is recorded as the unit's fault. A composition without
/// translation wires an identity access of its own.
public protocol HostedNVMeMemoryAccess: Sendable {
  func deviceRead(device: UInt64, address: UInt64, into buffer: UnsafeMutableRawBufferPointer) -> Int
  func deviceWrite(device: UInt64, address: UInt64, from bytes: UnsafeRawBufferPointer) -> Int
}

extension HostedIOMMU: HostedNVMeMemoryAccess {}

/// The size of one namespace, in logical blocks of 4 KiB.
public struct HostedNVMeNamespaceDescription: Sendable, Equatable {
  public let blocks: UInt64
  public init?(blocks: UInt64) {
    guard blocks > 0, blocks <= 1 << 40 else { return nil }
    self.blocks = blocks
  }
}

/// One queue's state as the controller keeps it.
struct NVMeQueueState {
  var sqBase: UInt64 = 0
  var sqEntries = 0
  var sqTail = 0
  var sqHead = 0
  var cqBase: UInt64 = 0
  var cqEntries = 0
  var cqHead = 0
  var cqTail = 0
  var cqPhase = 1
  var cqVector: UInt16 = 0
  var cqInterrupts = false
  var cqCreated = false
  var sqCreated = false
}

/// A command the controller is executing.
struct NVMeExecution {
  var completeAt: UInt64
  var queue: Int
  var cid: UInt16
  var sqHead: UInt16
  /// The completion's 16-bit status field without its phase bit: the NVMe
  /// status value shifted one up, zero for success.
  var status: UInt32
  var result: UInt32
}

/// NVMe 1.4 status values, as drivers decode them from the completion.
public enum HostedNVMeStatus {
  public static let success: UInt32 = 0
  public static let invalidOpcode: UInt32 = 0x01
  public static let invalidField: UInt32 = 0x02
  public static let dataTransferError: UInt32 = 0x04
  public static let internalError: UInt32 = 0x06
  public static let abortRequested: UInt32 = 0x07
  public static let invalidNamespace: UInt32 = 0x0B
  public static let lbaOutOfRange: UInt32 = 0x80
}

/// A PCI NVM Express 1.4 controller with a fixed set of namespaces.
///
/// The register block is `registerBytes` of device memory: the controller
/// registers of the first 4 KiB and the doorbells of every queue after
/// them, four bytes apart as a doorbell stride of zero has them. The
/// controller's state clears when it is reset: `CC.EN` written to zero, an
/// NVM subsystem reset write, or a reset of its PCI function reaching it
/// through the `onReset` of the description `functionDescription` makes.
/// The medium survives, as a real namespace's does.
public final class HostedNVMeController: HostedClockedDeviceRegisters, @unchecked Sendable {
  /// Bytes of device memory the register block takes: 4 KiB of registers
  /// and the doorbells of 65 queues, rounded up to the base address
  /// register's power of two.
  public static let registerBytes: UInt64 = 16384
  /// The PCI class code of an NVMe mass storage controller.
  public static let classCode: UInt32 = 0x01_0802
  /// Logical block bytes of every namespace: the 4 KiB format a boot
  /// device is formatted in.
  public static let blockShift: UInt64 = 12
  public static let blockBytes: Int = 1 << blockShift
  /// Entries a queue may hold at most.
  public static let maximumQueueEntries = 64

  private weak var machine: HostedMachine?
  private let memoryAccess: any HostedNVMeMemoryAccess
  /// The DMA identity while nothing PCI is composed: a board device.
  private let standaloneDevice: UInt64
  private let lock = HostMonitor()

  /// Counter ticks one command takes, from submission doorbell to
  /// completion visible.
  private let executionTicks: UInt64
  /// Counter ticks the enable and disable transitions take.
  private let readyTicks: UInt64

  /// Sparse backing store of one namespace. Each block is `blockBytes` of
  /// host memory, present only once written.
  private final class Namespace {
    let blocks: UInt64
    var present: [UInt64: UnsafeMutableRawPointer] = [:]
    /// Blocks written and not deallocated since: the identify data's NUSE.
    var used: UInt64 = 0

    init(blocks: UInt64) { self.blocks = blocks }

    func block(_ index: UInt64) -> UnsafeMutableRawPointer {
      if let page = present[index] { return page }
      // Invariant: the allocation is freed in `clear` and at deinit.
      let page = UnsafeMutableRawPointer.allocate(
        byteCount: HostedNVMeController.blockBytes, alignment: HostedNVMeController.blockBytes)
      page.initializeMemory(as: UInt8.self, repeating: 0, count: HostedNVMeController.blockBytes)
      present[index] = page
      used &+= 1
      return page
    }

    func existing(_ index: UInt64) -> UnsafeMutableRawPointer? { present[index] }

    func deallocate(_ index: UInt64) {
      if let page = present.removeValue(forKey: index) {
        page.deallocate()
        used &-= 1
      }
    }

    func clear() {
      for (_, page) in present { page.deallocate() }
      present.removeAll()
      used = 0
    }

    deinit { clear() }
  }

  /// One zeroed block, the medium's answer to a read of what was never
  /// written. Never written by anyone, never freed: controllers share it.
  // Invariant: read-only after this initialization, so sharing it across
  // controllers and threads is safe; it is never freed because it is the
  // medium's zero for the machine's life.
  private nonisolated(unsafe) static let zeroBlock: UnsafeMutableRawPointer = {
    let page = UnsafeMutableRawPointer.allocate(byteCount: blockBytes, alignment: blockBytes)
    page.initializeMemory(as: UInt8.self, repeating: 0, count: blockBytes)
    return page
  }()

  private var namespaces: [Namespace] = []
  /// The PCI function the controller sits behind.
  private var function: HostedPCIFunction?

  // MARK: Register state

  private var enabled = false
  private var ready = false
  private var faulted = false
  /// Non-nil while an enable or disable transition is in flight.
  private var transitionAt: UInt64?
  private var transitionToReady = false
  private var configuration: UInt32 = 0
  /// 0 not shut down, 1 processing, 2 complete.
  private var shutdownState = 0
  /// INTM, the mask pin-based and MSI interrupts answer to. Bits above
  /// the vectors the controller has are meaningless and never set.
  private var interruptMask: UInt32 = 0
  /// The controller's internal interrupt status register of pin-based and
  /// MSI operation: one bit per vector whose unmasked completion queues
  /// hold something unacknowledged. MSI-X uses the table's pending bits
  /// instead, as NVMe has it.
  private var interruptStatus: UInt32 = 0
  private var adminAttributes: UInt32 = 0
  private var adminSQ: UInt64 = 0
  private var adminCQ: UInt64 = 0
  private var subsystemResetOccurred = false

  /// qid 0 is the admin queue; 1 to `queueCapacity` the I/O queues.
  private var queues: [NVMeQueueState]
  /// Executing commands in submission order; deadlines are monotone in it
  /// because every command takes `executionTicks`.
  private var executing: [NVMeExecution] = []
  /// Completion queues with an interrupt owed: a message was sent or the
  /// pin is driven for what they hold, and nothing new is owed until the
  /// driver consumes it.
  private var interruptRaised = Set<Int>()
  private var pinDriven = false
  /// Completions that could not be written to memory: the unit refused.
  private var lostCompletions: UInt64 = 0
  /// Doorbell writes outside their queue or beyond its size.
  private var strayDoorbells: UInt64 = 0

  public let queueCapacity: Int

  /// A controller with namespaces indexed as NVMe names them, from 1.
  /// `memoryAccess` is where its DMA goes, typically the machine's IOMMU;
  /// `standaloneDevice` is the identity its transfers carry until it sits
  /// behind a PCI function. Nil for an empty namespace list or a queue
  /// capacity outside 1 to 64.
  public init?(
    machine: HostedMachine, memoryAccess: any HostedNVMeMemoryAccess,
    namespaces: [HostedNVMeNamespaceDescription], queueCapacity: Int = 16,
    executionTicks: UInt64 = 1_000, readyTicks: UInt64 = 500,
    standaloneDevice: UInt64 = 0
  ) {
    guard !namespaces.isEmpty, namespaces.count <= 64,
      queueCapacity >= 1, queueCapacity <= 64, executionTicks > 0
    else { return nil }
    self.machine = machine
    self.memoryAccess = memoryAccess
    self.standaloneDevice = standaloneDevice
    self.executionTicks = executionTicks
    self.readyTicks = readyTicks
    self.queueCapacity = queueCapacity
    self.namespaces = namespaces.map { Namespace(blocks: $0.blocks) }
    queues = [NVMeQueueState](repeating: NVMeQueueState(), count: queueCapacity + 1)
  }

  private func now() -> UInt64 { machine?.counter() ?? 0 }

  // MARK: PCI composition

  /// The endpoint description of this controller for the hosted PCI
  /// Express hierarchy: the register block behind BAR0, one MSI-X vector
  /// per completion queue in the table BAR, the wired pin behind interrupt
  /// pin A when `interruptLine` names a line. Function-level reset and
  /// power loss clear the controller, as the hardware's do.
  public func functionDescription(interruptLine: Int? = nil) -> HostedPCIFunctionDescription? {
    guard let bar = HostedPCIBar(byteCount: Self.registerBytes, registers: self, is64Bit: true)
    else { return nil }
    var description = HostedPCIFunctionDescription(
      vendor: 0x1AF4, device: 0x4E56, classCode: Self.classCode)
    description.bars[0] = bar
    description.messageTableVectors = queueCapacity + 1
    description.messageTableBar = 2
    description.interruptLine = interruptLine
    description.keepsStateInLowPower = false
    description.functionLevelReset = true
    description.onReset = { [weak self] _ in self?.hardwareReset() }
    return description
  }

  /// The controller's function in the hierarchy: the requester identity
  /// its DMA carries and the messages and pin it interrupts through. Call
  /// once the description has been inserted.
  public func attach(to function: HostedPCIFunction) {
    lock.withLock { self.function = function }
  }

  /// What the controller's DMA is named by at this moment. Nil when the
  /// function is gone or was never given and no standalone identity was
  /// either: transfers are refused whole.
  private func dmaIdentity() -> UInt64? {
    if let function, let slot = function.messageSlot { return slot }
    if function == nil, standaloneDevice != 0 { return standaloneDevice }
    return nil
  }

  private func mayMaster() -> Bool {
    guard let function else { return true }
    return function.canMaster
  }

  // MARK: DMA

  /// Reads memory at `address` into the whole of `buffer`. False when the
  /// transfer did not complete whole; the IOMMU has recorded what it
  /// refused, and nothing partial is treated as present.
  private func readMemory(_ address: UInt64, into buffer: UnsafeMutableRawBufferPointer) -> Bool {
    guard mayMaster(), let identity = dmaIdentity() else { return false }
    return memoryAccess.deviceRead(device: identity, address: address, into: buffer) == buffer.count
  }

  private func writeMemory(_ address: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    guard mayMaster(), let identity = dmaIdentity() else { return false }
    return memoryAccess.deviceWrite(device: identity, address: address, from: bytes) == bytes.count
  }

  private func readQword(_ address: UInt64) -> UInt64? {
    var value: UInt64 = 0
    let ok = withUnsafeMutableBytes(of: &value) { readMemory(address, into: $0) }
    return ok ? value : nil
  }

  // MARK: Reset

  /// Takes every queue and register back to power-on. Called through the
  /// function description's `onReset` with no lock of the hierarchy held.
  private func hardwareReset() {
    lock.withLock { resetLocked() }
    machine?.noteClockedDevice(self)
  }

  /// A controller-level reset. `controllerReset` is the CC.EN falling
  /// reset alone, the one reset in which NVMe preserves the Admin Queue
  /// registers AQA, ASQ and ACQ while resetting the queues they describe.
  private func resetLocked(controllerReset: Bool = false) {
    enabled = false
    ready = false
    faulted = false
    transitionAt = nil
    configuration = 0
    shutdownState = 0
    if !controllerReset {
      adminAttributes = 0
      adminSQ = 0
      adminCQ = 0
    }
    interruptMask = 0
    interruptStatus = 0
    subsystemResetOccurred = false
    for index in queues.indices { queues[index] = NVMeQueueState() }
    executing.removeAll()
    interruptRaised.removeAll()
    drivePinLocked(asserted: false)
  }

  // MARK: Register access

  /// The bits of INTM that exist: pin and MSI interrupt masking has 32
  /// vectors at most, and this controller has one more vector than its
  /// queue capacity.
  private var maskWidth: UInt32 {
    let vectors = min(queueCapacity + 1, 32)
    return vectors == 32 ? .max : (UInt32(1) << UInt32(vectors)) - 1
  }

  private var capabilities: UInt64 {
    var cap = UInt64(Self.maximumQueueEntries - 1) // MQES
    cap |= 1 << 16 // CQR: contiguous queues required
    cap |= 10 << 24 // TO: ten 500 ms units
    cap |= 1 << 36 // NSSRS
    cap |= 1 << 37 // CSS bit 0: the NVM command set
    return cap
  }

  public func load(offset: UInt64, width: Int) -> UInt64 {
    let value: UInt64 = lock.withLock {
      refreshLocked()
      if offset >= 0x1000 {
        // Doorbells are write-only.
        return 0
      }
      switch offset {
      case 0x00: return capabilities
      case 0x04: return UInt64(capabilities >> 32)
      case 0x08: return 0x0001_0400
      case 0x0C, 0x10: return UInt64(interruptMask)
      case 0x14: return UInt64(configuration)
      case 0x1C:
        var status: UInt32 = 0
        if ready { status |= 1 }
        if faulted { status |= 2 }
        status |= UInt32(shutdownState) << 2
        if subsystemResetOccurred { status |= 1 << 4 }
        return UInt64(status)
      case 0x24: return UInt64(adminAttributes)
      case 0x28: return width == 8 ? adminSQ : adminSQ & 0xFFFF_FFFF
      case 0x2C: return adminSQ >> 32
      case 0x30: return width == 8 ? adminCQ : adminCQ & 0xFFFF_FFFF
      case 0x34: return adminCQ >> 32
      default: return 0
      }
    }
    // The access may itself have consumed or rearmed time-dependent work;
    // publish it even when the driver reached the controller through a PCI
    // memory window rather than a direct device-memory mapping.
    machine?.noteClockedDevice(self)
    return value
  }

  /// Merges a dword or qword register write into `old`. `high` is the
  /// upper half's offset.
  private func merge64(_ old: UInt64, _ value: UInt64, width: Int, high: Bool) -> UInt64 {
    if width == 8 { return value }
    let half = value & 0xFFFF_FFFF
    if high { return (old & 0xFFFF_FFFF) | half << 32 }
    return (old & 0xFFFF_FFFF_0000_0000) | half
  }

  public func store(offset: UInt64, width: Int, value: UInt64) {
    lock.withLock {
      refreshLocked()
      if offset >= 0x1000 {
        doorbellLocked(offset: offset, value: UInt32(truncatingIfNeeded: value))
        return
      }
      switch offset {
      case 0x0C:
        interruptMask |= UInt32(truncatingIfNeeded: value)
        interruptMask &= maskWidth
        updateInterruptsLocked()
      case 0x10:
        interruptMask &= ~(UInt32(truncatingIfNeeded: value) & maskWidth)
        updateInterruptsLocked()
      case 0x14: configureLocked(UInt32(truncatingIfNeeded: value))
      case 0x1C:
        // NSSRO is the one writable bit of CSTS, cleared by writing one.
        if value & 0x10 != 0 { subsystemResetOccurred = false }
      case 0x20:
        if UInt32(truncatingIfNeeded: value) == 0x4E56_4D65 {
          resetLocked()
          subsystemResetOccurred = true
        }
      case 0x24: adminAttributes = UInt32(truncatingIfNeeded: value)
      case 0x28: adminSQ = merge64(adminSQ, value, width: width, high: false)
      case 0x2C: adminSQ = merge64(adminSQ, value, width: width, high: true)
      case 0x30: adminCQ = merge64(adminCQ, value, width: width, high: false)
      case 0x34: adminCQ = merge64(adminCQ, value, width: width, high: true)
      default: break
      }
    }
    machine?.noteClockedDevice(self)
  }

  /// A write of CC. The enable edge captures the admin queue registers
  /// into queue zero; the falling edge is the controller reset of NVMe
  /// 1.4's reset section.
  private func configureLocked(_ value: UInt32) {
    let wasEnabled = enabled
    configuration = value
    let wantsEnabled = value & 1 != 0
    let shutdownNotice = (value >> 14) & 3
    if wantsEnabled, !wasEnabled {
      // Entry sizes, the memory page size and the command set are the
      // ones the controller implements or it faults rather than comes up.
      let sqes = (value >> 16) & 0xF
      let cqes = (value >> 20) & 0xF
      let mps = (value >> 7) & 0xF
      let css = (value >> 4) & 0x7
      guard sqes == 6, cqes == 4, mps == 0, css == 0 else {
        faulted = true
        return
      }
      enabled = true
      transitionAt = now() &+ readyTicks
      transitionToReady = true
      var admin = NVMeQueueState()
      admin.sqBase = adminSQ
      admin.cqBase = adminCQ
      admin.sqEntries = Int(adminAttributes & 0xFFF) + 1
      admin.cqEntries = Int((adminAttributes >> 16) & 0xFFF) + 1
      admin.sqCreated = true
      admin.cqCreated = true
      admin.cqVector = 0
      admin.cqInterrupts = true
      queues[0] = admin
    } else if !wantsEnabled, wasEnabled {
      resetLocked(controllerReset: true)
    }
    if wantsEnabled, shutdownNotice != 0, shutdownState == 0 {
      // A normal shutdown completes what executes before it is done; an
      // abrupt one drops it.
      if shutdownNotice == 2 {
        executing.removeAll()
        shutdownState = 2
      } else {
        shutdownState = 1
      }
    }
  }

  // MARK: Doorbells and execution

  /// 0x1000 + 8y is queue y's submission tail doorbell, +4 its completion
  /// head doorbell.
  private func doorbellLocked(offset: UInt64, value: UInt32) {
    let index = (offset - 0x1000) / 4
    let queue = Int(index / 2)
    guard queue >= 0, queue <= queueCapacity, queues[queue].sqCreated || index & 1 == 1 else {
      strayDoorbells &+= 1
      return
    }
    guard ready, shutdownState != 2 else { return }
    if index & 1 == 0 {
      guard queues[queue].sqCreated, Int(value) < max(queues[queue].sqEntries, 1) else {
        strayDoorbells &+= 1
        return
      }
      queues[queue].sqTail = Int(value)
      submitLocked(queue: queue)
    } else {
      guard queues[queue].cqCreated, Int(value) < max(queues[queue].cqEntries, 1) else {
        strayDoorbells &+= 1
        return
      }
      queues[queue].cqHead = Int(value)
      updateInterruptsLocked()
    }
  }

  /// Reads the entries of `queue` between its head and its new tail and
  /// starts their execution. Queue memory the unit refuses consumes the
  /// entry with a data transfer error, as a faulting controller must
  /// rather than hang every queue behind it.
  private func submitLocked(queue: Int) {
    let now = now()
    while queues[queue].sqHead != queues[queue].sqTail {
      let entries = max(queues[queue].sqEntries, 1)
      let head = queues[queue].sqHead
      queues[queue].sqHead = (head + 1) % entries
      let sqHeadAfter = UInt16(queues[queue].sqHead)
      var command = [UInt8](repeating: 0, count: 64)
      let address = queues[queue].sqBase &+ UInt64(head) &* 64
      let read = command.withUnsafeMutableBytes { readMemory(address, into: $0) }
      let cid = UInt16(command[2]) | UInt16(command[3]) << 8
      let execution: NVMeExecution
      if read {
        execution = executeLocked(queue: queue, command: command, sqHead: sqHeadAfter, now: now)
      } else {
        execution = NVMeExecution(
          completeAt: now &+ executionTicks, queue: queue, cid: cid, sqHead: sqHeadAfter,
          status: HostedNVMeStatus.dataTransferError << 1, result: 0)
      }
      executing.append(execution)
    }
  }

  // MARK: Time

  /// The next work the controller has on the machine counter. Execution
  /// deadlines are appended in counter order, so the first outstanding
  /// command is the earliest; a ready transition can be earlier still.
  public var hostedClockDeadline: UInt64? {
    lock.withLock {
      var next = transitionAt
      if let completion = executing.first?.completeAt,
        next == nil || completion < next! {
        next = completion
      }
      return next
    }
  }

  /// Hardware time advances without a register access: write the
  /// completions and finish the transitions whose deadline has passed.
  public func advanceHostedClock(now: UInt64) {
    lock.withLock { refreshLocked() }
  }

  /// Completes what is due, ends transitions whose time has passed and
  /// re-evaluates the interrupt outputs. The machine invokes it when time
  /// reaches a published deadline; a register access also runs it first,
  /// because hardware may already have done the work by then. It costs
  /// nothing when nothing is due.
  private func refreshLocked() {
    let now = now()
    if let transition = transitionAt, now >= transition {
      transitionAt = nil
      if transitionToReady { ready = true }
    }
    var wrote = false
    while let first = executing.first, first.completeAt <= now {
      executing.removeFirst()
      writeCompletionLocked(first)
      wrote = true
    }
    if shutdownState == 1, executing.isEmpty { shutdownState = 2 }
    if wrote { updateInterruptsLocked() }
  }

  /// The completion entry of an execution at its queue's completion tail.
  /// Layout of NVMe 1.4's figure: DW0 the result, DW2 the submission head
  /// and queue, DW3 the command identifier, the phase in bit 16 and the
  /// status field above it.
  private func writeCompletionLocked(_ execution: NVMeExecution) {
    let queue = execution.queue
    guard queue >= 0, queue <= queueCapacity, queues[queue].cqCreated else { return }
    let entries = max(queues[queue].cqEntries, 1)
    let tail = queues[queue].cqTail
    var bytes = [UInt8](repeating: 0, count: 16)
    put32(&bytes, 0, execution.result)
    put32(&bytes, 8, UInt32(execution.sqHead) | UInt32(queue) << 16)
    let phase = UInt32(queues[queue].cqPhase & 1)
    put32(&bytes, 12, UInt32(execution.cid) | (execution.status | phase) << 16)
    let address = queues[queue].cqBase &+ UInt64(tail) &* 16
    let written = bytes.withUnsafeBytes { writeMemory(address, from: $0) }
    if !written { lostCompletions &+= 1 }
    queues[queue].cqTail = (tail + 1) % entries
    if queues[queue].cqTail == 0 { queues[queue].cqPhase ^= 1 }
  }

  private func put32(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
    for index in 0..<4 {
      bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * UInt32(index)))
    }
  }

  private func put16(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt16) {
    bytes[offset] = UInt8(truncatingIfNeeded: value)
    bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
  }

  private func put64(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt64) {
    for index in 0..<8 {
      bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * UInt32(index)))
    }
  }

  private func ascii(_ bytes: inout [UInt8], _ offset: Int, _ width: Int, _ string: String) {
    let data = Array(string.utf8)
    for index in 0..<width {
      bytes[offset + index] = index < data.count ? data[index] : 0x20
    }
  }

  // MARK: Interrupts

  /// Whether a completion queue holds entries the driver has not consumed:
  /// what an interrupt of this controller means.
  private func queueUnconsumed(_ queue: Int) -> Bool {
    queues[queue].cqTail != queues[queue].cqHead
  }

  /// Whether an interrupt vector has an interrupt-enabled completion
  /// queue holding entries the driver has not consumed.
  private func vectorUnconsumed(_ vector: UInt32) -> Bool {
    for queue in 0...queueCapacity
    where queues[queue].cqCreated && queues[queue].cqInterrupts
      && UInt32(queues[queue].cqVector) == vector && queueUnconsumed(queue) {
      return true
    }
    return false
  }

  /// Recomputes the controller's interrupt outputs from the completion
  /// queues and the interrupt mask. MSI-X is the table's behavior: a
  /// queue already non-empty owes nothing new until the driver has
  /// consumed what it holds, the empty-to-non-empty edge of the queue's
  /// vector, and masking and pending are the MSI-X capability's. In
  /// pin-based and MSI operation the internal IS bit of a vector is set
  /// only while the vector is unmasked and one of its interrupt-enabled
  /// completion queues is non-empty; the pin is their level, while MSI
  /// sends on a bit's rising edge and on unmasking a vector that already
  /// has unacknowledged completions.
  private func updateInterruptsLocked() {
    let delivery = function?.interruptDelivery() ?? .pin
    if delivery == .messageTable, let function {
      interruptStatus = 0
      for queue in 0...queueCapacity where queues[queue].cqCreated && queues[queue].cqInterrupts {
        if queueUnconsumed(queue) {
          if !interruptRaised.contains(queue) {
            interruptRaised.insert(queue)
            _ = function.signalMessage(Int(queues[queue].cqVector))
          }
        } else {
          interruptRaised.remove(queue)
        }
      }
      drivePinLocked(asserted: false)
      return
    }

    var status: UInt32 = 0
    var vectors = maskWidth
    // A masked vector sets no IS bit. What is still unconsumed asserts
    // the bit when the mask write that clears it is made.
    while vectors != 0 {
      let vector = vectors.trailingZeroBitCount
      vectors &= vectors - 1
      let bit = UInt32(1) << UInt32(vector)
      if interruptMask & bit == 0, vectorUnconsumed(UInt32(vector)) { status |= bit }
    }
    let oldStatus = interruptStatus
    let rising = status & ~oldStatus
    let partiallyCleared = oldStatus & ~status != 0 && status != 0
    interruptStatus = status

    if delivery == .messages, let function {
      var bits = rising
      // In multiple-message MSI, acknowledging one vector while another
      // remains active is itself reportable: the controller sends a
      // message on a vector whose IS bit is set even though that bit was
      // already set.
      if bits == 0, partiallyCleared { bits = status & ~(status - 1) }
      while bits != 0 {
        let vector = bits.trailingZeroBitCount
        bits &= bits - 1
        _ = function.signalMessage(vector)
      }
      drivePinLocked(asserted: false)
    } else {
      drivePinLocked(asserted: status != 0)
    }
  }

  private func drivePinLocked(asserted: Bool) {
    guard asserted != pinDriven else { return }
    pinDriven = asserted
    guard let function else { return }
    _ = function.setInterruptPin(asserted: asserted)
  }

  // MARK: Command execution

  private func answered(
    _ base: NVMeExecution, status: UInt32, result: UInt32 = 0
  ) -> NVMeExecution {
    NVMeExecution(
      completeAt: base.completeAt, queue: base.queue, cid: base.cid, sqHead: base.sqHead,
      status: status << 1, result: result)
  }

  /// Starts one command. The transfer itself happens here, before the
  /// completion goes out `executionTicks` from now: when hardware may move
  /// the data is any time before the completion is visible.
  private func executeLocked(
    queue: Int, command: [UInt8], sqHead: UInt16, now: UInt64
  ) -> NVMeExecution {
    let cid = UInt16(command[2]) | UInt16(command[3]) << 8
    let base = NVMeExecution(
      completeAt: now &+ executionTicks, queue: queue, cid: cid, sqHead: sqHead, status: 0,
      result: 0)
    let opcode = command[0]
    if queue == 0 {
      return adminLocked(base, opcode: opcode, command: command)
    }
    guard shutdownState == 0 else {
      return answered(base, status: HostedNVMeStatus.internalError)
    }
    switch opcode {
    case 0x00: return flushLocked(base, command: command)
    case 0x01: return transferLocked(base, command: command, write: true)
    case 0x02: return transferLocked(base, command: command, write: false)
    case 0x08: return writeZeroesLocked(base, command: command)
    case 0x09: return datasetLocked(base, command: command)
    default: return answered(base, status: HostedNVMeStatus.invalidOpcode)
    }
  }

  private func dword(_ command: [UInt8], _ dword: Int) -> UInt32 {
    let offset = dword * 4
    return UInt32(command[offset]) | UInt32(command[offset + 1]) << 8
      | UInt32(command[offset + 2]) << 16 | UInt32(command[offset + 3]) << 24
  }

  private func qword(_ command: [UInt8], _ index: Int) -> UInt64 {
    UInt64(dword(command, index)) | UInt64(dword(command, index + 1)) << 32
  }

  // MARK: Admin commands

  private func adminLocked(
    _ base: NVMeExecution, opcode: UInt8, command: [UInt8]
  ) -> NVMeExecution {
    switch opcode {
    case 0x00: // Delete I/O submission queue.
      let qid = Int(dword(command, 10) & 0xFFFF)
      guard qid >= 1, qid <= queueCapacity, queues[qid].sqCreated else {
        return answered(base, status: HostedNVMeStatus.invalidField)
      }
      queues[qid].sqCreated = false
      return base
    case 0x01: // Create I/O submission queue.
      let qid = Int(dword(command, 10) & 0xFFFF)
      let entries = Int(dword(command, 10) >> 16 & 0xFFFF) + 1
      let flags = dword(command, 11)
      let cqid = Int(flags >> 16)
      let address = qword(command, 6)
      guard qid >= 1, qid <= queueCapacity, !queues[qid].sqCreated,
        entries >= 2, entries <= Self.maximumQueueEntries,
        cqid >= 1, cqid <= queueCapacity, queues[cqid].cqCreated,
        address & 0xFFF == 0
      else { return answered(base, status: HostedNVMeStatus.invalidField) }
      queues[qid].sqBase = address
      queues[qid].sqEntries = entries
      queues[qid].sqTail = 0
      queues[qid].sqHead = 0
      queues[qid].sqCreated = true
      return base
    case 0x04: // Delete I/O completion queue.
      let qid = Int(dword(command, 10) & 0xFFFF)
      guard qid >= 1, qid <= queueCapacity, queues[qid].cqCreated else {
        return answered(base, status: HostedNVMeStatus.invalidField)
      }
      queues[qid].cqCreated = false
      interruptRaised.remove(qid)
      return base
    case 0x05: // Create I/O completion queue.
      let qid = Int(dword(command, 10) & 0xFFFF)
      let entries = Int(dword(command, 10) >> 16 & 0xFFFF) + 1
      let flags = dword(command, 11)
      let vector = UInt16(truncatingIfNeeded: flags >> 16)
      let interrupts = flags & 0x2 != 0
      let address = qword(command, 6)
      guard qid >= 1, qid <= queueCapacity, !queues[qid].cqCreated,
        entries >= 2, entries <= Self.maximumQueueEntries,
        !interrupts || Int(vector) <= queueCapacity,
        address & 0xFFF == 0
      else { return answered(base, status: HostedNVMeStatus.invalidField) }
      queues[qid].cqBase = address
      queues[qid].cqEntries = entries
      queues[qid].cqTail = 0
      queues[qid].cqHead = 0
      queues[qid].cqPhase = 1
      queues[qid].cqVector = vector
      queues[qid].cqInterrupts = interrupts
      queues[qid].cqCreated = true
      return base
    case 0x06: return identifyLocked(base, command: command)
    case 0x08: // Abort: the command completes with the abort status.
      let targetCid = UInt16(truncatingIfNeeded: dword(command, 10))
      let targetQueue = Int(dword(command, 10) >> 16)
      // Bounded by the queues' sizes: outstanding commands are a constant.
      if let index = executing.firstIndex(where: {
        $0.cid == targetCid && $0.queue == targetQueue
      }) {
        executing[index].status = HostedNVMeStatus.abortRequested << 1
        return base
      }
      return answered(base, status: HostedNVMeStatus.invalidField)
    case 0x09: return featuresLocked(base, command: command, set: true)
    case 0x0A: return featuresLocked(base, command: command, set: false)
    case 0x80: return formatLocked(base, command: command)
    default: return answered(base, status: HostedNVMeStatus.invalidOpcode)
    }
  }

  private func identifyLocked(_ base: NVMeExecution, command: [UInt8]) -> NVMeExecution {
    let cns = dword(command, 10) & 0xFF
    let nsid = dword(command, 1)
    var page = [UInt8](repeating: 0, count: 4096)
    switch cns {
    case 0: // Identify namespace.
      guard nsid >= 1, Int(nsid) <= namespaces.count else {
        return answered(base, status: HostedNVMeStatus.invalidNamespace)
      }
      let space = namespaces[Int(nsid) - 1]
      put64(&page, 0, space.blocks) // NSZE
      put64(&page, 8, space.blocks) // NCAP
      put64(&page, 16, space.used) // NUSE
      page[24] = 0 // NSFEAT
      page[25] = 0 // NLBAF: one format
      page[26] = 0 // FLBAS: format 0
      // LBAF0: no metadata, 4 KiB blocks.
      page[130] = UInt8(Self.blockShift)
    case 1: // Identify controller.
      put16(&page, 0, 0x1AF4)
      put16(&page, 2, 0x1AF4)
      ascii(&page, 4, 20, "HostedNVMe0001")
      ascii(&page, 24, 40, "Tessera Hosted NVMe")
      ascii(&page, 64, 8, "1.4")
      page[72] = 3 // RAB
      page[77] = 6 // MDTS: at most 128 KiB a command in 4 KiB pages
      put16(&page, 78, 1) // CNTLID
      put32(&page, 80, 0x0001_0400) // VER
      put32(&page, 516, UInt32(namespaces.count)) // NN
      // SQES and CQES: exactly the 64-byte submission and 16-byte
      // completion entries the register interface accepts, minimum and
      // maximum nibbles alike.
      page[512] = 0x66
      page[513] = 0x44
      // ONCS: dataset management and write zeroes, no compare, no
      // write-uncorrectable, no reservations.
      put16(&page, 520, 1 << 2 | 1 << 3)
      page[524] = 2 // FNA: cryptographic erase is supported; formats may name one namespace
      // VWC remains zero: the sparse medium is non-volatile at completion,
      // so a flush has nothing cached to commit.
    case 2: // Active namespace list.
      for index in 0..<min(namespaces.count, 1024) {
        put32(&page, index * 4, UInt32(index + 1))
      }
    case 6 where dword(command, 11) >> 24 == 0:
      // NVM command-set-specific Identify Controller. This controller's
      // only inherent Write Zeroes ceiling is NLB's sixteen bits: with 4
      // KiB blocks and pages that is 2^16 controller pages. Dataset range
      // lengths are their thirty-two-bit wire values; the medium's own
      // capacity, not a lower controller table, bounds what is valid.
      page[1] = 16 // WZSL
      put32(&page, 4, UInt32.max) // DMRSL
      put64(&page, 8, UInt64.max) // DMSL
    default:
      return answered(base, status: HostedNVMeStatus.invalidField)
    }
    guard writePRP(command, from: page) else {
      return answered(base, status: HostedNVMeStatus.dataTransferError)
    }
    return base
  }

  /// Number-of-queues is the one feature this controller has; the rest of
  /// the feature space answers invalid field, as hardware does for what
  /// it does not implement.
  private func featuresLocked(
    _ base: NVMeExecution, command: [UInt8], set: Bool
  ) -> NVMeExecution {
    let fid = dword(command, 10) & 0xFF
    guard fid == 0x07 else {
      return answered(base, status: HostedNVMeStatus.invalidField)
    }
    let granted = UInt32(queueCapacity - 1)
    return answered(base, status: 0, result: granted | granted << 16)
  }

  /// Format NVM. The controller has exactly one format, 4 KiB blocks with
  /// no metadata and no protection information; formatting to it removes
  /// every logical block's contents. In the sparse medium removal is
  /// deallocation, which is a cryptographic erase's zero answer as well as
  /// a user-data erase's: nothing reads the old bytes again. NSID
  /// `0xFFFF_FFFF` formats every namespace, as NVMe 1.4 names it.
  private func formatLocked(_ base: NVMeExecution, command: [UInt8]) -> NVMeExecution {
    let nsid = dword(command, 1)
    let settings = dword(command, 10)
    let format = settings & 0xF
    let metadata = settings & 0x10 != 0
    // NVMe 1.4 dword 10: PI is bits 5–7, PIL bit 8 and SES bits 9–11.
    let protection = settings & 0x1E0 != 0
    let erase = (settings >> 9) & 0x7
    let reserved = settings & ~UInt32(0xFFF)
    guard format == 0, !metadata, !protection, erase <= 2, reserved == 0 else {
      return answered(base, status: HostedNVMeStatus.invalidField)
    }
    if nsid == 0xFFFF_FFFF {
      for space in namespaces { space.clear() }
      return base
    }
    guard nsid >= 1, Int(nsid) <= namespaces.count else {
      return answered(base, status: HostedNVMeStatus.invalidNamespace)
    }
    namespaces[Int(nsid) - 1].clear()
    return base
  }

  // MARK: PRP walking

  /// The physical pages a command's data covers, in order: PRP1, then
  /// PRP2 as a second page or as the list page. The first entry keeps its
  /// low bits: the first address may be offset in its page. Nil when the
  /// list memory cannot be read, is misaligned or cannot carry the byte
  /// count. Chained lists are refused, as this hardware does not follow
  /// them.
  private func prpPages(_ command: [UInt8], byteCount: UInt64) -> [UInt64]? {
    let prp1 = qword(command, 6)
    let prp2 = qword(command, 8)
    guard byteCount > 0 else { return [] }
    let pageBytes = UInt64(Self.blockBytes)
    let firstRoom = pageBytes - (prp1 & 0xFFF)
    if byteCount <= firstRoom { return [prp1] }
    if byteCount <= firstRoom + pageBytes {
      guard prp2 != 0 else { return nil }
      return [prp1, prp2]
    }
    return prpList(command, byteCount: byteCount)
  }

  /// The list-walk half of `prpPages`, separated so the arithmetic is
  /// auditable: PRP2 names one list page of eight-byte entries, the first
  /// entry is the transfer's second page, and `byteCount` never exceeds
  /// what one page of entries carries (2 MiB, above every MDTS this
  /// controller reports).
  private func prpList(_ command: [UInt8], byteCount: UInt64) -> [UInt64]? {
    let prp1 = qword(command, 6)
    let list = qword(command, 8)
    let pageBytes = UInt64(Self.blockBytes)
    guard list & 0xFFF == 0 else { return nil }
    var pages: [UInt64] = [prp1]
    var remaining = byteCount - (pageBytes - (prp1 & 0xFFF))
    var index: UInt64 = 0
    while remaining > 0 {
      guard index < 512, let entry = readQword(list &+ index &* 8) else { return nil }
      pages.append(entry)
      index &+= 1
      remaining = remaining > pageBytes ? remaining - pageBytes : 0
    }
    return pages
  }

  /// Writes a page of data to a command's PRP memory, for identify.
  private func writePRP(_ command: [UInt8], from data: [UInt8]) -> Bool {
    guard let pages = prpPages(command, byteCount: UInt64(data.count)), !pages.isEmpty
    else { return false }
    var done = 0
    var pageIndex = 0
    var offsetInPage = Int(pages[0] & 0xFFF)
    while done < data.count {
      guard pageIndex < pages.count else { return false }
      let pageBase = pages[pageIndex] & ~UInt64(0xFFF)
      let piece = min(Self.blockBytes - offsetInPage, data.count - done)
      let address = pageBase &+ UInt64(offsetInPage)
      let ok = data[done..<done + piece].withUnsafeBytes { writeMemory(address, from: $0) }
      guard ok else { return false }
      done += piece
      offsetInPage += piece
      if offsetInPage >= Self.blockBytes {
        offsetInPage = 0
        pageIndex += 1
      }
    }
    return true
  }

  // MARK: NVM commands

  private func flushLocked(_ base: NVMeExecution, command: [UInt8]) -> NVMeExecution {
    let nsid = dword(command, 1)
    guard nsid >= 1, Int(nsid) <= namespaces.count else {
      return answered(base, status: HostedNVMeStatus.invalidNamespace)
    }
    // The backing store is memory the machine never loses under the
    // controller: there is nothing to flush. The command still takes its
    // time, as the hardware's does.
    return base
  }

  /// The namespace and range every block command names. Nil when either
  /// is not this controller's; `error` says which.
  private func namespaceRange(
    _ command: [UInt8]
  ) -> (space: Namespace, first: UInt64, count: UInt64)? {
    let nsid = dword(command, 1)
    guard nsid >= 1, Int(nsid) <= namespaces.count else { return nil }
    let space = namespaces[Int(nsid) - 1]
    let first = qword(command, 10)
    let count = UInt64(dword(command, 12) & 0xFFFF) + 1
    guard first < space.blocks, count <= space.blocks - first else { return nil }
    return (space, first, count)
  }

  private func namespaceExists(_ command: [UInt8]) -> Bool {
    let nsid = dword(command, 1)
    return nsid >= 1 && Int(nsid) <= namespaces.count
  }

  /// Moves `count` blocks between the medium and the command's PRP
  /// memory, piecewise at memory page and backing block boundaries. False
  /// when the unit refuses a piece: the blocks before it have moved, as
  /// they would have on hardware, and the command ends in a data transfer
  /// error.
  private func moveBlocks(
    space: Namespace, first: UInt64, count: UInt64, command: [UInt8], write: Bool
  ) -> Bool {
    let total = count << Self.blockShift
    guard let pages = prpPages(command, byteCount: total) else { return false }
    var position: UInt64 = 0
    var pageIndex = 0
    var offsetInPage = pages.isEmpty ? 0 : Int(pages[0] & 0xFFF)
    while position < total {
      guard pageIndex < pages.count else { return false }
      // The backing piece this position is in: one block, never shared.
      let block = first + (position >> Self.blockShift)
      let blockOffset = Int(position & (UInt64(Self.blockBytes) - 1))
      let backing: UnsafeMutableRawPointer
      if write {
        backing = space.block(block)
      } else if let existing = space.existing(block) {
        backing = existing
      } else {
        backing = Self.zeroBlock
      }
      let blockRoom = Self.blockBytes - blockOffset
      let pageRoom = Self.blockBytes - offsetInPage
      let piece = min(min(blockRoom, pageRoom), Int(total - position))
      let pageBase = pages[pageIndex] & ~UInt64(0xFFF)
      let address = pageBase &+ UInt64(offsetInPage)
      // A write command moves memory into the medium, a read command the
      // medium into memory.
      let ok: Bool
      if write {
        ok = readMemory(
          address,
          into: UnsafeMutableRawBufferPointer(start: backing + blockOffset, count: piece))
      } else {
        ok = writeMemory(
          address, from: UnsafeRawBufferPointer(start: backing + blockOffset, count: piece))
      }
      guard ok else { return false }
      position &+= UInt64(piece)
      offsetInPage += piece
      if offsetInPage >= Self.blockBytes {
        offsetInPage = 0
        pageIndex += 1
      }
    }
    return true
  }

  private func transferLocked(
    _ base: NVMeExecution, command: [UInt8], write: Bool
  ) -> NVMeExecution {
    guard namespaceExists(command) else {
      return answered(base, status: HostedNVMeStatus.invalidNamespace)
    }
    guard let (space, first, count) = namespaceRange(command) else {
      return answered(base, status: HostedNVMeStatus.lbaOutOfRange)
    }
    guard moveBlocks(space: space, first: first, count: count, command: command, write: write)
    else {
      return answered(base, status: HostedNVMeStatus.dataTransferError)
    }
    return base
  }

  private func writeZeroesLocked(_ base: NVMeExecution, command: [UInt8]) -> NVMeExecution {
    guard namespaceExists(command) else {
      return answered(base, status: HostedNVMeStatus.invalidNamespace)
    }
    guard let (space, first, count) = namespaceRange(command) else {
      return answered(base, status: HostedNVMeStatus.lbaOutOfRange)
    }
    for block in first..<(first + count) {
      if let page = space.existing(block) {
        page.initializeMemory(as: UInt8.self, repeating: 0, count: Self.blockBytes)
      }
    }
    return base
  }

  private func datasetLocked(_ base: NVMeExecution, command: [UInt8]) -> NVMeExecution {
    guard namespaceExists(command) else {
      return answered(base, status: HostedNVMeStatus.invalidNamespace)
    }
    let rangeCount = Int(dword(command, 10) & 0xFF) + 1
    let deallocate = dword(command, 11) & 0x4 != 0
    guard deallocate, rangeCount <= 16 else {
      return answered(base, status: HostedNVMeStatus.invalidField)
    }
    // The ranges are the command's data, 16 bytes each: context
    // attributes, length in blocks, starting block.
    let byteCount = UInt64(rangeCount * 16)
    guard let pages = prpPages(command, byteCount: byteCount), !pages.isEmpty else {
      return answered(base, status: HostedNVMeStatus.dataTransferError)
    }
    var gathered = [UInt8](repeating: 0, count: rangeCount * 16)
    var done = 0
    var pageIndex = 0
    var offsetInPage = Int(pages[0] & 0xFFF)
    while done < gathered.count {
      guard pageIndex < pages.count else {
        return answered(base, status: HostedNVMeStatus.dataTransferError)
      }
      let pageBase = pages[pageIndex] & ~UInt64(0xFFF)
      let piece = min(Self.blockBytes - offsetInPage, gathered.count - done)
      let address = pageBase &+ UInt64(offsetInPage)
      let ok = gathered[done..<done + piece].withUnsafeMutableBytes {
        readMemory(address, into: $0)
      }
      guard ok else { return answered(base, status: HostedNVMeStatus.dataTransferError) }
      done += piece
      offsetInPage += piece
      if offsetInPage >= Self.blockBytes {
        offsetInPage = 0
        pageIndex += 1
      }
    }
    let space = namespaces[Int(dword(command, 1)) - 1]
    for index in 0..<rangeCount {
      let offset = index * 16
      let length = UInt32(gathered[offset + 4]) | UInt32(gathered[offset + 5]) << 8
        | UInt32(gathered[offset + 6]) << 16 | UInt32(gathered[offset + 7]) << 24
      var first: UInt64 = 0
      for byte in 0..<8 { first |= UInt64(gathered[offset + 8 + byte]) << (8 * UInt64(byte)) }
      guard length > 0 else { continue }
      let end = first &+ UInt64(length)
      guard first < space.blocks, end <= space.blocks else {
        return answered(base, status: HostedNVMeStatus.lbaOutOfRange)
      }
      var block = first
      while block < end {
        space.deallocate(block)
        block &+= 1
      }
    }
    return base
  }

  // MARK: Test access

  /// Blocks of namespace `nsid` the medium holds: the sparse truth a test
  /// checks deallocation against. 0 for a namespace the controller does
  /// not have.
  public func mediumBlocks(nsid: UInt32) -> UInt64 {
    lock.withLock {
      guard nsid >= 1, Int(nsid) <= namespaces.count else { return 0 }
      return UInt64(namespaces[Int(nsid) - 1].present.count)
    }
  }

  /// Byte `byte` of block `block` of namespace `nsid` as the medium holds
  /// it; 0 where nothing was written or the namespace is absent. The
  /// manufacturer's view, never the driver's.
  public func mediumByte(nsid: UInt32, block: UInt64, byte: Int) -> UInt8 {
    lock.withLock {
      guard nsid >= 1, Int(nsid) <= namespaces.count, byte >= 0, byte < Self.blockBytes
      else { return 0 }
      guard let page = namespaces[Int(nsid) - 1].existing(block) else { return 0 }
      return page.load(fromByteOffset: byte, as: UInt8.self)
    }
  }

  /// Commands still executing: evidence of the time a command takes,
  /// never a driver interface.
  public var executingCount: Int { lock.withLock { executing.count } }

  /// Completions the unit refused into memory, ever.
  public var lostCompletionCount: UInt64 { lock.withLock { lostCompletions } }

  /// Doorbell writes outside their queue or beyond its size, ever.
  public var strayDoorbellCount: UInt64 { lock.withLock { strayDoorbells } }
}
