import TarwinBoot

// Direct-boot installation is the point at which authenticated input bytes
// become guest-physical machine state. The installer deliberately treats
// kernel extraction, archive authentication, measurement and physical-placement
// randomization as earlier pipeline stages: by the time this composition runs
// every byte and boot-policy fact is already authoritative. Its own contract
// is narrower and exact — prove one disjoint DT-based machine image, zero every
// machine-owned extent, install the images and handoff bytes once, and produce
// the architecture entry arguments for the boot backend.

/// Guest-memory write boundary used before the machine starts. The writer is
/// backed by the VM's anonymous memory objects. False means the write did not
/// commit; because installation is cold-machine state, the installation is
/// refused and the owner must reset or recreate memory rather than retrying a
/// partially written boot image in place.
public protocol TvmmBootMemoryWriter: AnyObject {
  func writeZeroes(guestAddress: UInt64, length: UInt64) -> Bool
  func writeBytes(guestAddress: UInt64, bytes: [UInt8]) -> Bool
}

/// How the machine is described to the guest kernel: the block names exactly
/// one firmware-table root (Appendix A.1, offsets 32 and 40).
public enum TvmmBootFirmwareTables: Equatable, Sendable {
  /// One complete flattened device tree.
  case deviceTree
  /// ACPI tables beginning with the root pointer, whose table addresses name
  /// the firmware-table extent itself. x64 only: tvmm composes ACPI for no
  /// other architecture (VM-038).
  case acpi
}

/// One direct-boot image after authentication and extraction. `deviceTree`
/// and `deviceTreeBytes` are the firmware-table extent and its bytes in the
/// form `firmware` names.
/// `kernel`, `deviceTree`, `bootSet` and `handoff` are machine-owned,
/// page-aligned extents inside `ram`. Their unused bytes are zeroed so no
/// earlier host or guest bytes can be reinterpreted as kernel BSS, archive
/// padding or handoff/map padding. `template` supplies authenticated train,
/// entropy, security, kernel virtual base and option facts; this installer,
/// not the input image, publishes the physical kernel base and device-tree
/// address because placement is machine composition.
public struct TvmmDeviceTreeBootImage {
  public let architecture: TarwinBootArchitecture
  public let ram: GuestAperture
  public let kernel: GuestAperture
  public let kernelBytes: [UInt8]
  public let kernelEntry: UInt64
  public let deviceTree: GuestAperture
  public let deviceTreeBytes: [UInt8]
  public let bootSet: GuestAperture
  public let bootSetBytes: [UInt8]
  public let handoff: GuestAperture
  /// x64 only: the machine-owned extent that receives the descriptor table
  /// and identity-map page tables of the section 6.6 entry state.
  public let entryTables: GuestAperture?
  /// A machine-owned TCG event-log extent for firmware forms that cannot
  /// carry the log inside their table bytes. When present the installer owns
  /// publication of its address and byte count in the handoff; x64's ACPI
  /// embedding instead keeps those facts in `template` as it always has.
  public let eventLog: GuestAperture?
  public let eventLogBytes: [UInt8]
  public let additionalReservations: [PhysicalRegion]
  public let template: BootInfo
  public let hart: UInt64
  public let firmware: TvmmBootFirmwareTables

  public init(
    architecture: TarwinBootArchitecture,
    ram: GuestAperture,
    kernel: GuestAperture,
    kernelBytes: [UInt8],
    kernelEntry: UInt64,
    deviceTree: GuestAperture,
    deviceTreeBytes: [UInt8],
    bootSet: GuestAperture,
    bootSetBytes: [UInt8],
    handoff: GuestAperture,
    entryTables: GuestAperture? = nil,
    eventLog: GuestAperture? = nil,
    eventLogBytes: [UInt8] = [],
    additionalReservations: [PhysicalRegion] = [],
    template: BootInfo,
    hart: UInt64 = 0,
    firmware: TvmmBootFirmwareTables = .deviceTree
  ) {
    self.architecture = architecture
    self.ram = ram
    self.kernel = kernel
    self.kernelBytes = kernelBytes
    self.kernelEntry = kernelEntry
    self.deviceTree = deviceTree
    self.deviceTreeBytes = deviceTreeBytes
    self.bootSet = bootSet
    self.bootSetBytes = bootSetBytes
    self.handoff = handoff
    self.entryTables = entryTables
    self.eventLog = eventLog
    self.eventLogBytes = eventLogBytes
    self.additionalReservations = additionalReservations
    self.template = template
    self.hart = hart
    self.firmware = firmware
  }
}

public enum TvmmDirectBootInstallError: Error, Equatable, Sendable {
  /// A nonzero hart number was supplied for an architecture whose entry state
  /// has no hart argument. Ignoring it would silently drop machine input.
  case hartNotRepresentable
  /// One machine-owned extent is empty, unaligned, overflows or does not fit
  /// its image bytes.
  case invalidLoadedExtent
  /// A loadable extent is outside the VM's contiguous anonymous RAM aperture.
  case imageOutsideRam
  /// The firmware-table bytes are not one complete DTSpec flattened tree.
  case invalidDeviceTree
  /// The kernel base does not satisfy the architecture image alignment or the
  /// physical entry does not name the loaded reservation. The reservation base
  /// itself is the published physical base.
  case invalidKernelEntry
  /// The template already names a firmware-table root, which the installer
  /// would have to drop, or ACPI was asked for on an architecture tvmm
  /// describes by device tree.
  case unsupportedFirmwareTables
  /// The ACPI bytes do not begin with a valid revision-2 root pointer whose
  /// root table lies inside the firmware-table extent.
  case invalidRootPointer
  /// An x64 boot has no extent for its entry tables, or another
  /// architecture, which enters with translation off, was given one.
  case entryTablesMismatch
  /// The entry-table extent cannot hold the identity map of the loaded
  /// extents, or an extent lies where four-level tables cannot map it.
  case entryTablesUnusable
  /// The event-log extent is absent with bytes or present inconsistently:
  /// empty, outside RAM, unable to hold its bytes, or the template already
  /// publishes a log the installer would have to replace.
  case invalidEventLog
  /// The boot-information/memory-map composition rejected the machine.
  case invalidBootComposition
  /// A guest-memory write did not commit. The machine did not boot.
  case memoryWriteFailed
}

public struct TvmmDirectBootInstall {
  public let handoff: TarwinBootHandoff
  public let kernelEntry: UInt64
  public let entryState: TarwinBootEntryState
  /// The x64 system state (register set 3) the boot vCPU enters with; nil on
  /// the architectures whose entry is fully described by the program state.
  public let system: TvmmX64SystemState?
}

public enum TvmmDirectBootInstallResult {
  case installed(TvmmDirectBootInstall)
  case refused(TvmmDirectBootInstallError)
}

private func directBootExtentValid(_ aperture: GuestAperture) -> Bool {
  machineApertureValid(aperture)
}

private func directBootImageFits(_ bytes: [UInt8], in aperture: GuestAperture) -> Bool {
  !bytes.isEmpty && UInt64(bytes.count) <= aperture.length
}

private func directBootTreeValid(_ bytes: [UInt8]) -> Bool {
  guard bytes.count >= 40 else { return false }
  let magic = UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16
    | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
  let total = UInt32(bytes[4]) << 24 | UInt32(bytes[5]) << 16
    | UInt32(bytes[6]) << 8 | UInt32(bytes[7])
  return magic == 0xd00d_feed && UInt64(total) == UInt64(bytes.count)
}

/// A revision-2 ACPI root pointer at the start of `bytes`, both checksums
/// good, whose XSDT lies in the bytes when they are placed at `base`.
private func directBootRootPointerValid(_ bytes: [UInt8], base: UInt64) -> Bool {
  guard bytes.count >= 36, Array(bytes[0..<8]) == Array("RSD PTR ".utf8), bytes[15] >= 2
  else { return false }
  let length = (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[20 + $1]) << ($1 * 8) }
  guard length >= 36, UInt64(length) <= UInt64(bytes.count),
    bytes[0..<20].reduce(UInt8(0), &+) == 0, bytes[0..<Int(length)].reduce(UInt8(0), &+) == 0
  else { return false }
  let root = (0..<8).reduce(UInt64(0)) { $0 | UInt64(bytes[24 + $1]) << ($1 * 8) }
  // The root table's own 36-byte header has to fit after it.
  return root >= base + UInt64(length) && root - base <= UInt64(bytes.count) - 36
}

/// Installed initial-entry boundary implemented by the owner of boot vCPU 0.
/// The backend owns the architectural facts the exit model cannot represent:
/// exception/mode selection, MMU or identity-map state, cache maintenance,
/// interrupt masking and holding secondary CPUs. `state` carries exactly the
/// handoff argument registers section 6.6 names.
public protocol TvmmInitialBootCpuBackend {
  func prepareInitialBoot(
    entry: UInt64, state: TarwinBootEntryState, system: TvmmX64SystemState?
  ) -> Bool
}

public enum TvmmDirectBootInstaller {
  /// Compose and install one complete direct boot. All validation
  /// that can fail before mutation is performed before the first memory write.
  /// Once writes begin, failure refuses the boot rather than pretending the
  /// partial image can be entered; cold guest memory is owned by the caller.
  public static func install(
    _ image: TvmmDeviceTreeBootImage, writer: TvmmBootMemoryWriter
  ) -> TvmmDirectBootInstallResult {
    switch image.architecture {
    case .aarch64, .x64:
      guard image.hart == 0 else { return .refused(.hartNotRepresentable) }
    case .rv64:
      break
    }

    guard (image.architecture == .x64) == (image.entryTables != nil)
    else { return .refused(.entryTablesMismatch) }

    var extents = [image.kernel, image.deviceTree, image.bootSet, image.handoff]
    if let tables = image.entryTables { extents.append(tables) }
    if let eventLog = image.eventLog { extents.append(eventLog) }
    for extent in extents {
      guard directBootExtentValid(extent) else { return .refused(.invalidLoadedExtent) }
      guard containsSpan(image.ram, extent.base, extent.length)
      else { return .refused(.imageOutsideRam) }
    }
    if let eventLog = image.eventLog {
      guard !image.eventLogBytes.isEmpty,
        UInt64(image.eventLogBytes.count) <= eventLog.length,
        image.template.logAddress == 0, image.template.logSize == 0
      else { return .refused(.invalidEventLog) }
    } else {
      guard image.eventLogBytes.isEmpty else { return .refused(.invalidEventLog) }
    }
    guard directBootImageFits(image.kernelBytes, in: image.kernel),
      directBootImageFits(image.deviceTreeBytes, in: image.deviceTree),
      directBootImageFits(image.bootSetBytes, in: image.bootSet)
    else { return .refused(.invalidLoadedExtent) }
    guard image.template.rsdp == 0 else { return .refused(.unsupportedFirmwareTables) }
    switch image.firmware {
    case .deviceTree:
      guard directBootTreeValid(image.deviceTreeBytes)
      else { return .refused(.invalidDeviceTree) }
    case .acpi:
      guard image.architecture == .x64, image.template.deviceTree == 0
      else { return .refused(.unsupportedFirmwareTables) }
      guard directBootRootPointerValid(image.deviceTreeBytes, base: image.deviceTree.base)
      else { return .refused(.invalidRootPointer) }
    }
    // The kernel image's PT_LOAD alignment is an architecture fact (§7.1):
    // 16 KiB on aarch64 and 4 KiB on x64/rv64. Placement is machine-owned, so
    // the installer must not publish a base the extracted image cannot use.
    let kernelPage: UInt64 = image.architecture == .aarch64 ? 16_384 : 4096
    guard image.kernel.base % kernelPage == 0,
      image.kernelEntry >= image.kernel.base,
      containsSpan(image.kernel, image.kernelEntry, 1)
    else { return .refused(.invalidKernelEntry) }

    var reservations = image.additionalReservations
    reservations.append(
      PhysicalRegion(
        base: image.kernel.base, length: image.kernel.length, kind: 1, attributes: 0))
    reservations.append(
      PhysicalRegion(
        base: image.deviceTree.base, length: image.deviceTree.length,
        // ACPI tables are reclaimable once the kernel has read them.
        kind: image.firmware == .acpi ? 4 : 1, attributes: 0))
    if let eventLog = image.eventLog {
      reservations.append(
        PhysicalRegion(base: eventLog.base, length: eventLog.length, kind: 1, attributes: 0))
    }

    var environment: TvmmX64BootEnvironment?
    if let tables = image.entryTables {
      var identity = [image.kernel, image.deviceTree, image.bootSet, image.handoff]
      if let eventLog = image.eventLog { identity.append(eventLog) }
      guard let composed = TvmmX64BootEnvironment.compose(
        tables: tables,
        identity: identity,
        vectorState: true)
      else { return .refused(.entryTablesUnusable) }
      environment = composed
      reservations.append(
        PhysicalRegion(base: tables.base, length: tables.length, kind: 1, attributes: 0))
    }

    var template = image.template
    template.kernelPhysical = image.kernel.base
    if let eventLog = image.eventLog {
      template.logAddress = eventLog.base
      template.logSize = UInt64(image.eventLogBytes.count)
    }
    switch image.firmware {
    case .deviceTree: template.deviceTree = image.deviceTree.base
    case .acpi: template.rsdp = image.deviceTree.base
    }
    guard let handoff = TarwinBootComposition.handoff(
      ram: image.ram,
      bootSet: image.bootSet,
      bootSetBytes: UInt64(image.bootSetBytes.count),
      handoff: image.handoff,
      reservations: reservations,
      template: template)
    else { return .refused(.invalidBootComposition) }

    // No overlap can reach this point: the composed handoff is proof that the
    // installed extents and additional reservations are pairwise disjoint.
    // Zeroing complete page-aligned extents is therefore never a destructive
    // write to neighboring usable RAM.
    for extent in extents {
      guard writer.writeZeroes(guestAddress: extent.base, length: extent.length)
      else { return .refused(.memoryWriteFailed) }
    }
    guard writer.writeBytes(guestAddress: image.kernel.base, bytes: image.kernelBytes),
      writer.writeBytes(guestAddress: image.deviceTree.base, bytes: image.deviceTreeBytes),
      writer.writeBytes(guestAddress: image.bootSet.base, bytes: image.bootSetBytes),
      writer.writeBytes(guestAddress: handoff.address, bytes: handoff.blockBytes()),
      writer.writeBytes(guestAddress: handoff.info.mapAddress, bytes: handoff.mapBytes())
    else { return .refused(.memoryWriteFailed) }
    if let tables = image.entryTables, let environment {
      guard writer.writeBytes(guestAddress: tables.base, bytes: environment.tableBytes)
      else { return .refused(.memoryWriteFailed) }
    }
    if let eventLog = image.eventLog {
      guard writer.writeBytes(guestAddress: eventLog.base, bytes: image.eventLogBytes)
      else { return .refused(.memoryWriteFailed) }
    }

    let entryState = handoff.entryState(architecture: image.architecture, hart: image.hart)
    return .installed(
      TvmmDirectBootInstall(
        handoff: handoff, kernelEntry: image.kernelEntry, entryState: entryState,
        system: environment?.system))
  }
}
