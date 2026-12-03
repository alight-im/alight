import KCore
import Tarboot
import TarwinBoot
import TarwinUpdate

// Tarwin §29.2: what a kernel reports about itself, so that a train's record
// of an unchanged kernel and system-call table can be held against it.

private struct KernelMemberName: ByteSource {
  func byteCount() -> UInt64 { 6 }
  func byteAt(_ offset: UInt64) -> UInt8 {
    let name: StaticString = "kernel"
    return name.utf8Start[Int(offset)]
  }
}

private struct BootSetBytes: ByteSource {
  let bytes: UnsafeRawBufferPointer
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

/// Where a boot set's archive holds its kernel image and the BLAKE3 digest
/// it records for it.
public struct BootSetKernelImage {
  /// The image's bytes in the archive: `offset` and `size`.
  public let offset: Int
  public let size: Int
  /// Offset of the 32-byte digest the archive records for the image.
  let digestAt: Int
}

/// Find the kernel image of a boot set: the `kernel` member, which a boot set
/// stores uncompressed (§6.3). Nil when the archive is malformed or has no
/// such member.
///
/// This walks the member table; it neither hashes the image nor authenticates
/// the archive. Boot-set authentication is what holds the recorded digest to
/// the member's bytes, so the caller passes an archive that has been
/// authenticated: the boot set this kernel was started from, or one
/// `authenticateBootSet` has admitted. Soft reboot places the next kernel
/// from this range of the reserved copy (§29.3 step 3).
public func kernelImage(ofBootSet archive: UnsafeRawBufferPointer) -> BootSetKernelImage? {
  let member = findBootMember(BootSetBytes(bytes: archive), name: KernelMemberName())
  guard member.validArchive, member.found, member.compression == 0,
    member.stored == member.size, member.size != 0, member.offset <= UInt64(archive.count),
    member.size <= UInt64(archive.count) - member.offset,
    member.digestAt <= UInt64(archive.count), UInt64(archive.count) - member.digestAt >= 32
  else { return nil }
  return BootSetKernelImage(
    offset: Int(member.offset), size: Int(member.size), digestAt: Int(member.digestAt))
}

/// The digest of the kernel image a boot set carries: the BLAKE3 digest its
/// archive records for the `kernel` member. Nil when `kernelImage(ofBootSet:)`
/// is; the same caution applies.
public func kernelImageDigest(ofBootSet archive: UnsafeRawBufferPointer) -> Digest256? {
  guard let image = kernelImage(ofBootSet: archive) else { return nil }
  return Digest256(archive, at: image.digestAt)
}

/// What is running, for `updatePath`, `TrainDownload` and `installTrain`:
/// the kernel image of the boot set this kernel was started from (the range
/// the boot information block names, offset 80) and the system-call table
/// this train's kernel serves. Nil when that boot set has no kernel image to
/// name, in which case no train is compared with it.
///
/// `train` is the train of the boot set the system was started from and
/// `kernelTrain` the train this kernel was built for. They differ when the
/// boot set's train kept the kernel of the one before it; left out, the
/// kernel is taken to be that train's own.
public func runningSystem(
  train: TarwinTrainVersion, slot: BootSlot, bootSet: UnsafeRawBufferPointer,
  softRebootAvailable: Bool, kernelTrain: TarwinTrainVersion? = nil
) -> RunningSystem? {
  guard let kernel = kernelImageDigest(ofBootSet: bootSet) else { return nil }
  return RunningSystem(
    train: train, slot: slot, kernelDigest: kernel, systemCallTable: runningSystemCallTable,
    softRebootAvailable: softRebootAvailable, kernelTrain: kernelTrain)
}
