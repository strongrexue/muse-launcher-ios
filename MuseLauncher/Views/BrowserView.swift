import SwiftUI
import WebKit

/// Full-screen browser. The launcher's own top and bottom bars are gone:
/// the web page fills the screen, and account management lives in the
/// left glass drawer (swipe right from the left edge to open).
/// New account -> https://muse.ai/ (the login page for an empty store).
/// Existing account -> its last page, restored from `Account.lastURL`.
struct BrowserView: View {
    @ObservedObject var accountStore: AccountStore
    @ObservedObject var settings: AppSettings
    let accountID: UUID

    @State private var isLoading = false
    @State private var canGoBack = false
    @State private var canGoForward = false
    @State private var currentURLString = ""
    @State private var navigateRequest: WebNavigationRequest?
    @State private var refreshToken = 0
    @State private var goBackToken = 0
    @State private var goForwardToken = 0
    @State private var showDrawer = false
    @State private var toast: String?
    @State private var accountToDelete: Account?
    @State private var showDeleteConfirm = false
    @State private var configAccount: Account?
    @State private var showGlobalSettings = false

    private var account: Account? {
        accountStore.accounts.first { $0.id == accountID }
    }

    private var startURL: URL {
        if let last = account?.lastURL, let url = URL(string: last), url.scheme != nil {
            return url
        }
        return URL(string: "https://muse.ai/")!
    }

    var body: some View {
        Group {
            if let account {
                ZStack(alignment: .leading) {
                    WebViewContainer(
                        storeID: account.storeID,
                        startURL: startURL,
                        isLoading: $isLoading,
                        canGoBack: $canGoBack,
                        canGoForward: $canGoForward,
                        currentURLString: $currentURLString,
                        navigateRequest: $navigateRequest,
                        refreshToken: $refreshToken,
                        goBackToken: $goBackToken,
                        goForwardToken: $goForwardToken,
                        onDownload: { message in showToast(message) }
                    )
                    .id(account.storeID)
                    .ignoresSafeArea()
                    .onChange(of: currentURLString) { _, newValue in
                        guard !newValue.isEmpty else { return }
                        accountStore.updateLastURL(accountID, url: newValue)
                        if newValue.contains("muse.ai") {
                            accountStore.refreshLoginStatus(for: account)
                        }
                    }

                    // Left-edge drag zone: swipe right to open the drawer.
                    // Muse is a SPA and rarely pushes WK back/forward history,
                    // so in practice this does not fight web back navigation.
                    if !showDrawer {
                        Color.clear
                            .frame(width: 24)
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 12)
                                    .onEnded { value in
                                        if value.translation.width > 40 {
                                            withAnimation(.easeOut(duration: 0.25)) {
                                                showDrawer = true
                                            }
                                        }
                                    }
                            )
                    }

                    if showDrawer {
                        Color.black.opacity(0.25)
                            .ignoresSafeArea()
                            .onTapGesture {
                                withAnimation(.easeOut(duration: 0.25)) {
                                    showDrawer = false
                                }
                            }
                        AccountDrawerView(
                            accountStore: accountStore,
                            settings: settings,
                            currentAccountID: accountID,
                            onSelect: { selected in
                                showDrawer = false
                                if selected.id != accountID {
                                    accountStore.lastOpenedAccountID = selected.id
                                }
                            },
                            onRequestDelete: { target in
                                accountToDelete = target
                                showDeleteConfirm = true
                            },
                            onConfigure: { target in
                                configAccount = target
                            },
                            onAddAccount: {
                                let new = accountStore.addAccount(name: "新账号 \(accountStore.accounts.count + 1)")
                                accountStore.lastOpenedAccountID = new.id
                                showDrawer = false
                            },
                            onShowGlobalSettings: { showGlobalSettings = true },
                            onGoBack: { goBackToken += 1 },
                            onGoForward: { goForwardToken += 1 },
                            onRefresh: { refreshToken += 1 },
                            canGoBack: canGoBack,
                            canGoForward: canGoForward,
                            onSubmitAddress: { text in
                                navigateRequest = WebNavigationRequest(urlString: text)
                            },
                            onClose: {
                                withAnimation(.easeOut(duration: 0.25)) {
                                    showDrawer = false
                                }
                            }
                        )
                        .gesture(
                            DragGesture(minimumDistance: 12)
                                .onEnded { value in
                                    if value.translation.width < -40 {
                                        withAnimation(.easeOut(duration: 0.25)) {
                                            showDrawer = false
                                        }
                                    }
                                }
                        )
                        .transition(.move(edge: .leading))
                    }
                }
            } else {
                ContentUnavailableView("账号不存在", systemImage: "person.crop.circle.badge.questionmark")
            }
        }
        .navigationBarHidden(true)
        .sheet(item: $configAccount) { target in
            NavigationStack {
                AccountConfigView(accountStore: accountStore, account: target)
            }
        }
        .sheet(isPresented: $showGlobalSettings) {
            NavigationStack {
                GlobalSettingsView(settings: settings)
            }
        }
        .alert("删除账号", isPresented: $showDeleteConfirm, presenting: accountToDelete) { target in
            Button("删除", role: .destructive) {
                deleteAccount(target)
            }
            Button("取消", role: .cancel) { accountToDelete = nil }
        } message: { target in
            Text("删除「\(target.name)」及其登录数据？此操作不可撤销。")
        }
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast)
                    .font(.footnote)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.75), in: Capsule())
                    .foregroundStyle(.white)
                    .padding(.bottom, 20)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut, value: toast)
        .onAppear { accountStore.refreshAllLoginStatus() }
    }

    private func deleteAccount(_ target: Account) {
        accountToDelete = nil
        let storeID = target.storeID
        accountStore.removeAccount(target)
        WebViewContainer.removeStore(for: storeID) { error in
            if error != nil {
                DispatchQueue.main.async { showToast("账号已删除，但清理浏览器数据失败") }
            }
        }
        if accountStore.accounts.isEmpty {
            let new = accountStore.addAccount(name: "账号 1")
            accountStore.lastOpenedAccountID = new.id
        } else if accountStore.lastOpenedAccountID == nil {
            accountStore.lastOpenedAccountID = accountStore.accounts[0].id
        }
    }

    private func showToast(_ message: String) {
        toast = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if toast == message { toast = nil }
        }
    }
}
