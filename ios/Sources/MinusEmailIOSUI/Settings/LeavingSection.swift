import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

/// The two ways out of an account, last on its page: signing out, which
/// leaves what a server keeps for it, and deleting it, which does not.
/// Each asks before it is done.
struct LeavingSection: View {
    @Environment(\.minusEmailPalette) private var palette
    @ObservedObject var account: MobileAppModel
    @State private var confirmSignOut = false
    @State private var confirmDelete = false

    var body: some View {
        Section {
            LeavingButton(title: "Sign out of this account") {
                confirmSignOut = true
            }
            .confirmationDialog(
                "Sign out of \(account.accountTitle)?",
                isPresented: $confirmSignOut,
                titleVisibility: .visible
            ) {
                Button("Sign out", role: .destructive) {
                    Task { await account.signOut() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Its mail kept on this \(Platform.deviceName) is removed. Nothing changes in Gmail, and the other accounts stay.")
            }
            LeavingButton(title: "Delete this account from Minus") {
                confirmDelete = true
            }
            .confirmationDialog(
                "Delete \(account.accountTitle) from Minus?",
                isPresented: $confirmDelete,
                titleVisibility: .visible
            ) {
                Button("Delete account", role: .destructive) {
                    Task { await account.deleteAccount() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(account.deletingExplained)
            }
            if let problem = account.errorMessage {
                Text(problem)
                    .minusEmailType(MinusEmailTypography.footnote)
                    .foregroundColor(palette.danger.color)
            }
        }
    }
}
