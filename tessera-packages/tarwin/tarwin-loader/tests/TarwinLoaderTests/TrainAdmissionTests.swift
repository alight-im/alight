import Foundation
import TarwinLoader
import XCTest

final class TrainAdmissionTests: XCTestCase {
  private func admitted(
    _ note: [UInt8], profile: UInt8 = 1,
    current: LoaderTrainVersion = LoaderTrainVersion(year: 26, month: 11, week: 1)!
  ) -> Bool {
    note.withUnsafeBytes { trainNoteIsAdmitted($0, profile: profile, current: current) }
  }

  func testNoteFourAdmissionUsesBuildExpiryAndProfileWindow() {
    let note: [UInt8] = [26, 11, 1, 26, 11, 1, 27, 4, 1]
    XCTAssertTrue(admitted(note))
    XCTAssertTrue(admitted(note, current: LoaderTrainVersion(year: 27, month: 4, week: 1)!))
    XCTAssertFalse(admitted(note, current: LoaderTrainVersion(year: 27, month: 4, week: 2)!))
    XCTAssertFalse(admitted(note, current: LoaderTrainVersion(year: 26, month: 10, week: 5)!))
    XCTAssertFalse(admitted(Array(note.dropLast())))
    XCTAssertFalse(admitted(note + [0]))
    XCTAssertFalse(admitted([26, 11, 5, 26, 11, 1, 27, 4, 1]))
    XCTAssertFalse(admitted([26, 11, 1, 26, 11, 1, 27, 4, 6]))
  }

  func testProfileWindowsUseTrainSuccessionNotFixedWeekCounts() {
    let appMaximum: [UInt8] = [26, 11, 1, 26, 11, 1, 27, 4, 5]
    XCTAssertTrue(admitted(appMaximum, profile: 0, current: LoaderTrainVersion(year: 27, month: 4, week: 5)!))
    XCTAssertFalse(admitted(appMaximum, profile: 0, current: LoaderTrainVersion(year: 27, month: 5, week: 1)!))
    XCTAssertFalse(admitted([26, 11, 1, 26, 11, 1, 27, 5, 1], profile: 0))

    let driverMaximum: [UInt8] = [26, 11, 1, 26, 11, 1, 27, 10, 4]
    XCTAssertTrue(admitted(driverMaximum, profile: 2, current: LoaderTrainVersion(year: 27, month: 10, week: 4)!))
    XCTAssertFalse(admitted([26, 11, 1, 26, 11, 1, 27, 10, 5], profile: 2))
    XCTAssertFalse(admitted(driverMaximum, profile: 3, current: LoaderTrainVersion(year: 27, month: 10, week: 4)!))
  }

  func testKernelTrainIsCurrentOnly() {
    let note: [UInt8] = [26, 11, 1, 26, 11, 1, 26, 11, 1]
    XCTAssertTrue(admitted(note, profile: 3))
    XCTAssertFalse(admitted(note, profile: 3, current: LoaderTrainVersion(year: 26, month: 11, week: 2)!))
    XCTAssertFalse(admitted([26, 11, 1, 26, 11, 1, 26, 11, 2], profile: 3))
    XCTAssertFalse(admitted(note, profile: 4))
    XCTAssertFalse(admitted([0, 11, 1, 26, 11, 1, 26, 11, 1], profile: 3))
    XCTAssertFalse(admitted([26, 10, 5, 26, 11, 1, 26, 11, 1], profile: 3))
  }
}
