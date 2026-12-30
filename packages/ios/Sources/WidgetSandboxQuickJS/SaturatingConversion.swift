import CoreFoundation

// `Int32(x)` ends the app when a floating-point x is NaN, infinite or does not fit. These conversions do not: NaN gives 0, a
// value outside the type gives the nearest one the type has. Inside the range the result is the same as `Int32(x)`. For integers
// use the standard `init(clamping:)`.

extension Int64 {
    init(saturating value: Double) {
        self = value >= 0x1p63 ? .max : value <= -0x1p63 ? .min : value.isNaN ? 0 : Int64(value)
    }

    init(saturating value: Float) {
        self.init(saturating: Double(value))
    }

    init(saturating value: CGFloat) {
        self.init(saturating: Double(value))
    }
}
