import AudioDevice
import TarwinDeviceKit
import UsbAudio
import UsbAudioSimulation
import UsbHost
import XCTest

/// What the driver reads out of a function's descriptors.
final class FunctionTests: XCTestCase {
  private func function(_ options: SimulatedHeadset.Options) throws -> (Rig, UsbAudioFunction) {
    let rig = try Rig(options)
    return (rig, rig.function)
  }

  func testBothRevisionsAreReadAsTheSameHeadset() throws {
    for two in [false, true] {
      var options = SimulatedHeadset.Options()
      options.revisionTwo = two
      options.asynchronous = true
      let (rig, function) = try function(options)
      XCTAssertEqual(function.version, two ? .two : .one)
      XCTAssertEqual(function.controlInterface, 0)
      XCTAssertEqual(function.interfaces, [0, 1, 2])
      // The scope the USB driver derives for the control interface's
      // driver holds the streaming interfaces too.
      if !two {
        XCTAssertEqual(
          usbFunctionInterfaces(configurationBytes: rig.info.configurationBytes, interface: 0),
          [0, 1, 2])
      }
      XCTAssertNotNil(function.status)
      let playback = function.streams[0]
      XCTAssertEqual(playback.interface, 1)
      XCTAssertEqual(playback.direction, .playback)
      XCTAssertEqual(playback.kind, .headphones)
      XCTAssertEqual(playback.control, UsbAudioControl(unit: 2, volumeChannels: [0], muteChannels: [0]))
      XCTAssertEqual(playback.settings.map(\.alternate), [1, 2])
      XCTAssertEqual(playback.settings.map(\.frameBytes), [4, 6])
      XCTAssertEqual(playback.settings[0].sync, .asynchronous)
      XCTAssertEqual(playback.settings[0].feedback?.address, 0x81)
      XCTAssertEqual(playback.settings[0].endpoint.address, 0x01)
      XCTAssertEqual(playback.settings[0].setsRate, !two)
      XCTAssertEqual(playback.clock, two ? 9 : nil)
      XCTAssertEqual(playback.connector, two ? 3 : nil)
      let capture = function.streams[1]
      XCTAssertEqual(capture.direction, .capture)
      XCTAssertEqual(capture.kind, .microphone)
      XCTAssertEqual(capture.control?.unit, 5)
      XCTAssertNil(capture.settings[0].feedback)
      XCTAssertNil(capture.connector)
    }
  }

  func testPerChannelControlsNameTheirChannels() throws {
    var options = SimulatedHeadset.Options()
    options.perChannelControls = true
    let (_, function) = try function(options)
    XCTAssertEqual(
      function.streams[0].control, UsbAudioControl(unit: 2, volumeChannels: [1, 2], muteChannels: [1, 2]))
    XCTAssertEqual(function.streams[1].control?.volumeChannels, [1])
  }

  func testEightBitSettingsAreReadInBothRevisions() throws {
    for two in [false, true] {
      for signed in [false, true] {
        var options = SimulatedHeadset.Options()
        options.revisionTwo = two
        options.wideSetting = false
        options.eightBitSetting = true
        options.signedEightBit = signed
        let (_, function) = try function(options)
        let settings = function.streams[0].settings
        let eight: AudioSampleFormat = signed ? .signed8 : .unsigned8
        XCTAssertEqual(settings.map(\.sample), [.signed16, eight], "\(two) \(signed)")
        XCTAssertEqual(settings.map(\.frameBytes), [4, 2], "\(two) \(signed)")
        XCTAssertEqual(settings[1].validBits, 8)
        XCTAssertEqual(settings[1].alternate, 3)
      }
    }
  }

  /// Descriptors cut short or corrupted anywhere give a function or
  /// none, never a trap, and never a setting without an endpoint.
  func testMalformedDescriptorsAreRefusedOrReadSoundly() throws {
    for two in [false, true] {
      var options = SimulatedHeadset.Options()
      options.revisionTwo = two
      let rig = try Rig(options)
      let bytes = rig.info.configurationBytes
      for cut in 0..<bytes.count {
        _ = UsbAudioFunction(
          configuration: rig.info.configuration, bytes: Array(bytes.prefix(cut)), controlInterface: 0)
      }
      for index in 0..<bytes.count {
        for value in [UInt8(0), 1, 0x7f, 0xff] {
          var changed = bytes
          changed[index] = value
          if let function = UsbAudioFunction(
            configuration: rig.info.configuration, bytes: changed, controlInterface: 0)
          {
            for stream in function.streams {
              XCTAssertFalse(stream.settings.isEmpty)
              for setting in stream.settings {
                XCTAssertGreaterThan(setting.frameBytes, 0)
                XCTAssertEqual(setting.endpoint.isInput, stream.direction == .capture)
              }
            }
          }
        }
      }
      // An interface that is no AudioControl interface leads no function.
      XCTAssertNil(
        UsbAudioFunction(configuration: rig.info.configuration, bytes: bytes, controlInterface: 1))
      XCTAssertEqual(
        UsbAudioFunction.functions(configuration: rig.info.configuration, bytes: bytes).count, 1)
    }
  }

  /// A selector unit in the playback path is walked through, and the
  /// stream names the pin its terminal is on, with the control selector
  /// of its revision.
  func testASelectorInThePathIsNamedWithItsPin() throws {
    for two in [false, true] {
      var options = SimulatedHeadset.Options()
      options.revisionTwo = two
      options.selector = true
      let (_, function) = try function(options)
      let playback = function.streams[0]
      XCTAssertEqual(playback.kind, .headphones, "\(two)")
      XCTAssertEqual(playback.control?.unit, 2, "\(two)")
      XCTAssertEqual(
        playback.selections,
        [UsbAudioSelection(unit: 7, pin: 2, control: two ? 1 : 0)], "\(two)")
      XCTAssertEqual(function.streams[1].selections, [], "\(two)")
    }
  }

  /// A mixer in the playback path supplies the volume cells of the input
  /// that carries the stream, addressed as the revision carries them;
  /// the mute of the feature unit upstream still belongs to the endpoint.
  func testAMixerInThePathNamesItsMatrixControls() throws {
    for two in [false, true] {
      var options = SimulatedHeadset.Options()
      options.revisionTwo = two
      options.mixer = true
      let (_, function) = try function(options)
      let control = try XCTUnwrap(function.streams[0].control)
      XCTAssertEqual(control.volumeUnit, 11, "\(two)")
      XCTAssertEqual(
        control.volumeTargets,
        two
          ? [
            UsbAudioControlTarget(selector: 1, channel: 0),
            UsbAudioControlTarget(selector: 1, channel: 1),
          ]
          : [
            UsbAudioControlTarget(selector: 1, channel: 1),
            UsbAudioControlTarget(selector: 2, channel: 2),
          ], "\(two)")
      XCTAssertEqual(control.muteUnit, 2, "\(two)")
      XCTAssertEqual(control.muteChannels, [0], "\(two)")
    }
  }

  /// A clock selector between the terminals and the clock source is
  /// walked through: the stream's clock is the source behind it, and
  /// the pin that reaches it is the host's to take. Without the walk
  /// the stream would have no clock and no rates at all.
  func testAClockSelectorIsWalkedToTheClockBehindIt() throws {
    var options = SimulatedHeadset.Options()
    options.revisionTwo = true
    options.clockSelector = true
    let (_, function) = try function(options)
    XCTAssertEqual(function.streams.count, 2)
    for stream in function.streams {
      XCTAssertEqual(stream.clock, 9)
      XCTAssertTrue(stream.clockSettable)
      XCTAssertEqual(stream.selections, [UsbAudioSelection(unit: 10, pin: 1, control: 1)])
    }
  }
}
