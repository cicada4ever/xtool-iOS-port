import Foundation

/// The supported metadata subset of the standard XTool YAML project file.
/// The mobile compiler still uses its validated manifest, so this bridges
/// bundle identity and resource declarations without executing YAML or scripts.
public struct MobileXToolYAMLConfiguration: Sendable, Equatable {
    public let bundleIdentifier: String?
    public let resources: [String]

    public static func load(from root: URL, fileURL: URL? = nil) throws -> Self? {
        let url: URL
        if let fileURL {
            url = fileURL
        } else {
            let yml = root.appendingPathComponent("xtool.yml")
            let yaml = root.appendingPathComponent("xtool.yaml")
            if FileManager.default.fileExists(atPath: yml.path) {
                url = yml
            } else if FileManager.default.fileExists(atPath: yaml.path) {
                url = yaml
            } else {
                return nil
            }
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let text = try String(contentsOf: url, encoding: .utf8)
        return try parse(text)
    }

    public static func parse(_ text: String) throws -> Self {
        var bundleIdentifier: String?
        var resources: [String] = []
        var readingResources = false

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }

            if line.hasPrefix("-") {
                guard readingResources else { continue }
                let value = unquote(String(line.dropFirst()).trimmingCharacters(in: .whitespaces))
                if !value.isEmpty { resources.append(value) }
                continue
            }

            readingResources = false
            guard let separator = line.firstIndex(of: ":") else { continue }
            let key = line[..<separator].trimmingCharacters(in: .whitespaces)
            let value = unquote(String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespaces))
            switch key {
            case "bundleID":
                bundleIdentifier = value.isEmpty ? nil : value
            case "resources":
                readingResources = value.isEmpty
                if !value.isEmpty { resources.append(value) }
            default:
                continue
            }
        }

        if let bundleIdentifier {
            try MobileAppManifest.validateBundleIdentifier(bundleIdentifier)
        }
        for path in resources {
            guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"),
                  !path.split(separator: "/").contains("..") else {
                throw MobileProjectBuildError.invalid("Invalid resource path in xtool.yml: \(path)")
            }
        }
        return Self(bundleIdentifier: bundleIdentifier, resources: resources)
    }

    private static func unquote(_ value: String) -> String {
        guard value.count >= 2 else { return value }
        let first = value.first
        let last = value.last
        if (first == "\"" && last == "\"") || (first == "'" && last == "'") {
            return String(value.dropFirst().dropLast())
        }
        return value
    }
}
