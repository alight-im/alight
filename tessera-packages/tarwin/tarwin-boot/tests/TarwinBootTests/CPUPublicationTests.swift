import TarwinBoot
import Testing

private func publicationMADT(_ records: [UInt8]) -> [UInt8] {
  var table = Array(repeating: UInt8(0), count: 44) + records
  table.replaceSubrange(0..<4, with: "APIC".utf8)
  for i in 0..<4 { table[4 + i] = UInt8(truncatingIfNeeded: table.count >> (8 * i)) }
  table[8] = 5
  table[9] = 0 &- table.reduce(0, &+)
  return table
}

private func publicationLocalAPIC(_ id: UInt8) -> [UInt8] {
  [0, 8, id, id, 1, 0, 0, 0]
}

private func publicationInventory(_ ids: [UInt8]) -> [FirmwareProcessor]? {
  var output = Array(repeating: FirmwareProcessor.empty, count: ids.count)
  return output.withUnsafeMutableBufferPointer { storage in
    guard let count = madtProcessors(
      HostBytes(publicationMADT(ids.flatMap(publicationLocalAPIC))), family: .x64,
      into: storage)
    else { return nil }
    return Array(storage.prefix(count))
  }
}

private func incompleteX64Features() -> CPUStartupSecurityFeatureSet {
  var features = CPUStartupSecurityFeatureSet()
  features.insert(.cet)
  features.insert(.smep)
  features.insert(.smap)
  return features
}

private func blankPublishedCPUs(_ count: Int) -> [PublishedCPU] {
  Array(
    repeating: PublishedCPU(inventoryIndex: 0, hardwareID: 0, acpiUID: nil, role: .boot),
    count: count)
}

@Test func detailedAdmissionReportsUnsupportedTransport() throws {
  let inventory = try #require(publicationInventory([11, 22]))
  var states = [UInt8](repeating: 0, count: inventory.count)
  let failure: CPUStartupAdmissionFailure? = inventory.withUnsafeBufferPointer { processors in
    states.withUnsafeMutableBufferPointer { state in
      switch CPUStartupController.admit(
        family: .x64, transport: .psciCPUOn, processors: processors, states: state,
        bootHardwareID: 11)
      {
      case .success: return nil
      case .failure(let failure): return failure
      }
    }
  }
  #expect(failure == .unsupportedTransport)
}

@Test func detailedAdmissionStaysExactAtTheProcessorScaleCeiling() {
  var inventory = (0..<4096).map {
    FirmwareProcessor(hardwareID: UInt64($0), acpiUID: UInt32($0))
  }
  var states = [UInt8](repeating: 0, count: inventory.count)
  let admitted: Bool = inventory.withUnsafeBufferPointer { processors in
    states.withUnsafeMutableBufferPointer { state in
      CPUStartupController(
        family: .x64, transport: .x64InitSipiSipi, processors: processors, states: state,
        bootHardwareID: 0) != nil
    }
  }
  #expect(admitted)

  inventory[4095] = FirmwareProcessor(hardwareID: 0, acpiUID: 5000)
  let hardwareFailure: CPUStartupAdmissionFailure? = inventory.withUnsafeBufferPointer { processors in
    states.withUnsafeMutableBufferPointer { state in
      switch CPUStartupController.admit(
        family: .x64, transport: .x64InitSipiSipi, processors: processors, states: state,
        bootHardwareID: 0)
      {
      case .success: return nil
      case .failure(let failure): return failure
      }
    }
  }
  #expect(hardwareFailure == .duplicateProcessorHardwareID(inventoryIndex: 4095, hardwareID: 0))

  inventory[4095] = FirmwareProcessor(hardwareID: 5000, acpiUID: 0)
  let uidFailure: CPUStartupAdmissionFailure? = inventory.withUnsafeBufferPointer { processors in
    states.withUnsafeMutableBufferPointer { state in
      switch CPUStartupController.admit(
        family: .x64, transport: .x64InitSipiSipi, processors: processors, states: state,
        bootHardwareID: 0)
      {
      case .success: return nil
      case .failure(let failure): return failure
      }
    }
  }
  #expect(uidFailure == .duplicateProcessorACPIUID(inventoryIndex: 4095, acpiUID: 0))
}

@Test func maximumScaleStartupAdmissionBenchmark() {
  // Repeat complete startup-inventory validation at the architectural
  // ceiling. Exact admission is the behavioural assertion; the printed
  // duration is the scale benchmark for indexed duplicate validation.
  let inventory = (0..<4096).map {
    FirmwareProcessor(hardwareID: UInt64($0), acpiUID: UInt32($0))
  }
  var states = [UInt8](repeating: 0, count: inventory.count)
  let clock = ContinuousClock()
  var accepted = 0
  let elapsed = clock.measure {
    for _ in 0..<8 {
      inventory.withUnsafeBufferPointer { processors in
        states.withUnsafeMutableBufferPointer { state in
          if CPUStartupController(
            family: .x64, transport: .x64InitSipiSipi, processors: processors, states: state,
            bootHardwareID: 0) != nil
          { accepted += 1 }
        }
      }
    }
  }
  #expect(accepted == 8)
  print("maximum-scale startup inventory validation, 8 passes: \(elapsed)")
}

@Test func detailedAdmissionNamesTheDuplicateHardwareIdentity() {
  let inventory = [
    FirmwareProcessor(hardwareID: 11, acpiUID: 11),
    FirmwareProcessor(hardwareID: 22, acpiUID: 22),
    FirmwareProcessor(hardwareID: 22, acpiUID: 33),
  ]
  var states = [UInt8](repeating: 0, count: inventory.count)
  let failure: CPUStartupAdmissionFailure? = inventory.withUnsafeBufferPointer { processors in
    states.withUnsafeMutableBufferPointer { state in
      switch CPUStartupController.admit(
        family: .x64, transport: .x64InitSipiSipi, processors: processors, states: state,
        bootHardwareID: 11)
      {
      case .success: return nil
      case .failure(let failure): return failure
      }
    }
  }
  #expect(failure == .duplicateProcessorHardwareID(inventoryIndex: 2, hardwareID: 22))
}

@Test func detailedKernelEntryReportsMissingSecurityTransition() throws {
  let inventory = try #require(publicationInventory([11, 22]))
  var states = [UInt8](repeating: 0, count: inventory.count)
  let failure: CPUStartupTransitionFailure? = try inventory.withUnsafeBufferPointer { processors in
    try states.withUnsafeMutableBufferPointer { state in
      var controller = try #require(
        CPUStartupController(
          family: .x64, transport: .x64InitSipiSipi, processors: processors, states: state,
          bootHardwareID: 11))
      let candidate = controller.nextStartup()
      let request = try #require(candidate)
      if case .failure(let failure) = controller.admitKernelEntry(request) { return failure }
      return nil
    }
  }
  #expect(failure == .securityEvidenceNotReady(inventoryIndex: 1))
}

@Test func detailedSecurityAdmissionReportsTheMissingFeature() throws {
  let inventory = try #require(publicationInventory([11, 22]))
  var states = [UInt8](repeating: 0, count: inventory.count)
  let namesUMIP: Bool = try inventory.withUnsafeBufferPointer { processors in
    try states.withUnsafeMutableBufferPointer { state in
      var controller = try #require(
        CPUStartupController(
          family: .x64, transport: .x64InitSipiSipi, processors: processors, states: state,
          bootHardwareID: 11))
      let candidate = controller.nextStartup()
      let request = try #require(candidate)
      guard case .failure(.securityEvidenceMismatch(let missing, let unexpected)) =
        controller.admitSecurityFeatures(request, features: incompleteX64Features())
      else { return false }
      return missing.contains(.umip) && unexpected.rawValue == 0
    }
  }
  #expect(namesUMIP)
}

@Test func publicationRefusesAnUnenteredSecondaryWithoutWriting() throws {
  let inventory = try #require(publicationInventory([11, 22, 33]))
  var states = [UInt8](repeating: 0, count: inventory.count)
  var publication = blankPublishedCPUs(inventory.count)
  let outcome: (failure: CPUPublicationFailure?, first: PublishedCPU) = try inventory
    .withUnsafeBufferPointer { processors in
      try states.withUnsafeMutableBufferPointer { state in
        try publication.withUnsafeMutableBufferPointer { output in
          var controller = try #require(
            CPUStartupController(
              family: .x64, transport: .x64InitSipiSipi, processors: processors, states: state,
              bootHardwareID: 11))
          let firstCandidate = controller.nextStartup()
          let secondCandidate = controller.nextStartup()
          let first = try #require(firstCandidate)
          let second = try #require(secondCandidate)
          let required = CPUStartupSecurityFeatureSet.required(for: .x64)
          let firstSecurity = controller.securityFeaturesReady(first, features: required)
          try #require(firstSecurity)
          let firstEntry = controller.enterKernel(first)
          try #require(firstEntry)
          _ = second
          let result = controller.publishKernelEnteredCPUs(into: output)
          let failure: CPUPublicationFailure?
          if case .failure(let exact) = result { failure = exact } else { failure = nil }
          return (failure, output[0])
        }
      }
    }
  #expect(
    outcome.failure == .secondaryNotEntered(inventoryIndex: 2, hardwareID: 33)
      && outcome.first.hardwareID == 0)
}

@Test func publicationEmitsTheCompletePopulationInFirmwareOrder() throws {
  let inventory = try #require(publicationInventory([11, 22, 33]))
  var states = [UInt8](repeating: 0, count: inventory.count)
  var publication = blankPublishedCPUs(inventory.count)
  let published: [PublishedCPU] = try inventory.withUnsafeBufferPointer { processors in
    try states.withUnsafeMutableBufferPointer { state in
      try publication.withUnsafeMutableBufferPointer { output in
        var controller = try #require(
          CPUStartupController(
            family: .x64, transport: .x64InitSipiSipi, processors: processors, states: state,
            bootHardwareID: 11))
        let required = CPUStartupSecurityFeatureSet.required(for: .x64)
        while let request = controller.nextStartup() {
          let security = controller.securityFeaturesReady(request, features: required)
          try #require(security)
          let entered = controller.enterKernel(request)
          try #require(entered)
        }
        guard case .success(let count) = controller.publishKernelEnteredCPUs(into: output)
        else { return [] }
        return Array(output.prefix(count))
      }
    }
  }
  #expect(
    published == [
      PublishedCPU(inventoryIndex: 0, hardwareID: 11, acpiUID: 11, role: .boot),
      PublishedCPU(inventoryIndex: 1, hardwareID: 22, acpiUID: 22, role: .secondary),
      PublishedCPU(inventoryIndex: 2, hardwareID: 33, acpiUID: 33, role: .secondary),
    ])
}

@Test func publicationRejectsKernelEvidenceTheIssuerNeverMade() throws {
  let inventory = try #require(publicationInventory([11, 22]))
  var states = [UInt8](repeating: 0, count: inventory.count)
  var publication = blankPublishedCPUs(inventory.count)
  let failure: CPUPublicationFailure? = try inventory.withUnsafeBufferPointer { processors in
    try states.withUnsafeMutableBufferPointer { state in
      try publication.withUnsafeMutableBufferPointer { output in
        let controller = try #require(
          CPUStartupController(
            family: .x64, transport: .x64InitSipiSipi, processors: processors, states: state,
            bootHardwareID: 11))
        state[1] = 3
        if case .failure(let failure) = controller.publishKernelEnteredCPUs(into: output) {
          return failure
        }
        return nil
      }
    }
  }
  #expect(failure == .startupEvidenceCorrupted(inventoryIndex: 1))
}

@Test func publicationReportsInsufficientScratchExactly() throws {
  let inventory = try #require(publicationInventory([11]))
  var states = [UInt8](repeating: 0, count: inventory.count)
  var publication = blankPublishedCPUs(0)
  let failure: CPUPublicationFailure? = try inventory.withUnsafeBufferPointer { processors in
    try states.withUnsafeMutableBufferPointer { state in
      try publication.withUnsafeMutableBufferPointer { output in
        let controller = try #require(
          CPUStartupController(
            family: .x64, transport: .x64InitSipiSipi, processors: processors, states: state,
            bootHardwareID: 11))
        if case .failure(let failure) = controller.publishKernelEnteredCPUs(into: output) {
          return failure
        }
        return nil
      }
    }
  }
  #expect(failure == .scratchTooSmall(required: 1, provided: 0))
}
