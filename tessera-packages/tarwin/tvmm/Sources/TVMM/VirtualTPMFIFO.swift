// TPM Interface Specification FIFO transport for the bounded virtual TPM.
// One 4 KiB locality-zero window, byte addressable by the machine bus. TPM
// execution is synchronous at GO because tvmm's bounded profile never delegates
// command state to a host TPM; what the guest observes is still the TIS state
// machine, not a direct shared-memory command buffer.

/// Locality-zero TIS/FIFO front end. Every mutating access is byte exact so a
/// machine bus can serialize wider guest accesses outside this device model.
public struct VirtualTPMFIFO {
  public static let windowBytes: UInt64 = 0x1000
  private static let burst: UInt32 = 64
  /// The interface capability register: the TIS 1.3 interface of a TPM
  /// 2.0, a burst count that does not change, and no interrupt.
  private static let capability: UInt32 = 0x3000_0100

  private var tpm: VirtualTPM
  private var input: [UInt8] = []
  private var output: [UInt8] = []
  private var outputAt = 0
  private var active = false
  private var commandReady = false

  public init(tpm: VirtualTPM) { self.tpm = tpm }

  private var declaredInputSize: Int? {
    guard input.count >= 10 else { return nil }
    return input[2..<6].reduce(0) { ($0 << 8) | Int($1) }
  }

  private var inputComplete: Bool {
    guard let declared = declaredInputSize else { return false }
    return declared >= 10 && declared <= VirtualTPM.commandLimit && input.count == declared
  }

  private var responseAvailable: Bool { outputAt < output.count }

  private var accessByte: UInt8 {
    // Valid is architectural evidence that this is a TPM FIFO window. Bit five
    // is active locality zero; seizure and multi-locality ownership do not
    // exist in this single-authority machine profile.
    0x80 | (active ? 0x20 : 0)
  }

  private var status: UInt32 {
    guard active else { return 0 }
    var value = Self.burst << 8 | 0x80
    if commandReady { value |= 0x40 }
    if commandReady && !inputComplete { value |= 0x08 }
    if responseAvailable { value |= 0x10 }
    return value
  }

  /// Byte reads use little-endian register order at the architectural TIS
  /// offsets. Unimplemented or inactive-window bytes read as 0xff, the same
  /// absent-device value Tarwin's boot transport already rejects.
  public mutating func readByte(_ offset: UInt16) -> UInt8 {
    switch offset {
    case 0x0000:
      return accessByte
    case 0x0001...0x0003:
      return 0
    case 0x0008...0x0013:
      // Interrupt enable, vector and status: the TPM has no interrupt.
      return 0
    case 0x0014...0x0017:
      return UInt8(truncatingIfNeeded: Self.capability >> (8 * UInt32(offset - 0x0014)))
    case 0x0018...0x001b:
      return UInt8(truncatingIfNeeded: status >> (8 * UInt32(offset - 0x0018)))
    case 0x0024:
      guard active, responseAvailable else { return 0xff }
      let byte = output[outputAt]
      outputAt += 1
      return byte
    case 0x0f00:
      return 0x4d  // tvmm vendor/device evidence: 'TVMM', little-endian bytes.
    case 0x0f01:
      return 0x4d
    case 0x0f02:
      return 0x56
    case 0x0f03:
      return 0x54
    case 0x0f04:
      return 1
    case 0x0f05...0x0f07:
      return 0
    default:
      return 0xff
    }
  }

  /// One byte write. The caller serializes accesses; this model never retains
  /// partial bus transactions across localities because locality zero is the
  /// only implemented locality.
  public mutating func writeByte(_ offset: UInt16, _ value: UInt8) {
    switch offset {
    case 0x0000:
      if value & 0x20 != 0 {
        active = false
        input.removeAll(keepingCapacity: true)
        output.removeAll(keepingCapacity: true)
        outputAt = 0
        commandReady = false
      }
      if value & 0x02 != 0 { active = true }
    case 0x0018:
      guard active else { return }
      if value & 0x40 != 0 {
        // CommandReady is both the initial arm and the post-response return to
        // idle. Completion is exact because input bytes are kept in a private
        // bounded array and response publication is one immutable buffer.
        // A response, read whole or in part, ends here, and so does a
        // command being received: a driver that keeps its locality over
        // many commands (Linux does) arms each one with this write alone.
        input.removeAll(keepingCapacity: true)
        output.removeAll(keepingCapacity: true)
        outputAt = 0
        commandReady = true
      }
      if value & 0x20 != 0, commandReady, inputComplete, !responseAvailable {
        output = tpm.execute(input)
        outputAt = 0
        input.removeAll(keepingCapacity: true)
        commandReady = false
      }
    case 0x0024:
      guard active, commandReady, output.isEmpty, input.count < VirtualTPM.commandLimit,
        !inputComplete
      else { return }
      input.append(value)
    default:
      return
    }
  }

  /// Snapshot-visible TPM/NV state belongs to the core device, not this
  /// transport. The transport intentionally exposes no mutation of that state;
  /// after reset it starts unattached and requires the standard locality and
  /// commandReady sequence again.
  public mutating func detachTransport() {
    active = false
    commandReady = false
    input.removeAll(keepingCapacity: true)
    output.removeAll(keepingCapacity: true)
    outputAt = 0
  }

  /// The machine reset boundary of the whole TPM function: transport state is
  /// abandoned and the core TPM becomes uninitialized for the next Startup.
  public mutating func machineReset() {
    detachTransport()
    tpm.machineReset()
  }

  /// A command from the machine's monitor in the place of platform firmware
  /// (the measurements of a direct boot): run whole, outside the guest's
  /// transport, whose state it leaves alone.
  public mutating func firmwareCommand(_ command: [UInt8]) -> [UInt8] { tpm.execute(command) }

  /// The stopped state of the TPM and of its transport (§24.4): a command
  /// half written or a response half read is carried over as it is.
  func encodeState(into out: inout StateWriter) {
    tpm.encodeState(into: &out)
    out.put(active)
    out.put(commandReady)
    out.put(counted: input)
    out.put(counted: output)
    out.put(UInt64(outputAt), 4)
  }

  mutating func restoreState(from reader: inout StateReader) -> Bool {
    var restored = tpm
    guard restored.restoreState(from: &reader) else { return false }
    let wasActive = reader.flag()
    let wasReady = reader.flag()
    let recordedInput = reader.counted()
    let recordedOutput = reader.counted()
    let at = Int(reader.take(4))
    guard reader.finished, recordedInput.count <= VirtualTPM.commandLimit,
      recordedOutput.count <= VirtualTPM.commandLimit, at <= recordedOutput.count
    else { return false }
    tpm = restored
    active = wasActive
    commandReady = wasReady
    input = recordedInput
    output = recordedOutput
    outputAt = at
    return true
  }
}
