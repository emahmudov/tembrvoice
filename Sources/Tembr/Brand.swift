import Foundation

enum Brand {
    static let name = "Tembr"
    static let slug = "tembr"
    static let domain = "com.tembrvoice"
    static let envPrefix = "TEMBR_"

    static func label(_ suffix: String) -> String { domain + "." + suffix }

    static func env(_ key: String) -> String? { ProcessInfo.processInfo.environment[envPrefix + key] }
}
