import Foundation

public struct SyntheticCorpusSummary: Sendable {
    public let rootURL: URL
    public let fileCount: Int
    public let directoryCount: Int
    public let cjkFileCount: Int
    public let excludedFileCount: Int
    public let dotfileCount: Int
    public let sampleQueries: [String]
    public let sampleCJKQueries: [String]
    public let sentinelContentPaths: [URL]
}

private struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

public enum SyntheticCorpusGenerator {
    public static func generate(
        in rootURL: URL,
        totalFiles: Int = 5_500,
        cjkRatio: Double = 0.25,
        includeExcludedDirs: Bool = true,
        seed: UInt64 = 0x2026_1127
    ) throws -> SyntheticCorpusSummary {
        let fm = FileManager.default
        try fm.createDirectory(at: rootURL, withIntermediateDirectories: true)

        var rng = SplitMix64(seed: seed)
        let modules = [
            "Core", "Network", "Storage", "Search", "Indexer", "UI",
            "Analytics", "Auth", "Pipeline", "Export", "Sync", "Cache"
        ]
        let stems = [
            "Engine", "Manager", "Controller", "Coordinator", "Handler",
            "Service", "Repository", "Resolver", "Planner", "Adapter",
            "Benchmark", "Validator"
        ]
        let extensions = ["swift", "py", "ts", "md", "json", "txt"]
        let cjkPrefixes = [
            ("项目需求文档", "xmxqwd"),
            ("年度财务报表", "ndcwbb"),
            ("架构设计规范", "jgsjgf"),
            ("产品发布清单", "cpfbqd"),
            ("核心索引引擎", "hxsyyq"),
            ("用户行为分析", "yhxwfx"),
            ("测试验收报告", "csysbg"),
            ("数据迁移方案", "sjqyfa"),
            ("性能优化记录", "xnyhjl"),
            ("云盘同步策略", "yptbcl")
        ]

        var dirPaths = Set<String>()
        for m in modules {
            for sub in ["src", "docs", "tests", "config"] {
                let relDir = "\(m)/\(sub)"
                try fm.createDirectory(at: rootURL.appendingPathComponent(relDir), withIntermediateDirectories: true)
                dirPaths.insert(relDir)
                dirPaths.insert(m)
            }
        }

        let excludedCountTarget = includeExcludedDirs ? max(1, Int(Double(totalFiles) * 0.20)) : 0
        if includeExcludedDirs {
            for exDir in ["node_modules/pkg_alpha", ".git/objects", "build/artifacts"] {
                try fm.createDirectory(at: rootURL.appendingPathComponent(exDir), withIntermediateDirectories: true)
                let parts = exDir.split(separator: "/")
                dirPaths.insert(String(parts[0]))
                dirPaths.insert(exDir)
            }
        }

        let cjkTarget = Int(Double(totalFiles) * cjkRatio)
        var createdFiles = 0
        var cjkCreated = 0
        var excludedCreated = 0
        var dotfilesCreated = 0
        var sentinelPaths: [URL] = []

        for i in 0..<totalFiles {
            let isExcluded = includeExcludedDirs && (i < excludedCountTarget)
            let isCJK = !isExcluded && (cjkCreated < cjkTarget)
            let mod = modules[Int(rng.next() % UInt64(modules.count))]
            let stem = stems[Int(rng.next() % UInt64(stems.count))]
            let ext = extensions[Int(rng.next() % UInt64(extensions.count))]

            let relativePath: String
            let body: String

            if isExcluded {
                let exSubdirs = ["node_modules/pkg_alpha", ".git/objects", "build/artifacts"]
                let chosenEx = exSubdirs[i % exSubdirs.count]
                relativePath = "\(chosenEx)/dep_\(i).\(ext)"
                body = "// excluded artifact \(i)\n"
                excludedCreated += 1
            } else if isCJK {
                let pair = cjkPrefixes[i % cjkPrefixes.count]
                let sub = ["docs", "src"][i % 2]
                relativePath = "\(mod)/\(sub)/\(pair.0)_\(i).\(ext)"
                body = "# \(pair.0) \(i)\nAnything corpus entry \(i)\n"
                cjkCreated += 1
            } else if i % 40 == 0 {
                relativePath = "\(mod)/config/.hidden_cfg_\(i).json"
                body = "{\"index\": \(i), \"hidden\": true}\n"
                dotfilesCreated += 1
            } else {
                let sub = ["src", "docs", "tests", "config"][i % 4]
                relativePath = "\(mod)/\(sub)/\(stem)\(i).\(ext)"
                if ext == "json" {
                    body = "{\"id\": \(i), \"module\": \"\(mod)\", \"stem\": \"\(stem)\"}\n"
                } else if ext == "md" {
                    body = "# \(mod) \(stem) \(i)\nDocumentation for \(stem)\(i).\n"
                } else {
                    body = "let entity\(i) = \"\(mod)_\(stem)\"\n"
                }
            }

            let fileURL = rootURL.appendingPathComponent(relativePath, isDirectory: false)
            if sentinelPaths.count < 3 && !isExcluded && (ext == "md" || ext == "swift") && i > excludedCountTarget + 50 {
                let sentinelBody = body + "\n// BENCH_NEEDLE_9941\n"
                try Data(sentinelBody.utf8).write(to: fileURL)
                sentinelPaths.append(fileURL.standardizedFileURL)
            } else {
                try Data(body.utf8).write(to: fileURL)
            }
            createdFiles += 1
        }

        return SyntheticCorpusSummary(
            rootURL: rootURL.standardizedFileURL,
            fileCount: createdFiles,
            directoryCount: dirPaths.count,
            cjkFileCount: cjkCreated,
            excludedFileCount: excludedCreated,
            dotfileCount: dotfilesCreated,
            sampleQueries: [
                "engine", "manager", "controller", "network", "storage",
                "search", "indexer", "pipeline", "adapter", "benchmark"
            ],
            sampleCJKQueries: cjkPrefixes.map { $0.1 },
            sentinelContentPaths: sentinelPaths
        )
    }
}
