import Foundation
import TarwinABI
import TarwinObject
import TarwinPower
import TarwinPowerKernel
import TarwinPowerPolicy
import TarwinSyscall
import XCTest

/// §10.5 rule 2: a port's rings are consumed continuously "when the port
/// belongs to a process with a dedicated polling CPU (system services only,
/// through the `Power` resource's policy)". These calls are how the power
/// service decides that policy (decision PW-112).
final class PowerPollingCallTests: XCTestCase {
  private static func nanoseconds() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

  private func allows(_ host: Host, process: UInt64, cpu: UInt32) -> Bool {
    host.powerPolicy.pointee.withPolicy { $0.allowsDedicatedPolling(process: process, cpu: cpu) }
  }

  /// A service process and the koids of two system services it grants.
  private struct Fixture {
    var service: Service
    let target: UInt64
    let other: UInt64
  }

  private func fixture(_ host: Host, cpus: Int = 8) -> Fixture {
    let resources = Resources(host)
    let service = Service(host, resources)
    let target = Client(host, handles: 4)
    let other = Client(host, handles: 4)
    host.read {
      $0.systemServices.insert(target.koid)
      $0.systemServices.insert(other.koid)
    }
    return Fixture(service: service, target: target.koid, other: other.koid)
  }

  func testASystemServiceIsGrantedACpuAndTheGrantIsEffectuatedAndConsulted() {
    let host = Host()
    var fixed = fixture(host)
    XCTAssertFalse(allows(host, process: fixed.target, cpu: 3))
    let result = fixed.service.calls.call(
      TarwinCall.powerAllowPolling, [fixed.service.power, fixed.target, 3])
    XCTAssertEqual(result.status, 0)
    // tarwin-ipc's grant path consults exactly this answer.
    XCTAssertTrue(allows(host, process: fixed.target, cpu: 3))
    XCTAssertFalse(allows(host, process: fixed.target, cpu: 2))
    XCTAssertFalse(allows(host, process: fixed.other, cpu: 3))
    // The composition is told to dedicate the CPU, once, with the grant.
    XCTAssertEqual(
      host.read { $0.pollingGranted }.map { "\($0.process):\($0.cpu)" }, ["\(fixed.target):3"])
    XCTAssertTrue(host.read { $0.pollingRevoked }.isEmpty)
  }

  func testAProcessThatIsNotASystemServiceIsRefused() {
    let host = Host()
    var fixed = fixture(host)
    let application = Client(host, handles: 4)
    let result = fixed.service.calls.call(
      TarwinCall.powerAllowPolling, [fixed.service.power, application.koid, 1])
    XCTAssertEqual(result.status, status(4), "accessDenied: system services only")
    // A koid that is no live process is not a system service either.
    let nobody = fixed.service.calls.call(
      TarwinCall.powerAllowPolling, [fixed.service.power, 777_777, 1])
    XCTAssertEqual(nobody.status, status(4))
    XCTAssertFalse(allows(host, process: application.koid, cpu: 1))
    XCTAssertTrue(host.read { $0.pollingGranted }.isEmpty)
  }

  func testOnlyTheRegisteredPowerResourceGrants() {
    let host = Host()
    let resources = Resources(host)
    var service = Service(host, resources)
    let targetClient = Client(host, handles: 4)
    let target = targetClient.koid
    _ = host.read { $0.systemServices.insert(target) }
    // A handle that is not a resource: wrong type, decided before rights.
    let port = host.port(packets: 2)
    let notResource = service.client.install(port)
    XCTAssertEqual(
      service.calls.call(TarwinCall.powerAllowPolling, [notResource, target, 1]).status,
      status(3))
    // The registered Clock resource is not the Power resource.
    let clock = service.client.install(resources.clock, rights: ResourceDirectory.maximumRights)
    XCTAssertEqual(
      service.calls.call(TarwinCall.powerAllowPolling, [clock, target, 1]).status,
      status(4))
    // A Power resource handle without Inspect.
    let weak = service.client.install(resources.power, rights: TarwinRights.transfer)
    XCTAssertEqual(
      service.calls.call(TarwinCall.powerAllowPolling, [weak, target, 1]).status,
      status(4))
    // No such handle.
    XCTAssertEqual(
      service.calls.call(TarwinCall.powerAllowPolling, [9999, target, 1]).status,
      status(2))
    // The withdrawal's handle is checked the same way.
    XCTAssertEqual(
      service.calls.call(TarwinCall.powerWithdrawPolling, [clock, target]).status, status(4))
    XCTAssertTrue(host.read { $0.pollingGranted }.isEmpty)
  }

  func testOneProcessPollsOnOneCpuAndOneCpuServesOneProcess() {
    let host = Host()
    var fixed = fixture(host)
    XCTAssertEqual(
      fixed.service.calls.call(TarwinCall.powerAllowPolling, [fixed.service.power, fixed.target, 2])
        .status, 0)
    // The same pair again is the success it already was, effectuated once.
    XCTAssertEqual(
      fixed.service.calls.call(TarwinCall.powerAllowPolling, [fixed.service.power, fixed.target, 2])
        .status, 0)
    XCTAssertEqual(host.read { $0.pollingGranted }.count, 1)
    // A second CPU for the same process: badState, the detail the CPU it holds.
    let second = fixed.service.calls.call(
      TarwinCall.powerAllowPolling, [fixed.service.power, fixed.target, 5])
    XCTAssertEqual(second.status, status(23))
    XCTAssertEqual(second.detail, 2)
    // A second process on the same CPU: busy, the detail the holding process.
    let taken = fixed.service.calls.call(
      TarwinCall.powerAllowPolling, [fixed.service.power, fixed.other, 2])
    XCTAssertEqual(taken.status, status(22))
    XCTAssertEqual(taken.detail, fixed.target)
    // Neither refusal changed the policy.
    XCTAssertTrue(allows(host, process: fixed.target, cpu: 2))
    XCTAssertFalse(allows(host, process: fixed.target, cpu: 5))
    XCTAssertFalse(allows(host, process: fixed.other, cpu: 2))
  }

  func testWithdrawalEndsTheGrantAndFreesTheCpu() {
    let host = Host()
    var fixed = fixture(host)
    XCTAssertEqual(
      fixed.service.calls.call(TarwinCall.powerAllowPolling, [fixed.service.power, fixed.target, 4])
        .status, 0)
    XCTAssertEqual(
      fixed.service.calls.call(TarwinCall.powerWithdrawPolling, [fixed.service.power, fixed.target])
        .status, 0)
    XCTAssertFalse(allows(host, process: fixed.target, cpu: 4))
    XCTAssertEqual(host.read { $0.pollingRevoked }.map { "\($0.process):\($0.cpu)" }, ["\(fixed.target):4"])
    // The CPU is free for another process, and the process for another CPU.
    XCTAssertEqual(
      fixed.service.calls.call(TarwinCall.powerAllowPolling, [fixed.service.power, fixed.other, 4])
        .status, 0)
    XCTAssertEqual(
      fixed.service.calls.call(TarwinCall.powerAllowPolling, [fixed.service.power, fixed.target, 6])
        .status, 0)
    // One withdrawal ends the grant; the next finds nothing.
    XCTAssertEqual(
      fixed.service.calls.call(TarwinCall.powerWithdrawPolling, [fixed.service.power, fixed.target])
        .status, 0)
    XCTAssertEqual(
      fixed.service.calls.call(TarwinCall.powerWithdrawPolling, [fixed.service.power, fixed.target])
        .status, status(20), "notFound once nothing is held")
  }

  func testMalformedGrantsChangeNothing() {
    let host = Host()
    var fixed = fixture(host)
    // Process zero, a CPU the machine does not have, a CPU word that does
    // not fit 32 bits and a missing argument are invalid.
    for words in [
      [fixed.service.power, 0, 1],
      [fixed.service.power, fixed.target, 8],
      [fixed.service.power, fixed.target, UInt64(UInt32.max) + 1],
    ] {
      XCTAssertEqual(
        fixed.service.calls.call(TarwinCall.powerAllowPolling, words).status, status(1),
        "words \(words)")
    }
    XCTAssertEqual(
      fixed.service.calls.call(TarwinCall.powerAllowPolling, [fixed.service.power, fixed.target])
        .status, status(1), "the argument count is exact")
    XCTAssertEqual(
      fixed.service.calls.call(TarwinCall.powerWithdrawPolling, [fixed.service.power, 0]).status,
      status(1))
    XCTAssertTrue(host.read { $0.pollingGranted }.isEmpty)
    XCTAssertEqual(host.powerPolicy.pointee.withPolicy { $0.allowanceCount }, 0)
  }

  func testAProcessThatExitsLosesItsAllowance() {
    let host = Host()
    var fixed = fixture(host)
    XCTAssertEqual(
      fixed.service.calls.call(TarwinCall.powerAllowPolling, [fixed.service.power, fixed.target, 1])
        .status, 0)
    // The kernel's process-teardown path: no authority, no call.
    host.powerPolicy.pointee.processExited(fixed.target, machine: host.machine)
    XCTAssertFalse(allows(host, process: fixed.target, cpu: 1))
    XCTAssertEqual(host.read { $0.pollingRevoked }.map { "\($0.process):\($0.cpu)" }, ["\(fixed.target):1"])
    // The CPU can serve another process at once.
    XCTAssertEqual(
      fixed.service.calls.call(TarwinCall.powerAllowPolling, [fixed.service.power, fixed.other, 1])
        .status, 0)
  }

  func testACpuGoingOfflineLosesItsGrant() {
    let host = Host()
    var fixed = fixture(host)
    XCTAssertEqual(
      fixed.service.calls.call(TarwinCall.powerAllowPolling, [fixed.service.power, fixed.target, 6])
        .status, 0)
    host.powerPolicy.pointee.cpuOffline(6, machine: host.machine)
    XCTAssertFalse(allows(host, process: fixed.target, cpu: 6))
    XCTAssertEqual(host.read { $0.pollingRevoked }.map { "\($0.process):\($0.cpu)" }, ["\(fixed.target):6"])
    XCTAssertEqual(host.powerPolicy.pointee.withPolicy { $0.allowanceCount }, 0)
  }

  /// Nanoseconds for one grant and one withdrawal of distinct CPUs, the
  /// fastest of equal batches, with `cpus` CPUs in the machine.
  private func measure(cpus: Int) -> (grant: Double, withdraw: Double) {
    let host = Host(cpus: cpus)
    host.recording = false
    let resources = Resources(host)
    var service = Service(host, resources)
    let target = Client(host, handles: 4)
    _ = host.read { $0.systemServices.insert(target.koid) }
    let rounds = 400
    var grant = UInt64.max
    var withdraw = UInt64.max
    for round in 0..<rounds {
      // A grant and a withdrawal of one pair spread over the table: each
      // grant is a fresh insertion because the round before withdrew it.
      let cpu = UInt32(round % cpus)
      var start = Self.nanoseconds()
      let granted = service.calls.call(
        TarwinCall.powerAllowPolling, [service.power, target.koid, UInt64(cpu)])
      grant = min(grant, Self.nanoseconds() - start)
      guard granted.status == 0 else {
        XCTFail("the grant was refused")
        return (.infinity, .infinity)
      }
      start = Self.nanoseconds()
      let withdrawn = service.calls.call(
        TarwinCall.powerWithdrawPolling, [service.power, target.koid])
      withdraw = min(withdraw, Self.nanoseconds() - start)
      guard withdrawn.status == 0 else {
        XCTFail("the withdrawal found nothing")
        return (.infinity, .infinity)
      }
    }
    return (Double(grant), Double(withdraw))
  }

  func testAGrantAndAWithdrawalDoNotSlowDownWithTheNumberOfCpus() {
    let small = measure(cpus: 16)
    let large = measure(cpus: 4096)
    print(
      "power service ns/op with 16 and 4096 CPUs: "
        + "grant \(small.grant) \(large.grant), withdraw \(small.withdraw) \(large.withdraw)")
    // 256 times the CPUs; a scan of the table would cost far more.
    XCTAssertLessThan(large.grant, small.grant * 6 + 2_000)
    XCTAssertLessThan(large.withdraw, small.withdraw * 6 + 2_000)
  }
}
