import Foundation

/// Sun elevation (NOAA's approximate equations, good to well under a degree), for "can you see it".
public enum Sun {
    /// Degrees above the horizon at `date` and place.
    public static func elevation(at date: Date, _ c: Coordinate) -> Double {
        let jd = date.timeIntervalSince1970 / 86400 + 2440587.5
        let t = (jd - 2451545) / 36525
        let l0 = (280.46646 + t * (36000.76983 + t * 0.0003032)).truncatingRemainder(dividingBy: 360)
        let m = 357.52911 + t * (35999.05029 - 0.0001537 * t)
        let mr = m * .pi / 180
        let center = sin(mr) * (1.914602 - t * (0.004817 + 0.000014 * t)) + sin(2 * mr) * (0.019993 - 0.000101 * t) + sin(3 * mr) * 0.000289
        let trueLong = l0 + center
        let omega = 125.04 - 1934.136 * t
        let lambda = (trueLong - 0.00569 - 0.00478 * sin(omega * .pi / 180)) * .pi / 180
        let eps0 = 23 + (26 + (21.448 - t * (46.815 + t * (0.00059 - t * 0.001813))) / 60) / 60
        let eps = (eps0 + 0.00256 * cos(omega * .pi / 180)) * .pi / 180
        let decl = asin(sin(eps) * sin(lambda))
        let e = 0.016708634 - t * (0.000042037 + 0.0000001267 * t)
        let y = pow(tan(eps / 2), 2)
        let l0r = l0 * .pi / 180
        let eqTime = 4 * (y * sin(2 * l0r) - 2 * e * sin(mr) + 4 * e * y * sin(mr) * cos(2 * l0r)
            - 0.5 * y * y * sin(4 * l0r) - 1.25 * e * e * sin(2 * mr)) * 180 / .pi   // minutes
        let utcMinutes = (date.timeIntervalSince1970.truncatingRemainder(dividingBy: 86400) + 86400).truncatingRemainder(dividingBy: 86400) / 60
        let solarMinutes = utcMinutes + eqTime + 4 * c.lon
        let hourAngle = (solarMinutes / 4 - 180) * .pi / 180
        let lat = c.lat * .pi / 180
        let cosZenith = sin(lat) * sin(decl) + cos(lat) * cos(decl) * cos(hourAngle)
        return 90 - acos(max(-1, min(1, cosZenith))) * 180 / .pi
    }

    /// Light enough to see landmarks from the road (the sun no more than 4 degrees below the horizon).
    public static func isDaylight(at date: Date, _ c: Coordinate) -> Bool { elevation(at: date, c) > -4 }
}
