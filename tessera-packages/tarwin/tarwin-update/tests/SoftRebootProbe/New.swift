// The new kernel of the soft-reboot probe: the kernel image inside the boot
// set the old kernel loaded, verified, measured, installed and entered. It
// is a position-independent kernel image, linked and signed as a release's
// is; it runs where the old kernel installed it, at physical addresses, so
// all of its code is PC-relative, and the one word of it that is relocated
// tells it the virtual base it was installed for. It checks, with
// the package's arrival check and TarwinBoot's own readers, that it was
// entered exactly as `tarboot` would have entered it (section 29.3 step 4)
// and how long the handover took.

import KCore
import Tarboot
import TarwinBoot
import TarwinUpdate
import TarwinUpdateAuthority

@_extern(c, "probe_slot") func probe_slot() -> UInt64

@_cdecl("probe_main")
public func probeMain() -> Never {
  let arrived = nanoseconds()
  put("SOFT-REBOOT-PROBE new kernel\n")
  let blockAddress = entryBlock()
  expect(blockAddress != 0 && blockAddress & 4095 == 0, 40)
  // What every entered kernel holds its entry to (UP-045): the block as the
  // kernel of the new train reads it, the boot set in memory as the one that
  // was measured, and this kernel's code as an installation of the image
  // inside it leaves it.
  let page = memory(stateAddress, 4096)
  var tpmPCR = InlineArray<32, UInt8>(repeating: 0)
  for i in 0..<32 { tpmPCR[i] = page[pcrBankOffset + 12 * 32 + i] }
  var history = InlineArray<2, TarwinTrainVersion>(repeating: oldTrain)
  history[1] = newTrain
  var span = history.mutableSpan
  let accepted = span.withUnsafeMutableBufferPointer { trains in
    acceptSoftReboot(
      blockAddress: blockAddress, memory: MachineMemory(), currentTrain: newTrain,
      trainHistory: UnsafeBufferPointer(trains), softRebootPCR: tpmPCR,
      initialPCR: .init(repeating: 0), installedMachine: elfMachine)
  }
  let arrival: SoftRebootArrival
  switch accepted {
  case .accepted(let found): arrival = found
  case .refused(let why):
    switch why {
    case .blockOutsideMemory: fail(41)
    case .handoff: fail(42)
    case .notSoftReboot: fail(43)
    case .bootSetOutsideMemory: fail(49)
    case .measurement: fail(52)
    case .kernelImage: fail(55)
    }
  }
  let info = arrival.info
  let mapAddress = info.mapAddress
  let mapCount = info.mapCount
  let map = UnsafeRawBufferPointer(memory(mapAddress, Int(mapCount) * 32))
  expect(info.slot == 1, 44)
  expect(info.panicRecord == 0, 45)
  expect(info.kernelPhysical == probe_image_start(), 46)
  // The image was relocated for the virtual base the block names, one of
  // the positions `tarboot` draws from; the old kernel's was another.
  guard let positions = KernelPositions(machine: elfMachine) else { fail(69) }
  expect(probe_slot() == info.kernelVirtual &+ 0x4000, 70)
  expect(positions.region.contains(info.kernelVirtual), 71)
  expect(arrival.kernel.base == probe_image_start() && arrival.kernel.end == probe_image_end(), 72)
  expect(info.entropy0 != state(.oldEntropy) && info.entropy0 | info.entropy4 != 0, 47)
  expect(info.year == oldTrain.year && info.month == oldTrain.month && info.week == oldTrain.week, 48)

  // Exactly one event was logged: this soft reboot's.
  let bootSet = UnsafeRawBufferPointer(memory(info.bootSet, Int(info.bootSetSize)))
  let digest = SHA256.hash(bootSet)
  let log = UnsafeRawBufferPointer(memory(info.logAddress, Int(info.logSize)))
  guard let format = EventLogFormat(log) else { fail(53) }
  var at = format.firstEvent
  var events = 0
  while at < log.count, let event = format.event(log, at: at) {
    events += 1
    at = event.payload.upperBound
  }
  expect(events == 1, 51)
  func readsBack(_ extent: Range<UInt64>) -> Bool {
    // With translation and caching off, what this processor reads is what
    // memory holds: the bytes must be the measured ones.
    if extent.lowerBound == info.bootSet {
      return SHA256.hash(
        UnsafeRawBufferPointer(memory(extent.lowerBound, Int(extent.upperBound - extent.lowerBound))))
        == digest
    }
    return installedKernelCodeMatches(
      bootSet: bootSet, machine: elfMachine, physical: extent.lowerBound, memory: MachineMemory())
      != nil
  }

  // The processor state of section 6.6.
  var images = InlineArray<2, Range<UInt64>>(repeating: 0..<1)
  images[0] = info.bootSet..<(info.bootSet + info.bootSetSize)
  images[1] = probe_image_start()..<probe_image_end()
  var imageSpan = images.mutableSpan
  let entered = imageSpan.withUnsafeMutableBufferPointer {
    entryStateValid(block: blockAddress, images: UnsafeBufferPointer($0), readsBack: readsBack)
  }
  expect(entered, 56)
  expect(readsBack(images[0]) && readsBack(images[1]), 57)
  expect(secondaryHeld(), 58)

  // The slot's try was consumed as tarboot would have consumed it.
  var slots = EncodedProtectedSlotStore(backend: MachineSlotVariable())
  guard let configuration = slots.read() else { fail(59) }
  expect(
    configuration.active == 1 && !configuration.b.confirmed
      && UInt64(configuration.b.tries) + 1 == state(.triesBefore), 60)

  // The memory map: this kernel, its boot set and its block are claimed;
  // the old kernel's handoff and the trampoline are free again.
  func kind(at address: UInt64) -> UInt32? {
    for i in 0..<Int(mapCount) {
      let base = map.loadUnaligned(fromByteOffset: i * 32, as: UInt64.self)
      let length = map.loadUnaligned(fromByteOffset: i * 32 + 8, as: UInt64.self)
      if address >= base && address - base < length {
        return map.loadUnaligned(fromByteOffset: i * 32 + 16, as: UInt32.self)
      }
    }
    return nil
  }
  expect(kind(at: probe_image_end() - 1) == MemoryKind.reserved, 61)
  expect(kind(at: info.bootSet) == MemoryKind.bootSet, 62)
  expect(kind(at: blockAddress) == MemoryKind.bootInformation, 63)
  expect(kind(at: ramBase + 0x100_0000) == MemoryKind.usable, 64)
  expect(kind(at: ramBase + 0x101_0000) == MemoryKind.usable, 65)
  expect(kind(at: reservedRange.base) == MemoryKind.usable, 66)
  expect(kind(at: state(.oldKernelBase)) == MemoryKind.usable, 67)

  let started = state(.quiesceStarted)
  expect(started != 0 && softRebootWithinTarget(quiesceStarted: started, servicesRunning: arrived), 68)
  put("SOFT-REBOOT-PROBE handover microseconds ")
  putDecimal((arrived - started) / 1000)
  put("\nSOFT-REBOOT-PROBE PASS\n")
  probe_exit(0)
}
