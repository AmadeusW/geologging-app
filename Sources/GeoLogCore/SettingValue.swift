import Foundation

/// Reads a number of seconds stored by Settings.bundle. Text fields store strings, older
/// sliders stored numbers; both are accepted ("2.5" and "2,5" too). No upper bound: anything
/// the user types is used, except values that can't work (unreadable or negative; zero where
/// `allowZero` is false), which fall back to `default`.
public enum SettingValue {
    public static func seconds(_ raw: Any?, default fallback: Double, allowZero: Bool = false) -> Double {
        number(raw, default: fallback, allowZero: allowZero)
    }

    /// Same rules for any plain number (e.g. Hz).
    public static func number(_ raw: Any?, default fallback: Double, allowZero: Bool = false) -> Double {
        let value: Double?
        switch raw {
        case let n as NSNumber: value = n.doubleValue
        case let s as String:
            value = Double(s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
        default: value = nil
        }
        guard let value, value.isFinite, allowZero ? value >= 0 : value > 0 else { return fallback }
        return value
    }
}
