import AudioDevice
import TarwinDeviceKit
import UsbAudio
import UsbAudioSimulation
import UsbDeviceRing
import XCTest

final class DriverTests: XCTestCase {
  private func options(_ change: (inout SimulatedHeadset.Options) -> Void) -> SimulatedHeadset.Options {
    var options = SimulatedHeadset.Options()
    change(&options)
    return options
  }

  /// Plays `bytes` to the end and returns what the headset heard, less
  /// the silence around it.
  private func play(_ rig: Rig, _ bytes: [UInt8], rate: UInt32, period: UInt32 = 480) throws {
    let client = rig.playback
    XCTAssertEqual(
      try rig.ask(client) { .configure(stereo16(rate), periodFrames: period, tag: $0) }?.status,
      .done)
    var offset = client.write(bytes, from: 0)
    XCTAssertEqual(try rig.ask(client) { .start(tag: $0) }?.status, .done)
    rig.eachTurn = { offset += client.write(bytes, from: offset) }
    let frames = bytes.count / 4
    try rig.run(turns: 40_000) { (client.buffer.position()?.frames ?? 0) >= UInt64(frames) + 64 }
    rig.eachTurn = nil
  }

  private func heard(_ rig: Rig) -> [UInt8] {
    // The pattern has no zero byte: silence is all there is besides.
    rig.headset.played.filter { $0 != 0 }
  }

  func testBringUpDescribesBothEndpoints() throws {
    for two in [false, true] {
      let rig = try Rig(options { $0.revisionTwo = two })
      let endpoints = try rig.start()
      XCTAssertEqual(rig.driver.state, .running)
      XCTAssertEqual(rig.events, [.ready(endpoints)])
      XCTAssertEqual(endpoints.map(\.direction), [.playback, .capture])
      XCTAssertEqual(endpoints.map(\.kind), [.headphones, .microphone])
      // Both playback settings, each at both of the device's rates.
      XCTAssertEqual(endpoints[0].formats.map(\.sample), [.signed16, .signed24])
      XCTAssertEqual(endpoints[0].formats[0].channels, 2)
      XCTAssertEqual(endpoints[0].formats[0].layout, .stereo)
      for rate in rig.headset.options.rates {
        XCTAssertTrue(endpoints[0].formats[0].rates.contains { $0.contains(rate) })
        XCTAssertTrue(endpoints[1].formats[0].rates.contains { $0.contains(rate) })
      }
      XCTAssertEqual(endpoints[1].formats.map(\.channels), [1])
      XCTAssertEqual(
        endpoints[0].volume,
        AudioVolumeRange(
          minimum: rig.headset.options.volumeMinimum, maximum: rig.headset.options.volumeMaximum,
          step: rig.headset.options.volumeStep))
      XCTAssertTrue(endpoints[0].hasMute)
      XCTAssertEqual(endpoints[0].reportsConnection, two)
      XCTAssertEqual(rig.driver.endpointState(0)?.volume, rig.headset.options.volumeMaximum)
      XCTAssertEqual(rig.driver.endpointState(0)?.stream, .closed)
      rig.assertClean()
    }
  }

  func testAHeadsetWithoutControlsHasNone() throws {
    let rig = try Rig(options { $0.controls = false; $0.status = false })
    let endpoints = try rig.start()
    XCTAssertNil(endpoints[0].volume)
    XCTAssertFalse(endpoints[0].hasMute)
    XCTAssertEqual(try rig.ask(rig.playback) { .setVolume(-256, tag: $0) }?.status, .unsupported)
    XCTAssertEqual(try rig.ask(rig.playback) { .setMute(true, tag: $0) }?.status, .unsupported)
    rig.assertClean()
  }

  /// A device that gives half a range has no volume the driver can set;
  /// its mute still works.
  func testAVolumeWithoutItsWholeRangeIsNotOffered() throws {
    let rig = try Rig(options { $0.hidesVolumeMaximum = true })
    let endpoints = try rig.start()
    XCTAssertEqual(rig.driver.state, .running)
    XCTAssertNil(endpoints[0].volume)
    XCTAssertNil(rig.driver.endpointState(0)?.volume)
    XCTAssertEqual(try rig.ask(rig.playback) { .setVolume(-256, tag: $0) }?.status, .unsupported)
    XCTAssertTrue(endpoints[0].hasMute)
    XCTAssertEqual(try rig.ask(rig.playback) { .setMute(true, tag: $0) }?.status, .done)
    XCTAssertEqual(rig.headset.volumes[2 << 8] ?? rig.headset.options.volumeMaximum, rig.headset.options.volumeMaximum)
    rig.assertClean()
  }

  /// Every frame the client writes reaches the device once, in order,
  /// in both revisions and at a rate that does not divide into packets.
  func testPlaybackDeliversEveryFrameInOrder() throws {
    for (two, rate) in [(false, UInt32(48000)), (false, 44100), (true, 44100), (true, 48000)] {
      let rig = try Rig(options { $0.revisionTwo = two })
      try rig.start()
      let bytes = pattern(4 * 9000, seed: Int(rate))
      try play(rig, bytes, rate: rate)
      XCTAssertEqual(heard(rig), bytes, "\(two) \(rate)")
      XCTAssertEqual(rig.headset.rate, rate)
      // What the device took in a second is the rate: packets alternate
      // around the fraction, never more than a frame off.
      let packets = rig.headset.packetFrames
      let second = 1_000_000 / rig.headset.servicePeriod
      if packets.count >= second {
        XCTAssertEqual(packets.prefix(second).reduce(0, +), Int(rate) * second * rig.headset.servicePeriod / 1_000_000)
      }
      XCTAssertEqual(try rig.ask(rig.playback) { .stop(tag: $0) }?.status, .done)
      XCTAssertEqual(rig.headset.alternates[1] ?? 0, 0)
      rig.assertClean()
    }
  }

  func testThe24BitSettingCarriesThreeByteSamples() throws {
    let rig = try Rig()
    try rig.start()
    let client = rig.playback
    let format = AudioStreamFormat(sample: .signed24, channels: 2, rate: 48000)
    XCTAssertEqual(
      try rig.ask(client) { .configure(format, periodFrames: 480, tag: $0) }?.status, .done)
    let bytes = pattern(6 * 2000, seed: 3)
    var offset = client.write(bytes, from: 0)
    XCTAssertEqual(try rig.ask(client) { .start(tag: $0) }?.status, .done)
    XCTAssertEqual(rig.headset.alternates[1], 2)
    rig.eachTurn = { offset += client.write(bytes, from: offset) }
    try rig.run(turns: 8000) { (client.buffer.position()?.frames ?? 0) >= 2064 }
    XCTAssertEqual(heard(rig), bytes)
    rig.assertClean()
  }

  /// PCM8 and one-byte signed PCM are whole frames of two bytes on this
  /// stereo setting: every byte reaches the device once, in order.
  func testEightBitSettingsCarryOneByteSamples() throws {
    for (two, signed, sample) in [
      (false, false, AudioSampleFormat.unsigned8), (true, false, .unsigned8),
      (false, true, .signed8), (true, true, .signed8),
    ] {
      let rig = try Rig(
        options {
          $0.revisionTwo = two
          $0.wideSetting = false
          $0.eightBitSetting = true
          $0.signedEightBit = signed
        })
      try rig.start()
      let client = rig.playback
      let format = AudioStreamFormat(sample: sample, channels: 2, rate: 48000)
      XCTAssertEqual(
        try rig.ask(client) { .configure(format, periodFrames: 480, tag: $0) }?.status, .done)
      let bytes = pattern(2 * 2000, seed: 7)
      var offset = client.write(bytes, from: 0)
      XCTAssertEqual(try rig.ask(client) { .start(tag: $0) }?.status, .done)
      XCTAssertEqual(rig.headset.alternates[1], 3)
      rig.eachTurn = { offset += client.write(bytes, from: offset) }
      try rig.run(turns: 8000) { (client.buffer.position()?.frames ?? 0) >= 2064 }
      XCTAssertEqual(heard(rig), bytes, "\(two) \(signed)")
      rig.assertClean()
    }
  }

  /// A device on its own clock says how fast it plays, and the host
  /// sends at that rate: the headset finds any drift.
  func testAsynchronousPlaybackFollowsTheDevicesClock() throws {
    for (two, interval, offset) in [(false, UInt8(4), 900), (true, 4, -900), (true, 1, 900)] {
      let rig = try Rig(
        options {
          $0.revisionTwo = two
          $0.asynchronous = true
          $0.clockOffset = offset
          $0.interval = interval
        })
      try rig.start()
      XCTAssertNotNil(rig.function.streams[0].settings[0].feedback)
      let bytes = pattern(4 * 48000 * 2, seed: 5)
      try play(rig, bytes, rate: 48000)
      XCTAssertEqual(heard(rig), bytes)
      // Two seconds and more at 900 parts in a million: the device took
      // its own rate's worth, not the nominal one's.
      let intervals = rig.headset.packetFrames.count
      let nominal = intervals * 48000 * rig.headset.servicePeriod / 1_000_000
      let expected = nominal + nominal * offset / 1_000_000
      XCTAssertLessThanOrEqual(abs(rig.headset.playedFrames - expected), 8, "\(two) \(interval)")
      XCTAssertGreaterThan(abs(rig.headset.playedFrames - nominal), 40)
      rig.assertClean()
    }
  }

  /// A device that carries its pacing as input data on the playback
  /// setting (implicit feedback) is followed exactly: each input packet's
  /// frame count becomes an output packet's frame count.
  func testImplicitFeedbackPlaybackFollowsTheDevicesClock() throws {
    for (two, interval, offset) in [(false, UInt8(4), 900), (true, 4, -900), (true, 1, 900)] {
      let rig = try Rig(
        options {
          $0.revisionTwo = two
          $0.implicitFeedback = true
          $0.clockOffset = offset
          $0.interval = interval
        })
      try rig.start()
      let setting = rig.function.streams[0].settings[0]
      XCTAssertNil(setting.feedback)
      XCTAssertEqual(setting.implicitFeedback?.address, 0x84)
      let bytes = pattern(4 * 48000 * 2, seed: 11)
      try play(rig, bytes, rate: 48000)
      XCTAssertEqual(heard(rig), bytes)
      let intervals = rig.headset.packetFrames.count
      let nominal = intervals * 48000 * rig.headset.servicePeriod / 1_000_000
      let expected = nominal + nominal * offset / 1_000_000
      XCTAssertLessThanOrEqual(abs(rig.headset.playedFrames - expected), 8, "\(two) \(interval)")
      XCTAssertGreaterThan(abs(rig.headset.playedFrames - nominal), 40)
      rig.assertClean()
    }
  }

  /// A client that writes nothing is played silence, counted, and what it
  /// writes later is played whole.
  func testUnderrunPlaysSilenceAndCountsIt() throws {
    let rig = try Rig()
    try rig.start()
    let client = rig.playback
    XCTAssertEqual(
      try rig.ask(client) { .configure(stereo16(48000), periodFrames: 480, tag: $0) }?.status,
      .done)
    XCTAssertEqual(try rig.ask(client) { .start(tag: $0) }?.status, .done)
    try rig.run(turns: 400) { false }
    let before = try XCTUnwrap(client.buffer.position())
    XCTAssertGreaterThan(before.silentFrames, 0)
    XCTAssertEqual(before.taken, 0)
    XCTAssertGreaterThan(before.frames, 0)
    let bytes = pattern(4 * 3000, seed: 9)
    var offset = 0
    rig.eachTurn = { offset += client.write(bytes, from: offset) }
    try rig.run(turns: 8000) { (client.buffer.position()?.taken ?? 0) >= 3000 }
    rig.eachTurn = nil
    try rig.run(turns: 100) { false }
    XCTAssertEqual(heard(rig), bytes)
    let after = try XCTUnwrap(client.buffer.position())
    // Everything sent is either the client's or silence.
    XCTAssertEqual(
      UInt64(rig.headset.playedFrames),
      after.frames)
    XCTAssertLessThanOrEqual(after.frames, after.taken + UInt64(after.silentFrames))
    XCTAssertEqual(rig.driver.endpointState(0)?.counters.silentFrames, UInt64(after.silentFrames))
    rig.assertClean()
  }

  /// A client that lies about what it wrote gets no more than the ring.
  func testAHostileWrittenCountIsBounded() throws {
    let rig = try Rig(sampleBytes: 4 * 2048)
    try rig.start()
    let client = rig.playback
    XCTAssertEqual(
      try rig.ask(client) { .configure(stereo16(48000), periodFrames: 480, tag: $0) }?.status,
      .done)
    XCTAssertEqual(try rig.ask(client) { .start(tag: $0) }?.status, .done)
    for claim in [UInt64.max, 1 << 40, 0, UInt64(1) << 63, 7] {
      client.buffer.commit(written: claim)
      try rig.run(turns: 200) { false }
    }
    XCTAssertEqual(rig.driver.state, .running)
    XCTAssertEqual(rig.driver.endpointState(0)?.stream, .running)
    rig.assertClean()
  }

  func testCaptureDeliversEveryFrameInOrder() throws {
    for (two, rate) in [(false, UInt32(44100)), (true, 48000)] {
      let rig = try Rig(options { $0.revisionTwo = two })
      try rig.start()
      let client = rig.capture
      XCTAssertEqual(
        try rig.ask(client) { .configure(mono16(rate), periodFrames: 441, tag: $0) }?.status, .done)
      XCTAssertEqual(try rig.ask(client) { .start(tag: $0) }?.status, .done)
      var read: UInt64 = 0
      var samples: [UInt16] = []
      rig.eachTurn = {
        guard let position = client.buffer.position(), position.frames > read else { return }
        let bytes = client.buffer.read(first: read, frames: Int(position.frames - read))
        for index in stride(from: 0, to: bytes.count, by: 2) {
          samples.append(UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8)
        }
        read = position.frames
      }
      try rig.run(turns: 8000) { samples.count >= 20000 }
      XCTAssertGreaterThanOrEqual(samples.count, 20000)
      // The microphone counts its samples.
      for (index, sample) in samples.enumerated() where sample != UInt16(truncatingIfNeeded: index) {
        return XCTFail("frame \(index) is \(sample)")
      }
      XCTAssertEqual(rig.driver.endpointState(1)?.counters.frames, read)
      XCTAssertGreaterThanOrEqual(rig.periods[1] ?? 0, 20000 / 441 - 1)
      XCTAssertEqual(try rig.ask(client) { .close(tag: $0) }?.status, .done)
      XCTAssertEqual(rig.driver.endpointState(1)?.stream, .closed)
      XCTAssertEqual(client.buffer.state, .closed)
      rig.assertClean()
    }
  }

  /// The position is stamped with the bus's time carried to the monotonic
  /// clock, and comes at least once a period.
  func testPositionTimestampsFollowTheBusClock() throws {
    let rig = try Rig(options { $0.revisionTwo = true })
    try rig.start()
    let client = rig.capture
    XCTAssertEqual(
      try rig.ask(client) { .configure(mono16(48000), periodFrames: 96, tag: $0) }?.status, .done)
    XCTAssertEqual(try rig.ask(client) { .start(tag: $0) }?.status, .done)
    var seen: [AudioBufferPosition] = []
    rig.eachTurn = {
      if let position = client.buffer.position(), position.frames != seen.last?.frames {
        seen.append(position)
      }
    }
    try rig.run(turns: 4000) { false }
    XCTAssertGreaterThan(seen.count, 100)
    for (earlier, later) in zip(seen, seen.dropFirst()) where earlier.frames > 0 {
      // No report skips more than a period.
      XCTAssertLessThanOrEqual(later.frames - earlier.frames, 96)
      // Frames and time advance together at the stream's rate, to within
      // a service interval.
      let elapsed = Int64(later.timestamp) - Int64(earlier.timestamp)
      let expected = Int64(later.frames - earlier.frames) * 1_000_000_000 / 48000
      XCTAssertLessThanOrEqual(abs(elapsed - expected), 1_100_000)
    }
    // The stamps are on the monotonic clock, not the bus's.
    let last = try XCTUnwrap(seen.last)
    XCTAssertLessThanOrEqual(last.timestamp, rig.now)
    XCTAssertGreaterThan(last.timestamp, rig.now - 20_000_000)
    rig.assertClean()
  }

  func testVolumeAndMuteReachTheFeatureUnit() throws {
    for (two, perChannel) in [(false, false), (false, true), (true, false), (true, true)] {
      let rig = try Rig(options { $0.revisionTwo = two; $0.perChannelControls = perChannel })
      try rig.start()
      let reply = try rig.ask(rig.playback) { .setVolume(-0x1200, tag: $0) }
      XCTAssertEqual(reply?.status, .done)
      XCTAssertEqual(reply?.value, -0x1200)
      let channels: [UInt16] = perChannel ? [1, 2] : [0]
      for channel in channels { XCTAssertEqual(rig.headset.volumes[2 << 8 | channel], -0x1200) }
      // Past the range's end is its end.
      XCTAssertEqual(
        try rig.ask(rig.playback) { .setVolume(-0x7000, tag: $0) }?.value,
        rig.headset.options.volumeMinimum)
      XCTAssertEqual(try rig.ask(rig.playback) { .setMute(true, tag: $0) }?.status, .done)
      for channel in channels { XCTAssertEqual(rig.headset.mutes[2 << 8 | channel], true) }
      XCTAssertEqual(rig.driver.endpointState(0)?.muted, true)
      XCTAssertEqual(rig.driver.endpointState(0)?.volume, rig.headset.options.volumeMinimum)
      // The microphone's unit is another one.
      XCTAssertEqual(try rig.ask(rig.capture) { .setVolume(-0x300, tag: $0) }?.status, .done)
      XCTAssertEqual(rig.headset.volumes[5 << 8 | (perChannel ? 1 : 0)], -0x300)
      XCTAssertEqual(rig.headset.volumes[2 << 8 | channels[0]], rig.headset.options.volumeMinimum)
      rig.assertClean()
    }
  }

  /// A mixer's matrix controls are read, ranged and written at the
  /// addresses of the revision, while mute still reaches the feature unit.
  func testMixerVolumeAndFeatureMuteReachTheirUnits() throws {
    for two in [false, true] {
      let rig = try Rig(options { $0.revisionTwo = two; $0.mixer = true })
      let endpoints = try rig.start()
      XCTAssertEqual(endpoints[0].volume?.minimum, rig.headset.options.volumeMinimum, "\(two)")
      XCTAssertTrue(endpoints[0].hasMute, "\(two)")
      XCTAssertEqual(rig.driver.endpointState(0)?.volume, rig.headset.options.volumeMaximum, "\(two)")
      let reply = try rig.ask(rig.playback) { .setVolume(-0x1200, tag: $0) }
      XCTAssertEqual(reply?.status, .done, "\(two)")
      let low = UInt16(11) << 8
      if two {
        XCTAssertEqual(rig.headset.volumes[low | 0], -0x1200)
        XCTAssertEqual(rig.headset.volumes[low | 1], -0x1200)
      } else {
        XCTAssertEqual(rig.headset.volumes[low | 1], -0x1200)
        XCTAssertEqual(rig.headset.volumes[low | 2], -0x1200)
      }
      XCTAssertEqual(rig.headset.volumes[UInt16(2) << 8], rig.headset.options.volumeMaximum)
      XCTAssertEqual(try rig.ask(rig.playback) { .setMute(true, tag: $0) }?.status, .done)
      XCTAssertEqual(rig.headset.mutes[UInt16(2) << 8], true)
      rig.assertClean()
    }
  }

  /// The headset's own wheel and jack are told to the client.
  func testHardwareChangesAreReported() throws {
    for two in [false, true] {
      let rig = try Rig(options { $0.revisionTwo = two })
      try rig.start()
      rig.headset.turnVolume(to: -0x0800)
      try rig.run { !rig.playback.events.isEmpty }
      XCTAssertEqual(rig.playback.events, [.controls(volume: -0x0800, muted: false)])
      XCTAssertEqual(rig.driver.endpointState(0)?.volume, -0x0800)
      XCTAssertEqual(rig.capture.events, [])
      if two {
        rig.headset.plug(false)
        try rig.run { rig.playback.events.count >= 2 }
        XCTAssertEqual(rig.playback.events.last, .connection(false))
        XCTAssertEqual(rig.driver.endpointState(0)?.connected, false)
        rig.headset.plug(true)
        try rig.run { rig.playback.events.count >= 3 }
        XCTAssertEqual(rig.playback.events.last, .connection(true))
      }
      rig.assertClean()
    }
  }

  func testRequestsOutOfPlaceAreRefused() throws {
    let rig = try Rig(options { $0.revisionTwo = true })
    try rig.start()
    let client = rig.playback
    XCTAssertEqual(try rig.ask(client) { .start(tag: $0) }?.status, .invalid)
    XCTAssertEqual(try rig.ask(client) { .stop(tag: $0) }?.status, .invalid)
    // A rate, a shape and a period the endpoint cannot have.
    XCTAssertEqual(
      try rig.ask(client) { .configure(stereo16(96000), periodFrames: 480, tag: $0) }?.status,
      .unsupported)
    XCTAssertEqual(
      try rig.ask(client) { .configure(mono16(48000), periodFrames: 480, tag: $0) }?.status,
      .unsupported)
    XCTAssertEqual(
      try rig.ask(client) { .configure(stereo16(48000), periodFrames: 0, tag: $0) }?.status,
      .invalid)
    XCTAssertEqual(
      try rig.ask(client) { .configure(stereo16(48000), periodFrames: 1 << 20, tag: $0) }?.status,
      .invalid)
    XCTAssertEqual(rig.driver.endpointState(0)?.stream, .closed)
    XCTAssertEqual(
      try rig.ask(client) { .configure(stereo16(48000), periodFrames: 480, tag: $0) }?.status,
      .done)
    // Both streams share the clock: the other cannot take another rate,
    // and can take the same.
    XCTAssertEqual(
      try rig.ask(rig.capture) { .configure(mono16(44100), periodFrames: 441, tag: $0) }?.status,
      .busy)
    XCTAssertEqual(
      try rig.ask(rig.capture) { .configure(mono16(48000), periodFrames: 480, tag: $0) }?.status,
      .done)
    XCTAssertEqual(try rig.ask(client) { .start(tag: $0) }?.status, .done)
    XCTAssertEqual(
      try rig.ask(client) { .configure(stereo16(48000), periodFrames: 480, tag: $0) }?.status,
      .invalid)
    XCTAssertEqual(try rig.ask(client) { .start(tag: $0) }?.status, .invalid)
    // A record that is no request is counted and answered by nothing.
    var record = AudioRequest.start(tag: 1).record()
    record.words[9] = 5
    _ = client.toDriver.push(record)
    try rig.run { rig.driver.endpointState(0)?.counters.recordsRefused == 1 }
    XCTAssertEqual(rig.driver.endpointState(0)?.counters.recordsRefused, 1)
    XCTAssertEqual(rig.driver.endpointState(0)?.stream, .running)
    rig.assertClean()
  }

  func testAClockThatCannotBeSetOffersItsOneRate() throws {
    let rig = try Rig(options { $0.revisionTwo = true; $0.clockSettable = false })
    let endpoints = try rig.start()
    let rate = rig.headset.rate
    XCTAssertEqual(endpoints[0].formats[0].rates, [AudioRateRange(rate, rate)])
    XCTAssertEqual(
      try rig.ask(rig.playback) { .configure(stereo16(rate), periodFrames: 480, tag: $0) }?.status,
      .done)
    XCTAssertEqual(try rig.ask(rig.playback) { .start(tag: $0) }?.status, .done)
    rig.assertClean()
  }

  /// Service intervals the controller misses are counted, and the stream
  /// goes on with the frames after them.
  func testMissedServiceIntervalsAreCountedAndTheStreamGoesOn() throws {
    let rig = try Rig()
    try rig.start()
    let client = rig.capture
    XCTAssertEqual(
      try rig.ask(client) { .configure(mono16(48000), periodFrames: 480, tag: $0) }?.status, .done)
    XCTAssertEqual(try rig.ask(client) { .start(tag: $0) }?.status, .done)
    try rig.run(turns: 200) { false }
    let endpoint = rig.function.streams[1].settings[0].endpoint
    let dci = Int(endpoint.number) * 2 + 1
    rig.model.missedServices[Int(rig.info.slot) << 8 | dci] = 5
    let before = rig.driver.endpointState(1)!.counters
    try rig.run(turns: 800) { false }
    let after = rig.driver.endpointState(1)!.counters
    XCTAssertEqual(after.packetErrors - before.packetErrors, 5)
    XCTAssertGreaterThan(after.frames, before.frames + 48 * 50)
    XCTAssertEqual(rig.driver.endpointState(1)?.stream, .running)
    XCTAssertEqual(client.events, [])
  }

  func testSuspendTakesTransfersOffAndResumePutsThemBack() throws {
    let rig = try Rig(options { $0.revisionTwo = true })
    try rig.start()
    let client = rig.capture
    XCTAssertEqual(
      try rig.ask(client) { .configure(mono16(48000), periodFrames: 480, tag: $0) }?.status, .done)
    XCTAssertEqual(try rig.ask(client) { .start(tag: $0) }?.status, .done)
    try rig.run(turns: 200) { false }
    rig.collect(rig.driver.suspend())
    XCTAssertEqual(rig.driver.state, .suspended)
    try rig.run(turns: 100) { false }
    let stood = rig.headset.capturedFrames
    try rig.run(turns: 400) { false }
    XCTAssertEqual(rig.headset.capturedFrames, stood)
    // A request made meanwhile waits for the resume.
    let tag = rig.playback.tag()
    rig.playback.send(.setMute(true, tag: tag))
    try rig.run(turns: 100) { false }
    XCTAssertNil(rig.playback.replies[tag])
    rig.collect(rig.driver.resume())
    try rig.run { rig.playback.replies[tag] != nil }
    XCTAssertEqual(rig.playback.replies[tag]?.status, .done)
    try rig.run(turns: 400) { false }
    XCTAssertGreaterThan(rig.headset.capturedFrames, stood + 48 * 20)
    XCTAssertEqual(rig.driver.endpointState(1)?.stream, .running)
    XCTAssertEqual(client.events, [])
    rig.assertClean()
  }

  func testRemovalStopsStreamsAndAnswersWhatWaits() throws {
    let rig = try Rig()
    try rig.start()
    let client = rig.playback
    XCTAssertEqual(
      try rig.ask(client) { .configure(stereo16(48000), periodFrames: 480, tag: $0) }?.status,
      .done)
    XCTAssertEqual(try rig.ask(client) { .start(tag: $0) }?.status, .done)
    try rig.run(turns: 100) { false }
    rig.model.detach(port: 1)
    try rig.run { rig.driver.state == .removed }
    XCTAssertEqual(rig.driver.state, .removed)
    XCTAssertEqual(rig.events.last, .removed)
    XCTAssertEqual(client.events, [.stopped(.deviceRemoved)])
    XCTAssertEqual(rig.capture.events, [])
    XCTAssertEqual(client.buffer.state, .closed)
    XCTAssertEqual(rig.driver.endpointState(0)?.stream, .closed)
  }

  /// A stream stopped and started again begins at position zero, with
  /// nothing of the earlier run in it.
  func testRestartBeginsAgainAtZero() throws {
    let rig = try Rig(options { $0.revisionTwo = true })
    try rig.start()
    let client = rig.playback
    let first = pattern(4 * 2000, seed: 21)
    try play(rig, first, rate: 48000)
    XCTAssertEqual(try rig.ask(client) { .stop(tag: $0) }?.status, .done)
    XCTAssertEqual(rig.driver.endpointState(0)?.stream, .stopped)
    try rig.run(turns: 200) { false }
    let stood = rig.headset.playedFrames
    try rig.run(turns: 200) { false }
    XCTAssertEqual(rig.headset.playedFrames, stood)
    // Another format, and the client counts from zero again.
    client.written = 0
    client.buffer.commit(written: 0)
    let second = pattern(4 * 2000, seed: 22)
    try play(rig, second, rate: 44100)
    XCTAssertEqual(heard(rig), first + second)
    XCTAssertEqual(rig.headset.rate, 44100)
    rig.assertClean()
  }

  /// A headset whose playback path and clock stand behind selectors is
  /// heard: bring-up switches each selector to the pin the stream's path
  /// enters on, before the endpoints are published, and the stream runs
  /// as it does without them.
  func testBringUpSelectsTheInputsThePathsNeed() throws {
    for two in [false, true] {
      let rig = try Rig(options {
        $0.revisionTwo = two
        $0.selector = true
        $0.clockSelector = two
      })
      let endpoints = try rig.start()
      XCTAssertEqual(rig.driver.state, .running)
      XCTAssertEqual(endpoints.map(\.kind), [.headphones, .microphone], "\(two)")
      XCTAssertEqual(rig.headset.selections[7], 2, "\(two)")
      if two { XCTAssertEqual(rig.headset.selections[10], 1) }
      let bytes = pattern(4 * 4000, seed: two ? 31 : 32)
      try play(rig, bytes, rate: 48000)
      XCTAssertEqual(heard(rig), bytes, "\(two)")
      XCTAssertEqual(try rig.ask(rig.playback) { .stop(tag: $0) }?.status, .done)
      rig.assertClean()
    }
  }

  /// A selection the device refuses leaves the function otherwise up:
  /// the driver does not take back what the device cannot do.
  func testASelectionStallDoesNotFailBringUp() throws {
    for two in [false, true] {
      let rig = try Rig(options {
        $0.revisionTwo = two
        $0.selector = true
        $0.clockSelector = two
        $0.refusesSelection = true
      })
      let endpoints = try rig.start()
      XCTAssertEqual(rig.driver.state, .running)
      XCTAssertEqual(endpoints.map(\.kind), [.headphones, .microphone], "\(two)")
      rig.assertClean()
    }
  }
}
