import SwiftUI

/// Slim native top bar, replacing the left drawer as the account
/// management entry. It sits below the status bar and ABOVE the
/// WKWebView, so the web page (including muse.ai's own header with the
/// call/gift icons) is pushed down below it and nothing overlaps.
/// It is part of the app chrome, not the web page, so it shows on ALL
/// pages (chat, Spaces, settings, everywhere the web view goes).
///
/// Height is ADAPTIVE, never a fixed number: the bar has no
/// .frame(height:) anywhere. Its height is the content height (32pt
/// avatar + 6pt vertical padding on each side) plus the device's
/// top safe-area inset, which the system supplies per model — notch,
/// Dynamic Island and Home-button iPhones all differ, and the glass
/// background extends up behind the status bar via
/// ignoresSafeAreaEdges: .top, so the total visual height is
/// safeAreaInsets.top + content height, computed by the system.
/// Text uses scalable fonts (.subheadline / .caption2) with a single
/// line and tail truncation, so wider Dynamic Type sizes and narrower
/// screens compress the name instead of breaking the layout.
///
/// Contents, lean: current account avatar (tap opens the account
/// sheet) with green login dot, account name, a small quota pill
/// (the single-bar % text, hidden when there is no quota data yet),
/// and a settings gear (opens Global Settings). No extra buttons.
/// Glass follows the repo's existing pattern (.ultraThinMaterial,
/// same as the drawer used); there is no GlassConfig type in this
/// codebase.
struct AccountTopBar: View {
    let account: Account
    @ObservedObject var accountStore: AccountStore
    @ObservedObject var quotaStore: QuotaStore
    let onAvatarTap: () -> Void
    let onShowGlobalSettings: () -> Void

    private var loggedIn: Bool {
        accountStore.loginStatus[account.id] ?? false
    }

    /// The single-bar quota display for the top-bar pill (same
    /// barDisplay rule as the sheet rows). Nil when logged out or
    /// when the probe has no data yet — the pill is then hidden to
    /// keep the bar lean; the sheet shows the full syncing state.
    private var quotaDisplay: (pct: Int, label: String)? {
        guard loggedIn,
              let snapshot = quotaStore.snapshots[account.id] else { return nil }
        return snapshot.barDisplay
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onAvatarTap) {
                ZStack(alignment: .bottomTrailing) {
                    AvatarView(account: account, size: 32)
                    if loggedIn {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 9, height: 9)
                            .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                            .offset(x: 1, y: 1)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("账号管理")

            Text(account.name)
                .font(.subheadline)
                .fontWeight(.semibold)
                .lineLimit(1)
                .truncationMode(.tail)

            if let display = quotaDisplay {
                Text(display.label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(UsageQuota.color(for: display.pct).opacity(0.15), in: Capsule())
            }

            Spacer()

            Button(action: onShowGlobalSettings) {
                Image(systemName: "gearshape")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("全局设置")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        // Glass extends up behind the status bar; the content stays
        // below it (this VStack is inside the safe area). The
        // background's top edge is the screen edge, so the visual
        // height adapts to each device's safe-area top inset.
        .background(.ultraThinMaterial, ignoresSafeAreaEdges: .top)
    }
}
