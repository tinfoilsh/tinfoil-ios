import UIKit

extension UIApplication {
    /// A sheet, cover or alert is shown over the app's own screens, or is
    /// still leaving.
    var isPresenting: Bool {
        connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).contains(where: \.isPresenting)
    }
}

extension UIWindow {
    var isPresenting: Bool { rootViewController?.presentedViewController != nil }
}
