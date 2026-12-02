import TarwinImage
import Testing

private let architectures: [KernelImageArchitecture] = [.aarch64, .x64, .rv64]

@Suite struct KernelCodeModelTests {
  @Test(arguments: architectures)
  func everyPositionIsDistinctAlignedAndInTheUpperHalf(_ architecture: KernelImageArchitecture)
    throws
  {
    let region = kernelImageRegion(architecture)
    #expect(region.lowerBound >= 1 << 63)
    // Inside the upper 2^47 bytes every supported translation width has.
    #expect(region.lowerBound >= 0 &- (1 << 47))
    var previous: UInt64?
    // Sampling stride coprime to the position count visits a wide spread;
    // both ends are always checked.
    var indices: [UInt64] = [0, kernelImagePositionCount - 1]
    indices += stride(from: UInt64(1), to: kernelImagePositionCount, by: 4099)
    for index in indices.sorted() {
      let base = try #require(kernelImagePosition(architecture, index: index))
      #expect(base % architecture.pageBytes == 0)
      #expect(base % architecture.positionAlignment == 0)
      #expect(region.contains(base))
      // The largest admissible image still fits below the region's end.
      #expect(region.upperBound - base >= kernelImageByteLimit)
      #expect(kernelImagePositionIndex(architecture, base: base) == index)
      if let previous { #expect(base > previous) }
      previous = base
    }
    #expect(kernelImagePosition(architecture, index: kernelImagePositionCount) == nil)
  }

  @Test(arguments: architectures)
  func positionCountIsExactlyEighteenBits(_ architecture: KernelImageArchitecture) throws {
    // Position 2^18 - 1 exists, one alignment step past it does not.
    let last = try #require(
      kernelImagePosition(architecture, index: (1 << 18) - 1))
    #expect(kernelImagePositionIndex(architecture, base: last) != nil)
    #expect(
      kernelImagePositionIndex(architecture, base: last + architecture.positionAlignment) == nil)
  }

  @Test(arguments: architectures)
  func basesOutsideThePositionSetAreRefused(_ architecture: KernelImageArchitecture) throws {
    let page = architecture.pageBytes
    let base = try #require(kernelImagePosition(architecture, index: 77))
    #expect(kernelVirtualBaseIsAdmissible(architecture, base: base, bytes: 4 * page))
    #expect(!kernelVirtualBaseIsAdmissible(architecture, base: base + page, bytes: 4 * page))
    #expect(!kernelVirtualBaseIsAdmissible(architecture, base: base, bytes: 0))
    #expect(!kernelVirtualBaseIsAdmissible(architecture, base: base, bytes: page + 1))
    #expect(
      !kernelVirtualBaseIsAdmissible(
        architecture, base: base, bytes: kernelImageByteLimit + page))
    // Lower half, and just below the region.
    #expect(!kernelVirtualBaseIsAdmissible(architecture, base: 1 << 30, bytes: page))
    #expect(
      !kernelVirtualBaseIsAdmissible(
        architecture,
        base: kernelImageRegion(architecture).lowerBound - architecture.positionAlignment,
        bytes: page))
    #expect(kernelPhysicalBaseIsAdmissible(architecture, base: 16 * page, bytes: page))
    #expect(!kernelPhysicalBaseIsAdmissible(architecture, base: 16 * page + 8, bytes: page))
    #expect(!kernelPhysicalBaseIsAdmissible(architecture, base: 0 &- page, bytes: 2 * page))
  }

  @Test func machineRoundTrips() {
    for architecture in architectures {
      #expect(KernelImageArchitecture(machine: architecture.machine) == architecture)
    }
    #expect(KernelImageArchitecture(machine: 40) == nil)
  }
}

@Suite struct KernelImageMapTests {
  private func extents(_ architecture: KernelImageArchitecture) -> KernelImageExtents {
    let page = architecture.pageBytes
    return KernelImageExtents(
      architecture: architecture, codeStart: page, codeEnd: 9 * page, readOnlyEnd: 12 * page,
      relocatedEnd: 14 * page, imageEnd: 30 * page)!
  }

  @Test(arguments: architectures)
  func mappingsTileTheImageWithoutWritableCode(_ architecture: KernelImageArchitecture) throws {
    let extents = extents(architecture)
    let base = try #require(kernelImagePosition(architecture, index: 1234))
    let map = try #require(
      KernelImageMap(extents: extents, virtualBase: base, physicalBase: 1 << 31))
    var cursor = base + extents.codeStart
    var executableSeen = false
    for index in 0..<KernelImageMap.mappingCount {
      let mapping = try #require(map.mapping(index))
      #expect(mapping.virtualAddress == cursor)
      #expect(mapping.physicalAddress - map.physicalBase == mapping.virtualAddress - base)
      #expect(!(mapping.protection.writable && mapping.protection.executable))
      executableSeen = executableSeen || mapping.protection.executable
      #expect(map.protection(at: mapping.virtualAddress) == mapping.protection)
      #expect(map.protection(at: mapping.virtualAddress + mapping.bytes - 1) == mapping.protection)
      cursor += mapping.bytes
    }
    #expect(executableSeen)
    #expect(cursor == base + extents.imageEnd)
    // The header page and everything past the image are unmapped.
    #expect(map.protection(at: base) == nil)
    #expect(map.protection(at: cursor) == nil)
    #expect(map.protection(at: base - 1) == nil)
    #expect(map.physical(for: base + extents.codeStart + 5) == (1 << 31) + extents.codeStart + 5)
    #expect(map.physical(for: cursor) == nil)
    #expect(map.mapping(KernelImageMap.mappingCount) == nil)
  }

  @Test func emptyClassesProduceNoMapping() throws {
    let page = KernelImageArchitecture.x64.pageBytes
    let extents = try #require(
      KernelImageExtents(
        architecture: .x64, codeStart: page, codeEnd: 2 * page, readOnlyEnd: 2 * page,
        relocatedEnd: 2 * page, imageEnd: 3 * page))
    let map = try #require(
      KernelImageMap(
        extents: extents, virtualBase: kernelImagePosition(.x64, index: 0)!, physicalBase: 0))
    #expect(map.mapping(1) == nil)
    #expect(map.mapping(2) == nil)
    #expect(map.mapping(3)?.protection == .data)
  }

  @Test func malformedExtentsAndPlacementsAreRefused() {
    let page = KernelImageArchitecture.aarch64.pageBytes
    func make(_ a: UInt64, _ b: UInt64, _ c: UInt64, _ d: UInt64, _ e: UInt64)
      -> KernelImageExtents?
    {
      KernelImageExtents(
        architecture: .aarch64, codeStart: a, codeEnd: b, readOnlyEnd: c, relocatedEnd: d,
        imageEnd: e)
    }
    #expect(make(page, 2 * page, 3 * page, 4 * page, 5 * page) != nil)
    #expect(make(0, 2 * page, 3 * page, 4 * page, 5 * page) == nil)
    #expect(make(page, page, 3 * page, 4 * page, 5 * page) == nil)
    #expect(make(page, 3 * page, 2 * page, 4 * page, 5 * page) == nil)
    #expect(make(page, 2 * page, 3 * page, 4 * page, 3 * page) == nil)
    #expect(make(page, 2 * page + 4096, 3 * page, 4 * page, 5 * page) == nil)
    #expect(make(page, 2 * page, 3 * page, 4 * page, kernelImageByteLimit + page) == nil)
    let good = make(page, 2 * page, 3 * page, 4 * page, 5 * page)!
    let base = kernelImagePosition(.aarch64, index: 9)!
    #expect(KernelImageMap(extents: good, virtualBase: base + page, physicalBase: 0) == nil)
    #expect(KernelImageMap(extents: good, virtualBase: base, physicalBase: 4096) == nil)
    #expect(KernelImageMap(extents: good, virtualBase: 0x4000_0000, physicalBase: 0) == nil)
  }
}
