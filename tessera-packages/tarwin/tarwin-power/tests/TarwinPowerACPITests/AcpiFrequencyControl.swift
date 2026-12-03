import TarwinFirmware
import TarwinPower
import TarwinPowerACPI
import XCTest

final class AcpiFrequencyControlTests: XCTestCase {
  func testAProcessorsControlPointsAreItsStatesControlValues() throws {
    var acpi = loaded(perfTable)
    let decoded = try performance(&acpi, uids: [0, 3]).get()
    let points = UnsafeMutableBufferPointer<FrequencyControlPoint>.allocate(capacity: 8)
    defer { points.deallocate() }
    let count = decoded.states.withUnsafeBufferPointer {
      acpiFrequencyControlPoints(decoded.cpus[0], states: $0, into: points)
    }
    let states = decoded.states(cpu: 0)
    XCTAssertEqual(count, states.count)
    XCTAssertEqual(points.prefix(states.count).map(\.hz), states.map(\.frequencyHz))
    XCTAssertEqual(points.prefix(states.count).map(\.control), states.map { UInt64($0.control) })
    // The firmware's latency in the scheduler's unit.
    XCTAssertEqual(
      points.prefix(states.count).map(\.transitionNanoseconds),
      states.map { UInt64($0.transitionLatencyUS) * 1_000 })
    // The register the values go to is the processor's own.
    let register = try XCTUnwrap(decoded.cpus[0].control?.performanceRegister)
    XCTAssertEqual(register.space, PerformanceRegister.fixedHardware)
    XCTAssertEqual(register.address, decoded.cpus[0].control?.address)
    XCTAssertEqual(register.merging(points[1].control, into: 0), points[1].control)

    // No room, and a processor with no table.
    XCTAssertNil(
      decoded.states.withUnsafeBufferPointer {
        acpiFrequencyControlPoints(
          decoded.cpus[0], states: $0,
          into: UnsafeMutableBufferPointer(rebasing: points.prefix(states.count - 1)))
      })
    XCTAssertNil(
      decoded.states.withUnsafeBufferPointer {
        acpiFrequencyControlPoints(decoded.cpus[1], states: $0, into: points)
      })
  }

  func testOnlyADomainAnyProcessorMayWriteIsOneWrite() throws {
    var acpi = loaded(perfTable)
    let decoded = try performance(&acpi, uids: [0, 4, 5]).get()
    XCTAssertEqual(decoded.cpus[0].domain?.coordination, .softwareAny)
    XCTAssertEqual(acpiFrequencyCoordination(decoded.cpus[0].domain), .anyCPU)
    XCTAssertEqual(decoded.cpus[1].domain?.coordination, .hardwareAll)
    XCTAssertEqual(acpiFrequencyCoordination(decoded.cpus[1].domain), .everyCPU)
    XCTAssertNil(decoded.cpus[2].domain)
    XCTAssertEqual(acpiFrequencyCoordination(nil), .everyCPU)
  }

  func testCollaborativeLevelsComeFromTheStatedFrequencies() throws {
    var acpi = loaded(perfTable)
    let decoded = try performance(&acpi, uids: [3, 4, 6]).get()
    let third = try XCTUnwrap(decoded.cpus[0].collaborative)
    let scale = try XCTUnwrap(acpiCollaborativeScale(third))
    // The scale passes through the two points firmware states.
    XCTAssertEqual(
      scale.performance(hz: UInt64(try XCTUnwrap(third.lowestFrequencyMHz.stated)) * 1_000_000),
      third.lowestPerformance.stated)
    XCTAssertEqual(
      scale.performance(hz: UInt64(try XCTUnwrap(third.nominalFrequencyMHz.stated)) * 1_000_000),
      third.nominalPerformance.stated)
    let request = try XCTUnwrap(acpiCollaborativeRequest(third))
    guard case .register(let desired) = third.desiredPerformance else {
      return XCTFail("no desired register")
    }
    XCTAssertEqual(request.desired, desired.performanceRegister)
    guard case .register(let maximum) = third.maximumPerformance else {
      return XCTFail("no maximum register")
    }
    XCTAssertEqual(request.maximum, maximum.performanceRegister)

    // Levels firmware keeps in registers, and a revision that states no
    // frequency: the port has to read them, there is no scale from tables.
    XCTAssertNil(acpiCollaborativeScale(try XCTUnwrap(decoded.cpus[1].collaborative)))
    XCTAssertNil(acpiCollaborativeScale(try XCTUnwrap(decoded.cpus[2].collaborative)))
    XCTAssertNotNil(acpiCollaborativeRequest(try XCTUnwrap(decoded.cpus[1].collaborative)))
  }
}
