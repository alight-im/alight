import TVMM
import Tarboot
import TarwinBoot
import TarwinImage

// rv64 direct-boot placement. The machine description and the boot image
// meet here exactly once: the firmware composer owns RAM and MMIO facts,
// tarboot owns kernel-image admission and relocation, and this composer owns
// the guest-physical layout of the DT, boot set, handoff, measured-boot log
// and randomized kernel image.

private func rv64PageRounded(_ bytes: UInt64) -> UInt64? {
  guard bytes <= UInt64.max - 4095 else { return nil }
  return (bytes + 4095) & ~4095
}

/// A Tessera rv64 guest's memory layout in the first RAM extent. All pieces
/// are machine-owned page-aligned extents:
///
///   handoff       RAM base: the TBIB block, then one page of memory map
///   boot set      after the handoff, page-rounded
///   event log     after the boot set, page-rounded
///   kernel        a drawn page above the event log
///   device tree   the aligned end of the first RAM extent
///
/// Keeping the firmware tree high leaves the randomized kernel a contiguous
/// placement range and makes overlap impossible by construction rather than
/// by a post-hoc scan that could be bypassed through ordering mistakes.
public enum TvmmTarwinRv64Boot {
  /// Two pages: one TBIB block and one memory-map page. The rv64 machine's
  /// reservation inventory is bounded well inside the 32 entries that page
  /// holds because its device topology does not create one memory-map entry
  /// per CPU.
  public static var handoffLength: UInt64 { 0x2000 }

  /// Compose the image `TvmmDirectBootInstaller` installs. `firmware` must
  /// be the firmware of this same machine: its RAM aperture and MMIO windows
  /// are the placement and memory-map facts, so no separate caller input can
  /// diverge from the tree being booted. Nil when tarboot refuses the kernel
  /// or the authenticated pieces do not fit the machine's first RAM extent.
  public static func compose(
    kernel file: [UInt8], bootSet: [UInt8], firmware: Rv64MachineFirmware,
    train: TarwinTrainVersion = .current,
    entropy: TvmmTarwinBootEntropy
  ) -> (
    image: TvmmDeviceTreeBootImage, kernel: TvmmTarwinKernel, eventLog: [UInt8],
    measurements: [TvmmBootMeasurement]
  )? {
    let measured = TvmmTarwinBootMeasurements.measured(bootSet: bootSet)
    guard !bootSet.isEmpty,
      let treeBytes = firmware.flattened(),
      let logBytes = TvmmTcgEventLog.compose(measured.events),
      let predictedLogBytes = TvmmTarwinBootMeasurements.tcgEventLogByteCount(bootSet: bootSet),
      logBytes.count <= predictedLogBytes,
      let kernelBytes = TvmmTarwinKernelLoader.extent(file: file, architecture: .rv64),
      let setLength = rv64PageRounded(UInt64(bootSet.count)),
      let logLength = rv64PageRounded(UInt64(predictedLogBytes)),
      let treeLength = rv64PageRounded(UInt64(treeBytes.count)),
      let low = firmware.ram.extents.first,
      low.base & 4095 == 0, low.length & 4095 == 0,
      low.length <= UInt64.max - low.base
    else { return nil }
    let lowEnd = low.base + low.length

    guard handoffLength <= low.length else { return nil }
    let handoff = GuestAperture(base: low.base, length: handoffLength)
    var cursor = low.base + handoffLength
    guard cursor <= lowEnd, setLength <= lowEnd - cursor else { return nil }
    let bootSetAperture = GuestAperture(base: cursor, length: setLength)
    cursor += setLength
    guard logLength <= lowEnd - cursor else { return nil }
    let eventLog = GuestAperture(base: cursor, length: logLength)
    cursor += logLength
    guard treeLength <= low.length else { return nil }
    let treeBase = lowEnd - treeLength
    guard cursor <= treeBase, kernelBytes <= treeBase - cursor else { return nil }

    let positions = (treeBase - cursor - kernelBytes) / 4096 + 1
    guard positions != 0,
      let kernel = TvmmTarwinKernelLoader.load(
        file: file, architecture: .rv64,
        physicalBase: cursor + entropy.physicalDraw % positions * 4096,
        positionIndex: entropy.virtualDraw & (kernelImagePositionCount - 1))
    else { return nil }

    let template = tvmmTarwinBootTemplate(
      train: train, entropy: entropy, kernelVirtual: kernel.virtualBase)

    let image = TvmmDeviceTreeBootImage(
      architecture: .rv64, ram: firmware.ram,
      kernel: GuestAperture(base: kernel.physicalBase, length: kernelBytes),
      kernelBytes: kernel.bytes, kernelEntry: kernel.entry,
      deviceTree: GuestAperture(base: treeBase, length: treeLength),
      deviceTreeBytes: treeBytes,
      bootSet: bootSetAperture, bootSetBytes: bootSet,
      handoff: handoff,
      eventLog: eventLog, eventLogBytes: logBytes,
      additionalReservations: firmware.machineReservations.map {
        PhysicalRegion(base: $0.base, length: $0.length, kind: 1, attributes: 0)
      },
      template: template, hart: 0, firmware: .deviceTree)
    return (image, kernel, logBytes, measured.measurements)
  }
}
