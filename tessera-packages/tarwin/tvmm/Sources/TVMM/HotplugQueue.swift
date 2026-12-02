// §24.4 firmware-facing hot-plug notification log. The machine device loop
// serializes producers. Firmware transport writes are definite: false means
// the event was not exposed, so the queue retains it and the state transition
// that depends on publication can be retried without duplication.
public enum MachineHotplugEventKind: UInt8 {
  case cpuPresent = 1
  case cpuWithdrawn = 2
  case pciPresent = 3
  case pciWithdrawn = 4
}

public struct MachineHotplugEvent {
  public let kind: MachineHotplugEventKind
  public let index: UInt16
  public let sequence: UInt64
}

/// A bounded power-of-two event ring. Full applies backpressure to the
/// hot-plug operation; an event is never overwritten or half-published.
/// Capacity is fixed at machine construction, so steady-state hot-plug work
/// does not allocate or scan topology.
public struct MachineHotplugQueue {
  public let capacity: Int
  private var events: [MachineHotplugEvent]
  public private(set) var head: UInt64 = 0
  public private(set) var tail: UInt64 = 0
  public private(set) var valid = true

  public init?(capacity: Int) {
    guard capacity >= 64, capacity <= 1024, capacity & (capacity - 1) == 0 else { return nil }
    self.capacity = capacity
    let zero = MachineHotplugEvent(kind: .cpuPresent, index: 0, sequence: 0)
    events = [MachineHotplugEvent](repeating: zero, count: capacity)
  }

  public var used: UInt64 { head - tail }
  public var empty: Bool { head == tail }

  /// Publish one event atomically with respect to the serialized producer.
  /// CPU and PCI indexes are independently bounded by their topology owners;
  /// this queue accepts only the architecture-independent UInt16 encoding.
  public mutating func publish(_ kind: MachineHotplugEventKind, index: UInt16) -> Bool {
    guard valid, used < UInt64(capacity), head != .max else { return false }
    let slot = Int(head & UInt64(capacity - 1))
    events[slot] = MachineHotplugEvent(kind: kind, index: index, sequence: head + 1)
    head += 1
    return true
  }

  /// Emit events in sequence order. Consumption happens only after the
  /// firmware transport accepts the write, so a failed write cannot lose the
  /// event. Sequence corruption seals the log rather than risking reorder.
  public mutating func drain(limit: UInt64, emit: (MachineHotplugEvent) -> Bool) -> Bool {
    guard valid else { return false }
    var emitted: UInt64 = 0
    while emitted < limit && head != tail {
      let slot = Int(tail & UInt64(capacity - 1))
      let event = events[slot]
      guard event.sequence == tail + 1 else {
        valid = false
        return false
      }
      guard emit(event) else { return false }
      tail += 1
      emitted += 1
    }
    return true
  }

  /// The firmware consumer may acknowledge a copied leading frontier. The
  /// frontier is the count of entries copied since sequence zero, not the last
  /// event's sequence number, and cannot move backwards.
  public mutating func acknowledge(copiedFrontier: UInt64) -> Bool {
    guard valid, copiedFrontier >= tail, copiedFrontier <= head else { return false }
    tail = copiedFrontier
    return true
  }
}
