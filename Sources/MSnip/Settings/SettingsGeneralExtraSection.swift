import AppKit
import Foundation
import MSnipCore

/// 通用页新增导出美化与反馈控件盒
@MainActor
struct GeneralExtraControls {
    var quickAccessModeSeg: GeekSegmentControl?
    var toastDurationStepper: GeekNumericStepper?
    var historyLimitStepper: GeekNumericStepper?
    var filenameField: NSTextField?
    var filenamePreviewLabel: NSTextField?
    var pinGlowSlider: GeekProgressSlider?
    var shelfTriggerSeg: GeekSegmentControl?
    var shelfTriggerZoneSeg: GeekSegmentControl?
    var autoAddScreenshotsToShelfSwitch: GeekToggleSwitch?
}

/// 设置「通用」页扩展：录屏参数卡片 + 导出美化/命名/反馈卡片 + 配置迁移与诊断卡片
extension TranslationSettingsWindow {
    func appendRecordingAndBackupCards(in content: GeekFlippedView, startY: CGFloat, cardX: CGFloat, cardW: CGFloat) -> CGFloat {
        let insetX: CGFloat = 16, rowH: CGFloat = 44, segH: CGFloat = 28, segY: CGFloat = 8, sectionGap: CGFloat = 20

        // 1) 录屏参数（默认 6 行，同时开启系统音频与麦克风时展开第 7 行「MP4 双路音频」）
        let recCard = makeSettingsCard(title: L("录屏参数"), rows: 7, y: startY, cardX: cardX, cardW: cardW, in: content)
        modeControls.recCard = recCard

        modeControls.gifPresetSegment = addSegmentRow(
            L("GIF 清晰度与帧率"), row: 0, width: 276,
            items: [L("轻巧·720px"), L("标准·960px"), L("高清·1280px")], selectedIndex: 1, mono: true,
            tip: L("轻巧：10fps · 最长边 ≤720px｜标准：12fps · 最长边 ≤960px（默认）｜高清：15fps · 最长边 ≤1280px"), in: recCard,
            onSelect: bindIndexedConfig { cfg, idx in
                let presets: [(Int, Int)] = [(10, 720), (12, 960), (15, 1280)]
                guard presets.indices.contains(idx) else { return false }
                cfg.recordingOptions.gifFPS = presets[idx].0
                cfg.recordingOptions.gifMaxLongSide = presets[idx].1
                return true
            }
        )
        modeControls.mp4ResSegment = addSegmentRow(
            L("MP4 清晰度"), row: 1, width: 276, items: MP4ResolutionPreset.allCases.map(\.title), selectedIndex: 1,
            tip: L("标准：最长边 ≤1280px（适合聊天秒发）｜高清：最长边 ≤1920px（默认推荐）｜原画：Retina 1:1 原生像素"), in: recCard,
            onSelect: bindIndexedConfig { cfg, idx in
                let list = MP4ResolutionPreset.allCases
                guard list.indices.contains(idx) else { return false }
                cfg.recordingOptions.mp4Resolution = list[idx]; return true
            }
        )
        let maxScreenHz = NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60
        let nativeBadge = min(120, max(60, maxScreenHz))
        modeControls.mp4FpsSegment = addSegmentRow(
            L("MP4 录制帧率"), row: 2, width: 276, items: ["30 fps", "60 fps", L("原刷(%@)", nativeBadge)], mono: true,
            tip: L("「原刷」自动读取当前显示器刷新率（当前屏最高 %@fps；原画超 2560px 时自动稳帧 60fps 防硬件掉帧），码率随帧率自适应拉升", nativeBadge), in: recCard,
            onSelect: bindIndexedConfig { cfg, idx in
                let modes = MP4FrameRateMode.allCases
                guard modes.indices.contains(idx) else { return false }
                let picked = modes[idx]
                cfg.recordingOptions.mp4FPSMode = picked
                cfg.recordingOptions.mp4FPS = (picked == .fps30) ? 30 : (picked == .fps60 ? 60 : nativeBadge)
                return true
            }
        )
        modeControls.recordCursorSwitch = addBoolSwitchRow(L("录屏显示鼠标光标"), row: 3, isOn: true, in: recCard, \.recordingOptions.showsCursor)
        modeControls.recordAudioSwitch = addSwitchRow(
            L("MP4 录制系统音频"), row: 4,
            tip: L("仅对 MP4 生效（ScreenCaptureKit 原生内录系统声音，自动排除 MSnip 自身提示音）"), in: recCard,
            onToggle: bindBoolConfig(\.recordingOptions.captureSystemAudio) { $0.syncDualAudioModeControlAlpha() }
        )
        modeControls.recordMicSwitch = addSwitchRow(
            L("MP4 录制麦克风旁白"), row: 5,
            tip: L("仅对 MP4 生效（开启时按需申请系统麦克风权限，可与系统内录同时录制，录完自动释放设备）"), in: recCard
        ) { [weak self] on in
            guard let self else { return }
            if !on {
                self.onAppConfigMutated? { $0.recordingOptions.captureMicrophone = false }
                self.syncDualAudioModeControlAlpha()
                return
            }
            if MicrophoneCapture.isAuthorized {
                self.onAppConfigMutated? { $0.recordingOptions.captureMicrophone = true }
                self.syncDualAudioModeControlAlpha()
                return
            }
            // 系统 TCC 弹窗抢焦点及点击「允许」期间暂停自动关窗，并提前捕获持久化回调，
            // 防止点完系统授权框后设置窗已销毁导致开关状态未落盘、用户被迫再点第二次
            let mutateConfig = self.onAppConfigMutated
            Task { @MainActor [weak self] in
                let granted: Bool
                if let self {
                    granted = await self.withAutoCloseSuppressed {
                        await MicrophoneCapture.requestPermissionIfNeeded()
                    }
                } else {
                    granted = await MicrophoneCapture.requestPermissionIfNeeded()
                }
                if granted {
                    mutateConfig? { $0.recordingOptions.captureMicrophone = true }
                    self?.modeControls.recordMicSwitch?.isOn = true
                    self?.syncDualAudioModeControlAlpha()
                } else {
                    self?.modeControls.recordMicSwitch?.isOn = false
                    self?.syncDualAudioModeControlAlpha()
                    ToastHUD.show(
                        message: L("未获得麦克风权限"),
                        subtitle: L("请在「系统设置 › 隐私与安全性 › 麦克风」中允许 MSnip"),
                        actionTitle: L("打开设置 ›"),
                        essential: true,
                        onAction: { [weak self] in
                            if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                                self?.autoClose.keepOpenForExternalAction()
                                NSWorkspace.shared.open(u)
                            }
                        }
                    )
                }
            }
        }
        let dualTip = L("仅同时开启系统音频与麦克风时生效。混音单轨（推荐）：录完自动将两路合为一条立体声轨，微信、IINA 与网页播放器均可同时听见双路声音（建议佩戴耳机避免外放回声）；独立双轨：保留原分轨便于剪映、Final Cut Pro 等后期分别调音")
        let (dualRow, dualSeg) = addDynSegmentRow(
            L("MP4 双路音频"), cardW: cardW, items: MP4AudioTrackMode.allCases.map(\.title), tip: dualTip, in: recCard,
            onSelect: bindIndexedConfig { cfg, idx in
                let modes = MP4AudioTrackMode.allCases
                guard modes.indices.contains(idx) else { return false }
                cfg.recordingOptions.mp4AudioTrackMode = modes[idx]; return true
            }
        )
        dualRow.frame.origin.y = rowH * 6
        modeControls.mp4AudioModeRow = dualRow; modeControls.mp4AudioModeSegment = dualSeg

        // 2) 命名、贴图与反馈（装入容器随「MP4 双路音频」展开/收起平滑联动）
        let below = GeekFlippedView(frame: NSRect(x: 0, y: recCard.frame.maxY + sectionGap, width: content.bounds.width, height: 10))
        below.autoresizingMask = [.width]; content.addSubview(below); modeControls.belowRecContainer = below
        let extCard = makeSettingsCard(title: L("命名、贴图与反馈"), rows: 8, y: 0, cardX: cardX, cardW: cardW, in: below)

        let rightColW: CGFloat = 276
        let rightColX = cardW - insetX - rightColW

        let fnTip = L("支持占位符：{date} {time} {yyyy} {MM} {dd} {HH} {mm} {ss} {w} {h}（留空自动恢复默认）")
        addRowLabel(L("保存文件名模板"), y: 0, height: rowH, in: extCard, toolTip: fnTip)
        let fnPreview = NSTextField.msnipLabel(size: 11.5, color: GeekTheme.inkMuted, align: .right, mono: true, truncate: .byTruncatingMiddle)
        GeekTheme.placeCentered(fnPreview, x: 146, width: max(40, rightColX - 158), centerY: rowH * 0.5)
        fnPreview.autoresizingMask = [.width]
        extCard.addSubview(fnPreview)
        modeControls.extra.filenamePreviewLabel = fnPreview

        let fnField = NSTextField()
        let fnBox = GeekInputBox(frame: NSRect(x: rightColX, y: segY, width: rightColW, height: segH), field: fnField, placeholder: SaveFilenameTemplate.defaultTemplate, mono: true)
        fnBox.autoresizingMask = [.minXMargin]
        fnBox.hintToolTip = fnTip
        bindInlineField(
            fnField,
            onChange: { [weak self] _ in self?.updateFilenamePreview() },
            onCommit: { [weak self] raw in
                let trimmed = raw.trimmed
                let val = trimmed.isEmpty ? SaveFilenameTemplate.defaultTemplate : trimmed
                self?.modeControls.extra.filenameField?.stringValue = val
                self?.updateFilenamePreview()
                self?.onAppConfigMutated? { $0.filenameTemplate = val }
            }
        )
        modeControls.extra.filenameField = fnField
        extCard.addSubview(fnBox)

        extCard.addHairline(atY: rowH)
        let glowTip = L("拖动进度条精细调节贴图默认发光边（0% 为关闭，双击滑条复位 45%），与贴图 ⌥+滚轮实时双向同步")
        addRowLabel(L("贴图默认发光边"), y: rowH, height: rowH, in: extCard, toolTip: glowTip)
        let glowSlider = GeekProgressSlider(value: 0.45, defaultValue: 0.45, zeroLabel: L("关闭"))
        glowSlider.toolTip = glowTip
        glowSlider.frame = NSRect(x: rightColX, y: rowH + segY, width: rightColW, height: segH)
        glowSlider.autoresizingMask = [.minXMargin]
        glowSlider.onChange = { [weak self] v in self?.onPreviewPinGlow?(v) }
        glowSlider.onCommit = { [weak self] v in self?.onAppConfigMutated? { $0.pinGlowStrength = v } }
        modeControls.extra.pinGlowSlider = glowSlider
        extCard.addSubview(glowSlider)

        modeControls.extra.autoAddScreenshotsToShelfSwitch = addBoolSwitchRow(
            L("截图自动加入暂存架"), row: 2, isOn: true,
            tip: L("关闭后，可在截图工具栏点「暂存」，或在最近截图的「更多」中手动加入。录屏和最近截图不受影响。"),
            in: extCard, \.autoAddScreenshotsToShelf
        )

        modeControls.extra.shelfTriggerSeg = addSegmentRow(
            L("顶部暂存架显示方式"), row: 3, width: rightColW, items: TopShelfTriggerMode.allCases.map(\.title),
            tip: L("悬停展开：鼠标在屏幕顶边停留 0.55 秒，或将文件拖到顶边。也可用快捷键切换，或让暂存架常驻顶部。"), in: extCard,
            onSelect: bindIndexedConfig({ cfg, idx in
                let all = TopShelfTriggerMode.allCases
                guard all.indices.contains(idx) else { return false }
                cfg.topShelfTriggerMode = all[idx]; cfg.topShelfHoverEnabled = (all[idx] != .manualOnly); return true
            }, after: { w in
                let hover = (w.appConfigProvider?().topShelfTriggerMode ?? .topEdgeHover) == .topEdgeHover
                w.modeControls.extra.shelfTriggerZoneSeg?.alphaValue = hover ? 1.0 : 0.55
            })
        )

        modeControls.extra.shelfTriggerZoneSeg = addSegmentRow(
            L("顶部暂存架悬停热区"), row: 4, width: rightColW, items: TopShelfTriggerZone.allCases.map(\.title),
            tip: L("自动避让（推荐）：检测到灵动岛类 App 时自动改为顶边左右双翼触发，互不遮挡；顶边中央：仅顶边正中触发；避开灵动岛：始终在刘海/顶边两侧触发"), in: extCard,
            onSelect: bindIndexedConfig { cfg, idx in
                let all = TopShelfTriggerZone.allCases
                guard all.indices.contains(idx) else { return false }
                cfg.topShelfTriggerZone = all[idx]; return true
            }
        )

        modeControls.extra.quickAccessModeSeg = addSegmentRow(
            L("右下角预览速览卡"), row: 5, width: rightColW, items: QuickAccessDisplayMode.allCases.map(\.title), selectedIndex: 1,
            tip: L("关闭：不弹预览卡；保存与录屏（推荐）：保存文件、录屏完成或一键全屏/重截后在屏幕右下角显示 3.5 秒速览卡，普通框选复制静默无打扰；全部截图：连普通框选与长图复制也弹出速览卡"), in: extCard,
            onSelect: bindIndexedConfig { cfg, idx in
                let all = QuickAccessDisplayMode.allCases
                guard all.indices.contains(idx) else { return false }
                cfg.quickAccessMode = all[idx]; cfg.showQuickAccessOverlay = (all[idx] != .off); return true
            }
        )

        // 一体化步进输入框（− | 数值 单位 | +），两行同宽且右边与全卡控件列严格对齐
        let stepperW: CGFloat = MSnipL10n.usesEnglish ? 156 : 138

        let histTip = L("最近截图保留 0–200 张。设为 0 清空并关闭历史记录，手动暂存的图片仍会保留。")
        modeControls.extra.historyLimitStepper = addGeneralNumericStepperRow(
            L("保留历史截图数量"), row: 6, width: stepperW, unit: L("张"), tip: histTip,
            inputHint: L("输入 0–200，回车或失焦保存"), minusLabel: L("减少历史截图数量"), plusLabel: L("增加历史截图数量"), in: extCard,
            onStep: { [weak self] delta in self?.stepHistoryLimit(delta) },
            onCommitRaw: { [weak self] raw in
                let fb = self?.appConfigProvider?().captureHistoryLimit ?? CaptureHistoryLimitPolicy.defaultLimit
                self?.applyHistoryLimit(CaptureHistoryLimitPolicy.parse(raw, fallback: fb))
            }
        )

        let toastTip = L("底部轻提示停留秒数（0–30），设为 0 仅静音日常提示，错误与权限提醒仍保留")
        modeControls.extra.toastDurationStepper = addGeneralNumericStepperRow(
            L("通知停留时间"), row: 7, width: stepperW, unit: L("秒"), tip: toastTip,
            inputHint: L("输入 0–30（支持小数如 1.5），回车或失焦保存"), minusLabel: L("减少通知停留时间"), plusLabel: L("增加通知停留时间"), in: extCard,
            onStep: { [weak self] delta in self?.stepToastDuration(delta) },
            onCommitRaw: { [weak self] raw in
                let fb = self?.appConfigProvider?().toastDurationSeconds ?? ToastDurationPolicy.defaultSeconds
                self?.applyToastDuration(ToastDurationPolicy.parse(raw, fallback: fb))
            }
        )

        // 3) 配置与诊断（2 行，4 枚按钮等宽排成严格 2×2 网格）
        let y2 = extCard.frame.maxY + sectionGap
        let bakCard = makeSettingsCard(title: L("配置与诊断"), rows: 2, y: y2, cardX: cardX, cardW: cardW, in: below)

        let exportBtn = GeekButton(title: L("导出配置"), style: .subtle)
        let importBtn = GeekButton(title: L("导入配置"), style: .subtle)
        let logBtn = GeekButton(title: L("打开日志"), style: .subtle)
        let diagBtn = GeekButton(title: L("复制诊断信息"), style: .subtle)
        let actionBtnW = [exportBtn, importBtn, logBtn, diagBtn].map { $0.widthFitting(atLeast: 102) }.max() ?? 102
        let rightBtnX = cardW - insetX - actionBtnW
        let leftBtnX = rightBtnX - 8 - actionBtnW

        let bakTip = L("导入/导出常规偏好、保存格式与快捷键配置（自动排除全部 API Key 保证密钥安全）")
        addRowLabel(L("备份与迁移配置"), y: 0, height: rowH, in: bakCard, toolTip: bakTip)
        @inline(never) func placeBakBtn(_ btn: GeekButton, x: CGFloat, y: CGFloat, tip: String? = nil, onClick: @escaping () -> Void) {
            btn.frame = NSRect(x: x, y: y, width: actionBtnW, height: segH)
            btn.autoresizingMask = [.minXMargin]
            if let tip { btn.toolTip = tip }
            btn.onClick = onClick
            bakCard.addSubview(btn)
        }
        placeBakBtn(exportBtn, x: leftBtnX, y: segY) { [weak self] in
            guard let self else { return }
            let cfg = self.appConfigProvider?() ?? AppConfig()
            self.withAutoCloseSuppressed { AppConfigPortability.exportConfigInteractive(cfg) }
        }
        placeBakBtn(importBtn, x: rightBtnX, y: segY) { [weak self] in
            guard let self else { return }
            let imported = self.withAutoCloseSuppressed { AppConfigPortability.importConfigInteractive() }
            guard let imported else { return }
            self.onAppConfigMutated? { $0 = imported }
            self.applyAppearanceMode(imported.appearanceMode, persist: false)
            self.applySurfaceStyle(imported.surfaceStyle, persist: false)
            self.refreshGeneralPageUI()
        }

        bakCard.addHairline(atY: rowH)
        let diagTip = L("复制系统版本、芯片架构、屏幕拓扑、权限状态、近期崩溃报告与最近运行日志到剪贴板，便于反馈问题（不含密钥、截图或识别内容；日志只存于本机 ~/Library/Logs/MSnip）")
        addRowLabel(L("诊断信息与日志"), y: rowH, height: rowH, in: bakCard, toolTip: diagTip)
        placeBakBtn(logBtn, x: leftBtnX, y: rowH + segY, tip: L("在访达中显示本地运行日志 msnip.log")) { DiagnosticLogging.revealLogFile() }
        placeBakBtn(diagBtn, x: rightBtnX, y: rowH + segY) { [weak self] in
            ClipboardAndSave.copyText(AppConfigPortability.buildDiagnosticReport(config: self?.appConfigProvider?() ?? AppConfig()))
            ToastHUD.show(message: L("✓ 已复制诊断信息（含最近日志）到剪贴板"))
        }

        below.frame.size.height = bakCard.frame.maxY
        syncDualAudioModeControlAlpha()
        return below.frame.maxY
    }

    private func syncDualAudioModeControlAlpha() {
        let dualOn = (modeControls.recordAudioSwitch?.isOn ?? false) && (modeControls.recordMicSwitch?.isOn ?? false)
        guard let recCard = modeControls.recCard, let row = modeControls.mp4AudioModeRow,
              let below = modeControls.belowRecContainer, let content = recCard.superview else { return }
        row.isHidden = !dualOn
        let newH: CGFloat = 44 * (dualOn ? 7 : 6)
        guard abs(recCard.frame.height - newH) > 0.5 else { return }
        recCard.frame.size.height = newH; recCard.needsDisplay = true
        below.frame.origin.y = recCard.frame.maxY + 20
        content.frame.size.height = below.frame.maxY + 24
    }

    func updateFilenamePreview() {
        guard let template = modeControls.extra.filenameField?.stringValue else { return }
        let ext = (appConfigProvider?().exportImageFormat.resolvedForCurrentOS ?? .png).fileExtension
        let sample = SaveFilenameTemplate.render(template: template, pixelWidth: 1920, pixelHeight: 1080, fileExtension: ext)
        modeControls.extra.filenamePreviewLabel?.stringValue = L("例：%@", sample)
        modeControls.extra.filenamePreviewLabel?.toolTip = L("示例导出文件名：%@", sample)
    }

    func refreshRecordingControlsUI(with cfg: AppConfig) {
        let ro = cfg.recordingOptions
        modeControls.gifPresetSegment?.selectedIndex = ro.gifMaxLongSide <= 760 ? 0 : (ro.gifMaxLongSide >= 1080 ? 2 : 1)
        if let rIdx = MP4ResolutionPreset.allCases.firstIndex(of: ro.mp4Resolution) { modeControls.mp4ResSegment?.selectedIndex = rIdx }
        if let fIdx = MP4FrameRateMode.allCases.firstIndex(of: ro.mp4FPSMode) { modeControls.mp4FpsSegment?.selectedIndex = fIdx }
        modeControls.recordCursorSwitch?.isOn = ro.showsCursor
        modeControls.recordAudioSwitch?.isOn = ro.captureSystemAudio
        modeControls.recordMicSwitch?.isOn = ro.captureMicrophone
        if let aIdx = MP4AudioTrackMode.allCases.firstIndex(of: ro.mp4AudioTrackMode) { modeControls.mp4AudioModeSegment?.selectedIndex = aIdx }
        syncDualAudioModeControlAlpha()
        modeControls.extra.filenameField?.stringValue = cfg.filenameTemplate
        updateFilenamePreview()
        modeControls.extra.pinGlowSlider?.value = cfg.pinGlowStrength
        if let sIdx = TopShelfTriggerMode.allCases.firstIndex(of: cfg.topShelfTriggerMode) { modeControls.extra.shelfTriggerSeg?.selectedIndex = sIdx }
        if let zIdx = TopShelfTriggerZone.allCases.firstIndex(of: cfg.topShelfTriggerZone) { modeControls.extra.shelfTriggerZoneSeg?.selectedIndex = zIdx }
        modeControls.extra.shelfTriggerZoneSeg?.alphaValue = (cfg.topShelfTriggerMode == .topEdgeHover) ? 1.0 : 0.55
        modeControls.extra.autoAddScreenshotsToShelfSwitch?.isOn = cfg.autoAddScreenshotsToShelf
        syncHistoryLimitControls(cfg.captureHistoryLimit)
        if let qIdx = QuickAccessDisplayMode.allCases.firstIndex(of: cfg.quickAccessMode) { modeControls.extra.quickAccessModeSeg?.selectedIndex = qIdx }
        syncToastDurationControls(cfg.toastDurationSeconds)
    }

    @inline(never) private func addGeneralNumericStepperRow(
        _ title: String,
        row: Int,
        width: CGFloat,
        unit: String,
        tip: String,
        inputHint: String,
        minusLabel: String,
        plusLabel: String,
        in card: GeekCardView,
        onStep: @escaping (Int) -> Void,
        onCommitRaw: @escaping (String) -> Void
    ) -> GeekNumericStepper {
        let insetX: CGFloat = 16, rowH: CGFloat = 44, ctrlH: CGFloat = 28, ctrlY: CGFloat = 8
        let y = rowH * CGFloat(row)
        if row > 0 { card.addHairline(atY: y) }
        addRowLabel(title, y: y, height: 44, in: card, toolTip: tip)

        let frame = NSRect(x: card.bounds.width - insetX - width, y: y + ctrlY, width: width, height: ctrlH)
        let stepper = GeekNumericStepper(frame: frame, unit: unit, minusLabel: minusLabel, plusLabel: plusLabel)
        stepper.autoresizingMask = [.minXMargin]
        stepper.toolTip = tip
        stepper.field.toolTip = inputHint
        stepper.onStep = onStep
        bindInlineField(stepper.field, onStep: onStep, onCommit: onCommitRaw)
        card.addSubview(stepper)
        return stepper
    }

    private func stepHistoryLimit(_ delta: Int) {
        let fallback = appConfigProvider?().captureHistoryLimit ?? CaptureHistoryLimitPolicy.defaultLimit
        let base = modeControls.extra.historyLimitStepper.map { CaptureHistoryLimitPolicy.parse($0.field.stringValue, fallback: fallback) } ?? fallback
        applyHistoryLimit(CaptureHistoryLimitPolicy.stepped(from: base, delta: delta))
    }

    private func applyHistoryLimit(_ value: Int) {
        let clamped = CaptureHistoryLimitPolicy.clamped(value)
        syncHistoryLimitControls(clamped)
        let current = appConfigProvider?().captureHistoryLimit
        guard current != clamped else { return }
        onAppConfigMutated? { $0.captureHistoryLimit = clamped }
    }

    private func syncHistoryLimitControls(_ value: Int) {
        let clamped = CaptureHistoryLimitPolicy.clamped(value)
        modeControls.extra.historyLimitStepper?.field.stringValue = "\(clamped)"
        modeControls.extra.historyLimitStepper?.canDecrement = clamped > CaptureHistoryLimitPolicy.validRange.lowerBound
        modeControls.extra.historyLimitStepper?.canIncrement = clamped < CaptureHistoryLimitPolicy.validRange.upperBound
    }

    private func stepToastDuration(_ delta: Int) {
        let fallback = appConfigProvider?().toastDurationSeconds ?? ToastDurationPolicy.defaultSeconds
        let base = modeControls.extra.toastDurationStepper.map { ToastDurationPolicy.parse($0.field.stringValue, fallback: fallback) } ?? fallback
        applyToastDuration(ToastDurationPolicy.stepped(from: base, delta: delta))
    }

    private func applyToastDuration(_ value: Double) {
        let clamped = ToastDurationPolicy.clamped(value)
        syncToastDurationControls(clamped)
        let current = appConfigProvider?().toastDurationSeconds
        if let current, abs(current - clamped) < 0.01 { return }
        onAppConfigMutated? { $0.toastDurationSeconds = clamped }
    }

    private func syncToastDurationControls(_ value: Double) {
        let clamped = ToastDurationPolicy.clamped(value)
        modeControls.extra.toastDurationStepper?.field.stringValue = ToastDurationPolicy.formatInput(clamped)
        modeControls.extra.toastDurationStepper?.canDecrement = clamped > ToastDurationPolicy.validRange.lowerBound + 0.01
        modeControls.extra.toastDurationStepper?.canIncrement = clamped < ToastDurationPolicy.validRange.upperBound - 0.01
    }
}
