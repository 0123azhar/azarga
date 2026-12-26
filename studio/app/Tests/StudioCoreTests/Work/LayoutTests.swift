// An app that the studio did not make: its folders, its systems and its tests are what its repository says, not what the studio's own template has.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class LayoutTests: Base {
    /// A repository with these files in its commit.
    func repo(_ name: String, _ files: [String: String]) throws -> String {
        let root = try gitRepo(name)
        for (path, text) in files { try Files.write(Files.join(root, path), text) }
        checkedGit(root, "add", "-A", "-f")
        checkedGit(root, "commit", "-qm", "the app")
        return root
    }

    /// A project file with what `Layout` reads of it, in the form that Xcode writes.
    func project(_ targets: [(name: String, type: String, settings: String)], all: String = "SDKROOT = iphoneos;", folders: Bool = true) -> String {
        let types = ["app": "application", "tests": "bundle.unit-test", "framework": "framework"]
        let list = targets.enumerated().map { i, t in
            """
            		T\(i) /* \(t.name) */ = {
            			isa = PBXNativeTarget;
            			buildConfigurationList = L\(i) /* Build configuration list */;
            			\(folders ? "fileSystemSynchronizedGroups = (\n\t\t\t\tF\(i) /* \(t.name) */,\n\t\t\t);" : "")
            			name = "\(t.name)";
            			productType = "com.apple.product-type.\(types[t.type] ?? t.type)";
            		};
            		F\(i) /* \(t.name) */ = {isa = \(folders ? "PBXFileSystemSynchronizedRootGroup" : "PBXGroup"); path = "\(t.name)"; sourceTree = "<group>"; };
            		L\(i) = {isa = XCConfigurationList; buildConfigurations = (C\(i) /* Debug */, ); };
            		C\(i) /* Debug */ = {isa = XCBuildConfiguration; buildSettings = {\(t.settings)}; name = Debug; };
            """
        }
        return """
        // !$*UTF8*$!
        {
        	archiveVersion = 1;
        	objectVersion = 77;
        	objects = {
        \(list.joined(separator: "\n"))
        		P /* Project object */ = {
        			isa = PBXProject;
        			buildConfigurationList = L;
        			targets = (\(targets.indices.map { "T\($0) /* a target */" }.joined(separator: ", ")), );
        		};
        		L = {isa = XCConfigurationList; buildConfigurations = (C, ); };
        		C = {isa = XCBuildConfiguration; buildSettings = {\(all)}; name = Debug; };
        	};
        	rootObject = P /* Project object */;
        }
        """
    }

    func shop(_ settings: String = "TARGETED_DEVICE_FAMILY = 1;", folders: Bool = true, tests: Bool = true, all: String = "SDKROOT = iphoneos;") -> String {
        project([("Shop", "app", settings + "PRODUCT_BUNDLE_IDENTIFIER = com.example.shop;")] + (tests ? [("ShopTests", "tests", "PRODUCT_BUNDLE_IDENTIFIER = com.example.shop.tests;")] : []),
                all: all, folders: folders)
    }

    /// The agents got this app with the folders of the studio's template, so whatever they changed in it was undone. Its tests ran on the Mac first,
    /// where Xcode wants a signing certificate for an iPhone app.
    func testAnIPhoneAppCanBeWorkedOnAndTested() throws {
        let theirs = [".github/workflows/ci.yml", "Pods/Kit/Kit.swift", "fastlane/Fastfile", "backend/main.go", "README.md"]
        let ours = ["Shop/Views/ContentView.swift", "Shop/Assets.xcassets/Contents.json", "ShopTests/PriceTests.swift", "Shop.xcodeproj/project.pbxproj"]
        var files = Dictionary(uniqueKeysWithValues: (theirs + ours).map { ($0, "x") })
        files["Shop.xcodeproj/project.pbxproj"] = shop()
        let p = try Projects.adopt(try repo("shop", files), "Shop")

        XCTAssertEqual(Git.outOfScope(theirs + ours + ["Shop/New.swift", "docs/adr/1.md"], Experts.writeScope(p, "apple_engineering")), theirs)
        XCTAssertEqual(p["platforms"].strings, ["ios"])
        XCTAssertEqual(p["bundle_id"].s, "com.example.shop")
        XCTAssertEqual(Workflow.checkTargets(p).map { "\($0.0) \($0.1)" }, ["ios-sim test"])
        XCTAssertEqual(Apple.xcproject(p).0, "Shop.xcodeproj")
        XCTAssertEqual(Apple.xcproject(p).1, "Shop")
        XCTAssertNil(p["policy"]["apple"]["project"].str, "the studio finds it without being told")

        let steps = try AppState.platforms(p).flatMap { $0["steps"].arr }.map { $0["label"].s }
        XCTAssertTrue(steps.contains("Unit tests pass (in the iOS Simulator)"), "\(steps)")
        XCTAssertFalse(steps.contains { $0.contains("on this Mac") }, "\(steps)")
        let mac = try Apple.xcode("shop", nil, "macos", "test")
        XCTAssertEqual(mac["result"].s, "fail")
        XCTAssertTrue(mac["summary"].s.contains("no Mac version") && mac["summary"].s.contains("ios-sim"), mac["summary"].s)
    }

    func testAnAppOfTheStudioItselfNeedsNothing() throws {
        _ = try Projects.new("Tiny Timer", parent: tmp)
        let root = Files.join(tmp, "tiny-timer"), found = Layout(root, at: "HEAD", slug: "tiny-timer")
        XCTAssertEqual(found.policy, [:])
        XCTAssertEqual(found.platforms, ["ios", "ipados", "macos"])
    }

    func testAMacAppAndOneForEverySystem() throws {
        let mac = try Projects.adopt(try repo("editor", ["Editor.xcodeproj/project.pbxproj": project([("Editor", "app", "")], all: "SDKROOT = macosx;"), "Editor/E.swift": ""]), "Editor")
        XCTAssertEqual(mac["platforms"].strings, ["macos-appstore"])
        XCTAssertEqual(Workflow.checkTargets(mac).map(\.0), ["macos"])

        let every = shop("SUPPORTED_PLATFORMS = \"iphoneos iphonesimulator macosx xros\"; TARGETED_DEVICE_FAMILY = \"1,2,7\";", all: "SDKROOT = auto;")
        let all = try Projects.adopt(try repo("every", ["Shop.xcodeproj/project.pbxproj": every, "Shop/S.swift": ""]), "Every")
        XCTAssertEqual(all["platforms"].strings, ["ios", "ipados", "macos-appstore"])
        XCTAssertEqual(Workflow.checkTargets(all).map(\.0), ["macos", "ios-sim"])

        let asked = try Projects.adopt(try repo("asked", ["Shop.xcodeproj/project.pbxproj": every, "Shop/S.swift": ""]), "Asked", platforms: ["macos"])
        XCTAssertEqual(asked["platforms"].strings, ["macos-appstore"], "what the owner says counts")
    }

    /// Teams keep the settings in .xcconfig files, and Xcode's project then has none of them.
    func testTheSettingsCanBeInAnXcconfig() throws {
        let r = try repo("conf", ["Shop.xcodeproj/project.pbxproj": shop("", all: ""), "Shop/S.swift": "",
                                  "Settings/Shop.xcconfig": "// the app\nSDKROOT = iphoneos // the phone\nTARGETED_DEVICE_FAMILY = 2\n"])
        XCTAssertEqual(Layout(r, at: "HEAD", slug: "conf").platforms, ["ipados"])
    }

    func testAPackageIsCheckedByItsOwnTests() throws {
        let r = try repo("tides", ["Package.swift": "// swift-tools-version:6.0\n.testTarget(name: \"TidesTests\")", "Sources/Tides/Tide.swift": "", "Tests/TidesTests/TideTests.swift": "",
                                   "Example/Example.xcodeproj/project.pbxproj": shop()])
        let p = try Projects.adopt(r, "Tides")
        XCTAssertEqual(Checks.commands(p), [["name": "tests", "cmd": ["swift", "test"]]])
        XCTAssertEqual(Git.outOfScope(["Sources/Tides/New.swift", "Tests/TidesTests/NewTests.swift", "Package.swift", "LICENSE"], Experts.writeScope(p, "apple_engineering")), ["LICENSE"])
        XCTAssertEqual(p["policy"]["apple"], .null, "the example is not the app")

        // Its page showed three stations of an Xcode project that never ran.
        func steps() throws -> [[String]] { try AppState.platforms(p).map { $0["steps"].arr.map { "\($0["short"].s): \($0["result"].s)" } } }
        XCTAssertEqual(try steps(), [["tests: none"], ["tests: none"]])
        try DB.x("INSERT INTO evidence(ts,project,kind,check_name,target,result,summary) VALUES(1,'tides','command','tests','swift test','pass','5 passed, 0 failed, 0 skipped')")
        XCTAssertEqual(try steps(), [["tests: pass"], ["tests: pass"]])
    }

    func testAnAppInAFolderOfALargerRepository() throws {
        let r = try repo("everything", ["ios/Shop.xcodeproj/project.pbxproj": shop("TARGETED_DEVICE_FAMILY = \"1,2\";"), "ios/Shop/S.swift": "", "ios/Pods/Kit/K.swift": "", "shared/Core.swift": "",
                                        "android/Main.kt": "", "web/index.js": "", "Docs/start.md": ""])
        let p = try Projects.adopt(r, "Shop")
        XCTAssertEqual(Apple.xcproject(p).0, "ios/Shop.xcodeproj")
        XCTAssertEqual(Apple.xcproject(p).1, "Shop")
        XCTAssertEqual(Git.outOfScope(["ios/Shop/New.swift", "ios/Shop.xcodeproj/project.pbxproj", "shared/New.swift", "Docs/new.md", "ios/Pods/Kit/K.swift", "android/Main.kt", "web/index.js"],
                                      Experts.writeScope(p, "apple_engineering")), ["ios/Pods/Kit/K.swift", "android/Main.kt", "web/index.js"])
        XCTAssertEqual(p["platforms"].strings, ["ios", "ipados"])
    }

    /// With CocoaPods or packages beside the project, only the workspace builds the app.
    func testAWorkspaceIsBuiltInsteadOfItsProject() throws {
        func space(_ refs: [String]) -> String { "<Workspace version = \"1.0\">" + refs.map { "<FileRef location = \"group:\($0)\"></FileRef>" }.joined() + "</Workspace>" }
        let pods = try repo("pods", ["Shop.xcodeproj/project.pbxproj": shop(), "Shop/S.swift": "", "Podfile": "pod 'Kit'",
                                     "Shop.xcworkspace/contents.xcworkspacedata": space(["Shop.xcodeproj", "Pods/Pods.xcodeproj"])])
        let check = Projects.adoptCheck(pods, "Pods")
        XCTAssertTrue(check["notes"].strings.contains { $0.contains("pod install") }, "\(check["notes"])")
        let p = try Projects.adopt(pods, "Pods")
        XCTAssertEqual(Apple.container(p, "Shop.xcodeproj"), ["-workspace", "Shop.xcworkspace"])
        XCTAssertEqual(Apple.xcproject(p).0, "Shop.xcodeproj", "the targets are read from the project")

        let plain = try repo("plain", ["Shop.xcodeproj/project.pbxproj": shop(), "Shop/S.swift": "", "Shop.xcworkspace/contents.xcworkspacedata": space(["Shop.xcodeproj"]),
                                       "Shop.xcodeproj/project.xcworkspace/contents.xcworkspacedata": space(["Other.xcodeproj"])])
        XCTAssertEqual(Apple.container(try Projects.adopt(plain, "Plain"), "Shop.xcodeproj"), ["-project", "Shop.xcodeproj"])
    }

    func testTheSchemeOfTheApp() throws {
        let scheme = "Shop.xcodeproj/xcshareddata/xcschemes/", files = ["Shop.xcodeproj/project.pbxproj": shop(), "Shop/S.swift": ""]
        func picked(_ name: String, _ more: [String: String]) throws -> String { Apple.xcproject(try Projects.adopt(try repo(name, files.merging(more) { $1 }), name)).1 }
        XCTAssertEqual(try picked("many", [scheme + "Beta.xcscheme": "", scheme + "Shop.xcscheme": ""]), "Shop")
        XCTAssertEqual(try picked("other", [scheme + "Beta.xcscheme": "", scheme + "Nightly.xcscheme": ""]), "Beta")
        // Xcode makes a scheme for each target when none is shared. The project can have another name than its app.
        XCTAssertEqual(try picked("client", ["Shop.xcodeproj/project.pbxproj": project([("Kit", "framework", ""), ("Client", "app", ""), ("ClientTests", "tests", "")])]), "Client")
    }

    func testTheOwnerIsToldBeforeAndTheirPolicyStays() throws {
        let r = try repo("shop", ["Shop.xcodeproj/project.pbxproj": shop(tests: false), "Shop/S.swift": ""]), check = Projects.adoptCheck(r, "Shop"), notes = check["notes"].strings.joined(separator: "\n")
        for part in ["Shop.xcodeproj", "studio policy shop", "iOS Simulator", "no test target"] { XCTAssertTrue(notes.contains(part), "\(part) is missing in: \(notes)") }
        XCTAssertEqual(check["platforms"].strings, ["ios"])

        checkedGit(r, "branch", "-M", "main")
        _ = try Projects.adopt(r, "Shop")
        try DB.x("UPDATE projects SET policy=? WHERE slug='shop'", (["guidance": "Short names.", "write": ["Shop/Views/**"], "apple": ["scheme": "Nightly"]] as JSON).dump())
        try Projects.setProjectState("shop", "paused")
        _ = try Projects.delete("shop")
        let back = try Projects.adopt(r, "Shop", base: "main")["policy"]
        XCTAssertEqual(back["guidance"].s, "Short names.")
        XCTAssertEqual(back["write"].strings, ["Shop/Views/**"])
        XCTAssertEqual(back["apple"]["scheme"].s, "Nightly")
        XCTAssertEqual(back["base"].s, "main")
        XCTAssertEqual(back["apple"]["checks"][0].strings, ["ios-sim", "test"])
    }

    /// No Xcode project in the commit, and nothing to check the work with: said before the app is added, with what helps.
    func testARepositoryThatTheStudioCannotCheck() throws {
        let made = try repo("made", ["project.yml": "name: Shop", "Shop/S.swift": ""]), notes = Projects.adoptCheck(made, "Made")["notes"].strings.joined(separator: "\n")
        XCTAssertTrue(notes.contains("XcodeGen") && notes.contains("studio policy made --set"), notes)
        XCTAssertEqual(try Projects.adopt(made, "Made")["policy"]["checks"], .null)
        let broken = try repo("broken", ["Shop.xcodeproj/project.pbxproj": "<<<<<<< HEAD", "Shop/S.swift": ""]), p = try Projects.adopt(broken, "Broken")
        XCTAssertEqual(p["platforms"].strings, ["ios", "ipados"], "as before")
        XCTAssertEqual(Git.outOfScope(["Shop/S.swift"], Experts.writeScope(p, "apple_engineering")), [])
        let empty = try repo("empty", ["notes.txt": ""])
        XCTAssertTrue(Projects.adoptCheck(empty, "Empty")["notes"].strings.contains { $0.contains("cannot check") })
        XCTAssertEqual(Layout(empty, at: "HEAD", slug: "empty").policy, [:])
    }

    /// The agents are told where the files go. "Never edit project.pbxproj" holds for the studio's own projects, which take up new files by themselves.
    func testTheAgentsAreToldTheLayout() throws {
        let own = try Projects.new("Tiny Timer", parent: tmp, scaffold: false)
        XCTAssertTrue(Layout.hint(own).contains("add files under App/ or Tests/ and never edit project.pbxproj"), Layout.hint(own))
        let p = try Projects.adopt(try repo("shop", ["Shop.xcodeproj/project.pbxproj": shop(), "Shop/S.swift": ""]), "Shop")
        XCTAssertFalse(Layout.hint(p).contains("App/"), Layout.hint(p))
        XCTAssertTrue(Layout.hint(p).contains("takes up new files by itself"), Layout.hint(p))
        XCTAssertEqual(Proof.probeFile(p), "Shop/StudioProbe.swift")
        let old = try Projects.adopt(try repo("old", ["Shop.xcodeproj/project.pbxproj": shop(folders: false), "Shop/S.swift": ""]), "Old")
        XCTAssertTrue(Layout.hint(old).contains("has to be added to Shop.xcodeproj/project.pbxproj"), Layout.hint(old))
        XCTAssertEqual(Proof.probeFile(old), "")
        for s in Experts.builtInSpecialists { XCTAssertFalse(s.prompt.contains("App/"), "\(s.name) would say it for every app") }
    }
}
