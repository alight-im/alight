import KCore
import TarwinBoot
import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private struct RvTestBytes: ByteSource {
  let bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

private func rvCells(_ bytes: [UInt8]) -> [UInt32] {
  guard bytes.count % 4 == 0 else { return [] }
  var result: [UInt32] = []
  for offset in stride(from: 0, to: bytes.count, by: 4) {
    result.append(
      UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
        | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3]))
  }
  return result
}

private func rvProperty(_ node: FdtNode, _ name: String) -> [UInt8]? {
  node.properties.first { $0.name == name }?.value
}

private func rvChild(_ node: FdtNode, _ name: String) -> FdtNode? {
  node.children.first { $0.name == name }
}

private func rvTopology(cores: Int = 2, bootCount: Int = 1) -> MachineCpuTopology? {
  guard let geometry = MachineCpuGeometry(sockets: 1, coresPerSocket: cores, threadsPerCore: 1)
  else { return nil }
  return MachineCpuTopology(
    architecture: .rv64, hostCount: 512, hostGeometry: geometry, hostCommonFeatures: 0,
    geometry: geometry, bootCount: bootCount, selectedFeatures: 0)
}

private func rvISA() -> Rv64MachineFirmwareISA? {
  Rv64MachineFirmwareISA(
    isa: "rv64imafdc_zicsr",
    extensions: ["i", "m", "a", "f", "d", "c", "zicsr", "zicntr", "sstc", "ssaia"])
}

private struct RvFirmwareFixture {
  let ram = GuestAperture(base: 0x8000_0000, length: 0x1000_0000)
  let ecam = GuestAperture(base: 0x3000_0000, length: 0x100000)
  let pciMemory = GuestAperture(base: 0x4000_0000, length: 0x1000_0000)
  let aplic = GuestAperture(base: 0x0d00_0000, length: 0x8000)
  let imsic = GuestAperture(base: 0x2800_0000, length: 0x2000)
  let aia: Rv64MachineAiaGeometry
  let topology: MachineCpuTopology
  let isa: Rv64MachineFirmwareISA

  init?() {
    guard let topology = rvTopology(), let isa = rvISA(),
      let aia = Rv64MachineAiaGeometry(aplicSourceCount: 96, imsicIdentityCount: 255)
    else { return nil }
    self.topology = topology
    self.isa = isa
    self.aia = aia
  }

  func firmware(
    ram: GuestAperture? = nil,
    topology: MachineCpuTopology? = nil,
    isa: Rv64MachineFirmwareISA? = nil,
    timebaseFrequency: UInt32 = 10_000_000,
    aplic: GuestAperture? = nil,
    imsic: GuestAperture? = nil,
    pciInterruptBase: UInt32 = 16,
    bootArguments: String? = nil
  ) -> Rv64MachineFirmware? {
    Rv64MachineFirmware(
      ram: ram ?? self.ram, topology: topology ?? self.topology,
      isa: isa ?? self.isa, mmuMode: .sv48,
      timebaseFrequency: timebaseFrequency, ecam: ecam, pciMemory: pciMemory,
      aplic: aplic ?? self.aplic, imsic: imsic ?? self.imsic, aia: aia,
      pciInterruptBase: pciInterruptBase, bootArguments: bootArguments)
  }
}

private func rvFixture() -> RvFirmwareFixture? { RvFirmwareFixture() }

@Test func rv64MachineFirmwareComposesOneCoherentAiaBootTree() throws {
  let fixture = try #require(rvFixture())
  let firmware = try #require(fixture.firmware(bootArguments: "console=ttyS0"))
  let root = firmware.root
  #expect(rvProperty(root, "compatible") == fdtString("tessera,tvmm"))
  #expect(rvCells(rvProperty(root, "interrupt-parent") ?? []) == [1])

  let memory = try #require(rvChild(root, "memory@80000000"))
  let cpus = try #require(rvChild(root, "cpus"))
  let soc = try #require(rvChild(root, "soc"))
  let chosen = try #require(rvChild(root, "chosen"))
  #expect(rvCells(rvProperty(memory, "reg") ?? []) == [0, 0x8000_0000, 0, 0x1000_0000])
  #expect(rvCells(rvProperty(cpus, "timebase-frequency") ?? []) == [10_000_000])
  #expect(cpus.children.map(\.name) == ["cpu@0", "cpu@1"])
  #expect(rvCells(rvProperty(cpus.children[1], "reg") ?? []) == [1])
  #expect(rvProperty(cpus.children[1], "mmu-type") == fdtString("riscv,sv48"))
  #expect(rvProperty(cpus.children[1], "riscv,isa") == fdtString("rv64imafdc_zicsr"))
  #expect(
    rvProperty(cpus.children[1], "riscv,isa-extensions")
      == fdtStringList(["i", "m", "a", "f", "d", "c", "zicsr", "zicntr", "sstc", "ssaia"]))
  let intc = try #require(rvChild(cpus.children[1], "interrupt-controller"))
  #expect(rvProperty(intc, "compatible") == fdtString("riscv,cpu-intc"))
  #expect(rvCells(rvProperty(intc, "phandle") ?? []) == [0x101])
  #expect(rvProperty(intc, "interrupt-controller") == [])
  #expect(rvProperty(chosen, "bootargs") == fdtString("console=ttyS0"))

  #expect(rvProperty(soc, "compatible") == fdtString("simple-bus"))
  #expect(rvProperty(soc, "ranges") == [])
  let aplic = try #require(rvChild(soc, "interrupt-controller@d000000"))
  let imsic = try #require(rvChild(soc, "interrupt-controller@28000000"))
  let pci = try #require(rvChild(soc, "pcie@30000000"))
  #expect(rvProperty(aplic, "compatible") == fdtString("riscv,aplic"))
  #expect(rvCells(rvProperty(aplic, "#interrupt-cells") ?? []) == [2])
  #expect(rvCells(rvProperty(aplic, "msi-parent") ?? []) == [2])
  #expect(rvCells(rvProperty(aplic, "riscv,num-sources") ?? []) == [96])
  #expect(rvCells(rvProperty(aplic, "phandle") ?? []) == [1])
  #expect(rvProperty(imsic, "compatible") == fdtString("riscv,imsics"))
  #expect(rvProperty(imsic, "interrupt-controller") == [])
  #expect(rvProperty(imsic, "msi-controller") == [])
  #expect(rvCells(rvProperty(imsic, "#msi-cells") ?? []) == [0])
  #expect(rvCells(rvProperty(imsic, "#interrupt-cells") ?? []) == [0])
  #expect(rvCells(rvProperty(imsic, "interrupts-extended") ?? []) == [0x100, 9, 0x101, 9])
  #expect(rvCells(rvProperty(imsic, "riscv,num-ids") ?? []) == [255])
  #expect(rvCells(rvProperty(imsic, "phandle") ?? []) == [2])
  #expect(rvCells(rvProperty(imsic, "reg") ?? []) == [0, 0x2800_0000, 0, 0x2000])
  #expect(rvCells(rvProperty(pci, "msi-map") ?? []) == [0, 2, 0x100])
  let map = rvCells(rvProperty(pci, "interrupt-map") ?? [])
  #expect(map.count == 32 * 4 * 7)
  #expect(Array(map[..<7]) == [0, 0, 0, 1, 1, 16, 4])
  #expect(Array(map[(map.count - 7)...]) == [31 << 11, 0, 0, 4, 1, 18, 4])

  let blob = try #require(firmware.flattened())
  #expect(Array(blob[0..<4]) == [0xd0, 0x0d, 0xfe, 0xed])
}

/// The generated tree is not merely shaped like DT: TarwinBoot's independent
/// rv64 processor and AIA evidence readers accept every hart and see both the
/// supervisor interrupt file and the APLIC wired domain feeding it.
@Test func rv64MachineFirmwareSatisfiesTarwinBootRv64EvidenceReaders() throws {
  let fixture = try #require(rvFixture())
  let firmware = try #require(fixture.firmware())
  let blob = try #require(firmware.flattened())
  var processors = [FirmwareProcessor](repeating: .empty, count: 2)
  let enumerated = processors.withUnsafeMutableBufferPointer {
    treeProcessors(RvTestBytes(bytes: blob), family: .rv64, into: $0)
  }
  #expect(enumerated == 2)
  #expect(processors.map(\.hardwareID) == [0, 1])
  #expect(processors.allSatisfy { $0.sstcFrequency == 10_000_000 })
  #expect(processors.allSatisfy { $0.supervisorAIA })
  #expect(
    treeRV64InterruptEvidence(RvTestBytes(bytes: blob), hardwareID: 0)
      == RV64InterruptEvidence(interruptFile: true, wiredDomain: true))
  #expect(
    treeRV64InterruptEvidence(RvTestBytes(bytes: blob), hardwareID: 1)
      == RV64InterruptEvidence(interruptFile: true, wiredDomain: true))
  #expect(treeRV64InterruptEvidence(RvTestBytes(bytes: blob), hardwareID: 2) == .none)
}

@Test func rv64MachineFirmwareRejectsIncoherentCompositionBeforePublication() throws {
  let fixture = try #require(rvFixture())
  #expect(fixture.firmware(ram: GuestAperture(base: fixture.pciMemory.base, length: 0x1000)) == nil)
  #expect(fixture.firmware(aplic: GuestAperture(base: fixture.imsic.base, length: 0x8000)) == nil)
  #expect(fixture.firmware(aplic: GuestAperture(base: fixture.aplic.base, length: 0x2000)) == nil)
  #expect(fixture.firmware(imsic: GuestAperture(base: fixture.imsic.base, length: 0x1000)) == nil)
  #expect(fixture.firmware(timebaseFrequency: 0) == nil)
  #expect(fixture.firmware(pciInterruptBase: 0) == nil)
  #expect(fixture.firmware(pciInterruptBase: 95) == nil)
  #expect(fixture.firmware(bootArguments: "bad\u{0}argument") == nil)

  guard let x64Geometry = MachineCpuGeometry(sockets: 1, coresPerSocket: 1, threadsPerCore: 1),
    let x64 = MachineCpuTopology(
      architecture: .x64, hostCount: 1, hostGeometry: x64Geometry,
      hostCommonFeatures: 0, geometry: x64Geometry, bootCount: 1, selectedFeatures: 0)
  else {
    Issue.record("valid x64 topology fixture was rejected")
    return
  }
  #expect(fixture.firmware(topology: x64) == nil)

  #expect(Rv64MachineFirmwareISA(isa: "rv64imafdc", extensions: ["i", "zicntr", "sstc"]) == nil)
  #expect(
    Rv64MachineFirmwareISA(isa: "rv64i", extensions: ["i", "zicntr", "sstc", "ssaia", "ssaia"]) == nil)
  #expect(
    Rv64MachineFirmwareISA(isa: "rv32i", extensions: ["i", "zicntr", "sstc", "ssaia"]) == nil)
  #expect(Rv64MachineAiaGeometry(aplicSourceCount: 3, imsicIdentityCount: 255) == nil)
  #expect(Rv64MachineAiaGeometry(aplicSourceCount: 96, imsicIdentityCount: 0) == nil)
}

@Test func rv64MachineFirmwareFlatteningCarriesOnlyDisjointReservations() throws {
  let fixture = try #require(rvFixture())
  let firmware = try #require(fixture.firmware())
  #expect(
    firmware.flattened(memoryReservations: [
      FdtMemoryReservation(base: 0x8100_0000, length: 0x1000),
      FdtMemoryReservation(base: 0x8200_0000, length: 0x1000),
    ]) != nil)
  #expect(
    firmware.flattened(memoryReservations: [
      FdtMemoryReservation(base: 0x8100_0000, length: 0x2000),
      FdtMemoryReservation(base: 0x8100_1000, length: 0x1000),
    ]) == nil)
}

private func rvFirmwareNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Firmware composition is a bounded transformation of the rectangular
/// machine description. Repeating it must not retain or scan earlier trees.
@Test func rv64MachineFirmwareCompositionCostDoesNotGrowWithHistory() throws {
  let fixture = try #require(rvFixture())
  let iterations = 1_000
  let batch = 100
  var times: [UInt64] = []
  var checksum = 0
  var start = rvFirmwareNanoseconds()
  for iteration in 0..<iterations {
    if let firmware = fixture.firmware() { checksum += firmware.root.children.count }
    if (iteration + 1) % batch == 0 {
      let now = rvFirmwareNanoseconds()
      times.append(now - start)
      start = now
    }
  }
  #expect(checksum != 0)
  #expect(times.count == iterations / batch)
  let half = times.count / 2
  let early = times[..<half].sorted()[half / 2]
  let late = times[half...].sorted()[half / 2]
  print("rv64 machine firmware composition batch times (ns per \(batch)): \(times)")
  #expect(late <= max(early * 2, 20_000_000))
}
