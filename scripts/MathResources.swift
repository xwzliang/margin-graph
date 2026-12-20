import Foundation

// Compiled in SwiftMath only for macOS app packaging. Xcode handles
// Bundle.module for iPhone and iPad, and SwiftPM handles standalone tests.
extension Foundation.Bundle {
    static let module: Bundle = {
        let directory = Bundle.main.resourceURL ?? Bundle.main.bundleURL
        guard let bundle = Bundle(url: directory.appendingPathComponent("SwiftMath_SwiftMath.bundle")) else {
            fatalError("Missing bundled math fonts")
        }
        return bundle
    }()
}
