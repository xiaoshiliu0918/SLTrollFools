//
//  InjectorV3+Eject.swift
//  TrollFools
//
//  Created by 82Flex on 2025/1/10.
//

import CocoaLumberjackSwift
import Foundation

extension InjectorV3 {
    // MARK: - Instance Methods

    func ejectAll(shouldDesist: Bool) throws {
        var assetURLs: [URL]

        assetURLs = injectedAssetURLsInBundle(bundleURL)
        if !assetURLs.isEmpty {
            try eject(assetURLs, shouldDesist: shouldDesist)
        }

        if shouldDesist {
            assetURLs = persistedAssetURLs(bid: appID)
            if !assetURLs.isEmpty {
                desist(assetURLs)
            }
        }
    }

    func eject(_ assetURLs: [URL], shouldDesist: Bool) throws {
        precondition(!assetURLs.isEmpty, "No asset to eject.")
        terminateApp()

        if shouldDesist {
            desist(assetURLs)
        } else {
            persistIfNecessary(assetURLs)
        }

        try ejectBundles(assetURLs
            .filter { $0.pathExtension.lowercased() == "bundle" })

        try ejectDylibsAndFrameworks(assetURLs
            .filter { $0.pathExtension.lowercased() == "dylib" || $0.pathExtension.lowercased() == "framework" })
    }

    // MARK: - Private Methods

    fileprivate func ejectBundles(_ assetURLs: [URL]) throws {
        guard !assetURLs.isEmpty else {
            return
        }

        for assetURL in assetURLs {
            guard checkIsInjectedBundle(assetURL) else {
                continue
            }

            try? cmdRemove(assetURL, recursively: true)
        }
    }

    fileprivate func ejectDylibsAndFrameworks(_ assetURLs: [URL]) throws {
        guard !assetURLs.isEmpty else {
            return
        }

        // 旧版静态注入：只有存在 `.troll-fools.bak` 备份的 Mach-O 才被我们改过 load command，
        // 才需要摘 LC / 重签。动态注入（opainject）从不改写 Mach-O，所以这里可能为空。
        let legacyTargetURLs = try collectModifiedMachOs()
        if !legacyTargetURLs.isEmpty {
            DDLogInfo("Legacy modified Mach-Os \(legacyTargetURLs.map { $0.path })", ddlog: logger)

            for assetURL in assetURLs {
                try legacyTargetURLs.forEach {
                    try removeLoadCommandOfAsset(assetURL, from: $0)
                }
            }

            try legacyTargetURLs.forEach {
                try cmdCoreTrustBypass($0, teamID: teamID)
                try cmdChangeOwnerToInstalld($0)
            }
        }

        // 动态注入没有 load command 可摘，还原 = 删掉复制进 Frameworks/ 的插件文件。
        for assetURL in assetURLs {
            let isDirectory = checkIsDirectory(assetURL) || assetURL.pathExtension.lowercased() == "framework"
            try? cmdRemove(assetURL, recursively: isDirectory)
        }

        if !hasInjectedAsset {
            // 旧版静态注入的备份（如果存在）整体回滚
            try legacyTargetURLs.forEach { try restoreAlternate($0) }

            let substrateFwkURL = bundleURL.appendingPathComponent("Frameworks/\(Self.substrateFwkName)", isDirectory: true)
            try? cmdRemove(substrateFwkURL, recursively: true)
        }
    }

    fileprivate func collectModifiedMachOs() throws -> [URL] {
        try frameworkMachOsInBundle(bundleURL)
            .filter { hasAlternate($0) }.elements
    }

    // MARK: - Load Commands

    fileprivate func removeLoadCommandOfAsset(_ assetURL: URL, from target: URL) throws {
        let name = try loadCommandNameOfAsset(assetURL)
        try cmdRemoveLoadCommandDylib(target, name: name)
    }
}
