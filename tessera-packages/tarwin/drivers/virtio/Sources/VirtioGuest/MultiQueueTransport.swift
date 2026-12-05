/// Multi-queue transport establishment over the PCI transport: the work the
/// multi-queue compositions (`BlockMultiQueue`, `NetMultiQueue`) leave to
/// the transport. Every queue the plan chose is configured in a fixed order
/// — memory published, MSI-X vector bound, then the queue enabled — and the
/// plan's establishment evidence is recorded only for a queue the device
/// accepted completely. The first failure ends the pass: no later queue is
/// touched, the driver-live transition never happens, and the caller owes
/// the device a reset, because a queue whose memory was published without
/// being enabled is forgotten only that way. The returned doorbell offsets
/// are indexed by hardware queue or virtqueue number; they are the caller's
/// notify-window positions for the life of the queue memory.
///
/// `vector` is consulted once per established queue with its hardware queue
/// number and answers the MSI-X vector already allocated for it out of the
/// MSI-X table, or nil for the shared interrupt/polling fallback. It is
/// never consulted for a queue the pass does not reach, so an allocator can
/// hand out table entries strictly in order.

/// Establish every chosen queue of a block plan in hardware queue order.
/// `memories` is one validated allocation per chosen queue in queue order;
/// any other count refuses the pass before the device is touched. Nil means
/// the pass failed somewhere: `plan` carries establishment bits only for the
/// queues completed before the failure, so it can never become ready, and
/// the device is owed a reset.
public func establishPciBlockQueues(
  plan: inout BlockMultiQueue,
  memories: [QueueMemory],
  transport: TransportWindows,
  read: (UInt32, UInt32) -> UInt32,
  write: (UInt32, UInt32, UInt32) -> Void,
  vector: (UInt32) -> UInt16?
) -> [UInt64]? {
  guard !plan.enabled, memories.count == Int(plan.chosen) else { return nil }
  var doorbells: [UInt64] = []
  doorbells.reserveCapacity(memories.count)
  for queue in 0..<plan.chosen {
    guard
      case .offset(let doorbell) = setupPciQueue(
        UInt16(queue), memories[Int(queue)], transport, read, write,
        vector: vector(queue)),
      plan.established(queue: queue)
    else { return nil }
    doorbells.append(doorbell)
  }
  return doorbells
}

/// Establish every queue of a network multi-queue plan in the plan's own
/// order: each chosen pair in ascending order, its receive virtqueue before
/// its transmit virtqueue, then the control queue when the negotiation has
/// one. The virtqueue indices are `NetQueueIndex`'s exact §5.1.2 arithmetic —
/// the control queue follows the device maximum pair count, never the count
/// in use — so a device that numbers queues differently fails its first
/// out-of-range queue rather than being steered through the wrong ring.
///
/// `receive` and `transmit` hold one memory per chosen pair in pair order;
/// `control` is required exactly when the negotiation has a control queue —
/// passing one a CTRL_VQ-less negotiation cannot have is a malformed
/// composition and refuses the pass before the device is touched. The result
/// is indexed by virtqueue number up to the control index: entries for pairs
/// the composition never chose are nil because no such queue was configured,
/// whatever the device's `num_queues` exposes.
public func establishPciNetQueues(
  plan: inout NetMultiQueue,
  receive: [QueueMemory],
  transmit: [QueueMemory],
  control: QueueMemory?,
  transport: TransportWindows,
  read: (UInt32, UInt32) -> UInt32,
  write: (UInt32, UInt32, UInt32) -> Void,
  vector: (UInt32) -> UInt16?
) -> [UInt64?]? {
  guard receive.count == Int(plan.chosen), transmit.count == Int(plan.chosen),
    (control != nil) == plan.hasControlQueue,
    let controlIndex = NetQueueIndex.control(maximumPairs: plan.maximum)
  else { return nil }
  var doorbells = [UInt64?](repeating: nil, count: Int(controlIndex) + 1)
  for pair in 0..<plan.chosen {
    let receiveIndex = NetQueueIndex.receive(pair: pair)
    guard
      case .offset(let receiveDoorbell) = setupPciQueue(
        UInt16(receiveIndex), receive[Int(pair)], transport, read, write,
        vector: vector(receiveIndex)),
      plan.establishedReceive(pair: pair)
    else { return nil }
    doorbells[Int(receiveIndex)] = receiveDoorbell
    let transmitIndex = NetQueueIndex.transmit(pair: pair)
    guard
      case .offset(let transmitDoorbell) = setupPciQueue(
        UInt16(transmitIndex), transmit[Int(pair)], transport, read, write,
        vector: vector(transmitIndex)),
      plan.establishedTransmit(pair: pair)
    else { return nil }
    doorbells[Int(transmitIndex)] = transmitDoorbell
  }
  if plan.hasControlQueue, let control {
    guard
      case .offset(let controlDoorbell) = setupPciQueue(
        UInt16(controlIndex), control, transport, read, write,
        vector: vector(controlIndex)),
      plan.establishedControl()
    else { return nil }
    doorbells[Int(controlIndex)] = controlDoorbell
  }
  return doorbells
}
