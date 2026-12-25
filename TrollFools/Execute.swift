//
//  Execute.swift
//  TrollFools
//
//  Created by Lessica on 2024/7/19.
//

import CocoaLumberjackSwift
import Foundation

enum Execute {
    @discardableResult
    static func rootSpawn(
        binary: String,
        arguments: [String] = [],
        environment: [String: String] = [:],
        timeout: Double = 0,
        ddlog: DDLog = .sharedInstance
    ) throws -> AuxiliaryExecute.TerminationReason {
        let receipt = AuxiliaryExecute.spawn(
            command: binary,
            args: arguments,
            environment: environment.merging([
                "DISABLE_TWEAKS": "1",
            ], uniquingKeysWith: { $1 }),
            personaOptions: .init(uid: 0, gid: 0),
            timeout: timeout,
            ddlog: ddlog
        )
        if !receipt.stdout.isEmpty {
            DDLogVerbose("Process \(receipt.pid) output: \(receipt.stdout)", ddlog: ddlog)
        }
        if !receipt.stderr.isEmpty {
            DDLogVerbose("Process \(receipt.pid) error: \(receipt.stderr)", ddlog: ddlog)
        }
        return receipt.terminationReason
    }

    static func rootSpawnWithOutputs(
        binary: String,
        arguments: [String] = [],
        environment: [String: String] = [:],
        timeout: Double = 0,
        ddlog: DDLog = .sharedInstance
    ) throws -> AuxiliaryExecute.ExecuteReceipt {
        let receipt = AuxiliaryExecute.spawn(
            command: binary,
            args: arguments,
            environment: environment.merging([
                "DISABLE_TWEAKS": "1",
            ], uniquingKeysWith: { $1 }),
            personaOptions: .init(uid: 0, gid: 0),
            timeout: timeout,
            ddlog: ddlog
        )
        if !receipt.stdout.isEmpty {
            DDLogVerbose("Process \(receipt.pid) output: \(receipt.stdout)", ddlog: ddlog)
        }
        if !receipt.stderr.isEmpty {
            DDLogVerbose("Process \(receipt.pid) error: \(receipt.stderr)", ddlog: ddlog)
        }
        return receipt
    }
}

// MARK: - Process Utilities

/// 基于 sysctl 的进程枚举。
///
/// 旧实现用 `kinfo_proc.p_comm` 比对进程名，而 `p_comm` 被内核截断到 15 字节
/// （`UnityFramework`、同名 demo、同一引擎产出的多个游戏都会撞车），
/// 会出现“杀错进程”或“永远等不到目标退出”。
/// 这里读取 `KERN_PROCARGS2` 的 argv[0]（完整可执行文件路径），按
/// `<Bundle>.app/<Executable>` 精确匹配。
///
/// 该文件同时被 App 与 trollfoolscli 两个 target 编译，因此两边共用同一套判定。
enum ProcessUtil {

    /// 进程的可执行文件路径（argv[0]）；无权限或进程已退出时返回 nil。
    static func executablePath(of pid: pid_t) -> String? {
        guard pid > 1 else { return nil }

        var argMax: Int32 = 0
        var argMaxSize = MemoryLayout<Int32>.size
        var mib: [Int32] = [CTL_KERN, KERN_ARGMAX]
        guard sysctl(&mib, 2, &argMax, &argMaxSize, nil, 0) == 0, argMax > 0 else {
            return nil
        }

        var buffer = [UInt8](repeating: 0, count: Int(argMax))
        var bufferSize = buffer.count
        var mib2: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        guard sysctl(&mib2, 3, &buffer, &bufferSize, nil, 0) == 0,
              bufferSize > MemoryLayout<Int32>.size
        else { return nil }

        // 缓冲区开头是 int argc，紧跟 argv[0] 的 NUL 结尾字符串。
        let start = MemoryLayout<Int32>.size
        var end = start
        while end < bufferSize, buffer[end] != 0 { end += 1 }
        guard end > start else { return nil }
        return String(bytes: buffer[start..<end], encoding: .utf8)
    }

    /// 当前所有 pid（不含 kernel / launchd）。
    static func allPids() -> [pid_t] {
        allProcesses().map { $0.pid }
    }

    /// 进程表：pid + 内核里的 `p_comm`（截断到 15 字节）。
    ///
    /// `p_comm` 不够精确，但**足够做粗筛**：看门狗每秒轮询一次，
    /// 若对 500+ 个进程逐个读 `KERN_PROCARGS2`（每次一个 sysctl + 一块 ARG_MAX 缓冲），
    /// CPU 占用相当可观。先用 comm 命中 1~3 个候选，再走完整路径确认。
    static func allProcesses() -> [(pid: pid_t, comm: String)] {
        var size = 0
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return [] }

        let capacity = size / MemoryLayout<kinfo_proc>.stride
        guard capacity > 0 else { return [] }
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
        guard sysctl(&mib, 3, &procs, &size, nil, 0) == 0 else { return [] }

        let actual = min(size / MemoryLayout<kinfo_proc>.stride, procs.count)
        var result: [(pid: pid_t, comm: String)] = []
        result.reserveCapacity(actual)
        for index in 0..<actual {
            let pid = procs[index].kp_proc.p_pid
            guard pid > 1 else { continue }
            let comm = withUnsafeBytes(of: procs[index].kp_proc.p_comm) { rawBuffer -> String in
                guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: CChar.self) else {
                    return ""
                }
                return String(cString: base)
            }
            result.append((pid, comm))
        }
        return result
    }

    static func executableName(of bundleURL: URL) -> String {
        let infoURL = bundleURL.appendingPathComponent("Info.plist")
        if let dict = NSDictionary(contentsOf: infoURL),
           let name = dict["CFBundleExecutable"] as? String,
           !name.isEmpty
        {
            return name
        }
        return bundleURL.deletingPathExtension().lastPathComponent
    }

    /// 指定 .app 当前在跑的所有 pid。
    static func pidsOfApp(at bundleURL: URL) -> [pid_t] {
        let bundlePath = bundleURL.resolvingSymlinksInPath().path
        let execName = executableName(of: bundleURL)
        let expected = bundlePath + "/" + execName
        // 兼容 /private/var 与 /var 两种前缀形态：再兜一层 "Xxx.app/Xxx" 后缀匹配。
        let suffix = "/" + bundleURL.lastPathComponent + "/" + execName
        // 先用内核 comm（截断到 15 字节）粗筛，避免对整张进程表读 PROCARGS2。
        // 注意 p_comm 是按**字节**截断的：非 ASCII 可执行名可能被切在半个字符上，
        // 粗筛会全部落空，这种情况下退回全表精确匹配（慢但不漏）。
        let isASCII = execName.utf8.allSatisfy { $0 < 0x80 }
        let commCandidate = String(execName.prefix(15))

        var result: [pid_t] = []
        for entry in allProcesses() {
            if isASCII, entry.comm != commCandidate { continue }
            guard let path = executablePath(of: entry.pid) else { continue }
            if path == expected || path.hasSuffix(suffix) {
                result.append(entry.pid)
            }
        }
        return result
    }

    /// 结束指定 .app 的所有进程，返回成功发送信号的进程数。
    @discardableResult
    static func killApp(at bundleURL: URL, signal: Int32 = SIGKILL) -> Int {
        let current = getpid()
        var killed = 0
        for pid in pidsOfApp(at: bundleURL) where pid != current {
            if kill(pid, signal) == 0 { killed += 1 }
        }
        return killed
    }
}

// MARK: - App 拉起（多路兜底）

/// 在**主线程**执行 LSApplicationWorkspace 的 `openApplicationWithBundleID:`。
///
/// `LSApplicationWorkspace` 系列方法属于 UIKit 体系，后台线程直接调用时
/// 会「返回 true 但目标并没有被拉起」（SL 260 起从后台线程调用后，目标未运行的场景开始唤不起）。
enum AppLauncher {
    /// 主线程调 `LSApplicationWorkspace.openApplicationWithBundleID:`，返回系统返回值。
    @discardableResult
    static func lsOpen(bundleID: String) -> Bool {
        let work: () -> Bool = {
            LSApplicationWorkspace.default().openApplication(withBundleID: bundleID)
        }
        if Thread.isMainThread { return work() }
        return DispatchQueue.main.sync(execute: work)
    }

    /// 主线程调 SpringBoardServices 的 C 接口 `SBSLaunchApplicationWithIdentifier`。
    /// 返回错误码（0 表示成功）。该接口直接走 SpringBoard 的启动服务，不做「仅预启动到后台」的优化。
    @discardableResult
    static func sbsLaunch(bundleID: String) -> Int32? {
        typealias SBSLaunchFn = @convention(c) (CFString, Bool) -> Int32
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices", RTLD_NOW) else {
            return nil
        }
        guard let sym = dlsym(handle, "SBSLaunchApplicationWithIdentifier") else {
            dlclose(handle)
            return nil
        }
        let fn = unsafeBitCast(sym, to: SBSLaunchFn.self)
        let work: () -> Int32 = { fn(bundleID as CFString, false) }
        let code: Int32
        if Thread.isMainThread {
            code = work()
        } else {
            code = DispatchQueue.main.sync(execute: work)
        }
        dlclose(handle)
        return code
    }

    /// 用子进程调一次 LSApplicationWorkspace（独立进程的 LSApplicationWorkspace 上下文与 App 不同，
    /// 有些场景主 App 内调不生效时，子进程能拉起）。返回子进程 exit code；没装到 CLI 时返回 nil。
    static func openViaSubprocess(cliBinaryURL: URL?, bundleID: String) -> Int32? {
        guard let cliURL = cliBinaryURL else { return nil }
        let receipt = AuxiliaryExecute.spawn(
            command: cliURL.path,
            args: ["launch", bundleID],
            timeout: 15
        )
        if case let .exit(code) = receipt.terminationReason {
            return code
        }
        return -999
    }

    /// 一站式「确保目标在运行并被拉到前台」：
    /// - 原本没在跑：依次尝试 LSApplicationWorkspace → SBSLaunch → 子进程，等到 pid 出现且稳定后再返回。
    /// - 原本已在跑：按 `bringToFront` 决定要不要顺带切到前台。
    /// 返回 `(pids, stepsDescription)`，stepsDescription 记录每一跳的真实返回值供诊断。
    static func ensureRunning(
        bundleID: String,
        bundleURL: URL,
        bringToFront: Bool = true,
        cliBinaryURL: URL? = nil,
        timeout: TimeInterval = 35
    ) -> (pids: [pid_t], report: String) {
        var report: [String] = []
        var pids = ProcessUtil.pidsOfApp(at: bundleURL)
        if !pids.isEmpty {
            report.append("已在运行 pid=\(pids.map { String($0) }.joined(separator: ","))")
            if bringToFront {
                let ok = lsOpen(bundleID: bundleID)
                report.append("切前台 open=\(ok ? 1 : 0)")
            }
            return (pids, report.joined(separator: "；"))
        }

        let deadline = Date().addingTimeInterval(timeout)

        // 第 1 路：主线程 LSApplicationWorkspace.openApplicationWithBundleID
        let ok1 = lsOpen(bundleID: bundleID)
        report.append("open=\(ok1 ? 1 : 0)")
        pids = waitForPids(bundleURL: bundleURL, timeout: min(4, max(0, deadline.timeIntervalSinceNow)))

        // 第 2 路：SBSLaunchApplicationWithIdentifier（直接找 SpringBoard 启动到前台）。
        // 注意：即使第 1 路已经返回 true，也可能是「只预热在后台、没到前台」，所以这里也补调一次 sbs。
        let code = sbsLaunch(bundleID: bundleID)
        report.append("sbs=\(code.map { String($0) } ?? "nil")")
        if pids.isEmpty {
            pids = waitForPids(bundleURL: bundleURL, timeout: min(6, max(0, deadline.timeIntervalSinceNow)))
        }

        // 第 3 路：子进程 trollfoolscli launch <bid>（独立进程的 LaunchServices 上下文）
        if pids.isEmpty {
            let c = openViaSubprocess(cliBinaryURL: cliBinaryURL, bundleID: bundleID)
            report.append("cli=\(c.map { String($0) } ?? "nil")")
            pids = waitForPids(bundleURL: bundleURL, timeout: max(0, deadline.timeIntervalSinceNow))
        }

        guard !pids.isEmpty else {
            report.append("未等到进程")
            return ([], report.joined(separator: "；"))
        }

        report.append("pid=\(pids.map { String($0) }.joined(separator: ","))")
        // 等 dyld 映射完成，避免太早注入导致目标闪退或 dlopen 失败
        Thread.sleep(forTimeInterval: 2.0)
        pids = ProcessUtil.pidsOfApp(at: bundleURL)
        return (pids, report.joined(separator: "；"))
    }

    static func waitForPids(bundleURL: URL, timeout: TimeInterval) -> [pid_t] {
        let deadline = Date().addingTimeInterval(timeout)
        var pids = ProcessUtil.pidsOfApp(at: bundleURL)
        while pids.isEmpty, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.25)
            pids = ProcessUtil.pidsOfApp(at: bundleURL)
        }
        return pids
    }
}
