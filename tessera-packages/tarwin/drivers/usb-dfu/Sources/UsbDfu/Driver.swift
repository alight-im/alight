import FirmwareUpdateDevice
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbHostDriver

// The USB DFU 1.1 class driver (DeviceKit.md sections 15 and 17.4). It
// holds a `UsbDevice` session on one DFU interface and carries the
// `FirmwareUpdate` operations to it: asking a running device into its
// upgrade mode, writing an image block by block and having the device
// make it its own, reading an image back.
//
// Nothing here waits. Every USB request is a record on the session's ring
// and every step continues from its completion; where the device says how
// long it needs (bwPollTimeout) the driver asks to be called again after
// that long (`UsbDfuService.wait`, `deadlinePassed()`). One request is on
// the bus at a time, as the class has it.

public struct UsbDfuConfiguration: Equatable, Sendable {
  /// The most bytes sent or asked for in one request; the device's
  /// wTransferSize when that is less.
  public var blockBytes = 4096
  /// Bytes of an image kept ahead of the device, and bytes read from it
  /// kept for the client.
  public var bufferBytes = 65536
  /// How often the device may answer that it is still busy with one block
  /// before the driver gives the operation up.
  public var pollLimit = 4096
  /// How often the driver tries to bring the device back to its idle
  /// state before it gives the function up.
  public var settleLimit = 8
  public init() {}
}

public enum UsbDfuEvent: Equatable, Sendable {
  /// The interface answered and takes operations.
  case ready
  /// The driver gave up on the function; `service()` does nothing more.
  case failed(DriverError)
  case removed
}

public struct UsbDfuService: Sendable {
  public var events: [UsbDfuEvent] = []
  /// Requests were put on the USB ring while the host had declared itself
  /// idle there: tell it (`UsbDeviceEndpoint.requestsWaiting`).
  public var notifyHost = false
  /// The state moved, or `write` or `read` has something new to offer.
  public var notifyClient = false
  /// Call `deadlinePassed()` after this many milliseconds, not sooner.
  public var wait: UInt32?
  public init() {}
}

public final class UsbDfuDriver {
  public enum State: Equatable, Sendable { case idle, starting, ready, failed, removed }

  /// The driver's entry for its package manifest (DeviceKit.md A.1): a
  /// generic class driver matching DFU interfaces, which a vendor's
  /// updater outranks.
  public static let manifestEntry = DriverManifestEntry(
    name: "UsbDfu", executable: "UsbDfu.Main",
    matchDictionaries: [
      MatchDictionary(
        forms: [
          ("usb.interfaceClass", .scalar(.u64(UInt64(UsbDfuFunction.interfaceClass)))),
          ("usb.interfaceSubclass", .scalar(.u64(UInt64(UsbDfuFunction.interfaceSubclass)))),
        ], score: 400)!
    ],
    familiesOffered: [FirmwareUpdateFamily.familyName],
    familiesUsed: [UsbDeviceFamily.familyName],
    power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: []))

  public let function: UsbDfuFunction
  public let configuration: UsbDfuConfiguration
  /// Bytes of one block.
  public let blockBytes: Int
  public private(set) var state = State.idle
  public private(set) var phase = FirmwareUpdatePhase.idle
  public private(set) var bytesAccepted: UInt64 = 0
  public private(set) var bytesWritten: UInt64 = 0
  public private(set) var bytesExpected: UInt64 = 0
  public private(set) var bytesRead: UInt64 = 0
  /// The device's last answer to DFU_GETSTATUS.
  public private(set) var lastStatus: UsbDfuStatus?

  /// How large the session's transfer region has to be for `function`.
  public static func regionBytes(function: UsbDfuFunction, configuration: UsbDfuConfiguration)
    -> Int
  {
    block(function, configuration) + statusBytes
  }
  private static func block(_ function: UsbDfuFunction, _ configuration: UsbDfuConfiguration)
    -> Int
  {
    min(function.transferBytes, configuration.blockBytes, 0xffff)
  }
  private static let statusBytes = 8

  private var client: UsbDeviceRingClient
  private let region: UsbTransferRegion

  // MARK: The request on the bus

  private enum Request {
    case control(UsbSetup, offset: UInt32, length: UInt16)
    case setInterface(UInt8)
    case reset
  }
  /// What the request on the bus is for.
  private enum Step: Equatable {
    case startStatus
    case detach, reset
    case select
    case download(Int), downloadStatus
    case commit, manifestStatus
    case upload
    /// After a request the device stalled: why it did.
    case errorStatus
    case settleStatus, settleClear, settleAbort
  }
  private var step: Step?
  /// The request the USB ring had no room for.
  private var unsent: Request?
  /// The status request to send when the time the device asked for has
  /// passed.
  private var waiting: Step?
  private static let tag: UInt64 = 1

  // MARK: The operation

  /// Bytes taken from the client that the device does not have, from
  /// `pendingHead`.
  private var pending: [UInt8] = []
  private var pendingHead = 0
  /// Bytes the device gave that the client has not taken, from `readHead`.
  private var readBytes: [UInt8] = []
  private var readHead = 0
  private var target: UInt8 = 0
  private var block: UInt16 = 0
  private var polls = 0
  /// The device acknowledged the request that ends the image.
  private var commitTaken = false
  private var cancelWanted = false
  /// What the phase becomes once the device is idle again.
  private var outcome: FirmwareUpdatePhase?
  private var settles = 0
  /// Whether operations are held back (the device is to be suspended).
  public private(set) var quiet = false

  /// Whether a request is on the bus or the device is being waited for.
  public var isBusy: Bool { step != nil || waiting != nil || unsent != nil }
  /// Whether an operation is under way.
  public var isOperating: Bool {
    switch phase {
    case .entering, .writing, .committing, .reading: return true
    case .idle, .written, .readFinished, .failed: return isBusy
    }
  }

  /// `client` and `region` are the driver's ends of a `UsbDevice` session
  /// whose scope holds the function's interface, the region at least
  /// `regionBytes(function:configuration:)` long.
  public init?(
    function: UsbDfuFunction, configuration: UsbDfuConfiguration = UsbDfuConfiguration(),
    client: consuming UsbDeviceRingClient, region: UsbTransferRegion
  ) {
    let block = Self.block(function, configuration)
    guard block >= 1, configuration.bufferBytes >= block, configuration.pollLimit >= 1,
      configuration.settleLimit >= 1,
      region.count >= Self.regionBytes(function: function, configuration: configuration)
    else { return nil }
    self.function = function
    self.configuration = configuration
    self.client = client
    self.region = region
    blockBytes = block
  }

  // MARK: Entry points

  /// Begins bringing the function up; `ready` follows from `service()`.
  public func start() -> UsbDfuService {
    var result = UsbDfuService()
    guard state == .idle else { return result }
    state = .starting
    sendStatus(.startStatus)
    flush(&result)
    return result
  }

  /// One turn: takes what the USB host completed and goes on from it.
  public func service() -> UsbDfuService {
    var result = UsbDfuService()
    guard state != .idle else { return result }
    flush(&result)
    while state != .failed, state != .removed {
      let (completion, ringStep) = client.next()
      guard let completion else {
        if ringStep != .wait { fail(.hardware(0, "the USB host's ring is broken"), &result) }
        break
      }
      handle(completion, &result)
    }
    advance(&result)
    flush(&result)
    return result
  }

  /// The time `UsbDfuService.wait` asked for has passed.
  public func deadlinePassed() -> UsbDfuService {
    var result = UsbDfuService()
    guard state == .starting || state == .ready, let next = waiting else { return result }
    waiting = nil
    sendStatus(next)
    flush(&result)
    return result
  }

  /// The device left the bus (its node is removed). A session with
  /// nothing on the bus is not told otherwise.
  public func deviceLeft() -> UsbDfuService {
    var result = UsbDfuService()
    guard state != .idle else { return result }
    fail(.deviceRemoved, &result)
    return result
  }

  /// Holds operations back, as before the device is suspended. False, and
  /// nothing changes, while an operation is under way: an update is not
  /// interrupted to save power.
  public func quiesce() -> Bool {
    guard state == .ready, !isOperating else { return false }
    quiet = true
    return true
  }

  public func unquiesce() { quiet = false }

  // MARK: FirmwareUpdate

  /// Whether a new operation may begin.
  private func free() -> Result<Void, DriverError> {
    switch state {
    case .removed: return .failure(.deviceRemoved)
    case .failed: return .failure(.deviceNotResponding)
    case .idle, .starting: return .failure(.invalidRequest("the function is not ready"))
    case .ready: break
    }
    if quiet { return .failure(.invalidRequest("the device is suspended")) }
    if isOperating { return .failure(.invalidRequest("an operation is under way")) }
    return .success(())
  }

  private func clear() {
    pending = []
    pendingHead = 0
    readBytes = []
    readHead = 0
    bytesAccepted = 0
    bytesWritten = 0
    bytesExpected = 0
    bytesRead = 0
    block = 0
    polls = 0
    commitTaken = false
    cancelWanted = false
    outcome = nil
    settles = 0
  }

  /// DFU_DETACH, and the reset that has the device come back in its
  /// upgrade mode (DFU 1.1 section 5.1).
  public func prepare(_ result: inout UsbDfuService) -> Result<Void, DriverError> {
    if case .failure(let error) = free() { return .failure(error) }
    guard function.mode == .runtime else {
      return .failure(.invalidRequest("the device is in its update mode"))
    }
    clear()
    phase = .entering
    result.notifyClient = true
    send(.detach, request: 0, value: function.detachTimeoutMilliseconds)
    flush(&result)
    return .success(())
  }

  public func beginWrite(target: UInt8, bytes: UInt64, _ result: inout UsbDfuService)
    -> Result<Void, DriverError>
  {
    if case .failure(let error) = free() { return .failure(error) }
    guard function.mode == .upgrade else {
      return .failure(.invalidRequest("the device is not in its update mode"))
    }
    guard function.canDownload else { return .failure(.unsupported("the device takes no image")) }
    guard Int(target) < function.settings.count else {
      return .failure(.invalidRequest("the device has no such target"))
    }
    guard bytes > 0 else { return .failure(.invalidRequest("an image has bytes")) }
    clear()
    self.target = target
    bytesExpected = bytes
    phase = .writing
    result.notifyClient = true
    select()
    flush(&result)
    return .success(())
  }

  public func write(_ bytes: [UInt8], _ result: inout UsbDfuService) -> Result<Int, DriverError> {
    switch state {
    case .removed: return .failure(.deviceRemoved)
    case .failed: return .failure(.deviceNotResponding)
    default: break
    }
    guard phase == .writing, !cancelWanted, outcome == nil else {
      return .failure(.invalidRequest("no image is being written"))
    }
    let room = configuration.bufferBytes - (pending.count - pendingHead)
    let left = bytesExpected - bytesAccepted
    let count = Int(min(UInt64(max(0, min(room, bytes.count))), left))
    if count > 0 {
      if pendingHead > 0 {
        pending.removeFirst(pendingHead)
        pendingHead = 0
      }
      pending += bytes[..<count]
      bytesAccepted += UInt64(count)
      advance(&result)
      flush(&result)
    }
    return .success(count)
  }

  public func beginRead(target: UInt8, _ result: inout UsbDfuService) -> Result<Void, DriverError> {
    if case .failure(let error) = free() { return .failure(error) }
    guard function.mode == .upgrade else {
      return .failure(.invalidRequest("the device is not in its update mode"))
    }
    guard function.canUpload else { return .failure(.unsupported("the device gives no image")) }
    guard Int(target) < function.settings.count else {
      return .failure(.invalidRequest("the device has no such target"))
    }
    clear()
    self.target = target
    phase = .reading
    result.notifyClient = true
    select()
    flush(&result)
    return .success(())
  }

  public func read(atMost: Int, _ result: inout UsbDfuService) -> Result<[UInt8], DriverError> {
    guard phase == .reading || phase == .readFinished else {
      switch state {
      case .removed: return .failure(.deviceRemoved)
      case .failed: return .failure(.deviceNotResponding)
      default: return .failure(.invalidRequest("no image is being read"))
      }
    }
    let count = max(0, min(atMost, readBytes.count - readHead))
    let bytes = Array(readBytes[readHead..<readHead + count])
    readHead += count
    if readHead == readBytes.count {
      readBytes.removeAll(keepingCapacity: true)
      readHead = 0
    }
    if count > 0 {
      advance(&result)
      flush(&result)
    }
    return .success(bytes)
  }

  public func cancel(_ result: inout UsbDfuService) -> Result<Void, DriverError> {
    switch state {
    case .removed: return .failure(.deviceRemoved)
    case .failed: return .failure(.deviceNotResponding)
    default: break
    }
    switch phase {
    case .writing where !commitTaken && step != .commit, .reading: break
    case .committing, .writing:
      return .failure(.invalidRequest("an image being committed cannot be given up"))
    default: return .failure(.invalidRequest("no operation is under way"))
    }
    guard !cancelWanted, outcome == nil else { return .success(()) }
    cancelWanted = true
    // A request on the bus is answered first; so is a wait the device
    // asked for, which it would take an early request amiss.
    if step == nil, waiting == nil, unsent == nil { settle(as: .idle) }
    flush(&result)
    return .success(())
  }

  // MARK: Sending requests

  private func send(_ purpose: Step, request: UInt8, value: UInt16 = 0, output: Int = 0) {
    step = purpose
    unsent = .control(
      UsbSetup(requestType: 0x21, request: request, value: value, index: UInt16(function.interface)),
      offset: 0, length: UInt16(output))
  }

  private func receive(_ purpose: Step, request: UInt8, value: UInt16 = 0, offset: Int, length: Int) {
    step = purpose
    unsent = .control(
      UsbSetup(requestType: 0xa1, request: request, value: value, index: UInt16(function.interface)),
      offset: UInt32(offset), length: UInt16(length))
  }

  /// DFU_GETSTATUS.
  private func sendStatus(_ purpose: Step) {
    receive(purpose, request: 3, offset: blockBytes, length: 6)
  }

  private func sendReset() {
    step = .reset
    unsent = .reset
  }

  private func flush(_ result: inout UsbDfuService) {
    guard let request = unsent, state != .failed, state != .removed else { return }
    let ringStep: RingStep
    switch request {
    case .control(let setup, let offset, let length):
      ringStep = client.control(setup, offset: offset, length: length, tag: Self.tag)
    case .setInterface(let alternate):
      ringStep = client.setInterface(function.interface, alternate: alternate, tag: Self.tag)
    case .reset:
      ringStep = client.reset(tag: Self.tag)
    }
    switch ringStep {
    case .transferred(let notify):
      unsent = nil
      result.notifyHost = result.notifyHost || notify
    case .wait: return
    default: fail(.hardware(0, "the USB host's ring is broken"), &result)
    }
  }

  /// Asks again after the time the device named; at once when it named
  /// none.
  private func poll(_ purpose: Step, after milliseconds: UInt32, _ result: inout UsbDfuService) {
    if milliseconds == 0 {
      sendStatus(purpose)
    } else {
      waiting = purpose
      result.wait = milliseconds
    }
  }

  private func fail(_ error: DriverError, _ result: inout UsbDfuService) {
    guard state != .failed, state != .removed else { return }
    if error == .deviceRemoved {
      state = .removed
      result.events.append(.removed)
      switch phase {
      case .entering: break  // it left as it was asked to
      case .committing where commitTaken && !function.manifestationTolerant:
        // It took the whole image and restarts into it by itself.
        phase = .written(restarts: true)
      case .writing, .committing, .reading: phase = .failed(.transport)
      case .idle, .written, .readFinished, .failed: break
      }
    } else {
      state = .failed
      result.events.append(.failed(error))
      switch phase {
      case .entering, .writing, .committing, .reading: phase = .failed(.transport)
      case .idle, .written, .readFinished, .failed: break
      }
    }
    step = nil
    unsent = nil
    waiting = nil
    outcome = nil
    result.notifyClient = true
  }

  // MARK: Bringing the device to its idle state

  /// Ends the operation: the phase becomes `phase` once the device is in
  /// dfuIDLE again, by whatever its state asks for (DFU 1.1 figure A.1).
  private func settle(as phase: FirmwareUpdatePhase) {
    abandon(as: phase)
    sendStatus(.settleStatus)
  }

  /// Nothing more of the operation leaves for the device.
  private func abandon(as phase: FirmwareUpdatePhase) {
    if outcome == nil { outcome = phase }
    cancelWanted = false
    waiting = nil
    pending = []
    pendingHead = 0
  }

  private func settled(_ result: inout UsbDfuService) {
    settles = 0
    if state == .starting {
      state = .ready
      result.events.append(.ready)
    }
    if let outcome {
      phase = outcome
      self.outcome = nil
    }
    result.notifyClient = true
  }

  private func settleAgain(_ result: inout UsbDfuService) -> Bool {
    settles += 1
    guard settles <= configuration.settleLimit else {
      fail(.deviceNotResponding, &result)
      return false
    }
    return true
  }

  private func settle(on status: UsbDfuStatus?, _ result: inout UsbDfuService) {
    guard let status, let deviceState = status.state else {
      if settleAgain(&result) { sendStatus(.settleStatus) }
      return
    }
    switch deviceState {
    case .idle:
      settled(&result)
    case .error:
      guard settleAgain(&result) else { return }
      // DFU_CLRSTATUS.
      send(.settleClear, request: 4)
    case .downloadBusy, .manifest:
      guard settleAgain(&result) else { return }
      poll(.settleStatus, after: status.pollMilliseconds, &result)
    case .downloadSync, .manifestSync:
      guard settleAgain(&result) else { return }
      sendStatus(.settleStatus)
    case .downloadIdle, .uploadIdle:
      guard settleAgain(&result) else { return }
      // DFU_ABORT.
      send(.settleAbort, request: 6)
    case .manifestWaitReset, .appIdle, .appDetach:
      // Only a reset moves it, and what comes back is another device.
      fail(.unsupported("the device is not in its update mode"), &result)
    }
  }

  // MARK: Completions

  private func status(of completion: UsbRingCompletion) -> UsbDfuStatus? {
    guard completion.status == .completed, completion.transferred >= 6,
      let bytes = region.read(offset: UInt32(blockBytes), count: 6),
      let status = UsbDfuStatus(bytes)
    else { return nil }
    lastStatus = status
    return status
  }

  private func handle(_ completion: UsbRingCompletion, _ result: inout UsbDfuService) {
    guard completion.operation != UsbRingOperation.wokeUp.rawValue else { return }
    guard completion.tag == Self.tag, let done = step else { return }
    step = nil
    if completion.status == .deviceRemoved {
      fail(.deviceRemoved, &result)
      return
    }
    let completed = completion.status == .completed
    switch done {
    case .startStatus:
      let answer = status(of: completion)
      if function.mode == .runtime {
        // Devices that run their firmware often answer no DFU request but
        // DFU_DETACH; the interface is there, and that is enough.
        state = .ready
        result.events.append(.ready)
        result.notifyClient = true
      } else if completed || completion.status == .stalled {
        settle(on: answer, &result)
      } else {
        fail(.deviceNotResponding, &result)
      }

    case .detach:
      guard completed else {
        phase = .failed(completion.status == .stalled ? .device(status: 0x0f) : .transport)
        result.notifyClient = true
        return
      }
      // A device that detaches by itself must not be reset: it leaves
      // when it is ready.
      if !function.willDetach { sendReset() }

    case .reset:
      guard completed else {
        if phase == .entering || phase == .committing { phase = .failed(.transport) }
        result.notifyClient = true
        return
      }
      if phase == .committing {
        phase = .written(restarts: true)
        result.notifyClient = true
      }

    case .select:
      guard completed else {
        phase = .failed(.transport)
        result.notifyClient = true
        return
      }
      if cancelWanted {
        cancelWanted = false
        phase = .idle
        result.notifyClient = true
      }

    case .download(let count):
      if completed {
        polls = 0
        pendingHead += count
        sendStatus(.downloadStatus)
      } else if completion.status == .stalled {
        sendStatus(.errorStatus)
      } else {
        settle(as: .failed(.transport))
      }

    case .downloadStatus:
      guard let answer = status(of: completion) else {
        settle(as: .failed(.transport))
        return
      }
      guard answer.status == 0 else {
        abandon(as: .failed(.device(status: answer.status)))
        settle(on: answer, &result)
        return
      }
      switch answer.state {
      case .downloadIdle:
        bytesWritten = bytesAccepted - UInt64(pending.count - pendingHead)
        block &+= 1
        result.notifyClient = true
        if cancelWanted { settle(as: .idle) }
      case .downloadBusy, .downloadSync:
        polls += 1
        if polls > configuration.pollLimit {
          settle(as: .failed(.transport))
        } else {
          poll(.downloadStatus, after: answer.pollMilliseconds, &result)
        }
      default:
        settle(as: .failed(.transport))
      }

    case .commit:
      if completed {
        commitTaken = true
        polls = 0
        phase = .committing
        result.notifyClient = true
        sendStatus(.manifestStatus)
      } else if completion.status == .stalled {
        sendStatus(.errorStatus)
      } else {
        settle(as: .failed(.transport))
      }

    case .manifestStatus:
      guard let answer = status(of: completion) else {
        // A device that needs a reset to run its image may answer nothing
        // once it has it (DFU 1.1 section 7).
        if function.manifestationTolerant {
          settle(as: .failed(.transport))
        } else {
          sendReset()
        }
        return
      }
      guard answer.status == 0 else {
        abandon(as: .failed(.device(status: answer.status)))
        settle(on: answer, &result)
        return
      }
      switch answer.state {
      case .idle:
        phase = .written(restarts: false)
        result.notifyClient = true
      case .manifestWaitReset:
        sendReset()
      case .manifestSync, .manifest, .downloadBusy:
        polls += 1
        if polls > configuration.pollLimit {
          settle(as: .failed(.transport))
        } else {
          poll(.manifestStatus, after: answer.pollMilliseconds, &result)
        }
      default:
        settle(as: .failed(.transport))
      }

    case .upload:
      if completed {
        let count = min(Int(completion.transferred), blockBytes)
        if count > 0, let bytes = region.read(offset: 0, count: count) {
          readBytes += bytes
          bytesRead += UInt64(count)
        }
        block &+= 1
        result.notifyClient = true
        if cancelWanted {
          // A short answer left the device idle already; asking is the
          // same either way.
          settle(as: .idle)
        } else if count < blockBytes {
          // A short answer is the image's end, and the device is idle.
          phase = .readFinished
        }
      } else if completion.status == .stalled {
        sendStatus(.errorStatus)
      } else {
        settle(as: .failed(.transport))
      }

    case .errorStatus:
      let answer = status(of: completion)
      if let answer, answer.status != 0 {
        abandon(as: .failed(.device(status: answer.status)))
      } else {
        abandon(as: .failed(.transport))
      }
      settle(on: answer, &result)

    case .settleStatus:
      settle(on: status(of: completion), &result)

    case .settleClear, .settleAbort:
      // Refused or not, the device says where it is now.
      sendStatus(.settleStatus)
    }
  }

  // MARK: Moving the image

  /// SET_INTERFACE to the target's setting, where the interface has more
  /// than one: the setting says which memory the blocks are for.
  private func select() {
    guard function.settings.count > 1 || function.settings[Int(target)] != 0 else { return }
    step = .select
    unsent = .setInterface(function.settings[Int(target)])
  }

  /// Puts the next request of the operation on the bus, when the bus is
  /// free and there is one.
  private func advance(_ result: inout UsbDfuService) {
    guard state == .ready, step == nil, waiting == nil, unsent == nil, outcome == nil,
      !cancelWanted
    else { return }
    switch phase {
    case .writing:
      let held = pending.count - pendingHead
      let last = bytesAccepted == bytesExpected
      if held >= blockBytes || (last && held > 0) {
        let count = min(held, blockBytes)
        guard region.write(offset: 0, Array(pending[pendingHead..<pendingHead + count])) else {
          fail(.hardware(0, "the transfer region is too small"), &result)
          return
        }
        // DFU_DNLOAD.
        send(.download(count), request: 1, value: block, output: count)
      } else if last, held == 0 {
        // DFU_DNLOAD with no bytes: the image is whole.
        send(.commit, request: 1, value: block)
      }
    case .reading:
      guard readBytes.count - readHead + blockBytes <= configuration.bufferBytes else { return }
      // DFU_UPLOAD.
      receive(.upload, request: 2, value: block, offset: 0, length: blockBytes)
    default: break
    }
  }
}
