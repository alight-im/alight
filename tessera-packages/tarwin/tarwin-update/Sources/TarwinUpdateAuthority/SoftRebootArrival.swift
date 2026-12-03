import TarwinBoot
import TarwinUpdate

// Tarwin §29.3 step 4, on the side of the kernel that was entered: what it
// holds the handoff to before it trusts how it was entered (UP-045).
// Allocates nothing; the same check runs in a kernel image and on the hosted
// machine.

/// Physical memory as the entered kernel reads it before it has a memory
/// manager: the direct map, the identity map it was entered with, or the
/// hosted machine's region.
public protocol SoftRebootPhysicalMemory {
  /// The memory at `range`; nil when any of it is not memory of the machine.
  func bytes(_ range: PhysicalExtent) -> UnsafeMutableRawBufferPointer?
}

/// Why a kernel does not accept the way it was entered.
public enum SoftRebootArrivalRefusal: Equatable, Sendable {
  /// The block or the map it names is not memory of the machine.
  case blockOutsideMemory
  /// The block is not a valid one, or its producer is outside this train's
  /// window (§33.4).
  case handoff
  /// The block does not say it came from a soft reboot.
  case notSoftReboot
  /// The boot set or the event log it names is not memory of the machine.
  case bootSetOutsideMemory
  /// The last measurement is not PCR 12 extended with the boot set in
  /// memory, or the log does not replay to the TPM's PCR 12.
  case measurement
  /// The image at the kernel's address is not the boot set's kernel.
  case kernelImage
}

/// A soft reboot as the kernel it entered found it.
public struct SoftRebootArrival {
  public let info: BootInfo
  /// This kernel's image.
  public let kernel: PhysicalExtent
}

public enum SoftRebootArrivalResult {
  case accepted(SoftRebootArrival)
  case refused(SoftRebootArrivalRefusal)
}

/// What the kernel of `currentTrain` does first when it was entered with the
/// boot information block at `blockAddress` and that block may come from a
/// soft reboot: read the block with the checks of a boot through `tarboot`
/// and the 52-train window of `trainHistory`, and hold what it was handed to
/// what was measured: the boot set in memory is the one PCR 12 was last
/// extended with, the event log replays to `softRebootPCR` (PCR 12 as the
/// TPM reports it) from `initialPCR`, and the image this kernel runs is that
/// boot set's kernel.
///
/// `unwrittenImageBytes` is how much of its image, from the first byte, the
/// kernel has not written since it was entered (its code and constants, when
/// it has already stored into its data); nil when it has written none of it.
/// Only that much is compared with the boot set's kernel, and an image
/// shorter than it is refused.
///
/// `installedMachine` is the ELF machine of a kernel that `tarboot` or
/// `placeSoftRebootKernel` installed from its image file: the memory at the
/// kernel's address is then the installed image, not the file, and it is the
/// image's code that is held to the boot set's kernel
/// (`installedKernelCodeMatches`). Nil for a kernel that is entered as the
/// member's bytes themselves.
public func acceptSoftReboot<Memory: SoftRebootPhysicalMemory>(
  blockAddress: UInt64, memory: Memory, currentTrain: TarwinTrainVersion,
  trainHistory: UnsafeBufferPointer<TarwinTrainVersion>, softRebootPCR: InlineArray<32, UInt8>,
  initialPCR: InlineArray<32, UInt8>, unwrittenImageBytes: UInt64? = nil,
  installedMachine: UInt16? = nil
) -> SoftRebootArrivalResult {
  guard blockAddress != 0, blockAddress & 4095 == 0,
    let block = memory.bytes(PhysicalExtent(base: blockAddress, length: 4096))
  else { return .refused(.blockOutsideMemory) }
  // Where the map is comes from the block; the range is checked against the
  // machine's memory before it is read, and the reader checks it again.
  let mapAddress = UInt64(littleEndian: block.loadUnaligned(fromByteOffset: 16, as: UInt64.self))
  let mapCount = UInt64(littleEndian: block.loadUnaligned(fromByteOffset: 24, as: UInt64.self))
  guard mapCount != 0, mapCount < 1 << 20,
    let map = memory.bytes(PhysicalExtent(base: mapAddress, length: mapCount * 32))
  else { return .refused(.blockOutsideMemory) }
  guard
    let info = readHandoff(
      block: UnsafeRawBufferPointer(block), at: blockAddress, map: UnsafeRawBufferPointer(map),
      at: mapAddress, currentTrain: currentTrain, trainHistory: trainHistory)
  else { return .refused(.handoff) }
  guard info.security & 0x10 != 0 else { return .refused(.notSoftReboot) }
  guard info.bootSetSize != 0, info.logSize != 0,
    let bootSet = memory.bytes(PhysicalExtent(base: info.bootSet, length: info.bootSetSize)),
    let log = memory.bytes(PhysicalExtent(base: info.logAddress, length: info.logSize))
  else { return .refused(.bootSetOutsideMemory) }

  let events = UnsafeRawBufferPointer(log)
  guard let format = EventLogFormat(events) else { return .refused(.measurement) }
  var at = format.firstEvent
  var last: EventLogFormat.Entry? = nil
  while at < events.count, let event = format.event(events, at: at) {
    last = event
    at = event.payload.upperBound
  }
  guard at == events.count, let last, last.pcr == 12,
    Digest256(events, at: last.sha256) == SHA256.hash(UnsafeRawBufferPointer(bootSet)),
    let replayed = replayMeasuredPCR(events, index: 12, initial: initialPCR)
  else { return .refused(.measurement) }
  for i in 0..<32 where replayed[i] != softRebootPCR[i] { return .refused(.measurement) }

  if let installedMachine {
    guard
      let kernel = installedKernelCodeMatches(
        bootSet: UnsafeRawBufferPointer(bootSet), machine: installedMachine,
        physical: info.kernelPhysical, memory: memory)
    else { return .refused(.kernelImage) }
    return .accepted(SoftRebootArrival(info: info, kernel: kernel))
  }
  guard let image = kernelImage(ofBootSet: UnsafeRawBufferPointer(bootSet)), image.size != 0
  else { return .refused(.kernelImage) }
  let compared = unwrittenImageBytes ?? UInt64(image.size)
  guard compared != 0, compared <= UInt64(image.size),
    let running = memory.bytes(PhysicalExtent(base: info.kernelPhysical, length: compared))
  else { return .refused(.kernelImage) }
  for i in 0..<Int(compared) where running[i] != bootSet[image.offset + i] {
    return .refused(.kernelImage)
  }
  return .accepted(
    SoftRebootArrival(
      info: info, kernel: PhysicalExtent(base: info.kernelPhysical, length: UInt64(image.size))))
}

/// The same for the kernel that owns `window`, by default the window this
/// build states from `TARWIN-CHANGES.md` (UP-039).
public func acceptSoftReboot<Memory: SoftRebootPhysicalMemory>(
  blockAddress: UInt64, memory: Memory, window: TrainWindow = runningTrainWindow,
  softRebootPCR: InlineArray<32, UInt8>, initialPCR: InlineArray<32, UInt8>,
  unwrittenImageBytes: UInt64? = nil, installedMachine: UInt16? = nil
) -> SoftRebootArrivalResult {
  window.withHistory {
    acceptSoftReboot(
      blockAddress: blockAddress, memory: memory, currentTrain: window.current, trainHistory: $0,
      softRebootPCR: softRebootPCR, initialPCR: initialPCR,
      unwrittenImageBytes: unwrittenImageBytes, installedMachine: installedMachine)
  }
}
