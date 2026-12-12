import TarwinProbeKernel
import Testing

private func withMeters<R>(cpus: UInt64, _ body: (UnsafeMutablePointer<ProbeInstructionMeters>) -> R) -> R {
  let layout = ProbeInstructionMeterStorageLayout(cpus: cpus)!
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: layout.totalBytes, alignment: 4096)
  let object = UnsafeMutablePointer<ProbeInstructionMeters>.allocate(capacity: 1)
  defer {
    object.deinitialize(count: 1)
    object.deallocate()
    backing.deallocate()
  }
  #expect(layout.install(storage: backing, metersAt: object) == object)
  return body(object)
}

@Test func instructionMetersBeginUnarmedAndRecordOnlyPopulationCPUs() {
  withMeters(cpus: 130) { meters in
    let initiallyArmed = meters.pointee.armed(cpus: 130)
    let refusedOutOfRange = meters.pointee.recordArmed(cpu: 130)
    let cpu0Recorded = meters.pointee.recordArmed(cpu: 0)
    let cpu64Recorded = meters.pointee.recordArmed(cpu: 64)
    let cpu129Recorded = meters.pointee.recordArmed(cpu: 129)
    let cpu64Repeated = meters.pointee.recordArmed(cpu: 64)
    let cpu0Armed = meters.pointee.armed(cpu: 0)
    let cpu64Armed = meters.pointee.armed(cpu: 64)
    let cpu129Armed = meters.pointee.armed(cpu: 129)
    let cpu1Armed = meters.pointee.armed(cpu: 1)
    let populationArmed = meters.pointee.armed(cpus: 130)
    #expect(!initiallyArmed)
    #expect(!refusedOutOfRange)
    #expect(cpu0Recorded)
    #expect(cpu64Recorded)
    #expect(cpu129Recorded)
    #expect(!cpu64Repeated)
    #expect(cpu0Armed)
    #expect(cpu64Armed)
    #expect(cpu129Armed)
    #expect(!cpu1Armed)
    #expect(!populationArmed)
  }
}

@Test func instructionMeterPopulationAdmissionIsExactNotAMonotonePrefix() {
  withMeters(cpus: 4) { meters in
    // Arm only the highest CPU. The total count is now nonzero, but that
    // count says nothing about CPUs 0, 1 or 2; treating a smaller population
    // as a prefix query would admit a machine whose first CPUs have no
    // retired-instruction meter.
    let highRecorded = meters.pointee.recordArmed(cpu: 3)
    let highArmed = meters.pointee.armed(cpu: 3)
    #expect(highRecorded)
    #expect(highArmed)
    var population: UInt64 = 0
    while population < 4 {
      let partialAnswer = meters.pointee.armed(cpus: population)
      #expect(!partialAnswer)
      population += 1
    }
    let exactBeforeCompletion = meters.pointee.armed(cpus: 4)
    let overBeforeCompletion = meters.pointee.armed(cpus: 5)
    #expect(!exactBeforeCompletion)
    #expect(!overBeforeCompletion)

    // Completing the exact population is the only positive answer. The same
    // mismatched populations remain refusal evidence rather than becoming
    // approximately armed because enough unrelated CPUs have bits.
    let cpu0Recorded = meters.pointee.recordArmed(cpu: 0)
    let cpu1Recorded = meters.pointee.recordArmed(cpu: 1)
    let cpu2Recorded = meters.pointee.recordArmed(cpu: 2)
    let exactAfterCompletion = meters.pointee.armed(cpus: 4)
    #expect(cpu0Recorded)
    #expect(cpu1Recorded)
    #expect(cpu2Recorded)
    #expect(exactAfterCompletion)
    population = 0
    while population < 4 {
      let completedMismatchedAnswer = meters.pointee.armed(cpus: population)
      #expect(!completedMismatchedAnswer)
      population += 1
    }
    let overAfterCompletion = meters.pointee.armed(cpus: 5)
    #expect(!overAfterCompletion)
  }
}

@Test func instructionMeterArmingRetriesOnlyMissingCPUs() {
  withMeters(cpus: 5) { meters in
    var calls: [UInt64] = []
    let first = meters.pointee.armAll { cpu in
      calls.append(cpu)
      return cpu != 3
    }
    let armedAfterFirst = meters.pointee.armed(cpus: 5)
    #expect(first == .refused(cpu: 3, newlyArmed: 3))
    #expect(calls == [0, 1, 2, 3])
    #expect(!armedAfterFirst)

    calls.removeAll()
    let retry = meters.pointee.armAll { cpu in
      calls.append(cpu)
      return true
    }
    let armedAfterRetry = meters.pointee.armed(cpus: 5)
    #expect(retry == .armed(newlyArmed: 2))
    #expect(calls == [3, 4])
    #expect(armedAfterRetry)

    calls.removeAll()
    let complete = meters.pointee.armAll { cpu in
      calls.append(cpu)
      return true
    }
    #expect(complete == .armed(newlyArmed: 0))
    #expect(calls.isEmpty)
  }
}

@Test func instructionMeterSourceReadsRealCountersOnlyForArmedPopulationCPUs() {
  withMeters(cpus: 2) { meters in
    let source = ProbeInstructionMeterSource(evidence: UnsafePointer(meters), owner: nil) { _, cpu in
      100 + cpu
    }
    #expect(source.cpus == 2)
    #expect(source.hasEvidence(UnsafePointer(meters)))
    #expect(!source.admissionArmed)
    #expect(source.read(cpu: 0) == nil)

    let firstRecorded = meters.pointee.recordArmed(cpu: 0)
    #expect(firstRecorded)
    #expect(source.read(cpu: 0) == 100)
    #expect(source.read(cpu: 1) == nil)
    #expect(!source.admissionArmed)

    let secondRecorded = meters.pointee.recordArmed(cpu: 1)
    #expect(secondRecorded)
    #expect(source.admissionArmed)
    #expect(source.read(cpu: 1) == 101)
    #expect(source.read(cpu: 2) == nil)
  }
}

@Test func instructionMeterLayoutRefusesOverlappingObjectStorage() {
  let layout = ProbeInstructionMeterStorageLayout(cpus: 2)!
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: layout.totalBytes, alignment: 4096)
  defer { backing.deallocate() }
  let inside = backing.baseAddress!.assumingMemoryBound(to: ProbeInstructionMeters.self)
  #expect(layout.install(storage: backing, metersAt: inside) == nil)

  let object = UnsafeMutablePointer<ProbeInstructionMeters>.allocate(capacity: 1)
  defer { object.deallocate() }
  #expect(layout.install(storage: backing, metersAt: object) == object)
  object.deinitialize(count: 1)
  #expect(ProbeInstructionMeterStorageLayout(cpus: 0) == nil)
}
