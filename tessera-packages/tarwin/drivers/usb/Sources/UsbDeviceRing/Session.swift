import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbHost

/// What a session may touch. A class driver bound to the device node has
/// the whole device; one bound to an interface node has that interface.
public enum UsbRingScope: Sendable {
  case device
  case interfaces(Set<UInt8>)
}

public enum UsbRingLimits {
  /// Most requests of one session on the bus at a time. Further requests
  /// stay in the ring until completions make room.
  public static let inFlight = 64
  /// Most sessions one host serves.
  public static let sessions = 0xffff
}

public struct UsbRingPump: Equatable, Sendable {
  /// The client asked to be woken and something was published for it.
  public var notifyClient = false
  /// The client broke the ring's rules or the ring is spent. The session
  /// has cancelled what it had queued and takes no more requests.
  public var failed = false
  public init() {}
}

/// The host side of one class driver's ring: reads its requests, checks
/// them against the session's authority and the transfer region, hands
/// them to the controller, and publishes the completions.
public final class UsbDeviceRingSession {
  /// The session's number at its host; the top sixteen bits of its tags.
  public let id: UInt16
  public let device: UsbDeviceInfo
  public let scope: UsbRingScope
  private let controller: XHCIController
  private let region: UsbTransferRegion
  private var requests: RingEndpoint
  private var completions: RingEndpoint

  private struct InFlight {
    let tag: UInt64
    let operation: UsbRingOperation
    let endpoint: UInt8
    let offset: UInt32
    let length: Int
    let isInput: Bool
    let table: UInt32
  }
  private var inFlight: [UInt64: InFlight] = [:]
  private var sequence: UInt64 = 0
  /// Completions the client has not made room for, oldest first from `head`.
  private var backlog: [UsbRingCompletion] = []
  private var head = 0
  public private(set) var failed = false

  /// Endpoints of every setting of the interfaces in scope.
  private let endpoints: Set<UInt8>

  init?(
    id: UInt16, controller: XHCIController, device: UsbDeviceInfo, scope: UsbRingScope,
    ring: UnsafeBufferPointer<Atomic<UInt32>>, region: UsbTransferRegion
  ) {
    guard !device.isHub,
      let requests = RingEndpoint(fresh: ring, completion: false, producer: false),
      let completions = RingEndpoint(fresh: ring, completion: true, producer: true)
    else { return nil }
    self.id = id
    self.controller = controller
    self.device = device
    self.scope = scope
    self.region = region
    self.requests = requests
    self.completions = completions
    var endpoints: Set<UInt8> = []
    for interface in device.configuration.interfaces {
      if case .interfaces(let owned) = scope, !owned.contains(interface.number) { continue }
      for endpoint in interface.endpoints { endpoints.insert(endpoint.address) }
    }
    self.endpoints = endpoints
  }

  /// Requests on the bus that have not completed.
  public var outstanding: Int { inFlight.count }

  // MARK: Requests

  /// Publishes waiting completions, then takes requests from the ring
  /// until it is empty, the session has its limit on the bus, or the
  /// client has left no room for a completion.
  public func pump() -> UsbRingPump {
    var result = UsbRingPump()
    guard !failed else {
      result.failed = true
      return result
    }
    flush(&result)
    var record = RingRecord()
    while !failed, head == backlog.count, inFlight.count < UsbRingLimits.inFlight {
      switch requests.pop(into: &record) {
      case .transferred: accept(record, &result)
      case .wait: return result
      case .invalidPeer, .wrongSide: fail(&result)
      default: fail(&result)
      }
    }
    return result
  }

  private func accept(_ record: borrowing RingRecord, _ result: inout UsbRingPump) {
    let code = UInt8(truncatingIfNeeded: record.words[0])
    let endpoint = UInt8(truncatingIfNeeded: record.words[0] >> 8)
    let tag = UInt64(record.words[1]) | UInt64(record.words[2]) << 32
    func refuse(_ why: UsbRingRefusal) {
      publish(
        UsbRingCompletion(
          status: .rejected, operation: code, endpoint: endpoint, tag: tag, detail: why.rawValue),
        &result)
    }
    guard let operation = UsbRingOperation(rawValue: code) else { return refuse(.malformed) }
    let offset = record.words[3]
    guard record.words[4] <= UInt32(UsbHostLimits.transferBytes) else { return refuse(.invalid) }
    let length = Int(record.words[4])

    let outcome: Result<Void, DriverError>
    var moved: UInt32 = 0
    var entry: InFlight?
    let key = UInt64(id) << 48 | sequence
    switch operation {
    case .control:
      let setup = UsbSetup(
        requestType: UInt8(truncatingIfNeeded: record.words[5]),
        request: UInt8(truncatingIfNeeded: record.words[5] >> 8),
        value: UInt16(truncatingIfNeeded: record.words[5] >> 16),
        index: UInt16(truncatingIfNeeded: record.words[6]))
      guard endpoint == 0, Int(record.words[6] >> 16) == length else { return refuse(.malformed) }
      guard permits(setup) else { return refuse(.notPermitted) }
      let isInput = setup.requestType & 0x80 != 0 && length > 0
      guard let data = data(isInput: isInput, offset: offset, length: length) else {
        return refuse(.outOfRegion)
      }
      outcome = controller.submitControl(slot: device.slot, setup, data, tag: key)
      entry = InFlight(
        tag: tag, operation: operation, endpoint: 0, offset: offset, length: length,
        isInput: isInput, table: 0)
    case .transfer:
      guard endpoints.contains(endpoint) else { return refuse(.notPermitted) }
      let isInput = endpoint & 0x80 != 0
      guard let data = data(isInput: isInput, offset: offset, length: length) else {
        return refuse(.outOfRegion)
      }
      guard record.words[7] <= 0xffff else { return refuse(.malformed) }
      outcome = controller.submit(
        slot: device.slot, endpoint: endpoint, data, stream: UInt16(record.words[7]), tag: key)
      entry = InFlight(
        tag: tag, operation: operation, endpoint: endpoint, offset: offset, length: length,
        isInput: isInput, table: 0)
    case .isochronous:
      guard endpoints.contains(endpoint) else { return refuse(.notPermitted) }
      let count = Int(record.words[7])
      let table = record.words[8]
      guard count >= 1, count <= UsbHostLimits.isochronousPackets else { return refuse(.invalid) }
      guard table & 3 == 0, region.contains(offset: table, count: 4 * count) else {
        return refuse(.outOfRegion)
      }
      var packets: [Int] = []
      packets.reserveCapacity(count)
      var total = 0
      for index in 0..<count {
        // Each length is read once; a later change by the client is not seen.
        let bytes = Int(region.word(at: table + UInt32(4 * index)) ?? 0)
        guard bytes <= 0xffff else { return refuse(.invalid) }
        packets.append(bytes)
        total += bytes
      }
      guard total == length else { return refuse(.malformed) }
      let isInput = endpoint & 0x80 != 0
      guard let data = data(isInput: isInput, offset: offset, length: length) else {
        return refuse(.outOfRegion)
      }
      outcome = controller.submitIsochronous(
        slot: device.slot, endpoint: endpoint, data, packetBytes: packets, tag: key)
      entry = InFlight(
        tag: tag, operation: operation, endpoint: endpoint, offset: offset, length: length,
        isInput: isInput, table: table)
    case .cancel:
      guard endpoint == 0 || endpoints.contains(endpoint) else { return refuse(.notPermitted) }
      // The default endpoint is shared with the USB core and with other
      // interfaces' sessions; only the device's own session may clear it.
      if endpoint == 0, case .interfaces = scope { return refuse(.notPermitted) }
      outcome = controller.cancel(slot: device.slot, endpoint: endpoint)
    case .clearHalt:
      guard endpoints.contains(endpoint) else { return refuse(.notPermitted) }
      outcome = controller.clearHalt(slot: device.slot, endpoint: endpoint)
    case .setInterface:
      if case .interfaces(let owned) = scope, !owned.contains(endpoint) {
        return refuse(.notPermitted)
      }
      guard record.words[7] <= 0xff else { return refuse(.malformed) }
      outcome = controller.setInterface(
        slot: device.slot, interface: endpoint, alternate: UInt8(record.words[7]))
    case .suspend, .resume:
      // Power is the whole device's; a session that holds some of its
      // interfaces cannot take it from the others.
      guard case .device = scope, endpoint == 0 else { return refuse(.notPermitted) }
      if operation == .suspend {
        let armed = controller.suspend(slot: device.slot, remoteWakeup: record.words[7] != 0)
        moved = (try? armed.get()) == true ? 1 : 0
        outcome = armed.map { _ in }
      } else {
        outcome = controller.resume(slot: device.slot)
      }
    case .enableStreams:
      guard endpoints.contains(endpoint) else { return refuse(.notPermitted) }
      guard record.words[7] >= 1 else { return refuse(.malformed) }
      let granted = controller.enableStreams(
        slot: device.slot, endpoint: endpoint,
        count: Int(min(record.words[7], UInt32(UsbHostLimits.streams))))
      if case .success(let count) = granted { moved = UInt32(count) }
      outcome = granted.map { _ in }
    case .disableStreams:
      guard endpoints.contains(endpoint) else { return refuse(.notPermitted) }
      outcome = controller.disableStreams(slot: device.slot, endpoint: endpoint)
    case .reset:
      guard endpoint == 0 else { return refuse(.malformed) }
      guard permitsReset else { return refuse(.notPermitted) }
      outcome = controller.requestReset(slot: device.slot)
    case .wokeUp: return refuse(.malformed)
    }

    switch outcome {
    case .success:
      if let entry {
        inFlight[key] = entry
        sequence = (sequence + 1) & 0xffff_ffff_ffff
      } else {
        publish(
          UsbRingCompletion(
            status: .completed, operation: code, endpoint: endpoint, tag: tag, transferred: moved),
          &result)
      }
    case .failure(let error):
      let status: UsbRingStatus
      var detail = UsbRingRefusal.none
      switch error {
      case .invalidRequest, .unsupported:
        status = .rejected
        detail = .invalid
      case .outOfMemory:
        status = .rejected
        detail = .busy
      case .deviceRemoved: status = .deviceRemoved
      default: status = .failed
      }
      publish(
        UsbRingCompletion(
          status: status, operation: code, endpoint: endpoint, tag: tag, detail: detail.rawValue),
        &result)
    }
  }

  private func data(isInput: Bool, offset: UInt32, length: Int) -> UsbTransferData? {
    if isInput {
      return region.contains(offset: offset, count: length) ? .input(length: length) : nil
    }
    return region.read(offset: offset, count: length).map { .output($0) }
  }

  /// Requests that would change what the controller believes about the
  /// device go through their own operations or not at all; an interface's
  /// session reaches only its interface and endpoints.
  private func permits(_ setup: UsbSetup) -> Bool {
    let standard = setup.requestType & 0x60 == 0
    let recipient = setup.requestType & 0x1f
    let target = UInt8(truncatingIfNeeded: setup.index)
    if standard {
      switch (recipient, setup.request) {
      case (0, 5), (0, 9): return false  // SET_ADDRESS, SET_CONFIGURATION
      case (1, 11): return false  // SET_INTERFACE: the set-interface operation
      case (2, 1) where setup.value == 0: return false  // ENDPOINT_HALT: the clear-halt operation
      default: break
      }
    }
    guard case .interfaces(let owned) = scope else { return true }
    switch recipient {
    case 0: return standard && setup.requestType & 0x80 != 0
    case 1: return owned.contains(target) || permitsPrinterDeviceID(setup, owned: owned)
    case 2: return endpoints.contains(target)
    default: return false
    }
  }

  /// The printer class's GET_DEVICE_ID (USB printer class 1.1, section
  /// 4.2.1) names its interface in the high byte of the index and the
  /// setting in the low byte, unlike every other interface request. It is
  /// the owner's when the high byte is an owned printer interface: a
  /// device with such an interface reads the request the printer class's
  /// way, and the request only reads the device ID. The low byte is then a
  /// setting, so it is not held against the interfaces the session lacks
  /// (a printer behind a scanner's interface 0 is the common case).
  private func permitsPrinterDeviceID(_ setup: UsbSetup, owned: Set<UInt8>) -> Bool {
    guard setup.requestType == 0xa1, setup.request == 0 else { return false }
    let interface = UInt8(truncatingIfNeeded: setup.index >> 8)
    return owned.contains(interface)
      && device.configuration.interfaces.contains {
        $0.number == interface && $0.interfaceClass == 7
      }
  }

  /// A reset takes the device from every session on it, so it is the
  /// device's own session's to ask for. The one interface that may is a
  /// device firmware upgrade interface (application specific class,
  /// subclass 1): USB DFU 1.1 sections 5.1 and 7 have the host reset the
  /// device after DFU_DETACH and after manifestation, and such a device
  /// has announced that it leaves its other functions when asked.
  private var permitsReset: Bool {
    guard case .interfaces(let owned) = scope else { return true }
    return device.configuration.interfaces.contains {
      owned.contains($0.number) && $0.interfaceClass == 0xfe && $0.interfaceSubclass == 1
    }
  }

  // MARK: Completions

  /// Takes a completion the controller's `service()` returned. Returns
  /// false when it belongs to someone else.
  @discardableResult
  func completed(_ completion: UsbCompletion, _ result: inout UsbRingPump) -> Bool {
    guard let entry = inFlight.removeValue(forKey: completion.tag) else { return false }
    guard !failed else { return true }
    if entry.isInput, !completion.data.isEmpty {
      // The controller never returns more than was asked for, and the
      // range was inside the region when the request was accepted.
      region.write(offset: entry.offset, Array(completion.data.prefix(entry.length)))
    }
    for (index, packet) in completion.packets.enumerated() {
      region.setWord(
        UsbRingPacket.word(UsbRingStatus(packet.status), packet.transferred),
        at: entry.table + UInt32(4 * index))
    }
    var detail: UInt32 = 0
    if case .controller(let code) = completion.status { detail = code }
    publish(
      UsbRingCompletion(
        status: UsbRingStatus(completion.status), operation: entry.operation.rawValue,
        endpoint: entry.endpoint, tag: entry.tag,
        transferred: UInt32(truncatingIfNeeded: completion.transferred),
        microframe: completion.microframe, detail: detail), &result)
    return true
  }

  /// Tells the client its suspended device woke itself.
  func wokeUp(_ result: inout UsbRingPump) {
    publish(
      UsbRingCompletion(
        status: .completed, operation: UsbRingOperation.wokeUp.rawValue, endpoint: 0, tag: 0),
      &result)
  }

  private func publish(_ completion: UsbRingCompletion, _ result: inout UsbRingPump) {
    guard !failed else { return }
    if head < backlog.count {
      backlog.append(completion)
      return
    }
    switch completions.push(completion.record) {
    case .transferred(let notify): if notify { result.notifyClient = true }
    case .wait:
      if head == backlog.count {
        backlog.removeAll(keepingCapacity: true)
        head = 0
      }
      backlog.append(completion)
    case .invalidPeer, .wrongSide: fail(&result)
    default: fail(&result)
    }
  }

  private func flush(_ result: inout UsbRingPump) {
    while !failed, head < backlog.count {
      switch completions.push(backlog[head].record) {
      case .transferred(let notify):
        head += 1
        if notify { result.notifyClient = true }
      case .wait: return
      case .invalidPeer, .wrongSide: fail(&result)
      default: fail(&result)
      }
    }
    if head == backlog.count, head > 0 {
      backlog.removeAll(keepingCapacity: true)
      head = 0
    }
  }

  private func fail(_ result: inout UsbRingPump) {
    result.failed = true
    close()
  }

  /// Ends the session: what it had on the bus is cancelled and nothing
  /// more is read from or written to the ring or the region.
  func close() {
    guard !failed else { return }
    failed = true
    backlog.removeAll()
    head = 0
    var busy: Set<UInt8> = []
    for entry in inFlight.values { busy.insert(entry.endpoint) }
    // The default endpoint is not stopped on behalf of one session: other
    // sessions and the USB core use it. A control request left there
    // finishes on its own and its completion is dropped.
    for endpoint in busy where endpoint != 0 {
      _ = controller.cancel(slot: device.slot, endpoint: endpoint)
    }
    // The next driver finds the endpoints as the configuration describes
    // them.
    for endpoint in endpoints.sorted()
    where controller.streamCount(slot: device.slot, endpoint: endpoint) > 0 {
      _ = controller.disableStreams(slot: device.slot, endpoint: endpoint)
    }
  }
}

/// The sessions of one controller. The driver's loop is
/// `controller.service()`, then `deliver` its completions, then `pump`.
public final class UsbDeviceRingHost {
  private let controller: XHCIController
  private var sessions: [UInt16: UsbDeviceRingSession] = [:]
  private var bySlot: [UInt8: [UInt16]] = [:]
  private var nextID: UInt16 = 1
  /// Sessions whose completions were cut short by a full ring.
  private var touched: [UInt16: UsbRingPump] = [:]

  public init(controller: XHCIController) { self.controller = controller }

  public var sessionCount: Int { sessions.count }

  /// Opens a session for a class driver. `ring` is a fresh A.4 ring pair
  /// and `region` the transfer memory, both shared with the driver. Hubs
  /// belong to the USB core and get no session; an interface scope must
  /// name interfaces the device has.
  ///
  /// The controller's tags with a non-zero top sixteen bits belong to
  /// sessions; direct callers of the controller keep theirs below that.
  public func open(
    device: UsbDeviceInfo, scope: UsbRingScope, ring: UnsafeBufferPointer<Atomic<UInt32>>,
    region: UsbTransferRegion
  ) -> Result<UsbDeviceRingSession, DriverError> {
    if case .interfaces(let owned) = scope {
      let present = Set(device.configuration.interfaces.map(\.number))
      guard !owned.isEmpty, owned.isSubset(of: present) else {
        return .failure(.invalidRequest("the device has no such interface"))
      }
    }
    guard sessions.count < UsbRingLimits.sessions else { return .failure(.outOfMemory) }
    while nextID == 0 || sessions[nextID] != nil { nextID &+= 1 }
    guard
      let session = UsbDeviceRingSession(
        id: nextID, controller: controller, device: device, scope: scope, ring: ring,
        region: region)
    else { return .failure(.invalidRequest("not a fresh ring, or the device is a hub")) }
    sessions[nextID] = session
    bySlot[device.slot, default: []].append(nextID)
    nextID &+= 1
    return .success(session)
  }

  /// Closes a session, cancelling what it had on the bus.
  public func close(_ session: UsbDeviceRingSession) {
    guard sessions[session.id] === session else { return }
    session.close()
    sessions[session.id] = nil
    touched[session.id] = nil
    bySlot[session.device.slot]?.removeAll { $0 == session.id }
    if bySlot[session.device.slot]?.isEmpty == true { bySlot[session.device.slot] = nil }
  }

  /// Sessions open on a device; the driver closes them when it detaches.
  public func sessions(slot: UInt8) -> [UsbDeviceRingSession] {
    (bySlot[slot] ?? []).compactMap { sessions[$0] }
  }

  /// Routes completions to their sessions and returns the ones that
  /// belong to no session (the driver's own).
  public func deliver(_ completions: [UsbCompletion]) -> [UsbCompletion] {
    var others: [UsbCompletion] = []
    for completion in completions {
      let id = UInt16(truncatingIfNeeded: completion.tag >> 48)
      guard id != 0 else {
        others.append(completion)
        continue
      }
      // A completion for a session that has closed is dropped.
      guard let session = sessions[id] else { continue }
      var pump = touched[id] ?? UsbRingPump()
      session.completed(completion, &pump)
      touched[id] = pump
    }
    return others
  }

  /// Passes on the controller's `wokeUp` event to the device's sessions.
  public func wokeUp(slot: UInt8) {
    for id in bySlot[slot] ?? [] {
      guard let session = sessions[id] else { continue }
      var pump = touched[id] ?? UsbRingPump()
      session.wokeUp(&pump)
      touched[id] = pump
    }
  }

  /// Pumps every session `deliver` or `wokeUp` published something for
  /// since it was last pumped, and no other: a driver serving many idle
  /// sessions pays only for the ones with news.
  public func pumpTouched() -> [(session: UInt16, pump: UsbRingPump)] {
    var results: [(session: UInt16, pump: UsbRingPump)] = []
    for id in Array(touched.keys) {
      guard let session = sessions[id] else {
        touched[id] = nil
        continue
      }
      results.append((id, pump(session)))
    }
    return results
  }

  /// Pumps one session and reports what `deliver` published for it since
  /// its last pump.
  public func pump(_ session: UsbDeviceRingSession) -> UsbRingPump {
    var result = session.pump()
    if let earlier = touched.removeValue(forKey: session.id) {
      result.notifyClient = result.notifyClient || earlier.notifyClient
      result.failed = result.failed || earlier.failed
    }
    return result
  }
}
