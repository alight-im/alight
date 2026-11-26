import TarwinArchX64
import Testing

@Test func fredEventInformationRoundTripsAndRejectsNonArchitecturalWords() {
  guard let pageFault = X64FREDEventInfo(
    selector: 0x1b, stiState: true, softwareEvent: false,
    vector: X64ExceptionVector.pageFault.rawValue, type: .hardwareException,
    inEnclave: false, longMode: true, nested: false, instructionLength: 0)
  else {
    Issue.record("hardware exception event information")
    return
  }
  #expect(pageFault.selector == 0x1b)
  #expect(pageFault.stiState)
  #expect(!pageFault.softwareEvent)
  #expect(pageFault.vector == X64ExceptionVector.pageFault.rawValue)
  #expect(pageFault.type == .hardwareException)
  #expect(pageFault.longMode)
  #expect(X64FREDEventInfo(rawValue: pageFault.rawValue) == pageFault)

  guard let systemCall = X64FREDEventInfo(
    selector: 0x1b, stiState: false, softwareEvent: true,
    vector: 0x80, type: .other, inEnclave: false, longMode: true, nested: false,
    instructionLength: 2)
  else {
    Issue.record("software event information")
    return
  }
  #expect(systemCall.instructionLength == 2)
  #expect(systemCall.softwareEvent)
  #expect(X64FREDEventInfo(rawValue: systemCall.rawValue) == systemCall)

  #expect(X64FREDEventInfo(rawValue: pageFault.rawValue | (UInt64(1) << 19)) == nil)
  #expect(X64FREDEventInfo(rawValue: pageFault.rawValue | (UInt64(1) << 40)) == nil)
  #expect(X64FREDEventInfo(rawValue: pageFault.rawValue | (UInt64(1) << 52)) == nil)
  #expect(X64FREDEventInfo(rawValue: pageFault.rawValue | (UInt64(1) << 59)) == nil)

  // Bit eighteen is the NMI duplication of the event type. Neither setting it
  // on a hardware exception nor omitting it on an NMI is a valid FRED word.
  #expect(X64FREDEventInfo(rawValue: pageFault.rawValue | (UInt64(1) << 18)) == nil)
  let inconsistentNMI = (pageFault.rawValue & ~(UInt64(0xf) << 48))
    | (UInt64(X64FREDEventType.nonMaskableInterrupt.rawValue) << 48)
  #expect(X64FREDEventInfo(rawValue: inconsistentNMI) == nil)

  // An instruction length exists only for software events; a nested event is
  // never a nested double fault.
  let externalWithLength = (pageFault.rawValue & ~(UInt64(0xf) << 48))
    | (UInt64(1) << 60)
  #expect(X64FREDEventInfo(rawValue: externalWithLength) == nil)
  #expect(
    X64FREDEventInfo(
      selector: 0x10, stiState: false, softwareEvent: false,
      vector: X64ExceptionVector.doubleFault.rawValue, type: .hardwareException,
      inEnclave: false, longMode: true, nested: true, instructionLength: 0) == nil)
  #expect(
    X64FREDEventInfo(
      selector: 0x10, stiState: false, softwareEvent: false,
      vector: X64ExceptionVector.pageFault.rawValue, type: .hardwareException,
      inEnclave: false, longMode: true, nested: true, instructionLength: 0) != nil)
}

@Test func fredFrameRoundTripsEveryArchitecturalWord() {
  guard let cs = X64FREDCS(selector: 0x23, stackLevel: 2, waitingForEvent: true)
  else {
    Issue.record("CS word")
    return
  }
  #expect(cs.selector == 0x23)
  #expect(cs.stackLevel == 2)
  #expect(cs.waitingForEvent)
  #expect(X64FREDCS(rawValue: cs.rawValue) == cs)
  #expect(X64FREDCS(rawValue: cs.rawValue | (UInt64(1) << 19)) == nil)
  #expect(X64FREDCS(selector: 0x23, stackLevel: 4, waitingForEvent: false) == nil)

  guard let event = X64FREDEventInfo(
    selector: 0x2b, stiState: false, softwareEvent: true,
    vector: 0x80, type: .other, inEnclave: false, longMode: true, nested: false,
    instructionLength: 2)
  else {
    Issue.record("event information")
    return
  }
  let frame = X64FREDFrame(
    errorCode: 0, rip: 0x0000_7f00_0000_1000, cs: cs, rflags: 0x202,
    rsp: 0x0000_7f00_0000_2000, eventInfo: event, eventData: 0)
  var reconstructed = [UInt64]()
  for index in 0..<8 {
    guard let word = frame.word(index) else {
      Issue.record("missing frame word")
      return
    }
    reconstructed.append(word)
  }
  let copy = X64FREDFrame(
    errorCode: reconstructed[0], rip: reconstructed[1], csRaw: reconstructed[2],
    rflags: reconstructed[3], rsp: reconstructed[4], eventInfoRaw: reconstructed[5],
    eventData: reconstructed[6], reserved: reconstructed[7])
  #expect(copy == frame)
  #expect(frame.word(8) == nil)
  #expect(
    X64FREDFrame(
      errorCode: reconstructed[0], rip: reconstructed[1], csRaw: reconstructed[2],
      rflags: reconstructed[3], rsp: reconstructed[4], eventInfoRaw: reconstructed[5],
      eventData: reconstructed[6], reserved: 1) == nil)
}

@Test func fredControlAndRegisterNumbersAreArchitecturalFacts() {
  #expect(X64FREDControl.cr4Bit & (UInt64(1) << 32) != 0)
  #expect(X64FREDControl.cr4Bit & ~(UInt64(1) << 32) == 0)
  #expect(X64FREDMSR.rsp0 + 1 == X64FREDMSR.rsp1)
  #expect(X64FREDMSR.rsp1 + 1 == X64FREDMSR.rsp2)
  #expect(X64FREDMSR.rsp2 + 1 == X64FREDMSR.rsp3)
  #expect(X64FREDMSR.ssp1 + 1 == X64FREDMSR.ssp2)
  #expect(X64FREDMSR.ssp2 + 1 == X64FREDMSR.ssp3)
  #expect(X64FREDMSR.config > X64FREDMSR.stackLevels)
}
