// The new kernel of the soft-reboot probe: the image inside the boot set
// the old kernel loaded, verified, measured and entered. It checks, with
// TarwinBoot's own readers, that it was entered exactly as `tarboot` would
// have entered it (section 29.3 step 4) and how long the handover took.

import KCore
import TarwinBoot
import TarwinUpdate

@_cdecl("probe_main")
public func probeMain() -> Never {
  let arrived = nanoseconds()
  put("SOFT-REBOOT-PROBE new kernel\n")
  let blockAddress = entryBlock()
  expect(blockAddress != 0 && blockAddress & 4095 == 0, 40)
  let block = UnsafeRawBufferPointer(memory(blockAddress, 4096))
  let mapAddress = block.loadUnaligned(fromByteOffset: 16, as: UInt64.self)
  let mapCount = block.loadUnaligned(fromByteOffset: 24, as: UInt64.self)
  expect(mapAddress != 0 && mapCount != 0 && mapCount < 4096, 41)
  let map = UnsafeRawBufferPointer(memory(mapAddress, Int(mapCount) * 32))

  // The boot information block, as the kernel of the new train reads it.
  var history = InlineArray<2, TarwinTrainVersion>(repeating: oldTrain)
  history[1] = newTrain
  var span = history.mutableSpan
  let read: BootInfo? = span.withUnsafeMutableBufferPointer { trains in
    readHandoff(
      block: block, at: blockAddress, map: map, at: mapAddress, currentTrain: newTrain,
      trainHistory: UnsafeBufferPointer(trains))
  }
  guard let info = read else { fail(42) }
  expect(info.security & 0x10 != 0, 43)
  expect(info.slot == 1, 44)
  expect(info.panicRecord == 0, 45)
  expect(info.kernelPhysical == probe_image_start(), 46)
  expect(info.entropy0 != state(.oldEntropy) && info.entropy0 | info.entropy4 != 0, 47)
  expect(info.year == oldTrain.year && info.month == oldTrain.month && info.week == oldTrain.week, 48)

  // The boot set in memory is the one that was measured, and this kernel
  // is the image inside it.
  let bootSet = UnsafeRawBufferPointer(memory(info.bootSet, Int(info.bootSetSize)))
  guard let set = ProbeBootSet(bootSet) else { fail(49) }
  let digest = SHA256.hash(bootSet)
  let log = UnsafeRawBufferPointer(memory(info.logAddress, Int(info.logSize)))
  guard let format = EventLogFormat(log) else { fail(50) }
  var at = format.firstEvent
  var last: EventLogFormat.Entry? = nil
  var events = 0
  while at < log.count, let event = format.event(log, at: at) {
    last = event
    events += 1
    at = event.payload.upperBound
  }
  guard let last, events == 1, last.pcr == 12 else { fail(51) }
  expect(Digest256(log, at: last.sha256) == digest, 52)
  guard let replayed = replayMeasuredPCR(log, index: 12, initial: .init(repeating: 0)) else {
    fail(53)
  }
  let page = memory(stateAddress, 4096)
  for i in 0..<32 { expect(page[pcrBankOffset + 12 * 32 + i] == replayed[i], 54) }
  let textBytes = Int(probe_data_start() - probe_image_start())
  let running = memory(probe_image_start(), textBytes)
  expect(UInt64(textBytes) <= set.kernelSize, 55)
  func readsBack(_ extent: Range<UInt64>) -> Bool {
    // With translation and caching off, what this processor reads is what
    // memory holds: the bytes must be the measured ones.
    if extent.lowerBound == info.bootSet {
      return SHA256.hash(
        UnsafeRawBufferPointer(memory(extent.lowerBound, Int(extent.upperBound - extent.lowerBound))))
        == digest
    }
    for i in 0..<textBytes where running[i] != bootSet[Int(set.kernelOffset) + i] { return false }
    return true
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
