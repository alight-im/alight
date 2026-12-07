import TarwinNetWire
import VirtioGuest

/// One queue pair's receive and transmit restart owners inside a multi-queue
/// network service. A class box is only storage indirection: the enclosing
/// multi-queue value is move-only, so the per-pair owners still have exactly
/// one owner.
private final class VirtioNetPairLane {
  var receive: VirtioNetRestartQueue
  var transmit: VirtioNetRestartQueue
  var receiveEstablished = false
  var transmitEstablished = false

  init?(receiveCount: Int, transmitCount: Int, epoch: UInt64) {
    guard let receive = VirtioNetRestartQueue(count: receiveCount, direction: .receive, epoch: epoch),
      let transmit = VirtioNetRestartQueue(count: transmitCount, direction: .transmit, epoch: epoch)
    else { return nil }
    self.receive = receive
    self.transmit = transmit
  }
}

/// The virtio-net service's multi-queue composition: the mapping of Tarwin's
/// per-hardware-queue ring pairs (Tarwin.md §21.4) onto the established
/// virtqueue pairs of `NetMultiQueue`, and the application of an acknowledged
/// configurable-RSS steering configuration to those rings.
///
/// A frame's kernel ring record names its hardware queue; that number is the
/// zero-based pair here, and its direction chooses the pair's receive or
/// transmit owner. A pair outside the chosen set never carries work because
/// the composition built no such queue. Receive postings are admitted once
/// the pair's receive virtqueue is established: before steering activation
/// the device steers every flow to pair zero, so buffers posted on later
/// pairs simply wait there, exactly as the ring pair behind them expects.
/// Transmit admission additionally follows the steering in force — one pair
/// at negotiation, the placed command's count from its placement, the
/// acknowledged count after completion — intersected with the transmit limit
/// of the last acknowledged RSS configuration, because §5.1.6.5.6.2's
/// `max_tx_vq` is a ceiling the driver may not transmit beyond once the
/// device has applied it.
///
/// One control command is outstanding at a time across both command kinds:
/// the queue is one device endpoint, and interleaving a pairs activation
/// with an RSS reconfiguration would make the ordering evidence of either
/// completion ambiguous. Malformed evidence in any lane or any control
/// completion closes the whole device composition: the pairs share one
/// device epoch and one reset boundary.
public struct VirtioNetMultiQueue: ~Copyable {
  public private(set) var plan: NetMultiQueue
  private var lanes: [VirtioNetPairLane]
  private var epoch: UInt64
  /// Malformed device or ring evidence in any queue closes the whole device
  /// composition.
  public private(set) var broken = false
  /// The acknowledged RSS transmit ceiling, nil before any acknowledged RSS
  /// configuration. The ceiling applies only from the acknowledgement:
  /// unlike the pairs command, §5.1.6.5.6.2 keys nothing on placement.
  private var rssTransmitLimit: UInt32?
  private var rssOutstanding = false
  /// The receive-filtering lane of the same control queue: which mode
  /// commands and MAC tables the device has acknowledged, what target
  /// program is in flight and the one outstanding filtering command.
  /// Filtering commands share the one-outstanding-command serialization of
  /// the control queue with activation and RSS.
  public private(set) var rxFilter = NetRxFilterSteering()
  /// Whether VIRTIO_NET_F_CTRL_RX was negotiated. Without it the driver
  /// MUST NOT issue filtering commands; exact family filtering is then
  /// software-only and programming targets are accepted as no-ops.
  public let receiveFilteringNegotiated: Bool

  /// Build the per-pair owners. `queueSizes` is one `(receive, transmit)`
  /// virtqueue size per chosen pair in pair order; the sizes may differ
  /// because virtio exposes queue size per virtqueue. `epoch` is the driver
  /// epoch every lane binds its submissions and completions to. Nothing is
  /// established by construction: transport establishment still has to be
  /// recorded through `establishedReceive(pair:)`, `establishedTransmit(pair:)`
  /// and `establishedControl()`.
  public init?(
    maximum: UInt32, chosen: UInt32, controlQueue: Bool,
    queueSizes: [(receive: Int, transmit: Int)], epoch: UInt64,
    receiveFiltering: Bool = false
  ) {
    guard let plan = NetMultiQueue(maximum: maximum, chosen: chosen, controlQueue: controlQueue),
      queueSizes.count == Int(chosen), epoch != 0,
      !receiveFiltering || controlQueue
    else { return nil }
    var lanes: [VirtioNetPairLane] = []
    lanes.reserveCapacity(queueSizes.count)
    for size in queueSizes {
      guard let lane = VirtioNetPairLane(
        receiveCount: size.receive, transmitCount: size.transmit, epoch: epoch)
      else { return nil }
      lanes.append(lane)
    }
    self.plan = plan
    self.lanes = lanes
    self.epoch = epoch
    receiveFilteringNegotiated = receiveFiltering
  }

  /// Build equal-sized queues, the common virtio-net composition.
  public init?(
    maximum: UInt32, chosen: UInt32, controlQueue: Bool, queueSize: Int, epoch: UInt64,
    receiveFiltering: Bool = false
  ) {
    guard NetMultiQueue(maximum: maximum, chosen: chosen, controlQueue: controlQueue) != nil
    else { return nil }
    self.init(
      maximum: maximum, chosen: chosen, controlQueue: controlQueue,
      queueSizes: [(receive: Int, transmit: Int)](
        repeating: (queueSize, queueSize), count: Int(chosen)), epoch: epoch,
      receiveFiltering: receiveFiltering)
  }

  private func lane(_ pair: UInt32) -> VirtioNetPairLane? {
    pair < UInt32(lanes.count) ? lanes[Int(pair)] : nil
  }

  /// Record one pair's receive virtqueue configured in the transport. False
  /// for a pair outside the chosen set or a broken composition. See
  /// `NetMultiQueue.establishedReceive`.
  @discardableResult
  public mutating func establishedReceive(pair: UInt32) -> Bool {
    guard !broken, let lane = lane(pair), plan.establishedReceive(pair: pair) else { return false }
    lane.receiveEstablished = true
    return true
  }

  /// Record one pair's transmit virtqueue configured in the transport.
  @discardableResult
  public mutating func establishedTransmit(pair: UInt32) -> Bool {
    guard !broken, let lane = lane(pair), plan.establishedTransmit(pair: pair) else { return false }
    lane.transmitEstablished = true
    return true
  }

  /// Record the control virtqueue configured in the transport.
  @discardableResult
  public mutating func establishedControl() -> Bool {
    !broken && plan.establishedControl()
  }

  /// The pair count to command when activation may proceed, or nil. While an
  /// RSS command is outstanding no activation is issued: the control queue
  /// carries one outstanding command at a time in this composition.
  public mutating func activation() -> UInt32? {
    guard !broken, !rssOutstanding, rxFilter.outstanding == nil else { return nil }
    return plan.activation()
  }

  /// Record the activation command placed in the control queue's available
  /// ring. From here the transmit-queue limit follows the command, exactly
  /// as §5.1.6.5.6.1 keys it.
  @discardableResult
  public mutating func placedActivation() -> Bool {
    guard !broken, !rssOutstanding, rxFilter.outstanding == nil else { return false }
    return plan.placedActivation()
  }

  /// Apply one validated completion of the activation command. Malformed
  /// completion evidence breaks the whole device composition.
  @discardableResult
  public mutating func completeActivation(_ ack: NetControlAck) -> Bool {
    guard !broken else { return false }
    let completed = plan.completeActivation(ack)
    if plan.broken { broken = true }
    return completed && !broken
  }

  /// Whether zero-based pair `pair`'s transmit queue may carry a packet now:
  /// the steering in force intersected with the acknowledged RSS transmit
  /// ceiling. A pair outside the chosen set is never open, whatever either
  /// says — the composition built no such queue.
  public func transmitOpen(_ pair: UInt32) -> Bool {
    guard !broken, plan.transmitQueueOpen(pair) else { return false }
    if let limit = rssTransmitLimit, pair >= limit { return false }
    return true
  }

  /// The exact command-specific bytes of one VIRTIO_NET_CTRL_MQ_RSS_CONFIG
  /// command the composition may publish, or nil when it may not. The
  /// enabled receive-queue evidence the validation needs is this
  /// composition's own: every indirection and unclassified queue must be one
  /// the composition established a ring for, so the command is refused until
  /// every chosen pair's receive virtqueue is established — a partial answer
  /// would steer flows onto queues nobody posted. One control command is
  /// outstanding at a time across both kinds.
  public func rssCommandBytes(
    _ configuration: NetRssConfiguration, capabilities: NetRssCapabilities
  ) -> [UInt8]? {
    guard !broken, !rssOutstanding, plan.requestedPairs == nil,
      rxFilter.outstanding == nil,
      lanes.allSatisfy({ $0.receiveEstablished })
    else { return nil }
    return netRssCommandBytes(
      configuration, capabilities: capabilities,
      receiveQueues: plan.chosen, maxPairs: plan.maximum)
  }

  /// Record the RSS command placed in the control queue's available ring.
  /// The transmit ceiling applies only once the device acknowledges, never
  /// from placement. `configuration` must be exactly the one whose bytes
  /// `rssCommandBytes` admitted: a placement the composition never admitted
  /// cannot be recorded.
  @discardableResult
  public mutating func placedRss(
    _ configuration: NetRssConfiguration, capabilities: NetRssCapabilities
  ) -> Bool {
    guard !broken, !rssOutstanding, rxFilter.outstanding == nil,
      rssCommandBytes(configuration, capabilities: capabilities) != nil
    else { return false }
    rssOutstanding = true
    return true
  }

  /// Apply one validated completion of the outstanding RSS command. An
  /// accepted configuration becomes the steering applied to the rings: its
  /// `maxTransmitQueues` caps transmit admission from the acknowledgement
  /// onward, because the device now drops what it steers beyond that count.
  /// A refusal changes nothing. Malformed completion evidence breaks the
  /// whole device composition closed.
  @discardableResult
  public mutating func completeRss(
    _ configuration: NetRssConfiguration, _ ack: NetControlAck
  ) -> Bool {
    guard !broken, rssOutstanding else { return false }
    rssOutstanding = false
    switch ack {
    case .ok:
      rssTransmitLimit = configuration.maxTransmitQueues
    case .refused:
      break
    case .invalid:
      broken = true
      return false
    }
    return true
  }

  /// Whether an RSS command is outstanding on the control queue.
  public var rssCommandOutstanding: Bool { rssOutstanding }

  /// Whether a receive-filtering command is outstanding on the control
  /// queue.
  public var rxFilterCommandOutstanding: Bool { rxFilter.outstanding != nil }

  /// Begin programming the device towards one filtering target. True means
  /// the program was accepted; when CTRL_RX was never negotiated the target
  /// is accepted as a no-op because exact admission is software-only and
  /// there is simply nothing to program. False means the composition is
  /// broken or the target is not wire-valid.
  @discardableResult
  public mutating func programReceiveFilter(_ target: NetRxFilterState) -> Bool {
    guard !broken else { return false }
    guard receiveFilteringNegotiated else { return true }
    return rxFilter.program(target: target)
  }

  /// The filtering command to publish on the control queue next, or nil
  /// while any control command of any kind is outstanding. As with
  /// activation and RSS, the single owning caller publishes what it vended
  /// before asking for anything else: the vend is idempotent until
  /// `placedRxFilter` records it.
  public func pendingRxFilterCommand() -> NetRxFilterCommand? {
    guard !broken, receiveFilteringNegotiated, !rssOutstanding,
      plan.requestedPairs == nil
    else { return nil }
    return rxFilter.nextCommand()
  }

  /// Record the vended filtering command placed in the control queue's
  /// available ring. False when another control command kind became
  /// outstanding first: nothing may then be published for this lane.
  @discardableResult
  public mutating func placedRxFilter() -> Bool {
    guard !broken, !rssOutstanding, plan.requestedPairs == nil else { return false }
    return rxFilter.placed()
  }

  /// Apply one validated completion of the outstanding filtering command.
  /// An accepted command becomes part of the filtering in force; a refusal
  /// abandons the rest of the program with the divergence visible in the
  /// lane's `converged`. Malformed completion evidence breaks the whole
  /// device composition closed.
  @discardableResult
  public mutating func completeRxFilter(_ ack: NetControlAck) -> Bool {
    guard !broken else { return false }
    let completed = rxFilter.complete(ack)
    if rxFilter.broken { broken = true }
    return completed && !broken
  }

  /// Publish one validated frame or receive posting on the lane its ring
  /// record names. The record's queue word is the zero-based pair and its
  /// direction the lane inside it; a pair outside the chosen set, a lane
  /// whose virtqueue was never established, or a transmit queue the steering
  /// in force closes are all refused before anything is written. While the
  /// composition is broken nothing is admitted anywhere.
  @discardableResult
  public mutating func submit(
    _ frame: PendingNetFrame, maximumFrame: UInt32,
    writeHeader: (UInt64, [UInt8]) -> Void,
    descriptor: (Int, UInt64, UInt32, UInt16, UInt16) -> Void,
    putAvailable: (Int, UInt16) -> Void,
    releaseAvailable: (UInt16) -> Void
  ) -> Bool {
    let pair = frame.request.queue
    guard !broken, let lane = lane(pair) else { return false }
    let established =
      frame.request.direction == .receive ? lane.receiveEstablished : lane.transmitEstablished
    guard established else { return false }
    if frame.request.direction == .transmit {
      guard transmitOpen(pair) else { return false }
    }
    let result: Bool
    switch frame.request.direction {
    case .receive:
      result = lane.receive.submit(
        frame, maximumFrame: maximumFrame, writeHeader: writeHeader, descriptor: descriptor,
        putAvailable: putAvailable, releaseAvailable: releaseAvailable)
      if lane.receive.broken { broken = true }
    case .transmit:
      result = lane.transmit.submit(
        frame, maximumFrame: maximumFrame, writeHeader: writeHeader, descriptor: descriptor,
        putAvailable: putAvailable, releaseAvailable: releaseAvailable)
      if lane.transmit.broken { broken = true }
    }
    return result && !broken
  }

  /// Consume one used-ring entry of one pair's receive or transmit queue.
  /// Malformed evidence in that lane breaks the whole device composition,
  /// not just the lane.
  public mutating func poll(
    pair: UInt32, direction: NetDirection,
    acquire: () -> UInt16, head: (Int) -> UInt32, written: (Int) -> UInt32,
    readHeader: (UInt64) -> NetReceiveHeader?,
    readFrameByte: ((UInt64) -> UInt8?)? = nil
  ) -> NetFrameDone? {
    guard !broken, let lane = lane(pair) else { return nil }
    let completion: NetFrameDone?
    switch direction {
    case .receive:
      completion = lane.receive.poll(
        acquire: acquire, head: head, written: written, readHeader: readHeader,
        readFrameByte: readFrameByte)
      if lane.receive.broken {
        broken = true
        return nil
      }
    case .transmit:
      completion = lane.transmit.poll(
        acquire: acquire, head: head, written: written, readHeader: readHeader,
        readFrameByte: readFrameByte)
      if lane.transmit.broken {
        broken = true
        return nil
      }
    }
    return completion
  }

  /// Remove one exact completion after a service integration consumed the
  /// split ring itself. Unknown and stale cookies remain non-completions.
  public mutating func complete(
    pair: UInt32, direction: NetDirection, cookie: UInt64, written: UInt32,
    flags: UInt8 = 0, gso: UInt8 = 0,
    receiveFrameByteAt: ((Int) -> UInt8?)? = nil
  ) -> NetFrameDone? {
    guard !broken, let lane = lane(pair) else { return nil }
    switch direction {
    case .receive:
      return lane.receive.complete(
        cookie: cookie, written: written, flags: flags, gso: gso,
        receiveFrameByteAt: receiveFrameByteAt)
    case .transmit:
      return lane.transmit.complete(
        cookie: cookie, written: written, flags: flags, gso: gso,
        receiveFrameByteAt: receiveFrameByteAt)
    }
  }

  /// Live frames of one chosen pair's lane, nil for a pair outside the plan.
  public func liveCount(pair: UInt32, direction: NetDirection) -> Int? {
    guard let lane = lane(pair) else { return nil }
    switch direction {
    case .receive: return lane.receive.liveCount
    case .transmit: return lane.transmit.liveCount
    }
  }

  /// Stop admission on every lane before the kernel teardown begins. See
  /// `VirtioNetRestartQueue.stopForRestart`.
  public mutating func stopForRestart() {
    guard !broken else { return }
    for lane in lanes {
      lane.receive.stopForRestart()
      lane.transmit.stopForRestart()
    }
  }

  /// The exact still-live frames of one pair's lane in original publication
  /// order, for the network stack's pin/drain reconciliation. See
  /// `VirtioNetRestartQueue.restartInventory`.
  public func restartInventory(pair: UInt32, direction: NetDirection) -> [PendingNetFrame]? {
    guard let lane = lane(pair) else { return nil }
    switch direction {
    case .receive: return lane.receive.restartInventory()
    case .transmit: return lane.transmit.restartInventory()
    }
  }

  /// Mark one pair's lane reconciled. Every lane of every pair must be
  /// reconciled before `completeRestart(newEpoch:)`.
  @discardableResult
  public mutating func reconciledRestartInventory(pair: UInt32, direction: NetDirection) -> Bool {
    guard !broken, let lane = lane(pair) else { return false }
    switch direction {
    case .receive: return lane.receive.reconciledRestartInventory()
    case .transmit: return lane.transmit.reconciledRestartInventory()
    }
  }

  /// Install replacement rings on every lane under the strictly newer epoch
  /// after the kernel/network recovery path has drained the old domain and
  /// reconciled every inventoried pin. Nothing old is republished, matching
  /// the per-lane owner. The device was reset, so the composition's
  /// establishment and steering evidence resets with it: the plan returns to
  /// its negotiated shape — every queue unestablished, one pair in force, no
  /// RSS ceiling — and re-establishment is required before any submission.
  /// A lane that refuses its replacement breaks the whole composition rather
  /// than restarting half the pairs.
  @discardableResult
  public mutating func completeRestart(newEpoch: UInt64) -> Bool {
    guard !broken, newEpoch != 0, newEpoch > epoch else { return false }
    for lane in lanes {
      guard lane.receive.completeRestart(newEpoch: newEpoch),
        lane.transmit.completeRestart(newEpoch: newEpoch)
      else {
        broken = true
        return false
      }
      lane.receiveEstablished = false
      lane.transmitEstablished = false
    }
    guard let fresh = NetMultiQueue(
      maximum: plan.maximum, chosen: plan.chosen, controlQueue: plan.controlIndex != nil)
    else {
      broken = true
      return false
    }
    plan = fresh
    rssTransmitLimit = nil
    rssOutstanding = false
    rxFilter.reset()
    epoch = newEpoch
    return true
  }
}
