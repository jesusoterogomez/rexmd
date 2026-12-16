/// How far content dragged `distance` pixels past an edge is shown past it: 0 at 0, rising ever more slowly and never
/// reaching `dimension` (the height of the view). Returns 0 for a distance or dimension that is not positive, or NaN.
public func rubberBand(_ distance: Double, dimension: Double) -> Double {
  guard distance > 0, dimension > 0 else { return 0 }
  let banded = (distance * rubberBandFactor * dimension) / (dimension + rubberBandFactor * distance)
  // The same value written as a harmonic sum, which cannot overflow, for distances near the largest Double.
  let finite = banded.isFinite ? banded : 1 / (1 / (rubberBandFactor * distance) + 1 / dimension)
  return min(finite, dimension)
}

/// The distance past an edge that `rubberBand(_:dimension:)` shows as `shown`. Infinite when `shown` is not below
/// `dimension`; 0 when `shown` or `dimension` is not positive.
func rubberBandInverse(_ shown: Double, dimension: Double) -> Double {
  guard shown > 0, dimension > 0 else { return 0 }
  guard shown < dimension else { return .infinity }
  return (shown * dimension) / (rubberBandFactor * (dimension - shown))
}

private let rubberBandFactor = 0.55
