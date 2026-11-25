import PlatformDevices
import TarwinDeviceKit
import XCTest

/// DeviceKit.md section 20.4 for firmware-controlled input. A device tree
/// is device/firmware response bytes verbatim; an ACPI input here is the AML
/// term list, which the target wraps in a correct definition-block header so
/// mutation explores the interpreter instead of only its checksum.
final class FirmwareFuzzTests: XCTestCase {
  /// The inventory is indexed as it is used: by path, by parent and by
  /// identity. Firmware may be malformed, but a successful inventory must
  /// never contradict itself or exceed the bounds the parser promises.
  private func validate(_ inventory: PlatformInventory) -> DeviceKitFuzzViolation? {
    var paths = Set<String>()
    var positions: [String: Int] = [:]
    for (position, node) in inventory.nodes.enumerated() { positions[node.path] = position }
    for (position, node) in inventory.nodes.enumerated() {
      if !paths.insert(node.path).inserted { return .invariant(1) }
      if node.path.utf8.count > PlatformLimits.pathBytes { return .invariant(2) }
      if node.identities.count > PlatformLimits.identities { return .invariant(3) }
      if node.resources.count > PlatformLimits.resources { return .invariant(4) }
      if node.dependencies.count > PlatformLimits.dependencies { return .invariant(5) }
      if inventory.node(at: node.path)?.path != node.path { return .invariant(6) }
      if let parent = node.parentPath {
        if parent == node.path { return .invariant(7) }
        guard inventory.node(at: parent) != nil else { return .invariant(8) }
        if !inventory.children(of: parent).contains(where: { $0.path == node.path }) {
          return .invariant(9)
        }
      }
      for identity in node.identities {
        if !inventory.nodes(answeringTo: identity).contains(where: { $0.path == node.path }) {
          return .invariant(10)
        }
      }
      // The order contract of the inventory: parents before children at
      // first enumeration. ACPI hotplug replacement may violate it by design,
      // but these fuzz inputs are all first enumerations.
      if let parent = node.parentPath,
        let parentPosition = positions[parent],
        parentPosition >= position
      { return .invariant(11) }
    }
    return nil
  }

  private func treeSeed() -> [UInt8] {
    TreeNode(
      name: "",
      properties: [
        ("compatible", TreeNode.strings(["acme,board"])),
        ("#address-cells", TreeNode.cells([1])), ("#size-cells", TreeNode.cells([1])),
      ],
      children: [
        TreeNode(
          name: "intc",
          properties: [
            ("compatible", TreeNode.strings(["acme,intc"])), ("phandle", TreeNode.cells([7])),
            ("#interrupt-cells", TreeNode.cells([1])),
          ]),
        TreeNode(
          name: "rtc@40000000",
          properties: [
            ("compatible", TreeNode.strings(["arm,pl031", "arm,primecell"])),
            ("reg", TreeNode.cells([0x4000_0000, 0x1000])),
            ("interrupts", TreeNode.cells([4])), ("wakeup-source", []),
          ]),
      ]).flattened()
  }

  private func runTree(_ input: [UInt8], budget: inout DeviceKitFuzzBudget)
    -> DeviceKitFuzzOutcome
  {
    guard budget.consume(UInt64(input.count)) else { return .incomplete }
    var coverage: Set<UInt64> = [1]
    switch platformInventory(.deviceTree(input)) {
    case .failure:
      coverage.insert(2)
    case .success(let inventory):
      coverage.insert(3)
      guard budget.consume(UInt64(inventory.nodes.count + 1)) else { return .incomplete }
      if inventory.nodes.isEmpty { coverage.insert(4) } else { coverage.insert(5) }
      if inventory.nodes.count > 1 { coverage.insert(6) }
      if inventory.nodes.contains(where: { !$0.resources.isEmpty }) { coverage.insert(7) }
      if inventory.nodes.contains(where: { !$0.dependencies.isEmpty }) { coverage.insert(8) }
      if let violation = validate(inventory) { return .violation(violation) }
    }
    return .completed(coverage: coverage.sorted())
  }

  func testDeviceTreeBytesNeverBreakTheInventory() {
    let configuration = DeviceKitFuzzConfiguration(
      side: .deviceResponses, seed: 0x6474_6565, iterations: 1200,
      maximumInputBytes: 1024, maximumCorpusEntries: 128, operationBudget: 8192)!
    let seed = treeSeed()
    let truncated = Array(seed.prefix(seed.count / 2))
    let result = runDeviceKitFuzzCampaign(
      configuration: configuration,
      seeds: [seed, truncated, [0], Array("not a device tree".utf8)]
    ) { input, budget in runTree(input, budget: &budget) }
    if let failure = result.failure {
      XCTFail("iteration \(failure.iteration): \(failure.violation), input \(failure.input)")
    }
    XCTAssertEqual(result.executions, configuration.iterations)
    XCTAssertGreaterThanOrEqual(result.coverageEdges, 4)
  }

  private func acpiSeed() -> [UInt8] {
    AML.scope(
      "\\_SB_",
      [
        AML.device(
          "RTC_",
          [
            AML.name("_HID", AML.eisa("PNP0B00")),
            AML.name("_STA", AML.integer(0x0f)),
            AML.name("_UID", AML.integer(0)),
          ]),
        AML.device(
          "TIM_",
          [
            AML.name("_HID", AML.string("ACPI000E")),
            AML.method("_STA", [AML.return(AML.integer(0x0f))]),
          ]),
      ])
  }

  private func table(wrapping terms: [UInt8]) -> [UInt8] {
    // `AML.table` supplies the fixed header and correct checksum; the fuzzed
    // bytes are exactly the AML term list inside it.
    AML.table([terms])
  }

  private func runACPI(_ input: [UInt8], budget: inout DeviceKitFuzzBudget)
    -> DeviceKitFuzzOutcome
  {
    guard budget.consume(UInt64(input.count)) else { return .incomplete }
    var coverage: Set<UInt64> = [1]
    let block = table(wrapping: input)
    switch platformInventory(.acpi(definitionBlocks: [block]), host: AMLIsolatedHost()) {
    case .failure:
      coverage.insert(10)
    case .success(let inventory):
      coverage.insert(11)
      guard budget.consume(UInt64(inventory.nodes.count + inventory.diagnostics.count + 1))
      else { return .incomplete }
      if inventory.nodes.isEmpty { coverage.insert(12) } else { coverage.insert(13) }
      if inventory.nodes.count > 1 { coverage.insert(14) }
      if !inventory.diagnostics.isEmpty { coverage.insert(15) }
      if inventory.nodes.contains(where: { !$0.resources.isEmpty }) { coverage.insert(16) }
      if let violation = validate(inventory) { return .violation(violation) }
    }
    return .completed(coverage: coverage.sorted())
  }

  func testAMLBytesNeverBreakTheInventory() {
    let configuration = DeviceKitFuzzConfiguration(
      side: .deviceResponses, seed: 0xac01_0000, iterations: 1200,
      maximumInputBytes: 512, maximumCorpusEntries: 128, operationBudget: 4096)!
    let valid = acpiSeed()
    let result = runDeviceKitFuzzCampaign(
      configuration: configuration,
      seeds: [valid, Array(valid.dropFirst()), [0], [0xff, 0xff, 0xff, 0xff]]
    ) { input, budget in runACPI(input, budget: &budget) }
    if let failure = result.failure {
      XCTFail("iteration \(failure.iteration): \(failure.violation), input \(failure.input)")
    }
    XCTAssertEqual(result.executions, configuration.iterations)
    XCTAssertGreaterThanOrEqual(result.coverageEdges, 4)
  }
}
