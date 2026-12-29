import Foundation

/// T3 Code 是启动入口。只定位它另存的用量，归属和解析仍由对应工具负责。
public struct AgentLogPaths {
    private let home: String

    public init(home: String = NSHomeDirectory()) {
        self.home = home
    }

    private var antigravityNative: [String] {
        ["antigravity", "antigravity-ide", "antigravity-cli", "antigravity-acp"].map { home + "/.gemini/" + $0 }
    }

    private var profiles: String { home + "/.t3/userdata/providers/antigravity" }
    var codexSamples: String { home + "/.t3/userdata/usage/codex-samples" }

    // 只枚举配置目录这一层，保留已从 T3 移除但仍有历史的配置。
    var antigravityBases: [String] {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: profiles)) ?? []
        let candidates = antigravityNative + names.sorted().map { profiles + "/" + $0 + "/antigravity-acp" }
        var seen = Set<String>()
        return candidates.filter { base in
            let brain = base + "/brain"
            let pendingACP = base.hasSuffix("/antigravity-acp") && fm.fileExists(atPath: base + "/conversations")
            return (fm.fileExists(atPath: brain) || pendingACP)
                && seen.insert(URL(fileURLWithPath: brain).resolvingSymlinksInPath().path).inserted
        }
    }

    // 监听配置的共同父目录，启动后新增的实例也会触发扫描。不要监听整个 T3 用户目录。
    public var watchDirectories: [String] {
        antigravityNative.map { $0 + "/brain" } + [profiles, codexSamples]
    }
}
