#if canImport(SwiftUI)
import MinusEmailIOSUI

MinusEmailIOSUI.MinusEmailIOSApp.main()
#else
import Foundation

// The executable is an app only where SwiftUI exists. Elsewhere the logic
// target is what CI builds and tests; this keeps the package graph valid.
print("MinusEmailIOSApp is an Apple-platform app. Build and test MinusEmailIOS on this platform.")
#endif
