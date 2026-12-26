// What the studio finds in a repository that it did not make: where the code is, which systems the app is for, and what tests it. The studio's own
// apps have an App and a Tests folder and a project for all of Apple's systems. With that taken for granted, everything that an agent changed in
// another app was undone, and the tests of an iPhone app ran on the Mac first, where Xcode wants a signing certificate for them.
@_spi(Internal) import SwilChainCore
import Foundation

struct Layout {
    /// For the policy of the app; empty when the studio's own layout fits.
    private(set) var policy: [String: JSON] = [:]
    /// What the project says; empty when it does not say.
    private(set) var platforms: [String] = [], bundleId = ""
    /// For the owner.
    private(set) var notes: [String] = []
    private(set) var checkable = false

    private let files: [String], slug: String
    private let read: (String) -> String

    /// Reads the commit and not the folder: the studio's copy of the repository has nothing else.
    init(_ repo: String, at commit: String, slug: String) {
        self.slug = slug
        read = { path in Sh.run(["git", "-C", repo, "show", "\(commit):\(path)"]).out }
        files = Git.names(repo, "ls-tree", "-r", "--name-only", commit).filter { !Self.foreign($0) }
        let known = [slug, (repo as NSString).lastPathComponent].map(Projects.slugify)
        let packages = files.filter { $0 == "Package.swift" || $0.hasSuffix("/Package.swift") }
        let projects = files.filter { $0.hasSuffix(".xcodeproj/project.pbxproj") }.map(Self.folder)
        if let project = Self.nearest(projects, known), !project.contains("/") || !packages.contains("Package.swift") {      // else it is the example of a package
            xcode(project, among: projects)
        } else if let package = Self.nearest(packages, known) {
            swift(package)
        } else {
            nothing()
        }
    }

    // ---------------------------------------------------------------- what tests it

    private mutating func xcode(_ project: String, among projects: [String]) {
        checkable = true
        let top = Self.folder(project), title = Self.stem(project), file = XcodeFile(read(project + "/project.pbxproj"), configs: configs)
        var apple: [String: JSON] = [:]
        if projects.filter({ !$0.contains("/") }).min() != project { apple["project"] = J(project) }               // `Apple.xcproject` takes that one

        let schemes = files.filter { $0.hasPrefix(project + "/xcshareddata/xcschemes/") && $0.hasSuffix(".xcscheme") }.map(Self.stem).sorted()
        let targets = file?.targets ?? [], apps = targets.filter(\.isApp).map(\.name)
        let scheme = schemes.isEmpty ? (apps.isEmpty || targets.contains { $0.name == title } ? title : apps[0])   // Xcode makes one for each target
                                     : ([title] + apps).first(where: schemes.contains) ?? schemes[0]
        if scheme != schemes.first ?? title { apple["scheme"] = J(scheme) }

        let space = files.filter { $0.hasSuffix(".xcworkspace/contents.xcworkspacedata") && !$0.contains(".xcodeproj/") && Self.folder(Self.folder($0)) == top }.first { path in
            let refs = Rx("location\\s*=\\s*\"[a-z]+:([^\"]*)\"").all(read(path)).map { $0[1] }
            return refs.contains("\(title).xcodeproj") && refs.count > 1
        }
        if let space { apple["workspace"] = J(Self.folder(space)) }

        let app = targets.first { $0.isApp && $0.name == scheme } ?? targets.first { $0.isApp } ?? targets.first
        let sources = app?.folders.map { Self.join(top, $0) }.first { f in files.contains { $0.hasPrefix(f + "/") } }
        if let sources { apple["sources"] = J(sources) }
        let own = write(top, project: project + "/**")
        if own { apple["sources"] = nil }

        if let file {
            let sdk = file.setting("SDKROOT", of: app), named = file.setting("SUPPORTED_PLATFORMS", of: app), systems = named.isEmpty ? sdk : named
            let phone = systems.contains { $0.hasPrefix("iphone") }, mac = systems.contains { $0.hasPrefix("macosx") }, family = file.setting("TARGETED_DEVICE_FAMILY", of: app)
            if phone { platforms = family.isDisjoint(with: ["1", "2"]) ? ["ios", "ipados"] : [("1", "ios"), ("2", "ipados")].filter { family.contains($0.0) }.map(\.1) }
            if mac { platforms.append("macos") }
            if phone, !mac {
                apple["checks"] = [["ios-sim", "test"]]
                notes.append("The project has no Mac version, so its tests run in the iOS Simulator only.")
            } else if !phone, !mac, !systems.isEmpty {
                notes.append("The project is for \(systems.sorted().joined(separator: ", ")). The studio can build and test for iOS, iPadOS and macOS only.")
            }
            let ids = file.setting("PRODUCT_BUNDLE_IDENTIFIER", of: app)
            if ids.count == 1, let id = ids.first, Projects.isBundle(id) { bundleId = id }
            if !targets.contains(where: \.isTest) { notes.append("The project has no test target. The studio proves its work with tests: let the first work item add one.") }
        }
        if projects.count > 1 { notes.append("\(projects.count) Xcode projects are here, and the studio works with \(project). For another: \(set(["apple": ["project": "FOLDER/NAME.xcodeproj"]]))") }
        if files.contains(Self.join(top, "Podfile")) {                                          // Pods itself is left out of `files`
            notes.append("The app uses CocoaPods. If Pods is not in git, run `pod install` once in the studio's copy, after the app is added.")
        }
        if !apple.isEmpty { policy["apple"] = .object(apple) }
    }

    private mutating func swift(_ package: String) {
        checkable = true
        let top = Self.folder(package)
        policy["checks"] = [.object(["name": "tests", "cmd": ["swift", "test"]].merging(top.isEmpty ? [:] : ["cwd": J(top)]) { $1 })]
        write(top, project: package)
        notes.append("It is a Swift package: the studio checks its work with `swift test`. For something else: \(set(["checks": [["name": "tests", "cmd": ["make", "test"]]]]))")
        if !read(package).contains(".testTarget(") { notes.append("The package has no test target. The studio proves its work with tests: let the first work item add one.") }
    }

    private mutating func nothing() {
        let tool = files.contains("project.yml") || files.contains("project.yaml") ? ("XcodeGen", "xcodegen generate") : files.contains("Project.swift") ? ("Tuist", "tuist generate --no-open") : nil
        write("", project: nil)
        if let tool {
            notes.append("\(tool.0) makes the Xcode project here, and it is not in git, so the studio's copy has none. Tell the studio how to make and test it: "
                         + set(["checks": [["name": "tests", "cmd": ["sh", "-c", "\(tool.1) && xcodebuild test -scheme NAME -destination 'platform=iOS Simulator,name=iPhone 17'"]]]]))
        } else {
            notes.append("No Xcode project and no Swift package is here, so the studio cannot check its work. Tell it how: \(set(["checks": [["name": "tests", "cmd": ["make", "test"]]]]))")
        }
    }

    // ---------------------------------------------------------------- where the code is

    /// The folders of the code, those that the studio itself writes to, and the project. Everything else stays as it is: what others maintain, the
    /// automation of builds and releases, and other parts of a larger repository. true: it is the studio's own layout.
    @discardableResult
    private mutating func write(_ top: String, project: String?) -> Bool {
        var code = Set<String>()
        for f in files where Self.isCode(f) {
            let under = !top.isEmpty && f.hasPrefix(top + "/") ? top + "/" : "", rest = f.dropFirst(under.count)
            if let slash = rest.firstIndex(of: "/") { code.insert(under + rest[..<slash] + "/**") }
            else { code.insert(rest.hasSuffix(".swift") && rest != "Package.swift" ? under + "*.swift" : f) }
        }
        if code.isEmpty { return false }
        if code.contains("Config/**"), code.isSubset(of: Experts.appleWrite) { return true }
        if let project { code.insert(project) }
        let there = Set(files.filter { $0.contains("/") }.map { String($0.prefix { $0 != "/" }) })
        let ours = ["docs", "store", "Scripts"].map { want in (there.first { $0.lowercased() == want.lowercased() } ?? want) + "/**" }
        let short = { (glob: String) in glob.replacingOccurrences(of: "/**", with: "") }, all = code.sorted { short($0) < short($1) }
        policy["write"] = J(all + ours.filter { !code.contains($0) })
        notes.append("Agents may change \(all.map(short).joined(separator: ", ")), and write to \(ours.map(short).joined(separator: ", ")). "
                     + "What they change elsewhere is undone. For other folders: \(set(["write": ["FOLDER/**"]]))")
        return false
    }

    private func set(_ policy: JSON) -> String { "studio policy \(slug.isEmpty ? "APP" : slug) --set '\(policy.dump())'" }
    private func configs() -> [String] { files.filter { $0.hasSuffix(".xcconfig") }.prefix(20).map(read) }

    private static let others: Set<String> = ["pods", "carthage", "vendor", "vendors", "thirdparty", "third_party", "third-party", "external", "externals", "node_modules", "build", "deriveddata", "fastlane"]
    /// Hidden, or in a folder that others maintain or a program makes.
    private static func foreign(_ path: String) -> Bool { path.split(separator: "/").dropLast().contains { $0.hasPrefix(".") || others.contains($0.lowercased()) } }

    private static let code: Set<String> = ["swift", "m", "mm", "h", "c", "cc", "cpp", "metal", "storyboard", "xib", "strings", "stringsdict", "xcstrings", "xcconfig", "entitlements", "plist", "xcprivacy",
                                            "storekit", "xctestplan"]
    private static func isCode(_ path: String) -> Bool {
        if path.contains(".xcodeproj/") || path.contains(".xcworkspace/") { return false }
        return code.contains((path as NSString).pathExtension.lowercased()) || path.contains(".xcassets/")
    }

    /// The one with the fewest folders above it; of several, the one that is called like the app.
    private static func nearest(_ paths: [String], _ names: [String]) -> String? {
        let depth = { (p: String) in p.split(separator: "/").count }, least = paths.map(depth).min(), near = paths.filter { depth($0) == least }.sorted()
        return names.lazy.compactMap { name in near.first { Projects.slugify(stem($0)) == name } }.first ?? near.first
    }

    private static func folder(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
    private static func stem(_ path: String) -> String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
    private static func join(_ folder: String, _ name: String) -> String { folder.isEmpty ? name : folder + "/" + name }

    // ---------------------------------------------------------------- what the agents are told

    /// Where new files go in this app. "": it has no Xcode project.
    static func hint(_ p: JSON) -> String {
        guard Checks.commands(p).isEmpty else { return "" }
        if p["policy"]["write"].strings.isEmpty { return "The Xcode project uses folder-synchronized groups: add files under App/ or Tests/ and never edit project.pbxproj." }
        let file = Apple.xcproject(p).0 + "/project.pbxproj"
        return "This app has a layout of its own: put a new file beside the code that it belongs to. "
            + (p["policy"]["apple"]["sources"].s.isEmpty ? "A new file has to be added to \(file), with its target. " : "The project takes up new files by itself. ")
            + "Edit \(file) by hand only where the task needs a target, a package or a build setting, and build right after that."
    }
}
