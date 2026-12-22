import AppKit
import CryptoKit
import Foundation
import Testing
@testable import Tembr

final class FakePackage: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("not the driver".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor @Suite struct VirtualMicTests {
    @Test func pinnedPackageIsHTTPSAndAFullHash() {
        #expect(VirtualMicInstaller.packageURL.scheme == "https")
        #expect(VirtualMicInstaller.packageSHA256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil)
    }

    @Test func aPackageWithTheWrongHashIsNotInstalled() async throws {
        let pkg = FileManager.default.temporaryDirectory.appendingPathComponent(Brand.slug + "-mic/BlackHole2ch.pkg")
        try? FileManager.default.removeItem(at: pkg)
        let installer = VirtualMicInstaller()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakePackage.self]
        installer.session = URLSession(configuration: config)
        installer.install(verifyOnly: true)
        for _ in 0..<100 {
            if case .failed = installer.state { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(installer.state == .failed(L("安装包校验未通过，已中止安装")))
        #expect(!FileManager.default.fileExists(atPath: pkg.path))
    }

    private struct Install {
        var status: Int32
        var installer: [String]
        var restarted: Bool
        var leftovers: [String]
    }

    private func install(_ package: URL, sha256: String, appleScript: Bool = false, hasher: String = VirtualMicInstaller.hasher) throws -> Install {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("tembr-root-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let record = base.appendingPathComponent("installer.txt")
        let restarted = base.appendingPathComponent("restarted")
        let fake = base.appendingPathComponent("installer")
        try "#!/bin/sh\n/usr/bin/shasum -a 256 \"$2\" | /usr/bin/cut -d ' ' -f 1 > '\(record.path)'\necho \"$@\" >> '\(record.path)'\n"
            .write(to: fake, atomically: true, encoding: .utf8)
        chmod(fake.path, 0o755)
        let command = VirtualMicInstaller.installCommand(package: package.path, sha256: sha256, under: base.path,
                                                         installer: fake.path, then: "/usr/bin/touch '\(restarted.path)'", hasher: hasher)
        var status: Int32 = 0
        if appleScript {
            var error: NSDictionary?
            NSAppleScript(source: VirtualMicInstaller.appleScript(command, prompt: nil))?.executeAndReturnError(&error)
            status = Int32(error?[NSAppleScript.errorNumber] as? Int ?? 0)
        } else {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", command]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            status = p.terminationStatus
        }
        let lines = (try? String(contentsOf: record, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
        return Install(status: status, installer: lines, restarted: FileManager.default.fileExists(atPath: restarted.path),
                       leftovers: try FileManager.default.contentsOfDirectory(atPath: base.path).filter { $0.hasPrefix(Brand.slug + "-mic.") })
    }

    private func package(_ content: String, folder: String = "tembr-mic") throws -> (url: URL, sha256: String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tembr-pkg-\(UUID().uuidString)/\(folder)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("BlackHole2ch.pkg")
        try Data(content.utf8).write(to: url)
        return (url, SHA256.hash(data: Data(content.utf8)).map { String(format: "%02x", $0) }.joined())
    }

    @Test func theInstallerGetsOnlyTheCopyCheckedInsideTheRootFolder() throws {
        let pkg = try package("the driver")
        defer { try? FileManager.default.removeItem(at: pkg.url.deletingLastPathComponent().deletingLastPathComponent()) }
        let run = try install(pkg.url, sha256: pkg.sha256)
        #expect(run.status == 0)
        #expect(run.installer.first == pkg.sha256)
        let args = run.installer.last?.split(separator: " ").map(String.init) ?? []
        #expect(args.count == 4 && args[0] == "-pkg" && args[2] == "-target" && args[3] == "/")
        #expect(args.count > 1 && args[1] != pkg.url.path && args[1].hasSuffix("/BlackHole2ch.pkg"))
        #expect(args.count > 1 && args[1].contains("/" + Brand.slug + "-mic."))
        #expect(run.restarted)
        #expect(run.leftovers.isEmpty)
    }

    @Test func aPackageSwappedAfterTheDownloadCheckIsNotInstalled() throws {
        let pkg = try package("the driver")
        defer { try? FileManager.default.removeItem(at: pkg.url.deletingLastPathComponent().deletingLastPathComponent()) }
        try Data("something else".utf8).write(to: pkg.url)
        let run = try install(pkg.url, sha256: pkg.sha256)
        #expect(run.status == Int32(VirtualMicInstaller.checkFailed))
        #expect(run.installer.isEmpty)
        #expect(!run.restarted)
        #expect(run.leftovers.isEmpty)
    }

    @Test func pathsWithQuotesAndSpacesSurviveTheShellAndAppleScript() throws {
        let pkg = try package("the driver", folder: "it's a \"mic\" folder")
        defer { try? FileManager.default.removeItem(at: pkg.url.deletingLastPathComponent().deletingLastPathComponent()) }
        let shell = try install(pkg.url, sha256: pkg.sha256)
        #expect(shell.status == 0 && shell.installer.first == pkg.sha256 && shell.restarted)
        let script = try install(pkg.url, sha256: pkg.sha256, appleScript: true)
        #expect(script.status == 0 && script.installer.first == pkg.sha256 && script.restarted)
        let wrong = try install(pkg.url, sha256: String(repeating: "0", count: 64), appleScript: true)
        #expect(wrong.status == Int32(VirtualMicInstaller.checkFailed) && wrong.installer.isEmpty)
    }

    @Test func withoutTheSystemHasherTheCheckFallsBackToShasum() throws {
        let pkg = try package("the driver")
        defer { try? FileManager.default.removeItem(at: pkg.url.deletingLastPathComponent().deletingLastPathComponent()) }
        #expect(FileManager.default.isExecutableFile(atPath: VirtualMicInstaller.hasher))
        let fallback = try install(pkg.url, sha256: pkg.sha256, hasher: "/nonexistent/sha256")
        #expect(fallback.status == 0 && fallback.installer.first == pkg.sha256 && fallback.restarted)
        let wrong = try install(pkg.url, sha256: String(repeating: "0", count: 64), hasher: "/nonexistent/sha256")
        #expect(wrong.status == Int32(VirtualMicInstaller.checkFailed) && wrong.installer.isEmpty && !wrong.restarted)
        #expect(!VirtualMicInstaller.installCommand(package: "/x.pkg", sha256: "ab").contains("shasum -a 256 -c"))
    }

    @Test func theAdminPromptNamesThePackage() {
        let script = VirtualMicInstaller.appleScript("/usr/bin/true", prompt: VirtualMicInstaller.installPrompt)
        #expect(script.hasPrefix("do shell script \"/usr/bin/true\" with prompt \""))
        #expect(script.hasSuffix("with administrator privileges"))
        #expect(VirtualMicInstaller.installPrompt.contains("BlackHole 2ch"))
        #expect(VirtualMicInstaller.installCommand(package: "/x.pkg", sha256: "ab").hasPrefix("/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/sh -c "))
        #expect(VirtualMicInstaller.installCommand(package: "/x.pkg", sha256: "ab").contains("/private/var/tmp/" + Brand.slug + "-mic.XXXXXX"))
    }
}
