# 雪柳式动态注入（opainject）改造说明

> 参考样本：`雪柳科技.tipa`（`com.apibug.TrollGames`）里的 `DynamicInjector` + `opainject`
> 目标：把本源码（石榴动态注入 / SLTrollFools，基于 TrollFools）的注入方式换成雪柳的"运行期动态注入"

---

## 1. 雪柳的注入方式回顾（改造成依据）

```
DynamicInjector.injectApp(bundleID, appName, dylibPath) / inject(bundleID, dylibPath)
  1. getAppURL / getMainExecutable            // LSApplicationWorkspace → bundleURL → Info.plist
  2. prepareDylib(bundleID, dylibPath)        // 准备"可被 dlopen"的环境：
       - 读目标主程序 LC_LOAD_DYLIB，hasSuffix("/cydiasubstrate") 判断是否已链接 CydiaSubstrate
       - 若没有：把 CydiaSubstrate.framework 复制进目标 App 的 Frameworks/，
         并 chown 33:33 → ldid -S → ct_bypass（CoreTrust bypass）
       - 对待注入 dylib 同样处理（copy / chown 33:33 / ldid -S / ct_bypass）
       - 返回准备好的 dylib 路径
  3. findPID(bundleID, appURL)                // sysctl KERN_PROC 按 bundleID / 可执行路径找 pid
  4. 若没在运行：launchApp(bundleID)           // LSApplicationWorkspace openApplicationWithBundleID
                 waitForAppLaunch(...)        // usleep 轮询 findPID
  5. SpawnExecutor.rootSpawn("opainject", [String(pid), dylibPath])
       // posix_spawnattr_set_persona_np(attr, 99, OVERRIDE) + persona uid/gid = 0
       // 环境追加 DISABLE_TWEAKS=1，pipe 捕获 stdout/stderr
  6. 输出里出现 "dlopen failed" → 失败
```

`opainject <pid> <path/to/dylib>` 本体（样本内是带 entitlements 的独立二进制）：

- 非 `pac` 调用：`spawnPacChild` —— 先 `task_for_pid(pid)` 拿 task port，再
  `posix_spawnattr_set_ptrauth_task_port_np` 带着 task port 重新 spawn 自身（追加参数 `"pac"`）；
- `pac` 子进程：`task_for_pid` + `task_info(TASK_DYLD_INFO)` 找目标进程 dyld，`vm_read_overwrite` 读目标
  Mach-O 解析出 `dlopen` 等符号地址，`vm_allocate/vm_write` 写入 dylib 路径，线程劫持/远程线程 + `arbCall`
  远程调用 `dlopen(dylibPath, ...)`（沙盒场景先远程 `sandbox_extension_consume`），最后恢复线程。

---

## 2. 本源码改了什么

### 2.1 `TrollFools/InjectorV3+Inject.swift`

- 新增「注入方式」全局设置：`InjectorV3.InjectionMode`（`dynamic` / `static`），存 `UserDefaults` 的
  `InjectionMode` 键，默认 `dynamic`：
  - `dynamic`：动态注入（opainject，见下）
  - `static`：原版静态注入（`insert_dylib` 写 `LC_LOAD_DYLIB` + ldid + ct_bypass），旧代码原样保留
  - 切换入口：①「注入」页「注入方式」分段选择器（`TempHome.swift` 的 `InjectTabView`）；
    ② 目标 App 的「高级选项」页（`SettingsView.swift`）；③ CLI：`trollfoolscli inject <bid> -p <plugin> --static`
    （不带 `--static` 时用动态注入）
- `inject(_:shouldPersist:)` 分流：动态模式下**不调用 `terminateApp()`**，不 `makeAlternate`、不写 load command、
  不对目标主程序 `applyCoreTrustBypass`
- 新增动态注入实现：
  - `targetLinksCydiaSubstrate()` —— 与雪柳 `prepareDylib` 相同判据（`loadedDylibs` 小写后
    `hasSuffix("/cydiasubstrate")`）
  - `injectLinksDynamically(_:)`：
    1. 对每个 dylib/framework 资产：`standardizeLoadCommandDylibToSubstrate` 把 substrate 依赖改写成
       `@executable_path/Frameworks/CydiaSubstrate.framework/CydiaSubstrate`，再 `applyCoreTrustBypass`
       （ldid 伪签 + ct_bypass + chown 33:33）；
    2. 目标未链接 CydiaSubstrate 时 `prepareSubstrate()`（解压 zip → 标记 → ct_bypass → chown），已链接则跳过；
    3. `copyfiles` 把 substrate + 资产复制进目标 `Frameworks/`（chown 33:33）；
    4. `injectableDylibURLs(of:)` 算目标 App 内的绝对路径（`.framework` 取其内部同名二进制）；
    5. `ensureTargetAppIsRunning()`：`ProcessUtil.pidsOfApp` 有 pid 直接用；否则
       `LSApplicationWorkspace.default().openApplication(withBundleID:)` 拉起，0.2s 轮询最多 30s，
       出现后再等 1.0s 让 dyld 的 `all_image_info` 就绪；
    6. `runOpainject(pid:dylibURL:)`：`Execute.rootSpawnWithOutputs(opainject, [String(pid), dylibPath])`
       （root persona + `DISABLE_TWEAKS=1`，与雪柳 `SpawnExecutor.rootSpawn` 一致），
       检查退出码，输出含 `"dlopen failed"` 即抛错。

### 2.2 `TrollFools/InjectorV3+Command.swift`

- 新增 `InjectorV3.opainjectBinaryURL()`：按现有 `findExecutable` 规则定位 `opainject`，并在可执行位丢失时兜底
  `chmod 0755`；
- `throwCommandFailure` 从 `fileprivate` 放开为模块内可见（供动态注入复用报错）。

### 2.3 `TrollFools/InjectorV3+Eject.swift`

- `ejectDylibsAndFrameworks` 适配"没有 `.troll-fools.bak`、没有 load command"的动态注入：
  - 只有存在备份的旧版静态注入 Mach-O 才摘 LC / 重签；
  - 有备份的走原有 `restoreAlternate`；
  - 动态注入的还原 = 直接删掉复制进 `Frameworks/` 的插件文件；无其它注入资产时一并移除
    `Frameworks/CydiaSubstrate.framework`（与旧逻辑相同）。
- 因此 UI 的"推出/退出"、`trollfoolscli watch` 临时注入看门狗、`restoreAllAlternates` 等原有流程都可继续用。

### 2.4 随包二进制与工程

- 新增 `TrollFools/opainject`（从 `雪柳科技.tipa` 的 `Payload/TrollGames.app/opainject` 原样拷贝，
  SHA-256 `cf21c74315daa265612ea169fe834c791625f319c52c7e70b98610ef652cf5e0`；
  其签名自带 `get-task-allow`、`platform-application`、`task_for_pid-allow`、
  `com.apple.system-task-ports(.control)`、`com.apple.private.thread-set-state`、
  `container-required=false`——这是能 `task_for_pid` 的关键）；
- `TrollFools.xcodeproj/project.pbxproj`：把 `opainject` 加进 `Tools` 组和 `Resources` 构建阶段
  （随 App Bundle 根目录打包，`findExecutable("opainject")` 可找到）；
- `Makefile` / `devkit/tipa.sh`：打包时 `chmod 0755 .../TrollFools.app/opainject`，防止资源丢了可执行位；
- `TrollFools/TrollFools.entitlements`：补齐与雪柳宿主同款的 5 项权限（与 opainject 自带的一致）：
  `get-task-allow`、`task_for_pid-allow`、`com.apple.system-task-ports`、
  `com.apple.system-task-ports.control`、`com.apple.private.thread-set-state`。

---

## 3. 改造后的注入时序

```
inject(assetURLs, shouldPersist)
  ├─ preprocessAssets            （解压 zip/deb、复制到临时目录、打 .troll-fools 标记，原逻辑不变）
  ├─ injectBundles               （.bundle → 复制到目标 App 根目录，原逻辑不变）
  └─ injectLinksDynamically      （.dylib / .framework）
       1. standardizeLoadCommandDylibToSubstrate + applyCoreTrustBypass （ldid -S + ct_bypass）
       2. prepareSubstrate（必要时）→ 复制 CydiaSubstrate.framework 到目标 Frameworks/
       3. copyfiles → 资产复制进 Frameworks/，chown 33:33
       4. ensureTargetAppIsRunning → 已有 pid 直接用 / 否则 openApplication + 轮询 30s
       5. Execute.rootSpawnWithOutputs("opainject", [pid, /path/to/Frameworks/xxx.dylib])
       6. 退出码 != 0 或输出含 "dlopen failed" → 抛错
  └─ shouldPersist ? persist()   （仍把插件登记到 /var/mobile/Library/TrollFools/PersistentPlugins/<bid>/）
```

退出/还原（`eject` / `trollfoolscli watch` 看门狗）：

```
terminateApp（杀掉目标进程 → 进程内 dlopen 的 dylib 随之消失）
→ 旧版静态注入备份存在则摘 LC + 重签（兼容老数据）
→ 删除 Frameworks/ 下复制进去的 dylib / framework / App 根目录 .bundle
→ 无其它注入资产时删掉 Frameworks/CydiaSubstrate.framework
```

---

## 4. 行为差异（务必知晓）

1. **注入只在目标进程本次运行期间生效**。这不是持久化挂载：目标 App 退出/被系统杀掉后，重新从桌面打开就是干净的；
   想再带插件，回本 App 再点一次注入即可（或继续用"临时注入并启动/看门狗"那套流程）。
   `shouldPersist = true` 现在只表示"登记到 PersistentPlugins 记录"，不再保证下次冷启动自动加载。
2. **不修改目标主程序 Mach-O**：不会生成 `*.troll-fools.bak`，不会加 `LC_LOAD_DYLIB`/`rpath`，
   因此目标 App 的签名/完整性不再被破坏；`eject` 也不再需要摘 LC 与 `ct_bypass` 重签目标主程序。
3. 注入时会**自动拉起目标 App**（未运行时），与雪柳一致；`TempHome.GameInjector` / `InjectView` 里注入后再
   `launchApp` 的调用变成"把已在运行的 App 切回前台"，无害。
4. 动态注入期间目标进程内会多一份 `CydiaSubstrate.framework` 与插件 dylib（都在目标 `Frameworks/`），
   由 `eject` / 看门狗负责清理。
5. 如需回到原版静态注入：在「注入」页或「高级选项」里把注入方式切到「静态注入」即可
   （全局设置，键 `InjectionMode`；CLI 用 `--static`）；旧代码路径完整保留。

---

## 5. 构建与真机验证注意

1. **可执行位**：如果在 Windows 上提交代码，请让 git 记住可执行位：
   ```sh
   git update-index --chmod=+x TrollFools/opainject
   ```
   即便忘了，代码里 `opainjectBinaryURL()` 也有 `chmod 0755` 兜底，`Makefile`/`tipa.sh` 打包时也会再 chmod 一次。
2. **构建**：与原来一致（`make package FINALPACKAGE=1`，或 GitHub Actions `build-tipa.yml`）。
3. **真机自测建议**：
   - 选一个带 `Frameworks/` 的普通 App（如某些游戏/工具），注入一个简单 dylib（如仅写日志的测试 dylib）；
   - 看日志：`Injected xxx.dylib into pid N`、`opainject output: ...`；
   - 若失败，优先看 `opainject output`：
     - `task_for_pid failed` → 检查 `opainject` 是否被正确签名（不要用 codesign 重签它）以及目标 App 是否已启动；
     - `dlopen failed: ...` → 多为 dylib 依赖/签名问题：确认 dylib 已 `ldid -S`+`ct_bypass`，依赖能按
       `@executable_path/Frameworks/...` 解析；
     - 注入后目标 App 闪退 → 先 `eject`（`trollfoolscli eject`/UI 推出）再排查插件本身。
4. **未在本机验证**：当前环境为 Windows、无 Swift/Xcode 工具链，未编译；已做的是静态检查
   （括号配平、pbxproj 结构、entitlements plist 解析）。首次编译如报错请把 Xcode 报错行贴出来再修。

---

## 7. 追加修正（build 259）

- **动态注入不杀运行中的目标**：`GameInjector.injectAndLaunch` 只在静态模式才 `killRunningApp`；动态模式目标在跑就直接注入当前进程（与雪柳 `findPID → opainject` 一致），没跑才 `openApplication` 拉起并等待。
- **底栏磨砂**：`NativeAppearance.apply()` 在 `TrollFoolsApp.init()` 里给 `UITabBarAppearance` 设 `configureWithDefaultBackground` + `systemChromeMaterial` 模糊，并同步 `scrollEdgeAppearance`（iOS 15+），底栏不再透明。

---

## 8. 追加修正（build 260）

- **没开 App 时「唤起并注入」无效** → 新增 `BackgroundRunner`（`beginBackgroundTask` / `endBackgroundTask`），`GameInjector.injectAndLaunch` 整段流程申请后台执行时间，避免 SL 被 `openApplication` 送到后台后立刻挂起、`opainject` 没跑完就被冻住。
- 动态注入且目标本来没跑时，注入完成后不再重复 `openApplication`（ensureTargetAppIsRunning 已把目标拉到前台）；目标原先在后台才 `launchApp` 切前台。
- 两种情形都靠 `trollfoolscli watch` 看门狗在目标退出后 `eject` 清理插件文件。


---

## 9. 追加修正（build 261）——修 build 260「目标 App 没开时卡在正在加载」

build 260 的回归表现：目标 App 没开 → 点「注入并启动」→ 一直停在「正在加载 1 个插件…」、游戏也没被拉起。修正：

1. **拉起改回主线程**：`ensureTargetAppIsRunning` 原来在后台线程直接调 `LSApplicationWorkspace.openApplication(withBundleID:)`；该接口需要从主线程调用（原版 `TempInjectManager.launchApp`、雪柳 `launchApp` 都是在主线程），后台线程调用会「返回 true 但不拉起」。新增 `InjectorV3.launchAppOnMain(bundleID:)`，`ensureTargetAppIsRunning` 与 `TempInjectManager.launchApp` 统一走它。
2. **进程出现后多等 2 秒再注入**：进程刚出现时 dyld 还在映射镜像，马上 `opainject` 容易失败甚至把目标带崩；等进程稳定并确认它还活着再注入。
3. **opainject 加 25 秒超时 + 最多试 2 次**：`Execute.rootSpawnWithOutputs` / `rootSpawn` 新增 `timeout:` 参数（默认 0 = 不限时，旧调用不变）；`runOpainject` 传 25 秒。超时或失败且目标仍活着时隔 2 秒重试一次。
4. **进度写回按钮标题**：`InjectorV3.dynamicProgressHandler` 把每一步（正在预处理插件 / 正在准备 CydiaSubstrate / 正在复制插件到目标 App / 正在拉起目标 App / 等待 App 启动… Ns / App 已启动，等待就绪 / 正在注入（opainject）/ 正在打开…）写到 `statusText`，再卡住时一眼看出停在哪一步。
5. **界面超时兜底**：`GameInjector` 每次任务装一个 100 秒兜底，到点强制复位按钮并弹「注入超时」，绝不会永远停在「正在加载…」。
6. **成功后统一跳转前台**：`manager.launchApp(bid:)` 现在内部走主线程 sync；动态 / 静态、目标原先在不在跑，成功之后都调一次（对已运行的目标只是「带到前台」，不会重启进程）。
7. 保留 build 259/260 的其余行为：动态注入不杀后台；`BackgroundRunner` 后台执行时间保活；`writeState` + `spawnWatchdog`（`trollfoolscli watch` → 退出自动 `eject`）。


---

## 10. 追加修正（build 262）——多路拉起 + 修复子进程管道死锁 + 结果/日志可视化

针对 261「目标 App 没开时仍唤不起游戏」：

1. **修 `AuxiliaryExecute` 死锁**：超时计时器原本和 `processSource` 共用串行队列 `processControlQueue`，一旦进程退出回调卡在 `stdoutSem.wait()`（例如 `opainject` 内 spawn 的 helper 孙进程持有 stdout/stderr 管道写端不关闭），计时器也永远执行不到，导致 261 加的 25s 超时失效、SL 永远停在「正在加载」。现改为：独立队列计时；超时或退出后等管道 EOF 最多各 3 秒，超时取消 `DispatchSourceRead`（由 cancel handler 关闭 fd 并 signal）。
2. **多路拉起（`AppLauncher`，在 `Execute.swift`，App 与 CLI 共用）**：
   - 第 1 路：主线程 `LSApplicationWorkspace.openApplication(withBundleID:)`；
   - 第 2 路：`SBSLaunchApplicationWithIdentifier`（dlopen `SpringBoardServices.framework`，主线程调用）——即使第 1 路把进程「只预热在后台」也补发一次，确保切到前台；
   - 第 3 路：独立子进程 `trollfoolscli launch <bid>`（CLI 新增 `launch` 子命令，支持 `--sbs`）。
   - 注入前确保切前台 + 稳定 2 秒再 `opainject`；注入成功后统一再发 `lsOpen` + `sbsLaunch`。
3. **结果弹窗显示真实执行详情**：注入详情（模式、`open=`/`sbs=`/`cli=` 返回值、pid、看门狗状态、跳转返回值、当前进程是否在运行）直接写进结果弹窗，失败时标题为「注入未完成」并附完整原因。
4. **运行日志页**：「高级选项 → 运行日志」可查看 `ImportEngine` 事件日志、最近一次注入详情，右上角「复制」一键复制版本/注入方式/详情/日志。
