import TarwinABI
import TarwinCallKernel
import TarwinObject
import TarwinPower
import TarwinPowerKernel
import TarwinSyscall
import XCTest

/// `Power.sleep` (Tarwin §26.1–3, decision PW-117): the power service's
/// synchronous suspend-to-idle and connected-standby transitions through the
/// machine's pinned sleep controller and board operations.
final class PowerSleepCallTests: XCTestCase {
  private func sleep(_ service: inout Service, mode: UInt64, handle: UInt64? = nil) -> CallResult {
    service.calls.call(TarwinCall.powerSleep, [handle ?? service.power, mode])
  }

  /// §26.1–3: wake sources arm before the first device; devices suspend
  /// dependent before provider, CPUs and memory enter deep idle in the
  /// platform order, and resume is the reverse order before the sources are
  /// disarmed and drained.
  func testSuspendToIdleRunsTheRequiredCycleOrder() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)

    let result = sleep(&service, mode: 0)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 0, "interrupt wake")
    XCTAssertEqual(
      host.read { $0.sleepLog },
      [200, 0, 1, 2, 400, 500, 600, 700, 800, 102, 101, 100, 300])
    XCTAssertEqual(host.read { $0.sleepAdmissions.count }, 1)
    XCTAssertEqual(host.read { $0.sleepFinishes.count }, 1)
    guard let finish = host.read({ $0.sleepFinishes.first }) else { return XCTFail("no finish") }
    XCTAssertEqual(finish.0, .wake(.interrupt))
    XCTAssertEqual(host.read { $0.powerEvents.map(\.to) }, [.suspendToIdle, .running])
    XCTAssertEqual(host.read { $0.powerEvents.map(\.cause) }, [.request, .wakeInterrupt])
    XCTAssertEqual(host.read { $0.sleepFollowUps }, [.resumed])
  }

  private func registerWakeSource(
    _ service: inout Service, owner: UInt64, device: UInt64, kind: UInt64
  ) -> UInt64 {
    let result = service.calls.call(
      TarwinCall.powerRegisterWakeSource, [service.power, owner, device, kind, 0])
    XCTAssertEqual(result.status, 0)
    return result.first
  }

  /// §26.2: sleep arming is the registry's selected owner-enabled set, not a
  /// platform blanket operation. The kernel arms exactly those registrations
  /// before the first device and disarms exactly them after the devices are
  /// running again.
  func testSleepArmsOnlyTheSelectedWakeSourcesAndDisarmsThemOnResume() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)
    let owner = Client(host, handles: 4).koid
    let interrupt = registerWakeSource(&service, owner: owner, device: 44, kind: 0)
    let timer = registerWakeSource(&service, owner: owner, device: 0, kind: 1)
    let unselected = registerWakeSource(&service, owner: owner, device: 45, kind: 0)
    XCTAssertEqual(
      service.calls.call(TarwinCall.powerSelectWakeSource, [service.power, unselected, 0]).status,
      0)

    let result = sleep(&service, mode: 0)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 0)
    XCTAssertEqual(host.read { $0.armedWakeSources }, [interrupt, timer])
    XCTAssertEqual(host.read { $0.disarmedWakeSources }, [interrupt, timer])
    XCTAssertEqual(
      host.read { $0.sleepLog },
      [200, 0, 1, 2, 400, 500, 600, 700, 800, 102, 101, 100, 300])
  }

  /// §26.2: a board refusal during arming rolls the already armed prefix back
  /// before the first device is suspended; it is not sticky once the board
  /// operation succeeds again.
  func testAnArmingRefusalRollsBackTheArmedPrefixBeforeThePlane() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)
    let owner = Client(host, handles: 4).koid
    let first = registerWakeSource(&service, owner: owner, device: 44, kind: 0)
    let second = registerWakeSource(&service, owner: owner, device: 45, kind: 0)
    host.refuseSleepArmDevice = 45

    let refused = sleep(&service, mode: 0)
    XCTAssertEqual(refused.status, 0)
    XCTAssertEqual(refused.first, 4, "arming failed")
    XCTAssertEqual(host.read { $0.armedWakeSources }, [first])
    XCTAssertEqual(host.read { $0.disarmedWakeSources }, [first])
    XCTAssertEqual(host.read { $0.sleepLog }, [200, 300])

    host.refuseSleepArmDevice = -1
    let retry = sleep(&service, mode: 0)
    XCTAssertEqual(retry.status, 0)
    XCTAssertEqual(retry.first, 0, "the refusal was not sticky")
    XCTAssertEqual(host.read { Array($0.armedWakeSources.suffix(2)) }, [first, second])
  }

  /// Connected standby uses the same cycle and carries its own wake cause;
  /// the composition proved its live periodic maintenance registration at
  /// admission rather than merely having a mode bit set.
  func testConnectedStandbyWakesByTimerAfterProvingMaintenance() {
    let host = Host(userWords: 512, standby: true)
    let resources = Resources(host)
    var service = Service(host, resources)
    host.sleepWakeCause = .timer

    let result = sleep(&service, mode: 1)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 1, "timer wake")
    XCTAssertEqual(host.read { $0.sleepAdmissions.first?.0 }, .connectedStandby)
    XCTAssertEqual(host.read { $0.powerEvents.map(\.phase) }, [.idle, .maintenance])
    XCTAssertEqual(host.read { $0.sleepFollowUps.count }, 1)
    guard case .maintain? = host.read({ $0.sleepFollowUps.first }) else {
      return XCTFail("a standby timer wake did not start maintenance")
    }
  }

  /// A board with no connected-standby support answers Unsupported rather
  /// than silently entering suspend-to-idle.
  func testUnsupportedConnectedStandbyNeverReachesThePlane() {
    let host = Host(userWords: 512, standby: false)
    let resources = Resources(host)
    var service = Service(host, resources)

    let result = sleep(&service, mode: 1)
    XCTAssertNotEqual(result.status, 0)
    XCTAssertEqual(host.read { $0.sleepLog }, [])
    XCTAssertEqual(host.read { $0.sleepAdmissions.count }, 0)
  }

  /// §26.2: a system wake lock is a temporary inhibitor. Admission expires
  /// deadlines first, but a live lock refuses the entry before a device or
  /// wake source is touched.
  func testALiveSystemWakeLockBlocksSleepBeforeThePlane() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)
    var client = Client(host)
    let port = host.port(packets: 4)
    let portHandle = client.install(port)
    XCTAssertEqual(client.acquire(kind: 0, reason: "backup", port: portHandle), 0)
    XCTAssertNotNil(host.take(port))

    let result = sleep(&service, mode: 0)
    XCTAssertNotEqual(result.status, 0, "busy")
    XCTAssertEqual(host.read { $0.sleepLog }, [])
    XCTAssertEqual(host.read { $0.sleepAdmissions.count }, 0)
  }

  /// A device refusal rolls back the suspended prefix in reverse order,
  /// drains the cycle and leaves the machine running, so a later sleep can
  /// be admitted.
  func testADeviceRefusalRollsBackAndTheMachineRunsOn() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)
    host.refuseSleepDevice = 1

    let result = sleep(&service, mode: 0)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 5, "device refused")
    XCTAssertEqual(host.read { $0.sleepLog }, [200, 0, 1, 100, 300])

    host.refuseSleepDevice = -1
    let retry = sleep(&service, mode: 0)
    XCTAssertEqual(retry.status, 0)
    XCTAssertEqual(retry.first, 0, "the refusal was not sticky")
  }

  /// Memory preparation is a pre-effect platform refusal: secondary CPUs
  /// are put back before every suspended device is restored in reverse order.
  func testAPlatformRefusalResumesEveryDeviceInReverseOrder() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)
    host.refuseSleepMemory = true

    let result = sleep(&service, mode: 0)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 6, "platform refused")
    XCTAssertEqual(
      host.read { $0.sleepLog },
      [200, 0, 1, 2, 400, 500, 800, 102, 101, 100, 300])
  }

  /// A rollback or drain that cannot finish is the degraded outcome, never
  /// a pretense that the machine is whole.
  func testAnUnfinishableRollbackIsAnsweredAsTheDegradedOutcome() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)
    host.refuseSleepDevice = 1
    host.unresumableSleepDevice = 0

    let result = sleep(&service, mode: 0)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 8, "refused, rollback unfinished")
  }

  /// A degraded sleep is finished by the serialized recovery operation, not
  /// by admitting a second cycle over a half-resumed plane. Recovery retries
  /// only the unavailable provider, produces the state-machine finish once,
  /// and then leaves the policy running.
  func testSleepRecoveryCompletesTheRollbackBeforeAnotherCycle() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)
    host.refuseSleepDevice = 1
    host.unresumableSleepDevice = 0

    let degraded = sleep(&service, mode: 0)
    XCTAssertEqual(degraded.status, 0)
    XCTAssertEqual(degraded.first, 8, "refused, rollback unfinished")
    XCTAssertEqual(host.read { $0.sleepFinishes.count }, 0)

    host.refuseSleepDevice = -1
    host.unresumableSleepDevice = -1
    let recovery = host.powerPolicy.pointee.recoverSleep(
      machine: host.machine, power: UnsafePointer(host.power))
    XCTAssertEqual(recovery, .deviceRefused)
    XCTAssertEqual(host.read { $0.sleepFinishes.count }, 1)
    XCTAssertEqual(host.read { $0.sleepLog }, [200, 0, 1, 100, 100, 300])

    let retry = sleep(&service, mode: 0)
    XCTAssertEqual(retry.status, 0)
    XCTAssertEqual(retry.first, 0, "recovery returned the policy to running")
  }

  /// The transition belongs to the `Power` resource holder.
  func testOnlyThePowerResourceHolderSleepsTheMachine() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)
    let clock = service.client.install(resources.clock, rights: ResourceDirectory.maximumRights)

    let denied = sleep(&service, mode: 0, handle: clock)
    XCTAssertNotEqual(denied.status, 0)
    XCTAssertEqual(host.read { $0.sleepLog }, [])
  }

  /// The mode is 0 or 1; anything else never reaches admission or the plane.
  func testAnUnknownModeIsRefusedBeforeAnyDeviceIsTouched() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)

    let result = sleep(&service, mode: 7)
    XCTAssertNotEqual(result.status, 0)
    XCTAssertEqual(host.read { $0.sleepLog }, [])
  }
}
