import AuthenticationServices
import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

/// Shown while Google refuses the account's sign-in. Mail already on the
/// phone stays readable; signing in again keeps it, and the drafts.
struct ReconnectNotice: View {
    @EnvironmentObject private var model: MobileAppModel
    @Environment(\.minusEmailPalette) private var palette
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

    var body: some View {
        VStack(alignment: .leading, spacing: MinusEmailSpacing.sm) {
            Text("Google sign-in has expired")
                .minusEmailType(MinusEmailTypography.headline)
                .foregroundColor(palette.textPrimary.color)
            Text("New mail will not arrive and messages will not send until you sign in with Google again. Your mail and drafts stay on this phone.")
                .minusEmailType(MinusEmailTypography.footnote)
                .foregroundColor(palette.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                Task {
                    await model.reconnect { url in
                        try await webAuthenticationSession.authenticate(
                            using: url,
                            callbackURLScheme: model.signInCallbackScheme
                        )
                    }
                }
            } label: {
                Text(model.isReconnecting ? "Waiting for Google…" : "Reconnect")
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.isReconnecting)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
