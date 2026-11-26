import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func cpuTopologyNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func geometry(_ sockets: Int, _ cores: Int, _ threads: Int) -> MachineCpuGeometry {
  MachineCpuGeometry(sockets: sockets, coresPerSocket: cores, threadsPerCore: threads)!
}

private func makeTopology(
  architecture: MachineCpuArchitecture = .aarch64,
  hostCount: Int = 32,
  host: MachineCpuGeometry? = nil,
  hostFeatures: UInt64 = 0xff,
  guest: MachineCpuGeometry? = nil,
  bootCount: Int = 4,
  selectedFeatures: UInt64 = 0x80
) -> MachineCpuTopology? {
  MachineCpuTopology(
    architecture: architecture,
    hostCount: hostCount,
    hostGeometry: host ?? geometry(2, 4, 2),
    hostCommonFeatures: hostFeatures,
    geometry: guest ?? geometry(2, 3, 2),
    bootCount: bootCount,
    selectedFeatures: selectedFeatures)
}

@Test func machineCpuTopologyAdmitsOnlyHostGeometryCountAndFeatureSubset() {
  let valid = makeTopology(hostCount: 12, host: geometry(2, 3, 2), bootCount: 4, selectedFeatures: 0b0101)
  #expect(valid != nil)
  #expect(valid?.maximumCount == 12 && valid?.bootCount == 4 && valid?.featureMask == 0b0101)

  #expect(makeTopology(hostCount: 11, host: geometry(2, 3, 2), guest: geometry(2, 3, 2)) == nil)
  #expect(makeTopology(hostFeatures: 0b0100, guest: geometry(1, 1, 1), bootCount: 1, selectedFeatures: 0b0101) == nil)
  #expect(makeTopology(hostCount: 1024, host: geometry(1, 1, 1024), guest: geometry(1, 1, 513), bootCount: 1, selectedFeatures: 0) == nil)
  #expect(makeTopology(hostCount: 16, bootCount: 13, selectedFeatures: 0) == nil)
  #expect(MachineCpuGeometry(sockets: 0, coresPerSocket: 3, threadsPerCore: 2) == nil)

  // The guest may narrow the host rectangle, but may not invent a deeper
  // socket, core or hardware-thread dimension even when the total CPU count
  // would still fit.
  #expect(makeTopology(host: geometry(2, 4, 2), guest: geometry(1, 3, 1), bootCount: 1) != nil)
  #expect(makeTopology(host: geometry(2, 4, 1), guest: geometry(1, 1, 2), bootCount: 1) == nil)
  #expect(makeTopology(host: geometry(1, 4, 2), guest: geometry(2, 1, 1), bootCount: 1) == nil)
  #expect(makeTopology(host: geometry(2, 3, 2), guest: geometry(1, 4, 1), bootCount: 1) == nil)
}

@Test func machineCpuCoordinatesAreStableExactAndHotplugOrdered() {
  let topology = makeTopology()!

  #expect(
    topology.coordinate(0)
      == MachineCpuCoordinate(index: 0, socket: 0, core: 0, thread: 0))
  #expect(
    topology.coordinate(1)
      == MachineCpuCoordinate(index: 1, socket: 0, core: 0, thread: 1))
  #expect(
    topology.coordinate(2)
      == MachineCpuCoordinate(index: 2, socket: 0, core: 1, thread: 0))
  #expect(
    topology.coordinate(6)
      == MachineCpuCoordinate(index: 6, socket: 1, core: 0, thread: 0))
  #expect(
    topology.coordinate(11)
      == MachineCpuCoordinate(index: 11, socket: 1, core: 2, thread: 1))
  #expect(topology.coordinate(12) == nil && topology.coordinate(-1) == nil)
  #expect((0..<4).allSatisfy { topology.isBootCpu($0) })
  #expect(!topology.isBootCpu(4) && !topology.isBootCpu(12))
}

@Test func machineCpuArchitectureIdentifiersAreExactAndUnique() {
  let arm = makeTopology(bootCount: 1, selectedFeatures: 0)!
  #expect(arm.identifier(0) == .aarch64Mpidr(UInt64(1) << 31 | UInt64(1) << 24))
  #expect(
    arm.identifier(11)
      == .aarch64Mpidr((UInt64(1) << 31) | (UInt64(1) << 24) | 1 | (2 << 8) | (1 << 16)))
  #expect(arm.identifier(12) == nil)
  #expect(arm.identifiersAreUnique())

  let x64 = makeTopology(
    architecture: .x64, bootCount: 1, selectedFeatures: 0)!
  #expect(x64.identifier(5) == .x64ApicId(5))
  #expect(x64.identifier(6) == .x64ApicId(1 << 3))
  #expect(x64.identifiersAreUnique())

  let rv = makeTopology(
    architecture: .rv64, bootCount: 1, selectedFeatures: 0)!
  #expect(rv.identifier(11) == .rv64Hart(11))
  #expect(rv.identifiersAreUnique())

  let wide = geometry(1, 1, 512)
  #expect(
    makeTopology(
      architecture: .aarch64, hostCount: 512, host: wide, hostFeatures: 0,
      guest: wide, bootCount: 1, selectedFeatures: 0) == nil)
  let representableOnX64 = makeTopology(
    architecture: .x64, hostCount: 512, host: wide, hostFeatures: 0,
    guest: wide, bootCount: 1, selectedFeatures: 0)!
  #expect(representableOnX64.identifiersAreUnique())
}

@Test func machineCpuTopologyComposesWithHotplugAnchorAndBounds() {
  let full = geometry(4, 8, 16)
  let topology = makeTopology(
    hostCount: 512, host: full, hostFeatures: 0x3, guest: full,
    bootCount: 2, selectedFeatures: 0x1)!
  #expect(topology.maximumCount == 512)
  let hotplug = CpuHotplugController(
    limit: topology.maximumCount, hostCount: topology.hostCount,
    bootCpus: topology.bootCount, epoch: 1)
  #expect(hotplug != nil)
  #expect(hotplug?.phase(0) == .online && hotplug?.phase(1) == .online)
  #expect(hotplug?.phase(2) == .absent)
}

@Test func machineCpuCoordinateLookupCostDoesNotGrowAtScale() {
  let full = geometry(4, 8, 16)
  let topology = makeTopology(
    hostCount: 512, host: full, hostFeatures: 0, guest: full,
    bootCount: 1, selectedFeatures: 0)!
  let iterations = 5_000
  let batch = 500
  var times: [UInt64] = []
  var checksum = 0
  var start = cpuTopologyNanoseconds()
  for iteration in 0..<iterations {
    let index = (iteration * 37) % topology.maximumCount
    if let coordinate = topology.coordinate(index) {
      checksum += coordinate.socket + coordinate.core + coordinate.thread
    }
    if (iteration + 1) % batch == 0 {
      let end = cpuTopologyNanoseconds()
      times.append(end - start)
      start = end
    }
  }
  #expect(checksum != 0)
  let half = times.count / 2
  let early = times[..<half].sorted()[half / 2]
  let late = times[half...].sorted()[half / 2]
  print("cpu topology coordinate batch times (ns per \(batch)): \(times)")
  #expect(late <= max(early * 2, 250_000))
}
