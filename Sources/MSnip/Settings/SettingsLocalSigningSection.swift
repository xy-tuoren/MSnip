import AppKit
import Foundation
import MSnipCore

/// 设置「通用」页「系统权限」卡片与本机固定证书（升级免重授权限）入口
extension TranslationSettingsWindow {
    @inline(never)
    func buildPermissionsCard(y: CGFloat, cardX: CGFloat, cardW: CGFloat, in content: NSView) -> GeekCardView {
        let enabled = LocalCertificateSigner.isLocalCertificateSigned
        let showLocalSigning = enabled || LocalCertificateSigner.canOfferOneClickEnable
        let permCard = makeSettingsCard(title: L("系统权限"), rows: showLocalSigning ? 3 : 2, y: y, cardX: cardX, cardW: cardW, in: content)

        screenPermRow = addPermissionStatusRow(0, cardW: cardW, tip: nil, in: permCard)
        screenPermBtn = addPermissionActionBtn(0, cardW: cardW, title: L("前往开启"), style: .accent, fit: false, in: permCard) { [weak self] in
            self?.onOpenPermissionGuide?(.screenRecording)
        }
        axPermRow = addPermissionStatusRow(1, cardW: cardW, tip: L("用于窗口与控件自动吸附、选区读取与划词工具条、译文一键回填，以及编辑器内置终端粘贴适配"), in: permCard)
        axPermBtn = addPermissionActionBtn(1, cardW: cardW, title: L("前往开启"), style: .subtle, fit: false, in: permCard) { [weak self] in
            self?.onOpenPermissionGuide?(.accessibility)
        }

        if showLocalSigning {
            let row = addPermissionStatusRow(2, cardW: cardW, tip: L("配置本机固定证书，后续升级保留授权"), in: permCard)
            GeekDotLabel.update(row, dotColor: enabled ? GeekTheme.emerald : GeekTheme.amber, text: L("升级免重授权限"), detail: enabled ? L("已开启") : "")
            if !enabled {
                let btn = addPermissionActionBtn(2, cardW: cardW, title: L("一键开启"), style: .subtle, fit: true, in: permCard) {}
                btn.onClick = { [weak self, weak btn] in
                    guard let self, let btn else { return }
                    self.autoClose.cancel(); self.autoCloseGraceToken &+= 1; self.isSuppressingAutoClose = true
                    LocalCertificateSigner.startOneClickEnable { [weak self, weak btn] busy in
                        btn?.isEnabled = !busy; btn?.title = busy ? L("配置中…") : L("一键开启")
                        if !busy { self?.beginShowingAutoCloseGrace(duration: 0.18) }
                    }
                }
            }
        }
        return permCard
    }

    @inline(never)
    private func addPermissionStatusRow(_ idx: Int, cardW: CGFloat, tip: String?, in card: GeekCardView) -> GeekCustomDrawView {
        let rowY = 44 * CGFloat(idx)
        if idx > 0 { card.addHairline(atY: rowY) }
        let v = GeekCustomDrawView(frame: NSRect(x: 16, y: rowY, width: cardW - 32, height: 44), flipped: true)
        v.autoresizingMask = [.width]
        v.toolTip = tip
        card.addSubview(v)
        return v
    }

    @inline(never)
    private func addPermissionActionBtn(_ idx: Int, cardW: CGFloat, title: String, style: GeekButton.Style, fit: Bool, in card: GeekCardView, action: @escaping () -> Void) -> GeekButton {
        let b = GeekButton(title: title, style: style)
        let w = fit ? b.widthFitting(atLeast: 84) : 84
        b.frame = NSRect(x: cardW - 16 - w, y: 44 * CGFloat(idx) + 8, width: w, height: 28)
        b.autoresizingMask = [.minXMargin]
        b.onClick = action
        card.addSubview(b)
        return b
    }
}
