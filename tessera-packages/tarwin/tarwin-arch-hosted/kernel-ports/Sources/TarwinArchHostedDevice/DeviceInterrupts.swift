import TarwinArchHostedMachine
import TarwinDevice
import TarwinDeviceKernel

// Section 18.2's device-interrupt controller boundary on the hosted
// machine. The kernel device space owns the Interrupt object lifecycle;
// this port owns only the controller facts the protocol names: where a
// wired line goes, which interrupt-remapping slot belongs to a device node,
// which CPU a lease's vectors target, whether vectors are born masked, and
// the exact completion sequence that may unmask one again.

/// The wiring of one wired interrupt source of one device node.
///
/// `index` is the source's position in the device's enumerated interrupt
/// list, the same index `DeviceInterruptLine` carries. `target` is the CPU
/// the driver process is placed on when the source is first unmasked.
public struct HostedDeviceWiredInterrupt: Sendable {
  public let node: UInt64
  public let index: UInt32
  public let line: Int
  public let target: Int
  public let trigger: HostedLineTrigger
  public let lineClass: HostedLineClass

  public init(
    node: UInt64, index: UInt32, line: Int, target: Int,
    trigger: HostedLineTrigger = .edge, lineClass: HostedLineClass = .ordinary
  ) {
    self.node = node
    self.index = index
    self.line = line
    self.target = target
    self.trigger = trigger
    self.lineClass = lineClass
  }
}

/// The fixed board wiring a hosted device composition uses for interrupt
/// sources.
///
/// The tables are copied at initialization. Lookups during interrupt
/// operations are reads only: no device enumeration, allocation or scan of
/// the machine's interrupt pool happens there. A node without a message
/// slot cannot allocate message vectors, and a process without an explicit
/// target uses `defaultTarget`.
public struct HostedDeviceInterruptWiring: Sendable {
  private struct WiredKey: Hashable {
    let node: UInt64
    let index: UInt32
  }

  private let wired: [WiredKey: HostedDeviceWiredInterrupt]
  private let messageSlots: [UInt64: UInt64]
  private let processTargets: [UInt64: Int]
  private let defaultTarget: Int

  /// Build the fixed wiring. Duplicate wired source identities and duplicate
  /// hardware lines are malformed board descriptions and are removed rather
  /// than left ambiguous; a composition that needs the rejected fact cannot
  /// silently route to the wrong source.
  public init(
    wired sources: [HostedDeviceWiredInterrupt],
    messageSlots: [UInt64: UInt64],
    processTargets: [UInt64: Int] = [:], defaultTarget: Int = 0
  ) {
    var wired: [WiredKey: HostedDeviceWiredInterrupt] = [:]
    wired.reserveCapacity(sources.count)
    var usedLines = Set<Int>()
    usedLines.reserveCapacity(sources.count)
    for source in sources {
      guard !usedLines.contains(source.line) else { continue }
      let key = WiredKey(node: source.node, index: source.index)
      guard wired[key] == nil else { continue }
      wired[key] = source
      usedLines.insert(source.line)
    }
    self.wired = wired
    self.messageSlots = messageSlots
    self.processTargets = processTargets
    self.defaultTarget = defaultTarget
  }

  func wiredLine(node: UInt64, index: UInt32) -> HostedDeviceWiredInterrupt? {
    wired[WiredKey(node: node, index: index)]
  }

  func messageSlot(node: UInt64) -> UInt64? { messageSlots[node] }

  func target(process: UInt64) -> Int { processTargets[process] ?? defaultTarget }
}

private struct HostedVectorLeaseKey: Hashable {
  let node: UInt64
  let group: UInt64
  let process: UInt64
  let epoch: UInt64
  let first: UInt32

  init(lease: GroupLease, first: UInt32) {
    node = lease.node
    group = lease.group
    process = lease.process
    epoch = lease.epoch
    self.first = first
  }
}

/// `DeviceInterruptHardware` over the hosted machine's wired lines and
/// message-signalled vectors.
///
/// The port is deliberately a controller/remapping adapter, not a second
/// interrupt-object implementation. `KernelDeviceSpace` decides when an
/// interrupt object may be armed or completed. This type turns those exact
/// edges into machine operations:
///
/// - vector allocation allocates the machine's vectors all-or-nothing under
///   the device node's remapping slot and masks every vector before the
///   protocol returns it;
/// - the first `unmask` of a vector unmasks it, while the first `unmask` of
///   a wired line enables its board-configured route;
/// - a composition calls `acknowledgeAndMask(_:)` from the machine interrupt
///   handler it passes as `KernelDeviceSpace.deliver`'s acknowledgement
///   closure. The hosted machine has already acknowledged and masked the
///   line; the port records the delivery sequence;
/// - a later `unmask` after such a delivery completes exactly that sequence.
///   `HostedMachine.completeLine` is the hardware edge that unmasks and
///   delivers anything latched meanwhile, so a stale completion cannot open
///   a later delivery.
///
/// Allocation records are bounded by `allocationCapacity`, whose storage is
/// reserved when the port is constructed. Exceeding that composition limit
/// refuses the new allocation rather than growing kernel memory in the
/// device lock. The reverse lookup used by the machine handler is by
/// hardware line and changes only when a source is armed.
public struct HostedDeviceInterrupts: DeviceInterruptHardware {
  public let machine: HostedMachine
  public let wiring: HostedDeviceInterruptWiring
  public let allocationCapacity: Int
  private var allocations: [HostedVectorLeaseKey: [Int]]
  private var vectorLines: [HostedVectorLeaseKey: [Int: Int]]
  private var vectorOwners: [HostedVectorLeaseKey: HostedVectorLeaseKey]
  private var routes: [Int: Int]
  private var completions: [Int: UInt64]

  /// Make the interrupt port. `allocationCapacity` is the number of
  /// independent vector batches (not vectors) the composition permits to be
  /// live at once; storage for their records is reserved up front.
  public init(
    machine: HostedMachine, wiring: HostedDeviceInterruptWiring, allocationCapacity: Int = 1024
  ) {
    self.machine = machine
    self.wiring = wiring
    self.allocationCapacity = max(0, allocationCapacity)
    allocations = [:]
    allocations.reserveCapacity(self.allocationCapacity)
    vectorLines = [:]
    vectorLines.reserveCapacity(self.allocationCapacity)
    vectorOwners = [:]
    vectorOwners.reserveCapacity(self.allocationCapacity)
    routes = [:]
    routes.reserveCapacity(machine.lineCount + machine.messageVectorCount)
    completions = [:]
    completions.reserveCapacity(machine.lineCount + machine.messageVectorCount)
  }

  /// Record the delivery whose acknowledgement closure this is.
  ///
  /// The machine has already acknowledged and masked the line when its
  /// handler runs. This method only binds the hardware delivery sequence to
  /// the later protocol `unmask`; it does not complete, consume or reenable
  /// the interrupt. Returns false for a non-line source or a line the board
  /// wiring and vector table do not know.
  @discardableResult
  public mutating func acknowledgeAndMask(_ interrupt: HostedInterrupt) -> Bool {
    guard case .line(let line) = interrupt.source, routes[line] != nil else { return false }
    completions[line] = interrupt.sequence
    return true
  }

  /// The kernel-device route currently associated with a hardware line, or
  /// nil before that source is armed. A hosted machine handler uses this to
  /// call `KernelDeviceSpace.deliver(route:acknowledgeAndMask:notify:)`
  /// without maintaining a parallel vector table.
  public func route(forHardwareLine line: Int) -> Int? { routes[line] }

  /// Unmask a wired line or vector after the device space has armed or
  /// completed its object. Unknown board facts are a no-answer, matching the
  /// protocol's void hardware edge: the object remains masked because no
  /// machine operation was honestly possible.
  public mutating func unmask(_ line: DeviceInterruptLine) {
    if line.wired {
      guard let source = wiring.wiredLine(node: line.lease.node, index: line.index),
        source.target >= 0, source.target < machine.cpuCount
      else { return }
      routes[source.line] = line.route
      if let sequence = completions[source.line] {
        completions[source.line] = nil
        _ = machine.completeLine(source.line, sequence: sequence)
      } else {
        _ = machine.enableLine(
          source.line, target: source.target, trigger: source.trigger,
          lineClass: source.lineClass)
      }
      return
    }

    let ordinalKey = HostedVectorLeaseKey(lease: line.lease, first: line.index)
    guard let batchKey = vectorOwners[ordinalKey],
      let hardwareLine = vectorLines[batchKey]?[Int(line.index)],
      let slot = wiring.messageSlot(node: line.lease.node)
    else { return }
    routes[hardwareLine] = line.route
    if let sequence = completions[hardwareLine] {
      completions[hardwareLine] = nil
      _ = machine.completeLine(hardwareLine, sequence: sequence)
    } else {
      _ = machine.setMessageVectorMasked(slot: slot, hardwareLine, masked: false)
    }
  }

  /// Allocate and remap vectors for one lease, leaving all of them masked.
  /// The machine allocation is atomic. If masking or record admission cannot
  /// complete, every machine vector is released before false is returned.
  public mutating func allocateVectors(
    lease: GroupLease, first: UInt32, count: UInt32, route: Int
  ) -> Bool {
    guard count != 0, UInt64(first) + UInt64(count) <= UInt64(UInt32.max) + 1,
      allocations.count < allocationCapacity,
      let slot = wiring.messageSlot(node: lease.node), slot != 0
    else { return false }
    let target = wiring.target(process: lease.process)
    guard target >= 0, target < machine.cpuCount,
      let vectors = machine.allocateMessageVectors(slot: slot, count: Int(count), target: target)
    else { return false }

    for vector in vectors {
      guard machine.setMessageVectorMasked(slot: slot, vector, masked: true) else {
        _ = machine.releaseMessageVectors(slot: slot, vectors)
        return false
      }
    }

    let key = HostedVectorLeaseKey(lease: lease, first: first)
    guard allocations[key] == nil else {
      _ = machine.releaseMessageVectors(slot: slot, vectors)
      return false
    }
    var ordinals: [Int: Int] = [:]
    ordinals.reserveCapacity(vectors.count)
    for (offset, hardwareLine) in vectors.enumerated() {
      let ordinal = Int(first) + offset
      ordinals[ordinal] = hardwareLine
      vectorOwners[HostedVectorLeaseKey(lease: lease, first: UInt32(ordinal))] = key
    }
    allocations[key] = vectors
    vectorLines[key] = ordinals
    return true
  }

  /// Return a never-published batch of vectors to the machine. Their pending
  /// reverse routes and completions die with the allocation, so a recycled
  /// hardware vector cannot inherit a route from an older lease epoch.
  public mutating func releaseVectors(lease: GroupLease, first: UInt32, count: UInt32) {
    let key = HostedVectorLeaseKey(lease: lease, first: first)
    guard let vectors = allocations.removeValue(forKey: key),
      let slot = wiring.messageSlot(node: lease.node)
    else { return }
    guard count == UInt32(vectors.count) else {
      allocations[key] = vectors
      return
    }
    let ordinals = vectorLines.removeValue(forKey: key) ?? [:]
    for ordinal in ordinals.keys {
      vectorOwners[HostedVectorLeaseKey(lease: lease, first: UInt32(ordinal))] = nil
    }
    for vector in vectors {
      routes[vector] = nil
      completions[vector] = nil
    }
    _ = machine.releaseMessageVectors(slot: slot, vectors)
  }
}
