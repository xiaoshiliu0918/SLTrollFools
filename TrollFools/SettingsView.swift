//
//  SettingsView.swift
//  TrollFools
//
//  Created by Lessica on 2024/7/28.
//

import SwiftUI
import UIKit

/// 「高级选项」—— N2「原生 · 精致」风格：
///   · 注入方式 = 打勾单选列表（★ 与注入页共用同一个 UserDefaults 键，改哪边都一样）
///   · 注入策略 = 系统菜单 Picker（右侧当前值 + ⇅）
///   · 静态注入开关 = 系统 Toggle（靛蓝 tint）
///   · 触感反馈 = 全局开关（关闭后所有选择/按钮/结果震动都不再触发）
///
/// 两种进入方式：
///   · `SettingsView(bid:appName:)` —— 从「应用」页右上角齿轮弹出（bid 为空表示还没选目标 App，策略/开关暂不可用）
///   · `SettingsView(app)`           —— 旧页面（OptionView）沿用，行为不变
struct SettingsView: View {

    private let bid: String
    private let appName: String?

    init(_ app: App) {
        self.bid = app.bid
        self.appName = app.name
        _useWeakReference = AppStorage(wrappedValue: true, "UseWeakReference-\(app.bid)")
        _preferMainExecutable = AppStorage(wrappedValue: false, "PreferMainExecutable-\(app.bid)")
        _useFrameworkEnumerationFallback = AppStorage(wrappedValue: true, "UseFrameworkEnumerationFallback-\(app.bid)")
        _injectStrategy = AppStorage(wrappedValue: .lexicographic, "InjectStrategy-\(app.bid)")
        _injectionModeRaw = AppStorage(wrappedValue: InjectorV3.InjectionMode.dynamic.rawValue, InjectorV3.injectionModeDefaultsKey)
        _hapticsEnabled = AppStorage(wrappedValue: true, Haptics.enabledKey)
    }

    init(bid: String, appName: String?) {
        self.bid = bid
        self.appName = appName
        _useWeakReference = AppStorage(wrappedValue: true, "UseWeakReference-\(bid)")
        _preferMainExecutable = AppStorage(wrappedValue: false, "PreferMainExecutable-\(bid)")
        _useFrameworkEnumerationFallback = AppStorage(wrappedValue: true, "UseFrameworkEnumerationFallback-\(bid)")
        _injectStrategy = AppStorage(wrappedValue: .lexicographic, "InjectStrategy-\(bid)")
        _injectionModeRaw = AppStorage(wrappedValue: InjectorV3.InjectionMode.dynamic.rawValue, InjectorV3.injectionModeDefaultsKey)
        _hapticsEnabled = AppStorage(wrappedValue: true, Haptics.enabledKey)
    }

    @AppStorage var useWeakReference: Bool
    @AppStorage var preferMainExecutable: Bool
    @AppStorage var useFrameworkEnumerationFallback: Bool
    @AppStorage var injectStrategy: InjectorV3.Strategy
    @AppStorage var injectionModeRaw: String
    @AppStorage var hapticsEnabled: Bool

    @Environment(\.presentationMode) private var presentationMode

    /// 是否已选定目标 App（策略与静态注入开关都是按 App 存的）。
    private var hasApp: Bool { !bid.isEmpty }

    private var injectionMode: InjectorV3.InjectionMode {
        InjectorV3.InjectionMode(rawValue: injectionModeRaw) ?? .dynamic
    }

    var body: some View {
        NavigationView {
            List {
                // MARK: 注入方式（全局）

                Section(
                    header: HStack(alignment: .firstTextBaseline) {
                        Text("注入方式")
                        Spacer()
                        Text("全局设置")
                            .font(.system(size: 13))
                    },
                    footer: FootnoteText(injectionMode.nativeFooter)
                ) {
                    injectionModeRow(.dynamic)
                    injectionModeRow(.static)
                }

                // MARK: 注入策略（按 App）

                Section(
                    header: Text("注入策略"),
                    footer: FootnoteText(hasApp
                        ? "作用对象：\(appName ?? bid)。插件没按预期生效时，换一个顺序再试。"
                        : "先在「应用」页选中目标 App，下面的策略与静态注入开关才会应用到它。")
                ) {
                    Menu {
                        ForEach(InjectorV3.Strategy.allCases, id: \.self) { strategy in
                            Button {
                                injectStrategy = strategy
                                Haptics.selection()
                            } label: {
                                if injectStrategy == strategy {
                                    Label(strategy.localizedDescription, systemImage: "checkmark")
                                } else {
                                    Text(strategy.localizedDescription)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Text("目标匹配顺序")
                                .font(.system(size: 17))
                                .foregroundColor(.primary)
                            Spacer(minLength: 8)
                            Text(injectStrategy.localizedDescription)
                                .font(.system(size: 17))
                                .foregroundColor(.secondary)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(NativeTheme.tertiaryLabel)
                        }
                        .contentShape(Rectangle())
                    }
                    .disabled(!hasApp)
                    .opacity(hasApp ? 1 : 0.55)
                }

                // MARK: 静态注入选项（按 App）

                Section(
                    header: Text("静态注入选项"),
                    footer: FootnoteText("以上三项仅对静态注入生效；动态注入使用 opainject 的默认行为。")
                ) {
                    hapticToggleRow(
                        title: "启用兼容回退",
                        subtitle: "必要时用兼容模式提高成功率（推荐）",
                        isOn: $useFrameworkEnumerationFallback
                    )
                    hapticToggleRow(
                        title: "优先主可执行文件",
                        subtitle: "先尝试 App 主文件；插件好像没生效时打开",
                        isOn: $preferMainExecutable
                    )
                    hapticToggleRow(
                        title: "使用弱引用",
                        subtitle: "找不到插件时不直接崩溃（插件也不生效）",
                        isOn: $useWeakReference
                    )
                }

                // MARK: 交互

                Section(
                    header: Text("交互"),
                    footer: FootnoteText("选择选项、切换开关、点主按钮时提供轻微震动反馈（选择用最轻的一档）。")
                ) {
                    Toggle(isOn: Binding(
                        get: { hapticsEnabled },
                        set: { newValue in
                            hapticsEnabled = newValue
                            Haptics.prepare()
                            // 打开时立刻「咔」一下确认；关闭时 isEnabled 已为 false，自然静音
                            Haptics.selection()
                        }
                    )) {
                        Text("触感反馈")
                            .font(.system(size: 17))
                    }
                    .toggleStyle(SwitchToggleStyle(tint: NativeTheme.tint))
                }
            }
                // MARK: 诊断日志

                Section(
                    header: Text("诊断"),
                    footer: FootnoteText("注入没生效 / 没唤起时，点这里查看详细执行过程，点右上角「复制」后发给开发者。")
                ) {
                    NavigationLink(destination: RuntimeLogView()) {
                        HStack(spacing: 12) {
                            LeadTile(symbol: "doc.text.magnifyingglass", color: NativeTheme.indigo)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("运行日志")
                                    .font(.system(size: 17))
                                    .foregroundColor(.primary)
                                Text("查看拉起 / 注入的详细记录与最近结果")
                                    .font(.system(size: 13))
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }
            .listStyle(InsetGroupedListStyle())
            .navigationTitle("高级选项")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        Haptics.light()
                        presentationMode.wrappedValue.dismiss()
                    }
                    .font(.system(size: 17, weight: .semibold))
                }
            }
            .onAppear {
                Haptics.prepare()
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    // MARK: - 注入方式行（打勾单选）

    private func injectionModeRow(_ mode: InjectorV3.InjectionMode) -> some View {
        let isOn = injectionMode == mode

        return Button {
            guard injectionModeRaw != mode.rawValue else { return }
            injectionModeRaw = mode.rawValue
            InjectorV3.selectedInjectionMode = mode
            Haptics.selection()
        } label: {
            HStack(spacing: 12) {
                LeadTile(symbol: mode.nativeSymbol, color: mode.nativeTileColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(mode.nativeTitle)
                        .font(.system(size: 17, weight: isOn ? .semibold : .regular))
                        .foregroundColor(.primary)
                    Text(mode.nativeSubtitle)
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                CheckAccessory(on: isOn)
            }
            .contentShape(Rectangle())
        }
    }

    // MARK: - 带触感的 Toggle 行

    private func hapticToggleRow(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        let hapticBinding = Binding<Bool>(
            get: { isOn.wrappedValue },
            set: { newValue in
                isOn.wrappedValue = newValue
                Haptics.selection()
            }
        )

        return Toggle(isOn: hapticBinding) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 17))
                    .foregroundColor(.primary)
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(SwitchToggleStyle(tint: NativeTheme.tint))
        .disabled(!hasApp)
        .opacity(hasApp ? 1 : 0.55)
    }
}

// MARK: - 运行日志页

struct RuntimeLogView: View {
    @ObservedObject private var engine = ImportEngine.shared
    @State private var didCopy = false

    private var fullText: String {
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") + " (" + (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?") + ")"
        var lines: [String] = ["SL 版本：\(version)", "注入方式：\(InjectorV3.selectedInjectionMode.nativeTitle)", ""]
        if let report = Optional(GameInjector.shared.lastWorkReport), !report.isEmpty {
            lines.append("—— 最近一次注入详情 ——")
            lines.append(report)
            lines.append("")
        }
        lines.append("—— 事件日志 ——")
        lines.append(contentsOf: engine.logs)
        return lines.joined(separator: "\n")
    }

    var body: some View {
        List {
            Section {
                ForEach(Array(engine.logs.enumerated()), id: \.offset) { item in
                    Text(item.element)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelectionCompatibility()
                }
                if engine.logs.isEmpty {
                    Text("暂无日志（执行一次注入后会在这里显示）")
                        .font(.system(size: 14))
                        .foregroundColor(.secondary)
                }
            }
        }
        .listStyle(InsetGroupedListStyle())
        .navigationTitle("运行日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(didCopy ? "已复制" : "复制") {
                    UIPasteboard.general.string = fullText
                    didCopy = true
                    Haptics.notify(.success)
                }
            }
        }
    }
}

extension View {
    @ViewBuilder
    func textSelectionCompatibility() -> some View {
        if #available(iOS 15.0, *) {
            self.textSelection(.enabled)
        } else {
            self
        }
    }
}

