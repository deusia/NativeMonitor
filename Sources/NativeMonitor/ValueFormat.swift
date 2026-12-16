import Foundation

enum ValueFormat {
    static func memoryGigabytes(_ bytes: UInt64) -> Double { Double(bytes) / 1_073_741_824 }
    static func number(_ value: Double, precision: Int) -> String {
        let digits = max(0, min(2, precision))
        let minimum = pow(10.0, -Double(digits))
        // 系统采用向偶数舍入，恰好半个显示单位也会显示成零。
        if value > 0 && value <= minimum / 2 {
            return "<\(minimum.formatted(.number.precision(.fractionLength(0...digits))))"
        }
        return value.formatted(.number.precision(.fractionLength(0...digits)))
    }
    static func display(_ value: Double, metric: Metric, precision: Int) -> (String, String) {
        guard metric == .disk || metric == .network else { return (number(value, precision: precision), metric.unit) }
        let bytes = value * 1_000_000
        let units = ["B/s", "KB/s", "MB/s", "GB/s", "TB/s"]
        var scaled = bytes, index = 0
        while scaled >= 1000 && index < units.count - 1 { scaled /= 1000; index += 1 }
        return (number(scaled, precision: precision), units[index])
    }
    static func reading(_ value: Double, metric: Metric, precision: Int) -> String {
        let result = display(value, metric: metric, precision: precision)
        return "\(result.0) \(result.1)"
    }
    static func rate(_ bytes: Double, precision: Int) -> String { reading(bytes / 1_000_000, metric: .network, precision: precision) }
}
