// The machine's virtual TPM (section 24.2 "Firmware ... a virtual TPM",
// VM-061): the TIS window of a TPM 2.0 at the address every PC has it, the
// measurements the monitor makes in the place of the boot loader of a direct
// boot (section 6.4 rule 1), and the TPM's stopped state.

/// One measurement of a direct boot: a SHA-256 digest extended into a PCR.
public struct TvmmBootMeasurement: Equatable, Sendable {
  public let pcr: Int
  public let digest: [UInt8]

  /// The measurement of `bytes` into `pcr`.
  public init(pcr: Int, measuring bytes: [UInt8]) {
    self.pcr = pcr
    digest = TPM2SHA256.hash(bytes)
  }
}

public final class TvmmTpmWindow {
  /// Where the window is: the five localities of the PC Client interface.
  /// Locality zero is the TPM's; the others read as an absent device.
  public static var aperture: GuestAperture { .init(base: 0xfed4_0000, length: 0x5000) }
  /// The machine's platform devices are numbered after its 32 PCI slots in
  /// a snapshot's device set; the TPM is the first.
  public static let snapshotDevice = 32

  private var fifo: VirtualTPMFIFO

  public init(tpm: VirtualTPM) { fifo = VirtualTPMFIFO(tpm: tpm) }

  /// A guest read of `width` bytes at `offset` of the window, low byte first.
  public func read(offset: UInt64, width: Int) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<width {
      let at = offset + UInt64(index)
      let byte = at < VirtualTPMFIFO.windowBytes ? fifo.readByte(UInt16(at)) : 0xff
      value |= UInt64(byte) << UInt64(8 * index)
    }
    return value
  }

  public func write(offset: UInt64, width: Int, value: UInt64) {
    for index in 0..<width {
      let at = offset + UInt64(index)
      guard at < VirtualTPMFIFO.windowBytes else { continue }
      fifo.writeByte(UInt16(at), UInt8(truncatingIfNeeded: value >> UInt64(8 * index)))
    }
  }

  /// The machine owner's `_TPM_Init` boundary. Device reset is deliberately
  /// explicit rather than a TPM2_Shutdown side effect: only the owner that
  /// resets the rest of the machine may make Startup possible again.
  public func machineReset() {
    fifo.machineReset()
  }

  /// What the boot loader does before the kernel of a direct boot runs:
  /// start the TPM with its PCRs reset and extend each measurement, in
  /// order. False when the TPM refused one; the machine must not run then,
  /// as its PCRs would not describe what it runs.
  public func startAndMeasure(_ measurements: [TvmmBootMeasurement]) -> Bool {
    func succeeded(_ response: [UInt8]) -> Bool {
      response.count >= 10 && response[6...9].allSatisfy { $0 == 0 }
    }
    guard succeeded(fifo.firmwareCommand([0x80, 0x01, 0, 0, 0, 12, 0, 0, 0x01, 0x44, 0, 0]))
    else { return false }
    for measurement in measurements {
      guard (0..<VirtualTPM.pcrCount).contains(measurement.pcr), measurement.digest.count == 32
      else { return false }
      // TPM2_PCR_Extend with the empty password session and one SHA-256
      // digest.
      var command: [UInt8] = [0x80, 0x02, 0, 0, 0, 65, 0, 0, 0x01, 0x82]
      command += [0, 0, 0, UInt8(measurement.pcr)]
      command += [0, 0, 0, 9, 0x40, 0, 0, 0x09, 0, 0, 0, 0, 0]
      command += [0, 0, 0, 1, 0x00, 0x0b]
      command += measurement.digest
      guard succeeded(fifo.firmwareCommand(command)) else { return false }
    }
    return true
  }

  public func stoppedState() -> [UInt8] {
    var writer = StateWriter()
    fifo.encodeState(into: &writer)
    return writer.bytes
  }

  /// Take a stopped state whole, or leave the TPM as it was.
  public func restoreStoppedState(_ bytes: [UInt8]) -> Bool {
    var reader = StateReader(bytes)
    return fifo.restoreState(from: &reader)
  }
}
