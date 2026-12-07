import KCore
import TarwinBoot

// Devicetree power-domain idle states. A power-domain provider's
// `domain-idle-states` property names the states the domain may enter when
// it has no active components. These are not CPU idle states and do not imply
// a suspend ordering: they are exact firmware evidence a power-domain
// composition joins with its controller before choosing a low-power state.

/// One `domain-idle-state` node.
///
/// Node and optional idle-state-name bytes remain in the immutable tree.
/// Rows are sorted by nonzero `phandle` and then immutable node identity, not
/// by tree order. `handle` is zero when the state has no phandle. Latencies
/// and minimum residency are microseconds exactly as firmware wrote them;
/// zero remains zero because the binding assigns no default here. `enabled`
/// is false when either the state or its `domain-idle-states` container is
/// disabled.
public struct DeviceTreePowerDomainIdleState: Equatable, Sendable {
  public let nodeNameOffset: UInt64
  public let nodeNameLength: UInt64
  public let handle: UInt32
  public let entryLatencyMicroseconds: UInt32
  public let exitLatencyMicroseconds: UInt32
  public let minimumResidencyMicroseconds: UInt32
  public let psciSuspendParameter: UInt32?
  public let idleStateNameOffset: UInt64
  public let idleStateNameLength: UInt64
  public let enabled: Bool

  public init(
    nodeNameOffset: UInt64, nodeNameLength: UInt64, handle: UInt32,
    entryLatencyMicroseconds: UInt32, exitLatencyMicroseconds: UInt32,
    minimumResidencyMicroseconds: UInt32, psciSuspendParameter: UInt32?,
    idleStateNameOffset: UInt64, idleStateNameLength: UInt64, enabled: Bool
  ) {
    self.nodeNameOffset = nodeNameOffset
    self.nodeNameLength = nodeNameLength
    self.handle = handle
    self.entryLatencyMicroseconds = entryLatencyMicroseconds
    self.exitLatencyMicroseconds = exitLatencyMicroseconds
    self.minimumResidencyMicroseconds = minimumResidencyMicroseconds
    self.psciSuspendParameter = psciSuspendParameter
    self.idleStateNameOffset = idleStateNameOffset
    self.idleStateNameLength = idleStateNameLength
    self.enabled = enabled
  }

  /// Whether the state node is named `name` in `tree`.
  public func isNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: nodeNameOffset, length: nodeNameLength, name)
  }

  /// Whether the optional descriptive idle-state name is `name` in `tree`.
  public func idleStateIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    idleStateNameLength != 0
      && treeBytesEqual(tree, at: idleStateNameOffset, length: idleStateNameLength, name)
  }
}

/// One reference from a power-domain provider to a domain idle state.
///
/// Rows are in tree order of providers and in property order inside each
/// provider. `referenceIndex` is that per-property ordinal and
/// `referenceOffset` the immutable byte offset of the target phandle cell.
/// `powerDomainCells` is the provider's exact `#power-domain-cells` width,
/// retained so composition can join these rows with the power-domain links
/// decoded by `deviceTreePowerDomains` without rereading the tree.
public struct DeviceTreePowerDomainIdleReference: Equatable, Sendable {
  public let providerNameOffset: UInt64
  public let providerNameLength: UInt64
  public let providerHandle: UInt32
  public let powerDomainCells: UInt32
  public let stateNodeNameOffset: UInt64
  public let stateNodeNameLength: UInt64
  public let stateHandle: UInt32
  public let referenceIndex: UInt32
  public let referenceOffset: UInt64

  public init(
    providerNameOffset: UInt64, providerNameLength: UInt64,
    providerHandle: UInt32, powerDomainCells: UInt32,
    stateNodeNameOffset: UInt64, stateNodeNameLength: UInt64,
    stateHandle: UInt32, referenceIndex: UInt32, referenceOffset: UInt64
  ) {
    self.providerNameOffset = providerNameOffset
    self.providerNameLength = providerNameLength
    self.providerHandle = providerHandle
    self.powerDomainCells = powerDomainCells
    self.stateNodeNameOffset = stateNodeNameOffset
    self.stateNodeNameLength = stateNodeNameLength
    self.stateHandle = stateHandle
    self.referenceIndex = referenceIndex
    self.referenceOffset = referenceOffset
  }

  /// Whether the provider node is named `name` in `tree`.
  public func providerIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: providerNameOffset, length: providerNameLength, name)
  }

  /// Whether the target state node is named `name` in `tree`.
  public func stateIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: stateNodeNameOffset, length: stateNodeNameLength, name)
  }
}

/// How much caller-pinned output `deviceTreePowerDomainIdleStates` filled.
public struct DeviceTreePowerDomainIdleTables: Equatable, Sendable {
  /// Initialized leading elements of `states`.
  public let stateCount: Int
  /// Initialized leading elements of `references`.
  public let referenceCount: Int

  public init(stateCount: Int, referenceCount: Int) {
    self.stateCount = stateCount
    self.referenceCount = referenceCount
  }
}

/// Why devicetree power-domain idle states could not be read.
public enum DeviceTreePowerDomainIdleFailure: UInt8, Equatable, Sendable, Error {
  /// The blob is not a well-formed flattened devicetree, or a node repeats a
  /// structural property such as `status` or `phandle`.
  case malformedTree = 1
  /// A state node is outside a `domain-idle-states` container's required
  /// shape, repeats or lacks a required fact, carries unknown properties, has
  /// a nested child, or two state nodes carry one nonzero phandle.
  case malformedState = 2
  /// A provider reference property is empty or truncated, its node is not a
  /// power-domain provider, or a reference names an invalid, unknown or
  /// disabled state.
  case malformedReference = 3
  /// The caller's state, reference or node-depth storage is too small.
  case capacity = 4
}

/// Scratch for one open devicetree node in a power-domain idle-state scan.
///
/// Allocate and initialize one element for every level of node nesting the
/// input may have. The decoder owns the contents while scanning; callers must
/// not inspect or mutate them. Keeping this storage caller-pinned makes the
/// reader allocation-free without imposing a devicetree-depth limit.
public struct DeviceTreePowerDomainIdleScanFrame {
  var nameOffset: UInt64 = 0
  var nameLength: UInt64 = 0
  var enabled = true
  var sawStatus = false
  var isIdleContainer = false
  var compatibleState = false
  var sawCompatible = false
  var handle: UInt32?
  var sawPhandle = false
  var sawLinuxPhandle = false
  var powerDomainCells: UInt32?
  var sawPowerDomainCells = false
  var referencesOffset: UInt64 = 0
  var referencesLength: UInt64 = 0
  var sawReferences = false
  var entryLatency: UInt32?
  var sawEntryLatency = false
  var exitLatency: UInt32?
  var sawExitLatency = false
  var minimumResidency: UInt32?
  var sawMinimumResidency = false
  var psciSuspendParameter: UInt32?
  var sawPsciSuspendParameter = false
  var idleStateNameOffset: UInt64 = 0
  var idleStateNameLength: UInt64 = 0
  var sawIdleStateName = false

  public init() {}
}

private struct PowerDomainIdleScanCounts {
  var states = 0
  var references = 0
}

private func powerDomainIdleContainer<Tree: ByteSource>(
  _ tree: Tree, nameOffset: UInt64, nameLength: UInt64
) -> Bool {
  treeBytesEqual(tree, at: nameOffset, length: nameLength, "domain-idle-states")
}

private func powerDomainIdleStatePosition<Tree: ByteSource>(
  _ tree: Tree,
  _ frames: UnsafeMutableBufferPointer<DeviceTreePowerDomainIdleScanFrame>, depth: Int
) -> Bool {
  depth >= 2
    && powerDomainIdleContainer(
      tree, nameOffset: frames[depth - 2].nameOffset, nameLength: frames[depth - 2].nameLength)
}

private func powerDomainIdleStateName<Tree: ByteSource>(
  _ tree: Tree, nameOffset: UInt64, nameLength: UInt64
) -> Bool {
  func hasPrefix(_ prefix: StaticString) -> Bool {
    let count = prefix.utf8CodeUnitCount
    guard nameLength >= UInt64(count) else { return false }
    for index in 0..<count where tree.byteAt(nameOffset + UInt64(index)) != prefix.utf8Start[index] {
      return false
    }
    return true
  }
  return hasPrefix("cpu-") || hasPrefix("cluster-") || hasPrefix("domain-")
}

private func powerDomainIdleString<Tree: ByteSource>(
  _ tree: Tree, at valueAt: UInt64, length valueLength: UInt64
) -> Bool {
  guard valueLength > 1, tree.byteAt(valueAt + valueLength - 1) == 0 else { return false }
  var at = valueAt
  let end = valueAt + valueLength - 1
  while at < end {
    guard tree.byteAt(at) != 0 else { return false }
    at += 1
  }
  return true
}

private func powerDomainIdleStateIndex(
  _ handle: UInt32, states: UnsafeBufferPointer<DeviceTreePowerDomainIdleState>
) -> Int? {
  var low = 0
  var high = states.count
  while low < high {
    let middle = low + (high - low) / 2
    if states[middle].handle < handle {
      low = middle + 1
    } else {
      high = middle
    }
  }
  guard low < states.count, states[low].handle == handle else { return nil }
  return low
}

/// Validate one enabled provider's references and optionally write them.
private func writePowerDomainIdleReferences<Tree: ByteSource>(
  _ tree: Tree, frame: DeviceTreePowerDomainIdleScanFrame,
  states: UnsafeBufferPointer<DeviceTreePowerDomainIdleState>,
  into rows: UnsafeMutableBufferPointer<DeviceTreePowerDomainIdleReference>?,
  first: Int
) -> Result<Int, DeviceTreePowerDomainIdleFailure> {
  guard let cells = frame.powerDomainCells else { return .failure(.malformedReference) }
  let count = Int(frame.referencesLength / 4)
  if let rows {
    guard first <= rows.count, count <= rows.count - first else { return .failure(.capacity) }
  }
  var at = frame.referencesOffset
  var index = 0
  while index < count {
    let referenceOffset = at
    let handle = treeCell(tree, at: at)
    at += 4
    guard handle != 0, handle != .max,
      let stateIndex = powerDomainIdleStateIndex(handle, states: states)
    else { return .failure(.malformedReference) }
    let state = states[stateIndex]
    guard state.enabled else { return .failure(.malformedReference) }
    if let rows {
      rows.initializeElement(
        at: first + index,
        to: DeviceTreePowerDomainIdleReference(
          providerNameOffset: frame.nameOffset,
          providerNameLength: frame.nameLength,
          providerHandle: frame.handle ?? 0,
          powerDomainCells: cells,
          stateNodeNameOffset: state.nodeNameOffset,
          stateNodeNameLength: state.nodeNameLength,
          stateHandle: state.handle,
          referenceIndex: UInt32(index),
          referenceOffset: referenceOffset))
    }
    index += 1
  }
  return .success(count)
}

/// Scan the tree once. The same parser counts or writes state rows and,
/// after the sorted state table exists, validates or writes provider
/// references. Counting and writing therefore cannot diverge in what they
/// recognize as the namespace.
private func scanPowerDomainIdleSurface<Tree: ByteSource>(
  _ tree: Tree,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreePowerDomainIdleScanFrame>,
  writeStates: UnsafeMutableBufferPointer<DeviceTreePowerDomainIdleState>?,
  resolveAgainst states: UnsafeBufferPointer<DeviceTreePowerDomainIdleState>?,
  writeReferences: UnsafeMutableBufferPointer<DeviceTreePowerDomainIdleReference>?
) -> Result<PowerDomainIdleScanCounts, DeviceTreePowerDomainIdleFailure> {
  var c = openTree(tree)
  var depth = 0
  var counts = PowerDomainIdleScanCounts()

  while !c.ended {
    let item = nextItem(tree, c: &c)
    guard !c.failed else { return .failure(.malformedTree) }
    switch item.token {
    case 1:
      if depth != 0,
        powerDomainIdleStatePosition(tree, scratchNodes, depth: depth)
      {
        // A state node is a leaf in this binding; nested power data would be
        // invisible to the flat reference rows and is therefore malformed.
        return .failure(.malformedState)
      }
      guard depth < scratchNodes.count else { return .failure(.capacity) }
      scratchNodes[depth] = DeviceTreePowerDomainIdleScanFrame()
      scratchNodes[depth].nameOffset = item.nameAt
      scratchNodes[depth].nameLength = item.nameLength
      scratchNodes[depth].isIdleContainer = powerDomainIdleContainer(
        tree, nameOffset: item.nameAt, nameLength: item.nameLength)
      depth += 1

    case 3:
      guard depth != 0 else { return .failure(.malformedTree) }
      func named(_ name: StaticString) -> Bool {
        treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, name)
      }
      let state = powerDomainIdleStatePosition(tree, scratchNodes, depth: depth)
      if named("status") {
        guard !scratchNodes[depth - 1].sawStatus else { return .failure(.malformedTree) }
        scratchNodes[depth - 1].sawStatus = true
        scratchNodes[depth - 1].enabled = treeStatusIsOkay(tree, item)
      } else if named("phandle") || named("linux,phandle") {
        let linux = named("linux,phandle")
        if linux {
          guard !scratchNodes[depth - 1].sawLinuxPhandle else { return .failure(.malformedTree) }
        } else {
          guard !scratchNodes[depth - 1].sawPhandle else { return .failure(.malformedTree) }
        }
        if linux {
          scratchNodes[depth - 1].sawLinuxPhandle = true
        } else {
          scratchNodes[depth - 1].sawPhandle = true
        }
        guard let value = treeOneCell(tree, item), value != 0, value != .max,
          scratchNodes[depth - 1].handle == nil || scratchNodes[depth - 1].handle == value
        else { return .failure(state ? .malformedState : .malformedTree) }
        scratchNodes[depth - 1].handle = value
      } else if named("#power-domain-cells") {
        guard !state else { return .failure(.malformedState) }
        guard !scratchNodes[depth - 1].sawPowerDomainCells,
          let value = treeOneCell(tree, item)
        else { return .failure(.malformedReference) }
        scratchNodes[depth - 1].sawPowerDomainCells = true
        scratchNodes[depth - 1].powerDomainCells = value
      } else if named("domain-idle-states") {
        guard !state else { return .failure(.malformedState) }
        guard !scratchNodes[depth - 1].sawReferences,
          item.valueLength != 0, item.valueLength % 4 == 0
        else { return .failure(.malformedReference) }
        scratchNodes[depth - 1].sawReferences = true
        scratchNodes[depth - 1].referencesOffset = item.valueAt
        scratchNodes[depth - 1].referencesLength = item.valueLength
      } else if state {
        if named("compatible") {
          guard !scratchNodes[depth - 1].sawCompatible,
            treeBytesEqual(
              tree, at: item.valueAt, length: item.valueLength,
              "domain-idle-state", terminated: true)
          else { return .failure(.malformedState) }
          scratchNodes[depth - 1].sawCompatible = true
          scratchNodes[depth - 1].compatibleState = true
        } else if named("entry-latency-us") {
          guard !scratchNodes[depth - 1].sawEntryLatency,
            let value = treeOneCell(tree, item)
          else { return .failure(.malformedState) }
          scratchNodes[depth - 1].sawEntryLatency = true
          scratchNodes[depth - 1].entryLatency = value
        } else if named("exit-latency-us") {
          guard !scratchNodes[depth - 1].sawExitLatency,
            let value = treeOneCell(tree, item)
          else { return .failure(.malformedState) }
          scratchNodes[depth - 1].sawExitLatency = true
          scratchNodes[depth - 1].exitLatency = value
        } else if named("min-residency-us") {
          guard !scratchNodes[depth - 1].sawMinimumResidency,
            let value = treeOneCell(tree, item)
          else { return .failure(.malformedState) }
          scratchNodes[depth - 1].sawMinimumResidency = true
          scratchNodes[depth - 1].minimumResidency = value
        } else if named("arm,psci-suspend-param") {
          guard !scratchNodes[depth - 1].sawPsciSuspendParameter,
            let value = treeOneCell(tree, item)
          else { return .failure(.malformedState) }
          scratchNodes[depth - 1].sawPsciSuspendParameter = true
          scratchNodes[depth - 1].psciSuspendParameter = value
        } else if named("idle-state-name") {
          guard !scratchNodes[depth - 1].sawIdleStateName,
            powerDomainIdleString(tree, at: item.valueAt, length: item.valueLength)
          else { return .failure(.malformedState) }
          scratchNodes[depth - 1].sawIdleStateName = true
          scratchNodes[depth - 1].idleStateNameOffset = item.valueAt
          scratchNodes[depth - 1].idleStateNameLength = item.valueLength - 1
        } else {
          // The binding closes the state-node property vocabulary. Unknown
          // power data must not become a silent zero in the kernel's rows.
          return .failure(.malformedState)
        }
      }

    case 2:
      guard depth != 0 else { return .failure(.malformedTree) }
      let state = powerDomainIdleStatePosition(tree, scratchNodes, depth: depth)
      let frame = scratchNodes[depth - 1]
      depth -= 1

      if state {
        guard powerDomainIdleStateName(tree, nameOffset: frame.nameOffset, nameLength: frame.nameLength),
          frame.compatibleState,
          let entry = frame.entryLatency,
          let exit = frame.exitLatency,
          let residency = frame.minimumResidency
        else { return .failure(.malformedState) }
        let enabled = frame.enabled && scratchNodes[depth - 1].enabled
        if let writeStates {
          guard counts.states < writeStates.count else { return .failure(.capacity) }
          writeStates.initializeElement(
            at: counts.states,
            to: DeviceTreePowerDomainIdleState(
              nodeNameOffset: frame.nameOffset,
              nodeNameLength: frame.nameLength,
              handle: frame.handle ?? 0,
              entryLatencyMicroseconds: entry,
              exitLatencyMicroseconds: exit,
              minimumResidencyMicroseconds: residency,
              psciSuspendParameter: frame.psciSuspendParameter,
              idleStateNameOffset: frame.idleStateNameOffset,
              idleStateNameLength: frame.idleStateNameLength,
              enabled: enabled))
        }
        counts.states += 1
      }

      if frame.enabled, frame.sawReferences, let states {
        switch writePowerDomainIdleReferences(
          tree, frame: frame, states: states, into: writeReferences,
          first: counts.references)
        {
        case .failure(let failure): return .failure(failure)
        case .success(let count):
          let (sum, overflow) = counts.references.addingReportingOverflow(count)
          guard !overflow else { return .failure(.capacity) }
          counts.references = sum
        }
      }
    default:
      break
    }
  }
  return .success(counts)
}

private func sortPowerDomainIdleStates(
  _ states: UnsafeMutableBufferPointer<DeviceTreePowerDomainIdleState>
) {
  let count = states.count
  guard count > 1 else { return }
  func before(_ left: DeviceTreePowerDomainIdleState, _ right: DeviceTreePowerDomainIdleState) -> Bool {
    if left.handle != right.handle { return left.handle < right.handle }
    return left.nodeNameOffset < right.nodeNameOffset
  }
  func siftDown(_ rootStart: Int, heapCount: Int) {
    var root = rootStart
    while true {
      var largest = root
      let left = root * 2 + 1
      let right = left + 1
      if left < heapCount, before(states[largest], states[left]) { largest = left }
      if right < heapCount, before(states[largest], states[right]) { largest = right }
      guard largest != root else { return }
      states.swapAt(root, largest)
      root = largest
    }
  }
  var parent = (count - 2) / 2
  while true {
    siftDown(parent, heapCount: count)
    if parent == 0 { break }
    parent -= 1
  }
  var heapCount = count
  while heapCount > 1 {
    heapCount -= 1
    states.swapAt(0, heapCount)
    siftDown(0, heapCount: heapCount)
  }
}

/// Read every devicetree power-domain idle state and provider reference.
///
/// State nodes are direct leaf children of nodes named `domain-idle-states`;
/// their closed binding vocabulary is validated exactly, including the
/// `cpu-`, `cluster-` or `domain-` node-name prefix, exact
/// `domain-idle-state` compatible string, required latency/residency cells,
/// optional PSCI parameter and optional descriptive name. References are
/// one-phandle entries of a power-domain provider's `domain-idle-states`
/// property. Forward references resolve because all state rows are collected
/// and handle-sorted before validation. Unknown, invalid or disabled targets
/// and references from nodes without `#power-domain-cells` are malformed.
/// Disabled providers produce no reference rows and do not validate targets
/// they cannot use.
///
/// The tree is scanned a constant number of times and nothing is allocated.
/// Counting and semantic validation complete before reference output is
/// written. On failure no returned count publishes any prefix; callers discard
/// all output. State ordering, entry selection and the power-domain controller
/// operation remain machine composition.
public func deviceTreePowerDomainIdleStates<Tree: ByteSource>(
  _ tree: Tree,
  states: UnsafeMutableBufferPointer<DeviceTreePowerDomainIdleState>,
  references: UnsafeMutableBufferPointer<DeviceTreePowerDomainIdleReference>,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreePowerDomainIdleScanFrame>
) -> Result<DeviceTreePowerDomainIdleTables, DeviceTreePowerDomainIdleFailure> {
  let stateCountScan = scanPowerDomainIdleSurface(
    tree, scratchNodes: scratchNodes,
    writeStates: nil as UnsafeMutableBufferPointer<DeviceTreePowerDomainIdleState>?,
    resolveAgainst: nil as UnsafeBufferPointer<DeviceTreePowerDomainIdleState>?,
    writeReferences: nil as UnsafeMutableBufferPointer<DeviceTreePowerDomainIdleReference>?)
  let stateCount: Int
  switch stateCountScan {
  case .failure(let failure): return .failure(failure)
  case .success(let counts):
    guard counts.states <= states.count else { return .failure(.capacity) }
    stateCount = counts.states
  }

  let stateWriteScan = scanPowerDomainIdleSurface(
    tree, scratchNodes: scratchNodes,
    writeStates: states,
    resolveAgainst: nil as UnsafeBufferPointer<DeviceTreePowerDomainIdleState>?,
    writeReferences: nil as UnsafeMutableBufferPointer<DeviceTreePowerDomainIdleReference>?)
  switch stateWriteScan {
  case .failure(let failure): return .failure(failure)
  case .success(let counts):
    guard counts.states == stateCount else { return .failure(.malformedTree) }
  }

  let writtenStates = UnsafeMutableBufferPointer(rebasing: states[0..<stateCount])
  sortPowerDomainIdleStates(writtenStates)
  for index in writtenStates.indices.dropFirst()
  where writtenStates[index].handle != 0
    && writtenStates[index].handle == writtenStates[index - 1].handle
  {
    return .failure(.malformedState)
  }
  let sortedStates = UnsafeBufferPointer(rebasing: states[0..<stateCount])

  let referenceCountScan = scanPowerDomainIdleSurface(
    tree, scratchNodes: scratchNodes,
    writeStates: nil as UnsafeMutableBufferPointer<DeviceTreePowerDomainIdleState>?,
    resolveAgainst: sortedStates,
    writeReferences: nil as UnsafeMutableBufferPointer<DeviceTreePowerDomainIdleReference>?)
  let referenceCount: Int
  switch referenceCountScan {
  case .failure(let failure): return .failure(failure)
  case .success(let counts):
    guard counts.references <= references.count else { return .failure(.capacity) }
    referenceCount = counts.references
  }

  let referenceWriteScan = scanPowerDomainIdleSurface(
    tree, scratchNodes: scratchNodes,
    writeStates: nil as UnsafeMutableBufferPointer<DeviceTreePowerDomainIdleState>?,
    resolveAgainst: sortedStates,
    writeReferences: references)
  switch referenceWriteScan {
  case .failure(let failure): return .failure(failure)
  case .success(let counts):
    guard counts.references == referenceCount else { return .failure(.malformedTree) }
  }

  return .success(
    DeviceTreePowerDomainIdleTables(stateCount: stateCount, referenceCount: referenceCount))
}
