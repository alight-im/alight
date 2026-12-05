import MacHIDCapture

/// Connects one scanout output's first-responder input to the HID translator.
/// The bridge is the exclusive owner of the output's input and focus handlers:
/// install at most one bridge for an output, retain it for the binding's life,
/// and call `disconnect` before reusing those handlers for another owner. The
/// active bridge retains the output so `disconnect` can always release pressed
/// input state, even when the caller has dropped its own output reference.
@MainActor
public final class MacDisplayInputBridge {
  private var output: MacDisplayOutput?
  private let translator: HIDEventTranslator

  public init?(output: MacDisplayOutput, translator: HIDEventTranslator) {
    guard output.inputHandler == nil, output.focusHandler == nil else { return nil }
    self.output = output
    self.translator = translator
    output.inputHandler = { [weak translator] input in
      translator?.translate(
        input.event, windowSize: input.extent, location: input.location)
    }
    output.focusHandler = { [weak translator] focused in
      translator?.setFocused(focused)
    }
    translator.setFocused(output.inputFocused)
  }

  /// Stop translating immediately and emit the translator's all-released
  /// reports when the output was focused. The output itself is not stopped;
  /// scanout lifetime remains owned by `MacDisplayOutput` and its transport.
  public func disconnect() {
    guard let output else { return }
    output.inputHandler = nil
    output.focusHandler = nil
    translator.setFocused(false)
    self.output = nil
  }
}
