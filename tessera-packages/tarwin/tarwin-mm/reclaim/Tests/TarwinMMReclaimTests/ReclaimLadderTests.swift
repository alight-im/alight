import TarwinMM
import TarwinMMReclaim
import Testing

private func availability(
  purge: UInt64 = 0, evict: UInt64 = 0, compress: UInt64 = 0, swap: UInt64 = 0,
  swapEnabled: Bool = true
) -> ReclaimAvailability {
  return ReclaimAvailability(
    purgeVolatile: RungState(candidates: purge),
    evictCleanFile: RungState(candidates: evict),
    compressAnonymous: RungState(candidates: compress),
    swapCompressed: RungState(candidates: swap),
    swapEnabled: swapEnabled)
}

@Test func ladderTriesRungsInOrderAndSkipsEmptyOnes() {
  // Every rung populated: purging first, whatever the counts.
  #expect(nextRung(availability(purge: 1, evict: 9, compress: 9, swap: 9)) == .purgeVolatile)
  // Purge empty: clean file pages next.
  #expect(nextRung(availability(evict: 2, compress: 9, swap: 9)) == .evictCleanFile)
  // Only compression and swap populated: compression before swap.
  #expect(nextRung(availability(compress: 3, swap: 9)) == .compressAnonymous)
  // Only swap: swap when enabled.
  #expect(nextRung(availability(swap: 4)) == .swapCompressed)
  // Nothing anywhere: exhausted.
  #expect(nextRung(availability()) == .exhausted)
}

@Test func swapRungIsNeverSelectedOnSwaplessDevices() {
  // Sections 13.7 and TW-006: phones, tablets, consoles and home devices
  // never swap, however cold the pool is — the rung does not exist.
  #expect(nextRung(availability(swap: 100, swapEnabled: false)) == .exhausted)
  #expect(reclamationExhausted(availability(swap: 100, swapEnabled: false)) == true)
  #expect(reclamationExhausted(availability(swap: 1)) == false)
  for device in [SwapDeviceClass.phone, .tablet, .console, .homeDevice] {
    #expect(swapAllowed(device) == false)
  }
  for device in [SwapDeviceClass.laptop, .desktop, .server] {
    #expect(swapAllowed(device) == true)
  }
}

@Test func watermarkOrderingIsAContract() {
  #expect(ReclaimWatermarks(critical: 0, warning: 2, target: 4) == nil)
  #expect(ReclaimWatermarks(critical: 2, warning: 2, target: 4) == nil)
  #expect(ReclaimWatermarks(critical: 1, warning: 4, target: 4) == nil)
  #expect(ReclaimWatermarks(critical: 1, warning: 2, target: 4) != nil)
  // The machine-derived watermarks scale with memory and stay ordered at
  // every size, including tiny machines.
  var previousCritical: UInt64 = 0
  for total in [UInt64(1), 3, 16, 256, 4096, 1 << 20, 1 << 30] {
    let marks = watermarksForMachine(totalPages: total)
    #expect(marks.critical < marks.warning)
    #expect(marks.warning < marks.target)
    #expect(marks.critical >= previousCritical)
    previousCritical = marks.critical
  }
}

@Test func pressureLevelAndGoalFollowTheWatermarks() {
  guard let marks = ReclaimWatermarks(critical: 100, warning: 200, target: 400)
  else { Issue.record(); return }
  #expect(pressureLevel(freePages: 50, watermarks: marks) == .critical)
  #expect(pressureLevel(freePages: 100, watermarks: marks) == .critical)
  #expect(pressureLevel(freePages: 101, watermarks: marks) == .warning)
  #expect(pressureLevel(freePages: 199, watermarks: marks) == .warning)
  #expect(pressureLevel(freePages: 200, watermarks: marks) == nil)
  // The goal is the deficit to target, never negative.
  #expect(reclaimGoal(freePages: 0, watermarks: marks) == 400)
  #expect(reclaimGoal(freePages: 350, watermarks: marks) == 50)
  #expect(reclaimGoal(freePages: 400, watermarks: marks) == 0)
  #expect(reclaimGoal(freePages: 999, watermarks: marks) == 0)
}
