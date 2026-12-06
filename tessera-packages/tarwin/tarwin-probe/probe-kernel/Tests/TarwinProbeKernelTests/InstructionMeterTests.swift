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
    #expect(!meters.pointee.armed(cpus: 130))
    #expect(!meters.pointee.recordArmed(cpu: 130))
    #expect(meters.pointee.recordArmed(cpu: 0))
    #expect(meters.pointee.recordArmed(cpu: 64))
    #expect(meters.pointee.recordArmed(cpu: 129))
    #expect(!meters.pointee.recordArmed(cpu: 64))
    #expect(meters.pointee.armed(cpu: 0))
    #expect(meters.pointee.armed(cpu: 64))
    #expect(meters.pointee.armed(cpu: 129))
    #expect(!meters.pointee.armed(cpu: 1))
    #expect(!meters.pointee.armed(cpus: 130))
  }
}

@Test func instructionMeterArmingRetriesOnlyMissingCPUs() {
  withMeters(cpus: 5) { meters in
    var calls: [UInt64] = []
    let first = meters.pointee.armAll { cpu in
      calls.append(cpu)
      return cpu != 3
    }
    #expect(first == .refused(cpu: 3, newlyArmed: 3))
    #expect(calls == [0, 1, 2, 3])
    #expect(!meters.pointee.armed(cpus: 5))

    calls.removeAll()
    let retry = meters.pointee.armAll { cpu in
      calls.append(cpu)
      return true
    }
    #expect(retry == .armed(newlyArmed: 1))
    #expect(calls == [3])
    #expect(meters.pointee.armed(cpus: 5))

    calls.removeAll()
    let complete = meters.pointee.armAll { cpu in
      calls.append(cpu)
      return true
    }
    #expect(complete == .armed(newlyArmed: 0))
    #expect(calls.isEmpty)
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
