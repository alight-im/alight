// Ethernet network-interface data path over an associated Wi-Fi station.
//
// The MLME owns joining and keys. Once it reports connection this file's
// data path owns the 802.3/802.11 boundary: Ethernet frames from Tarwin's
// network ring are copied out of client memory, validated, encapsulated in
// the data-frame SNAP form and handed to the radio as complete MAC frames;
// decrypted data indications are translated back and copied only into
// receive buffers the network stack posted. The radio remains owner of FCS,
// airtime access, retransmission, duplicate detection and encryption. No
// client frame bytes are trusted in place.

import NetworkInterface
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import TarwinNetWire

/// The pinned memory a Wi-Fi interface's network-ring records name.
public protocol WiFiNetworkFrameMemory {
  func read(_ address: UInt64, count: Int) -> [UInt8]?
  func write(_ address: UInt64, _ bytes: ArraySlice<UInt8>) -> Bool
}

/// Counts of the interface data path. Transmit completion means the frame
/// has been copied into a complete radio transmission and the client memory
/// may be reused; it is not a claim that the access point acknowledged it.
public struct WiFiNetworkStatistics: Equatable, Sendable {
  public var framesSent: UInt64 = 0
  public var bytesSent: UInt64 = 0
  public var framesReceived: UInt64 = 0
  public var bytesReceived: UInt64 = 0
  public var transmitErrors: UInt64 = 0
  public var receiveErrors: UInt64 = 0
  public var recordsRefused: UInt64 = 0
  public var receiveDropped: UInt64 = 0
  public init() {}
}

/// The 802.11 LLC/SNAP translation of Ethernet frames. Every Ethernet frame
/// carried by a data frame is demultiplexed by AA-AA-03-00-00-00 followed
/// by its two-byte EtherType. EAPOL is the same encapsulation with type
/// 0x888e, but belongs to the MLME rather than the network stack.
public enum WiFiEthernetTranslation {
  public static let snapPrefix: [UInt8] = [0xaa, 0xaa, 0x03, 0x00, 0x00, 0x00]
  public static let eapolType: UInt16 = 0x888e

  /// True when a decoded data-frame body carries EAPOL.
  public static func isEAPOL(body: [UInt8]) -> Bool {
    body.count >= snapPrefix.count + 2 && Array(body.prefix(snapPrefix.count)) == snapPrefix
      && (UInt16(body[snapPrefix.count]) << 8 | UInt16(body[snapPrefix.count + 1])) == eapolType
  }

  /// The data-frame body of one Ethernet frame.
  public static func body(ethernet frame: [UInt8]) -> (type: UInt16, body: [UInt8])? {
    guard frame.count >= 14 else { return nil }
    let type = UInt16(frame[12]) << 8 | UInt16(frame[13])
    var body = snapPrefix
    body.reserveCapacity(8 + frame.count - 14)
    body.append(contentsOf: frame[12...13])
    body.append(contentsOf: frame[14...])
    return (type, body)
  }

  /// The Ethernet frame of one decrypted data-frame body, given exact
  /// address evidence. `destination` is address one and `source` address
  /// three of the FromDS frame. Nil means the body is not SNAP evidence.
  public static func ethernetFrame(
    destination: [UInt8], source: [UInt8], body: [UInt8]
  ) -> (frame: [UInt8], type: UInt16)? {
    guard destination.count == 6, source.count == 6,
      body.count >= snapPrefix.count + 2,
      Array(body.prefix(snapPrefix.count)) == snapPrefix
    else { return nil }
    let type = UInt16(body[snapPrefix.count]) << 8 | UInt16(body[snapPrefix.count + 1])
    var frame = destination + source
    frame.reserveCapacity(body.count - snapPrefix.count + 12)
    frame.append(contentsOf: body[snapPrefix.count...snapPrefix.count + 1])
    frame.append(contentsOf: body[(snapPrefix.count + 2)...])
    return (frame, type)
  }
}

/// One connected station's ring data path. This object is the serialized
/// inner loop of `WiFiNetworkInterface`: use the interface wrapper whenever
/// radio indications, ring wakeups and network-stack endpoint calls can come
/// from different tasks.
public final class WiFiNetworkDataPath {
  public enum Phase: Equatable, Sendable {
    case connected, disconnected, removed, failed
  }

  private struct Held {
    var bytes: [UInt8]
  }

  public private(set) var phase = Phase.disconnected
  public private(set) var statistics = WiFiNetworkStatistics()
  public private(set) var link = NetworkLink(connected: false)
  public private(set) var filter = NetworkReceiveFilter(promiscuous: false, multicast: nil)

  private var hardware: any WiFiHardware
  private var requests: RingEndpoint
  private var completions: RingEndpoint
  private let memory: any WiFiNetworkFrameMemory
  private let station: [UInt8]
  private let stationAddress: NetworkHardwareAddress
  private let bssid: [UInt8]
  private let epoch: UInt64
  private let maximumFrameBytes: Int
  private let frameBacklog: Int
  private let sharedSequenceNumbers: WiFiSequenceNumbers?
  private var sequence: UInt16 = 0
  private var posts: [NetFrame] = []
  private var postHead = 0
  private var held: [Held] = []
  private var heldHead = 0
  private var done: [NetFrameDone] = []
  private var doneHead = 0
  /// Whether the association negotiated WMM and therefore uses the QoS
  /// data frame form for ordinary traffic. This changes only on the exact
  /// connection edge; teardown returns the path to non-QoS evidence.
  private var usesQoS = false
  /// Whether the station is in access-point-visible power-save mode. The
  /// Power Management bit of every subsequently emitted frame must repeat
  /// this state; leaving it only on the transition frame would let later
  /// traffic contradict the mode the access point was told.
  private var powerSaveActive = false

  /// The fixed interface description of this path: one queue, no offload
  /// bits and exact link reporting. The MTU is the Ethernet payload size.
  public let description: NetworkInterfaceDescription

  /// Creates the data path over the fresh A.4 ring pair `frames`.
  /// `maximumFrameBytes` includes the fourteen-byte Ethernet header and is
  /// normally 1,514 for an untagged 1,500-byte MTU interface. The upper
  /// bound is 2,310 bytes because one plaintext MSDU is at most 2,304
  /// bytes: eight bytes of SNAP demultiplexing and at most 2,296 bytes of
  /// Ethernet payload before the header. `sequenceNumbers` must be the same
  /// object the MLME uses in a real station composition; the nil default is
  /// a private counter for data-path-only tests.
  public init?(
    station: [UInt8], bssid: [UInt8], hardware: any WiFiHardware,
    frames: UnsafeBufferPointer<Atomic<UInt32>>, memory: any WiFiNetworkFrameMemory,
    epoch: UInt64, maximumFrameBytes: Int = 1514, frameBacklog: Int = 256,
    sequenceNumbers: WiFiSequenceNumbers? = nil
  ) {
    guard station.count == 6, bssid.count == 6, epoch != 0,
      maximumFrameBytes >= 1294, maximumFrameBytes <= 2310,
      frameBacklog > 0,
      let stationAddress = NetworkHardwareAddress(bytes: station), stationAddress.isStation,
      let requests = RingEndpoint(fresh: frames, completion: false, producer: false),
      let completions = RingEndpoint(fresh: frames, completion: true, producer: true)
    else { return nil }
    self.station = station
    self.stationAddress = stationAddress
    self.bssid = bssid
    self.hardware = hardware
    self.requests = requests
    self.completions = completions
    self.memory = memory
    self.epoch = epoch
    self.maximumFrameBytes = maximumFrameBytes
    self.frameBacklog = frameBacklog
    sharedSequenceNumbers = sequenceNumbers
    guard
      let description = NetworkInterfaceDescription(
        hardwareAddress: stationAddress, minimumTransmissionUnit: min(68, maximumFrameBytes - 14),
        maximumTransmissionUnit: maximumFrameBytes - 14, queues: 1, offloads: [],
        reportsLink: true, wakeOnPattern: false)
    else { return nil }
    self.description = description
  }

  /// Marks the association connected. No frames are admitted before this
  /// exact edge, however early they arrive on the ring or radio. `usesQoS`
  /// is the MLME's exact association evidence and selects the emitted data
  /// frame form; it is never inferred from traffic.
  @discardableResult
  public func connected(usesQoS: Bool = false) -> Bool {
    guard phase == .disconnected else { return false }
    phase = .connected
    self.usesQoS = usesQoS
    powerSaveActive = false
    link.connected = true
    return true
  }

  /// Marks the association down. Posted receive buffers remain valid ring
  /// ownership, while radio input is refused until a later connection.
  @discardableResult
  public func disconnected() -> Bool {
    guard phase == .connected else { return false }
    phase = .disconnected
    usesQoS = false
    powerSaveActive = false
    link.connected = false
    held.removeAll(keepingCapacity: true)
    heldHead = 0
    return true
  }

  /// Ends the interface. Completions already published remain exact; later
  /// endpoint use fails closed as removal.
  public func remove() {
    phase = .removed
    link.connected = false
    held.removeAll(keepingCapacity: true)
    heldHead = 0
  }

  /// Applies the MLME's power-management edge to subsequent data frames.
  /// This does not block transmission: a dozing station may transmit, but
  /// each emitted frame must carry the same Power Management state until
  /// the transition that wakes the station completes.
  public func setPowerSave(_ active: Bool) {
    powerSaveActive = active
  }

  /// Installs the network stack's receive filter. Group membership is
  /// enforced exactly in software because the hardware contract has no
  /// multicast-filter operation yet. Following the family contract, nil
  /// group evidence means every group address and an empty list means no
  /// group address beyond broadcast.
  public func setReceiveFilter(_ filter: NetworkReceiveFilter) -> Result<Void, DriverError> {
    if case .failure(let error) = filter.validate() { return .failure(error) }
    guard phase != .removed else { return .failure(.deviceRemoved) }
    guard phase != .failed else { return .failure(.deviceNotResponding) }
    self.filter = filter
    return .success(())
  }

  /// One decrypted data indication from the radio. Returns whether the
  /// completion ring was written while the stack was idle and therefore
  /// needs its signal. Management and EAPOL frames return false here; they
  /// belong to the MLME and are not network payload.
  public func received(frame bytes: [UInt8]) -> Bool {
    var notify = false
    receiveRadioFrame(bytes, notifyStack: &notify)
    publish(notifyStack: &notify)
    return notify
  }

  /// Services records the network stack published while this endpoint was
  /// idle. Returns whether the stack now needs the completion-ring signal.
  @discardableResult
  public func service() -> Bool {
    var notify = false
    pump(notifyStack: &notify)
    return notify
  }

  // MARK: Ring mechanics

  private func publish(notifyStack: inout Bool) {
    while doneHead < done.count {
      switch completions.push(done[doneHead].record()) {
      case .transferred(let notify):
        doneHead += 1
        notifyStack = notifyStack || notify
      case .wait:
        return
      default:
        done.removeAll(keepingCapacity: true)
        doneHead = 0
        phase = .failed
        return
      }
    }
    done.removeAll(keepingCapacity: true)
    doneHead = 0
  }

  private func pump(notifyStack: inout Bool) {
    publish(notifyStack: &notifyStack)
    var record = RingRecord()
    // The posts bound is ring-evidence memory discipline: posted receive
    // buffers accumulate only here, so their count is what must be
    // bounded. The held queue is deliberately not part of this gate —
    // it fills only from radio input, and consuming posted buffers is
    // exactly what drains it, so gating consumption on held space would
    // deadlock a full backlog against the very records that empty it.
    while phase != .failed, phase != .removed, doneHead == done.count,
      posts.count - postHead < frameBacklog
    {
      let step = requests.pop(into: &record)
      guard case .transferred = step else {
        if step != .wait { phase = .failed }
        break
      }
      guard let frame = NetFrame(record: record), frame.epoch == epoch, frame.queue == 0,
        frame.offloads == 0, frame.vlanTag == 0
      else {
        statistics.recordsRefused += 1
        continue
      }
      switch frame.direction {
      case .receive:
        guard Int(frame.bytes) == maximumFrameBytes, frame.scatterVectors == 0 else {
          statistics.recordsRefused += 1
          continue
        }
        posts.append(frame)
      case .transmit:
        guard Int(frame.bytes) >= 14, Int(frame.bytes) <= maximumFrameBytes else {
          statistics.recordsRefused += 1
          continue
        }
        guard let bytes = gather(frame) else {
          statistics.recordsRefused += 1
          continue
        }
        transmit(bytes, frame: frame)
      }
    }
    deliver()
    publish(notifyStack: &notifyStack)
  }

  private func gather(_ frame: NetFrame) -> [UInt8]? {
    guard frame.scatterVectors != 0 else {
      return memory.read(frame.iova, count: Int(frame.bytes))
    }
    guard frame.iova == 0, frame.scatterVectors <= frame.bytes else { return nil }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(Int(frame.bytes))
    for index in 0..<UInt64(frame.scatterVectors) {
      guard let vector = memory.read(frame.scatterList + index * 16, count: 16)
      else { return nil }
      var address: UInt64 = 0
      for byte in 0..<8 { address |= UInt64(vector[byte]) << UInt64(8 * byte) }
      let count =
        Int(vector[8]) | Int(vector[9]) << 8 | Int(vector[10]) << 16 | Int(vector[11]) << 24
      guard vector[12...].allSatisfy({ $0 == 0 }), count > 0,
        count <= Int(frame.bytes) - bytes.count,
        let part = memory.read(address, count: count)
      else { return nil }
      bytes.append(contentsOf: part)
    }
    return bytes.count == Int(frame.bytes) ? bytes : nil
  }

  private func finishTransmit(_ frame: NetFrame, sent: Bool) {
    if sent {
      statistics.framesSent += 1
      statistics.bytesSent += UInt64(frame.bytes)
    } else {
      statistics.transmitErrors += 1
    }
    if let completion = NetFrameDone(
      direction: .transmit, queue: frame.queue, id: frame.id, epoch: frame.epoch,
      bytes: frame.bytes)
    {
      done.append(completion)
    }
  }

  private func nextSequence() -> UInt16 {
    if let sharedSequenceNumbers { return sharedSequenceNumbers.next() }
    sequence = (sequence + 1) & 4095
    return sequence
  }

  private func transmit(_ ethernet: [UInt8], frame: NetFrame) {
    guard phase == .connected else {
      finishTransmit(frame, sent: false)
      return
    }
    // The interface's source address is not negotiable. A network-stack bug
    // or malformed client-shaped memory cannot make the radio spoof it.
    guard Array(ethernet[6..<12]) == station,
      let translated = WiFiEthernetTranslation.body(ethernet: ethernet),
      translated.type != WiFiEthernetTranslation.eapolType
    else {
      finishTransmit(frame, sent: false)
      return
    }
    let sequence = nextSequence()
    // In the ToDS three-address form address one is the receiver/BSSID,
    // address two the station transmitter and address three the Ethernet
    // destination carried in the codec's positional `bssid` field.
    guard
      let radioFrame = WiFiFrames.encode(
        kind: usesQoS ? .qosData : .data,
        receiver: bssid, transmitter: station, bssid: Array(ethernet[0..<6]),
        sequence: sequence, toDS: true, powerManagement: powerSaveActive,
        protected: true, body: translated.body)
    else {
      finishTransmit(frame, sent: false)
      return
    }
    do {
      try hardware.transmit(radioFrame)
      finishTransmit(frame, sent: true)
    } catch {
      finishTransmit(frame, sent: false)
    }
  }

  // MARK: Radio input

  private func receiveRadioFrame(_ bytes: [UInt8], notifyStack: inout Bool) {
    guard phase == .connected else { return }
    let decoded: WiFiFrames.Frame
    do { decoded = try WiFiFrames.decode(bytes) } catch { return }
    guard [.data, .qosData].contains(decoded.kind), decoded.fromDS, !decoded.toDS,
      decoded.protectedFrame,
      decoded.fragment == 0, !decoded.moreFragments,
      decoded.transmitter == bssid,
      !WiFiEthernetTranslation.isEAPOL(body: decoded.body),
      passesFilter(decoded.receiver)
    else { return }
    // The Protected Frame bit is admission evidence, not decoration: after
    // key installation ordinary unprotected input is a forgery attempt and
    // never becomes Ethernet payload. The radio has already decrypted and
    // authenticated protected input before delivering it.
    // In FromDS form address one is the Ethernet destination, address two
    // the BSSID (checked above) and address three the Ethernet source. The
    // codec keeps positional names, so its `bssid` field is that source.
    guard
      let translated = WiFiEthernetTranslation.ethernetFrame(
        destination: decoded.receiver, source: decoded.bssid, body: decoded.body)
    else {
      statistics.receiveErrors += 1
      return
    }
    guard translated.frame.count >= 14, translated.frame.count <= maximumFrameBytes else {
      statistics.receiveErrors += 1
      return
    }
    if postHead < posts.count {
      held.append(Held(bytes: translated.frame))
      deliver()
    } else {
      if held.count - heldHead < frameBacklog {
        held.append(Held(bytes: translated.frame))
      } else {
        statistics.receiveDropped += 1
      }
    }
  }

  private func passesFilter(_ destination: [UInt8]) -> Bool {
    guard let destination = NetworkHardwareAddress(bytes: destination) else { return false }
    return filter.accepts(destination: destination, station: stationAddress)
  }

  private func deliver() {
    while heldHead < held.count, postHead < posts.count {
      let post = posts[postHead]
      postHead += 1
      let frame = held[heldHead].bytes
      guard memory.write(post.iova, frame[...]),
        let completion = NetFrameDone(
          direction: .receive, queue: post.queue, id: post.id, epoch: post.epoch,
          bytes: UInt32(frame.count))
      else {
        // A buffer outside the interface grant is malformed ring evidence;
        // the frame remains oldest and may use the next posted buffer.
        statistics.recordsRefused += 1
        continue
      }
      heldHead += 1
      statistics.framesReceived += 1
      statistics.bytesReceived += UInt64(frame.count)
      done.append(completion)
    }
    if heldHead == held.count {
      held.removeAll(keepingCapacity: true)
      heldHead = 0
    }
    if postHead == posts.count {
      posts.removeAll(keepingCapacity: true)
      postHead = 0
    }
  }
}

/// The thread-safe `NetworkInterface` endpoint registered for one Wi-Fi
/// station. It serializes the inner data path so radio indications, ring
/// wakeups and network-stack endpoint calls cannot interleave, while every
/// externally visible result remains that of the serialized loop.
public final class WiFiNetworkInterface: NetworkInterfaceEndpoint, @unchecked Sendable {
  private struct Box: @unchecked Sendable {
    var path: WiFiNetworkDataPath
  }

  private let box: Mutex<Box>
  public let description: NetworkInterfaceDescription

  public init?(
    station: [UInt8], bssid: [UInt8], hardware: any WiFiHardware,
    frames: UnsafeBufferPointer<Atomic<UInt32>>, memory: any WiFiNetworkFrameMemory,
    epoch: UInt64, maximumFrameBytes: Int = 1514, frameBacklog: Int = 256,
    sequenceNumbers: WiFiSequenceNumbers? = nil
  ) {
    guard
      let path = WiFiNetworkDataPath(
        station: station, bssid: bssid, hardware: hardware, frames: frames, memory: memory,
        epoch: epoch, maximumFrameBytes: maximumFrameBytes, frameBacklog: frameBacklog,
        sequenceNumbers: sequenceNumbers)
    else { return nil }
    description = path.description
    box = Mutex(Box(path: path))
  }

  /// The inner path's exact statistics snapshot, including drop evidence
  /// the family counter shape has no narrower field for.
  public var statistics: WiFiNetworkStatistics { box.withLock { $0.path.statistics } }

  /// Raises link on the exact association edge, carrying the MLME's exact
  /// QoS frame-form evidence; true only when this call changed link state
  /// and the stack therefore needs an interface-change notification.
  @discardableResult public func connected(usesQoS: Bool = false) -> Bool {
    box.withLock { $0.path.connected(usesQoS: usesQoS) }
  }

  /// Lowers link on teardown or failure; true only when this call changed
  /// link state and the stack therefore needs an interface-change
  /// notification.
  @discardableResult public func disconnected() -> Bool {
    box.withLock { $0.path.disconnected() }
  }
  public func remove() { box.withLock { $0.path.remove() } }

  /// Applies the MLME's power-management edge to subsequently emitted
  /// data frames; see `WiFiNetworkDataPath.setPowerSave(_:)`.
  public func setPowerSave(_ active: Bool) {
    box.withLock { $0.path.setPowerSave(active) }
  }

  /// Radio input; see `WiFiNetworkDataPath.received(frame:)`.
  public func received(frame bytes: [UInt8]) -> Bool {
    box.withLock { $0.path.received(frame: bytes) }
  }

  /// One serialized ring service turn; see `WiFiNetworkDataPath.service()`.
  @discardableResult public func service() -> Bool {
    box.withLock { $0.path.service() }
  }

  public func link() -> Result<NetworkLink, DriverError> {
    box.withLock { box in
      switch box.path.phase {
      case .connected, .disconnected: return .success(box.path.link)
      case .removed: return .failure(.deviceRemoved)
      case .failed: return .failure(.deviceNotResponding)
      }
    }
  }

  public func counters() -> Result<NetworkInterfaceCounters, DriverError> {
    box.withLock { box in
      switch box.path.phase {
      case .removed: return .failure(.deviceRemoved)
      case .failed: return .failure(.deviceNotResponding)
      case .connected, .disconnected:
        var counters = NetworkInterfaceCounters()
        counters.framesSent = box.path.statistics.framesSent
        counters.bytesSent = box.path.statistics.bytesSent
        counters.framesReceived = box.path.statistics.framesReceived
        counters.bytesReceived = box.path.statistics.bytesReceived
        counters.transmitErrors = box.path.statistics.transmitErrors
        counters.receiveErrors = box.path.statistics.receiveErrors
        return .success(counters)
      }
    }
  }

  public func setReceiveFilter(_ filter: NetworkReceiveFilter) -> Result<Void, DriverError> {
    box.withLock { $0.path.setReceiveFilter(filter) }
  }

  public func framesWaiting(queue: Int) -> Result<Void, DriverError> {
    guard NetworkInterfaceFamily.validQueue(queue, in: description) else {
      return .failure(.invalidRequest("the interface has one queue"))
    }
    return box.withLock { box in
      switch box.path.phase {
      case .removed: return .failure(.deviceRemoved)
      case .failed: return .failure(.deviceNotResponding)
      case .connected, .disconnected:
        _ = box.path.service()
        return .success(())
      }
    }
  }
}
