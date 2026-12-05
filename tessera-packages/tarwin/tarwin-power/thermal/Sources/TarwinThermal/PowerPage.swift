import TarwinPower

// Publishing the thermal policy to processes (Tarwin §26.4 rule 2): the
// evaluation's fail-closed visible band and the frequency throttle already
// propagated to the machine's clusters are written into the existing
// PowerInfo page. The writer owns the coherent page revision; this adapter
// owns only the §26.4 meaning of the two thermal fields.

extension PowerPageWriter {
  /// Publish one zone-registry evaluation and the machine-wide CPU throttle
  /// chosen for it, preserving every non-thermal field already present in
  /// the PowerInfo page. An incomplete evaluation is Critical to processes,
  /// exactly as it is to the cluster governors. `updated` is the Boot-clock
  /// instant of the evaluation or enforcement pass being published.
  ///
  /// False, changing nothing and not notifying, when the writer has no valid
  /// baseline publication yet, the throttle is outside the ABI's 0...100
  /// range, or `updated` would regress the page. A baseline must come from
  /// the power service: the thermal path never invents battery, supply or
  /// time fields just to make its own update visible.
  @discardableResult
  public mutating func publishThermalEvaluation(
    _ evaluation: ThermalZoneEvaluation, cpuThrottle: UInt32, at updated: UInt64,
    notify: () -> Void
  ) -> Bool {
    publishThermalState(
      thermalVisibleBand(evaluation), cpuThrottle: cpuThrottle, updated: updated,
      notify: notify)
  }
}
