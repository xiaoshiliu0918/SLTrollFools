# N2「原生 · 精致」界面改版 + 触感反馈 说明

> 对应设计稿：`ui_mockups/option-n2-ios-refined.html`（另有 N1 `option-n1-ios-native.html` 未采用）
> 目标：回到 **iOS 原生态**（系统组件 + 系统语义色 + 系统 Tab 栏 / 大标题 / insetGrouped 分组列表），
> 并给「选择各个选项」加上**轻微震动**（触感反馈）。

---

## 1. 改动文件一览

| 文件 | 改动 |
|---|---|
| `TrollFools/TempHome.swift` | 用 N2 重写全部界面（Tab 容器 / 应用 / 注入 / 暂存箱 / 新建分类 sheet）；新增 `NativeTheme`、`Haptics`、`LeadTile`、`TintedCapsuleButtonStyle`、`SoftBadge`、`CheckAccessory`、`FootnoteText`、`NativeSearchBar`、`PluginGroup`、`NativeCreateCategorySheet` 等；`GameInjector` 的完成/失败回调补结果震动。**业务逻辑（StashManager / ImportEngine / GameInjector / TargetSelection / FavoriteApps / TempInjectManager）原样未动。** |
| `TrollFools/SettingsView.swift` | 重写为 N2 风格「高级选项」：注入方式 = 打勾单选列表、注入策略 = 菜单 Picker、静态注入开关 = 靛蓝系统 Toggle、新增「触感反馈」总开关；保留 `SettingsView(app)` 旧入口（旧页面仍可编译）并新增 `SettingsView(bid:appName:)` 供「应用」页齿轮弹出。 |
| `TrollFools/Assets.xcassets/AccentColor.colorset/Contents.json` | 原先为空（默认蓝），现在写入 **靛蓝 `#5856D6`（深色 `#7D7AFF`）**。工程里 `ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME = AccentColor` 已就位，Tab 栏选中、开关、打勾、按钮自动全站变靛蓝。 |
| `TrollFools/InjectorV3+*.swift` | 上一轮已完成（动态/静态注入，`InjectionMode`），本轮未动。 |

> 旧的柔光玻璃组件（`LiquidGlassCard` / `liquidGlass()` / `GlassSectionTitle` / `LiquidGlassBackground` /
> `FrostWallpaper` / `LiquidTabBar`）已不再被任何界面引用，**代码保留未删**（想回滚到 SL 风格、或做对比时可以拿回来）。

---

## 2. N2 落地：每个页面用什么原生组件

| 设计稿 | SwiftUI 实现 |
|---|---|
| 底部 Tab 栏（应用 / 注入 / 暂存箱） | **系统 `TabView`** + `.tabItem { Label(...) }`（毛玻璃系统条、选中靛蓝），不再是自绘悬浮胶囊 |
| 大标题「应用 / 注入 / 暂存箱」 | 每个 Tab 各自 `NavigationView` + `.navigationTitle(...)` + `.navigationBarTitleDisplayMode(.large)`（原生 large title + 滚动收起） |
| 分组白卡 / 分隔线 / 脚注 | `List` + `.listStyle(InsetGroupedListStyle())` + `Section(header:footer:)`，脚注 `FootnoteText`（13pt 次级灰）；卡片、分隔线、内缩全是系统自带 |
| 搜索框 | `NativeSearchBar`：`UIColor.tertiarySystemFill` 灰底圆角 10、高 36、放大镜 + 清除按钮 |
| 「动态 / 静态」 | **打勾单选列表**：`LeadTile`（⚡ 靛蓝 / 📌 青，30×30 圆角 7.5）+ 标题 17 + 副标 13 + 行尾 `CheckAccessory`（染靛蓝的 ✓，未选透明占位）；footer 随选择切换解释文字。注入页与设置页共用 `InjectorV3.InjectionMode.native*` 文案 |
| 插件多选 | 右侧 ✓ 附件（`CheckAccessory`）+ 行副标 `DYLIB · 1.2 MB`；「全选 / 清空」放导航栏右上（原生多选范式） |
| 目标应用卡 | 44pt 图标（圆角 10）+ 19pt 半粗名 + 等宽 12pt bundle id + `TintedCapsuleButtonStyle` 胶囊按钮「更换」 |
| 待还原会话 | 橙色 `exclamationmark.triangle.fill` + 两行文字 + 胶囊按钮「立即还原」 |
| 主按钮 | 50pt 高、圆角 12、靛蓝实底、17pt 半粗白字，放 `Section` 里 `.listRowBackground(Color.clear)`；`.disabled` 时 `systemGray5` 底 + 灰字 |
| 暂存箱 | 第一组：「插件导入」路径（等宽）+ 胶囊「同步」；「新建分类文件夹」行（青色 tile + 靛蓝文字 + chevron）；分类按 `Section` 分组，行图标块按扩展名着色（zip/deb 橙、framework/bundle 靛蓝、其余灰）；「编辑 / 完成」放导航栏右上，编辑态出现红色 `minus.circle.fill` |
| 新建分类 | 原生 `List` insetGrouped sheet：输入行 + 「创建分类文件夹」整行按钮 + 取消 |
| 设置（高级选项） | 从「应用」页右上角 **齿轮** 弹出 `.sheet`：inline 标题「高级选项」+ 右上「完成」；4 个 Section（注入方式 / 注入策略 / 静态注入选项 / 交互） |
| 颜色 | 全部系统语义色：`systemGroupedBackground`、`secondarySystemGroupedBackground`、`label/secondaryLabel/tertiaryLabel`、`separator`、`tertiarySystemFill`、`systemIndigo/Teal/Orange/Green/Red/Gray`… 深色模式自动适配（无需单独写深色） |
| 配色 accent | `AccentColor` 资产 = 靛蓝；`NativeTheme.tint = Color("AccentColor")` |

### 行为上的小变化（顺带变原生）

- 应用页：行点击 = 选为目标（✓ 标记）；**长按（contextMenu）= 收藏置顶 / 取消收藏，或「选为目标并去注入」**（原来行尾是星标按钮，现在收进长按菜单，更接近原生列表）。
- 应用页分为「收藏」「其他应用（或全部应用）」两组；搜索时显示「搜索结果」。
- 注入页插件按分类分 `Section`（不再有折叠箭头）；切换 Tab 进入注入页 / 回到应用页时会自动刷新一次（插件、待还原会话、已注入状态）。
- 暂存箱不再需要「先折叠分类」；空分类仍显示「这个分类还是空的」。

---

## 3. 触感反馈（Haptics）

统一入口：`TempHome.swift` 里的 `enum Haptics`（复用单例生成器并 `prepare()`，首次触发不延迟）。

| 反馈类型 | 系统生成器 | 用在哪 |
|---|---|---|
| `Haptics.selection()`（最轻「咔」） | `UISelectionFeedbackGenerator` | 切换底部 Tab；在应用页选目标 App；长按菜单收藏/取消收藏/去注入；勾选/取消插件；全选/清空；切换注入方式（动态↔静态）；设置里切注入策略、每个 Toggle 开关；暂存箱「编辑/完成」切换、长按菜单「编辑」；清空搜索框 / 清空分类名 |
| `Haptics.light()`（轻冲击） | `UIImpactFeedbackGenerator(.light)` | 应用页齿轮（打开设置）；注入页「更换」/ 无目标时的「选择目标 App」；「立即还原」以外的小按钮（暂存箱「同步」「新建分类文件夹」、编辑态删除）；设置「完成」「取消」 |
| `Haptics.medium()`（中冲击） | `UIImpactFeedbackGenerator(.medium)` | 注入页主按钮「注入并启动」；待还原「立即还原」 |
| `Haptics.notify(.success / .error)` | `UINotificationFeedbackGenerator` | 注入/临时注入完成（成功）与失败（`GameInjector.finish(success:)` / `finish(alertOnly:)`）；手动还原结果；新建分类成功 |

- **总开关**：「应用」页右上角齿轮 → 高级选项 → **交互 → 触感反馈**（`UserDefaults` 键 `HapticsEnabled`，默认开）。
  关闭后 `Haptics.isEnabled == false`，所有上面这些调用直接 return，不再有任何震动；关闭动作本身也不会震（先写值再触发，读到 false）。
- 进入 `TempHomeView` / 各页 `onAppear` 时会 `Haptics.prepare()` 预热生成器。

---

## 4. 兼容性 / 注意

- 部署目标仍是 **iOS 14**：本轮用到的 API 均为 iOS 14 可用（`InsetGroupedListStyle`、`Menu`、`Label`、`ProgressView`、`navigationBarTrailing`、`ToolbarItem`、`Section(header:footer:content:)`、`SwitchToggleStyle(tint:)`…）；未用 `.searchable` / `.tint` / `foregroundStyle` / `NavigationStack` 等 iOS 15+ API。
- **未在本机编译**（Windows 无 Swift/Xcode 工具链）。已做静态检查：括号配平、引用符号存在性、Assets JSON 合法、`plutil` 级别手检。首次 `make package FINALPACKAGE=1` 如报错，把 Xcode 报错行贴来即可修。
- 想退回上一版（SL 柔光玻璃）风格：把 `TrollFoolsApp.swift` 的根视图换回一个使用旧组件的 View 即可（旧组件代码仍在 `TempHome.swift` 未删）；或从 git 恢复 `TempHome.swift` / `SettingsView.swift` / `AccentColor.colorset` 三个文件。

---

## 5. 追加修正（build 259）

### 5.1 底栏磨砂（Tab 栏不再透明）
- 现象：iOS 15+ 的系统 `UITabBar` 在「停在滚动边缘 / 内容没滚到底栏下面」时默认是**透明底**，底部只剩一排悬空的图标与文字。
- 修正：新增 `NativeAppearance.apply()`（`TempHome.swift`），在 `TrollFoolsApp.init()` 最前面调用：
  - `UITabBarAppearance.configureWithDefaultBackground()` + `backgroundEffect = UIBlurEffect(style: .systemChromeMaterial)`（系统毛玻璃 + 顶部分隔线）
  - `standardAppearance` 与 iOS 15+ 的 `scrollEdgeAppearance` 都指向这套 appearance → 任何滚动位置都保持磨砂
  - 只在启动时设置一次，深浅色自动适配；导航栏保持系统默认（大标题区域不着色）。
- 对应代码：`TempHome.swift` 的 `enum NativeAppearance`、`TrollFoolsApp.swift` 的 `init()`。

### 5.2 动态注入不再强杀运行中的目标 App（和雪柳一致）
- 现象：点「注入并启动」时目标若正在运行也会被 `killRunningApp` 杀掉重启 —— 这是旧版**静态注入**留下的前置条件（改写磁盘 Mach-O 必须让进程退出）。雪柳的 `DynamicInjector` 是 `findPID → 在跑就直接 opainject，没跑才 launchApp + waitForAppLaunch`。
- 修正：`GameInjector.injectAndLaunch(...)`（两个重载）改成只有 `InjectorV3.selectedInjectionMode == .static` 才 `killRunningApp`；动态模式下：
  - 目标在跑 → `ensureTargetAppIsRunning()` 取到现有 pid，直接 `opainject <pid> <dylib>`（远程 dlopen 到当前进程），不杀后台；
  - 目标没跑 → 才 `openApplication` 拉起并轮询等待后注入。
  - 日志会多一行「🔁 目标正在运行：动态注入直接注入当前进程，不杀后台」。
- 静态模式行为不变（仍先杀进程再改写、重签）。

---

## 6. 追加修正（build 260）：没开 App 时「唤起并注入」没效果

- **现象**：目标 App 没在运行时点「注入并启动」→ App 被唤起了，但插件没效果；必须先把目标 App 打开放到后台，再回来注入才有效。
- **原因**：动态注入在 `InjectorV3.ensureTargetAppIsRunning()` 里 `openApplicationWithBundleID` 把目标 App 拉到前台后，**SL 自己立刻进入后台**。没有申请后台执行时间时，iOS 很快把 SL 挂起 → `Thread.sleep(1.0)` 之后的 `opainject` 还没跑完就被冻住，注入等于没发生（切回 SL 才会继续）。另外，注入后 `asyncAfter(0.8)` 的第二次 `launchApp` 会对「正在启动中」的目标再发一次 `openApplication`，也是多余的风险点。
- **修正**：
  1. 新增 `BackgroundRunner`（`UIApplication.beginBackgroundTask(withName:expirationHandler:)` / `endBackgroundTask`）。`GameInjector.injectAndLaunch` 两个重载都在后台闭包开头 `let bgTask = BackgroundRunner.begin("Inject")` + `defer { BackgroundRunner.end(bgTask) }`，把「拉起 → 等 pid → 注入 → 看门狗 → 跳转」整段包进约 30 秒的后台执行时间里。
  2. 注入完的跳转改为 `if !dynamic || wasRunning { sleep 0.8 → launchApp → 失败重试 }`：动态注入且目标本来没跑 → **不再重复 `openApplication`**（ensure 已把它拉到前台）；目标原先在后台（或静态注入）→ 才 `launchApp` 切前台。
  3. 两种情形都保留「退出 App 自动删除插件」：注入完照旧 `writeState` + `spawnWatchdog`（`trollfoolscli watch` 等到目标退出 → `eject` 删掉 Frameworks 里的 dylib / framework / bundle，必要时清 substrate）。
- **现在的行为**：
  - App 没开：点「注入并启动」→ 拉起 App（前台）→ 注入到刚起的进程 → 用户退出 App → 看门狗删插件文件。
  - App 在后台：点「注入并启动」→ 不杀后台、直接注入当前进程 → 切到该 App → 退出 App → 看门狗删插件文件。
