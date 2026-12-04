import TarwinDeviceKit
import UsbSimulation

/// A device for tests that can be upgraded over USB DFU 1.1, written from
/// the specification's state diagram (figure A.1) and request tables and
/// sharing nothing with the driver. It runs its firmware with a vendor
/// interface and a DFU run-time interface, enters its upgrade mode when it
/// is told to detach and then reset, takes and gives images there, and
/// runs what it was given after the reset that ends an upgrade. It checks
/// what the host does against the class rules and records each breach in
/// `protocolErrors`.
public final class SimulatedDfuDevice: SimulatedUsbDevice {
  public struct Options: Sendable {
    /// Whether the device starts in its upgrade mode (a device without
    /// valid firmware does).
    public var startsInUpgradeMode = false
    public var canDownload = true
    public var canUpload = true
    public var manifestationTolerant = false
    public var willDetach = false
    public var detachTimeoutMilliseconds: UInt16 = 500
    public var transferBytes: UInt16 = 1024
    /// The memories the upgrade interface has a setting for.
    public var targets = 1
    /// How long the device is busy with each block, and with making the
    /// image its own.
    public var blockMilliseconds: UInt32 = 0
    public var manifestMilliseconds: UInt32 = 0
    /// Whether the run-time interface answers DFU_GETSTATUS.
    public var runtimeStatus = true
    /// The functional descriptor without bcdDFUVersion, as DFU 1.0 had it.
    public var shortDescriptor = false
    /// The largest image a memory holds.
    public var capacity = 1 << 20
    public init() {}
  }

  public enum Mode: Equatable, Sendable { case runtime, upgrade }

  public let options: Options
  public private(set) var mode: Mode
  /// bState, as DFU 1.1 section 6.1.2 numbers it.
  public private(set) var state: UInt8
  /// bStatus.
  public private(set) var status: UInt8 = 0
  /// What each memory holds.
  public var images: [[UInt8]]
  /// How often the device ran an image it had just been given.
  public private(set) var upgrades = 0
  /// Blocks taken, and status requests answered.
  public private(set) var blocksTaken = 0
  public private(set) var statusRequests = 0
  public private(set) var detaches = 0
  public private(set) var aborts = 0
  /// Refuse this block of the next images with this status (errWRITE is
  /// 3, errVERIFY 7): the device says so when it is asked how the block
  /// went.
  public var failBlock: (block: Int, status: UInt8)?
  /// Refuse the image when it is whole with this status (errFIRMWARE is 10).
  public var failManifest: UInt8?
  /// Stall the next download request (the device then says errSTALLEDPKT).
  public var stallNextDownload = false

  private var incoming: [UInt8] = []
  private var nextBlock: UInt16 = 0
  private var blocksOfImage = 0
  private var uploadAt = 0
  /// When the device is done with what keeps it busy.
  private var busyUntil: UInt64 = 0
  private var pendingStatus: UInt8 = 0
  private var manifested = false
  private var detachedAt: UInt64 = 0

  private static let runtimeProduct: UInt16 = 0x0df0
  private static let upgradeProduct: UInt16 = 0x0df1

  public init(_ options: Options = Options(), firmware: [UInt8] = [1, 2, 3, 4]) {
    self.options = options
    mode = options.startsInUpgradeMode ? .upgrade : .runtime
    state = options.startsInUpgradeMode ? 2 : 0
    images = .init(repeating: [], count: max(1, options.targets))
    images[0] = firmware
    super.init(speed: .full, configurations: [])
    describe()
  }

  public var functional: [UInt8] {
    var attributes: UInt8 = 0
    if options.canDownload { attributes |= 1 }
    if options.canUpload { attributes |= 2 }
    if options.manifestationTolerant { attributes |= 4 }
    if options.willDetach { attributes |= 8 }
    let body: [UInt8] = [
      0x21, attributes, UInt8(options.detachTimeoutMilliseconds & 0xff),
      UInt8(options.detachTimeoutMilliseconds >> 8), UInt8(options.transferBytes & 0xff),
      UInt8(options.transferBytes >> 8),
    ]
    return options.shortDescriptor ? [7] + body : [9] + body + [0x10, 0x01]
  }

  /// The interface that speaks DFU, as the device stands.
  public var dfuInterface: UInt8 { mode == .runtime ? 1 : 0 }

  private func describe() {
    switch mode {
    case .runtime:
      product = Self.runtimeProduct
      configurations = [
        SimulatedConfiguration(interfaces: [
          SimulatedInterface(
            number: 0, classCode: 0xff, endpoints: [
              SimulatedEndpoint(address: 0x81, attributes: 2, maxPacket: 64, interval: 0)
            ]),
          SimulatedInterface(
            number: 1, classCode: 0xfe, subclass: 1, interfaceProtocol: 1, endpoints: [],
            extra: functional),
        ])
      ]
    case .upgrade:
      product = Self.upgradeProduct
      let count = max(1, options.targets)
      configurations = [
        SimulatedConfiguration(
          interfaces: (0..<count).map { target in
            SimulatedInterface(
              number: 0, alternate: UInt8(target), classCode: 0xfe, subclass: 1,
              interfaceProtocol: 2, endpoints: [],
              // After the last setting, where devices put it.
              extra: target == count - 1 ? functional : [])
          })
      ]
    }
  }

  /// The device changes mode by itself, as one that detaches without a
  /// reset does; the test unplugs and plugs it around this.
  public func switchMode(to mode: Mode) {
    self.mode = mode
    state = mode == .runtime ? 0 : 2
    status = 0
    incoming = []
    describe()
  }

  private var target: Int { Int(alternates[0] ?? 0) }
  private var now: UInt64 { clock.microseconds }

  // MARK: The bus

  /// A reset of a device in use moves it between its modes (DFU 1.1
  /// sections 5.1 and 7); the resets of an enumeration find a device
  /// that is not configured and leave its mode alone.
  public override func reset() {
    let inUse = configuration != 0
    super.reset()
    guard inUse else { return }
    switch (mode, state) {
    case (.runtime, 1):
      let waited = (now - detachedAt) / 1000
      if waited <= UInt64(options.detachTimeoutMilliseconds) {
        switchMode(to: .upgrade)
      } else {
        state = 0
      }
    case (.runtime, _):
      state = 0
    case (.upgrade, 8):
      upgrades += 1
      switchMode(to: .runtime)
    case (.upgrade, _):
      // Without a new image the device runs what it has, if it has any.
      if !images[0].isEmpty { switchMode(to: .runtime) } else { switchMode(to: .upgrade) }
    }
  }

  private func fault(_ code: UInt8, _ what: String? = nil) -> SimulatedResponse {
    if let what { noteProtocolError(what) }
    if mode == .upgrade {
      state = 10
      status = code
    }
    return .stall
  }

  /// What time does to the state: a busy device becomes ready by itself.
  private func settleTime() {
    guard now >= busyUntil else { return }
    switch state {
    case 4: state = 3
    case 7:
      manifested = true
      state = options.manifestationTolerant ? 6 : 8
    default: break
    }
  }

  public override func classRequest(_ setup: SimulatedSetup, _ data: [UInt8]) -> SimulatedResponse? {
    guard setup.requestType & 0x7f == 0x21 else { return nil }
    guard setup.index == UInt16(dfuInterface) else {
      noteProtocolError("a DFU request to interface \(setup.index)")
      return .stall
    }
    let input = setup.requestType & 0x80 != 0
    settleTime()
    if state == 4 || state == 7 {
      return fault(0x0f, "request \(setup.request) while the device said it was busy")
    }
    if state == 8 { return .stall }
    switch (setup.request, input) {
    case (0, false): return detach(setup)
    case (1, false): return download(setup, data)
    case (2, true): return upload(setup)
    case (3, true): return getStatus(setup)
    case (4, false):
      guard state == 10 else { return fault(0x0f, "DFU_CLRSTATUS in state \(state)") }
      state = 2
      status = 0
      return .ack
    case (5, true):
      return .data([state])
    case (6, false):
      guard [2, 3, 5, 6, 9].contains(state) else { return fault(0x0f, "DFU_ABORT in state \(state)") }
      aborts += 1
      state = 2
      incoming = []
      return .ack
    default:
      return fault(0x0f, "DFU request \(setup.request) the class does not define")
    }
  }

  private func detach(_ setup: SimulatedSetup) -> SimulatedResponse {
    guard mode == .runtime, state == 0 else { return fault(0x0f, "DFU_DETACH in state \(state)") }
    detaches += 1
    state = 1
    detachedAt = now
    return .ack
  }

  private func getStatus(_ setup: SimulatedSetup) -> SimulatedResponse {
    if mode == .runtime, !options.runtimeStatus { return .stall }
    guard setup.length == 6, setup.value == 0 else {
      return fault(0x0f, "a DFU_GETSTATUS the class does not define")
    }
    statusRequests += 1
    var poll: UInt32 = 0
    switch state {
    case 3:
      if now < busyUntil {
        state = 4
        poll = UInt32((busyUntil - now + 999) / 1000)
      } else if pendingStatus != 0 {
        state = 10
        status = pendingStatus
        pendingStatus = 0
      } else {
        state = 5
      }
    case 6:
      if manifested {
        state = 2
      } else if let code = failManifest {
        state = 10
        status = code
      } else {
        images[target] = incoming
        incoming = []
        state = 7
        busyUntil = now + UInt64(options.manifestMilliseconds) * 1000
        poll = options.manifestMilliseconds
        if options.manifestMilliseconds == 0 { settleTime() }
      }
    default: break
    }
    return .data([
      status, UInt8(poll & 0xff), UInt8(poll >> 8 & 0xff), UInt8(poll >> 16 & 0xff), state, 0,
    ])
  }

  private func download(_ setup: SimulatedSetup, _ data: [UInt8]) -> SimulatedResponse {
    guard mode == .upgrade, options.canDownload else {
      return fault(0x0f, "DFU_DNLOAD to a device that takes none")
    }
    if stallNextDownload {
      stallNextDownload = false
      return fault(0x0f)
    }
    guard Int(setup.length) <= Int(options.transferBytes) else {
      return fault(0x0f, "a block of \(setup.length) bytes, more than wTransferSize")
    }
    switch state {
    case 2:
      guard setup.length > 0 else { return fault(0x0f, "an image without bytes") }
      incoming = []
      nextBlock = 0
      blocksOfImage = 0
      manifested = false
    case 5:
      if setup.length == 0 {
        state = 6
        return .ack
      }
    default:
      return fault(0x0f, "DFU_DNLOAD in state \(state)")
    }
    if setup.value != nextBlock {
      noteProtocolError("block \(setup.value) where block \(nextBlock) was due")
    }
    nextBlock &+= 1
    guard incoming.count + data.count <= options.capacity else { return fault(0x08) }
    incoming += data
    blocksTaken += 1
    if let failure = failBlock, failure.block == blocksOfImage {
      pendingStatus = failure.status
      failBlock = nil
    }
    blocksOfImage += 1
    state = 3
    busyUntil = now + UInt64(options.blockMilliseconds) * 1000
    return .ack
  }

  private func upload(_ setup: SimulatedSetup) -> SimulatedResponse {
    guard mode == .upgrade, options.canUpload else {
      return fault(0x0f, "DFU_UPLOAD from a device that gives none")
    }
    switch state {
    case 2:
      uploadAt = 0
      nextBlock = 0
    case 9: break
    default: return fault(0x0f, "DFU_UPLOAD in state \(state)")
    }
    if setup.value != nextBlock {
      noteProtocolError("block \(setup.value) where block \(nextBlock) was due")
    }
    nextBlock &+= 1
    let image = images[target]
    let count = min(Int(setup.length), Int(options.transferBytes), image.count - uploadAt)
    let bytes = Array(image[uploadAt..<uploadAt + count])
    uploadAt += count
    state = count < Int(setup.length) ? 2 : 9
    return .data(bytes)
  }
}
