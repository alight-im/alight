import TarwinABI
import TarwinCallKernel
import TarwinObject
import TarwinPower
import TarwinPowerKernel
import TarwinSyscall
import XCTest

/// `Power.shutdown` (Tarwin §26.4, decision PW-116): the power service's
/// power-off and restart through the pinned controller of the machine's
/// validated device power plane.
final class PowerShutdownCallTests: XCTestCase {
  private func shutdown(_ service: inout Service, kind: UInt64, handle: UInt64? = nil)
    -> CallResult
  {
    service.calls.call(TarwinCall.powerShutdown, [handle ?? service.power, kind])
  }

  /// §26.4: devices are quiesced dependent before provider, and only then
  /// does the platform's power-off run.
  func testPowerOffQuiescesDependentsBeforeProvidersBeforeThePlatform() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)

    let result = shutdown(&service, kind: 0)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 0, "accepted")
    XCTAssertEqual(host.read { $0.shutdownLog }, [0, 1, 2, 200])
    XCTAssertEqual(host.read { $0.platformShutdowns }, [.powerOff])
    XCTAssertEqual(
      host.read { $0.powerEvents },
      [PowerStateEvent(boot: 1_000, from: .running, to: .off, phase: .none, cause: .request)])
    XCTAssertEqual(host.read { $0.powerState.pointee.state }, .off)
  }

  /// Restart is the same transition with the other kind handed to the
  /// platform primitive.
  func testRestartPassesTheRestartKindToThePlatform() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)

    let result = shutdown(&service, kind: 1)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 0, "accepted")
    XCTAssertEqual(host.read { $0.platformShutdowns }, [.restart])
    XCTAssertEqual(host.read { $0.powerState.pointee.state }, .off)
  }

  /// §26.4: a device that refuses stops the shutdown where it stands; the
  /// quiesced prefix is resumed in reverse order, the platform primitive
  /// never runs and the machine is running again, so a later shutdown
  /// proceeds.
  func testADeviceRefusalRollsBackThePrefixInReverseAndTheMachineRunsOn() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)
    host.refuseShutdownDevice = 1

    let result = shutdown(&service, kind: 0)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 1, "device refused")
    XCTAssertEqual(host.read { $0.shutdownLog }, [0, 1, 100])
    XCTAssertEqual(host.read { $0.platformShutdowns }, [], "the platform never ran")
    XCTAssertEqual(host.read { $0.powerEvents }, [], "a refused shutdown never leaves Running")
    XCTAssertEqual(host.read { $0.powerState.pointee.state }, .running)

    host.refuseShutdownDevice = -1
    let retry = shutdown(&service, kind: 0)
    XCTAssertEqual(retry.status, 0)
    XCTAssertEqual(retry.first, 0, "the refusal was not sticky: the machine runs on")
    XCTAssertEqual(host.read { $0.shutdownLog }, [0, 1, 100, 0, 1, 2, 200])
  }

  /// §26.4: the platform's pre-effect refusal resumes every quiesced
  /// device in reverse order and leaves the machine running.
  func testAPlatformRefusalResumesEveryDeviceInReverseOrder() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)
    host.refusePlatformShutdown = true

    let result = shutdown(&service, kind: 0)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 2, "platform refused")
    XCTAssertEqual(host.read { $0.shutdownLog }, [0, 1, 2, 200, 102, 101, 100])
    XCTAssertEqual(host.read { $0.powerEvents }, [], "a pre-effect refusal never leaves Running")
  }

  /// A rollback that cannot restore a provider is the degraded answer, not
  /// a pretense the machine is whole.
  func testAnUnfinishableRollbackIsAnsweredAsTheDegradedOutcome() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)
    host.refuseShutdownDevice = 1
    host.unresumableDevice = 0

    let result = shutdown(&service, kind: 0)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 3, "refused, rollback unfinished")
  }

  /// A degraded shutdown is finished by the serialized recovery operation:
  /// the retry restores only what is still suspended, never re-invokes the
  /// platform primitive, and leaves the policy running again.
  func testShutdownRecoveryCompletesTheRollbackWithoutReinvokingThePlatform() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)
    host.refuseShutdownDevice = 1
    host.unresumableDevice = 0

    let degraded = shutdown(&service, kind: 0)
    XCTAssertEqual(degraded.status, 0)
    XCTAssertEqual(degraded.first, 3, "refused, rollback unfinished")

    host.refuseShutdownDevice = -1
    host.unresumableDevice = -1
    let recovery = host.powerPolicy.pointee.recoverShutdown(machine: host.machine)
    XCTAssertEqual(recovery, .finished(.deviceRefused))
    XCTAssertEqual(host.read { $0.shutdownLog }, [0, 1, 100, 100])
    XCTAssertEqual(host.read { $0.platformShutdowns }, [], "the platform never ran")

    let retry = shutdown(&service, kind: 0)
    XCTAssertEqual(retry.status, 0)
    XCTAssertEqual(retry.first, 0, "recovery returned the policy to running")
  }

  /// Connected standby's maintenance interval is already awake: an accepted
  /// shutdown there is still recorded as leaving the standby state for Off.
  func testShutdownDuringStandbyMaintenanceIsRecordedAsOff() {
    let host = Host(userWords: 512, standby: true)
    let resources = Resources(host)
    var service = Service(host, resources)
    XCTAssertNotNil(host.powerState.pointee.beginSleep(.connectedStandby, at: 1_000))
    XCTAssertNotNil(host.powerState.pointee.finishSleep(.wake(.timer), at: 1_001))
    host.boot = 1_002

    let result = shutdown(&service, kind: 0)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 0, "accepted")
    let events = host.read { $0.powerEvents }
    XCTAssertEqual(events.last?.from, .connectedStandby)
    XCTAssertEqual(events.last?.to, .off)
    XCTAssertEqual(host.read { $0.powerState.pointee.state }, .off)
  }

  /// §26.4's exclusion: once a shutdown is accepted nothing else — not even
  /// another shutdown — is a transition of the running machine any more.
  func testAfterAnAcceptedShutdownTheMachineAnswersNoFurtherTransition() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)

    XCTAssertEqual(shutdown(&service, kind: 0).first, 0)
    let again = shutdown(&service, kind: 1)
    XCTAssertNotEqual(again.status, 0, "an accepted shutdown is terminal")
  }

  /// The transition is the Power resource holder's: a process without it
  /// cannot stop the machine.
  func testOnlyThePowerResourceHolderShutsTheMachineDown() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)
    let clock = service.client.install(resources.clock, rights: ResourceDirectory.maximumRights)

    let denied = shutdown(&service, kind: 0, handle: clock)
    XCTAssertNotEqual(denied.status, 0)
    XCTAssertEqual(host.read { $0.shutdownLog }, [], "nothing was quiesced")
    XCTAssertEqual(host.read { $0.platformShutdowns }, [])
  }

  /// The kind is 0 or 1; anything else never reaches the plane.
  func testAnUnknownKindIsRefusedBeforeAnyDeviceIsTouched() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)

    let result = shutdown(&service, kind: 5)
    XCTAssertNotEqual(result.status, 0)
    XCTAssertEqual(host.read { $0.shutdownLog }, [])
    XCTAssertEqual(host.read { $0.platformShutdowns }, [])
  }
}
