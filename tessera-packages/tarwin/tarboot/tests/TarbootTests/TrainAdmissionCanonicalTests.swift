import TarwinSecurity
import Testing

@testable import Tarboot

@Test func bootImageTrainEvidenceIsTheSecurityTrainEvidenceType() throws {
  let train = try #require(LoaderTrainVersion(year: 26, month: 11, week: 1))
  let revocation = RevocationList(train: train, buildIdentifiers: [], serials: [])
  #expect(revocation?.train == train)

  var note: [UInt8] = [26, 11, 1, 26, 11, 1, 26, 11, 1]
  let admitted = note.withUnsafeBytes {
    trainNoteAdmission($0, profile: 3, current: train)
  }
  #expect(admitted == .admitted)

  note[8] = 2
  let wrongExpiryWeek = note.withUnsafeBytes {
    trainNoteAdmission($0, profile: 3, current: train)
  }
  #expect(wrongExpiryWeek == .invalid)
}

private func trainAdmissionNote(
  build: LoaderTrainVersion, tir: LoaderTrainVersion, expiry: LoaderTrainVersion
) -> [UInt8] {
  [
    build.year, build.month, build.week,
    tir.year, tir.month, tir.week,
    expiry.year, expiry.month, expiry.week,
  ]
}

@Test func trainExpiryWindowsCrossThursdayMonthBoundariesCanonically() throws {
  let start = try #require(LoaderTrainVersion(year: 26, month: 12, week: 5))
  let systemBoundary = try #require(LoaderTrainVersion(year: 27, month: 6, week: 4))
  let afterSystemBoundary = try #require(LoaderTrainVersion(year: 27, month: 7, week: 1))
  let driverBoundary = try #require(LoaderTrainVersion(year: 27, month: 12, week: 4))
  let afterDriverBoundary = try #require(LoaderTrainVersion(year: 27, month: 12, week: 5))

  func admission(profile: UInt8, expiry: LoaderTrainVersion) -> LoaderTrainAdmissionResult {
    trainAdmissionNote(build: start, tir: start, expiry: expiry).withUnsafeBytes {
      trainNoteAdmission($0, profile: profile, current: start)
    }
  }

  // The 26-train system window is 25 advances after the TIR. December 2026
  // has five Thursday weeks, so the count must cross month boundaries through
  // the canonical calendar rather than assuming four weeks per month.
  #expect(admission(profile: 1, expiry: systemBoundary) == .admitted)
  #expect(admission(profile: 1, expiry: afterSystemBoundary) == .invalid)
  // The 52-train driver window is 51 advances. Its exact end is one Thursday
  // before the fifth Thursday of December 2027.
  #expect(admission(profile: 2, expiry: driverBoundary) == .admitted)
  #expect(admission(profile: 2, expiry: afterDriverBoundary) == .invalid)
}
