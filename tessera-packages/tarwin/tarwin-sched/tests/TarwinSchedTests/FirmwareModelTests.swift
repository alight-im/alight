import TarwinSched
import XCTest

final class FirmwareModelTests: XCTestCase {
  func testCapacityModelsNormalizeACPCEvidence() {
    guard let fast = CPUFirmwareCapacity.acpiCPPC(highestPerformance: 2_000, nominalPerformance: 1_600),
      let slow = CPUFirmwareCapacity.acpiCPPC(highestPerformance: 1_000, nominalPerformance: 1_000)
    else { return XCTFail("valid firmware capacity evidence was rejected") }
    let inputs = [fast, slow]
    var outputs = [CPUCapacityModel](repeating: CPUCapacityModel(), count: inputs.count)

    XCTAssertTrue(inputs.withUnsafeBufferPointer { input in
      outputs.withUnsafeMutableBufferPointer { output in
        buildCPUCapacityModels(input, into: output)
      }
    })
    XCTAssertEqual(outputs[0].capacityPpb, 1_000_000_000)
    XCTAssertEqual(outputs[0].nominalCapacityPpb, 800_000_000)
    XCTAssertEqual(outputs[1].capacityPpb, 500_000_000)
    XCTAssertEqual(outputs[1].nominalCapacityPpb, 500_000_000)
  }

  func testCapacityModelsRejectMixedFirmwareScales() {
    guard let acpi = CPUFirmwareCapacity.acpiCPPC(highestPerformance: 2_000, nominalPerformance: 2_000),
      let deviceTree = CPUFirmwareCapacity.deviceTreeCapacity(
        capacityDmipsMHz: 1_024, maximumFrequencyHz: 1_000_000_000)
    else { return XCTFail("valid firmware capacity evidence was rejected") }
    let inputs = [acpi, deviceTree]
    var outputs = [CPUCapacityModel](repeating: CPUCapacityModel(), count: inputs.count)
    XCTAssertFalse(inputs.withUnsafeBufferPointer { input in
      outputs.withUnsafeMutableBufferPointer { output in
        buildCPUCapacityModels(input, into: output)
      }
    })
    XCTAssertEqual(outputs[0].capacityPpb, 0)
    XCTAssertEqual(outputs[1].capacityPpb, 0)
  }

  func testCapacityEvidenceValidationAndFailureAtomicity() {
    XCTAssertNil(CPUFirmwareCapacity.acpiCPPC(highestPerformance: 0, nominalPerformance: 1))
    XCTAssertNil(CPUFirmwareCapacity.acpiCPPC(highestPerformance: 100, nominalPerformance: 0))
    XCTAssertNil(CPUFirmwareCapacity.acpiCPPC(highestPerformance: 100, nominalPerformance: 101))
    XCTAssertNil(CPUFirmwareCapacity.deviceTreeCapacity(capacityDmipsMHz: 0, maximumFrequencyHz: 1))
    XCTAssertNil(CPUFirmwareCapacity.deviceTreeCapacity(capacityDmipsMHz: 1, maximumFrequencyHz: 0))

    guard let fast = CPUFirmwareCapacity.deviceTreeCapacity(
      capacityDmipsMHz: UInt32.max, maximumFrequencyHz: UInt64(UInt32.max)),
      let tiny = CPUFirmwareCapacity.deviceTreeCapacity(capacityDmipsMHz: 1, maximumFrequencyHz: 1)
    else { return XCTFail("valid firmware capacity evidence was rejected") }
    // One unit against a nearly 2^64-unit fastest CPU rounds below the
    // minimum nonzero placement quantum and must reject the whole set.
    let inputs = [fast, tiny]
    var outputs = [CPUCapacityModel](repeating: CPUCapacityModel(), count: inputs.count)
    XCTAssertFalse(inputs.withUnsafeBufferPointer { input in
      outputs.withUnsafeMutableBufferPointer { output in
        buildCPUCapacityModels(input, into: output)
      }
    })
    XCTAssertEqual(outputs[0].capacityPpb, 0)
    XCTAssertEqual(outputs[1].capacityPpb, 0)
  }

  func testDeviceTreeCapacityUsesMaximumFrequencyBeforeNormalization() {
    guard let fast = CPUFirmwareCapacity.deviceTreeCapacity(
      capacityDmipsMHz: 1_000, maximumFrequencyHz: 2_000_000_000),
      let slow = CPUFirmwareCapacity.deviceTreeCapacity(
        capacityDmipsMHz: 1_000, maximumFrequencyHz: 1_000_000_000)
    else { return XCTFail("valid device-tree capacity evidence was rejected") }
    let inputs = [fast, slow]
    var outputs = [CPUCapacityModel](repeating: CPUCapacityModel(), count: 2)
    XCTAssertTrue(inputs.withUnsafeBufferPointer { input in
      outputs.withUnsafeMutableBufferPointer { output in
        buildCPUCapacityModels(input, into: output)
      }
    })
    XCTAssertEqual(outputs[0].capacityPpb, 1_000_000_000)
    XCTAssertEqual(outputs[1].capacityPpb, 500_000_000)
  }

  func testDeviceTreeCapacityNormalizationUsesExactWideProducts() {
    guard let reference = CPUFirmwareCapacity.deviceTreeCapacity(
      capacityDmipsMHz: 1_000, maximumFrequencyHz: 2_000_000_000),
      let awkward = CPUFirmwareCapacity.deviceTreeCapacity(
        capacityDmipsMHz: 999, maximumFrequencyHz: 1_999_999_999)
    else { return XCTFail("valid device-tree capacity evidence was rejected") }
    let inputs = [reference, awkward]
    var outputs = [CPUCapacityModel](repeating: CPUCapacityModel(), count: 2)
    XCTAssertTrue(inputs.withUnsafeBufferPointer { input in
      outputs.withUnsafeMutableBufferPointer { output in
        buildCPUCapacityModels(input, into: output)
      }
    })
    // floor((999 * 1,999,999,999 * 1e9) / (1000 * 2,000,000,000)).
    XCTAssertEqual(outputs[1].capacityPpb, 998_999_999)
  }

  func testDeviceTreeDynamicPowerUsesExactVoltageSquaredFrequencyUnits() {
    XCTAssertEqual(
      deviceTreeDynamicPowerMicrowatts(
        dynamicPowerCoefficient: 100, voltageMicrovolts: 1_000_000,
        frequencyHz: 1_000_000_000),
      100_000)
    // 1 µW/MHz/V² at 1.000001 V and 1 MHz is fractionally above one microwatt;
    // power rounds upward rather than disappearing at integer quantization.
    XCTAssertEqual(
      deviceTreeDynamicPowerMicrowatts(
        dynamicPowerCoefficient: 1, voltageMicrovolts: 1_000_001,
        frequencyHz: 1_000_000),
      2)
    XCTAssertEqual(
      deviceTreeDynamicPowerMicrowatts(
        dynamicPowerCoefficient: 12_345, voltageMicrovolts: 1_234_567,
        frequencyHz: 2_345_678_901),
      44_135_595)
    XCTAssertNil(deviceTreeDynamicPowerMicrowatts(
      dynamicPowerCoefficient: 0, voltageMicrovolts: 1_000_000,
      frequencyHz: 1_000_000))
    XCTAssertNil(deviceTreeDynamicPowerMicrowatts(
      dynamicPowerCoefficient: UInt32.max, voltageMicrovolts: UInt32.max,
      frequencyHz: UInt64.max))

    let oracle: [(UInt32, UInt32, UInt64, UInt32)] = [
      (66252, 841737, 947458566, 44474601),
      (63044, 702511, 594189852, 18487375),
      (76632, 999370, 2496139613, 191043229),
      (160258, 749362, 724795184, 65225641),
      (145724, 1161285, 2939491241, 577671428),
      (131235, 502544, 1302335162, 43163895),
      (7433, 1376006, 2235243278, 31457890),
      (45267, 1330932, 921329717, 73876877),
      (132990, 1376288, 1768823347, 445576312),
      (47940, 847591, 1480755855, 50998120),
      (30752, 591417, 2466473835, 26530015),
      (68251, 1059906, 2117192540, 162331977),
    ]
    for (coefficient, voltage, frequency, expected) in oracle {
      XCTAssertEqual(
        deviceTreeDynamicPowerMicrowatts(
          dynamicPowerCoefficient: coefficient, voltageMicrovolts: voltage,
          frequencyHz: frequency),
        expected)
    }

    guard let state = CPUFirmwarePowerState.deviceTreeDynamicPower(
      performance: 1_000, frequencyHz: 1_000_000_000,
      voltageMicrovolts: 1_000_000, dynamicPowerCoefficient: 100)
    else { return XCTFail("valid dynamic-power state was rejected") }
    XCTAssertEqual(state.powerMicrowatts, 100_000)
  }

  func testFrequencyModelNormalizesCapacityAndEnergyPerReferenceWork() {
    guard let full = CPUFirmwarePowerState(
      performance: 1_000, frequencyHz: 2_000_000_000, powerMicrowatts: 5_000),
      let half = CPUFirmwarePowerState(
        performance: 500, frequencyHz: 1_000_000_000, powerMicrowatts: 2_000),
      let quarter = CPUFirmwarePowerState(
        performance: 250, frequencyHz: 500_000_000, powerMicrowatts: 1_100)
    else { return XCTFail("valid power states were rejected") }
    let states = [full, half, quarter]
    var points = [FrequencyPoint](repeating: FrequencyPoint(hz: 0, capacity: 0, energy: 0), count: 3)

    XCTAssertTrue(states.withUnsafeBufferPointer { state in
      points.withUnsafeMutableBufferPointer { output in
        buildCPUFrequencyModel(cpuCapacityPpb: 500_000_000, states: state, into: output)
      }
    })
    XCTAssertEqual(points[0].hz, 2_000_000_000)
    XCTAssertEqual(points[0].capacity, 1_000_000_000)
    XCTAssertEqual(points[0].energy, 10_000)
    XCTAssertEqual(points[1].capacity, 500_000_000)
    XCTAssertEqual(points[1].energy, 8_000)
    XCTAssertEqual(points[2].capacity, 250_000_000)
    XCTAssertEqual(points[2].energy, 8_800)
  }

  func testFrequencyModelRejectsContradictoryStatesWithoutPartialOutput() {
    guard let first = CPUFirmwarePowerState(
      performance: 100, frequencyHz: 1_000_000_000, powerMicrowatts: 1_000),
      let duplicatePerformance = CPUFirmwarePowerState(
        performance: 100, frequencyHz: 2_000_000_000, powerMicrowatts: 2_000),
      let duplicateFrequency = CPUFirmwarePowerState(
        performance: 200, frequencyHz: 1_000_000_000, powerMicrowatts: 2_000)
    else { return XCTFail("valid power states were rejected") }
    for states in [[first, duplicatePerformance], [first, duplicateFrequency]] {
      var points = [FrequencyPoint](repeating: FrequencyPoint(hz: 99, capacity: 99, energy: 99), count: 2)
      XCTAssertFalse(states.withUnsafeBufferPointer { state in
        points.withUnsafeMutableBufferPointer { output in
          buildCPUFrequencyModel(cpuCapacityPpb: 1_000_000_000, states: state, into: output)
        }
      })
      XCTAssertEqual(points[0].hz, 99)
      XCTAssertEqual(points[0].capacity, 99)
      XCTAssertEqual(points[0].energy, 99)
      XCTAssertEqual(points[1].hz, 99)
    }
  }

  func testFrequencyModelRejectsUnrepresentableEnergyInsteadOfClamping() {
    guard let tinyCapacity = CPUFirmwarePowerState(
      performance: 1, frequencyHz: 1, powerMicrowatts: UInt32.max),
      let full = CPUFirmwarePowerState(
        performance: UInt32.max, frequencyHz: 2, powerMicrowatts: 1)
    else { return XCTFail("valid power states were rejected") }
    // The fastest CPU's one-performance state has capacity 232 ppb. Its
    // energy cost exceeds the UInt32 model representation and must fail closed.
    let states = [tinyCapacity, full]
    var points = [FrequencyPoint](repeating: FrequencyPoint(hz: 7, capacity: 7, energy: 7), count: 2)
    XCTAssertFalse(states.withUnsafeBufferPointer { state in
      points.withUnsafeMutableBufferPointer { output in
        buildCPUFrequencyModel(cpuCapacityPpb: 1_000_000_000, states: state, into: output)
      }
    })
    XCTAssertEqual(points[0].hz, 7)
  }

  func testStaticEnergyModelChoosesLeastPowerPerReferenceWork() {
    guard let inefficientFast = CPUFirmwarePowerState(
      performance: 1_000, frequencyHz: 2_000_000_000, powerMicrowatts: 6_000),
      let efficientMiddle = CPUFirmwarePowerState(
        performance: 500, frequencyHz: 1_000_000_000, powerMicrowatts: 2_000),
      let slow = CPUFirmwarePowerState(
        performance: 250, frequencyHz: 500_000_000, powerMicrowatts: 1_500)
    else { return XCTFail("valid power states were rejected") }
    let model = [inefficientFast, efficientMiddle, slow].withUnsafeBufferPointer { states in
      buildCPUStaticEnergyModel(cpuCapacityPpb: 800_000_000, states: states)
    }
    XCTAssertEqual(model?.capacityPpb, 800_000_000)
    XCTAssertEqual(model?.efficientCapacityPpb, 400_000_000)
    XCTAssertEqual(model?.energyMicrowattsPerReferenceCPU, 5_000)
  }

  func testStaticEnergyModelTiesChooseHigherCapacityThenLowerFrequency() {
    guard let low = CPUFirmwarePowerState(
      performance: 500, frequencyHz: 1_000_000_000, powerMicrowatts: 2_000),
      let high = CPUFirmwarePowerState(
        performance: 1_000, frequencyHz: 2_000_000_000, powerMicrowatts: 4_000)
    else { return XCTFail("valid power states were rejected") }
    let model = [low, high].withUnsafeBufferPointer { states in
      buildCPUStaticEnergyModel(cpuCapacityPpb: 1_000_000_000, states: states)
    }
    // Both states cost 4,000 uW per reference CPU. The higher-capacity one is
    // the more useful efficient operating point for placement.
    XCTAssertEqual(model?.efficientCapacityPpb, 1_000_000_000)
  }
}
