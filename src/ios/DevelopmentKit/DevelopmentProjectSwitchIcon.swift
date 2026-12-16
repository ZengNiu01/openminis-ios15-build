import SwiftUI
import UIKit

struct DevelopmentProjectSwitchIcon: View {
    let project: DevelopmentProject?
    @ViewBuilder var body: some View {
        if let project {
            if let bytes = project.iconPNGBase64.flatMap { Data(base64Encoded: $0) }, let image = UIImage(data: bytes) {
                Image(uiImage: image).resizable().scaledToFit().frame(width: 25, height: 25)
                    .clipShape(RoundedRectangle(cornerRadius: 5.5))
            } else if let icon = Self.appIcon {
                Image(uiImage: icon).resizable().scaledToFit().frame(width: 25, height: 25)
                    .clipShape(RoundedRectangle(cornerRadius: 5.5))
            } else {
                Image(systemName: "app.fill").frame(width: 25, height: 25)
            }
        } else { Image(systemName: "folder") }
    }
    private static var appIcon: UIImage? {
        let info = Bundle.main.infoDictionary
        let icons = info?["CFBundleIcons"] as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        let names = primary?["CFBundleIconFiles"] as? [String] ?? []
        for name in names.reversed() { if let image = UIImage(named: name) { return image } }
        return UIImage(named: "AppIcon60x60") ?? UIImage(named: "AppIcon")
    }
}
