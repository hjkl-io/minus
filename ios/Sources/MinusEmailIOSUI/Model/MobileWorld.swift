import Foundation
import MinusEmailIOS

/// Which accounts the app is showing: the ones signed in, or the sample's
/// invented ones in their place. The sample is opened over the real
/// accounts, which stay signed in and at work behind it, and is thrown
/// away when it is left.
@MainActor
public final class MobileWorld: ObservableObject {
    public static let shared = MobileWorld()

    /// The sample's accounts, while the sample is open.
    @Published public private(set) var sample: MobileAccountsModel?

    /// The accounts on screen.
    public var accounts: MobileAccountsModel {
        sample ?? MobileAccountsModel.shared
    }

    public func enterSample() {
        guard sample == nil else { return }
        sample = MobileAccountsModel.sample()
    }

    public func leaveSample() {
        sample = nil
    }
}
