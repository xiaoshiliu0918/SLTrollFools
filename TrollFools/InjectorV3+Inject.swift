//
//  InjectorV3+Inject.swift
//  TrollFools
//
//  Created by 82Flex on 2025/1/10.
//

import CocoaLumberjackSwift
import Foundation

extension InjectorV3 {
    enum Strategy: String, CaseIterable {
        case lexicographic
        case fast
        case preorder
        case postorder

        var localizedDescription: String {
            switch self {
            case .lexicographic: NSLocalizedString("Lexicographic", comment: "")
            case .fast: NSLocalizedString("Fast", comment: "")
            case .preorder: NSLocalizedString("Pre-order", comment: "")
            case .postorder: NSLocalizedString("Post-order", comment: "")
            }
        }
    }

    // MARK: - Injection Mode

    /// 注入方式（全局设置，存 `UserDefaults` 的 `InjectionMode` 键，可在设置页 / 注入页切换）。
    enum InjectionMode: String, CaseIterable {
        /// 雪柳（TrollGames）式**动态注入**：用随包的 `opainject` 对运行中的目标进程做
        /// `task_for_pid` + 远程 `dlopen`；不改目标主程序 Mach-O（不加 LC_LOAD_DYLIB，不生成 .bak）。
        case dynamic
        /// 原版 TrollFools **静态注入**：`insert_dylib` 写 `LC_LOAD_DYLIB` + `ldid` + `ct_bypass`，
        /// 落盘生效，重启后仍有效，直到被推出。
        case `static`

        var localizedDescription: String {
            switch self {
            case .dynamic: NSLocalizedString("Dynamic Injection", comment: "")
            case .static: NSLocalizedString("Static Injection", comment: "")
            }
        }

        var detailDescription: String {
            switch self {
            case .dynamic:
                NSLocalizedString("Dynamic: injects into the running app with opainject (task_for_pid + remote dlopen). Takes effect for the current run only; the app binary is left untouched.", comment: "")
            case .static:
                NSLocalizedString("Static: patches the app on disk with insert_dylib and re-signs it. The plug-in stays loaded after relaunch until ejected.", comment: "")
            }
        }
    }

    /// `UserDefaults` 中保存注入方式的键。
    static let injectionModeDefaultsKey = "InjectionMode"

    /// 当前注入方式（未设置时默认动态注入）。
    static var selectedInjectionMode: InjectionMode {
        get {
            guard let raw = UserDefaults.standard.string(forKey: injectionModeDefaultsKey),
                  let mode = InjectionMode(rawValue: raw)
            else {
                return .dynamic
            }
            return mode
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: injectionModeDefaultsKey)
        }
    }

    // MARK: - Instance Methods

    func inject(_ assetURLs: [URL], shouldPersist: Bool) throws {
        didUseMachOEnumerationFallback = false
        let preparedAssetURLs = try preprocessAssets(assetURLs)

        precondition(!preparedAssetURLs.isEmpty, "No asset to inject.")

        let bundleAssets = preparedAssetURLs
            .filter { $0.pathExtension.lowercased() == "bundle" }
        let linkedAssets = preparedAssetURLs
            .filter { $0.pathExtension.lowercased() == "dylib" || $0.pathExtension.lowercased() == "framework" }

        if Self.selectedInjectionMode == .dynamic {
            // 动态注入不需要（也不能）先杀进程：目标在跑就直接注入，没跑就拉起后再注入。
            try injectBundles(bundleAssets)
            try injectLinksDynamically(linkedAssets)
        } else {
            terminateApp()

            try injectBundles(bundleAssets)
            try injectDylibsAndFrameworks(linkedAssets)
        }

        if shouldPersist {
            try persist(preparedAssetURLs)
        }
    }

    // MARK: - Dynamic Injection (opainject)

    /// 动态注入流程的进度回调。由 `GameInjector` 设置，把当前步骤写到界面上的按钮标题里，
    /// 万一哪一步卡住，一眼就能看出停在哪。回调在后台线程上触发，实现方自己切主线程。
    static var dynamicProgressHandler: ((String) -> Void)?

    /// 把 `openApplicationWithBundleID:` 放到**主线程**执行并等它返回。
    ///
    /// 在后台线程直接调 `LSApplicationWorkspace` 的拉起接口，实测会出现「返回 true 但目标
    /// 并没有被拉起」的情况（build 260 的回归）；原版 TrollFools 的「注入并启动」
    /// （`TempInjectManager.launchApp` 在 main 上调用）和雪柳的 `launchApp` 都是在主线程调用的。
    @discardableResult
    static func launchAppOnMain(bundleID: String) -> Bool {
        let open: () -> Bool = {
            LSApplicationWorkspace.default().openApplication(withBundleID: bundleID)
        }
        if Thread.isMainThread { return open() }
        return DispatchQueue.main.sync(execute: open)
    }

    /// 与雪柳 `DynamicInjector.prepareDylib` 相同的判据：目标主程序是否已链接 CydiaSubstrate。
    fileprivate func targetLinksCydiaSubstrate() -> Bool {
        guard let dylibs = try? loadedDylibsOfMachO(executableURL) else {
            return false
        }
        return dylibs.contains { dylib in
            dylib.lowercased().hasSuffix("/cydiasubstrate")
        }
    }

    /// 雪柳式动态注入：准备插件与 substrate → 复制进目标 `Frameworks/` → 确保目标在运行 →
    /// `opainject <pid> <dylib>`（root persona，等价于雪柳的 `DynamicInjector.inject`）。
    fileprivate func injectLinksDynamically(_ assetURLs: [URL]) throws {
        guard !assetURLs.isEmpty else {
            return
        }

        // 1. 预处理插件：substrate 依赖改写到 @executable_path/Frameworks/...，再 ldid 伪签 + ct_bypass
        Self.dynamicProgressHandler?("正在预处理插件…")
        try assetURLs.forEach {
            try standardizeLoadCommandDylibToSubstrate($0)
            try applyCoreTrustBypass($0)
        }

        // 2. 准备 CydiaSubstrate.framework（目标已链接时跳过，对应雪柳的分支判断）
        var resourceURLs: [URL] = []
        if targetLinksCydiaSubstrate() {
            DDLogInfo("Target already links CydiaSubstrate, skip installing substrate", ddlog: logger)
        } else {
            Self.dynamicProgressHandler?("正在准备 CydiaSubstrate…")
            let substrateFwkURL = try prepareSubstrate()
            resourceURLs.append(substrateFwkURL)
        }
        resourceURLs += assetURLs

        // 3. 复制到目标 App 的 Frameworks/ 并 chown 33:33（dlopen 时按 @executable_path/Frameworks 解析）
        Self.dynamicProgressHandler?("正在复制插件到目标 App…")
        try copyfiles(resourceURLs)

        // 4. 运行时注入
        let dylibURLs = try injectableDylibURLs(of: assetURLs)
        guard !dylibURLs.isEmpty else {
            DDLogInfo("No dylib to inject at runtime", ddlog: logger)
            return
        }

        // opainject 最多试两次：目标刚起来时偶发 task_for_pid / 远程线程失败，
        // 只要目标还活着就隔 2 秒重试一次；目标已经退出就直接把错误抛出去。
        var lastError: Swift.Error?
        for attempt in 1 ... 2 {
            let pids = try ensureTargetAppIsRunning()
            guard let pid = pids.first else {
                throw Error.generic(NSLocalizedString("Unable to locate the target process.", comment: ""))
            }
            Self.dynamicProgressHandler?(attempt == 1 ? "正在注入（opainject）…" : "正在注入（重试 \(attempt)/2）…")

            // 等待就绪期间目标可能已经退出/被回收，注入前再确认一次 pid 还活着
            guard ProcessUtil.pidsOfApp(at: bundleURL).contains(pid) else {
                lastError = Error.generic(NSLocalizedString("The target application exited before injection.", comment: ""))
                continue
            }

            do {
                for dylibURL in dylibURLs {
                    try runOpainject(pid: pid, dylibURL: dylibURL)
                }
                lastError = nil
                break
            } catch {
                lastError = error
                DDLogWarn("opainject attempt \(attempt) failed: \(error.localizedDescription)", ddlog: logger)
                if attempt < 2 {
                    guard !ProcessUtil.pidsOfApp(at: bundleURL).isEmpty else { break }
                    Thread.sleep(forTimeInterval: 2.0)
                }
            }
        }
        if let lastError = lastError {
            throw lastError
        }
    }

    /// 插件在目标 App 内的绝对路径（`Frameworks/<name>.dylib` 或 `Frameworks/<name>.framework/<name>`）。
    fileprivate func injectableDylibURLs(of assetURLs: [URL]) throws -> [URL] {
        var result: [URL] = []
        for assetURL in assetURLs {
            let targetURL = frameworksDirectoryURL.appendingPathComponent(assetURL.lastPathComponent)
            if checkIsBundle(assetURL) {
                // .framework 真正可 dlopen 的是 framework 目录里的同名二进制
                let machOURL = try locateExecutableInBundle(targetURL)
                result.append(machOURL)
            } else {
                result.append(targetURL)
            }
        }
        return result
    }

    /// 目标未运行则拉起并等进程出现（对应雪柳的 `launchApp` + `waitForAppLaunch`）。
    fileprivate func ensureTargetAppIsRunning() throws -> [pid_t] {
        var pids = ProcessUtil.pidsOfApp(at: bundleURL)
        if !pids.isEmpty {
            DDLogInfo("Target app is already running: \(pids)", ddlog: logger)
            return pids
        }

        DDLogInfo("Target app is not running, launching \(appID ?? "")", ddlog: logger)
        Self.dynamicProgressHandler?("正在拉起目标 App…")
        // 必须在主线程拉起：后台线程直接调 openApplicationWithBundleID 会「返回 true 但不拉起」
        guard Self.launchAppOnMain(bundleID: appID) else {
            throw Error.generic(NSLocalizedString("Unable to launch the target application.", comment: ""))
        }

        // 等进程出现（最多 40 秒），期间每秒刷新一次进度文字
        let waitSeconds: TimeInterval = 40
        let waitDeadline = Date().addingTimeInterval(waitSeconds)
        var lastReport = Date.distantPast
        while true {
            Thread.sleep(forTimeInterval: 0.2)
            pids = ProcessUtil.pidsOfApp(at: bundleURL)
            if !pids.isEmpty {
                break
            }
            if Date() >= waitDeadline {
                break
            }
            if Date().timeIntervalSince(lastReport) >= 1.0 {
                lastReport = Date()
                let waited = Int(max(0, waitSeconds - waitDeadline.timeIntervalSinceNow))
                Self.dynamicProgressHandler?("等待 App 启动… \(waited)s")
            }
        }

        guard !pids.isEmpty else {
            throw Error.generic(NSLocalizedString("The target application did not launch in time.", comment: ""))
        }

        // 进程刚出现时主线程还在 dyld 里映射镜像：马上 opainject 容易失败、甚至把目标带崩
        // （雪柳的 waitForAppLaunch 是进程一出现就注入）。这里多等 2 秒让进程稳定下来。
        Self.dynamicProgressHandler?("App 已启动，等待就绪…")
        let readyDeadline = Date().addingTimeInterval(2.0)
        while Date() < readyDeadline {
            Thread.sleep(forTimeInterval: 0.25)
        }

        pids = ProcessUtil.pidsOfApp(at: bundleURL)
        guard !pids.isEmpty else {
            throw Error.generic(NSLocalizedString("The target application exited right after launch.", comment: ""))
        }
        return pids
    }

    /// root persona 运行 `opainject <pid> <dylib>`。
    ///
    /// `Execute.rootSpawnWithOutputs` 与雪柳的 `SpawnExecutor.rootSpawn` 是同一套：
    /// `posix_spawnattr_set_persona_np(..., 99, OVERRIDE)` + uid/gid 0 + `DISABLE_TWEAKS=1`；
    /// `opainject` 自身签名里已带 `task_for_pid-allow` / `com.apple.system-task-ports` /
    /// `com.apple.private.thread-set-state` 等 entitlements。
    ///
    /// 加 25 秒超时：opainject 对刚启动的进程偶发会卡在「等远程线程结束」，没有超时的话
    /// 界面就会一直停在「正在加载」。
    fileprivate func runOpainject(pid: pid_t, dylibURL: URL) throws {
        let opainjectURL = try Self.opainjectBinaryURL()
        let receipt = try Execute.rootSpawnWithOutputs(
            binary: opainjectURL.path,
            arguments: [String(pid), dylibURL.path],
            timeout: 25,
            ddlog: logger
        )

        let output = [receipt.stdout, receipt.stderr]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        if !output.isEmpty {
            DDLogVerbose("opainject output: \(output)", ddlog: logger)
        }

        if receipt.error == .timeout {
            throw Error.generic(NSLocalizedString("opainject timed out (the target process did not become ready in time).", comment: ""))
        }

        guard case let .exit(code) = receipt.terminationReason, code == EXIT_SUCCESS else {
            try throwCommandFailure("opainject", reason: receipt.terminationReason)
        }

        // 与雪柳宿主 App 相同的失败判据：输出里出现 "dlopen failed" 即失败
        if output.range(of: "dlopen failed", options: [.caseInsensitive]) != nil {
            throw Error.generic(String(format: NSLocalizedString("opainject failed: %@", comment: ""), output))
        }

        DDLogInfo("Injected \(dylibURL.lastPathComponent) into pid \(pid)", ddlog: logger)
    }

    // MARK: - Private Methods

    fileprivate func injectBundles(_ assetURLs: [URL]) throws {
        guard !assetURLs.isEmpty else {
            return
        }

        for assetURL in assetURLs {
            let targetURL = bundleURL.appendingPathComponent(assetURL.lastPathComponent)

            try cmdCopy(from: assetURL, to: targetURL, clone: true, overwrite: true)
            try cmdChangeOwnerToInstalld(targetURL, recursively: true)
        }
    }

    fileprivate func injectDylibsAndFrameworks(_ assetURLs: [URL]) throws {
        guard !assetURLs.isEmpty else {
            return
        }

        try assetURLs.forEach {
            try standardizeLoadCommandDylibToSubstrate($0)
            try applyCoreTrustBypass($0)
        }

        let substrateFwkURL = try prepareSubstrate()
        guard let targetMachO = try locateAvailableMachO() else {
            DDLogError("All Mach-Os are protected", ddlog: logger)

            throw Error.generic(NSLocalizedString("No eligible framework found.\n\nIt is usually not a bug with TrollFools itself, but rather with the target app. You may re-install that from App Store. You can’t use TrollFools with apps installed via “Asspp” or tweaks like “NoAppThinning”.", comment: ""))
        }

        DDLogInfo("Best matched Mach-O is \(targetMachO.path)", ddlog: logger)

        let resourceURLs: [URL] = [substrateFwkURL] + assetURLs
        try makeAlternate(targetMachO)
        do {
            try copyfiles(resourceURLs)
            for assetURL in assetURLs {
                try insertLoadCommandOfAsset(assetURL, to: targetMachO)
            }
            try applyCoreTrustBypass(targetMachO)
        } catch {
            try? restoreAlternate(targetMachO)
            try? batchRemove(resourceURLs)
            throw error
        }
    }

    // MARK: - Core Trust

    fileprivate func applyCoreTrustBypass(_ target: URL) throws {
        let isFramework = checkIsBundle(target)

        let machO: URL
        if isFramework {
            machO = try locateExecutableInBundle(target)
        } else {
            machO = target
        }

        try cmdCoreTrustBypass(machO, teamID: teamID)
        try cmdChangeOwnerToInstalld(target, recursively: isFramework)
    }

    // MARK: - Cydia Substrate

    fileprivate static func substrateZipURL() throws -> URL {
        try findResource(substrateFwkName, fileExtension: "zip")
    }

    fileprivate func prepareSubstrate() throws -> URL {
        try FileManager.default.unzipItem(at: try Self.substrateZipURL(), to: temporaryDirectoryURL)

        let fwkURL = temporaryDirectoryURL.appendingPathComponent(Self.substrateFwkName)
        try markBundlesAsInjected([fwkURL], privileged: false)

        let machO = fwkURL.appendingPathComponent(Self.substrateName)

        try cmdCoreTrustBypass(machO, teamID: teamID)
        try cmdChangeOwnerToInstalld(fwkURL, recursively: true)

        return fwkURL
    }

    fileprivate func standardizeLoadCommandDylibToSubstrate(_ assetURL: URL) throws {
        let machO: URL
        if checkIsBundle(assetURL) {
            machO = try locateExecutableInBundle(assetURL)
        } else {
            machO = assetURL
        }

        let dylibs = try loadedDylibsOfMachO(machO)
        for dylib in dylibs {
            if Self.ignoredDylibAndFrameworkNames.firstIndex(where: { dylib.lowercased().hasSuffix("/\($0)") }) != nil {
                try cmdChangeLoadCommandDylib(machO, from: dylib, to: "@executable_path/Frameworks/\(Self.substrateFwkName)/\(Self.substrateName)")
            }
        }
    }

    // MARK: - Load Commands

    func loadCommandNameOfAsset(_ assetURL: URL) throws -> String {
        var name = "@rpath/"

        if checkIsBundle(assetURL) {
            precondition(assetURL.pathExtension == "framework", "Invalid framework: \(assetURL.path)")
            let machO = try locateExecutableInBundle(assetURL)
            name += machO.pathComponents.suffix(2).joined(separator: "/") // @rpath/XXX.framework/XXX
            precondition(name.contains(".framework/"), "Invalid framework name: \(name)")
        } else {
            precondition(assetURL.pathExtension == "dylib", "Invalid dylib: \(assetURL.path)")
            name += assetURL.lastPathComponent
            precondition(name.hasSuffix(".dylib"), "Invalid dylib name: \(name)") // @rpath/XXX.dylib
        }

        return name
    }

    fileprivate func insertLoadCommandOfAsset(_ assetURL: URL, to target: URL) throws {
        let name = try loadCommandNameOfAsset(assetURL)

        try cmdInsertLoadCommandRuntimePath(target, name: "@executable_path/Frameworks")
        try cmdInsertLoadCommandDylib(target, name: name, weak: useWeakReference)
        try standardizeLoadCommandDylib(target, to: name)
    }

    fileprivate func standardizeLoadCommandDylib(_ target: URL, to name: String) throws {
        precondition(name.hasPrefix("@rpath/"), "Invalid dylib name: \(name)")

        let itemName = String(name[name.index(name.startIndex, offsetBy: 7)...])
        let dylibs = try loadedDylibsOfMachO(target)

        for dylib in dylibs {
            if dylib.hasSuffix("/" + itemName) {
                try cmdChangeLoadCommandDylib(target, from: dylib, to: name)
            }
        }
    }

    // MARK: - Path Clone

    fileprivate func copyfiles(_ assetURLs: [URL]) throws {
        let targetURLs = assetURLs.map {
            frameworksDirectoryURL.appendingPathComponent($0.lastPathComponent)
        }

        for (assetURL, targetURL) in zip(assetURLs, targetURLs) {
            try cmdCopy(from: assetURL, to: targetURL, clone: true, overwrite: true)
            try cmdChangeOwnerToInstalld(targetURL, recursively: checkIsDirectory(assetURL))
        }
    }

    fileprivate func batchRemove(_ assetURLs: [URL]) throws {
        try assetURLs.forEach {
            try cmdRemove($0, recursively: checkIsDirectory($0))
        }
    }

    // MARK: - Path Finder

    fileprivate func locateAvailableMachO() throws -> URL? {
        let allMachOs = try frameworkMachOsInBundle(bundleURL)

        DDLogInfo("Mach-O scan: \(allMachOs.count) candidates in \(bundleURL.lastPathComponent)", ddlog: logger)

        var selectedMachO: URL?
        var encryptedCount = 0
        var unreadableCount = 0
        for (index, machO) in allMachOs.enumerated() {
            let fileSize = (try? machO.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(fileSize), countStyle: .file)

            do {
                let isProtected = try isProtectedMachO(machO)
                if isProtected {
                    encryptedCount += 1
                    DDLogInfo("  [\(index + 1)/\(allMachOs.count)] ENCRYPTED \(machO.lastPathComponent) (\(sizeStr))", ddlog: logger)
                } else {
                    DDLogInfo("  [\(index + 1)/\(allMachOs.count)] AVAILABLE \(machO.lastPathComponent) (\(sizeStr))", ddlog: logger)
                    if selectedMachO == nil {
                        selectedMachO = machO
                    }
                }
            } catch {
                unreadableCount += 1
                DDLogError("  [\(index + 1)/\(allMachOs.count)] UNREADABLE \(machO.lastPathComponent) (\(sizeStr)): \(error)", ddlog: logger)
            }
        }

        if let selected = selectedMachO {
            DDLogInfo("Selected Mach-O: \(selected.lastPathComponent)", ddlog: logger)
        } else {
            DDLogError(
                "No available Mach-O found: \(encryptedCount) encrypted, \(unreadableCount) unreadable, \(allMachOs.count - encryptedCount - unreadableCount) unavailable",
                ddlog: logger
            )
        }

        return selectedMachO
    }

    fileprivate static func findResource(_ name: String, fileExtension: String) throws -> URL {
        if let url = Bundle.main.url(forResource: name, withExtension: fileExtension) {
            return url
        }
        if let firstArg = ProcessInfo.processInfo.arguments.first {
            let execURL = URL(fileURLWithPath: firstArg)
                .deletingLastPathComponent()
                .appendingPathComponent(name)
                .appendingPathExtension(fileExtension)
            if FileManager.default.isReadableFile(atPath: execURL.path) {
                return execURL
            }
        }
        if let tfProxy = LSApplicationProxy(forIdentifier: Constants.gAppIdentifier),
           let tfBundleURL = tfProxy.bundleURL()
        {
            let execURL = tfBundleURL
                .appendingPathComponent(name)
                .appendingPathExtension(fileExtension)
            if FileManager.default.isReadableFile(atPath: execURL.path) {
                return execURL
            }
        }
        throw Error.generic(String(format: NSLocalizedString("Missing bundled resource: %@", comment: ""), name))
    }
}
