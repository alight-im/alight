import Foundation
import KCore
import Testing


private final class PerCPUBlockToken {}

private struct PerCPUBlockReferenceBox {
  var token: PerCPUBlockToken
}

private struct PerCPUBlockControl {
  var owner: UInt64
  var flags: UInt32
  var generation: UInt8
}

private func makeScaleLayout() -> (PerCPUSectionLayout, PerCPUVariableOffset<UInt64>)? {
  var layout = PerCPUSectionLayout()
  guard let word = layout.place(UInt64.self), layout.requireBlockAlignment(64) else { return nil }
  return (layout, word)
}

private func scaleNanoseconds(_ duration: ContinuousClock.Duration) -> Double {
  Double(duration.components.seconds) * 1e9 + Double(duration.components.attoseconds) / 1e9
}

@Test func perCPUBlockFormatsIndependentTypedSlotsAcrossEveryCPU() {
  var layout = PerCPUSectionLayout()
  guard let control = layout.place(PerCPUBlockControl.self),
    let counter = layout.place(UInt64.self),
    layout.requireBlockAlignment(64),
    let stride = layout.blockStride
  else {
    Issue.record()
    return
  }

  let cpuCount = 4
  let used = stride * cpuCount
  let allocated = used + stride
  let raw = UnsafeMutableRawPointer.allocate(byteCount: allocated, alignment: 64)
  defer { raw.deallocate() }
  for byte in 0..<allocated {
    raw.storeBytes(of: UInt8(0xa5), toByteOffset: byte, as: UInt8.self)
  }
  let storage = UnsafeMutableRawBufferPointer(start: raw, count: allocated)

  guard let block = PerCPUBlock(storage: storage, cpuCount: cpuCount, layout: layout) else {
    Issue.record()
    return
  }
  #expect(block.cpuCount == cpuCount)
  #expect(block.blockStride == stride)
  #expect(block.usedBytes == used)
  #expect(block.firstBlock == UInt64(UInt(bitPattern: raw)))

  unsafe block.zeroUsedBytes()
  for byte in 0..<used {
    #expect(raw.load(fromByteOffset: byte, as: UInt8.self) == 0)
  }
  // The page-rounded tail is outside the block array: zeroing the blocks may
  // not eat unrelated storage merely because the caller handed it one buffer.
  for byte in used..<allocated {
    #expect(raw.load(fromByteOffset: byte, as: UInt8.self) == 0xa5)
  }

  for cpu in 0..<cpuCount {
    let initializedControl = unsafe block.initializeSlot(
      control, forCPU: cpu,
      to: PerCPUBlockControl(
        owner: UInt64(cpu + 1) * 0x1000, flags: UInt32(cpu), generation: UInt8(cpu + 7)))
    let initializedCounter = unsafe block.initializeSlot(
      counter, forCPU: cpu, to: UInt64(cpu + 1) * 0x1_0000_0001)
    #expect(initializedControl)
    #expect(initializedCounter)
  }

  // The same offset in every replicated block is independent storage. If any
  // slot overlapped, one CPU's value would rewrite another CPU's value here.
  for cpu in 0..<cpuCount {
    let observed = unsafe block.withSlot(counter, forCPU: cpu) { $0 }
    #expect(observed == UInt64(cpu + 1) * 0x1_0000_0001)
    guard let controlSlot = unsafe block.slot(control, forCPU: cpu) else {
      Issue.record()
      return
    }
    #expect(controlSlot.pointee.owner == UInt64(cpu + 1) * 0x1000)
    #expect(controlSlot.pointee.flags == UInt32(cpu))
    #expect(controlSlot.pointee.generation == UInt8(cpu + 7))
  }

  // Distinct variables in one block are disjoint as well as distinct CPUs.
  for cpu in 0..<cpuCount {
    guard let controlSlot = unsafe block.slot(control, forCPU: cpu),
      let counterSlot = unsafe block.slot(counter, forCPU: cpu)
    else {
      Issue.record()
      return
    }
    let controlAddress = UInt(bitPattern: controlSlot)
    let counterAddress = UInt(bitPattern: counterSlot)
    let controlEnd = controlAddress + UInt(MemoryLayout<PerCPUBlockControl>.stride)
    let counterEnd = counterAddress + UInt(MemoryLayout<UInt64>.stride)
    #expect(controlEnd <= counterAddress || counterEnd <= controlAddress)
  }
}

@Test func perCPUBlockRefusesBadPopulationStorageAndLayoutShapes() {
  var layout = PerCPUSectionLayout()
  guard let control = layout.place(PerCPUBlockControl.self),
    let counter = layout.place(UInt64.self),
    layout.requireBlockAlignment(64),
    let stride = layout.blockStride
  else {
    Issue.record()
    return
  }

  let cpuCount = 2
  let allocated = stride * (cpuCount + 1)
  let raw = UnsafeMutableRawPointer.allocate(byteCount: allocated, alignment: 64)
  defer { raw.deallocate() }
  let storage = UnsafeMutableRawBufferPointer(start: raw, count: allocated)

  let zeroCPURefused = PerCPUBlock(storage: storage, cpuCount: 0, layout: layout) == nil
  #expect(zeroCPURefused)
  let short = UnsafeMutableRawBufferPointer(start: raw, count: stride * cpuCount - 1)
  let shortStorageRefused = PerCPUBlock(storage: short, cpuCount: cpuCount, layout: layout) == nil
  #expect(shortStorageRefused)
  let misaligned = UnsafeMutableRawBufferPointer(start: raw.advanced(by: 8), count: allocated - 8)
  let misalignedRefused = PerCPUBlock(storage: misaligned, cpuCount: cpuCount, layout: layout) == nil
  #expect(misalignedRefused)

  guard let block = PerCPUBlock(storage: storage, cpuCount: cpuCount, layout: layout) else {
    Issue.record()
    return
  }
  let negativeCPUBase = block.blockBase(forCPU: -1)
  let pastEndCPUBase = block.blockBase(forCPU: cpuCount)
  let pastEndSlot = unsafe block.slot(counter, forCPU: cpuCount)
  let pastEndBytes = unsafe block.blockBytes(forCPU: cpuCount)
  let pastEndAccess = unsafe block.withSlot(counter, forCPU: cpuCount) { $0 }
  #expect(negativeCPUBase == nil)
  #expect(pastEndCPUBase == nil)
  #expect(pastEndSlot == nil)
  #expect(pastEndBytes == nil)
  #expect(pastEndAccess == nil)

  // A variable whose offset and extent do not fit this layout is not a slot
  // in it, even when the raw memory itself is valid. Independent layouts with
  // the same shape are semantically interchangeable; provenance beyond shape
  // remains the documented caller invariant of the unsafe slot API.
  var otherLayout = PerCPUSectionLayout()
  for _ in 0..<5 { _ = otherLayout.place(UInt64.self) }
  guard let foreign = otherLayout.place(UInt64.self) else {
    Issue.record()
    return
  }
  let foreignSlot = unsafe block.slot(foreign, forCPU: 0)
  #expect(foreignSlot == nil)
  #expect(control.byteStride == MemoryLayout<PerCPUBlockControl>.stride)
}

@Test func perCPUSectionRefusesAReplicatedBlockExtentThatWrapsTheAddressSpace() {
  var layout = PerCPUSectionLayout()
  guard layout.place(UInt64.self) != nil, layout.place(UInt8.self) != nil,
    layout.requireBlockAlignment(8), let stride = layout.blockStride
  else {
    Issue.record()
    return
  }
  // The trailing byte makes the aligned stride (normally sixteen) larger than
  // the block alignment (eight), so there is an aligned high base whose first
  // byte exists but whose padded extent does not.
  #expect(stride > layout.alignment)

  let exactTopBase = UInt64.max - UInt64(stride - 1)
  let overflowingBase = exactTopBase + UInt64(layout.alignment)
  #expect(layout.validBlockBase(overflowingBase))
  #expect(!layout.validBlockExtent(overflowingBase))
  #expect(layout.blockBase(forCPU: 0, firstBlock: overflowingBase) == nil)

  // The highest base that does fit remains valid exactly to the end of the
  // address space; the next replicated block cannot be formed without wrap.
  #expect(layout.blockBase(forCPU: 0, firstBlock: exactTopBase) == exactTopBase)
  #expect(layout.blockBase(forCPU: 1, firstBlock: exactTopBase) == nil)
}


@Test func perCPUBlockInitializationAndDeinitializationFormTheExactOwnershipEdge() {
  var layout = PerCPUSectionLayout()
  guard let boxVariable = layout.place(PerCPUBlockReferenceBox.self),
    let stride = layout.blockStride
  else {
    Issue.record()
    return
  }
  let alignment = layout.alignment
  let raw = UnsafeMutableRawPointer.allocate(byteCount: stride, alignment: alignment)
  defer { raw.deallocate() }
  let storage = UnsafeMutableRawBufferPointer(start: raw, count: stride)
  guard let block = PerCPUBlock(storage: storage, cpuCount: 1, layout: layout) else {
    Issue.record()
    return
  }

  var strong: PerCPUBlockToken? = PerCPUBlockToken()
  weak let weakToken = strong
  var expectedIdentity: ObjectIdentifier?
  do {
    guard let token = strong else {
      Issue.record()
      return
    }
    expectedIdentity = ObjectIdentifier(token)
    let box = PerCPUBlockReferenceBox(token: token)
    let initialized = unsafe block.initializeSlot(boxVariable, forCPU: 0, to: box)
    #expect(initialized)
  }
  strong = nil

  // The initialized slot is the remaining owner: moving bytes into raw block
  // storage did not erase Swift ownership, and reading through the slot sees
  // the same object identity.
  #expect(weakToken != nil)
  let identityBefore = unsafe block.withSlot(boxVariable, forCPU: 0) { ObjectIdentifier($0.token) }
  #expect(identityBefore == expectedIdentity)

  // Deinitialization is the single destruction edge. After it, neither the
  // temporary box nor the block slot retains the token.
  let deinitialized = unsafe block.deinitializeSlot(boxVariable, forCPU: 0)
  let wrongCPUAccepted = unsafe block.deinitializeSlot(boxVariable, forCPU: 1)
  let wrongCPURefused = !wrongCPUAccepted
  #expect(deinitialized)
  #expect(weakToken == nil)
  #expect(wrongCPURefused)
}


@Test func perCPUVariableDeclaresTheSameTypedSlotInEveryReplicatedBlock() {
  var layout = PerCPUSectionLayout()
  guard let word = layout.place(UInt64.self), layout.requireBlockAlignment(64),
    let stride = layout.blockStride
  else {
    Issue.record()
    return
  }
  let cpuCount = 4
  let bytes = stride * cpuCount
  let raw = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 64)
  defer { raw.deallocate() }
  let storage = UnsafeMutableRawBufferPointer(start: raw, count: bytes)
  guard let block = PerCPUBlock(storage: storage, cpuCount: cpuCount, layout: layout),
    let variable = PerCPUVariable(block: block, offset: word)
  else {
    Issue.record()
    return
  }
  #expect(variable.cpuCount == cpuCount)
  #expect(variable.blockStride == stride)
  #expect(variable.offset.byteOffset == word.byteOffset)

  unsafe block.zeroUsedBytes()
  for cpu in 0..<cpuCount {
    let declaredSlot = unsafe variable.slot(forCPU: cpu)
    let blockSlot = unsafe block.slot(word, forCPU: cpu)
    #expect(declaredSlot == blockSlot)
    let initialized = unsafe variable.initialize(forCPU: cpu, to: UInt64(cpu + 3) * 0x101)
    #expect(initialized)
  }
  for cpu in 0..<cpuCount {
    let observed = unsafe variable.withSlot(forCPU: cpu) { value -> UInt64 in
      value &+= UInt64(cpu)
      return value
    }
    #expect(observed == UInt64(cpu + 3) * 0x101 + UInt64(cpu))
    #expect(variable.blockBase(forCPU: cpu) == block.blockBase(forCPU: cpu))
  }
  #expect(variable.blockBase(forCPU: cpuCount) == nil)
  let missingCPU = unsafe variable.withSlot(forCPU: cpuCount) { $0 }
  #expect(missingCPU == nil)

  var foreignLayout = PerCPUSectionLayout()
  for _ in 0..<8 { _ = foreignLayout.place(UInt64.self) }
  guard let foreign = foreignLayout.place(UInt64.self) else {
    Issue.record()
    return
  }
  #expect(PerCPUVariable(block: block, offset: foreign) == nil)
}

/// Resolving a variable in one CPU's block is address arithmetic. It must not
/// scan the variable declarations or walk backward across CPUs, so its cost
/// cannot follow the machine's CPU population. The larger case has more cache
/// footprint, leaving a bounded constant factor; a scan would follow the
/// 64-fold population ratio.
@Test func perCPUBlockSlotResolutionCostDoesNotFollowCPUPopulation() {
  guard let (layout, word) = makeScaleLayout(), let stride = layout.blockStride else {
    Issue.record()
    return
  }
  let clock = ContinuousClock()
  func cost(cpuCount: Int, rounds: Int) -> Double {
    let bytes = stride * cpuCount
    let raw = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 64)
    defer { raw.deallocate() }
    let storage = UnsafeMutableRawBufferPointer(start: raw, count: bytes)
    guard let block = PerCPUBlock(storage: storage, cpuCount: cpuCount, layout: layout),
      let variable = PerCPUVariable(block: block, offset: word)
    else {
      Issue.record("scale per-CPU variable refused")
      return .infinity
    }
    var best = Double.infinity
    let cpu = cpuCount - 1
    for _ in 0..<7 {
      var sink = 0
      let elapsed = clock.measure {
        for _ in 0..<rounds {
          guard let base = variable.blockBase(forCPU: cpu),
            let slot = unsafe variable.slot(forCPU: cpu)
          else {
            Issue.record("scale slot resolution failed")
            return
          }
          sink ^= Int(base & 0x7fff) ^ Int(UInt(bitPattern: slot) & 0x7fff)
        }
      }
      if sink == -1 { Issue.record("unreachable benchmark sink") }
      best = min(best, scaleNanoseconds(elapsed) / Double(rounds * 2))
    }
    return best
  }

  let small = cost(cpuCount: 8, rounds: 100_000)
  let large = cost(cpuCount: 512, rounds: 50_000)
  print("per-CPU slot resolution: \(small) ns at 8 CPUs, \(large) ns at 512 CPUs")
  #expect(large < small * 8 + 100)
}

@Test func perCPUBlockZeroingIsExactAcrossBaseAlignmentsAndOddSizes() {
  var layout = PerCPUSectionLayout()
  guard layout.place(UInt8.self) != nil, let stride = layout.blockStride else {
    Issue.record()
    return
  }
  #expect(stride == 1)

  let allocated = 160
  let raw = UnsafeMutableRawPointer.allocate(byteCount: allocated, alignment: 64)
  defer { raw.deallocate() }
  for byte in 0..<allocated {
    raw.storeBytes(of: UInt8(0x5a), toByteOffset: byte, as: UInt8.self)
  }

  for offset in 0..<8 {
    for cpuCount in [1, 2, 3, 7, 17, 31, 64] {
      for byte in 0..<allocated {
        raw.storeBytes(of: UInt8(0x5a), toByteOffset: byte, as: UInt8.self)
      }
      let base = raw.advanced(by: offset)
      let storage = UnsafeMutableRawBufferPointer(start: base, count: allocated - offset)
      guard let block = PerCPUBlock(storage: storage, cpuCount: cpuCount, layout: layout) else {
        Issue.record()
        continue
      }
      unsafe block.zeroUsedBytes()
      for byte in 0..<cpuCount {
        #expect(base.load(fromByteOffset: byte, as: UInt8.self) == 0)
      }
      // Both the byte before the replicated array and the first byte after
      // it are outside the block format and keep their seeded contents.
      if offset != 0 {
        #expect(base.load(fromByteOffset: -1, as: UInt8.self) == 0x5a)
      }
      #expect(base.load(fromByteOffset: cpuCount, as: UInt8.self) == 0x5a)
    }
  }
}
