import SwiftUI
import WebKit

/// Full-screen browser. The launcher's own top and bottom bars are gone.
/// Account management lives in the left glass drawer (swipe right from
/// the left edge to open).
/// New account -> https://muse.ai/ (the login page for an empty store).
/// Existing account -> its last page, restored from `Account.lastURL`.
///
/// Safe area: the web view does NOT ignore the top safe area. The old
/// `.ignoresSafeArea()` pushed Muse's own top bar under the iOS status
/// bar, so the top of the page was cut off. The drawer dim layer still
/// covers the whole screen; the drawer itself sits below the status bar
/// via its own top padding.
///
/// Switching: one WKWebView per account is kept alive in WebViewPool.
/// Switching is a show/hide, not a rebuild + reload, so it is instant
/// and keeps scroll position and in-progress work. (Old code used
/// `.id(account.storeID)` on a single WebViewContainer, which recreated
/// and reloaded the whole page on every switch.)
struct BrowserView: View {
    @ObservedObject var accountStore: AccountStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var webViewPool: WebViewPool
    let accountID: UUID

    @StateObject private var dictation = DictationManager()
    @State private var showDictation = false
    @State private var showCamera = false
    @State private var keyboardVisible = false
    @State private var showDrawer = false
    @State private var toast: String?
    @State private var accountToDelete: Account?
    @State private var showDeleteConfirm = false
    @State private var configAccount: Account?
    @State private var showGlobalSettings = false

    private var account: Account? {
        accountStore.accounts.first { $0.id == accountID }
    }

    var body: some View {
        Group {
            if let account {
                ZStack(alignment: .leading) {
                    PooledWebView(
                        pool: webViewPool,
                        account: account,
                        onURLChange: { id, url in
                            accountStore.updateLastURL(id, url: url)
                            if url.contains("muse.ai") {
                                accountStore.refreshLoginStatus(for: account)
                            }
                        },
                        onDownload: { message in showToast(message) }
                    )
                    // No .ignoresSafeArea() here: top safe area is respected.

                    // Native dictation button. The web mic button never
                    // appears in WKWebView (webkitSpeechRecognition is a
                    // dead end there), so this is the voice input: a glass
                    // mic at the bottom-right, above Muse's bottom tab bar.
                    // Hidden while the keyboard is up (the user is typing,
                    // and the web send button is in that corner) and while
                    // the drawer is open.
                    if !showDrawer && !keyboardVisible {
                        VStack {
                            Spacer()
                            HStack {
                                Spacer()
                                VStack(spacing: 12) {
                                    // Native camera: WKWebView's Take Photo
                                    // still crashes on this phone, so this
                                    // opens the camera directly and saves
                                    // to the Photo Library (attach via +).
                                    Button {
                                        if UIImagePickerController.isSourceTypeAvailable(.camera) {
                                            showCamera = true
                                        } else {
                                            showToast("这台设备没有相机")
                                        }
                                    } label: {
                                        Image(systemName: "camera.fill")
                                            .font(.title3)
                                            .frame(width: 52, height: 52)
                                            .background(.ultraThinMaterial, in: Circle())
                                            .overlay(Circle().stroke(Color.primary.opacity(0.15), lineWidth: 1))
                                    }
                                    .buttonStyle(.plain)
                                    Button {
                                        dictation.setLocale(settings.language == .en ? Locale(identifier: "en-US") : Locale(identifier: "zh-Hans"))
                                        showDictation = true
                                        Task { await dictation.start() }
                                    } label: {
                                        Image(systemName: "mic.fill")
                                            .font(.title3)
                                            .frame(width: 52, height: 52)
                                            .background(.ultraThinMaterial, in: Circle())
                                            .overlay(Circle().stroke(Color.primary.opacity(0.15), lineWidth: 1))
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.trailing, 16)
                                .padding(.bottom, 110)
                            }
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
        .sheet(isPresented: $showCamera) {
            NativeCameraPicker { success, message in
                showCamera = false
                if success, !message.isEmpty { showToast(message) }
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showDictation, onDismiss: {
            if dictation.isRecording { dictation.stop() }
        }) {
            DictationSheet(dictation: dictation) { text in
                webViewPool.insertText(text, for: accountID) { inserted in
                    if inserted {
                        showToast("已插入到输入框")
                    } else {
                        UIPasteboard.general.string = text
                        showToast("没找到输入框，已复制，粘贴过去就行")
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardVisible = false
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
        .onChange(of: account?.proxy) { _, _ in
            // Proxy changed: drop the cached view so the next render
            // recreates it with the new proxy (WebKit only applies a
            // proxy to content processes created after the write).
            webViewPool.remove(for: accountID)
        }
    }

    private func deleteAccount(_ target: Account) {
        accountToDelete = nil
        let storeID = target.storeID
        webViewPool.remove(for: target.id)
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
