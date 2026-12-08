# Muse Launcher (iOS)

自用/朋友用的 iOS 版 muse.ai 多账号启动器：SwiftUI + WKWebView，每个账号一个 iOS 17+ `WKWebsiteDataStore(forIdentifier:)`，登录 Cookie / localStorage 完全隔离；仓库不依赖 Flutter/CocoaPods/SPM。

- Bundle ID：`com.seekstars.muselauncher-ios`
- 最低系统：iOS 17.0（多持久化 WebView data store 需要）
- 设备：iPhone + iPad
- CI：GitHub Actions（`xcode-27` macOS runner）产出未签名 IPA；本地用轻松签 / Sideloadly / AltStore 以个人 Apple ID 自签安装（7 天有效期，到期重签）
- UI：采用 iOS 26/27 的 Liquid Glass 系统风格；用 Xcode 27 构建，在 iOS 26/27 上呈玻璃效果，老系统自动退回普通样式

## 功能（MVP）

- 账号增删改名，每个账号固定一个 UUID 数据仓，切换即登录态隔离
- 内嵌浏览器打开 `https://muse.ai/`，支持前进/后退/刷新/地址栏
- 下载文件保存到 iOS「文件」App（Documents 目录）
- 账号数据存于 UserDefaults，不会上传

## 手动构建（需要 Mac + Xcode 15+）

```bash
brew install xcodegen
xcodegen generate
open MuseLauncher.xcodeproj
```

在 Xcode 里选自己的 Team 签名后即可真机运行；或走下面的 CI 拿未签名 IPA。

## GitHub Actions 自动构建

1. 在自己账号下新建**公开**仓库（免费 macOS runner；后期可转私有，私有仓库会消耗 Actions 分钟数）。
2. 把本目录内容推送到 `main` 或 `master`：
   ```bash
   cd D:\projects\muse-launcher-ios
   git init
   git add .
   git commit -m "iOS launcher MVP"
   git branch -M main
   git remote add origin https://github.com/<你的用户名>/<仓库名>.git
   git push -u origin main
   ```
3. 打开 GitHub 仓库 → Actions → `Build unsigned iOS IPA` → 等待完成，在 Artifacts 下载 `MuseLauncher-unsigned-ipa`。
4. 解压得到 `MuseLauncher.ipa`，用轻松签 / Sideloadly / AltStore 自签后安装到 iPhone。
   - 免费 Apple ID 签名的 App 7 天后过期，重签再装即可，登录数据保存在 App 沙盒内通常不丢；若删除重装则会丢。
   - 保留 `.ipa` 和原来的 Bundle ID 可原地覆盖更新（重签工具一般自动处理）。

## 注意事项

- 本 App 只能管理它自己 WKWebView 里的 muse.ai 登录态，读不到 Safari 的 Cookie；第一次使用每个账号都需要在 App 内登录一次。
- muse.ai 若把普通 WebView UA 重定向到应用商店，App 里已伪装为桌面 Safari UA；若策略变化需再调整 `WebViewContainer.swift` 中的 `desktopUserAgent`。
- 这不是官方 App，也不调用非公开接口；所有交互都在 WKWebView 内走官方网页。

## 目录

```
.github/workflows/build.yml   GitHub Actions 构建未签名 IPA
project.yml                   xcodegen 工程定义
MuseLauncher/
  MuseLauncherApp.swift        App 入口
  Models/Account.swift         账号与数据仓 ID
  Stores/AccountStore.swift    UserDefaults 持久化
  Views/ContentView.swift      根视图与账号初始化
  Views/BrowserView.swift      浏览器工具栏、账号切换、删除
  Views/AccountListView.swift  账号管理列表
  Views/WebViewContainer.swift WKWebView + 持久化 data store + 下载
  Info.plist
```
