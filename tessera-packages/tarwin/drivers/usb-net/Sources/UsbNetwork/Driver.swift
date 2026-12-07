import NetworkInterface
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import TarwinNetWire
import UsbDeviceRing
import UsbHost
import UsbHostDriver

// The generic CDC ECM and NCM class driver (DeviceKit.md sections 6.4 and
// 11.2). It holds a `UsbDevice` session on the function's two interfaces
// and serves one network ring pair (Tarwin.md section 21.4): transmit
// frames go out on the bulk OUT endpoint, received frames fill the
// buffers the stack posted.
//
// Nothing here waits. Every USB request is a record on the session's ring
// and every step continues from its completion, so one loop serves the
// device and the stack: `service()` whenever either ring has news.

/// The memory the stack's frames live in, as the driver process has it
/// pinned. An address outside what the interface was granted reads nil
/// and refuses a write.
public protocol UsbNetworkFrameMemory {
  func read(_ address: UInt64, count: Int) -> [UInt8]?
  func write(_ address: UInt64, _ bytes: ArraySlice<UInt8>) -> Bool
}

public struct UsbNetworkConfiguration: Equatable, Sendable {
  /// Bulk IN transfers kept on the bus.
  public var receiveLanes = 4
  /// Bulk OUT transfers on the bus at a time.
  public var transmitLanes = 4
  /// Bytes of the transfer region each lane has: the largest block, or
  /// for ECM the largest frame rounded up to whole packets.
  public var blockBytes = 16384
  /// Most frame records of one kind (posted buffers, frames waiting for a
  /// lane) held at a time; the frame ring's entry count.
  public var frameBacklog = 256
  /// Whether NCM datagrams the driver sends carry the 802.3 frame check.
  /// A function with the CRC-mode control is asked to do the same in the
  /// blocks it sends; one without it keeps its default of sending none.
  public var frameChecks = false
  public init() {}

  /// How large the session's transfer region has to be.
  public var regionBytes: Int { UsbNetworkLayout.blocks + (receiveLanes + transmitLanes) * blockBytes }
}

enum UsbNetworkLayout {
  static let control = 0
  static let controlBytes = 512
  static let notification = 1024
  static let notificationBytes = 1024
  static let blocks = 4096
}

/// What the driver registers with the network stack for the interface
/// (DeviceKit.md section 11.2). One queue; the device computes nothing, so
/// no offloads.
public struct UsbNetworkRegistration: Equatable, Sendable {
  public let model: UsbNetworkModel
  public let hardwareAddress: NetworkHardwareAddress
  /// The largest Ethernet frame, header included, and so the size of
  /// every receive buffer the stack posts.
  public let maximumFrameBytes: Int
  public var maximumTransmissionUnit: Int { maximumFrameBytes - 14 }
  public let queues = 1
  public let offloads: UInt32 = 0
  /// Whether the device reports its link; one that does not is taken to
  /// be connected.
  public let reportsLink: Bool
}

public enum UsbNetworkEvent: Equatable, Sendable {
  /// The function is configured and frames flow.
  case ready(UsbNetworkRegistration)
  case link(connected: Bool)
  /// Bits per second, as the device reports them.
  case speed(receive: UInt32, transmit: UInt32)
  /// The driver gave up on the function; `service()` does nothing more.
  case failed(DriverError)
  case removed
  /// The suspended device woke itself.
  case wokeUp
}

public struct UsbNetworkStatistics: Equatable, Sendable {
  public var framesSent: UInt64 = 0
  public var bytesSent: UInt64 = 0
  public var framesReceived: UInt64 = 0
  public var bytesReceived: UInt64 = 0
  /// Frames in transfers the device did not take.
  public var transmitErrors: UInt64 = 0
  /// Transfers from the device that failed, blocks that were malformed and
  /// frames of an impossible size.
  public var receiveErrors: UInt64 = 0
  /// Records from the stack that were not acted on: malformed, stale, an
  /// offload the device does not have, or memory outside the grant.
  public var recordsRefused: UInt64 = 0
  public init() {}
}

public struct UsbNetworkService: Sendable {
  public var events: [UsbNetworkEvent] = []
  /// Requests were put on the USB ring while the host had declared itself
  /// idle there: tell it (`UsbDeviceEndpoint.requestsWaiting`).
  public var notifyHost = false
  /// Completions were put on the frame ring while the stack had declared
  /// itself idle there.
  public var notifyStack = false
}

/// The receive filter (CDC ECM 6.2.4) is exactly the `NetworkInterface`
/// family's filter. Hardware filtering is only a prefix of that contract:
/// whatever an imperfect device filter passes is filtered again in software
/// before a frame may consume a posted network-ring buffer.
public typealias UsbNetworkFilter = NetworkReceiveFilter

public final class UsbNetworkDriver {
  public enum State: Equatable, Sendable {
    case idle, starting, running, suspended, failed, removed
  }

  /// The driver's entry for its package manifest (DeviceKit.md A.1): a
  /// generic class driver matching the communication interface, which a
  /// vendor's driver outranks. The network wake event is the function
  /// resuming itself: a suspended adapter whose network speaks is a wake
  /// source where its configuration advertises remote wakeup.
  public static let manifestEntry = DriverManifestEntry(
    name: "UsbNetwork", executable: "UsbNetwork.Main",
    matchDictionaries: [0x06, 0x0d].map { subclass in
      MatchDictionary(
        forms: [
          ("usb.interfaceClass", .scalar(.u64(2))),
          ("usb.interfaceSubclass", .scalar(.u64(subclass))),
        ], score: 400)!
    },
    familiesOffered: ["NetworkInterface"], familiesUsed: [UsbDeviceFamily.familyName],
    power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: ["network"]))

  public let function: UsbNetworkFunction
  public let configuration: UsbNetworkConfiguration
  public private(set) var state = State.idle
  public private(set) var statistics = UsbNetworkStatistics()
  public private(set) var registration: UsbNetworkRegistration?
  public private(set) var linkConnected = false

  private var client: UsbDeviceRingClient
  private let region: UsbTransferRegion
  private var requests: RingEndpoint
  private var completions: RingEndpoint
  private let memory: any UsbNetworkFrameMemory
  private let epoch: UInt64

  // MARK: USB requests

  private enum Kind: UInt64 {
    case control = 1, notification, receive, transmit, terminator, clearHalt, setInterface, cancel
  }
  private static func tag(_ kind: Kind, _ index: Int = 0) -> UInt64 {
    kind.rawValue << 56 | UInt64(index)
  }
  private enum Request {
    case control(UsbSetup, length: UInt16)
    case transfer(endpoint: UInt8, offset: UInt32, length: UInt32, tag: UInt64)
    case setInterface(UInt8, alternate: UInt8)
    case clearHalt(UInt8)
    case cancel(UInt8)
  }
  /// Requests the USB ring had no room for, oldest first from `outboxHead`.
  private var outbox: [Request] = []
  private var outboxHead = 0

  private enum Purpose {
    case languages, address, parameters, format, inputSize, datagramSize, frameCheckMode, multicastFilters,
      packetFilter
  }
  private struct Control {
    let setup: UsbSetup
    let output: [UInt8]
    let inputLength: Int
    let purpose: Purpose
  }
  private var controls: [Control] = []
  private var controlHead = 0
  private var controlActive = false

  // MARK: Function state

  private var parameters: NetworkBlockParameters?
  private var blockFormat: NetworkBlockFormat = .sixteen
  private var address: [UInt8] = []
  private var maximumFrame = 0
  private var receiveBytes = 0
  private var transmitBytes = 0
  private var filter = UsbNetworkFilter()
  private var sequence: UInt16 = 0

  private var notificationBusy = false
  private var notificationBytes: [UInt8] = []
  private var receiveBusy: [Bool]
  private var transmitFrames: [[NetFrame]]
  private var transmitBusy: [Bool]
  private var freeTransmit: [Int]
  /// Endpoints being recovered from a halt.
  private var recovering: Set<UInt8> = []
  private var failures: [UInt8: Int] = [:]
  private static let failureLimit = 8

  // MARK: Frames

  private struct Held {
    let lane: Int
    let bytes: [UInt8]
    let frames: [Range<Int>]
    var next = 0
  }
  /// Received transfers whose frames wait for buffers, oldest first.
  private var held: [Held] = []
  private var heldHead = 0
  private var posts: [NetFrame] = []
  private var postHead = 0
  private var waiting: [NetFrame] = []
  private var waitingHead = 0
  private var done: [NetFrameDone] = []
  private var doneHead = 0

  /// `client` and `region` are the driver's ends of a `UsbDevice` session
  /// whose scope holds the function's interfaces, the region at least
  /// `configuration.regionBytes` long. `frames` is the interface's network
  /// ring pair, `memory` what its records point into, and `epoch` the
  /// interface grant its records must carry.
  public init?(
    function: UsbNetworkFunction, configuration: UsbNetworkConfiguration = UsbNetworkConfiguration(),
    client: consuming UsbDeviceRingClient, region: UsbTransferRegion,
    frames: UnsafeBufferPointer<Atomic<UInt32>>, memory: any UsbNetworkFrameMemory, epoch: UInt64
  ) {
    guard configuration.receiveLanes >= 1, configuration.transmitLanes >= 1,
      configuration.receiveLanes + configuration.transmitLanes <= 32,
      configuration.blockBytes >= 2048, configuration.blockBytes <= 0xffff,
      configuration.frameBacklog >= 1, region.count >= configuration.regionBytes, epoch != 0,
      let requests = RingEndpoint(fresh: frames, completion: false, producer: false),
      let completions = RingEndpoint(fresh: frames, completion: true, producer: true)
    else { return nil }
    self.function = function
    self.configuration = configuration
    self.client = client
    self.region = region
    self.requests = requests
    self.completions = completions
    self.memory = memory
    self.epoch = epoch
    receiveBusy = .init(repeating: false, count: configuration.receiveLanes)
    transmitBusy = .init(repeating: false, count: configuration.transmitLanes)
    transmitFrames = .init(repeating: [], count: configuration.transmitLanes)
    freeTransmit = Array((0..<configuration.transmitLanes).reversed())
  }

  // MARK: Entry points

  /// Begins bringing the function up; `ready` follows from `service()`.
  public func start() -> UsbNetworkService {
    var result = UsbNetworkService()
    guard state == .idle else { return result }
    state = .starting
    // The address is text in a language the device chooses: ask which.
    enqueue(
      Control(
        setup: UsbSetup(requestType: 0x80, request: 6, value: 0x0300, index: 0), output: [],
        inputLength: 4, purpose: .languages))
    flush(&result)
    return result
  }

  /// One turn: takes what the USB host completed, moves frames both ways
  /// and publishes what the stack is owed.
  public func service() -> UsbNetworkService {
    var result = UsbNetworkService()
    guard state != .idle else { return result }
    while state != .failed, state != .removed {
      let (completion, step) = client.next()
      guard let completion else {
        if step != .wait { fail(.hardware(0, "the USB host's ring is broken"), &result) }
        break
      }
      handle(completion, &result)
    }
    if state == .running || state == .suspended { pump(&result) }
    flush(&result)
    return result
  }

  /// Changes which frames the device passes up. An invalid family filter
  /// is not installed at all: the previous exact filter remains in force
  /// rather than hardware being programmed with an individual address as if
  /// it were a group.
  public func setFilter(_ filter: UsbNetworkFilter) -> UsbNetworkService {
    var result = UsbNetworkService()
    guard filter.validationRefusal == nil else { return result }
    self.filter = filter
    // A suspended function is off the bus. The new exact filter already
    // governs residual admission here; its hardware prefix is programmed
    // when resume puts the function back, never as traffic that would
    // defeat the suspension.
    if state == .running { enqueueFilter() }
    flush(&result)
    return result
  }

  /// Takes the function's transfers off the bus, as before the device is
  /// suspended. Frames the stack sends meanwhile wait.
  public func suspend() -> UsbNetworkService {
    var result = UsbNetworkService()
    guard state == .running else { return result }
    state = .suspended
    send(.cancel(function.bulkIn.address))
    send(.cancel(function.bulkOut.address))
    if let notification = function.notification { send(.cancel(notification.address)) }
    flush(&result)
    return result
  }

  /// Puts the transfers back after the device resumed.
  public func resume() -> UsbNetworkService {
    var result = UsbNetworkService()
    guard state == .suspended else { return result }
    state = .running
    // Filter changes made while suspended are control state the device has
    // not seen yet. Reprogram the prefix as part of putting the function
    // back on the bus; residual admission never depended on that prefix.
    _ = enqueueFilter()
    submitIdle()
    pump(&result)
    flush(&result)
    return result
  }

  // MARK: Sending requests

  private func send(_ request: Request) { outbox.append(request) }

  private func flush(_ result: inout UsbNetworkService) {
    while outboxHead < outbox.count, state != .failed, state != .removed {
      let step: RingStep
      switch outbox[outboxHead] {
      case .control(let setup, let length):
        step = client.control(
          setup, offset: UInt32(UsbNetworkLayout.control), length: length, tag: Self.tag(.control))
      case .transfer(let endpoint, let offset, let length, let tag):
        step = client.transfer(endpoint: endpoint, offset: offset, length: length, tag: tag)
      case .setInterface(let interface, let alternate):
        step = client.setInterface(
          interface, alternate: alternate, tag: Self.tag(.setInterface, Int(alternate)))
      case .clearHalt(let endpoint):
        step = client.clearHalt(endpoint: endpoint, tag: Self.tag(.clearHalt, Int(endpoint)))
      case .cancel(let endpoint):
        step = client.cancel(endpoint: endpoint, tag: Self.tag(.cancel, Int(endpoint)))
      }
      switch step {
      case .transferred(let notify):
        outboxHead += 1
        result.notifyHost = result.notifyHost || notify
      case .wait: return
      default:
        fail(.hardware(0, "the USB host's ring is broken"), &result)
        return
      }
    }
    if outboxHead == outbox.count {
      outbox.removeAll(keepingCapacity: true)
      outboxHead = 0
    }
  }

  private func enqueue(_ control: Control) {
    controls.append(control)
    nextControl()
  }
  private func nextControl() {
    guard !controlActive, controlHead < controls.count else {
      if controlHead == controls.count, controlHead != 0 {
        controls.removeAll(keepingCapacity: true)
        controlHead = 0
      }
      return
    }
    let control = controls[controlHead]
    controlActive = true
    if !control.output.isEmpty { region.write(offset: UInt32(UsbNetworkLayout.control), control.output) }
    send(.control(control.setup, length: UInt16(max(control.output.count, control.inputLength))))
  }

  private func fail(_ error: DriverError, _ result: inout UsbNetworkService) {
    guard state != .failed, state != .removed else { return }
    if error == .deviceRemoved {
      state = .removed
      result.events.append(.removed)
    } else {
      state = .failed
      result.events.append(.failed(error))
    }
    // What the stack lent for transmission goes back; nothing more leaves.
    for lane in transmitFrames.indices {
      for frame in transmitFrames[lane] { finish(frame, sent: false) }
      transmitFrames[lane] = []
    }
    while waitingHead < waiting.count {
      finish(waiting[waitingHead], sent: false)
      waitingHead += 1
    }
    publish(&result)
  }

  // MARK: Completions

  private func handle(_ completion: UsbRingCompletion, _ result: inout UsbNetworkService) {
    if completion.operation == UsbRingOperation.wokeUp.rawValue, completion.tag == 0 {
      result.events.append(.wokeUp)
      // The USB core has already brought the device back: the transfers
      // suspend took off the bus belong there again at once. Completions
      // arrive ahead of it, so every cancellation the suspend caused has
      // been accounted for when this event arrives.
      if state == .suspended {
        state = .running
        submitIdle()
      }
      return
    }
    if completion.status == .deviceRemoved { return fail(.deviceRemoved, &result) }
    guard let kind = Kind(rawValue: completion.tag >> 56) else { return }
    let index = Int(completion.tag & 0xffff_ffff)
    switch kind {
    case .control: controlCompleted(completion, &result)
    case .setInterface: interfaceCompleted(completion, alternate: UInt8(truncatingIfNeeded: index), &result)
    case .notification: notificationCompleted(completion, &result)
    case .receive: receiveCompleted(completion, lane: index, &result)
    case .transmit: transmitCompleted(completion, lane: index, &result)
    case .terminator: if completion.status != .completed { troubled(function.bulkOut.address, completion, &result) }
    case .clearHalt:
      let endpoint = UInt8(truncatingIfNeeded: index)
      recovering.remove(endpoint)
      guard completion.status == .completed else {
        return fail(.hardware(UInt32(endpoint), "an endpoint could not be recovered"), &result)
      }
      if state == .running { submitIdle() }
    case .cancel: break
    }
  }

  /// A transfer that did not complete. A halted endpoint is recovered and
  /// its transfers put back; an endpoint that keeps failing ends the
  /// function rather than spin.
  private func troubled(
    _ endpoint: UInt8, _ completion: UsbRingCompletion, _ result: inout UsbNetworkService
  ) {
    if completion.status == .cancelled { return }
    failures[endpoint, default: 0] += 1
    guard failures[endpoint, default: 0] <= Self.failureLimit else {
      return fail(.hardware(UInt32(endpoint), "an endpoint keeps failing"), &result)
    }
    if recovering.insert(endpoint).inserted { send(.clearHalt(endpoint)) }
  }

  private func controlData(_ completion: UsbRingCompletion) -> [UInt8] {
    region.read(
      offset: UInt32(UsbNetworkLayout.control),
      count: min(Int(completion.transferred), UsbNetworkLayout.controlBytes)) ?? []
  }

  private func controlCompleted(_ completion: UsbRingCompletion, _ result: inout UsbNetworkService) {
    guard controlActive, controlHead < controls.count else { return }
    let control = controls[controlHead]
    controlHead += 1
    controlActive = false
    let ok = completion.status == .completed
    let refused = completion.status == .stalled
    let data = ok && control.inputLength > 0 ? controlData(completion) : []
    func broken(_ what: String) { fail(.hardware(UInt32(control.setup.request), what), &result) }

    switch control.purpose {
    case .languages:
      guard ok, data.count >= 4, data[1] == 3 else { return broken("no string languages") }
      enqueue(
        Control(
          setup: UsbSetup(
            requestType: 0x80, request: 6, value: 0x0300 | UInt16(function.addressString),
            index: UInt16(data[2]) | UInt16(data[3]) << 8),
          output: [], inputLength: 255, purpose: .address))
    case .address:
      guard ok, let address = usbNetworkAddress(stringDescriptor: data) else {
        return broken("the device has no usable hardware address")
      }
      self.address = address
      // The idle setting puts the function's parameters back to their
      // defaults, and is the only state they may be changed in.
      if let idle = function.idleSetting {
        send(.setInterface(function.dataInterface, alternate: idle))
      } else {
        configure(&result)
      }
    case .parameters:
      guard ok, let parameters = NetworkBlockParameters(data) else {
        return broken("the function's block parameters are unusable")
      }
      let preferred = parameters.preferredFormat
      self.parameters = parameters
      blockFormat = preferred
      receiveBytes = Int(min(parameters.inMaxBytes, UInt32(configuration.blockBytes)))
      if parameters.supports32BitBlocks {
        // A function with a wider format leaves no doubt which one is in
        // use: select the preferred one explicitly before either direction
        // can carry a block. NTB-32 is never the function's initial format.
        enqueue(
          Control(
            setup: UsbSetup(
              requestType: 0x21, request: 0x84, value: preferred.selection,
              index: UInt16(function.controlInterface)),
            output: [], inputLength: 0, purpose: .format))
      } else {
        blockInputSize(&result)
      }
    case .format:
      guard let parameters else { return broken("the block format answered out of order") }
      guard ok || refused else { return broken("setting the block format failed") }
      if refused {
        // A function may implement NTB-32 on the wire while not taking the
        // selection request. NTB-16 remains a correct format when it has it;
        // without it the parameters were unusable after all.
        guard parameters.supports16BitBlocks else {
          return broken("the function refused its only block format")
        }
        blockFormat = .sixteen
      }
      blockInputSize(&result)
    case .inputSize:
      // Without it the function may send blocks larger than a lane.
      guard ok else { return broken("the function refused the block size") }
      datagramSize(&result)
    case .datagramSize:
      // A function that refuses keeps its own limit, which is no larger.
      guard ok || refused else { return broken("setting the frame size failed") }
      frameCheckMode(&result)
    case .frameCheckMode:
      // Refusing to switch checks off leaves the function at the same
      // default; refusing to switch them on means they are not in force.
      if configuration.frameChecks {
        guard ok else { return broken("the function refused frame checks") }
      } else {
        guard ok || refused else { return broken("setting the frame check mode failed") }
      }
      select(&result)
    case .multicastFilters:
      guard ok || refused else { return broken("setting the multicast filters failed") }
      if refused { enqueuePacketFilter(allMulticast: true) }
    case .packetFilter:
      // Functions that take every frame regardless refuse the request.
      guard ok || refused else { return broken("setting the packet filter failed") }
      if state == .starting { ready(&result) }
    }
    nextControl()
  }

  // MARK: Bring-up

  /// With the data interface idle: the model's parameters, then the
  /// setting that carries frames.
  private func configure(_ result: inout UsbNetworkService) {
    maximumFrame = min(Int(function.maxSegmentBytes), configuration.blockBytes - 64)
    // Below this the interface could not carry IPv6's minimum packet.
    guard maximumFrame >= 1294 else {
      return fail(.unsupported("the device's largest frame is too small"), &result)
    }
    switch function.model {
    case .ethernetControl:
      let packet = max(1, Int(function.bulkIn.maxPacketBytes))
      receiveBytes = (maximumFrame + packet - 1) / packet * packet
      transmitBytes = maximumFrame
      guard receiveBytes <= configuration.blockBytes else {
        return fail(.unsupported("the device's frames do not fit a transfer"), &result)
      }
      select(&result)
    case .networkControl:
      enqueue(
        Control(
          setup: UsbSetup(
            requestType: 0xa1, request: 0x80, value: 0, index: UInt16(function.controlInterface)),
          output: [], inputLength: 28, purpose: .parameters))
    }
  }

  /// Tells the function the largest block it may send when a lane is
  /// smaller than its own maximum, then continues bring-up.
  private func blockInputSize(_ result: inout UsbNetworkService) {
    guard let parameters else { return }
    if UInt32(receiveBytes) != parameters.inMaxBytes {
      let size = UInt32(receiveBytes)
      enqueue(
        Control(
          setup: UsbSetup(
            requestType: 0x21, request: 0x86, value: 0, index: UInt16(function.controlInterface)),
          output: [UInt8(size & 0xff), UInt8(size >> 8 & 0xff), UInt8(size >> 16 & 0xff), UInt8(size >> 24)],
          inputLength: 0, purpose: .inputSize))
    } else {
      datagramSize(&result)
    }
  }

  private func datagramSize(_ result: inout UsbNetworkService) {
    guard let parameters else { return }
    transmitBytes = configuration.blockBytes
    let probe = NetworkBlockWriter(
      parameters: parameters, limit: transmitBytes, packetBytes: Int(function.bulkOut.maxPacketBytes),
      format: blockFormat, frameChecks: configuration.frameChecks)
    guard probe.fits(maximumFrame) else {
      return fail(.unsupported("the function's blocks cannot hold a whole frame"), &result)
    }
    if function.capabilities & UsbNetworkFunction.canSetDatagramSize != 0 {
      enqueue(
        Control(
          setup: UsbSetup(
            requestType: 0x21, request: 0x88, value: 0, index: UInt16(function.controlInterface)),
          output: [UInt8(maximumFrame & 0xff), UInt8(maximumFrame >> 8)], inputLength: 0,
          purpose: .datagramSize))
    } else {
      frameCheckMode(&result)
    }
  }

  /// Asks an NCM function for the frame-check mode the driver uses in its
  /// own blocks. The control exists only when bit D4 says so; without it
  /// the function's reset default is already not to append them.
  private func frameCheckMode(_ result: inout UsbNetworkService) {
    guard function.model == .networkControl,
      function.capabilities & UsbNetworkFunction.canSetFrameCheckMode != 0
    else { return select(&result) }
    enqueue(
      Control(
        setup: UsbSetup(
          requestType: 0x21, request: 0x8a, value: configuration.frameChecks ? 1 : 0,
          index: UInt16(function.controlInterface)),
        output: [], inputLength: 0, purpose: .frameCheckMode))
  }

  private func select(_ result: inout UsbNetworkService) {
    if function.idleSetting == nil {
      // The one setting is the one in use.
      if !enqueueFilter() { ready(&result) }
    } else {
      send(.setInterface(function.dataInterface, alternate: function.dataSetting))
    }
  }

  private func interfaceCompleted(
    _ completion: UsbRingCompletion, alternate: UInt8, _ result: inout UsbNetworkService
  ) {
    guard state == .starting else { return }
    guard completion.status == .completed else {
      return fail(.hardware(UInt32(alternate), "the data interface setting was refused"), &result)
    }
    if alternate == function.dataSetting, parameters != nil || function.model == .ethernetControl,
      maximumFrame != 0
    {
      if !enqueueFilter() { ready(&result) }
    } else {
      configure(&result)
    }
  }

  /// Asks for the receive filter; false when the function has none to set.
  @discardableResult private func enqueueFilter() -> Bool {
    let settable =
      function.model == .ethernetControl
      || function.capabilities & UsbNetworkFunction.canSetPacketFilter != 0
    // A function without the request passes what it passes.
    guard settable else { return false }
    if let groups = filter.multicast, !filter.promiscuous, !groups.isEmpty,
      groups.count <= Int(function.multicastFilters), function.multicastFiltersArePerfect
    {
      enqueue(
        Control(
          setup: UsbSetup(
            requestType: 0x21, request: 0x40, value: UInt16(groups.count),
            index: UInt16(function.controlInterface)),
          output: groups.flatMap(\.bytes), inputLength: 0, purpose: .multicastFilters))
      enqueuePacketFilter(allMulticast: false)
    } else {
      enqueuePacketFilter(allMulticast: filter.multicast?.isEmpty != true)
    }
    return true
  }

  private func enqueuePacketFilter(allMulticast: Bool) {
    // Directed and broadcast always; then every group, or the listed ones.
    var bits: UInt16 = 1 << 2 | 1 << 3
    if filter.promiscuous { bits |= 1 << 0 }
    if allMulticast { bits |= 1 << 1 } else if filter.multicast?.isEmpty == false { bits |= 1 << 4 }
    enqueue(
      Control(
        setup: UsbSetup(
          requestType: 0x21, request: 0x43, value: bits, index: UInt16(function.controlInterface)),
        output: [], inputLength: 0, purpose: .packetFilter))
  }

  private func ready(_ result: inout UsbNetworkService) {
    guard
      let hardwareAddress = NetworkHardwareAddress(bytes: address), hardwareAddress.isStation
    else {
      return fail(.unsupported("the device has no station hardware address"), &result)
    }
    state = .running
    let registration = UsbNetworkRegistration(
      model: function.model, hardwareAddress: hardwareAddress, maximumFrameBytes: maximumFrame,
      reportsLink: function.notification != nil)
    self.registration = registration
    linkConnected = function.notification == nil
    result.events.append(.ready(registration))
    submitIdle()
  }

  /// Puts every idle receive lane and the notification transfer on the bus.
  private func submitIdle() {
    guard state == .running else { return }
    if let notification = function.notification, !notificationBusy,
      !recovering.contains(notification.address)
    {
      notificationBusy = true
      send(
        .transfer(
          endpoint: notification.address, offset: UInt32(UsbNetworkLayout.notification),
          length: UInt32(min(Int(notification.maxPacketBytes), UsbNetworkLayout.notificationBytes)),
          tag: Self.tag(.notification)))
    }
    guard !recovering.contains(function.bulkIn.address) else { return }
    for lane in receiveBusy.indices where !receiveBusy[lane] {
      if held[heldHead...].contains(where: { $0.lane == lane }) { continue }
      receiveBusy[lane] = true
      send(
        .transfer(
          endpoint: function.bulkIn.address, offset: receiveOffset(lane),
          length: UInt32(receiveBytes), tag: Self.tag(.receive, lane)))
    }
  }

  private func receiveOffset(_ lane: Int) -> UInt32 {
    UInt32(UsbNetworkLayout.blocks + lane * configuration.blockBytes)
  }
  private func transmitOffset(_ lane: Int) -> UInt32 {
    UInt32(UsbNetworkLayout.blocks + (configuration.receiveLanes + lane) * configuration.blockBytes)
  }

  // MARK: Notifications

  private func notificationCompleted(
    _ completion: UsbRingCompletion, _ result: inout UsbNetworkService
  ) {
    notificationBusy = false
    guard let endpoint = function.notification else { return }
    guard completion.status == .completed else {
      notificationBytes = []
      troubled(endpoint.address, completion, &result)
      return
    }
    failures[endpoint.address] = nil
    notificationBytes +=
      region.read(
        offset: UInt32(UsbNetworkLayout.notification),
        count: min(Int(completion.transferred), UsbNetworkLayout.notificationBytes)) ?? []
    // A notification is an eight-byte header and the data it announces,
    // and may arrive over several packets.
    while notificationBytes.count >= 8 {
      let length = Int(notificationBytes[6]) | Int(notificationBytes[7]) << 8
      guard length <= 64 else {
        notificationBytes = []
        break
      }
      guard notificationBytes.count >= 8 + length else { break }
      let value = UInt16(notificationBytes[2]) | UInt16(notificationBytes[3]) << 8
      if notificationBytes[0] == 0xa1 {
        switch notificationBytes[1] {
        case 0x00:
          let connected = value != 0
          if connected != linkConnected {
            linkConnected = connected
            result.events.append(.link(connected: connected))
          }
        case 0x2a where length >= 8:
          func rate(_ at: Int) -> UInt32 {
            UInt32(notificationBytes[at]) | UInt32(notificationBytes[at + 1]) << 8
              | UInt32(notificationBytes[at + 2]) << 16 | UInt32(notificationBytes[at + 3]) << 24
          }
          result.events.append(.speed(receive: rate(8), transmit: rate(12)))
        default: break
        }
      }
      notificationBytes.removeFirst(8 + length)
    }
    // A short packet ends a notification: what is left of a partial one
    // belongs to nothing.
    if Int(completion.transferred) < Int(endpoint.maxPacketBytes) { notificationBytes = [] }
    submitIdle()
  }

  // MARK: Receiving

  private func receiveCompleted(
    _ completion: UsbRingCompletion, lane: Int, _ result: inout UsbNetworkService
  ) {
    guard lane < receiveBusy.count, receiveBusy[lane] else { return }
    receiveBusy[lane] = false
    guard completion.status == .completed else {
      if completion.status != .cancelled { statistics.receiveErrors += 1 }
      troubled(function.bulkIn.address, completion, &result)
      return
    }
    failures[function.bulkIn.address] = nil
    let count = min(Int(completion.transferred), receiveBytes)
    // An empty transfer is the packet that ended a frame or block of whole
    // packets.
    if count > 0, let bytes = region.read(offset: receiveOffset(lane), count: count) {
      var frames: [Range<Int>] = []
      switch function.model {
      case .ethernetControl:
        if count >= 14, count <= maximumFrame { frames = [0..<count] } else { statistics.receiveErrors += 1 }
      case .networkControl:
        if let found = networkBlockFrameParts(
          bytes, maximumFrameBytes: maximumFrame, expectedFormat: blockFormat)
        {
          frames = found.frames
          statistics.receiveErrors += UInt64(found.frameCheckErrors)
        } else {
          statistics.receiveErrors += 1
        }
      }
      let admitted = frames.filter { passesReceiveFilter(bytes, range: $0) }
      if !admitted.isEmpty { held.append(Held(lane: lane, bytes: bytes, frames: admitted)) }
    }
    submitIdle()
  }

  /// Whether one received Ethernet frame passes the exact family filter.
  /// CDC hardware filtering is a performance prefix only: a function with
  /// no multicast request, an imperfect filter or the all-multicast bit can
  /// pass extra destinations, and those bytes must never consume a posted
  /// network-ring buffer.
  private func passesReceiveFilter(_ bytes: [UInt8], range: Range<Int>) -> Bool {
    guard range.lowerBound >= 0, range.upperBound <= bytes.count, range.count >= 6,
      let station = NetworkHardwareAddress(bytes: address)
    else { return false }
    let first = range.lowerBound
    let destination = NetworkHardwareAddress(
      bytes[first], bytes[first + 1], bytes[first + 2],
      bytes[first + 3], bytes[first + 4], bytes[first + 5])
    return filter.accepts(destination: destination, station: station)
  }

  /// Moves received frames into posted buffers, oldest first, and puts a
  /// lane back on the bus once its transfer is delivered. Frames without
  /// buffers stay where they are: the device is held off, not the frames
  /// dropped.
  private func deliver() {
    var freed = false
    while heldHead < held.count {
      while held[heldHead].next < held[heldHead].frames.count, postHead < posts.count {
        let post = posts[postHead]
        postHead += 1
        let range = held[heldHead].frames[held[heldHead].next]
        guard memory.write(post.iova, held[heldHead].bytes[range]),
          let record = NetFrameDone(
            direction: .receive, queue: post.queue, id: post.id, epoch: post.epoch,
            bytes: UInt32(range.count))
        else {
          // The buffer is no longer the interface's: the frame takes the next.
          statistics.recordsRefused += 1
          continue
        }
        held[heldHead].next += 1
        statistics.framesReceived += 1
        statistics.bytesReceived += UInt64(range.count)
        done.append(record)
      }
      guard held[heldHead].next == held[heldHead].frames.count else { break }
      heldHead += 1
      freed = true
    }
    if heldHead == held.count {
      held.removeAll(keepingCapacity: true)
      heldHead = 0
    }
    if postHead == posts.count {
      posts.removeAll(keepingCapacity: true)
      postHead = 0
    }
    if freed { submitIdle() }
  }

  // MARK: Transmitting

  private func transmitCompleted(
    _ completion: UsbRingCompletion, lane: Int, _ result: inout UsbNetworkService
  ) {
    guard lane < transmitBusy.count, transmitBusy[lane] else { return }
    transmitBusy[lane] = false
    freeTransmit.append(lane)
    let sent = completion.status == .completed
    for frame in transmitFrames[lane] { finish(frame, sent: sent) }
    transmitFrames[lane] = []
    if sent {
      failures[function.bulkOut.address] = nil
    } else {
      troubled(function.bulkOut.address, completion, &result)
    }
  }

  /// Gives a transmit frame's buffer back to the stack.
  private func finish(_ frame: NetFrame, sent: Bool) {
    if sent {
      statistics.framesSent += 1
      statistics.bytesSent += UInt64(frame.bytes)
    } else {
      statistics.transmitErrors += 1
    }
    if let record = NetFrameDone(
      direction: .transmit, queue: frame.queue, id: frame.id, epoch: frame.epoch, bytes: frame.bytes)
    {
      done.append(record)
    }
  }

  /// A transmit frame's bytes, gathered from where its record points.
  private func gather(_ frame: NetFrame) -> [UInt8]? {
    guard frame.scatterVectors != 0 else { return memory.read(frame.iova, count: Int(frame.bytes)) }
    guard frame.iova == 0, frame.scatterVectors <= frame.bytes else { return nil }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(Int(frame.bytes))
    for index in 0..<UInt64(frame.scatterVectors) {
      // Each vector is read once; the list is the sender's and may change.
      guard let vector = memory.read(frame.scatterList + index * 16, count: 16) else { return nil }
      var address: UInt64 = 0
      for byte in 0..<8 { address |= UInt64(vector[byte]) << UInt64(8 * byte) }
      let count =
        Int(vector[8]) | Int(vector[9]) << 8 | Int(vector[10]) << 16 | Int(vector[11]) << 24
      guard vector[12...].allSatisfy({ $0 == 0 }), count > 0,
        count <= Int(frame.bytes) - bytes.count, let part = memory.read(address, count: count)
      else { return nil }
      bytes.append(contentsOf: part)
    }
    return bytes.count == Int(frame.bytes) ? bytes : nil
  }

  private func submitTransmit(_ bytes: [UInt8], _ frames: [NetFrame]) {
    let lane = freeTransmit.removeLast()
    transmitBusy[lane] = true
    transmitFrames[lane] = frames
    region.write(offset: transmitOffset(lane), bytes)
    let endpoint = function.bulkOut.address
    send(
      .transfer(
        endpoint: endpoint, offset: transmitOffset(lane), length: UInt32(bytes.count),
        tag: Self.tag(.transmit, lane)))
    // An ECM frame of whole packets is ended by an empty one (CDC ECM 3.3.1).
    if function.model == .ethernetControl,
      bytes.count % max(1, Int(function.bulkOut.maxPacketBytes)) == 0
    {
      send(
        .transfer(
          endpoint: endpoint, offset: transmitOffset(lane), length: 0, tag: Self.tag(.terminator, lane)))
    }
  }

  /// Sends the frames that wait, as many as there are lanes for. NCM puts
  /// every frame that is waiting now into as few blocks as hold them.
  private func transmitWaiting() {
    guard state == .running, !recovering.contains(function.bulkOut.address) else { return }
    while waitingHead < waiting.count, !freeTransmit.isEmpty {
      switch function.model {
      case .ethernetControl:
        let frame = waiting[waitingHead]
        waitingHead += 1
        guard let bytes = gather(frame) else {
          statistics.recordsRefused += 1
          continue
        }
        submitTransmit(bytes, [frame])
      case .networkControl:
        guard let parameters else { return }
        var writer = NetworkBlockWriter(
          parameters: parameters, limit: transmitBytes,
          packetBytes: Int(function.bulkOut.maxPacketBytes), format: blockFormat,
          frameChecks: configuration.frameChecks)
        var frames: [NetFrame] = []
        while waitingHead < waiting.count {
          guard writer.fits(Int(waiting[waitingHead].bytes)) else {
            // Bring-up made sure a block holds the largest frame; a frame
            // that fits no block at all is not left to stop the rest.
            guard writer.isEmpty else { break }
            finish(waiting[waitingHead], sent: false)
            waitingHead += 1
            continue
          }
          let frame = waiting[waitingHead]
          waitingHead += 1
          guard let bytes = gather(frame), writer.append(bytes) else {
            statistics.recordsRefused += 1
            continue
          }
          frames.append(frame)
        }
        guard !frames.isEmpty else { continue }
        sequence &+= 1
        submitTransmit(writer.finish(sequence: sequence), frames)
      }
    }
    if waitingHead == waiting.count {
      waiting.removeAll(keepingCapacity: true)
      waitingHead = 0
    }
  }

  // MARK: The frame ring

  private func pump(_ result: inout UsbNetworkService) {
    publish(&result)
    var record = RingRecord()
    // Records are taken only while there is room to owe their completions.
    while doneHead == done.count, posts.count - postHead < configuration.frameBacklog,
      waiting.count - waitingHead < configuration.frameBacklog
    {
      let step = requests.pop(into: &record)
      guard case .transferred = step else {
        if step != .wait { fail(.hardware(0, "the frame ring is broken"), &result) }
        break
      }
      guard let frame = NetFrame(record: record), frame.epoch == epoch, frame.queue == 0,
        frame.offloads == 0
      else {
        statistics.recordsRefused += 1
        continue
      }
      switch frame.direction {
      case .receive:
        // A buffer has to hold the largest frame, whichever arrives.
        guard Int(frame.bytes) == maximumFrame, frame.scatterVectors == 0 else {
          statistics.recordsRefused += 1
          continue
        }
        posts.append(frame)
      case .transmit:
        guard Int(frame.bytes) <= maximumFrame else {
          statistics.recordsRefused += 1
          continue
        }
        waiting.append(frame)
      }
    }
    guard state == .running || state == .suspended else { return }
    transmitWaiting()
    deliver()
    publish(&result)
  }

  private func publish(_ result: inout UsbNetworkService) {
    while doneHead < done.count {
      switch completions.push(done[doneHead].record()) {
      case .transferred(let notify):
        doneHead += 1
        result.notifyStack = result.notifyStack || notify
      case .wait: return
      default:
        doneHead = done.count
        fail(.hardware(0, "the frame ring is broken"), &result)
      }
    }
    done.removeAll(keepingCapacity: true)
    doneHead = 0
  }
}
