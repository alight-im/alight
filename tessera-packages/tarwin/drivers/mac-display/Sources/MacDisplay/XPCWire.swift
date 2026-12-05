import Dispatch
import HostedDeviceWire
import HostedMetalGPU
import IOSurface
import Metal
import XPC

/// Exact XPC dictionary codec for the hosted scanout boundary. The peer that
/// accepted and authenticated the connection owns connection policy; this wire
/// validates only the display messages carried on it.
enum MacDisplayXPCWire {
  enum Kind: UInt64 {
    case frame = 1
    case presentation = 2
    case mode = 3
    case removal = 4
    case timing = 5
    case generationSeed = 6
  }

  enum Message {
    case frame(HostedOutputFrame)
    case presentation(HostedPresentation)
    case mode(HostedOutputMode)
    case removal(output: UInt64, generation: UInt64)
    case timing(MacDisplayTiming)
    case generationSeed(output: UInt64, seed: UInt64)
  }

  private static let versionKey = "tw.display.version"
  private static let kindKey = "tw.display.kind"
  private static let outputKey = "tw.display.output"
  private static let generationKey = "tw.display.generation"
  private static let serialKey = "tw.display.serial"
  private static let surfaceKey = "tw.display.surface"
  private static let resultKey = "tw.display.result"
  private static let timeKey = "tw.display.time"
  private static let widthKey = "tw.display.width"
  private static let heightKey = "tw.display.height"
  private static let scaleKey = "tw.display.scale"
  private static let refreshKey = "tw.display.refresh"
  private static let deadlineKey = "tw.display.deadline"
  private static let targetKey = "tw.display.target"
  private static let seedKey = "tw.display.seed"

  private static func integer(_ message: xpc_object_t, _ key: String) -> UInt64? {
    guard let value = xpc_dictionary_get_value(message, key), xpc_get_type(value) == XPC_TYPE_UINT64
    else { return nil }
    return xpc_uint64_get_value(value)
  }

  private static func double(_ message: xpc_object_t, _ key: String) -> Double? {
    guard let value = xpc_dictionary_get_value(message, key), xpc_get_type(value) == XPC_TYPE_DOUBLE
    else { return nil }
    return xpc_double_get_value(value)
  }

  private static func message(_ kind: Kind) -> xpc_object_t {
    let message = xpc_dictionary_create(nil, nil, 0)
    xpc_dictionary_set_uint64(message, versionKey, 1)
    xpc_dictionary_set_uint64(message, kindKey, kind.rawValue)
    return message
  }

  private static func setIdentity(_ id: HostedFrameID, on message: xpc_object_t) {
    xpc_dictionary_set_uint64(message, outputKey, id.output)
    xpc_dictionary_set_uint64(message, generationKey, id.generation)
    xpc_dictionary_set_uint64(message, serialKey, id.serial)
  }

  private static func identity(from message: xpc_object_t) -> HostedFrameID? {
    guard let output = integer(message, outputKey), let generation = integer(message, generationKey),
      let serial = integer(message, serialKey), output != 0, generation != 0, serial != 0
    else { return nil }
    return HostedFrameID(output: output, generation: generation, serial: serial)
  }

  private static func validScanoutSurface(_ surface: IOSurface) -> Bool {
    (1...16384).contains(surface.width) && (1...16384).contains(surface.height)
      && surface.pixelFormat == 0x42475241 && surface.planeCount == 0
      && surface.bytesPerElement == 4 && surface.bytesPerRow >= surface.width * 4
      && surface.bytesPerRow <= surface.allocationSize / surface.height
  }

  static func frameMessage(_ frame: HostedOutputFrame) -> xpc_object_t? {
    guard frame.id.output != 0, frame.id.generation != 0, frame.id.serial != 0,
      validScanoutSurface(frame.surface)
    else { return nil }
    let object = IOSurfaceCreateXPCObject(frame.surface)
    let message = message(.frame)
    setIdentity(frame.id, on: message)
    xpc_dictionary_set_value(message, surfaceKey, object)
    return message
  }

  static func presentationMessage(_ result: HostedPresentation) -> xpc_object_t? {
    let message = message(.presentation)
    switch result {
    case .presented(let id, let time):
      guard id.output != 0, id.generation != 0, id.serial != 0, time.isFinite, time > 0
      else { return nil }
      setIdentity(id, on: message)
      xpc_dictionary_set_uint64(message, resultKey, 1)
      xpc_dictionary_set_double(message, timeKey, time)
    case .discarded(let id):
      guard id.output != 0, id.generation != 0, id.serial != 0 else { return nil }
      setIdentity(id, on: message)
      xpc_dictionary_set_uint64(message, resultKey, 2)
    }
    return message
  }

  static func modeMessage(_ mode: HostedOutputMode) -> xpc_object_t {
    let message = message(.mode)
    xpc_dictionary_set_uint64(message, outputKey, mode.output)
    xpc_dictionary_set_uint64(message, generationKey, mode.generation)
    xpc_dictionary_set_uint64(message, widthKey, UInt64(mode.width))
    xpc_dictionary_set_uint64(message, heightKey, UInt64(mode.height))
    xpc_dictionary_set_double(message, scaleKey, mode.scale)
    xpc_dictionary_set_uint64(message, refreshKey, UInt64(mode.refreshHz))
    return message
  }

  static func removalMessage(output: UInt64, generation: UInt64) -> xpc_object_t? {
    guard output != 0, generation != 0 else { return nil }
    let message = message(.removal)
    xpc_dictionary_set_uint64(message, outputKey, output)
    xpc_dictionary_set_uint64(message, generationKey, generation)
    return message
  }

  static func timingMessage(_ timing: MacDisplayTiming) -> xpc_object_t? {
    guard timing.output != 0, timing.generation != 0, timing.deadline != 0,
      timing.targetPresentation >= timing.deadline
    else { return nil }
    let message = message(.timing)
    xpc_dictionary_set_uint64(message, outputKey, timing.output)
    xpc_dictionary_set_uint64(message, generationKey, timing.generation)
    xpc_dictionary_set_uint64(message, deadlineKey, timing.deadline)
    xpc_dictionary_set_uint64(message, targetKey, timing.targetPresentation)
    return message
  }

  static func generationSeedMessage(output: UInt64, seed: UInt64) -> xpc_object_t? {
    guard output != 0 else { return nil }
    let message = message(.generationSeed)
    xpc_dictionary_set_uint64(message, outputKey, output)
    xpc_dictionary_set_uint64(message, seedKey, seed)
    return message
  }

  private static func frame(from message: xpc_object_t) -> HostedOutputFrame? {
    guard let id = identity(from: message),
      let object = xpc_dictionary_get_value(message, surfaceKey),
      let reference = IOSurfaceLookupFromXPCObject(object)
    else { return nil }
    let surface = reference as IOSurface
    guard validScanoutSurface(surface) else { return nil }
    return HostedOutputFrame(id: id, surface: surface)
  }

  private static func presentation(from message: xpc_object_t) -> HostedPresentation? {
    guard let id = identity(from: message), let result = integer(message, resultKey) else { return nil }
    switch result {
    case 1:
      guard let time = double(message, timeKey), time.isFinite, time > 0 else { return nil }
      return .presented(id, time: time)
    case 2:
      return .discarded(id)
    default:
      return nil
    }
  }

  private static func mode(from message: xpc_object_t) -> HostedOutputMode? {
    guard let output = integer(message, outputKey), let generation = integer(message, generationKey),
      let widthValue = integer(message, widthKey), let heightValue = integer(message, heightKey),
      let scale = double(message, scaleKey), let refreshValue = integer(message, refreshKey),
      let width = Int(exactly: widthValue), let height = Int(exactly: heightValue),
      let refresh = Int(exactly: refreshValue)
    else { return nil }
    return HostedOutputMode(
      output: output, generation: generation, width: width, height: height, scale: scale,
      refreshHz: refresh)
  }

  static func decode(_ object: xpc_object_t) -> Message? {
    guard xpc_get_type(object) == XPC_TYPE_DICTIONARY, integer(object, versionKey) == 1,
      let rawKind = integer(object, kindKey), let kind = Kind(rawValue: rawKind)
    else { return nil }
    switch kind {
    case .frame:
      guard let frame = frame(from: object) else { return nil }
      return .frame(frame)
    case .presentation:
      guard let presentation = presentation(from: object) else { return nil }
      return .presentation(presentation)
    case .mode:
      guard let mode = mode(from: object) else { return nil }
      return .mode(mode)
    case .removal:
      guard let output = integer(object, outputKey), let generation = integer(object, generationKey),
        output != 0, generation != 0
      else { return nil }
      return .removal(output: output, generation: generation)
    case .timing:
      guard let output = integer(object, outputKey), let generation = integer(object, generationKey),
        let deadline = integer(object, deadlineKey), let target = integer(object, targetKey),
        output != 0, generation != 0, deadline != 0, target >= deadline
      else { return nil }
      return .timing(MacDisplayTiming(
        output: output, generation: generation, deadline: deadline, targetPresentation: target))
    case .generationSeed:
      guard let output = integer(object, outputKey), let seed = integer(object, seedKey), output != 0
      else { return nil }
      return .generationSeed(output: output, seed: seed)
    }
  }
}

/// One authenticated cross-process display peer. Supply the connection before
/// activating it, install this peer's handlers through the bindings below, then
/// let the binding start the connection. Malformed dictionaries are dropped
/// before touching display or GPU state; XPC transport errors are connection
/// policy and remain the host's restart evidence.
public final class MacDisplayXPCPeer: @unchecked Sendable {
  public var onFrame: ((HostedOutputFrame) -> Void)?
  public var onPresentation: ((HostedPresentation) -> Void)?
  public var onMode: ((HostedOutputMode) -> Void)?
  public var onRemoval: ((UInt64, UInt64) -> Void)?
  public var onTiming: ((MacDisplayTiming) -> Void)?
  public var onGenerationSeed: ((UInt64, UInt64) -> Void)?
  public var onInvalidMessage: (() -> Void)?
  public var onConnectionError: ((xpc_object_t) -> Void)?

  private let connection: xpc_connection_t
  private let queue = DispatchQueue(label: "tarwin.display.xpc.receive", qos: .userInteractive)
  private var started = false

  /// Construct a display peer only after XPC accepts the peer code-signing
  /// requirement. As with the shared device channel, failure is fail-closed:
  /// no object exists and the caller must not treat the connection as trusted.
  public convenience init?(connection: xpc_connection_t, requiring requirement: HostedXPCPeerRequirement) {
    guard requirement.apply(to: connection) else { return nil }
    self.init(connection: connection)
  }

  public init(connection: xpc_connection_t) {
    self.connection = connection
    xpc_connection_set_target_queue(connection, queue)
    xpc_connection_set_event_handler(connection) { [weak self] event in
      guard let self else { return }
      guard xpc_get_type(event) == XPC_TYPE_DICTIONARY,
        let message = MacDisplayXPCWire.decode(event)
      else {
        if xpc_get_type(event) == XPC_TYPE_DICTIONARY {
          self.onInvalidMessage?()
        } else if xpc_get_type(event) == XPC_TYPE_ERROR {
          self.onConnectionError?(event)
        }
        return
      }
      switch message {
      case .frame(let frame): self.onFrame?(frame)
      case .presentation(let presentation): self.onPresentation?(presentation)
      case .mode(let mode): self.onMode?(mode)
      case .removal(let output, let generation): self.onRemoval?(output, generation)
      case .timing(let timing): self.onTiming?(timing)
      case .generationSeed(let output, let seed): self.onGenerationSeed?(output, seed)
      }
    }
  }

  public func start() {
    guard !started else { return }
    started = true
    xpc_connection_resume(connection)
  }

  @discardableResult
  public func send(frame: HostedOutputFrame) -> Bool {
    guard let message = MacDisplayXPCWire.frameMessage(frame) else { return false }
    xpc_connection_send_message(connection, message)
    return true
  }

  @discardableResult
  public func send(presentation: HostedPresentation) -> Bool {
    guard let message = MacDisplayXPCWire.presentationMessage(presentation) else { return false }
    xpc_connection_send_message(connection, message)
    return true
  }

  @discardableResult
  public func send(mode: HostedOutputMode) -> Bool {
    xpc_connection_send_message(connection, MacDisplayXPCWire.modeMessage(mode))
    return true
  }

  @discardableResult
  public func sendRemoval(output: UInt64, generation: UInt64) -> Bool {
    guard let message = MacDisplayXPCWire.removalMessage(output: output, generation: generation)
    else { return false }
    xpc_connection_send_message(connection, message)
    return true
  }

  @discardableResult
  public func send(timing: MacDisplayTiming) -> Bool {
    guard let message = MacDisplayXPCWire.timingMessage(timing) else { return false }
    xpc_connection_send_message(connection, message)
    return true
  }

  @discardableResult
  public func sendGenerationSeed(output: UInt64, seed: UInt64) -> Bool {
    guard let message = MacDisplayXPCWire.generationSeedMessage(output: output, seed: seed)
    else { return false }
    xpc_connection_send_message(connection, message)
    return true
  }

  public func close() { xpc_connection_cancel(connection) }
}

/// Scanout-side end of the cross-process display transport. It is the
/// `MacDisplayTransport` for output objects in the window-server process and
/// consumes completed frames arriving from the driver process. Duplicate frame
/// identities are dropped without an acknowledgement: because the duplicate is
/// indistinguishable from the frame already using that backing, acknowledging
/// it could release live scanout storage.
@MainActor
public final class MacDisplayXPCScanoutTransport: MacDisplayTransport, MacDisplayOutputGenerationSource,
  MacDisplayOutputRegistry
{
  private final class OutputReference {
    weak var value: MacDisplayOutput?
    init(_ value: MacDisplayOutput) { self.value = value }
  }

  public let peer: MacDisplayXPCPeer
  private var outputs: [UInt64: OutputReference] = [:]
  private var generationSeeds: [UInt64: UInt64] = [:]

  public init(peer: MacDisplayXPCPeer) {
    self.peer = peer
    peer.onFrame = { [weak self] frame in
      Task { @MainActor [weak self] in self?.receiveFrame(frame) }
    }
    peer.onGenerationSeed = { [weak self] output, seed in
      Task { @MainActor [weak self] in self?.receiveGenerationSeed(output: output, seed: seed) }
    }
    peer.start()
  }

  public convenience init(connection: xpc_connection_t) {
    self.init(peer: MacDisplayXPCPeer(connection: connection))
  }

  public func makeOutput(id: UInt64, device: any MTLDevice) -> MacDisplayOutput? {
    MacDisplayOutput(
      id: id, device: device, transport: self,
      initialGeneration: requiredInitialGeneration(forOutput: id))
  }

  public func requiredInitialGeneration(forOutput output: UInt64) -> UInt64 {
    generationSeeds[output] ?? 0
  }

  public func modeChanged(_ mode: HostedOutputMode) { peer.send(mode: mode) }

  public func outputRemoved(_ output: UInt64, generation: UInt64) {
    peer.sendRemoval(output: output, generation: generation)
  }

  public func timing(_ update: MacDisplayTiming) { peer.send(timing: update) }

  public func presentationFinished(_ result: HostedPresentation) { peer.send(presentation: result) }

  func registerOutput(_ output: MacDisplayOutput) {
    outputs[output.id] = OutputReference(output)
  }

  private func liveOutput(for id: UInt64) -> MacDisplayOutput? {
    guard let reference = outputs[id] else { return nil }
    if let output = reference.value { return output }
    outputs.removeValue(forKey: id)
    return nil
  }

  private func receiveFrame(_ frame: HostedOutputFrame) {
    guard let output = liveOutput(for: frame.id.output) else {
      peer.send(presentation: .discarded(frame.id))
      return
    }
    if output.receiveForTransport(frame) == .rejected {
      peer.send(presentation: .discarded(frame.id))
    }
  }

  private func receiveGenerationSeed(output id: UInt64, seed: UInt64) {
    generationSeeds[id] = max(generationSeeds[id] ?? 0, seed)
    guard let output = liveOutput(for: id), seed >= output.generation else { return }
    output.reseedForTransport(minimumGeneration: seed)
  }
}

/// Driver-process end of the cross-process display transport. It consumes
/// trusted scanout lifecycle and presentation acknowledgements and sends one
/// collected GPU copy as a frame message. If a frame cannot even be encoded,
/// it is discarded locally so its backing and producer references drain.
@MainActor
public final class MacDisplayXPCGPUTransport: MacDisplayOutputGenerationSource {
  public let gpu: HostedMetalGPU
  public let compositor: UInt64
  public let peer: MacDisplayXPCPeer
  public var timingHandler: MacDisplayTimingHandler?
  public var presentationHandler: MacDisplayPresentationHandler?
  public var connectionErrorHandler: (() -> Void)?

  private var modes: [UInt64: HostedOutputMode] = [:]
  private var offered: [UInt64: HostedFrameID] = [:]

  public init?(gpu: HostedMetalGPU, compositor: UInt64, peer: MacDisplayXPCPeer) {
    guard compositor != 0 else { return nil }
    self.gpu = gpu
    self.compositor = compositor
    self.peer = peer
    peer.onMode = { [weak self] mode in
      Task { @MainActor [weak self] in self?.receiveMode(mode) }
    }
    peer.onRemoval = { [weak self] output, generation in
      Task { @MainActor [weak self] in self?.receiveRemoval(output: output, generation: generation) }
    }
    peer.onTiming = { [weak self] timing in
      Task { @MainActor [weak self] in self?.timingHandler?(timing) }
    }
    peer.onPresentation = { [weak self] presentation in
      Task { @MainActor [weak self] in self?.receivePresentation(presentation) }
    }
    peer.onConnectionError = { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.connectionFailed()
        self?.connectionErrorHandler?()
      }
    }
    peer.start()
  }

  public convenience init?(gpu: HostedMetalGPU, compositor: UInt64, connection: xpc_connection_t) {
    self.init(gpu: gpu, compositor: compositor, peer: MacDisplayXPCPeer(connection: connection))
  }

  public func requiredInitialGeneration(forOutput output: UInt64) -> UInt64 {
    gpu.requiredInitialGeneration(output: output)
  }

  public func mode(forOutput output: UInt64) -> HostedOutputMode? { modes[output] }

  /// Collect one finished copy and transmit it to the scanout peer. Producer
  /// and import receipts are returned whether or not frame encoding succeeded.
  @discardableResult
  public func offerCompletedFrame(output id: UInt64) -> HostedCompositionResult? {
    guard let result = gpu.collect(output: id) else { return nil }
    if let frame = result.frame {
      if peer.send(frame: frame) {
        offered[frame.id.output] = frame.id
      } else {
        receivePresentation(.discarded(frame.id))
      }
    }
    return result
  }

  private func receiveMode(_ mode: HostedOutputMode) {
    if gpu.configure(mode, compositor: compositor) {
      modes[mode.output] = mode
    } else {
      peer.sendGenerationSeed(
        output: mode.output, seed: gpu.requiredInitialGeneration(output: mode.output))
    }
  }

  private func receiveRemoval(output: UInt64, generation: UInt64) {
    guard gpu.removeOutput(output, generation: generation) else { return }
    modes.removeValue(forKey: output)
  }

  private func receivePresentation(_ result: HostedPresentation) {
    let id: HostedFrameID
    switch result {
    case .presented(let frame, _), .discarded(let frame): id = frame
    }
    let accepted = gpu.finishPresentation(result)
    if accepted { offered.removeValue(forKey: id.output) }
    presentationHandler?(result, accepted)
  }

  /// A lost connection can never supply the outstanding acknowledgements.
  /// Discard only the frames this transport had successfully offered so their
  /// output backing, producer references and hit maps drain at the GPU.
  private func connectionFailed() {
    let outstanding = offered.values.sorted {
      if $0.output != $1.output { return $0.output < $1.output }
      if $0.generation != $1.generation { return $0.generation < $1.generation }
      return $0.serial < $1.serial
    }
    offered.removeAll()
    for id in outstanding {
      let result = HostedPresentation.discarded(id)
      let accepted = gpu.finishPresentation(result)
      presentationHandler?(result, accepted)
    }
  }
}
