// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import ApelinCore

/// App-side equivalent of Apelin's DataFolder.app, resolved for this bundle's bootstrap.
/// This namespace is compiled only into Minis, not into the worker package.
extension DataFolder {
    static var app: DataFolder {
        DataFolder(home: RoothideRoot.mobileHome(for: Bundle.main.bundlePath))
    }
}
