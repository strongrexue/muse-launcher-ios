# Muse Launcher (iOS)

自用/朋友用的 iOS 版 muse.ai 多账号启动器：SwiftUI + WKWebView，每个账号一个 iOS 17+ `WKWebsiteDataStore(forIdentifier:)`，登录 Cookie / localStorage 完全隔离；仓库不依赖 Flutter/CocoaPods/SPM。

- Bundle ID：`com.muselauncher.ios.app`
- 最低系统：iOS 17.0（多持久化 WebView data store 需要）
- 设备：iPhone + iPad
- CI：GitHub Actions（`xcode-27` macOS runner）产出未签名 IPA；本地用轻松签 / Sideloadly / AltStore 以个人 Apple ID 自签安装（7 天有效期，到期重签）
- UI：采用 iOS 26/27 的 Liquid Glass 系统风格；用 Xcode 27 构建，在 iOS 26/27 上呈玻璃效果，老系统自动退回普通样式

## 功能

- 左侧玻璃抽屉管账号：左边缘右滑拉出，宽自适应（屏幕 72%，260-320pt），账号 / 任务两个 tab，搜索按名称或标签过滤（搜索框在玻璃底上，不是白底 List 行），点行任意位置切换、左滑删除、点箭头进配置；启动器自己的顶部和底部栏已去掉，网页全屏，顶部留出系统状态栏；没有后退 / 前进 / 刷新 / 地址栏（都固定走 muse.ai），没有单独的任务板按钮（跟任务 tab 重合）
- 每个账号一个常驻 WKWebView，切换账号是显示 / 隐藏，不重建、不重载，所以切换快、滚动位置和进行中的任务都保留；每个账号固定一个 UUID 数据仓，切换即登录态隔离；新账号默认打开 `https://muse.ai/`（登录页），切回已有账号恢复上次页面
- 账号可改头像（1-2 字 / Emoji / 上传图片）、改名、打标签；登录状态按 `hatch_sess` Cookie 显示绿点
- 每账号独立代理：HTTP / HTTPS / SOCKS5 + 用户名密码（密码存钥匙串），经 `WKWebsiteDataStore.proxyConfigurations`（iOS 17+）真实生效；只在检测通过（ipinfo 出口 IP / 国家）后才保存，改代理后该账号网页重建一次；全局设置里也有不走代理的出口 IP 检测
- 全局设置：外观主题、界面语言、自动审批 L0/L1/L2（L2 前台多账号一起点，L3 后台保活 iOS 做不了）、主任务面板（前台版）、任务完成提示音、下载目录；NAS 同步是下一期
- 输入框：移动端 UA，`+` 菜单有照片图库 / 拍照或录像 / 选取文件；相机 / 麦克风权限已接管，只放行 muse.ai 域名；隐私键进包后网页自己的麦克风按钮已恢复，原生相机 / 语音浮钮已全部去掉
- 下载文件保存到 iOS「文件」App（Documents 目录）；聊天里 Muse 发的文件是 blob 链接，WKWebView 原生下不了，改走 JS 桥接下载到同一个目录，同名文件自动加序号不覆盖
- 账号数据存于 UserDefaults，不会上传；UI 用 iOS 26/27 Liquid Glass，老系统自动退回普通样式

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
- UA 用 iPhone 移动 Safari（`WebViewContainer.swift` 中的 `mobileUserAgent`），不是桌面 UA：桌面版输入框没有相机和语音按钮，移动版才有。2026-12-08 在 iPhone 12 的 Safari 上实测，移动 UA 不会跳应用商店，`+` 菜单有照片图库 / 拍照或录像 / 选取文件，空输入框框尾是麦克风。相机 / 麦克风权限由 `Info.plist` 的说明 + `requestMediaCapturePermissionFor`（只放行 muse.ai 域名）接管。
- 这不是官方 App，也不调用非公开接口；所有交互都在 WKWebView 内走官方网页。

## 目录

```
.github/workflows/build.yml   GitHub Actions 构建未签名 IPA
project.yml                   xcodegen 工程定义
MuseLauncher/
  MuseLauncherApp.swift        App 入口
  Models/Account.swift         账号与数据仓 ID、头像、标签、上次页面
  Models/AppSettings.swift     全局设置（主题、语言、自动审批、任务板）
  Stores/AccountStore.swift    UserDefaults 持久化、登录状态
  Views/ContentView.swift      根视图与账号初始化
  Views/BrowserView.swift      全屏浏览器 + 左侧抽屉
  Views/AccountDrawerView.swift 左侧玻璃抽屉（账号 / 任务、搜索、导航）
  Views/AccountConfigView.swift 账号设置（头像、名称、标签）
  Views/GlobalSettingsView.swift 全局设置
  Views/AvatarView.swift       头像
  Views/GlassButtonCompat.swift Liquid Glass 按钮（iOS 26+，老系统退回）
  Views/WebViewContainer.swift WKWebView + 持久化 data store + 下载 + 相机/麦克风（保留作 removeStore / UA 常量）
  Views/WebViewPool.swift        每账号常驻 WKWebView 池 + 每账号代理 + 语音文字插入
  Models/DictationManager.swift  原生语音识别（SFSpeechRecognizer）
  Views/DictationSheet.swift     语音输入面板
  Info.plist                   相机 / 麦克风 / 相册 / 语音识别权限说明
```
