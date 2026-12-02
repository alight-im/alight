import Testing

@testable import TarwinProbe

@Test func backingPlanUsesOneExactExtentForEveryProbeMapKind() {
  let array = ProbeMapShape(kind: .arrayMap, capacity: 4, elementSize: 8)
  guard let arrayPlan = planProbeMapBacking(array, cpus: 3, byteQuota: 32) else {
    Issue.record("array plan")
    return
  }
  #expect(arrayPlan.copies == 1 && arrayPlan.entries == 4 && arrayPlan.bytes == 32)

  let perCpu = ProbeMapShape(kind: .perCpu, capacity: 4, elementSize: 8)
  guard let cpuPlan = planProbeMapBacking(perCpu, cpus: 3, byteQuota: 96) else {
    Issue.record("per-cpu plan")
    return
  }
  #expect(cpuPlan.copies == 3 && cpuPlan.entries == 12 && cpuPlan.bytes == 96)

  let hash = ProbeMapShape(kind: .hashTable, capacity: 4, elementSize: ProbeHashMap.entryBytes)
  guard let hashPlan = planProbeMapBacking(hash, cpus: 3, byteQuota: 96) else {
    Issue.record("hash plan")
    return
  }
  #expect(hashPlan.copies == 1 && hashPlan.entries == 4 && hashPlan.bytes == 96)

  let ring = ProbeMapShape(kind: .ring, capacity: 64, elementSize: 2)
  guard let ringPlan = planProbeMapBacking(ring, cpus: 3, byteQuota: 128) else {
    Issue.record("ring plan")
    return
  }
  #expect(ringPlan.copies == 1 && ringPlan.entries == 64 && ringPlan.bytes == 128)
}

@Test func backingPlanRejectsInvalidShapeCpuAndQuotaBeforeAllocation() {
  let array = ProbeMapShape(kind: .arrayMap, capacity: 4, elementSize: 8)
  #expect(planProbeMapBacking(array, cpus: 0, byteQuota: 32) == nil)
  #expect(planProbeMapBacking(array, cpus: 4097, byteQuota: 32) == nil)
  #expect(planProbeMapBacking(array, cpus: 1, byteQuota: 31) == nil)
  #expect(
    planProbeMapBacking(
      ProbeMapShape(kind: .arrayMap, capacity: 0, elementSize: 8), cpus: 1,
      byteQuota: 32) == nil)
  #expect(
    planProbeMapBacking(
      ProbeMapShape(kind: .ring, capacity: 3, elementSize: 8), cpus: 1,
      byteQuota: 4096) == nil)
  #expect(
    planProbeMapBacking(
      ProbeMapShape(kind: .hashTable, capacity: 4, elementSize: 8), cpus: 1,
      byteQuota: 4096) == nil)
}

@Test func backingPlanCalculatesLimitShapesWithoutOverflowing() {
  let capacity = ProbeLimit.entries
  let largestElement = UInt64.max / capacity
  let shape = ProbeMapShape(kind: .arrayMap, capacity: capacity, elementSize: largestElement)
  guard let plan = planProbeMapBacking(shape, cpus: 1, byteQuota: UInt64.max) else {
    Issue.record("maximum in-quota plan")
    return
  }
  #expect(plan.entries == capacity)
  #expect(plan.bytes == capacity * largestElement)
  #expect(
    planProbeMapBacking(
      ProbeMapShape(kind: .arrayMap, capacity: capacity, elementSize: largestElement + 1),
      cpus: 1, byteQuota: UInt64.max) == nil)
}

@Test func backingOwnersRequireExactlyThePlannedExtent() {
  let shape = ProbeMapShape(kind: .arrayMap, capacity: 2, elementSize: 8)
  guard let plan = planProbeMapBacking(shape, cpus: 1, byteQuota: 16) else {
    Issue.record("plan")
    return
  }
  #expect(plan.bytes == 16)
  var exactBacking = [UInt8](repeating: 1, count: 16)
  exactBacking.withUnsafeMutableBytes { memory in
    if ProbeElementMap(shape: shape, cpus: 1, byteQuota: 16, slots: memory) == nil {
      Issue.record("exact backing rejected")
    }
  }
  var shortBacking = [UInt8](repeating: 1, count: 15)
  shortBacking.withUnsafeMutableBytes { memory in
    if ProbeElementMap(shape: shape, cpus: 1, byteQuota: 16, slots: memory) != nil {
      Issue.record("short backing accepted")
    }
    #expect(memory.allSatisfy { $0 == 1 })
  }
}
