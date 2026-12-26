import AppKit
import Foundation
import MSnipCore

/// 设置「通用」页扩展：录屏参数卡片（从 `SettingsGeneralTab.swift` 抽离以满足 800 行门禁）
extension TranslationSettingsWindow {
    func buildRecordingCard(in content: GeekFlippedView, startY: CGFloat, cardX: CGFloat, cardW: CGFloat) -> GeekCardView {
        let rowH: CGFloat = 44

        // 默认 7 行，同时开启系统音频与麦克风时展开第 8 行「MP4 双路音频」
        let recCard = makeSettingsCard(title: L("录屏参数"), rows: 8, y: startY, cardX: cardX, cardW: cardW, in: content)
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
        modeControls.recordCountdownSegment = addSegmentRow(
            L("录屏倒计时"), row: 3, width: 276,
            items: [L("无"), L("3 秒"), L("5 秒")], selectedIndex: 1,
            tip: L("点击开始录制后的准备倒计时；设为「无」可立即开始录制"), in: recCard,
            onSelect: bindIndexedConfig { cfg, idx in
                let sec = idx == 0 ? 0 : (idx == 2 ? 5 : 3)
                guard cfg.recordingOptions.countdownSeconds != sec else { return false }
                cfg.recordingOptions.countdownSeconds = sec
                return true
            }
        )
        modeControls.recordCursorSwitch = addBoolSwitchRow(L("录屏显示鼠标光标"), row: 4, isOn: true, in: recCard, \.recordingOptions.showsCursor)
        modeControls.recordAudioSwitch = addSwitchRow(
            L("MP4 录制系统音频"), row: 5,
            tip: L("仅对 MP4 生效（ScreenCaptureKit 原生内录系统声音，自动排除 MSnip 自身提示音）"), in: recCard,
            onToggle: bindBoolConfig(\.recordingOptions.captureSystemAudio) { $0.syncDualAudioModeControlAlpha() }
        )
        modeControls.recordMicSwitch = addSwitchRow(
            L("MP4 录制麦克风旁白"), row: 6,
            tip: L("仅对 MP4 生效（开启时按需申请系统麦克风权限，可与系统内录同时录制，录完自动释放设备）"), in: recCard
        ) { [weak self] on in
            guard let self else { return }
            if !on || MicrophoneCapture.isAuthorized {
                self.onAppConfigMutated? { $0.recordingOptions.captureMicrophone = on }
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
        dualRow.frame.origin.y = rowH * 7
        modeControls.mp4AudioModeRow = dualRow; modeControls.mp4AudioModeSegment = dualSeg
        return recCard
    }

    func syncDualAudioModeControlAlpha() {
        let dualOn = (modeControls.recordAudioSwitch?.isOn ?? false) && (modeControls.recordMicSwitch?.isOn ?? false)
        guard let recCard = modeControls.recCard, let row = modeControls.mp4AudioModeRow,
              let below = modeControls.belowRecContainer, let content = recCard.superview else { return }
        row.isHidden = !dualOn
        let newH: CGFloat = 44 * (dualOn ? 8 : 7)
        guard abs(recCard.frame.height - newH) > 0.5 else { return }
        recCard.frame.size.height = newH; recCard.needsDisplay = true
        below.frame.origin.y = recCard.frame.maxY + 20
        content.frame.size.height = below.frame.maxY + 24
    }

    func refreshRecordingSectionUI(with ro: RecordingOptions) {
        modeControls.gifPresetSegment?.selectedIndex = ro.gifMaxLongSide <= 760 ? 0 : (ro.gifMaxLongSide >= 1080 ? 2 : 1)
        if let rIdx = MP4ResolutionPreset.allCases.firstIndex(of: ro.mp4Resolution) { modeControls.mp4ResSegment?.selectedIndex = rIdx }
        if let fIdx = MP4FrameRateMode.allCases.firstIndex(of: ro.mp4FPSMode) { modeControls.mp4FpsSegment?.selectedIndex = fIdx }
        let cd = RecordingOptions.normalizedCountdownSeconds(ro.countdownSeconds)
        modeControls.recordCountdownSegment?.selectedIndex = cd == 0 ? 0 : (cd >= 5 ? 2 : 1)
        modeControls.recordCursorSwitch?.isOn = ro.showsCursor
        modeControls.recordAudioSwitch?.isOn = ro.captureSystemAudio
        modeControls.recordMicSwitch?.isOn = ro.captureMicrophone
        if let aIdx = MP4AudioTrackMode.allCases.firstIndex(of: ro.mp4AudioTrackMode) { modeControls.mp4AudioModeSegment?.selectedIndex = aIdx }
        syncDualAudioModeControlAlpha()
    }
}
