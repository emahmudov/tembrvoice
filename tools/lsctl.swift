import CryptoKit
import Foundation

var args = Array(CommandLine.arguments.dropFirst())
var json = false, noReply = false, release = false, timeout: Double?, waitExpr: String?
while let a = args.first, a.hasPrefix("--") {
    args.removeFirst()
    switch a {
    case "--json": json = true
    case "--no-reply": noReply = true
    case "--release": release = true
    case "--timeout": timeout = Double(args.isEmpty ? "" : args.removeFirst())
    case "--wait": waitExpr = args.isEmpty ? nil : args.removeFirst(); if waitExpr == nil { exit(64) }
    default: FileHandle.standardError.write("lsctl: unknown option \(a)\n".data(using: .utf8)!); exit(64)
    }
}
let cmd = args.joined(separator: " ")
let limit = timeout ?? (waitExpr == nil ? 3 : 10)
if cmd.isEmpty && waitExpr == nil { FileHandle.standardError.write("usage: lsctl [--json] [--release] [--timeout s] [--wait expr] <command>\n".data(using: .utf8)!); exit(64) }

let rawChannel = ProcessInfo.processInfo.environment["TEMBR_DEBUG_CHANNEL"] ?? ""
let name = "com.tembrvoice.debug" + (rawChannel.isEmpty ? "" : "." + rawChannel)
let center = DistributedNotificationCenter.default()

let suffix = rawChannel.isEmpty ? "" : "-" + String(rawChannel.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") ? $0 : "_" })
let tokenFile = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent(release ? "Tembr" : "Tembr Dev").appendingPathComponent("debug-token" + suffix)

func bytes(hex: String) -> Data? {
    guard hex.count % 2 == 0, hex.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
    var out = Data()
    var i = hex.startIndex
    while i < hex.endIndex {
        let next = hex.index(i, offsetBy: 2)
        guard let byte = UInt8(hex[i..<next], radix: 16) else { return nil }
        out.append(byte)
        i = next
    }
    return out
}

guard let tokenText = try? String(contentsOf: tokenFile, encoding: .utf8),
      let tokenBytes = bytes(hex: tokenText.trimmingCharacters(in: .whitespacesAndNewlines)), tokenBytes.count == 32 else {
    FileHandle.standardError.write("lsctl: no token in \(tokenFile.path) (start the app first; for a release build with the debug default on, add --release)\n".data(using: .utf8)!)
    exit(2)
}
let key = SymmetricKey(data: tokenBytes)

func signature(_ cmd: String, id: String?) -> String {
    Data(HMAC<SHA256>.authenticationCode(for: Data("command\n\(id ?? "")\n\(cmd)".utf8), using: key))
        .map { String(format: "%02x", $0) }.joined()
}

var replies: [String: [String: Any]] = [:]
let observer = center.addObserver(forName: Notification.Name(name + ".reply"), object: nil, queue: nil) { note in
    guard let sealed = note.object as? String, let data = Data(base64Encoded: sealed),
          let box = try? ChaChaPoly.SealedBox(combined: data), let d = try? ChaChaPoly.open(box, using: key),
          let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let id = o["id"] as? String else { return }
    replies[id] = o
}

func send(_ cmd: String, limit: Double) -> [String: Any]? {
    let id = String(UUID().uuidString.prefix(8)).lowercased()
    center.postNotificationName(Notification.Name(name), object: cmd, userInfo: ["id": id, "auth": signature(cmd, id: id)], deliverImmediately: true)
    let end = Date().addingTimeInterval(limit)
    while replies[id] == nil, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    return replies.removeValue(forKey: id)
}

func jsonText(_ v: Any) -> String {
    if let s = v as? String { return s }
    guard JSONSerialization.isValidJSONObject(["v": v]),
          let d = try? JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed]) else { return "\(v)" }
    return String(decoding: d, as: UTF8.self)
}

func exitCode(_ r: [String: Any]) -> Int32 {
    if r["ok"] as? Bool == true { return 0 }
    return (r["error"] as? [String: Any])?["code"] as? String == "unknown_command" ? 3 : 1
}

func holds(_ expr: String, in state: [String: Any]) -> Bool {
    let ops = ["==", "!=", ">=", "<=", ">", "<"]
    guard let op = ops.first(where: { expr.contains($0) }) else { return false }
    let sides = expr.components(separatedBy: op).map { $0.trimmingCharacters(in: .whitespaces) }
    guard sides.count == 2 else { return false }
    var v: Any? = state
    for k in sides[0].split(separator: ".") { v = (v as? [String: Any])?[String(k)] }
    guard let v else { return false }
    let want = sides[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
    if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), let w = Double(want) {
        let x = n.doubleValue
        switch op { case "==": return x == w; case "!=": return x != w; case ">": return x > w
        case "<": return x < w; case ">=": return x >= w; default: return x <= w }
    }
    let s = (v as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() ? ($0.boolValue ? "true" : "false") : $0.stringValue }
        ?? (v as? String) ?? jsonText(v)
    switch op { case "==": return s == want; case "!=": return s != want; default: return false }
}

if noReply {
    center.postNotificationName(Notification.Name(name), object: cmd, userInfo: ["auth": signature(cmd, id: nil)], deliverImmediately: true)
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    exit(0)
}

if !cmd.isEmpty {
    guard let r = send(cmd, limit: limit) else {
        FileHandle.standardError.write("lsctl: no reply in \(limit) s (is the app running with debug control on? channel \(name), token \(tokenFile.path))\n".data(using: .utf8)!)
        exit(2)
    }
    if json { print(jsonText(r)) } else {
        for l in r["log"] as? [String] ?? [] { FileHandle.standardError.write((l + "\n").data(using: .utf8)!) }
        if let d = r["data"] { print(jsonText(d)) }
        if let e = r["error"] as? [String: Any] { FileHandle.standardError.write("lsctl: \(e["code"] ?? "") \(e["message"] ?? "")\n".data(using: .utf8)!) }
    }
    if exitCode(r) != 0 || waitExpr == nil { exit(exitCode(r)) }
}

if let waitExpr {
    let section = String(waitExpr.trimmingCharacters(in: .whitespaces).prefix { $0 != "." && $0 != " " && !"=!<>".contains($0) })
    let end = Date().addingTimeInterval(limit)
    var last: [String: Any]?
    repeat {
        if let r = send("state:\(section)", limit: min(2, max(0.1, end.timeIntervalSinceNow))) {
            if r["ok"] as? Bool != true { FileHandle.standardError.write("lsctl: \(jsonText(r["error"] ?? ""))\n".data(using: .utf8)!); exit(64) }
            last = r["data"] as? [String: Any]
            if let last, holds(waitExpr, in: last) { exit(0) }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    } while Date() < end
    var v: Any? = last
    for k in waitExpr.split(whereSeparator: { " =!<>".contains($0) }).first?.split(separator: ".") ?? [] { v = (v as? [String: Any])?[String(k)] }
    FileHandle.standardError.write("lsctl: still not \(waitExpr) after \(limit) s (now \(last == nil ? "no reply" : jsonText(v ?? "missing")))\n".data(using: .utf8)!)
    exit(2)
}
_ = observer
