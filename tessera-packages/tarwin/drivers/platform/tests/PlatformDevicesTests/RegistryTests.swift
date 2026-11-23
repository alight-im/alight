import KCore
@testable import PlatformDevices
import TarwinDevice
import TarwinDeviceKit
import TarwinFirmware
import XCTest

/// The binding of firmware descriptions to the kernel's registry, checked
/// against the kernel's own enumeration (`TarwinFirmware`) of the firmware
/// QEMU generates: the two read the same tables independently and have to
/// name the same devices.
final class RegistryTests: XCTestCase {
  private struct Bytes: ByteSource {
    let bytes: [UInt8]
    func byteCount() -> UInt64 { UInt64(bytes.count) }
    func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  }

  /// The kernel interpreter's view of the same machine `MachineHost` shows
  /// this package's: memory and ports, no PCI configuration space.
  private struct KernelHost: AcpiHost {
    let host: MachineHost
    mutating func regionRead(_ access: AcpiRegionAccess) -> UInt64? {
      host.read(space: access.space, region: "", address: access.address, bytes: Int(access.width))
    }
    mutating func regionWrite(_ access: AcpiRegionAccess, _ value: UInt64) -> Bool {
      host.write(
        space: access.space, region: "", address: access.address, bytes: Int(access.width),
        value: value)
    }
    mutating func stall(microseconds: UInt64) {}
    mutating func sleep(milliseconds: UInt64) {}
    mutating func timer() -> UInt64 { 0 }
    mutating func notify(_ node: AcpiNodeID, _ value: UInt64) {}
    func supportsInterface(_ name: [UInt8]) -> Bool { false }
    mutating func globalLock(acquire: Bool) -> Bool { true }
    mutating func fatal(type: UInt8, code: UInt32, argument: UInt64) -> Bool { true }
  }

  /// A stand-in for the system's salted derivation: any function of the
  /// path's bytes serves, as long as both sides use the same one.
  private func stable(_ path: [UInt8]) -> StableNodeID? {
    var high: UInt64 = 0xcbf2_9ce4_8422_2325
    var low: UInt64 = 0x9e37_79b9_7f4a_7c15
    for byte in path {
      high = (high ^ UInt64(byte)) &* 0x100_0000_01b3
      low = (low &+ UInt64(byte)) &* 0xff51_afd7_ed55_8ccd
      low ^= low >> 29
    }
    return StableNodeID(high: high, low: low)
  }

  /// The registry records the kernel's inventory would hold for `devices`:
  /// the ones a slot can be made for.
  private func records(_ devices: [MachineFirmwareDevice]) throws -> [PlatformRegistryRecord] {
    try devices.enumerated().compactMap { index, device in
      guard !device.kernelOwned, !device.unusable else { return nil }
      return PlatformRegistryRecord(
        id: UInt64(index + 1), stable: try XCTUnwrap(stable(device.path)),
        memory: device.memory.map { ($0.base, $0.length) },
        wiredInterrupts: device.interrupts.count)
    }
  }

  /// Every record the kernel identifies gets the description of the same
  /// device, and nothing is contradicted.
  private func agree(
    _ inventory: PlatformInventory, _ devices: [MachineFirmwareDevice],
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let records = try records(devices)
    let binding = inventory.bind(records, stableIdentity: stable)
    for fault in binding.contradicted {
      XCTFail("\(fault.path): \(fault.why)", file: file, line: line)
    }
    var identified = 0
    for (index, device) in devices.enumerated() where !device.kernelOwned && !device.unusable {
      guard device.identity != 0 else {
        XCTAssertNil(binding.nodes[UInt64(index + 1)], file: file, line: line)
        continue
      }
      identified += 1
      let path = String(decoding: device.path, as: UTF8.self)
      guard let node = binding.nodes[UInt64(index + 1)] else {
        XCTFail("no description for \(path)", file: file, line: line)
        continue
      }
      XCTAssertEqual(node.busPath, device.path, file: file, line: line)
      XCTAssertEqual(
        firmwareIdentity(Array(node.identities[0].utf8)), device.identity, path, file: file,
        line: line)
      XCTAssertEqual(
        node.description.properties["power.wakeCapable"], .bool(device.wakeCapable), path,
        file: file, line: line)
    }
    XCTAssertGreaterThan(identified, 0, file: file, line: line)
    XCTAssertEqual(binding.nodes.count, identified, file: file, line: line)
  }

  private func tree(_ blob: [UInt8]) throws {
    let inventory = try platformInventory(.deviceTree(blob)).get()
    let source = Bytes(bytes: blob)
    guard let nodes = firmwarePlatformNodes(source) else {
      throw XCTSkip("the kernel's device-tree inventory refuses this tree")
    }
    let controllers = try XCTUnwrap(firmwareInterruptControllers(source, nodes))
    try agree(
      inventory,
      nodes.map { MachineFirmwareDevice(deviceTree: $0, source: source, controllers: controllers) })
  }

  func testATreeBindsToTheKernelsInventory() throws {
    let board = TreeNode(
      name: "",
      properties: [
        ("compatible", TreeNode.strings(["acme,board"])),
        ("#address-cells", TreeNode.cells([2])), ("#size-cells", TreeNode.cells([2])),
        ("interrupt-parent", TreeNode.cells([7])),
      ],
      children: [
        TreeNode(
          name: "intc@8000000",
          properties: [
            ("compatible", TreeNode.strings(["arm,gic-v3"])), ("phandle", TreeNode.cells([7])),
            ("interrupt-controller", []), ("#interrupt-cells", TreeNode.cells([3])),
            ("reg", TreeNode.cells([0, 0x800_0000, 0, 0x1_0000, 0, 0x80a_0000, 0, 0xf6_0000])),
          ]),
        TreeNode(
          name: "soc",
          properties: [
            ("compatible", TreeNode.strings(["simple-bus"])),
            ("#address-cells", TreeNode.cells([1])), ("#size-cells", TreeNode.cells([1])),
            ("ranges", TreeNode.cells([0x1000_0000, 4, 0, 0x100_0000])),
          ],
          children: [
            TreeNode(
              name: "rtc@10001000",
              properties: [
                ("compatible", TreeNode.strings(["acme,rtc-v2", "arm,pl031", "arm,primecell"])),
                ("reg", TreeNode.cells([0x1000_1000, 0x1000])),
                ("interrupts", TreeNode.cells([0, 2, 4])), ("wakeup-source", []),
              ]),
            TreeNode(
              name: "serial@10002000",
              properties: [
                ("compatible", TreeNode.strings(["arm,pl011"])),
                ("reg", TreeNode.cells([0x1000_2000, 0x1000])),
                ("interrupts", TreeNode.cells([0, 1, 4, 0, 5, 4])),
              ]),
            TreeNode(
              name: "spare@10003000",
              properties: [
                ("compatible", TreeNode.strings(["acme,spare"])), ("status", TreeNode.strings(["disabled"])),
                ("reg", TreeNode.cells([0x1000_3000, 0x1000])),
              ]),
          ]),
      ])
    try tree(board.flattened())
  }

  private func tree(_ name: String, variable: String) throws {
    let binary = try Machine.locate(name, variable: variable)
    try tree(try Machine.deviceTree(binary: binary, machine: "virt"))
  }

  func testTheArmBoardsTreeBindsToTheKernelsInventory() throws {
    try tree("qemu-system-aarch64", variable: "TARWIN_QEMU_AARCH64")
  }
  func testTheRiscVBoardsTreeBindsToTheKernelsInventory() throws {
    try tree("qemu-system-riscv64", variable: "TARWIN_QEMU_RV64")
  }

  private func namespace(_ machineType: String) throws {
    let binary = try Machine.locate("qemu-system-x86_64", variable: "TARWIN_QEMU_X64")
    let machine = try Machine(binary: binary, arguments: ["-machine", machineType, "-m", "64"])
    let blocks = MachineTests.definitionBlocks(try machine.firmwareFile("etc/acpi/tables"))
    let host = MachineHost(machine: machine)
    let inventory = try platformInventory(.acpi(definitionBlocks: blocks), host: host).get()
    var kernel = AcpiInterpreter(host: KernelHost(host: host))
    for block in blocks { XCTAssertNil(kernel.load(Bytes(bytes: block))) }
    _ = kernel.initialize()
    try agree(inventory, kernel.devices().map { MachineFirmwareDevice(acpi: $0) })
  }

  func testThePCsNamespaceBindsToTheKernelsInventory() throws { try namespace("pc") }
  func testTheQ35NamespaceBindsToTheKernelsInventory() throws { try namespace("q35") }
  private func node(_ path: String, _ resources: [PlatformResource]) -> PlatformNode {
    PlatformNode(
      source: .deviceTree,
      description: NodeDescriptionInput(
        name: path, busLocalAddress: Array(path.utf8),
        properties: ["dt.path": .string(path), "dt.compatible": .string("acme,thing")]),
      parentPath: nil, path: path, resources: resources, identities: ["acme,thing"])
  }
  private func record(
    _ id: UInt64, _ path: String, memory: [(base: UInt64, length: UInt64)] = [],
    interrupts: Int = 0
  ) throws -> PlatformRegistryRecord {
    PlatformRegistryRecord(
      id: id, stable: try XCTUnwrap(stable(Array(path.utf8))), memory: memory,
      wiredInterrupts: interrupts)
  }

  func testASlotBeyondTheDescriptionIsNotDescribed() throws {
    let cells = PlatformResource.interruptCells(parent: 1, cells: [5])
    let inventory = PlatformInventory(nodes: [
      node("/a", [.memory(base: 0x1000, length: 0x1000), cells]),
      node("/b", [.memory(base: 0x3000, length: 0x1000)]),
      node("/c", [.memory(base: 0x5000, length: 0x1000)]),
      node("/d", [.memory(base: 0x7000, length: 0x1000), cells]),
      node("/e", []),
    ])
    let binding = inventory.bind(
      [
        // Less than firmware describes is still inside it.
        try record(1, "/a", memory: [(0x1800, 0x100)], interrupts: 1),
        // An aperture that starts inside and runs past the block.
        try record(2, "/b", memory: [(0x3800, 0x1000)]),
        // An interrupt firmware never mentioned.
        try record(3, "/c", memory: [(0x5000, 0x1000)], interrupts: 1),
        // A length that would wrap the address space.
        try record(4, "/d", memory: [(0x7000, UInt64.max)]),
        try record(6, "/unknown"),
      ], stableIdentity: stable)
    XCTAssertEqual(Set(binding.nodes.keys), [1])
    XCTAssertEqual(binding.description(of: 1)?.properties["dt.path"], .string("/a"))
    XCTAssertNil(binding.description(of: 2))
    XCTAssertEqual(Set(binding.contradicted.map(\.id)), [2, 3, 4])
    XCTAssertEqual(binding.unregistered, ["/e"])
  }

  func testAnInterruptThatIsAControllerPinIsADescribedInterrupt() throws {
    let bus = PlatformResource.i2c(controller: "/i2c", address: 0x2c, tenBit: false, hertz: 400_000)
    let pin = PlatformResource.gpioInterrupt(
      controller: "\\_SB_.GPO0", pin: 4, trigger: .level, activeLow: true, shared: false)
    let inventory = PlatformInventory(nodes: [node("/pad", [bus, pin]), node("/bare", [bus])])
    let binding = inventory.bind(
      [try record(1, "/pad", interrupts: 1), try record(2, "/bare", interrupts: 1)],
      stableIdentity: stable)
    XCTAssertEqual(Set(binding.nodes.keys), [1])
    XCTAssertEqual(binding.contradicted.map(\.id), [2])
  }

  func testDevicesThatCannotBeToldApartAreNotDescribed() throws {
    let inventory = PlatformInventory(nodes: [node("/a", []), node("/b", []), node("/c", [])])
    // Two records claim the position of /a.
    let twice = inventory.bind(
      [try record(1, "/a"), try record(2, "/a"), try record(3, "/b")], stableIdentity: stable)
    XCTAssertEqual(Set(twice.nodes.keys), [3])
    XCTAssertEqual(twice.contradicted.map(\.path), ["/a"])
    // A derivation that cannot tell /a from /b, and refuses /c.
    let blunt = inventory.bind([try record(1, "/a")]) { path in
      path == Array("/c".utf8) ? nil : self.stable(Array("/a".utf8))
    }
    XCTAssertTrue(blunt.nodes.isEmpty)
    XCTAssertEqual(Set(blunt.contradicted.map(\.path)), ["/a", "/b"])
    XCTAssertEqual(blunt.unregistered, ["/c"])
  }

  /// Binding a machine's worth of devices costs the same per device however
  /// many there are, and in whatever order the registry lists them.
  func testBindingCostPerDeviceStaysFlat() throws {
    func measure(_ count: Int) throws -> (derivations: Int, time: Duration) {
      let nodes = (0..<count).map {
        node("/soc/device@\($0)", [.memory(base: UInt64($0) << 12, length: 0x1000)])
      }
      let inventory = PlatformInventory(nodes: nodes)
      var records = try (0..<count).map {
        try record(UInt64($0 + 1), "/soc/device@\($0)", memory: [(UInt64($0) << 12, 0x1000)])
      }
      var generator = Generator(state: 7)
      records.shuffle(using: &generator)
      var derivations = 0
      var bound = 0
      let took = ContinuousClock().measure {
        bound = inventory.bind(records) { path in
          derivations += 1
          return stable(path)
        }.nodes.count
      }
      XCTAssertEqual(bound, count)
      return (derivations, took)
    }
    let small = try measure(256)
    let large = try measure(PlatformLimits.nodes)
    print(
      "binding a firmware node to its registry record: \(large.time / PlatformLimits.nodes) each at \(PlatformLimits.nodes) nodes, \(small.time / 256) at 256"
    )
    // The work is counted, not timed: one derivation per described node.
    XCTAssertEqual(large.derivations * 256, small.derivations * PlatformLimits.nodes)
  }
}
