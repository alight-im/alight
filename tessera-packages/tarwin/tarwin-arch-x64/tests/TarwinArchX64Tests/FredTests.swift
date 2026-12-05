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


@Test func fredConfigurationEncodesEntryRedzoneAndInterruptLevelExactly() {
  let entry = x64KernelHalfBase(la57: false) + 0x2000
  guard let config = X64FREDConfiguration(
    entryPoint: entry, redzone64ByteFrames: 1, interruptStackLevel: 2)
  else {
    Issue.record("configuration")
    return
  }
  #expect(config.userEntryPoint == entry)
  #expect(config.kernelEntryPoint == entry + 256)
  #expect(config.redzoneBytes == 64)
  #expect(config.interruptStackLevel == 2)
  #expect(config.rawValue & 0xfff == 0x440)
  #expect(X64FREDConfiguration(rawValue: config.rawValue) == config)
  #expect(X64FREDConfiguration(rawValue: config.rawValue | 1) != nil)
  #expect(X64FREDConfiguration(rawValue: config.rawValue | 2) != nil)
  #expect(X64FREDConfiguration(rawValue: config.rawValue | 8) != nil)
  #expect(X64FREDConfiguration(rawValue: config.rawValue | 4) == nil)
  #expect(X64FREDConfiguration(rawValue: config.rawValue | 0x10) == nil)
  #expect(X64FREDConfiguration(rawValue: config.rawValue | 0x20) == nil)
  #expect(X64FREDConfiguration(rawValue: config.rawValue | (UInt64(1) << 11)) == nil)
  guard let live = X64FREDConfiguration(rawValue: config.rawValue | 2 | 8) else {
    Issue.record("live configuration")
    return
  }
  #expect(live.currentStackLevel == 2 && live.decrementsShadowStack)
  #expect(X64FREDConfiguration(entryPoint: entry, redzone64ByteFrames: 8, interruptStackLevel: 0) == nil)
  #expect(X64FREDConfiguration(entryPoint: entry, redzone64ByteFrames: 0, interruptStackLevel: 4) == nil)
  #expect(X64FREDConfiguration(entryPoint: entry + 1, redzone64ByteFrames: 0, interruptStackLevel: 0) == nil)
  #expect(X64FREDConfiguration(entryPoint: 0x1000, redzone64ByteFrames: 0, interruptStackLevel: 0) == nil)

  let sv57Only = UInt64(0xff00_0000_0000_2000)
  #expect(
    X64FREDConfiguration(
      entryPoint: sv57Only, redzone64ByteFrames: 0, interruptStackLevel: 0, la57: true) != nil)
  #expect(
    X64FREDConfiguration(
      entryPoint: sv57Only, redzone64ByteFrames: 0, interruptStackLevel: 0, la57: false) == nil)
}

@Test func fredExceptionStackLevelsReplaceOnlyTheirVectorField() {
  var levels = X64FREDExceptionStackLevels()
  #expect(levels.level(vector: 0) == 0)
  #expect(levels.level(vector: 31) == 0)
  #expect(levels.level(vector: 32) == nil)
  guard let debug = levels.setting(vector: 1, level: 1),
    let nmi = debug.setting(vector: 2, level: 2),
    let df = nmi.setting(vector: 8, level: 3)
  else {
    Issue.record("stack levels")
    return
  }
  levels = df
  #expect(levels.level(vector: 1) == 1)
  #expect(levels.level(vector: 2) == 2)
  #expect(levels.level(vector: 8) == 3)
  #expect(levels.rawValue == (UInt64(1) << 2) | (UInt64(2) << 4) | (UInt64(3) << 16))
  #expect(levels.setting(vector: 1, level: 4) == nil)
  #expect(levels.setting(vector: 32, level: 1) == nil)
  guard let cleared = levels.setting(vector: 1, level: 0) else {
    Issue.record("clear level")
    return
  }
  #expect(cleared.level(vector: 1) == 0)
  #expect(cleared.level(vector: 2) == 2)
}
