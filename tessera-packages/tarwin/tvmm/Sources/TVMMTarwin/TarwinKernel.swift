import TVMM
import Tarboot
import TarwinBoot
import TarwinImage

// What tvmm does in tarboot's place for a Tessera guest (Tarwin §24.2,
// §6.6, §7.6): the kernel image is inspected, placed and relocated by
// tarboot's own loader, at a physical position and a virtual base the
// caller drew, and the machine's extents are laid out around it. Nothing
// here authenticates: the image and the boot set are the caller's.

/// A kernel image installed for one placement: its memory, zero-filled past
/// the file's content, ready to be written at `physicalBase`.
public struct TvmmTarwinKernel {
  public let bytes: [UInt8]
  /// Physical address of the entry.
  public let entry: UInt64
  public let virtualBase: UInt64
  public let physicalBase: UInt64
}

public enum TvmmTarwinKernelLoader {
  /// Page-rounded bytes the image occupies in memory; nil when tarboot's
  /// loader refuses the file for `architecture`.
  public static func extent(file: [UInt8], architecture: KernelImageArchitecture) -> UInt64? {
    file.withUnsafeBytes { raw in inspect(raw, architecture)?.bytes }
  }

  /// Install the image for `physicalBase` and the §7.6 virtual position
  /// `positionIndex` (below 2^18).
  public static func load(
    file: [UInt8], architecture: KernelImageArchitecture, physicalBase: UInt64,
    positionIndex: UInt64
  ) -> TvmmTarwinKernel? {
    file.withUnsafeBytes { raw in
      guard let (inspected, bytes) = inspect(raw, architecture),
        physicalBase % architecture.pageBytes == 0, physicalBase <= UInt64.max - bytes,
        let virtualBase = kernelImagePosition(architecture, index: positionIndex)
      else { return nil }
      var memory = [UInt8](repeating: 0, count: Int(bytes))
      let entry = memory.withUnsafeMutableBytes { target in
        Tarboot.installKernelImage(
          inspected, file: raw, memory: target, virtualBase: virtualBase,
          physicalBase: physicalBase)
      }
      guard let entry else { return nil }
      return TvmmTarwinKernel(
        bytes: memory, entry: entry, virtualBase: virtualBase, physicalBase: physicalBase)
    }
  }

  private static func inspect(_ raw: UnsafeRawBufferPointer, _ architecture: KernelImageArchitecture)
    -> (image: InspectedImage, bytes: UInt64)?
  {
    var scratch = BootBlake3Scratch()
    guard
      let inspected = Tarboot.inspectUnsignedELF(
        raw, target: architecture.machine, addressLimit: kernelImageByteLimit, finalized: false,
        requiresEntry: true, requiresLoaderRecords: true, scratch: &scratch)
    else { return nil }
    // The image's extent in memory: the end of its last loadable segment.
    let page = architecture.pageBytes
    var bytes: UInt64 = 0
    for at in stride(
      from: inspected.programHeaders.lowerBound, to: inspected.programHeaders.upperBound, by: 56)
    where raw.loadUnaligned(fromByteOffset: at, as: UInt32.self) == 1 {
      let address = raw.loadUnaligned(fromByteOffset: at + 16, as: UInt64.self)
      let size = raw.loadUnaligned(fromByteOffset: at + 40, as: UInt64.self)
      guard address <= kernelImageByteLimit, size <= kernelImageByteLimit else { return nil }
      bytes = max(bytes, (address + size + page - 1) & ~(page - 1))
    }
    guard bytes != 0, bytes <= kernelImageByteLimit else { return nil }
    return (inspected, bytes)
  }
}

/// The randomness one boot consumes: the TBIB entropy seed and the two
/// placement draws, which are not derivable from that seed (§7.6).
public struct TvmmTarwinBootEntropy {
  public var seed: [UInt64]
  public var virtualDraw: UInt64
  public var physicalDraw: UInt64

  /// Nil unless `seed` is the eight words of the 64-byte seed.
  public init?(seed: [UInt64], virtualDraw: UInt64, physicalDraw: UInt64) {
    guard seed.count == 8 else { return nil }
    self.seed = seed
    self.virtualDraw = virtualDraw
    self.physicalDraw = physicalDraw
  }
}

/// The authenticated boot-information facts every direct-boot architecture
/// publishes identically. Placement-owned physical and firmware addresses
/// remain the installer/composer's fields; this helper exists so train,
/// entropy and kernel virtual-base publication cannot drift between the
/// architecture composers.
func tvmmTarwinBootTemplate(
  train: TarwinTrainVersion, entropy: TvmmTarwinBootEntropy, kernelVirtual: UInt64
) -> BootInfo {
  var template = emptyBootInfo()
  template.year = train.year
  template.month = train.month
  template.week = train.week
  template.entropy0 = entropy.seed[0]
  template.entropy1 = entropy.seed[1]
  template.entropy2 = entropy.seed[2]
  template.entropy3 = entropy.seed[3]
  template.entropy4 = entropy.seed[4]
  template.entropy5 = entropy.seed[5]
  template.entropy6 = entropy.seed[6]
  template.entropy7 = entropy.seed[7]
  template.kernelVirtual = kernelVirtual
  return template
}

/// An x64 Tessera guest's memory: where each extent of the §6.6 handoff
/// lies in one aperture of RAM starting at zero, and the kernel placed at a
/// drawn page among those that keep it inside RAM.
///
///   firmware tables   0xE0000, 128 KiB (ACPI; the root pointer first)
///   handoff           1 MiB: the block, then one page of memory map
///   entry tables      after it, 64 pages
///   boot set          after them, page-rounded
///   kernel            a drawn page above the boot set
public enum TvmmTarwinX64Boot {
  public static var firmwareTables: GuestAperture { .init(base: 0xe_0000, length: 0x2_0000) }
  static var handoff: GuestAperture { .init(base: 0x10_0000, length: 0x2000) }
  static var entryTables: GuestAperture { .init(base: 0x10_2000, length: 0x4_0000) }
  /// The TCG event log occupies the second half of the firmware extent.
  public static var eventLog: GuestAperture {
    .init(base: firmwareTables.base + firmwareTables.length / 2, length: firmwareTables.length / 2)
  }

  /// The image `TvmmDirectBootInstaller` installs. `acpi` are tables
  /// composed for `firmwareTables.base`; `reserved` are machine extents
  /// outside RAM the map names (the ECAM segment). Nil when the kernel is
  /// refused or the pieces do not fit `ram`.
  public static func compose(
    kernel file: [UInt8], bootSet: [UInt8], acpi: [UInt8], ram: GuestAperture,
    reserved: [GuestAperture], train: TarwinTrainVersion = .current,
    entropy: TvmmTarwinBootEntropy
  ) -> (
    image: TvmmDeviceTreeBootImage, kernel: TvmmTarwinKernel, eventLog: [UInt8],
    measurements: [TvmmBootMeasurement]
  )? {
    let measured = TvmmTarwinBootMeasurements.measured(bootSet: bootSet)
    guard ram.base == 0, !bootSet.isEmpty, !acpi.isEmpty,
      UInt64(acpi.count) <= firmwareTables.length / 2,
      let logBytes = TvmmTcgEventLog.compose(measured.events),
      UInt64(logBytes.count) <= eventLog.length,
      let bytes = TvmmTarwinKernelLoader.extent(file: file, architecture: .x64)
    else { return nil }
    let setBase = entryTables.base + entryTables.length
    let setLength = (UInt64(bootSet.count) + 4095) & ~4095
    let first = setBase + setLength
    // The kernel is placed in RAM below its gap, with all else of the boot.
    let low = ram.extents[0].length
    guard first <= low, bytes <= low - first else { return nil }
    let positions = (low - first - bytes) / 4096 + 1
    guard
      let kernel = TvmmTarwinKernelLoader.load(
        file: file, architecture: .x64,
        physicalBase: first + entropy.physicalDraw % positions * 4096,
        positionIndex: entropy.virtualDraw & (kernelImagePositionCount - 1))
    else { return nil }

    var template = tvmmTarwinBootTemplate(
      train: train, entropy: entropy, kernelVirtual: kernel.virtualBase)
    template.logAddress = eventLog.base
    template.logSize = UInt64(logBytes.count)
    // The firmware extent's complete contents: ACPI in its first half and
    // the log at the second half's base. Making the log part of the image
    // keeps direct-boot installation atomic rather than adding a later write
    // the handoff already names.
    let logOffset = Int(eventLog.base - firmwareTables.base)
    var firmwareBytes = [UInt8](repeating: 0, count: logOffset + logBytes.count)
    firmwareBytes.replaceSubrange(0..<acpi.count, with: acpi)
    firmwareBytes.replaceSubrange(logOffset..<logOffset + logBytes.count, with: logBytes)
    let image = TvmmDeviceTreeBootImage(
      architecture: .x64, ram: ram,
      kernel: GuestAperture(base: kernel.physicalBase, length: bytes),
      kernelBytes: kernel.bytes, kernelEntry: kernel.entry,
      deviceTree: firmwareTables, deviceTreeBytes: firmwareBytes,
      bootSet: GuestAperture(base: setBase, length: setLength), bootSetBytes: bootSet,
      handoff: handoff, entryTables: entryTables,
      additionalReservations: reserved.map {
        PhysicalRegion(base: $0.base, length: $0.length, kind: 1, attributes: 0)
      },
      template: template, firmware: .acpi)
    return (image, kernel, logBytes, measured.measurements)
  }
}
