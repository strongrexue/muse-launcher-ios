import Foundation
import SwiftUI
import WebKit

@MainActor
final class AccountStore: ObservableObject {
    @Published private(set) var accounts: [Account] = []
    @Published var lastOpenedAccountID: UUID? {
        didSet { save() }
    }
    /// Login status by account id, from the `hatch_sess` cookie in that
    /// account's data store. Updated by `refreshLoginStatus`.
    @Published private(set) var loginStatus: [UUID: Bool] = [:]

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

    func updateAccount(_ account: Account, avatarText: String?, avatarImageData: Data?, tags: [String], proxy: ProxyConfig? = nil) {
        guard let idx = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        accounts[idx].avatarText = avatarText
        accounts[idx].avatarImageData = avatarImageData
        accounts[idx].tags = tags
        accounts[idx].proxy = proxy
        save()
    }

    func updateLastURL(_ accountID: UUID, url: String?) {
        guard let idx = accounts.firstIndex(where: { $0.id == accountID }),
              accounts[idx].lastURL != url else { return }
        accounts[idx].lastURL = url
        save()
    }

    func moveAccount(from source: IndexSet, to destination: Int) {
        accounts.move(fromOffsets: source, toOffset: destination)
        save()
    }

    /// Removes the account from the list. The WKWebsiteDataStore itself is
    /// removed later by the caller once its web view is closed, since removing
    /// a store that is still in use fails.
    func removeAccount(_ account: Account) {
        accounts.removeAll { $0.id == account.id }
        KeychainHelper.deleteProxyPassword(accountID: account.id)
        loginStatus.removeValue(forKey: account.id)
        if lastOpenedAccountID == account.id { lastOpenedAccountID = nil }
        save()
    }

    /// Login = the account's data store holds a `hatch_sess` cookie.
    /// Anonymous visits have no such cookie, so they are not misread as
    /// logged in. Runs off the main actor's cookie store callback.
    func refreshLoginStatus(for account: Account) {
        let store = WKWebsiteDataStore(forIdentifier: account.storeID)
        store.httpCookieStore.getAllCookies { [weak self] cookies in
            let loggedIn = cookies.contains { $0.name == "hatch_sess" }
            Task { @MainActor in
                self?.loginStatus[account.id] = loggedIn
            }
        }
    }

    func refreshAllLoginStatus() {
        for account in accounts { refreshLoginStatus(for: account) }
    }
}
