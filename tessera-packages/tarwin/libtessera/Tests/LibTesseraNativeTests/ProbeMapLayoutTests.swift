import LibTesseraNative
import TarwinProbe
import Testing

// The service-facing probe-map layout is the same fixed-capacity arithmetic
// as the kernel's ProbeMapBackingPlan (PR-015), with the shared ring header
// of PR-049 added only when the complete Memory object size is requested.

private func kernelShape(_ shape: ProbeMapLayout.Shape) -> TarwinProbe.ProbeMapShape {
  let kind: TarwinProbe.ProbeMapKind
  switch shape.kind {
  case .arrayMap: kind = .arrayMap
  case .hashTable: kind = .hashTable
  case .perCpu: kind = .perCpu
  case .ring: kind = .ring
  }
  return TarwinProbe.ProbeMapShape(
    kind: kind, capacity: shape.capacity, elementSize: shape.elementSize)
}

private func kernelBackingBytes(_ shape: ProbeMapLayout.Shape, cpus: UInt64) -> UInt64? {
  TarwinProbe.ProbeMapBackingPlan(
    shape: kernelShape(shape), cpus: cpus, byteQuota: UInt64.max)?.bytes
}

@Suite struct ProbeMapLayoutTests {
  @Test func exactMemoryExtentsForEveryMapFamily() {
    #expect(ProbeMapLayout.Kind.arrayMap.rawValue == 1)
    #expect(ProbeMapLayout.Kind.hashTable.rawValue == 2)
    #expect(ProbeMapLayout.Kind.perCpu.rawValue == 3)
    #expect(ProbeMapLayout.Kind.ring.rawValue == 4)

    let array = ProbeMapLayout.Shape(kind: .arrayMap, capacity: 3, elementSize: 8)
    #expect(ProbeMapLayout.backingBytes(shape: array, cpus: 1) == 24)
    #expect(ProbeMapLayout.memoryBytes(shape: array, cpus: 1) == 24)

    #expect(ProbeMapLayout.elementOffset(shape: array, cpus: 1, cpu: 0, index: 2) == 16)
    #expect(ProbeMapLayout.elementOffset(shape: array, cpus: 1, cpu: 1, index: 0) == nil)
    #expect(ProbeMapLayout.elementOffset(shape: array, cpus: 1, cpu: 0, index: 3) == nil)

    let perCPU = ProbeMapLayout.Shape(kind: .perCpu, capacity: 5, elementSize: 16)
    #expect(ProbeMapLayout.backingBytes(shape: perCPU, cpus: 4) == 320)
    #expect(ProbeMapLayout.memoryBytes(shape: perCPU, cpus: 4) == 320)
    #expect(ProbeMapLayout.elementOffset(shape: perCPU, cpus: 4, cpu: 2, index: 4) == 224)
    #expect(ProbeMapLayout.elementOffset(shape: perCPU, cpus: 4, cpu: 4, index: 0) == nil)
    // A per-CPU shape uses the processor count; the other families validate it
    // but do not copy their storage over it.
    #expect(ProbeMapLayout.backingBytes(shape: perCPU, cpus: 1) == 80)
    #expect(ProbeMapLayout.backingBytes(shape: array, cpus: 4) == 24)

    let hash = ProbeMapLayout.Shape(kind: .hashTable, capacity: 17, elementSize: 24)
    #expect(ProbeMapLayout.backingBytes(shape: hash, cpus: 1) == 17 * 24)
    #expect(ProbeMapLayout.memoryBytes(shape: hash, cpus: 1) == 17 * 24)

    let ring = ProbeMapLayout.Shape(kind: .ring, capacity: 64, elementSize: 24)
    #expect(ProbeMapLayout.backingBytes(shape: ring, cpus: 1) == 1_536)
    #expect(ProbeMapLayout.memoryBytes(shape: ring, cpus: 1) == 1_664)
    #expect(ProbeRingLayout.memoryBytes(capacity: 64, recordBytes: 24) == 1_664)
  }

  @Test func declarationsTheKernelWouldNotMakeHaveNoLayout() {
    #expect(!ProbeMapLayout.isValid(.init(kind: .arrayMap, capacity: 0, elementSize: 8)))
    #expect(
      !ProbeMapLayout.isValid(
        .init(kind: .arrayMap, capacity: ProbeMapLayout.maximumEntries + 1, elementSize: 8)))
    #expect(!ProbeMapLayout.isValid(.init(kind: .arrayMap, capacity: 1, elementSize: 0)))
    #expect(!ProbeMapLayout.isValid(.init(kind: .hashTable, capacity: 1, elementSize: 23)))
    #expect(!ProbeMapLayout.isValid(.init(kind: .ring, capacity: 32, elementSize: 8)))
    #expect(!ProbeMapLayout.isValid(.init(kind: .ring, capacity: 48, elementSize: 8)))
    #expect(!ProbeMapLayout.isValid(.init(kind: .ring, capacity: 64, elementSize: 257)))

    let array = ProbeMapLayout.Shape(kind: .arrayMap, capacity: 1, elementSize: 8)
    let perCPU = ProbeMapLayout.Shape(kind: .perCpu, capacity: 1, elementSize: 8)
    for cpus in [UInt64(0), ProbeMapLayout.maximumCpus + 1] {
      #expect(ProbeMapLayout.backingBytes(shape: array, cpus: cpus) == nil)
      #expect(ProbeMapLayout.backingBytes(shape: perCPU, cpus: cpus) == nil)
    }
    // The count reaches the kernel maximum, not one past it.
    #expect(ProbeMapLayout.backingBytes(shape: perCPU, cpus: ProbeMapLayout.maximumCpus) == 32_768)
  }

  @Test func multiplicationUsesTheKernelsDivisionFirstLimit() {
    let capacity = ProbeMapLayout.maximumEntries
    let largest = UInt64.max / capacity
    let exact = ProbeMapLayout.Shape(kind: .arrayMap, capacity: capacity, elementSize: largest)
    #expect(ProbeMapLayout.backingBytes(shape: exact, cpus: 1) == capacity * largest)
    // The backing extent is representable as a UInt64 but cannot be the byte
    // count of a Memory object in this process's address space.
    #expect(ProbeMapLayout.memoryBytes(shape: exact, cpus: 1) == nil)
    #expect(
      ProbeMapLayout.backingBytes(
        shape: .init(kind: .arrayMap, capacity: capacity, elementSize: largest + 1), cpus: 1) == nil)

    let perCPU = ProbeMapLayout.Shape(kind: .perCpu, capacity: 2, elementSize: 8)
    // Two processors times two entries times eight bytes is representable;
    // making the element one byte larger than the division-first boundary is
    // not a hidden wrapped allocation.
    #expect(ProbeMapLayout.backingBytes(shape: perCPU, cpus: 2) == 32)
  }

  @Test func backingExtentsMatchTheKernelPlanAcrossTheShapeSpace() {
    var state: UInt64 = 0x9e37_79b9_7f4a_7c15
    let kinds: [ProbeMapLayout.Kind] = [.arrayMap, .hashTable, .perCpu, .ring]
    let capacities: [UInt64] = [
      0, 1, 2, 17, 31, 32, 48, 63, 64, 128, 1_024, 65_536, 65_537,
      ProbeMapLayout.maximumEntries, ProbeMapLayout.maximumEntries + 1,
    ]
    let elements: [UInt64] = [0, 1, 2, 7, 8, 16, 23, 24, 25, 40, 256, 257]
    let processorCounts: [UInt64] = [0, 1, 2, 3, 64, 4_096, 4_097]

    for step in 0..<2_000 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      let kind = kinds[Int((state >> 8) & 3)]
      let capacity = capacities[Int((state >> 16) % UInt64(capacities.count))]
      var element = elements[Int((state >> 24) % UInt64(elements.count))]
      if step % 11 == 0 {
        element = UInt64.max / max(capacity, 1)
      } else if step % 13 == 0 {
        element = UInt64.max
      }
      let cpus = processorCounts[Int((state >> 32) % UInt64(processorCounts.count))]
      let shape = ProbeMapLayout.Shape(kind: kind, capacity: capacity, elementSize: element)

      #expect(
        ProbeMapLayout.backingBytes(shape: shape, cpus: cpus) == kernelBackingBytes(shape, cpus: cpus),
        Comment(rawValue: "kind \(kind) capacity \(capacity) element \(element) cpus \(cpus)"))

      if kind == .arrayMap || kind == .perCpu {
        let cpu = (state >> 40) % (cpus + 2)
        let index = (state >> 48) % (capacity + 2)
        if cpus != 0 && cpus <= ProbeMapLayout.maximumCpus {
          let kernelOffset = TarwinProbe.mapOffset(
            kernelShape(shape), cpu, cpus, index, UInt64.max)
          let expectedOffset: UInt64? = kernelOffset == UInt64.max ? nil : kernelOffset
          #expect(
            ProbeMapLayout.elementOffset(shape: shape, cpus: cpus, cpu: cpu, index: index)
              == expectedOffset,
            Comment(rawValue: "offset kind \(kind) capacity \(capacity) element \(element)"
              + " cpus \(cpus) cpu \(cpu) index \(index)"))
        } else {
          // No attachment can exist for a processor population outside the
          // backing plan's machine-wide bounds.
          #expect(
            ProbeMapLayout.elementOffset(shape: shape, cpus: cpus, cpu: cpu, index: index) == nil)
        }
      }

      if kind == .ring, ProbeMapLayout.isValid(shape), cpus != 0,
        cpus <= ProbeMapLayout.maximumCpus
      {
        #expect(
          ProbeMapLayout.memoryBytes(shape: shape, cpus: cpus)
            == ProbeRingLayout.memoryBytes(capacity: capacity, recordBytes: Int(element)))
      }
    }
  }
}
