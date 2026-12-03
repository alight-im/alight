import TarwinBoot
import TarwinUpdate
import Testing

// §29: the switch to an installed train acts on what the installation and
// the soft reboot report (UP-050).

/// The fixture's train as one that updates firmware.
private func firmwareTrain() -> TrainFixture {
  var fixture = makeFixture()
  fixture.remanifest { $0.firmwareChanged = true }
  return fixture
}

@Suite struct TrainSwitchTests {
  @Test func aTrainWithANewKernelIsEnteredWithoutFirmware() {
    var world = RebootWorld()
    #expect(world.path == .softReboot)
    #expect(world.switchTrain() == .entered)
    #expect(world.platform.events.last == "enter")
    #expect(!world.platform.events.contains("restart") && !world.platform.events.contains("reset"))
  }

  @Test func aTrainThatUpdatesFirmwareRestartsThroughFirmwareAfterApplicationsSavedState() {
    var world = RebootWorld(firmwareTrain())
    #expect(world.path == .fullReboot)
    #expect(world.switchTrain() == .restarting(.train))
    #expect(world.platform.events == ["terminate", "restart"])
    #expect(world.platform.deadline == 1_000 + world.budget && world.platform.pendingApps == 0)
    // Nothing of a soft reboot happened: no measurement, and the slot's
    // tries are `tarboot`'s to consume.
    #expect(world.platform.measured == nil && world.slots.writes == 0)
    #expect(selectProtectedBootSlot(&world.slots, recoveryRequested: false) == .slot(.b))
  }

  @Test func aSoftRebootThatCannotBeMadeIsReplacedByARestartThroughFirmware() {
    var world = RebootWorld()
    world.platform.failPark = true
    #expect(world.switchTrain() == .restarting(.softReboot(.parking)))
    let events = world.platform.events
    // The stop is undone before the shutdown in order is asked for, and
    // applications are not told to terminate a second time.
    #expect(events.last == "restart" && !events.contains("reset"))
    #expect(events.firstIndex(of: "resume devices")! < events.firstIndex(of: "restart")!)
    #expect(events.filter { $0 == "terminate" }.count == 1)
  }

  @Test func aMeasuredSystemWhoseRestartIsRefusedIsResetAsItStands() {
    var world = RebootWorld()
    world.platform.failQuiesce = true
    world.platform.restartAnswer = .refused
    // PCR 12 names a boot set that does not run: the system cannot stay.
    #expect(world.switchTrain() == .reset(.softReboot(.quiesce)))
    #expect(world.platform.measured != nil)
    #expect(world.platform.events.suffix(2) == ["restart", "reset"])
  }

  @Test func aSystemThatCannotRunAgainIsResetWithoutAShutdownInOrder() {
    var world = RebootWorld()
    world.platform.failPlacement = true
    world.platform.processesStayStopped = true
    #expect(world.switchTrain() == .reset(.softReboot(.placement)))
    #expect(world.platform.events.last == "reset" && !world.platform.events.contains("restart"))
  }

  @Test func aRefusedRestartForATrainLeavesTheSystemRunningWithTheTrainArmed() {
    var world = RebootWorld(firmwareTrain())
    world.platform.restartAnswer = .refused
    #expect(world.switchTrain() == .stayed(.restartRefused))
    #expect(!world.platform.events.contains("reset"))
    #expect(selectProtectedBootSlot(&world.slots, recoveryRequested: false) == .slot(.b))
    // The same switch is made once the machine takes the restart.
    world.platform.restartAnswer = .accepted
    #expect(world.switchTrain() == .restarting(.train))
  }

  @Test func devicesLeftStoppedByARefusedRestartEndInAReset() {
    var world = RebootWorld(firmwareTrain())
    world.platform.restartAnswer = .stopped
    #expect(world.switchTrain() == .reset(.train))
    #expect(world.platform.events == ["terminate", "restart", "reset"])
  }

  @Test func aBootSetTheKernelCannotLoadIsLeftToFirmware() {
    var world = RebootWorld()
    world.platform.failLoad = true
    #expect(world.switchTrain() == .restarting(.bootSetUnavailable))
    #expect(world.platform.measured == nil)
    world = RebootWorld()
    world.platform.failLoad = true
    world.platform.restartAnswer = .refused
    #expect(world.switchTrain() == .stayed(.restartRefused))
    #expect(!world.platform.events.contains("reset"))
  }

  @Test func aBootSetFirmwareWouldRefuseDoesNotRestartTheSystem() {
    var world = RebootWorld()
    world.platform.kernelFits = false
    #expect(world.switchTrain() == .stayed(.softReboot(.kernelImage)))
    world = RebootWorld()
    world.platform.stored[world.platform.stored.count / 2] ^= 1
    #expect(world.switchTrain() == .stayed(.softReboot(.bootSetCorrupt)))
    #expect(!world.platform.events.contains("restart") && !world.platform.events.contains("reset"))
  }

  @Test func nothingIsAskedOfApplicationsForASwitchThatCannotBeMade() {
    for fixture in [makeFixture(), firmwareTrain()] {
      // The slot was taken out of the boot order after the installation.
      var world = RebootWorld(fixture)
      world.slots.configuration!.active = BootSlot.a.rawValue
      #expect(world.switchTrain() == .stayed(.slotNotArmed))
      #expect(world.platform.events.isEmpty)

      world = RebootWorld(fixture)
      world.budget = 0
      #expect(world.switchTrain() == .stayed(.noTerminationBudget))
      #expect(world.platform.events.isEmpty)

      // An activated train, a refused one and an unfinished download have
      // nothing to switch to; neither has a train in the running slot.
      world = RebootWorld(fixture)
      #expect(world.switchTrain(.activated(slot: .b)) == .stayed(.nothingToSwitch))
      #expect(world.switchTrain(.downloadIncomplete) == .stayed(.nothingToSwitch))
      #expect(world.switchTrain(.refused(.trainNotNewer)) == .stayed(.nothingToSwitch))
      #expect(world.switchTrain(.installed(slot: .a, path: world.path)) == .stayed(.nothingToSwitch))
      #expect(world.platform.events.isEmpty)
    }
  }

  @Test func anActivationThatLeftAMeasurementWithoutAMountLeavesThroughFirmware() {
    var world = RebootWorld()
    #expect(world.switchTrain(.rebootRequired(slot: .b)) == .restarting(.activation))
    #expect(world.platform.events == ["terminate", "restart"])
    // PCR 11 names an image that is not mounted: a refusal ends in a reset.
    world = RebootWorld()
    world.platform.restartAnswer = .refused
    #expect(world.switchTrain(.rebootRequired(slot: .b)) == .reset(.activation))
  }
}
