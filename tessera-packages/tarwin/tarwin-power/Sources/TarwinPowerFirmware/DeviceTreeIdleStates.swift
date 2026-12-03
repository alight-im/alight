import KCore
import TarwinBoot
import TarwinPower

/// The firmware interface a devicetree's idle states are entered through.
public enum DeviceTreeIdleFirmware: Equatable, Sendable {
  /// Arm PSCI `CPU_SUSPEND`: nodes compatible with `arm,idle-state` under an
  /// `idle-states` node whose `entry-method` is `psci`, each with
  /// `arm,psci-suspend-param`. `extendedStateID` is bit 1 of
  /// `PSCI_FEATURES(CPU_SUSPEND)`, which says where the parameter's
  /// power-down bit is.
  case psci(extendedStateID: Bool)
  /// RISC-V SBI `hart_suspend`: nodes compatible with `riscv,idle-state`,
  /// each with `riscv,sbi-suspend-param`.
  case sbi
}

/// Why a devicetree gave no idle-state tables.
public enum DeviceTreeIdleFailure: UInt8, Equatable, Sendable, Error {
  /// The blob is not a well-formed flattened devicetree, or has no `/cpus`.
  case malformedTree = 1
  /// An idle-state node lacks a required property, repeats one, or states a
  /// value the binding does not allow.
  case malformedState = 2
  /// The `idle-states` node names an entry method the kernel cannot call.
  case entryMethod = 3
  /// A CPU's `cpu-idle-states` is not a list of handles of idle-state nodes.
  case unknownState = 4
  /// A CPU the kernel runs has no enabled node, or the nodes are not in the
  /// kernel's CPU order.
  case processors = 5
  /// The caller's storage is too small for the nodes, states or CPUs.
  case capacity = 6
  /// A CPU's states do not form a table `CPUIdleStateSet` accepts.
  case invalidTable = 7
}

/// One idle-state node while the tree is being read: caller scratch.
public struct DeviceTreeIdleNode {
  var handle: UInt32 = 0
  var enabled = false
  var state: CPUIdleState = .architectural

  public init() {}
}

/// How much of the caller's storage `deviceTreeIdleStates` filled.
public struct DeviceTreeIdleTables: Equatable, Sendable {
  /// Initialized leading elements of `states`.
  public let stateCount: Int
  /// Initialized leading elements of `ranges`: one per kernel CPU.
  public let cpuCount: Int
  /// Idle-state nodes the tree describes, enabled or not.
  public let nodeCount: Int
}

/// The fields of one idle-state node as its properties arrive.
private struct PendingIdleNode {
  var handle: UInt32?
  var compatible = false
  var sawCompatible = false
  var enabled = true
  var sawStatus = false
  var entryLatency: UInt32?
  var exitLatency: UInt32?
  var minResidency: UInt32?
  var wakeupLatency: UInt32?
  var localTimerStop = false
  var parameter: UInt32?
}

/// Read every CPU's idle states from a flattened devicetree (Tarwin §26.1,
/// §12.7): the `/cpus/idle-states` nodes and each CPU's `cpu-idle-states`
/// handles, in the order the firmware lists them.
///
/// `hardwareIDs` is the kernel's CPU order (the `reg` of each CPU, as
/// `treeProcessors` reports them); enabled CPU nodes the kernel does not run
/// are passed over. On success the first `cpuCount` elements of `ranges` and
/// `stateCount` of `states` are initialized and make a valid
/// `CPUIdleStateSet`: every CPU's table begins with the architectural wait,
/// and CPUs with the same states share one slice. A disabled idle-state node
/// is no state. `nodes` is scratch, one element per idle-state node.
///
/// Nothing is allocated; the tree is read twice from start to end.
public func deviceTreeIdleStates<Tree: ByteSource>(
  _ tree: Tree, firmware: DeviceTreeIdleFirmware, hardwareIDs: UnsafeBufferPointer<UInt64>,
  nodes: UnsafeMutableBufferPointer<DeviceTreeIdleNode>,
  states: UnsafeMutableBufferPointer<CPUIdleState>,
  ranges: UnsafeMutableBufferPointer<CPUIdleRange>
) -> Result<DeviceTreeIdleTables, DeviceTreeIdleFailure> {
  guard !hardwareIDs.isEmpty, ranges.count >= hardwareIDs.count else { return .failure(.capacity) }
  let nodeCount: Int
  switch readIdleNodes(tree, firmware: firmware, into: nodes) {
  case .success(let count): nodeCount = count
  case .failure(let failure): return .failure(failure)
  }
  let known = UnsafeBufferPointer(rebasing: nodes[0..<nodeCount])

  var c = openTree(tree)
  var inCPUs = false
  var addressCells: UInt32?
  var isCPU = false
  var cpuEnabled = true
  var hardwareID: UInt64?
  var handlesAt: UInt64 = 0
  var handlesLength: UInt64 = 0
  var nextCPU = 0
  var stateCount = 0
  while !c.ended {
    let item = nextItem(tree, c: &c)
    guard !c.failed else { return .failure(.malformedTree) }
    switch item.token {
    case 1:
      if c.depth == 2 {
        inCPUs = treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "cpus")
      } else if c.depth == 3, inCPUs {
        isCPU = item.nameLength > 4
          && treeBytesEqual(tree, at: item.nameAt, length: 4, "cpu@")
        cpuEnabled = true
        hardwareID = nil
        handlesAt = 0
        handlesLength = 0
      }
    case 3:
      guard inCPUs else { continue }
      func named(_ name: StaticString) -> Bool {
        treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, name)
      }
      if c.depth == 2 {
        if named("#address-cells") {
          guard let cells = treeOneCell(tree, item), cells == 1 || cells == 2 else {
            return .failure(.malformedTree)
          }
          addressCells = cells
        }
      } else if c.depth == 3, isCPU {
        if named("reg") {
          guard let cells = addressCells, item.valueLength == UInt64(cells) * 4 else {
            return .failure(.malformedTree)
          }
          var id = UInt64(treeCell(tree, at: item.valueAt))
          if cells == 2 { id = id << 32 | UInt64(treeCell(tree, at: item.valueAt + 4)) }
          hardwareID = id
        } else if named("status") {
          cpuEnabled = treeStatusIsOkay(tree, item)
        } else if named("cpu-idle-states") {
          guard item.valueLength % 4 == 0 else { return .failure(.unknownState) }
          handlesAt = item.valueAt
          handlesLength = item.valueLength
        }
      }
    case 2:
      // The cursor now reports the parent's depth.
      if c.depth == 1 { inCPUs = false }
      guard c.depth == 2, inCPUs, isCPU else { continue }
      isCPU = false
      guard cpuEnabled else { continue }
      guard let id = hardwareID else { return .failure(.malformedTree) }
      guard let cpu = kernelIndex(of: id, in: hardwareIDs, from: nextCPU) else { continue }
      // A CPU found ahead of the next one means the kernel's CPUs in between
      // have no node before it: the orders differ.
      guard cpu == nextCPU else { return .failure(.processors) }
      nextCPU += 1
      switch appendTable(
        tree, handlesAt: handlesAt, handlesLength: handlesLength, known: known, states: states,
        used: &stateCount)
      {
      case .success(let range): ranges.initializeElement(at: cpu, to: range)
      case .failure(let failure): return .failure(failure)
      }
    default: break
    }
  }
  guard nextCPU == hardwareIDs.count else { return .failure(.processors) }
  guard
    CPUIdleStateSet(
      states: UnsafeBufferPointer(rebasing: states[0..<stateCount]),
      ranges: UnsafeBufferPointer(rebasing: ranges[0..<nextCPU])) != nil
  else { return .failure(.invalidTable) }
  return .success(
    DeviceTreeIdleTables(stateCount: stateCount, cpuCount: nextCPU, nodeCount: nodeCount))
}

/// The kernel's index of a hardware identifier at or after `start`. The
/// expected CPU is checked first, so trees in kernel order cost one compare
/// per CPU.
private func kernelIndex(
  of id: UInt64, in hardwareIDs: UnsafeBufferPointer<UInt64>, from start: Int
) -> Int? {
  var index = start
  while index < hardwareIDs.count {
    if hardwareIDs[index] == id { return index }
    index += 1
  }
  return nil
}

/// Walk one CPU's table: the architectural wait, then the enabled states its
/// handles name, in order. `visit` returning false stops the walk early.
/// Returns how many states were visited.
private func walkTable<Tree: ByteSource>(
  _ tree: Tree, handlesAt: UInt64, handlesLength: UInt64,
  known: UnsafeBufferPointer<DeviceTreeIdleNode>, _ visit: (Int, CPUIdleState) -> Bool
) -> Result<Int, DeviceTreeIdleFailure> {
  guard visit(0, .architectural) else { return .success(0) }
  var count = 1
  var offset: UInt64 = 0
  while offset < handlesLength {
    let handle = treeCell(tree, at: handlesAt + offset)
    offset += 4
    var node: DeviceTreeIdleNode?
    for candidate in known where candidate.handle == handle {
      node = candidate
      break
    }
    guard let node else { return .failure(.unknownState) }
    guard node.enabled else { continue }
    guard visit(count, node.state) else { return .success(count) }
    count += 1
  }
  return .success(count)
}

/// Find one CPU's table among the tables already in `states`, or write it
/// after them. Tables lie end to end and each begins with the architectural
/// state, which no node can describe, so they delimit themselves.
private func appendTable<Tree: ByteSource>(
  _ tree: Tree, handlesAt: UInt64, handlesLength: UInt64,
  known: UnsafeBufferPointer<DeviceTreeIdleNode>,
  states: UnsafeMutableBufferPointer<CPUIdleState>, used: inout Int
) -> Result<CPUIdleRange, DeviceTreeIdleFailure> {
  let count: Int
  switch walkTable(tree, handlesAt: handlesAt, handlesLength: handlesLength, known: known, {
    _, _ in true
  }) {
  case .success(let total): count = total
  case .failure(let failure): return .failure(failure)
  }

  var start = 0
  while start < used {
    var length = 1
    while start + length < used, states[start + length].entry != .architectural { length += 1 }
    if length == count {
      let from = start
      var same = true
      _ = walkTable(tree, handlesAt: handlesAt, handlesLength: handlesLength, known: known) {
        same = states[from + $0] == $1
        return same
      }
      if same, let range = CPUIdleRange(start: start, count: count) { return .success(range) }
    }
    start += length
  }
  guard count <= states.count - used, let range = CPUIdleRange(start: used, count: count) else {
    return .failure(.capacity)
  }
  let base = used
  _ = walkTable(tree, handlesAt: handlesAt, handlesLength: handlesLength, known: known) {
    states.initializeElement(at: base + $0, to: $1)
    return true
  }
  used += count
  return .success(range)
}

/// First pass: the nodes of `/cpus/idle-states`.
private func readIdleNodes<Tree: ByteSource>(
  _ tree: Tree, firmware: DeviceTreeIdleFirmware,
  into nodes: UnsafeMutableBufferPointer<DeviceTreeIdleNode>
) -> Result<Int, DeviceTreeIdleFailure> {
  var c = openTree(tree)
  var sawCPUs = false
  var inCPUs = false
  var inIdleStates = false
  var sawIdleStates = false
  var methodIsPSCI: Bool?
  var pending: PendingIdleNode?
  var count = 0
  while !c.ended {
    let item = nextItem(tree, c: &c)
    guard !c.failed else { return .failure(.malformedTree) }
    switch item.token {
    case 1:
      if c.depth == 2 {
        inCPUs = treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "cpus")
        if inCPUs {
          guard !sawCPUs else { return .failure(.malformedTree) }
          sawCPUs = true
        }
      } else if c.depth == 3, inCPUs {
        inIdleStates = treeBytesEqual(
          tree, at: item.nameAt, length: item.nameLength, "idle-states")
        if inIdleStates {
          guard !sawIdleStates else { return .failure(.malformedTree) }
          sawIdleStates = true
        }
      } else if c.depth == 4, inIdleStates {
        pending = PendingIdleNode()
      }
    case 3:
      func named(_ name: StaticString) -> Bool {
        treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, name)
      }
      if c.depth == 3, inIdleStates, named("entry-method") {
        guard methodIsPSCI == nil else { return .failure(.malformedTree) }
        methodIsPSCI = treeBytesEqual(
          tree, at: item.valueAt, length: item.valueLength, "psci", terminated: true)
      }
      guard c.depth == 4, var node = pending else { continue }
      // A property stated twice is refused rather than read either way.
      func once(_ slot: inout UInt32?) -> Bool {
        guard slot == nil, let value = treeOneCell(tree, item) else { return false }
        slot = value
        return true
      }
      var good = true
      if named("phandle") || named("linux,phandle") {
        let value = treeOneCell(tree, item)
        good = value != nil && value != 0 && value != .max
          && (node.handle == nil || node.handle == value)
        node.handle = value
      } else if named("compatible") {
        let wanted: StaticString = firmware == .sbi ? "riscv,idle-state" : "arm,idle-state"
        guard !node.sawCompatible, let holds = treeStringList(tree, item, holds: wanted) else {
          return .failure(.malformedState)
        }
        node.sawCompatible = true
        node.compatible = holds
      } else if named("status") {
        good = !node.sawStatus
        node.sawStatus = true
        node.enabled = treeStatusIsOkay(tree, item)
      } else if named("entry-latency-us") {
        good = once(&node.entryLatency)
      } else if named("exit-latency-us") {
        good = once(&node.exitLatency)
      } else if named("min-residency-us") {
        good = once(&node.minResidency)
      } else if named("wakeup-latency-us") {
        good = once(&node.wakeupLatency)
      } else if named("local-timer-stop") {
        good = !node.localTimerStop && item.valueLength == 0
        node.localTimerStop = true
      } else if firmware == .sbi ? named("riscv,sbi-suspend-param")
        : named("arm,psci-suspend-param")
      {
        good = once(&node.parameter)
      }
      guard good else { return .failure(.malformedState) }
      pending = node
    case 2:
      if c.depth == 1 { inCPUs = false }
      if c.depth == 2 { inIdleStates = false }
      guard c.depth == 3, let node = pending else { continue }
      pending = nil
      // A node of another binding is not one of this firmware's states.
      guard node.compatible else { continue }
      // Nothing can name a node without a handle.
      guard let handle = node.handle else { continue }
      guard let entryLatency = node.entryLatency, let exitLatency = node.exitLatency,
        let minResidency = node.minResidency, let parameter = node.parameter
      else { return .failure(.malformedState) }
      let losesContext: Bool
      switch firmware {
      case .psci(let extended):
        losesContext = psciSuspendLosesContext(powerState: parameter, extendedFormat: extended)
      case .sbi: losesContext = sbiSuspendLosesContext(suspendType: parameter)
      }
      guard
        let state = CPUIdleState(
          deviceTree: .firmwareCall(parameter), entryLatencyUS: entryLatency,
          exitLatencyUS: exitLatency, minResidencyUS: minResidency,
          wakeupLatencyUS: node.wakeupLatency, localTimerStops: node.localTimerStop,
          losesContext: losesContext)
      else { return .failure(.malformedState) }
      for index in 0..<count where nodes[index].handle == handle {
        return .failure(.malformedState)
      }
      guard count < nodes.count else { return .failure(.capacity) }
      var stored = DeviceTreeIdleNode()
      stored.handle = handle
      stored.enabled = node.enabled
      stored.state = state
      nodes.initializeElement(at: count, to: stored)
      count += 1
    default: break
    }
  }
  guard sawCPUs else { return .failure(.malformedTree) }
  if case .psci = firmware, count != 0, methodIsPSCI != true { return .failure(.entryMethod) }
  return .success(count)
}
