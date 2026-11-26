import TarwinABI
import TarwinSyscall

/// The fixed little-endian records a DeviceKit manager reads through its
/// DeviceRoot resource (Tarwin §9.4, §19.1). Version 1 is 64 words for one
/// node; an event is two words of event header followed by that record for
/// an addition. Word 15 of a node is its bus revision (the PCI revision ID
/// for a PCI function, zero where the bus has none). Unsupported or reserved
/// words are zero.
public enum DeviceRootRecord {
  public static let version: UInt64 = 1
  public static let nodeWords = 64
  public static let nodeBytes = nodeWords * 8
  public static let eventWords = 66
  public static let eventBytes = eventWords * 8

  public static let locationPci: UInt64 = 1
  public static let locationFirmware: UInt64 = 2
  public static let apertureFrameBuffer: UInt64 = 1
  public static let deviceWakeCapable: UInt64 = 1

  public static let eventOrderlyRemoval: UInt64 = 1
  public static let eventSurpriseRemoval: UInt64 = 2
  public static let eventAddition: UInt64 = 3

  /// The `after` value that asks for a snapshot rather than a delta. Real
  /// revisions never reach it: staging refuses revision `UInt64.max`.
  public static let snapshot: UInt64 = .max

  @inline(__always)
  private static func writeNode<let N: Int>(
    _ node: RegistryNode, into words: inout InlineArray<N, UInt64>, at base: Int
  ) {
    precondition(base >= 0 && base + nodeWords <= N)
    let device = node.device
    words[base] = version
    words[base + 1] = node.id
    words[base + 2] = node.parentID
    switch device.location {
    case .pci(let segment, let requester):
      words[base + 3] = locationPci
      words[base + 4] = UInt64(segment)
      words[base + 5] = UInt64(requester)
    case .firmware(let value):
      words[base + 3] = locationFirmware
      words[base + 4] = value
      words[base + 5] = 0
    }
    words[base + 6] = device.stable.high
    words[base + 7] = device.stable.low
    words[base + 8] = device.identity
    words[base + 9] = UInt64(device.deviceClass)
    words[base + 10] = device.group ?? 0
    words[base + 11] = UInt64(device.mmio.count)
    words[base + 12] = UInt64(device.wiredInterrupts)
    words[base + 13] = UInt64(device.powerStates)
    words[base + 14] = device.wakeCapable ? deviceWakeCapable : 0
    words[base + 15] = UInt64(device.revision)
    for index in 0..<device.mmio.count {
      let aperture = device.mmio[index]
      let at = base + 16 + index * 3
      words[at] = aperture.range.base
      words[at + 1] = aperture.range.length
      words[at + 2] = aperture.frameBuffer ? apertureFrameBuffer : 0
    }
  }

  /// Write the version-1 record of `node`. Words after the node's aperture
  /// count stay zero, so a reader never sees aperture data the count does
  /// not cover.
  public static func encode(node: RegistryNode, into words: inout InlineArray<64, UInt64>) {
    for index in 0..<nodeWords { words[index] = 0 }
    writeNode(node, into: &words, at: 0)
  }

  /// Write the version-1 record of `event`. A removal names its node in
  /// word 1 and leaves the addition record zero; an addition carries the
  /// added node from word 2.
  public static func encode(event: RegistryEvent, into words: inout InlineArray<66, UInt64>) {
    for index in 0..<eventWords { words[index] = 0 }
    switch event {
    case .removed(let id, let reason):
      words[0] = reason == .surprise ? eventSurpriseRemoval : eventOrderlyRemoval
      words[1] = id
    case .added(let node):
      words[0] = eventAddition
      words[1] = 0
      writeNode(node, into: &words, at: 2)
    }
  }
}

/// `DeviceRoot.change(root, after)`. `after` is the revision the caller last
/// consumed, or `DeviceRootRecord.snapshot` to ask for a snapshot. Success
/// answers the outcome in detail (0 unchanged, 1 snapshot, 2 changes), the
/// current revision in first and the number of nodes or events in second.
public struct DeviceRootChangeQuery {
  public static let unchanged: UInt64 = 0
  public static let snapshot: UInt64 = 1
  public static let changes: UInt64 = 2

  fileprivate let after: UInt64

  public init(after: UInt64) { self.after = after }

  /// Answer under the registry lock. The registry itself decides whether an
  /// old revision is still the delta it keeps or a lapse that needs a
  /// snapshot; a transition in progress is `Busy`, never a partial view.
  public func answer(deviceRoot: Bool, registry: borrowing HardwareRegistry) -> CallResult {
    let requested = after == DeviceRootRecord.snapshot ? nil : after
    switch registry.change(deviceRoot: deviceRoot, after: requested) {
    case .denied: return deviceRootError(4)
    case .transitioning: return deviceRootError(22)
    case .unchanged:
      return CallResult(detail: Self.unchanged, first: registry.revision)
    case .snapshot(let revision, let nodes):
      return CallResult(detail: Self.snapshot, first: revision, second: UInt64(nodes))
    case .changes(let revision, let events):
      return CallResult(detail: Self.changes, first: revision, second: UInt64(events))
    }
  }
}

/// Shared validation of one fixed-record read. The read serves only the
/// revision `change` answered: a reconciliation before the next record is a
/// BadState and the manager starts that read again rather than mixing two
/// registries.
@inline(__always)
private func deviceRootRecordCheck(
  deviceRoot: Bool, revision: UInt64, index: UInt64, output: UInt64,
  registry: borrowing HardwareRegistry
) -> UInt32 {
  guard output != 0, output & 7 == 0 else { return 1 }
  guard deviceRoot else { return 4 }
  guard registry.revision == revision else { return 23 }
  guard index <= UInt64(Int.max) else { return 6 }
  return 0
}

/// `DeviceRoot.snapshotNode(root, revision, index, output)`: write one
/// 512-byte node record of the current snapshot to the caller.
public struct DeviceRootSnapshotNodeQuery {
  fileprivate let revision: UInt64, index: UInt64, output: UInt64

  public init(revision: UInt64, index: UInt64, output: UInt64) {
    self.revision = revision
    self.index = index
    self.output = output
  }

  /// Fill `words` under the registry lock. Zero is success; a nonzero
  /// answer is the call's error code and leaves the record unwritten.
  public func encode(
    deviceRoot: Bool, registry: borrowing HardwareRegistry,
    into words: inout InlineArray<64, UInt64>
  ) -> UInt32 {
    let checked = deviceRootRecordCheck(
      deviceRoot: deviceRoot, revision: revision, index: index, output: output, registry: registry)
    guard checked == 0 else { return checked }
    guard let node = registry.snapshotNode(at: Int(index)) else { return 6 }
    DeviceRootRecord.encode(node: node, into: &words)
    return 0
  }
}

/// `DeviceRoot.changeEvent(root, revision, index, output)`: write one
/// 528-byte event record of the current delta to the caller.
public struct DeviceRootChangeEventQuery {
  fileprivate let revision: UInt64, index: UInt64, output: UInt64

  public init(revision: UInt64, index: UInt64, output: UInt64) {
    self.revision = revision
    self.index = index
    self.output = output
  }

  /// Fill `words` under the registry lock. Zero is success; a nonzero
  /// answer is the call's error code and leaves the record unwritten.
  public func encode(
    deviceRoot: Bool, registry: borrowing HardwareRegistry,
    into words: inout InlineArray<66, UInt64>
  ) -> UInt32 {
    let checked = deviceRootRecordCheck(
      deviceRoot: deviceRoot, revision: revision, index: index, output: output, registry: registry)
    guard checked == 0 else { return checked }
    guard let event = registry.event(at: Int(index)) else { return 6 }
    DeviceRootRecord.encode(event: event, into: &words)
    return 0
  }
}

/// The kernel context behind the DeviceRoot resource calls (Tarwin §9.4,
/// §19.1–2). The context resolves the resource, registry node and driver
/// process handles and owns every authority decision; this provider only
/// carries the fixed register shapes.
public protocol DeviceRootCallContext {
  /// DeviceRoot.createSlot(root, node, driver): create the node's DeviceSlot
  /// for the driver process and install its handle in the caller's table.
  mutating func createSlot(root: UInt64, node: UInt64, driver: UInt64) -> CallResult
  /// DeviceRoot.change(root, after): describe the registry snapshot or delta
  /// the caller can then read record by record.
  mutating func change(root: UInt64, after: UInt64) -> CallResult
  /// DeviceRoot.snapshotNode(root, revision, index, output): write one node
  /// record of the revision `change` answered.
  mutating func snapshotNode(root: UInt64, revision: UInt64, index: UInt64, output: UInt64)
    -> CallResult
  /// DeviceRoot.changeEvent(root, revision, index, output): write one event
  /// record of the delta `change` answered.
  mutating func changeEvent(root: UInt64, revision: UInt64, index: UInt64, output: UInt64)
    -> CallResult
}

@inline(__always)
private func deviceRootError(_ code: UInt32) -> CallResult {
  CallResult(status: syscallStatus(code, 5))
}

/// Provider for the calls a DeviceKit manager makes on its DeviceRoot
/// resource. No call has tail arguments on any supported ISA.
public struct DeviceRootCalls<C: DeviceRootCallContext>: CallProvider {
  public var context: C
  public init(_ context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.deviceRootCreateSlot: 3
    case TarwinCall.deviceRootChange: 2
    case TarwinCall.deviceRootSnapshotNode, TarwinCall.deviceRootChangeEvent: 4
    default: nil
    }
  }

  public mutating func copyUserWords(
    from address: UInt64, into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    switch number {
    case TarwinCall.deviceRootCreateSlot:
      guard words.count == 3 else { return deviceRootError(1) }
      return context.createSlot(root: words[0], node: words[1], driver: words[2])
    case TarwinCall.deviceRootChange:
      guard words.count == 2 else { return deviceRootError(1) }
      return context.change(root: words[0], after: words[1])
    case TarwinCall.deviceRootSnapshotNode:
      guard words.count == 4 else { return deviceRootError(1) }
      return context.snapshotNode(
        root: words[0], revision: words[1], index: words[2], output: words[3])
    case TarwinCall.deviceRootChangeEvent:
      guard words.count == 4 else { return deviceRootError(1) }
      return context.changeEvent(
        root: words[0], revision: words[1], index: words[2], output: words[3])
    default:
      return deviceRootError(10)
    }
  }
}
