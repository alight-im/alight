import TarwinPanic
import TarwinPanicRecovery
import Testing

// Tarwin §30.3: "erase the device after confirming the user's credential".

private func erase(
  _ session: inout RecoverySession, _ element: inout ModelEraseDevice, _ credential: String
) -> EraseResult {
  Array(credential.utf8).withUnsafeBytes {
    eraseDevice(session: &session, credential: $0, device: &element)
  }
}

@Suite struct EraseTests {
  @Test func theConfirmedCredentialErasesKeysThenEnrollmentThenData() {
    var session = recoverySession()
    var element = ModelEraseDevice()
    #expect(erase(&session, &element, "correct horse") == .erased)
    #expect(!element.keysPresent && element.enrolled == nil && !element.userDataPresent)
    #expect(element.performed == [.destroyKeys, .removeCredential, .discardUserData])
  }

  @Test func aWrongCredentialErasesNothing() {
    var session = recoverySession()
    var element = ModelEraseDevice()
    #expect(erase(&session, &element, "battery staple") == .notConfirmed(.rejected))
    #expect(element.keysPresent && element.enrolled != nil && element.userDataPresent)
    #expect(element.performed.isEmpty)
    // The session holds no confirmation to continue on either.
    #expect(continueErase(session: &session, device: &element) == .refused(.credentialNotConfirmed))
    #expect(element.performed.isEmpty)
  }

  @Test func theSecureElementsLockoutStopsGuessing() {
    var session = recoverySession()
    var element = ModelEraseDevice()
    var verdicts: [EraseResult] = []
    for _ in 0..<(element.attemptsLeft + 1) { verdicts.append(erase(&session, &element, "guess")) }
    #expect(verdicts.last == .notConfirmed(.lockedOut))
    // Locked out, even the right credential erases nothing.
    #expect(erase(&session, &element, "correct horse") == .notConfirmed(.lockedOut))
    #expect(element.keysPresent && element.userDataPresent)
  }

  @Test func aDeviceWithNoCredentialEnrolledHasNoneToConfirmAndIsErased() {
    var session = recoverySession()
    var element = ModelEraseDevice()
    element.enrolled = nil
    #expect(erase(&session, &element, "") == .erased)
    #expect(!element.keysPresent && !element.userDataPresent)
  }

  @Test func aFailedStepStopsTheEraseWhichThenContinuesFromIt() {
    var session = recoverySession()
    var element = ModelEraseDevice()
    element.failing = (.removeCredential, 2)
    #expect(erase(&session, &element, "correct horse") == .stopped(at: .removeCredential))
    #expect(!element.keysPresent && element.userDataPresent)
    // A second erase cannot be started over the first.
    #expect(erase(&session, &element, "correct horse") == .refused(.busy))
    #expect(continueErase(session: &session, device: &element) == .stopped(at: .removeCredential))
    #expect(continueErase(session: &session, device: &element) == .erased)
    #expect(element.performed == [.destroyKeys, .removeCredential, .discardUserData])
    #expect(!element.userDataPresent)
  }

  @Test func oneConfirmationErasesOnce() {
    var session = recoverySession()
    var element = ModelEraseDevice()
    #expect(erase(&session, &element, "correct horse") == .erased)
    element.performed = []
    #expect(continueErase(session: &session, device: &element) != .erased)
    #expect(element.performed.isEmpty)
  }
}
