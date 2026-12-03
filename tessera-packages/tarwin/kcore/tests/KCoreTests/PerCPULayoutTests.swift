import KCore
import Testing

@Test func perCPUSectionLayoutPlacesTypesWithExactAlignmentAndStride() {
  var layout = PerCPUSectionLayout()
  let byte = layout.place(UInt8.self)
  let word = layout.place(UInt64.self)
  let half = layout.place(UInt32.self)

  #expect(byte?.byteOffset == 0)
  #expect(byte?.byteStride == 1)
  #expect(byte?.byteAlignment == 1)
  #expect(word?.byteOffset == 8)
  #expect(word?.byteStride == 8)
  #expect(word?.byteAlignment == 8)
  #expect(half?.byteOffset == 16)
  #expect(half?.byteStride == 4)
  #expect(half?.byteAlignment == 4)
  #expect(layout.size == 20)
  #expect(layout.alignment == 8)
  #expect(layout.blockStride == 24)
}

@Test func perCPUSectionComputesReplicatedBlockBasesWithoutOverflow() {
  var layout = PerCPUSectionLayout()
  _ = layout.place(UInt64.self)
  #expect(layout.blockBase(forCPU: 0, firstBlock: 0x8000) == 0x8000)
  #expect(layout.blockBase(forCPU: 3, firstBlock: 0x8000) == 0x8018)
  #expect(layout.blockBase(forCPU: -1, firstBlock: 0x8000) == nil)
  #expect(layout.blockBase(forCPU: 0, firstBlock: 0x8001) == nil)
  #expect(layout.blockBase(forCPU: Int.max, firstBlock: 0x8000) == nil)

  let empty = PerCPUSectionLayout()
  #expect(empty.blockStride == nil)
  #expect(empty.blockBase(forCPU: 0, firstBlock: 0x8000) == nil)
}

@Test func perCPUVariableSlotResolvesOnlyValidatedAlignedLayoutStorage() {
  var layout = PerCPUSectionLayout()
  guard let byte = layout.place(UInt8.self), let word = layout.place(UInt64.self) else {
    Issue.record()
    return
  }

  var storage = [UInt64](repeating: 0, count: 4)
  storage.withUnsafeMutableBytes { bytes in
    guard let base = bytes.baseAddress else { Issue.record(); return }
    let baseAddress = UInt64(UInt(bitPattern: base))
    guard baseAddress % 8 == 0, let slot = word.slot(inBlockBase: baseAddress, section: layout) else {
      Issue.record()
      return
    }
    slot.pointee = 0xfeed_face_cafe_beef
    #expect(bytes.load(fromByteOffset: 8, as: UInt64.self) == 0xfeed_face_cafe_beef)

    let byteSlot = byte.slot(inBlockBase: baseAddress, section: layout)
    #expect(byteSlot != nil)
    let misaligned = word.slot(inBlockBase: baseAddress + 1, section: layout)
    #expect(misaligned == nil)
    let zero = word.slot(inBlockBase: 0, section: layout)
    #expect(zero == nil)

    var smaller = PerCPUSectionLayout()
    _ = smaller.place(UInt8.self)
    #expect(word.slot(inBlockBase: baseAddress, section: smaller) == nil)
  }
}

@Test func perCPUSectionBlockAlignmentRaisesStrideAndRefusesLooserBases() {
  var layout = PerCPUSectionLayout()
  guard let word = layout.place(UInt64.self), let byte = layout.place(UInt8.self) else {
    Issue.record()
    return
  }
  let natural = layout.blockStride
  let raised = layout.requireBlockAlignment(64)
  // A value that is not a power of two is refused; a looser demand is
  // accepted and changes nothing.
  let odd = layout.requireBlockAlignment(48)
  let none = layout.requireBlockAlignment(0)
  let looser = layout.requireBlockAlignment(2)
  #expect(raised && !odd && !none && looser)
  guard let stride = layout.blockStride, let natural else {
    Issue.record()
    return
  }
  #expect(stride % 64 == 0)
  #expect(stride >= natural)
  // Placements made before the demand keep their offsets.
  #expect(layout.contains(offset: word))
  #expect(layout.contains(offset: byte))

  let first: UInt64 = 0x10000
  #expect(layout.validBlockBase(first))
  #expect(!layout.validBlockBase(first + 8))
  #expect(layout.blockBase(forCPU: 0, firstBlock: first + 8) == nil)
  // Every CPU's block honours the alignment and blocks do not overlap.
  var previous: UInt64? = nil
  for cpu in 0..<5 {
    guard let base = layout.blockBase(forCPU: cpu, firstBlock: first) else {
      Issue.record()
      return
    }
    #expect(base % 64 == 0)
    if let previous { #expect(base - previous >= UInt64(layout.size)) }
    previous = base
    #expect(word.slot(inBlockBase: base + 8, section: layout) == nil)
  }
}
