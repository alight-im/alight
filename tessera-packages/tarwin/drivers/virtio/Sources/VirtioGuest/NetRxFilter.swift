// Virtio-net control virtqueue receive filtering (virtio 1.3 §5.1.6.5.1 and
// §5.1.6.5.2): the driver steers which frames the device passes up through
// VIRTIO_NET_CTRL_RX mode commands and the VIRTIO_NET_CTRL_MAC_TABLE_SET
// filtering tables. Every command is a three-part chain of driver-written
// class/command bytes, driver-written command-specific data and one
// device-written acknowledgement byte, exactly as multi-queue steering is.
//
// Receive filtering is best-effort by the specification's own note: unwanted
// packets may still arrive. Hardware programming is therefore an admission
// optimization only; exact family semantics are enforced in software on the
// receive path (`NetworkReceiveFilter.accepts`) whatever the device does.
//
// CTRL_VLAN is never negotiated: the family contract has no VLAN filtering,
// and a negotiated device starts with an empty VLAN table that drops every
// tagged frame the network stack expects to see. CTRL_RX_EXTRA's suppression
// commands are likewise never negotiated: no family filter state needs
// all-unicast reception or unicast/broadcast suppression, and ALLMULTI off
// with an exact multicast table already suppresses unwanted multicast.

/// One VIRTIO_NET_CTRL_RX or VIRTIO_NET_CTRL_MAC command the driver may
/// place on the control queue. Table entries are six-octet MAC addresses in
/// wire order; construction validates the specification's driver
/// requirements, so a value of this type is evidence the command may be
/// sent at all.
public enum NetRxFilterCommand: Equatable, Sendable {
  /// VIRTIO_NET_CTRL_RX_PROMISC: pass every incoming frame when `on`.
  case promiscuous(Bool)
  /// VIRTIO_NET_CTRL_RX_ALLMULTI: pass every incoming multicast frame when
  /// `on`.
  case allMulticast(Bool)
  /// VIRTIO_NET_CTRL_MAC_TABLE_SET: replace both filtering tables. The
  /// specification orders the data as the unicast table first — entries
  /// without the group bit — then the multicast table; either count may be
  /// zero.
  case macTableSet(unicast: [[UInt8]], multicast: [[UInt8]])

  /// The exact validated table command, or nil when the wire shape would
  /// violate a driver requirement: a MAC entry that is not six octets, a
  /// unicast table entry with the group bit set, or a multicast table entry
  /// without it. Mode commands carry no further validity condition.
  public static func validatedMacTableSet(unicast: [[UInt8]], multicast: [[UInt8]]) -> NetRxFilterCommand? {
    guard unicast.allSatisfy({ $0.count == 6 && $0[0] & 1 == 0 }),
      multicast.allSatisfy({ $0.count == 6 && $0[0] & 1 == 1 })
    else { return nil }
    return .macTableSet(unicast: unicast, multicast: multicast)
  }
}

/// The exact command-specific data bytes of one filtering command: one byte
/// of 0 or 1 for a mode command, or the two little-endian-counted MAC tables
/// of TABLE_SET in unicast-then-multicast order.
public func netRxFilterCommandData(_ command: NetRxFilterCommand) -> [UInt8] {
  switch command {
  case .promiscuous(let on), .allMulticast(let on):
    return [on ? 1 : 0]
  case .macTableSet(let unicast, let multicast):
    var bytes: [UInt8] = []
    bytes.reserveCapacity(8 + (unicast.count + multicast.count) * 6)
    func le32(_ value: Int) {
      for shift in stride(from: 0, through: 24, by: 8) {
        bytes.append(UInt8(truncatingIfNeeded: UInt32(value) >> shift))
      }
    }
    le32(unicast.count)
    for entry in unicast { bytes.append(contentsOf: entry) }
    le32(multicast.count)
    for entry in multicast { bytes.append(contentsOf: entry) }
    return bytes
  }
}

/// The two header bytes of one filtering command: class then command number.
public func netRxFilterCommandHeader(_ command: NetRxFilterCommand) -> [UInt8] {
  switch command {
  case .promiscuous: return [0, 0]  // VIRTIO_NET_CTRL_RX, VIRTIO_NET_CTRL_RX_PROMISC
  case .allMulticast: return [0, 1]  // VIRTIO_NET_CTRL_RX, VIRTIO_NET_CTRL_RX_ALLMULTI
  case .macTableSet: return [1, 0]  // VIRTIO_NET_CTRL_MAC, VIRTIO_NET_CTRL_MAC_TABLE_SET
  }
}

/// Publish one receive-filtering command on the control queue. The three
/// areas are distinct driver-owned DMA spans held pinned until the
/// completion: header, command-specific data and one device-writable
/// acknowledgement byte. False means nothing was written.
public func submitNetRxFilterCommand(
  _ queue: inout SplitQueue, _ cookie: UInt64, command: NetRxFilterCommand,
  header: UInt64, data: UInt64, ack: UInt64,
  _ writeHeader: (UInt64, [UInt8]) -> Void,
  _ writeData: (UInt64, [UInt8]) -> Void,
  _ descriptor: (Int, UInt64, UInt32, UInt16, UInt16) -> Void,
  _ putAvailable: (Int, UInt16) -> Void, _ releaseAvailable: (UInt16) -> Void
) -> Bool {
  let headerBytes = netRxFilterCommandHeader(command)
  let dataBytes = netRxFilterCommandData(command)
  guard validArea(header, 2, 1), validArea(data, UInt64(dataBytes.count), 1), validArea(ack, 1, 1),
    distinctAreas(header, 2, data, UInt64(dataBytes.count)),
    distinctAreas(header, 2, ack, 1),
    distinctAreas(data, UInt64(dataBytes.count), ack, 1)
  else { return false }
  writeHeader(header, headerBytes)
  writeData(data, dataBytes)
  let parts = [
    Segment(iova: header, length: 2, deviceWrites: false),
    Segment(iova: data, length: UInt32(dataBytes.count), deviceWrites: false),
    Segment(iova: ack, length: 1, deviceWrites: true),
  ]
  return queue.submit(cookie, parts, descriptor, putAvailable, releaseAvailable)
}

/// Which frames the device passes up, as the driver last programmed it.
/// At reset every mode is off and both filtering tables are empty (the
/// device requirement of §5.1.6.5.2.1), which is the zero value.
public struct NetRxFilterState: Equatable, Sendable {
  public var promiscuous = false
  public var allMulticast = false
  public var unicastTable: [[UInt8]] = []
  public var multicastTable: [[UInt8]] = []

  public init(
    promiscuous: Bool = false, allMulticast: Bool = false,
    unicastTable: [[UInt8]] = [], multicastTable: [[UInt8]] = []
  ) {
    self.promiscuous = promiscuous
    self.allMulticast = allMulticast
    self.unicastTable = unicastTable
    self.multicastTable = multicastTable
  }

  /// The commands that move this state to `target`, or nil when the target
  /// is not a wire-valid filtering state. Tables are programmed before mode
  /// commands: a table entry is inert until the mode that consults it is
  /// off, while a mode turned off before its table is written would drop
  /// frames the filter admits. Programming therefore never narrows admission
  /// before the replacement evidence is in place; transient over-admission
  /// is exact because the software receive path drops what the family
  /// filter refuses whatever the hardware passes.
  public func program(towards target: NetRxFilterState) -> [NetRxFilterCommand]? {
    var commands: [NetRxFilterCommand] = []
    if unicastTable != target.unicastTable || multicastTable != target.multicastTable {
      guard
        let table = NetRxFilterCommand.validatedMacTableSet(
          unicast: target.unicastTable, multicast: target.multicastTable)
      else { return nil }
      commands.append(table)
    }
    if promiscuous != target.promiscuous {
      commands.append(.promiscuous(target.promiscuous))
    }
    if allMulticast != target.allMulticast {
      commands.append(.allMulticast(target.allMulticast))
    }
    return commands
  }
}

/// The decision state of one control queue's receive-filtering lane. The
/// lane carries one outstanding command at a time and applies one target
/// program in order; the in-force state changes only when the device
/// acknowledges the command that changes it. A refused command abandons the
/// rest of its program: the device has decided, and the divergence between
/// the in-force state and the target is exact evidence the next
/// `program(target:)` diffs against rather than something the driver
/// guesses around. Malformed completion evidence breaks the lane closed.
public struct NetRxFilterSteering: Equatable, Sendable {
  /// The filtering state the device has acknowledged, the reset state until
  /// the first acknowledgement.
  public private(set) var inForce = NetRxFilterState()
  /// The target of the program in flight, nil when no program is running.
  public private(set) var target: NetRxFilterState?
  /// Commands of the running program not yet placed.
  private var remaining: [NetRxFilterCommand] = []
  /// The one command placed and not yet completed, if any.
  public private(set) var outstanding: NetRxFilterCommand?
  public private(set) var broken = false

  public init() {}

  /// Whether the in-force state is the last requested target and nothing
  /// is in flight. False after a device refusal diverged the program, which
  /// is how the composition learns a retry or a new target is needed.
  public var converged: Bool {
    target == nil || (remaining.isEmpty && outstanding == nil && inForce == target)
  }

  /// The command to place on the control queue next, or nil while one is
  /// outstanding, while none remain, or while the lane is broken.
  public func nextCommand() -> NetRxFilterCommand? {
    guard !broken, outstanding == nil else { return nil }
    return remaining.first
  }

  /// Begin moving the in-force state towards `newTarget`. False when the
  /// lane is broken or the target is not wire-valid. A program already in
  /// flight is abandoned except its outstanding command, which the device
  /// still answers: the replacement diff is computed against the in-force
  /// state plus the outstanding command's effect. If the device then refuses
  /// that command the program can under-apply, which is exact rather than
  /// hidden: `converged` reports the divergence and a fresh `program(target:)`
  /// diffs against the true in-force state.
  @discardableResult
  public mutating func program(target newTarget: NetRxFilterState) -> Bool {
    guard !broken else { return false }
    var basis = inForce
    if let outstanding { basis.apply(outstanding) }
    guard let commands = basis.program(towards: newTarget) else { return false }
    target = newTarget
    remaining = commands
    return true
  }

  /// Record the vended command placed in the control queue's available
  /// ring. False when there is nothing to place.
  @discardableResult
  public mutating func placed() -> Bool {
    guard !broken, outstanding == nil, !remaining.isEmpty else { return false }
    outstanding = remaining.removeFirst()
    return true
  }

  /// Apply one validated acknowledgement of the outstanding command. An
  /// accepted command's effect becomes part of the in-force state; a
  /// refusal changes nothing and abandons the rest of the program, leaving
  /// the divergence visible in `converged`. Either way another command may
  /// be placed. Malformed completion evidence breaks the lane closed.
  @discardableResult
  public mutating func complete(_ ack: NetControlAck) -> Bool {
    guard !broken, let command = outstanding else { return false }
    outstanding = nil
    switch ack {
    case .ok:
      inForce.apply(command)
    case .refused:
      remaining = []
    case .invalid:
      broken = true
      return false
    }
    if remaining.isEmpty && inForce == target { target = nil }
    return true
  }

  /// The filtering state after a device reset: every mode off, both tables
  /// empty, nothing in flight. The lane itself survives a reset because the
  /// composition renegotiates rather than breaking.
  public mutating func reset() {
    inForce = NetRxFilterState()
    target = nil
    remaining = []
    outstanding = nil
  }
}

extension NetRxFilterState {
  /// Apply one acknowledged command's effect.
  mutating func apply(_ command: NetRxFilterCommand) {
    switch command {
    case .promiscuous(let on): promiscuous = on
    case .allMulticast(let on): allMulticast = on
    case .macTableSet(let unicast, let multicast):
      unicastTable = unicast
      multicastTable = multicast
    }
  }
}
