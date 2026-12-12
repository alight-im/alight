import Dispatch
import TarwinProbeKernel
import Testing

// The architecture port's report of the hit running on this CPU, which the
// helper entry points link against. The meter evidence under test enters no
// probe text.
@_cdecl("tarwin_probe_current_frame")
func scaleProbeCurrentFrame() -> UnsafeMutableRawPointer? { nil }

// Tarwin §34 massive-scale conformance over §27.2/§32 instruction-meter
// evidence: the maximum 4,096-CPU population is represented completely, a
// partial boot failure resumes without rearming hardware, and the finished
// population is exact rather than merely nonzero. Host component evidence;
// the on-target acceptance keys still require execution on Tarwin.

@Test func maximumProbeInstructionMeterPopulationArmsExactlyOnceAcrossRetries() {
  let cpus: UInt64 = 4_096
  guard let layout = ProbeInstructionMeterStorageLayout(cpus: cpus) else {
    Issue.record("maximum CPU population has no meter-evidence layout")
    return
  }
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: layout.totalBytes, alignment: 4096)
  let meters = UnsafeMutablePointer<ProbeInstructionMeters>.allocate(capacity: 1)
  defer {
    meters.deinitialize(count: 1)
    meters.deallocate()
    backing.deallocate()
  }
  guard layout.install(storage: backing, metersAt: meters) != nil else {
    Issue.record("maximum CPU population meter evidence did not install")
    return
  }

  var operations = [UInt64](repeating: 0, count: Int(cpus))
  let refusal: UInt64 = 4_093
  let first = meters.pointee.armAll { cpu in
    operations[Int(cpu)] += 1
    return cpu != refusal
  }
  #expect(first == .refused(cpu: refusal, newlyArmed: refusal))
  let populationArmedAfterFirst = meters.pointee.armed(cpus: cpus)
  #expect(!populationArmedAfterFirst)
  for cpu in 0..<cpus {
    // The refusing CPU's operation ran once — the refusal is its answer —
    // while later CPUs were never visited in the stopped pass.
    let expected: UInt64 = cpu <= refusal ? 1 : 0
    let cpuArmed = meters.pointee.armed(cpu: cpu)
    #expect(operations[Int(cpu)] == expected, "first pass operation count at CPU \(cpu)")
    #expect(cpuArmed == (cpu < refusal))
  }

  let second = meters.pointee.armAll { cpu in
    operations[Int(cpu)] += 1
    return true
  }
  #expect(second == .armed(newlyArmed: cpus - refusal))
  let populationArmedAfterRetry = meters.pointee.armed(cpus: cpus)
  #expect(populationArmedAfterRetry)
  for cpu in 0..<cpus {
    let cpuArmed = meters.pointee.armed(cpu: cpu)
    // Every successfully armed CPU was reserved exactly once across both
    // passes; only the refusing CPU's operation ran again, because its first
    // refusal completed no reservation.
    let expected: UInt64 = cpu == refusal ? 2 : 1
    #expect(operations[Int(cpu)] == expected, "retried operation count at CPU \(cpu)")
    #expect(cpuArmed)
  }

  // Once evidence is complete, a repeated boot pass is a fixed no-op rather
  // than another architecture-reservation pass over the maximum population.
  let third = meters.pointee.armAll { cpu in
    operations[Int(cpu)] += 1
    return true
  }
  #expect(third == .armed(newlyArmed: 0))
  // The total is one reservation per CPU plus the one refused attempt: no
  // success was ever repeated, so no hardware counter was rearmed.
  #expect(operations.reduce(UInt64(0), +) == cpus + 1)
  let outOfPopulationArmed = meters.pointee.armed(cpu: cpus)
  let overPopulationArmed = meters.pointee.armed(cpus: cpus + 1)
  let emptyPopulationArmed = meters.pointee.armed(cpus: 0)
  let smallerPopulationArmed = meters.pointee.armed(cpus: cpus - 1)
  #expect(!outOfPopulationArmed)
  #expect(!overPopulationArmed)
  #expect(!emptyPopulationArmed)
  // Even with every bit in the exact population armed, a smaller population
  // is not admission evidence: the constant monotone count is authoritative
  // only for the population the bitset represents exactly.
  #expect(!smallerPopulationArmed)
}

@Test func concurrentMaximumProbeInstructionMeterRecordingAdmitsEachCpuExactlyOnce() {
  let cpus: UInt64 = 4_096
  guard let layout = ProbeInstructionMeterStorageLayout(cpus: cpus) else {
    Issue.record("maximum CPU population has no meter-evidence layout")
    return
  }
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: layout.totalBytes, alignment: 4096)
  let meters = UnsafeMutablePointer<ProbeInstructionMeters>.allocate(capacity: 1)
  defer {
    meters.deinitialize(count: 1)
    meters.deallocate()
    backing.deallocate()
  }
  guard layout.install(storage: backing, metersAt: meters) != nil else {
    Issue.record("maximum CPU population meter evidence did not install")
    return
  }

  // Record every CPU twice concurrently. Each result byte has one writer, so
  // the test can count the exact winners without adding lock noise to the
  // bitset under test. The atomic evidence must choose exactly one recording
  // publication per CPU however the two attempts interleave.
  let attempts = Int(cpus) * 2
  let results = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: attempts)
  results.initialize(repeating: 0)
  defer {
    results.deinitialize()
    results.deallocate()
  }
  DispatchQueue.concurrentPerform(iterations: attempts) { attempt in
    if meters.pointee.recordArmed(cpu: UInt64(attempt / 2)) {
      results[attempt] = 1
    }
  }

  var recordings: UInt64 = 0
  for index in 0..<attempts { recordings += UInt64(results[index]) }
  #expect(recordings == cpus)
  let populationArmedAfterRace = meters.pointee.armed(cpus: cpus)
  #expect(populationArmedAfterRace)
  for cpu in 0..<cpus {
    let cpuArmed = meters.pointee.armed(cpu: cpu)
    let repeatedRecord = meters.pointee.recordArmed(cpu: cpu)
    #expect(cpuArmed)
    #expect(!repeatedRecord)
  }
  let populationArmedAfterRepeats = meters.pointee.armed(cpus: cpus)
  #expect(populationArmedAfterRepeats)
}

@Test func maximumProbeInstructionMeterSourceServesExactConcurrentPopulationReads() {
  let cpus: UInt64 = 4_096
  guard let layout = ProbeInstructionMeterStorageLayout(cpus: cpus) else {
    Issue.record("maximum CPU population has no meter-evidence layout")
    return
  }
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: layout.totalBytes, alignment: 4096)
  let meters = UnsafeMutablePointer<ProbeInstructionMeters>.allocate(capacity: 1)
  let counters = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: Int(cpus))
  defer {
    meters.deinitialize(count: 1)
    meters.deallocate()
    backing.deallocate()
    counters.deinitialize()
    counters.deallocate()
  }
  guard layout.install(storage: backing, metersAt: meters) != nil else {
    Issue.record("maximum CPU population meter evidence did not install")
    return
  }
  for cpu in 0..<Int(cpus) {
    // A large, distinct, never-zero reading per CPU. The reader is the host
    // stand-in for the architecture's kernel-mode retired-instruction
    // counter; the evidence object, not the counter value, gates admission.
    counters[cpu] = 0x1_0000_0000 &+ UInt64(cpu) &* 0x1_0001
  }

  let source = ProbeInstructionMeterSource(
    evidence: UnsafePointer(meters), owner: UnsafeRawPointer(counters.baseAddress)
  ) { owner, cpu in
    guard let owner else { return 0 }
    return owner.assumingMemoryBound(to: UInt64.self)[Int(cpu)]
  }
  #expect(source.cpus == cpus)
  #expect(source.hasEvidence(UnsafePointer(meters)))
  #expect(!source.admissionArmed)
  #expect(source.read(cpu: 0) == nil)

  // Every CPU except the last has evidence. Reads already serve that armed
  // majority exactly, while the one missing CPU and population admission are
  // still refused; neither a foreign CPU nor a zero-valued hardware answer is
  // synthesized by the source.
  for cpu in 0..<(cpus - 1) {
    let recorded = meters.pointee.recordArmed(cpu: cpu)
    #expect(recorded)
  }
  #expect(!source.admissionArmed)
  #expect(source.armed(cpu: 0))
  #expect(!source.armed(cpu: cpus - 1))
  #expect(source.read(cpu: 0) == counters[0])
  #expect(source.read(cpu: cpus - 1) == nil)
  #expect(source.read(cpu: cpus) == nil)

  let finalRecorded = meters.pointee.recordArmed(cpu: cpus - 1)
  #expect(finalRecorded)
  #expect(source.admissionArmed)
  #expect(source.armed(cpu: cpus - 1))

  // Read the complete maximum population concurrently, four independent
  // samples per CPU. Every sample must be the exact counter for its own CPU:
  // no mis-indexed, zero or nil answer is acceptable anywhere in the full
  // population. Result bytes have one writer each, keeping measurement of the
  // production read path free of extra synchronization.
  let iterations = Int(cpus) * 4
  let results = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: iterations)
  results.initialize(repeating: 0)
  defer {
    results.deinitialize()
    results.deallocate()
  }
  DispatchQueue.concurrentPerform(iterations: iterations) { iteration in
    let cpu = UInt64(iteration % Int(cpus))
    if source.read(cpu: cpu) == counters[Int(cpu)] { results[iteration] = 1 }
  }
  var exactReads: UInt64 = 0
  for index in 0..<iterations { exactReads += UInt64(results[index]) }
  #expect(exactReads == cpus * 4)
  #expect(source.read(cpu: cpus) == nil)
  #expect(source.read(cpu: UInt64.max) == nil)
}

@Test func probeInstructionMeterStorageAtMaximumPopulationIsExactAndDisjoint() {
  let cpus: UInt64 = 4_096
  let layout = ProbeInstructionMeterStorageLayout(cpus: cpus)
  #expect(layout != nil)
  guard let layout else { return }
  #expect(UInt64(layout.totalBytes) >= ProbeInstructionMeters.storageBytes(cpus: cpus)!)

  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: layout.totalBytes, alignment: 4096)
  let meters = UnsafeMutablePointer<ProbeInstructionMeters>.allocate(capacity: 1)
  defer {
    backing.deallocate()
    meters.deallocate()
  }
  #expect(layout.valid(storage: backing))

  // The object cannot overlap any backing byte. Interpreting the start of the
  // backing allocation as the object location exercises the exact disjointness
  // refusal without relying on allocator behavior.
  let overlapping = backing.baseAddress!.assumingMemoryBound(to: ProbeInstructionMeters.self)
  #expect(layout.install(storage: backing, metersAt: overlapping) == nil)

  let short = UnsafeMutableRawBufferPointer(rebasing: backing[0..<(layout.totalBytes - 1)])
  #expect(!layout.valid(storage: short))
}
