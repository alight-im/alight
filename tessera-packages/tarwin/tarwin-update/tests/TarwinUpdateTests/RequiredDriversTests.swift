import TarwinBoot
import TarwinDevice
import TarwinDeviceKit
import TarwinUpdate
import TarwinUpdateDrivers
import Testing

// §33.3 and DeviceKit §19.2: the update's Driver API window against
// DeviceKit's own and the kernel's, and a train verified against the
// required drivers the DeviceKit manager reports.

private typealias KitVersion = TarwinDeviceKit.DriverAPIVersion
private typealias UpdateVersion = TarwinUpdateVersion.DriverAPIVersion

extension InstallWorld {
  func install<D: RequiredDriverInventory>(_ fixture: TrainFixture, requiring drivers: D)
    -> TrainInstallResult
  {
    var snapshots = volumes
    return fixture.manifest.withUnsafeBytes { manifest in
      fixture.signature.withUnsafeBytes { signature in
        fixture.bootSet.withUnsafeBytes { archive in
          fixture.bootSetSignature.withUnsafeBytes { bootSetSignature in
            fixture.delta.withUnsafeBytes { delta in
              installTrain(
                manifest: manifest, signature: signature,
                bootSet: BootSetObjects(archive: archive, signature: bootSetSignature),
                delta: delta, running: fixture.running, authority: authority, drivers: drivers,
                snapshots: &snapshots, bootSets: &bootSets, slots: &slots, pending: .keep)
            }
          }
        }
      }
    }
  }
}

@Suite struct RequiredDriversTests {
  /// Every month from the first Driver API version on, for some years.
  private var months: [(year: UInt8, month: UInt8)] {
    var result: [(UInt8, UInt8)] = []
    for year in UInt8(26)...31 {
      for month in UInt8(1)...12 where year > 26 || month >= 11 { result.append((year, month)) }
    }
    return result
  }

  @Test func theUpdateTheManagerAndTheKernelAgreeOnEveryWindow() throws {
    for end in months {
      let train = try #require(TarwinTrainVersion(year: end.year, month: end.month, week: 1))
      let window = DriverAPIWindow(train: train)
      let kitEnd = try #require(train.driverAPI.deviceKit)
      var supported = 0
      for built in months {
        let version = try #require(UpdateVersion(year: built.year, month: built.month))
        let kit = try #require(version.deviceKit)
        #expect(UpdateVersion(kit) == version)
        let ours = window.supports(version)
        #expect(ours == (admitDriverAPI(kit, windowEnd: kitEnd) == .admit))
        #expect(
          ours
            == inDriverApiWindow(
              UInt32(end.year), UInt32(end.month), UInt32(built.year), UInt32(built.month)))
        if ours { supported += 1 }
      }
      #expect(supported == window.count)
    }
  }

  @Test func aTrainIsRefusedExactlyWhenTheManagerSaysADriverBlocksIt() throws {
    let trains = Array(trainSequence(60).suffix(3))
    var fixture = makeFixture(trains: trains)
    fixture.running.train = trains[1]
    let current = try #require(trains[2].driverAPI.deviceKit)
    let first = try #require(KitVersion(year: 26, month: 11))
    let second = try #require(KitVersion(year: 26, month: 12))
    let report = [
      RequiredDriverAPI(package: "com.maker.storage", driver: "nvme", version: current),
      RequiredDriverAPI(package: "com.maker.panel", driver: "panel", version: second),
      RequiredDriverAPI(package: "com.maker.touch", driver: "touch", version: first),
    ]

    let blocked = DeviceKitRequiredDrivers(report)
    let world = InstallWorld(fixture)
    guard case .refused(.driverBlocks(let named)) = world.install(fixture, requiring: blocked)
    else {
      Issue.record("a train whose window excludes required drivers was not refused for them")
      return
    }
    #expect(world.untouched)
    // The update names the first blocker; the report to the user names all.
    #expect(blocked.admission(of: trains[2]) == .blocked([report[1], report[2]]))
    #expect(blocked.driver(named) == report[1])

    // Without the stranded drivers the same train installs.
    let current2 = DeviceKitRequiredDrivers([report[0]])
    #expect(current2.admission(of: trains[2]) == .allow)
    #expect(world.install(fixture, requiring: current2) == .installed(slot: .b, path: .softReboot))
  }

  @Test func aRefusalMadeAgainstAnotherReportNamesNoDriverOfThisOne() throws {
    let first = try #require(KitVersion(year: 26, month: 11))
    let later = try #require(KitVersion(year: 27, month: 3))
    let report = DeviceKitRequiredDrivers([
      RequiredDriverAPI(package: "a", driver: "x", version: first)
    ])
    #expect(report.driver(RequiredDriver(identifier: 1, api: UpdateVersion(first))) == nil)
    #expect(report.driver(RequiredDriver(identifier: 0, api: UpdateVersion(later))) == nil)
    #expect(report.driver(report.requiredDriver(at: 0)) == report.drivers[0])
  }

  @Test func aSystemThatRequiresNoDriverIsNeverBlocked() throws {
    let none = DeviceKitRequiredDrivers([])
    for train in trainSequence(60) {
      #expect(none.admission(of: train) == .allow)
      #expect(driverBlocking(train: train, inventory: none) == nil)
    }
  }
}
