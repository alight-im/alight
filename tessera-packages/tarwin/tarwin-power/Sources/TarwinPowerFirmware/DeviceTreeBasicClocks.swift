import KCore
import TarwinBoot

// Devicetree's basic fixed-rate clock providers. `deviceTreeClocks` proves
// the generic provider/consumer link shape; this decoder adds the semantics of
// the two provider bindings whose rate is entirely described by firmware.
// Rows remain evidence rather than a clock-control driver: machine composition
// owns the provider objects, rate-cache lifetime and every clock actuation.

/// The rate evidence of one validated basic clock provider.
public enum DeviceTreeBasicClockRate: Equatable, Sendable {
  /// A `fixed-clock`: exact frequency in hertz and optional accuracy in
  /// parts per billion.
  case fixed(frequencyHz: UInt32, accuracyPPB: UInt32?)
  /// A `fixed-factor-clock`: its one parent reference, multiplier and
  /// divider. The specifier remains in immutable tree memory because leading
  /// cells belong to the parent provider's vocabulary.
  case fixedFactor(
    parentHandle: UInt32, parentSpecifierOffset: UInt64, parentSpecifierCells: UInt32,
    multiplier: UInt32, divider: UInt32)
}

/// One enabled or disabled `fixed-clock`/`fixed-factor-clock` provider node.
///
/// Node identity is immutable tree position rather than the nonunique node
/// name. `handle` is zero when firmware gives the provider no phandle. The
/// optional output name is preserved by presence and position so omission, an
/// empty string and one exact name are different evidence; a present name must
/// be exactly one string.
public struct DeviceTreeBasicClock: Equatable, Sendable {
  public let nodeNameOffset: UInt64
  public let nodeNameLength: UInt64
  public let handle: UInt32
  public let enabled: Bool
  public let hasOutputName: Bool
  public let outputNameOffset: UInt64
  public let outputNameLength: UInt64
  public let rate: DeviceTreeBasicClockRate

  public init(
    nodeNameOffset: UInt64, nodeNameLength: UInt64, handle: UInt32, enabled: Bool,
    hasOutputName: Bool = false, outputNameOffset: UInt64, outputNameLength: UInt64,
    rate: DeviceTreeBasicClockRate
  ) {
    self.nodeNameOffset = nodeNameOffset
    self.nodeNameLength = nodeNameLength
    self.handle = handle
    self.enabled = enabled
    self.hasOutputName = hasOutputName
    self.outputNameOffset = outputNameOffset
    self.outputNameLength = outputNameLength
    self.rate = rate
  }

  /// Whether the provider node is named `name` in `tree`.
  public func nodeIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: nodeNameOffset, length: nodeNameLength, name)
  }

  /// Whether the optional `clock-output-names` string is `name` in `tree`.
  public func outputIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    hasOutputName && treeBytesEqual(tree, at: outputNameOffset, length: outputNameLength, name)
  }

  /// Cell `index` of a fixed-factor parent specifier, or nil when the row is
  /// not fixed-factor or the index is outside the provider's declared width.
  public func factorParentSpecifierCell<Tree: ByteSource>(_ tree: Tree, at index: UInt32) -> UInt32? {
    guard case .fixedFactor(_, let specifierOffset, let specifierCells, _, _) = rate,
      index < specifierCells
    else { return nil }
    return treeCell(tree, at: specifierOffset + UInt64(index) * 4)
  }

  /// Apply the fixed-factor rate transform to an exactly known parent rate.
  ///
  /// A zero multiplier is valid binding evidence and produces a zero rate;
  /// only the divider has the binding's nonzero minimum. The multiplication is
  /// full width and the division truncates toward zero, matching integer
  /// clock-rate arithmetic. Nil means the row is not a
  /// fixed-factor clock or the intermediate product/quotient cannot be
  /// represented in 64 bits; the decoder never wraps such input into a false
  /// frequency. Fixed rows do not need parent input because their frequency is
  /// already exact firmware evidence.
  public func factorRateHz(parentHz: UInt64) -> UInt64? {
    guard case .fixedFactor(_, _, _, let multiplier, let divider) = rate, divider != 0
    else { return nil }
    let divisor = UInt64(divider)
    let product = parentHz.multipliedFullWidth(by: UInt64(multiplier))
    guard product.high < divisor else { return nil }
    return divisor.dividingFullWidth((high: product.high, low: product.low)).quotient
  }
}

/// Why basic clock rates could not be decoded.
public enum DeviceTreeBasicClockFailure: UInt8, Equatable, Sendable, Error {
  /// The flattened tree or a universal `status`/`phandle` property is
  /// malformed.
  case malformedTree = 1
  /// A fixed or fixed-factor node violates its binding: wrong or repeated
  /// required property, nonzero `#clock-cells`, malformed output name, a
  /// missing or non-single parent clock tuple, an unknown/disabled/self
  /// parent, or a zero divider.
  case malformedClock = 2
  /// The caller's row or node-depth storage is too small.
  case capacity = 3
}

/// Scratch state for one open node while basic clocks are scanned. The
/// contents are private to the decoder; callers provide only pinned storage.
public struct DeviceTreeBasicClockScanFrame: Equatable, Sendable {
  var nameOffset: UInt64 = 0
  var nameLength: UInt64 = 0
  var enabled = true
  var fixed = false
  var factor = false
  var compatibleMalformed = false
  var handle: UInt32?
  var providerCells: UInt32?
  var frequencyHz: UInt32?
  var accuracyPPB: UInt32?
  var outputNameOffset: UInt64 = 0
  var outputNameLength: UInt64 = 0
  var clocksAt: UInt64 = 0
  var clocksLength: UInt64 = 0
  var multiplier: UInt32?
  var divider: UInt32?
  var sawStatus = false
  var sawCompatible = false
  var sawHandle = false
  var sawProviderCells = false
  var sawFrequency = false
  var sawAccuracy = false
  var sawOutputName = false
  var sawClocks = false
  var sawMultiplier = false
  var sawDivider = false
  var malformedProviderCells = false
  var malformedFrequency = false
  var malformedAccuracy = false
  var malformedOutputName = false
  var malformedClocks = false
  var malformedMultiplier = false
  var malformedDivider = false
  var unknownProperty = false

  public init() {}
}

private func basicClocksProperty<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem, _ name: StaticString
) -> Bool {
  treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, name)
}

private func validBasicClockOutputName<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem
) -> (offset: UInt64, length: UInt64)? {
  guard item.valueLength > 0, tree.byteAt(item.valueAt + item.valueLength - 1) == 0 else {
    return nil
  }
  // Exactly one string is permitted. Its terminator is therefore the first
  // NUL as well as the final byte.
  var at = item.valueAt
  while at < item.valueAt + item.valueLength - 1 {
    if tree.byteAt(at) == 0 { return nil }
    at += 1
  }
  return (item.valueAt, item.valueLength - 1)
}

private func basicClockParent<Tree: ByteSource>(
  _ tree: Tree, at offset: UInt64, length: UInt64,
  providers: UnsafeBufferPointer<DeviceTreeFirmwareProvider>
) -> (handle: UInt32, specifierOffset: UInt64, specifierCells: UInt32)? {
  guard length >= 4, length & 3 == 0 else { return nil }
  let handle = treeCell(tree, at: offset)
  guard let provider = linkProvider(handle, providers: providers), provider.enabled else {
    return nil
  }
  let tupleCells = UInt64(provider.specifierCells) + 1
  guard UInt64(length / 4) == tupleCells else { return nil }
  return (handle, offset + 4, provider.specifierCells)
}

private func scanBasicClocks<Tree: ByteSource>(
  _ tree: Tree,
  providers: UnsafeBufferPointer<DeviceTreeFirmwareProvider>,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeBasicClockScanFrame>,
  writeRows: UnsafeMutableBufferPointer<DeviceTreeBasicClock>?
) -> Result<Int, DeviceTreeBasicClockFailure> {
  var cursor = openTree(tree)
  var depth = 0
  var count = 0

  while !cursor.ended {
    let item = nextItem(tree, c: &cursor)
    guard !cursor.failed else { return .failure(.malformedTree) }
    switch item.token {
    case 1:
      guard depth < scratchNodes.count else { return .failure(.capacity) }
      scratchNodes[depth] = DeviceTreeBasicClockScanFrame()
      scratchNodes[depth].nameOffset = item.nameAt
      scratchNodes[depth].nameLength = item.nameLength
      depth += 1

    case 3:
      guard depth != 0 else { return .failure(.malformedTree) }
      let index = depth - 1
      if basicClocksProperty(tree, item, "status") {
        guard !scratchNodes[index].sawStatus else { return .failure(.malformedTree) }
        scratchNodes[index].sawStatus = true
        scratchNodes[index].enabled = treeStatusIsOkay(tree, item)
      } else if basicClocksProperty(tree, item, "compatible") {
        guard !scratchNodes[index].sawCompatible else { return .failure(.malformedTree) }
        scratchNodes[index].sawCompatible = true
        let fixed = treeStringList(tree, item, holds: "fixed-clock") ?? false
        let factor = treeStringList(tree, item, holds: "fixed-factor-clock") ?? false
        scratchNodes[index].fixed = fixed
        scratchNodes[index].factor = factor
        if fixed || factor {
          let exactFixed = treeBytesEqual(
            tree, at: item.valueAt, length: item.valueLength, "fixed-clock", terminated: true)
          let exactFactor = treeBytesEqual(
            tree, at: item.valueAt, length: item.valueLength, "fixed-factor-clock", terminated: true)
          scratchNodes[index].compatibleMalformed = fixed == factor || !(exactFixed || exactFactor)
        }
      } else if basicClocksProperty(tree, item, "phandle") {
        guard !scratchNodes[index].sawHandle else { return .failure(.malformedTree) }
        scratchNodes[index].sawHandle = true
        guard let handle = treeOneCell(tree, item), handle != 0, handle != .max else {
          return .failure(.malformedTree)
        }
        scratchNodes[index].handle = handle
      } else if basicClocksProperty(tree, item, "#clock-cells") {
        guard !scratchNodes[index].sawProviderCells else {
          scratchNodes[index].malformedProviderCells = true
          continue
        }
        scratchNodes[index].sawProviderCells = true
        if let cells = treeOneCell(tree, item) {
          scratchNodes[index].providerCells = cells
        } else {
          scratchNodes[index].malformedProviderCells = true
        }
      } else if basicClocksProperty(tree, item, "clock-frequency") {
        guard !scratchNodes[index].sawFrequency else {
          scratchNodes[index].malformedFrequency = true
          continue
        }
        scratchNodes[index].sawFrequency = true
        if let frequency = treeOneCell(tree, item) {
          scratchNodes[index].frequencyHz = frequency
        } else {
          scratchNodes[index].malformedFrequency = true
        }
      } else if basicClocksProperty(tree, item, "clock-accuracy") {
        guard !scratchNodes[index].sawAccuracy else {
          scratchNodes[index].malformedAccuracy = true
          continue
        }
        scratchNodes[index].sawAccuracy = true
        if let accuracy = treeOneCell(tree, item) {
          scratchNodes[index].accuracyPPB = accuracy
        } else {
          scratchNodes[index].malformedAccuracy = true
        }
      } else if basicClocksProperty(tree, item, "clock-output-names") {
        guard !scratchNodes[index].sawOutputName else {
          scratchNodes[index].malformedOutputName = true
          continue
        }
        scratchNodes[index].sawOutputName = true
        if let output = validBasicClockOutputName(tree, item) {
          scratchNodes[index].outputNameOffset = output.offset
          scratchNodes[index].outputNameLength = output.length
        } else {
          scratchNodes[index].malformedOutputName = true
        }
      } else if basicClocksProperty(tree, item, "clocks") {
        guard !scratchNodes[index].sawClocks else {
          scratchNodes[index].malformedClocks = true
          continue
        }
        scratchNodes[index].sawClocks = true
        scratchNodes[index].clocksAt = item.valueAt
        scratchNodes[index].clocksLength = item.valueLength
      } else if basicClocksProperty(tree, item, "clock-mult") {
        guard !scratchNodes[index].sawMultiplier else {
          scratchNodes[index].malformedMultiplier = true
          continue
        }
        scratchNodes[index].sawMultiplier = true
        if let multiplier = treeOneCell(tree, item) {
          scratchNodes[index].multiplier = multiplier
        } else {
          scratchNodes[index].malformedMultiplier = true
        }
      } else if basicClocksProperty(tree, item, "clock-div") {
        guard !scratchNodes[index].sawDivider else {
          scratchNodes[index].malformedDivider = true
          continue
        }
        scratchNodes[index].sawDivider = true
        if let divider = treeOneCell(tree, item) {
          scratchNodes[index].divider = divider
        } else {
          scratchNodes[index].malformedDivider = true
        }
      } else {
        // Both bindings use additionalProperties:false. Record rather than
        // reject immediately because `compatible` may not have been read yet;
        // the bit is meaningful only when the node proves to be a basic clock.
        scratchNodes[index].unknownProperty = true
      }

    case 2:
      guard depth != 0 else { return .failure(.malformedTree) }
      let frame = scratchNodes[depth - 1]
      depth -= 1
      guard frame.fixed || frame.factor else { continue }
      guard !frame.compatibleMalformed, !frame.malformedProviderCells,
        !frame.malformedFrequency, !frame.malformedAccuracy, !frame.malformedOutputName,
        !frame.malformedClocks, !frame.malformedMultiplier, !frame.malformedDivider,
        !frame.unknownProperty, frame.providerCells == 0
      else { return .failure(.malformedClock) }

      let rate: DeviceTreeBasicClockRate
      if frame.fixed {
        guard let frequency = frame.frequencyHz, !frame.sawClocks,
          frame.multiplier == nil, frame.divider == nil
        else { return .failure(.malformedClock) }
        rate = .fixed(frequencyHz: frequency, accuracyPPB: frame.accuracyPPB)
      } else {
        guard frame.sawClocks, let multiplier = frame.multiplier,
          let divider = frame.divider, divider != 0, !frame.sawFrequency,
          frame.accuracyPPB == nil,
          let parent = basicClockParent(
            tree, at: frame.clocksAt, length: frame.clocksLength, providers: providers),
          parent.handle != frame.handle
        else { return .failure(.malformedClock) }
        rate = .fixedFactor(
          parentHandle: parent.handle, parentSpecifierOffset: parent.specifierOffset,
          parentSpecifierCells: parent.specifierCells, multiplier: multiplier, divider: divider)
      }

      if let writeRows {
        guard count < writeRows.count else { return .failure(.capacity) }
        writeRows.initializeElement(
          at: count,
          to: DeviceTreeBasicClock(
            nodeNameOffset: frame.nameOffset, nodeNameLength: frame.nameLength,
            handle: frame.handle ?? 0, enabled: frame.enabled,
            hasOutputName: frame.sawOutputName,
            outputNameOffset: frame.outputNameOffset, outputNameLength: frame.outputNameLength,
            rate: rate))
      }
      count += 1

    default:
      break
    }
  }
  guard depth == 0 else { return .failure(.malformedTree) }
  return .success(count)
}

/// Read every `fixed-clock` and `fixed-factor-clock` provider of a flattened
/// devicetree in tree order.
///
/// `providers` must be the initialized, handle-sorted provider prefix produced
/// by `deviceTreeClocks` for the same immutable tree. That generic pass proves
/// provider handles and consumer tuple shape; this decoder adds the basic
/// bindings' exact rate properties. A fixed-frequency row requires
/// `clock-frequency`, forbids parent/factor properties and preserves optional
/// accuracy. A fixed-factor row requires one parent tuple, multiplier and
/// nonzero divider, forbids frequency/accuracy properties and preserves the
/// exact parent specifier position. Both require `#clock-cells` zero and a
/// compatible list consisting of exactly the binding string. Disabled rows
/// remain visible as inert firmware evidence.
///
/// Validation and counting finish before the first row is written. Nil is
/// never used for malformed input: the result names malformed tree, malformed
/// clock or capacity evidence exactly. No heap allocation or clock actuation
/// occurs.
public func deviceTreeBasicClocks<Tree: ByteSource>(
  _ tree: Tree,
  providers: UnsafeBufferPointer<DeviceTreeFirmwareProvider>,
  into rows: UnsafeMutableBufferPointer<DeviceTreeBasicClock>,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeBasicClockScanFrame>
) -> Result<Int, DeviceTreeBasicClockFailure> {
  let validation = scanBasicClocks(
    tree, providers: providers, scratchNodes: scratchNodes,
    writeRows: nil as UnsafeMutableBufferPointer<DeviceTreeBasicClock>?)
  let required: Int
  switch validation {
  case .failure(let failure): return .failure(failure)
  case .success(let count): required = count
  }
  guard required <= rows.count else { return .failure(.capacity) }
  let written = scanBasicClocks(
    tree, providers: providers, scratchNodes: scratchNodes, writeRows: rows)
  switch written {
  case .failure(let failure): return .failure(failure)
  case .success(let count):
    guard count == required else { return .failure(.malformedClock) }
    return .success(count)
  }
}

/// The exact rate answer for one basic clock row.
///
/// `resolved` is the only answer a composition may program or cache as a
/// frequency. `externalParent` means the fixed-factor chain leaves the basic
/// clock bindings at the returned provider handle; the composition must join
/// that provider's own clock implementation before retrying downstream rows.
/// `cyclic` and `unrepresentable` fail closed because neither has an exact
/// integer frequency in the machine's 64-bit hertz representation. A disabled
/// row or chain is inert evidence rather than a programmable clock.
public enum DeviceTreeBasicClockRateResolution: Equatable, Sendable {
  /// The exact frequency of the clock in hertz.
  case resolved(rateHz: UInt64)
  /// The row or an ancestor row is disabled firmware evidence.
  case disabled
  /// Resolution depends on a clock provider outside the basic-clock table.
  case externalParent(handle: UInt32)
  /// Fixed-factor parents form a cycle, so no fixed point exists.
  case cyclic
  /// Exact integer rate arithmetic cannot represent an intermediate or final
  /// frequency in 64 bits.
  case unrepresentable
}

/// Why basic-clock rates could not be resolved into fixed output.
public enum DeviceTreeBasicClockRateResolutionFailure: UInt8, Equatable, Sendable, Error {
  /// The caller's output or scratch storage is smaller than the row table.
  case capacity = 1
  /// Rows contradict the invariants `deviceTreeBasicClocks` validates: a
  /// zero factor divider, a self-parent, or two rows with one nonzero handle.
  case malformedRows = 2
}

private func sortBasicClockHandles(
  _ order: UnsafeMutableBufferPointer<Int>,
  rows: UnsafeBufferPointer<DeviceTreeBasicClock>, count: Int
) {
  func less(_ left: Int, _ right: Int) -> Bool {
    let leftHandle = rows[left].handle
    let rightHandle = rows[right].handle
    if leftHandle != rightHandle { return leftHandle < rightHandle }
    return left < right
  }

  func siftDown(_ rootStart: Int, heapCount: Int) {
    var root = rootStart
    while true {
      var candidate = root
      let left = root * 2 + 1
      let right = left + 1
      if left < heapCount, less(order[candidate], order[left]) { candidate = left }
      if right < heapCount, less(order[candidate], order[right]) { candidate = right }
      if candidate == root { return }
      let value = order[root]
      order[root] = order[candidate]
      order[candidate] = value
      root = candidate
    }
  }

  if count < 2 { return }
  var parent = (count - 2) / 2
  while parent > 0 {
    siftDown(parent, heapCount: count)
    parent -= 1
  }
  siftDown(0, heapCount: count)

  var end = count
  while end > 1 {
    end -= 1
    let value = order[0]
    order[0] = order[end]
    order[end] = value
    siftDown(0, heapCount: end)
  }
}

/// Resolve every fixed and fixed-factor clock rate whose complete parent
/// chain stays inside one validated basic-clock table.
///
/// `rows` are the leading rows returned by `deviceTreeBasicClocks`; exactly
/// `rows.count` leading answers, ordered the same way, are initialized in
/// `resolutions` on success. `handleOrder` and `chain` each need
/// `rows.count` elements and `state` needs one byte per row. The resolver
/// heapsorts handle lookup evidence in `handleOrder`, then follows each
/// functional parent chain once. Nodes found during a chain walk are written
/// in reverse order, so a long chain costs its length once rather than once
/// per descendant; lookup remains logarithmic in the number of rows.
///
/// The operation is pure arithmetic over immutable rows. It does not actuate
/// a clock controller, cache rates or resolve a parent provider outside the
/// fixed/fixed-factor binding family. Capacity and row-invariant failures are
/// detected before any answer is written.
public func deviceTreeResolveBasicClockRates(
  rows: UnsafeBufferPointer<DeviceTreeBasicClock>,
  into resolutions: UnsafeMutableBufferPointer<DeviceTreeBasicClockRateResolution>,
  handleOrder: UnsafeMutableBufferPointer<Int>,
  chain: UnsafeMutableBufferPointer<Int>,
  state: UnsafeMutableBufferPointer<UInt8>
) -> Result<Int, DeviceTreeBasicClockRateResolutionFailure> {
  let count = rows.count
  guard resolutions.count >= count, handleOrder.count >= count,
    chain.count >= count, state.count >= count
  else { return .failure(.capacity) }

  for index in 0..<count {
    handleOrder[index] = index
    state[index] = 0
  }
  sortBasicClockHandles(handleOrder, rows: rows, count: count)

  func rowIndex(of handle: UInt32) -> Int? {
    guard handle != 0 else { return nil }
    var low = 0
    var high = count
    while low < high {
      let middle = (low + high) / 2
      let candidate = rows[handleOrder[middle]].handle
      if candidate < handle {
        low = middle + 1
      } else {
        high = middle
      }
    }
    guard low < count, rows[handleOrder[low]].handle == handle else { return nil }
    return handleOrder[low]
  }

  if count > 1 {
    for index in 1..<count {
      let left = rows[handleOrder[index - 1]].handle
      let right = rows[handleOrder[index]].handle
      if left != 0, left == right { return .failure(.malformedRows) }
    }
  }
  for row in rows {
    guard case .fixedFactor(let parent, _, _, _, let divider) = row.rate else { continue }
    if divider == 0 || parent == row.handle { return .failure(.malformedRows) }
  }

  // State values: 0 unknown, 1 on the chain currently being walked, 2 done.
  for start in 0..<count {
    if state[start] == 2 { continue }
    var pathLength = 0
    var current = start
    var initial: DeviceTreeBasicClockRateResolution
    var terminalIsPathRow = false

    while true {
      if state[current] == 2 {
        initial = resolutions[current]
        terminalIsPathRow = false
        break
      }
      if state[current] == 1 {
        initial = .cyclic
        terminalIsPathRow = false
        break
      }

      state[current] = 1
      chain[pathLength] = current
      pathLength += 1

      let row = rows[current]
      if !row.enabled {
        initial = .disabled
        terminalIsPathRow = true
        break
      }
      switch row.rate {
      case .fixed(let frequency, _):
        initial = .resolved(rateHz: UInt64(frequency))
        terminalIsPathRow = true
      case .fixedFactor(let parentHandle, _, _, _, _):
        if let parent = rowIndex(of: parentHandle) {
          current = parent
          continue
        }
        initial = .externalParent(handle: parentHandle)
        terminalIsPathRow = true
      }
      break
    }

    var inherited = initial
    var factorRows = pathLength
    if terminalIsPathRow {
      factorRows -= 1
      let terminal = chain[factorRows]
      resolutions.initializeElement(at: terminal, to: inherited)
      state[terminal] = 2
    }

    var position = factorRows
    while position != 0 {
      position -= 1
      let index = chain[position]
      let answer: DeviceTreeBasicClockRateResolution
      switch inherited {
      case .resolved(let parentRate):
        if let rate = rows[index].factorRateHz(parentHz: parentRate) {
          answer = .resolved(rateHz: rate)
        } else {
          answer = .unrepresentable
        }
      case .disabled, .externalParent, .cyclic, .unrepresentable:
        answer = inherited
      }
      resolutions.initializeElement(at: index, to: answer)
      state[index] = 2
      inherited = answer
    }
  }
  return .success(count)
}
