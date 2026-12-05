import Foundation

public enum SemVer {
    /// Only plain x.y.z is ever passed to npm, as TeamClaude's own updater does:
    /// the registry's "latest" is untrusted network input.
    public static func isRelease(_ version: String) -> Bool {
        version.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil
    }

    static func parts(_ version: String) -> [Int] {
        let core = version.split(separator: "+").first.map(String.init) ?? version
        let base = core.split(separator: "-").first.map(String.init) ?? core
        return base.split(separator: ".").map { Int($0) ?? 0 }
    }

    public static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = parts(a), pb = parts(b)
        for index in 0..<3 {
            let x = index < pa.count ? pa[index] : 0
            let y = index < pb.count ? pb[index] : 0
            if x != y { return x > y }
        }
        return false
    }
}
