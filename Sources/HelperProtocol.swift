import Foundation

enum HelperConstants {
    static let appBundleID = "com.filipbukovina.DisableSleep"
    static let helperBundleID = "com.filipbukovina.DisableSleep.helper"
    static let machServiceName = "com.filipbukovina.DisableSleep.helper"
    static let daemonPlistName = "com.filipbukovina.DisableSleep.helper.plist"
    static let teamID = "C2U9S337H8"

    static let clientRequirement =
        "identifier \"\(appBundleID)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\""

    static let helperRequirement =
        "identifier \"\(helperBundleID)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\""
}

@objc(DisableSleepHelperProtocol)
protocol DisableSleepHelperProtocol {
    func setSleepDisabled(_ disabled: Bool, clientPID: Int32, withReply reply: @escaping @Sendable (Bool, String?) -> Void)
    func ping(withReply reply: @escaping @Sendable (Bool) -> Void)
}
