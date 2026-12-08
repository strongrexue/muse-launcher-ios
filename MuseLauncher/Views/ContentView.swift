import SwiftUI

struct ContentView: View {
    @ObservedObject var accountStore: AccountStore
    @ObservedObject var settings: AppSettings

    private var selectedID: UUID? {
        if let id = accountStore.lastOpenedAccountID,
           accountStore.accounts.contains(where: { $0.id == id }) {
            return id
        }
        return accountStore.accounts.first?.id
    }

    var body: some View {
        NavigationStack {
            Group {
                if let id = selectedID {
                    BrowserView(accountStore: accountStore, settings: settings, accountID: id)
                } else {
                    ProgressView()
                }
            }
        }
        .onAppear(perform: ensureAccount)
        .onChange(of: accountStore.accounts.isEmpty) { _, _ in ensureAccount() }
    }

    private func ensureAccount() {
        if accountStore.accounts.isEmpty {
            let first = accountStore.addAccount(name: "账号 1")
            accountStore.lastOpenedAccountID = first.id
        } else if selectedID == nil {
            accountStore.lastOpenedAccountID = accountStore.accounts[0].id
        }
    }
}
