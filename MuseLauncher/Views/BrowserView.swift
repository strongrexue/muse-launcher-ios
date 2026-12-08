import SwiftUI
import WebKit

struct BrowserView: View {
    @ObservedObject var accountStore: AccountStore
    let accountID: UUID

    @State private var isLoading = false
    @State private var canGoBack = false
    @State private var canGoForward = false
    @State private var currentURLString = ""
    @State private var addressText = ""
    @State private var navigateRequest: WebNavigationRequest?
    @State private var refreshToken = 0
    @State private var goBackToken = 0
    @State private var goForwardToken = 0
    @State private var showAccountList = false
    @State private var toast: String?
    @State private var accountToDelete: Account?
    @State private var showDeleteConfirm = false

    /**
     * Source of truth: the account's stable storeID.
     * WebViewContainer is keyed by it so switching accounts tears down the
     * old WKWebView and creates a new one with a different data store.
     */
    private var account: Account? {
        accountStore.accounts.first { $0.id == accountID }
    }

    var body: some View {
        Group {
            if let account {
                webContent(account: account)
            } else {
                ContentUnavailableView("账号不存在", systemImage: "person.crop.circle.badge.questionmark")
            }
        }
        .navigationBarHidden(true)
        .sheet(isPresented: $showAccountList) {
            NavigationStack {
                AccountListView(
                    accountStore: accountStore,
                    currentAccountID: accountID,
                    onSelect: { selected in
                        showAccountList = false
                        if selected.id != accountID {
                            accountStore.lastOpenedAccountID = selected.id
                        }
                    },
                    onRequestDelete: { target in
                        accountToDelete = target
                        showDeleteConfirm = true
                    }
                )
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
    }

    @ViewBuilder
    private func webContent(account: Account) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    showAccountList = true
                } label: {
                    Image(systemName: "person.circle")
                        .font(.system(size: 20))
                }
                .modifier(GlassButtonCompat())
                .frame(width: 40, height: 40)

                HStack(spacing: 6) {
                    TextField("搜索或输入网址", text: $addressText)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .keyboardType(.URL)
                        .onSubmit { submitAddress() }
                    if isLoading {
                        ProgressView()
                            .frame(width: 18, height: 18)
                    } else {
                        Button {
                            refreshToken += 1
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .modifier(GlassButtonCompat())
                        .frame(width: 36, height: 36)
                    }
                }

                Menu {
                    Button("新建账号") {
                        let new = accountStore.addAccount(name: "新账号 \(accountStore.accounts.count + 1)")
                        accountStore.lastOpenedAccountID = new.id
                        showAccountList = false
                    }
                    Button("管理账号…") { showAccountList = true }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 20))
                }
                .modifier(GlassButtonCompat())
                .frame(width: 40, height: 40)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            WebViewContainer(
                storeID: account.storeID,
                startURL: URL(string: "https://muse.ai/")!,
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
            .onChange(of: currentURLString) { _, newValue in
                if !newValue.isEmpty { addressText = newValue }
            }

            HStack(spacing: 24) {
                Button { goBackToken += 1 } label: {
                    Image(systemName: "chevron.left")
                }
                .modifier(GlassButtonCompat())
                .disabled(!canGoBack)

                Button { goForwardToken += 1 } label: {
                    Image(systemName: "chevron.right")
                }
                .modifier(GlassButtonCompat())
                .disabled(!canGoForward)

                Spacer()

                Text(account.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer()

                Button { showAccountList = true } label: {
                    Image(systemName: "rectangle.on.rectangle")
                }
                .modifier(GlassButtonCompat())
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        }
    }

    private func submitAddress() {
        let text = addressText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        navigateRequest = WebNavigationRequest(urlString: text)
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
