import Foundation
import SwiftUI

@MainActor
final class AccountStore: ObservableObject {
    @Published private(set) var accounts: [Account] = []
    @Published var lastOpenedAccountID: UUID? {
        didSet { save() }
    }

    private let defaultsKey = "MuseLauncher.accounts.v1"
    private let lastKey = "MuseLauncher.lastAccount.v1"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    private func load() {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([Account].self, from: data) else {
            accounts = []
            return
        }
        accounts = decoded
        if let uuidString = defaults.string(forKey: lastKey) {
            lastOpenedAccountID = UUID(uuidString: uuidString)
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(accounts) {
            defaults.set(data, forKey: defaultsKey)
        }
        if let id = lastOpenedAccountID {
            defaults.set(id.uuidString, forKey: lastKey)
        } else {
            defaults.removeObject(forKey: lastKey)
        }
    }

    func addAccount(name: String) -> Account {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let account = Account(name: trimmed.isEmpty ? "新账号" : trimmed)
        accounts.append(account)
        save()
        return account
    }

    func renameAccount(_ account: Account, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        accounts[idx].name = trimmed
        save()
    }

    /// Removes the account from the list. The WKWebsiteDataStore itself is
    /// removed later by the caller once its web view is closed, since removing
    /// a store that is still in use fails.
    func removeAccount(_ account: Account) {
        accounts.removeAll { $0.id == account.id }
        if lastOpenedAccountID == account.id { lastOpenedAccountID = nil }
        save()
    }
}
