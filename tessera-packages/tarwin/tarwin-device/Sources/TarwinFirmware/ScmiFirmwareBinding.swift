// Generic machine-owned SCMI firmware-service table assembly (Tarwin.md §19.2).
//
// The SCMI channel transports 32-bit payload cells, while DeviceSlot's
// firmware-call wire carries scalar UInt64 words. This file is the strict
// marshalling boundary between them. Trusted machine definitions choose the
// protocol, message and exact scalar widths once; a driver later names only a
// fixed table index and can neither invent a message nor change its shape.

import TarwinDevice

/// Whether one logical scalar of an SCMI service occupies one or two payload
/// cells on the wire. Wide values are little-endian low cell then high cell,
/// the SCMI shared-memory representation. The protocol itself has no typed
/// payload introspection, so these widths are immutable machine evidence.
public enum ScmiFirmwareScalarWidth: UInt8, Equatable, Sendable {
  case word32 = 1
  case word64 = 2

  /// How many 32-bit payload cells the scalar occupies.
  public var payloadWords: Int { rawValue == 1 ? 1 : 2 }
}

/// One trusted machine definition of a scalar SCMI firmware service.
///
/// `protocolID` and `messageID` are the architected SCMI header fields, not
/// values a driver may supply. `inputWidths` and `outputWidths` are logical
/// scalar contracts: each element is one DeviceKit firmware-call word, while
/// its width decides whether it crosses SCMI as one or two payload cells.
/// A 32-bit scalar whose upper UInt64 half is nonzero is malformed input;
/// there is no truncation path.
///
/// Power-state and reset operations are not valid generic services. They are
/// the kernel's serialized power/reset authority, exactly as ACPI `_PSx` and
/// `_RST` methods are. The binder rejects the power-domain state operations
/// and the reset operation below; machine owners must not republish the same
/// authority under a vendor protocol either.
public struct ScmiFirmwareServiceDefinition: Equatable, Sendable {
  public let protocolID: UInt8
  public let messageID: UInt8
  public let inputWidths: [ScmiFirmwareScalarWidth]
  public let outputWidths: [ScmiFirmwareScalarWidth]
  public let required: Bool

  public init?(
    protocolID: UInt8, messageID: UInt8,
    inputWidths: [ScmiFirmwareScalarWidth], outputWidths: [ScmiFirmwareScalarWidth],
    required: Bool = true
  ) {
    guard inputWidths.count <= maximumFirmwareServiceWords,
      outputWidths.count <= maximumFirmwareServiceWords,
      Self.payloadWords(inputWidths) <= ScmiFirmwareServiceBinding.maximumPayloadWords,
      Self.payloadWords(outputWidths) <= ScmiFirmwareServiceBinding.maximumPayloadWords
    else { return nil }
    self.protocolID = protocolID
    self.messageID = messageID
    self.inputWidths = inputWidths
    self.outputWidths = outputWidths
    self.required = required
  }

  static func payloadWords(_ widths: [ScmiFirmwareScalarWidth]) -> Int {
    widths.reduce(0) { $0 + $1.payloadWords }
  }

  var service: FirmwareService? {
    FirmwareService(inputs: UInt8(inputWidths.count), outputs: UInt8(outputWidths.count))
  }
}

/// Enumeration's answer for whether the platform implements one message.
public enum ScmiFirmwareServicePresence: Equatable, Sendable {
  case present
  case absent
  /// Support evidence could not be obtained. This is not `absent`: uncertain
  /// firmware truth must stop publication rather than silently removing a
  /// service the machine contract expects or fabricating an optional hole.
  case unknown
}

/// Why one machine-owned SCMI service table could not be trusted.
public enum ScmiFirmwareBindingError: Error, Equatable, Sendable {
  /// A table without services publishes no useful authority; its absence
  /// should have been represented by not constructing this binding.
  case emptyServiceTable
  /// More than the wire format's 256 services were offered.
  case tooManyServices(Int)
  /// Two entries named the same SCMI protocol/message pair. Duplicate
  /// evidence cannot make indexes independently meaningful.
  case duplicateMessage(protocolID: UInt8, messageID: UInt8)
  /// The service tried to take over an operation owned by kernel power/reset
  /// serialization.
  case powerOrResetMessage(protocolID: UInt8, messageID: UInt8)
  /// Enumeration could not establish whether the message exists. Publication
  /// cannot proceed on either guess.
  case supportUnknown(Int, protocolID: UInt8, messageID: UInt8)
  /// A required message is absent. An absent optional message instead keeps
  /// its fixed position and answers unsupported.
  case missingRequiredMessage(Int, protocolID: UInt8, messageID: UInt8)
}

/// The result of the machine's serialized SCMI transport for one exact
/// command. `output` passed to the transport has capacity for exactly the
/// declared payload cells after the status cell; `completed(words:)` is the
/// number of those cells the platform returned. Any other count is malformed
/// transport evidence to the binder.
public enum ScmiFirmwareTransportOutcome: Equatable {
  case completed(status: Int32, words: Int)
  case unsupported
  case uncertain
  case fault
}

/// The machine's serialized synchronous SCMI transport endpoint.
///
/// The implementation owns shared-memory layout, tokens, doorbells,
/// completion waiting and malformed wire-header validation. This binding owns
/// only the trusted message identity and scalar payload marshalling. Methods
/// run under the same device/firmware serialization as the kernel's firmware
/// call and must not allocate unboundedly, sleep without a bound or reenter
/// the device registry.
public protocol ScmiFirmwareTransport {
  mutating func exchange(
    protocolID: UInt8, messageID: UInt8,
    input: UnsafeBufferPointer<UInt32>,
    output: UnsafeMutableBufferPointer<UInt32>
  ) -> ScmiFirmwareTransportOutcome
}

/// One fixed SCMI service target.
public struct ScmiFirmwareMessage: Equatable, Hashable, Sendable {
  public let protocolID: UInt8
  public let messageID: UInt8

  public init(protocolID: UInt8, messageID: UInt8) {
    self.protocolID = protocolID
    self.messageID = messageID
  }
}

/// The exact scalar widths of one table entry.
private struct ScmiFirmwareServiceShape: Equatable, Sendable {
  var input: [ScmiFirmwareScalarWidth]
  var output: [ScmiFirmwareScalarWidth]
}

/// The immutable scalar-service table of one device's SCMI firmware object.
///
/// Construction is deliberately independent of the runtime channel: trusted
/// enumeration proves message presence through `presence`, while invocation
/// later dispatches an already fixed index. Optional absences never shift
/// later service numbers. Invocation itself allocates nothing and repeats no
/// protocol discovery.
public struct ScmiFirmwareServiceBinding: Equatable, Sendable {
  /// The largest payload this marshalling boundary can carry in either
  /// direction: sixteen logical UInt64 scalars, each at most two cells.
  public static let maximumPayloadWords = 32

  public let services: [FirmwareService]
  private let widths: [ScmiFirmwareServiceShape]
  private let messages: [ScmiFirmwareMessage?]

  private init(
    services: [FirmwareService], widths: [ScmiFirmwareServiceShape],
    messages: [ScmiFirmwareMessage?]
  ) {
    self.services = services
    self.widths = widths
    self.messages = messages
  }

  private static func kernelOwned(_ protocolID: UInt8, _ messageID: UInt8) -> Bool {
    // SCMI power-domain STATE_SET/STATE_GET and reset-domain RESET correspond
    // to the power/reset methods ACPI binding excludes. Discovery and naming
    // operations do not themselves change device power or reset state.
    (protocolID == 0x11 && (messageID == 0x4 || messageID == 0x5))
      || (protocolID == 0x16 && messageID == 0x4)
  }

  /// Probe one message through SCMI's common `PROTOCOL_MESSAGE_ATTRIBUTES`
  /// command. A successful answer means the platform implements the message;
  /// `NOT_SUPPORTED` is definite absence. Any transport uncertainty, failure,
  /// malformed payload or other platform error is unknown support evidence,
  /// because guessing either way would corrupt machine truth.
  private static func probePresence<Transport: ScmiFirmwareTransport>(
    protocolID: UInt8, messageID: UInt8, transport: inout Transport
  ) -> ScmiFirmwareServicePresence {
    var input = InlineArray<1, UInt32>(repeating: UInt32(messageID))
    var output = InlineArray<1, UInt32>(repeating: 0)
    return withUnsafeMutablePointer(to: &input) { inputPointer in
      withUnsafeMutablePointer(to: &output) { outputPointer in
        inputPointer.withMemoryRebound(to: UInt32.self, capacity: 1) { inputCells in
          outputPointer.withMemoryRebound(to: UInt32.self, capacity: 1) { outputCells in
            let outcome = transport.exchange(
              protocolID: protocolID, messageID: 0x2,
              input: UnsafeBufferPointer(start: inputCells, count: 1),
              output: UnsafeMutableBufferPointer(start: outputCells, count: 1))
            guard case .completed(let status, let words) = outcome else { return .unknown }
            // A NOT_SUPPORTED error answer is the status cell alone; success
            // is status plus exactly one attributes cell.
            if status == -1 { return words == 0 ? .absent : .unknown }
            guard status == 0, words == 1 else { return .unknown }
            return .present
          }
        }
      }
    }
  }

  /// Bind machine-owned definitions while probing presence through the
  /// machine's serialized transport. Probing happens only while the table is
  /// assembled; later driver invocations dispatch fixed entries and never
  /// rediscover support. Duplicate definitions are probed no more than once.
  public static func bind<Transport: ScmiFirmwareTransport>(
    definitions: [ScmiFirmwareServiceDefinition], transport: inout Transport
  ) -> Result<ScmiFirmwareServiceBinding, ScmiFirmwareBindingError> {
    var evidence: [ScmiFirmwareMessage: ScmiFirmwareServicePresence] = [:]
    evidence.reserveCapacity(definitions.count)
    for definition in definitions {
      let message = ScmiFirmwareMessage(
        protocolID: definition.protocolID, messageID: definition.messageID)
      guard evidence[message] == nil else { continue }
      evidence[message] = probePresence(
        protocolID: definition.protocolID, messageID: definition.messageID,
        transport: &transport)
    }
    return bind(definitions: definitions) { protocolID, messageID in
      evidence[ScmiFirmwareMessage(protocolID: protocolID, messageID: messageID)] ?? .unknown
    }
  }

  /// Bind machine-owned definitions into a fixed table. `presence` is
  /// trusted enumeration evidence for the exact protocol/message pair; it is
  /// queried only while the table is assembled, never on a driver invocation.
  public static func bind(
    definitions: [ScmiFirmwareServiceDefinition],
    presence: (UInt8, UInt8) -> ScmiFirmwareServicePresence
  ) -> Result<ScmiFirmwareServiceBinding, ScmiFirmwareBindingError> {
    guard !definitions.isEmpty else { return .failure(.emptyServiceTable) }
    guard definitions.count <= 256 else { return .failure(.tooManyServices(definitions.count)) }

    var seen: Set<ScmiFirmwareMessage> = []
    seen.reserveCapacity(definitions.count)
    var services: [FirmwareService] = []
    var widths: [ScmiFirmwareServiceShape] = []
    var messages: [ScmiFirmwareMessage?] = []
    services.reserveCapacity(definitions.count)
    widths.reserveCapacity(definitions.count)
    messages.reserveCapacity(definitions.count)

    for (index, definition) in definitions.enumerated() {
      let message = ScmiFirmwareMessage(
        protocolID: definition.protocolID, messageID: definition.messageID)
      guard seen.insert(message).inserted else {
        return .failure(.duplicateMessage(
          protocolID: definition.protocolID, messageID: definition.messageID))
      }
      guard !kernelOwned(definition.protocolID, definition.messageID) else {
        return .failure(.powerOrResetMessage(
          protocolID: definition.protocolID, messageID: definition.messageID))
      }
      guard let service = definition.service else {
        return .failure(.missingRequiredMessage(
          index, protocolID: definition.protocolID, messageID: definition.messageID))
      }
      services.append(service)
      widths.append(ScmiFirmwareServiceShape(
        input: definition.inputWidths, output: definition.outputWidths))

      switch presence(definition.protocolID, definition.messageID) {
      case .present:
        messages.append(message)
      case .absent:
        if definition.required {
          return .failure(.missingRequiredMessage(
            index, protocolID: definition.protocolID, messageID: definition.messageID))
        }
        messages.append(nil)
      case .unknown:
        return .failure(.supportUnknown(
          index, protocolID: definition.protocolID, messageID: definition.messageID))
      }
    }
    return .success(ScmiFirmwareServiceBinding(
      services: services, widths: widths, messages: messages))
  }

  /// Read the immutable service table as a borrowed buffer. Kernel
  /// composition copies or pins the entries for the registry node's lifetime;
  /// this closure does not extend the array's lifetime by itself.
  public func withServices<R>(_ body: (UnsafeBufferPointer<FirmwareService>) -> R) -> R {
    services.withUnsafeBufferPointer(body)
  }

  /// Invoke one fixed table entry through the machine's serialized transport.
  /// The table boundary validates index and logical scalar count again,
  /// marshals each UInt64 scalar to exactly its declared one-cell or two-cell
  /// wire form, and requires a successful answer to carry exactly the
  /// declared payload-cell count before unmarshalling. SCMI's success status
  /// is consumed here and is not exposed as a service output word.
  ///
  /// A negative platform status is definite firmware evidence: `NOT_SUPPORTED`
  /// is `.unsupported`, while every other failure is `.fault` because the
  /// fixed machine contract and validated input shape should have been
  /// representable. Transport uncertainty is never retried here; firmware may
  /// already have acted.
  public func invoke<Transport: ScmiFirmwareTransport>(
    _ service: UInt32, input: UnsafeBufferPointer<UInt64>,
    transport: inout Transport
  ) -> FirmwareInvocation {
    guard service < UInt32(services.count) else { return .fault }
    let index = Int(service)
    let entry = services[index]
    guard input.count == Int(entry.inputs) else { return .fault }
    guard let message = messages[index] else { return .unsupported }

    let inputWidth = widths[index].input
    let outputWidth = widths[index].output
    let inputPayloadCount = ScmiFirmwareServiceDefinition.payloadWords(inputWidth)
    let outputPayloadCount = ScmiFirmwareServiceDefinition.payloadWords(outputWidth)
    var inputPayload = InlineArray<32, UInt32>(repeating: 0)
    var outputPayload = InlineArray<32, UInt32>(repeating: 0)

    return withUnsafeMutablePointer(to: &inputPayload) { inputPointer in
      withUnsafeMutablePointer(to: &outputPayload) { outputPointer in
        // Invariant: each InlineArray<32, UInt32> is 32 contiguous cells.
        inputPointer.withMemoryRebound(to: UInt32.self, capacity: 32) { inputCells in
          outputPointer.withMemoryRebound(to: UInt32.self, capacity: 32) { outputCells in
            var inputPosition = 0
            for (wordIndex, width) in inputWidth.enumerated() {
              let word = input[wordIndex]
              switch width {
              case .word32:
                guard word <= UInt64(UInt32.max) else { return .fault }
                inputCells[inputPosition] = UInt32(truncatingIfNeeded: word)
                inputPosition += 1
              case .word64:
                inputCells[inputPosition] = UInt32(truncatingIfNeeded: word)
                inputCells[inputPosition + 1] = UInt32(truncatingIfNeeded: word >> 32)
                inputPosition += 2
              }
            }
            let outcome = transport.exchange(
              protocolID: message.protocolID, messageID: message.messageID,
              input: UnsafeBufferPointer(start: inputCells, count: inputPayloadCount),
              output: UnsafeMutableBufferPointer(start: outputCells, count: outputPayloadCount))
            guard case .completed(let status, let words) = outcome else {
              switch outcome {
              case .unsupported: return .unsupported
              case .uncertain: return .uncertain
              case .fault: return .fault
              case .completed: return .fault
              }
            }
            // SCMI error answers carry the status cell alone. `NOT_SUPPORTED`
            // is definite absence of this exact message; other negative
            // statuses are definite failure. A successful answer is the only
            // one that may carry declared output payload cells.
            guard status != 0 else {
              guard words == outputPayloadCount else { return .fault }
              var answer = FirmwareWords()
              var outputPosition = 0
              for width in outputWidth {
                switch width {
                case .word32:
                  answer.append(UInt64(outputCells[outputPosition]))
                  outputPosition += 1
                case .word64:
                  answer.append(
                    UInt64(outputCells[outputPosition])
                      | UInt64(outputCells[outputPosition + 1]) << 32)
                  outputPosition += 2
                }
              }
              guard !answer.overflowed, answer.count == Int(entry.outputs) else { return .fault }
              return .completed(answer)
            }
            guard words == 0 else { return .fault }
            return status == -1 ? .unsupported : .fault
          }
        }
      }
    }
  }
}
