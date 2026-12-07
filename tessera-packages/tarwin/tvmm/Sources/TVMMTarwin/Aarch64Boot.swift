import TVMM
import Tarboot
import TarwinBoot
import TarwinImage

// aarch64 direct-boot placement. The machine description and the boot image
// meet here exactly once: the firmware composer owns RAM and MMIO facts,
// tarboot owns kernel-image admission and relocation, and this composer owns
// the guest-physical layout of the DT, boot set, handoff, measured-boot log
// and randomized kernel image.

private func aarch64PageRounded(_ bytes: UInt64) -> UInt64? {
  guard bytes <= UInt64.max - 4095 else { return nil }
  return (bytes + 4095) & ~4095
}

private func aarch64KernelAligned(_ address: UInt64) -> UInt64? {
  // The aarch64 kernel image's PT_LOAD alignment is 16 KiB (§7.1), even
  // though tvmm's machine-owned boot extents remain 4 KiB granular.
  guard address <= UInt64.max - 16_383 else { return nil }
  return (address + 16_383) & ~16_383
}

/// A Tessera aarch64 guest's memory layout in the first RAM extent. All
/// pieces are machine-owned page-aligned extents:
///
///   handoff       RAM base: the TBIB block, then one page of memory map
///   boot set      after the handoff, page-rounded
///   event log     after the boot set, page-rounded
///   kernel        a drawn 16 KiB position above the event log
///   device tree   the aligned end of the first RAM extent
///
/// The DT stays high so the randomized kernel has one contiguous placement
/// range. Placement never uses a second RAM extent: direct boot is exact
/// cold-machine construction, not a best-effort search for whatever bytes
/// happen to fit elsewhere.
public enum TvmmTarwinAarch64Boot {
  /// Two pages: one TBIB block and one memory-map page. The aarch64 machine's
  /// reservation inventory is bounded well inside the 32 entries that page
  /// holds because its rectangular CPU topology does not create one memory
  /// map entry per vCPU.
  public static var handoffLength: UInt64 { 0x2000 }

  /// Compose the image `TvmmDirectBootInstaller` installs. `firmware` must
  /// be the firmware of this same machine: its RAM aperture and MMIO windows
  /// are the placement and memory-map facts, so no separate caller input can
  /// diverge from the tree being booted. Nil when tarboot refuses the kernel
  /// or the authenticated pieces do not fit the machine's first RAM extent.
  public static func compose(
    kernel file: [UInt8], bootSet: [UInt8], firmware: ArmMachineFirmware,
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
      let kernelBytes = TvmmTarwinKernelLoader.extent(file: file, architecture: .aarch64),
      let setLength = aarch64PageRounded(UInt64(bootSet.count)),
      let logLength = aarch64PageRounded(UInt64(predictedLogBytes)),
      let treeLength = aarch64PageRounded(UInt64(treeBytes.count)),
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
    guard cursor <= treeBase, let kernelFirst = aarch64KernelAligned(cursor),
      kernelFirst <= treeBase, kernelBytes <= treeBase - kernelFirst
    else { return nil }

    let positions = (treeBase - kernelFirst - kernelBytes) / 16_384 + 1
    guard positions != 0,
      let kernel = TvmmTarwinKernelLoader.load(
        file: file, architecture: .aarch64,
        physicalBase: kernelFirst + entropy.physicalDraw % positions * 16_384,
        positionIndex: entropy.virtualDraw & (kernelImagePositionCount - 1))
    else { return nil }

    let template = tvmmTarwinBootTemplate(
      train: train, entropy: entropy, kernelVirtual: kernel.virtualBase)

    let image = TvmmDeviceTreeBootImage(
      architecture: .aarch64, ram: firmware.ram,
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
      template: template, firmware: .deviceTree)
    return (image, kernel, logBytes, measured.measurements)
  }
}
