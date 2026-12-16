// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import UIKit
import LocalAuthentication

/// Matches Apelin's DeviceOwnerCheck: a passcode-less device passes only
/// the precise LAError.passcodeNotSet result; every other failure denies.
@MainActor enum DevelopmentRootOwnerCheck {
    static var isForeground: Bool { UIApplication.shared.applicationState == .active }

    static func confirm() async -> Bool {
        guard isForeground else { return false }
        let context = LAContext()
        context.touchIDAuthenticationAllowableReuseDuration = 0
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return isForeground && error?.domain == LAError.errorDomain && error?.code == LAError.Code.passcodeNotSet.rawValue
        }
        do {
            let answer = try await context.evaluatePolicy(.deviceOwnerAuthentication,
                localizedReason: "批准刚才确认卡显示的这一次root命令。")
            return answer && isForeground
        } catch { return false }
    }
}
