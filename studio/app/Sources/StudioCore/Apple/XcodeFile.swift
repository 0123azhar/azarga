// What a project.pbxproj says about its targets. Xcode writes it as a property list of the old kind, which Foundation reads.
@_spi(Internal) import SwilChainCore
import Foundation

struct XcodeFile {
    struct Target {
        let name: String, type: String
        /// The build settings of each configuration (Debug, Release).
        let settings: [[String: Any]]
        /// The folders whose files belong to it without being listed.
        let folders: [String]
        var isApp: Bool { type == "com.apple.product-type.application" }
        var isTest: Bool { type.hasSuffix(".unit-test") || type.hasSuffix(".ui-testing") }
    }
    let targets: [Target]
    private let shared: [[String: Any]]
    private let configs: () -> [String]

    /// `configs`: the texts of the .xcconfig files, read only when the project itself leaves a setting open.
    init?(_ text: String, configs: @escaping () -> [String] = { [] }) {
        guard let root = try? PropertyListSerialization.propertyList(from: Data(text.utf8), format: nil) as? [String: Any],
              let objects = root["objects"] as? [String: [String: Any]], let main = objects[root["rootObject"] as? String ?? ""] else { return nil }
        func all(_ ids: Any?) -> [[String: Any]] { (ids as? [String] ?? []).compactMap { objects[$0] } }
        func settings(_ of: [String: Any]) -> [[String: Any]] {
            all(objects[of["buildConfigurationList"] as? String ?? ""]?["buildConfigurations"]).compactMap { $0["buildSettings"] as? [String: Any] }
        }
        targets = all(main["targets"]).map { t in
            Target(name: t["name"] as? String ?? "", type: t["productType"] as? String ?? "", settings: settings(t),
                   folders: all(t["fileSystemSynchronizedGroups"]).compactMap { $0["path"] as? String })
        }
        shared = settings(main)
        self.configs = configs
    }

    /// The words of a build setting, of all configurations: what the target sets, else the project, else the .xcconfig files.
    func setting(_ key: String, of target: Target?) -> Set<String> {
        func words(_ texts: [String]) -> Set<String> {
            Set(texts.flatMap { $0.components(separatedBy: CharacterSet(charactersIn: " ,\t\"")) }.filter { !$0.isEmpty && !$0.contains("$(") })
        }
        for place in [target?.settings ?? [], shared] {
            let found = words(place.flatMap { ($0[key] as? String).map { [$0] } ?? $0[key] as? [String] ?? [] })
            if !found.isEmpty { return found }
        }
        return words(configs().flatMap { Rx("(?m)^[ \\t]*\(key)[ \\t]*=[ \\t]*([^\\r\\n/]*)").all($0).map { $0[1] } })
    }
}
