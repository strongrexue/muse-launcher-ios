import SwiftUI

/// Slim native top bar, replacing the left drawer as the account
/// management entry. It sits below the status bar and ABOVE the
/// WKWebView, so the web page (including muse.ai's own header with the
/// call/gift icons) is pushed down below it and nothing overlaps.
/// It is part of the app chrome, not the web page, so it shows on ALL
/// pages (chat, Spaces, settings, everywhere the web view goes).
///
/// Height is ADAPTIVE, never a fixed number: the bar has no
/// .frame(height:) anywhere. It floats as a capsule inside the safe
/// area — no ignoresSafeArea — so the status bar area stays transparent
/// and the capsule sits just below it. Its height is the content height
/// (32pt avatar + 8pt vertical padding on each side) plus the capsule's
/// own top/bottom spacing; the web page still starts below the capsule
/// (push-down preserved).
/// Text uses scalable fonts (.subheadline / .caption2) with a single
/// line and tail truncation, so wider Dynamic Type sizes and narrower
/// screens compress the name instead of breaking the layout.
///
/// Contents: current account avatar (tap opens the account sheet) with
/// green login dot, account name, a small quota pill (single-bar progress
/// + % text, hidden when there is no quota data yet; a failed sync shows
/// a tappable retry), then on the right Best Quota (bolt.fill), Add
/// Account (plus.circle) and Global Settings (gearshape) icon buttons.
/// Rendered as a floating capsule: frosted glass (.ultraThinMaterial),
/// a hairline stroke and a soft shadow, with spacing around it.
struct AccountTopBar: View {
    let account: Account
    @ObservedObject var accountStore: AccountStore
    @ObservedObject var quotaStore: QuotaStore
    let onAvatarTap: () -> Void
    let onAddAccount: () -> Void
    let onBestQuota: () -> Void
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

    /// A failed sync with no usable snapshot: show a tappable retry in
    /// the pill slot instead of hiding the quota entirely. Mirrors the
    /// sheet row — retryUsage bypasses the 3-minute failure throttle.
    private var quotaFailure: QuotaFailure? {
        guard loggedIn, quotaDisplay == nil else { return nil }
        return quotaStore.failures[account.id]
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
                // Out-ranks the spacer so the name keeps more of its width
                // before truncating; still below the pill's priority.
                .layoutPriority(1)

            // Keep the pill next to the right-side buttons: this spacer
            // absorbs the slack between the name and the pill, so a long
            // name gets more room before it truncates.
            Spacer()

            if let display = quotaDisplay {
                HStack(spacing: 6) {
                    // Compact quota bar: same fill rule/colour as the sheet
                    // row, fixed width so it stays tiny in the lean top bar.
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.secondary.opacity(0.2))
                            Capsule()
                                .fill(UsageQuota.color(for: display.pct))
                                .frame(width: max(geo.size.width * CGFloat(display.pct) / 100,
                                                  display.pct > 0 ? 2 : 0))
                        }
                    }
                    .frame(width: 36, height: 4)
                    Text(display.label)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(UsageQuota.color(for: display.pct).opacity(0.15), in: Capsule())
                // Highest priority so the percentage never truncates; the
                // name (1) and spacer (0) yield width before the pill does.
                .layoutPriority(2)
            } else if quotaFailure != nil {
                Button { quotaStore.retryUsage(for: account) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.caption2)
                        Text("额度同步失败 · 点按重试")
                            .font(.caption2)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .foregroundStyle(.orange)
                    .background(Color.orange.opacity(0.15), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("额度同步失败，点按重试")
            }

            Button(action: onBestQuota) {
                Image(systemName: "bolt.fill")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("最佳额度")

            Button(action: onAddAccount) {
                Image(systemName: "plus.circle")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("添加账号")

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
        // Floating capsule: inner padding = room inside the capsule,
        // outer padding = space between the capsule and the screen/web
        // page. No ignoresSafeArea, so it sits below the status bar.
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.1), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.08), radius: 8, x: 0, y: 2)
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }
}
