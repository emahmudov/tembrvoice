import CryptoKit
import Foundation
import Testing
@testable import Tembr

@Suite struct DebugTokenTests {
    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("tembr-token-\(UUID().uuidString)/Tembr Dev", isDirectory: true)
    }

    private func note(_ object: String?, _ info: [String: String]?) -> Notification {
        Notification(name: Notification.Name("com.tembrvoice.debug.test"), object: object, userInfo: info)
    }

    private func mode(_ url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private func bytes(_ key: SymmetricKey?) -> Data? { key?.withUnsafeBytes { Data($0) } }

    @Test func aCommandWithoutTheTokenIsIgnored() {
        let key = SymmetricKey(size: .bits256)
        let other = SymmetricKey(size: .bits256)
        let good = DebugAuth.signature("state:listen", id: "a1", key: key)
        #expect(DebugAuth.command(from: note("state:listen", nil), key: key) == nil)
        #expect(DebugAuth.command(from: note("state:listen", ["id": "a1"]), key: key) == nil)
        #expect(DebugAuth.command(from: note("state:listen", ["id": "a1", "auth": ""]), key: key) == nil)
        #expect(DebugAuth.command(from: note("state:listen", ["id": "a1", "auth": String(repeating: "0", count: 64)]), key: key) == nil)
        #expect(DebugAuth.command(from: note("state:listen", ["id": "a1", "auth": DebugAuth.signature("state:listen", id: "a1", key: other)]), key: key) == nil)
        #expect(DebugAuth.command(from: note("start", ["id": "a1", "auth": good]), key: key) == nil)
        #expect(DebugAuth.command(from: note("state:listen", ["id": "b2", "auth": good]), key: key) == nil)
        #expect(DebugAuth.command(from: note("state:listen", ["auth": good]), key: key) == nil)
        let ok = DebugAuth.command(from: note("state:listen", ["id": "a1", "auth": good]), key: key)
        #expect(ok?.text == "state:listen" && ok?.id == "a1")
        let silent = DebugAuth.command(from: note("talkUp", ["auth": DebugAuth.signature("talkUp", id: nil, key: key)]), key: key)
        #expect(silent?.text == "talkUp" && silent?.id == nil)
    }

    @Test func theTokenFileIsPrivateAndNewOnEveryLaunch() throws {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let file = DebugToken.file(in: dir, channel: "sec")
        #expect(file.lastPathComponent == "debug-token-sec")
        #expect(DebugToken.file(in: dir, channel: nil).lastPathComponent == "debug-token")
        #expect(DebugToken.file(in: dir, channel: "../a b/c").lastPathComponent == "debug-token-___a_b_c")
        let first = try #require(DebugToken.create(at: file))
        #expect(mode(file) == 0o600)
        #expect(mode(dir) == 0o700)
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil)
        #expect(bytes(DebugToken.read(file)) == bytes(first))
        let second = try #require(DebugToken.create(at: file))
        #expect(bytes(second) != bytes(first))
        #expect(bytes(DebugToken.read(file)) == bytes(second))
        #expect(mode(file) == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["debug-token-sec"])
    }

    @Test func repliesAreSealedWithTheToken() throws {
        let key = SymmetricKey(size: .bits256)
        let reply = #"{"id":"a1","ok":true,"data":{"liveSource":"Salam"}}"#
        let sealed = try #require(DebugAuth.seal(reply, key: key))
        #expect(!sealed.contains("Salam"))
        #expect(DebugAuth.open(sealed, key: key) == reply)
        #expect(DebugAuth.open(sealed, key: SymmetricKey(size: .bits256)) == nil)
        #expect(DebugAuth.open(reply, key: key) == nil)
        var data = try #require(Data(base64Encoded: sealed))
        data[data.count / 2] ^= 1
        #expect(DebugAuth.open(data.base64EncodedString(), key: key) == nil)
    }

    @Test func hexRoundTrips() {
        let data = Data([0, 1, 0xab, 0xff])
        #expect(data.hexString == "0001abff")
        #expect(Data(hex: "0001abff") == data)
        #expect(Data(hex: "0001ABFF") == data)
        #expect(Data(hex: "abc") == nil)
        #expect(Data(hex: "zz") == nil)
        #expect(Data(hex: "+1") == nil)
    }
}
