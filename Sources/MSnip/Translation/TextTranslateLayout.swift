import AppKit
import Foundation
import MSnipCore

/// 独立纯文本翻译浮窗的紧凑视图树、12pt 统一对齐网格与深浅外观同步扩展
@MainActor
extension TextTranslateWindowController {
    func buildSubtree(in root: NSView) {
        titleLabel = ResultWindowChrome.makeLabel(L("文本翻译"), size: 12.0, weight: .semibold, color: ResultTheme.inkPrimary)
        root.addSubview(titleLabel)

        topStatusLabel = ResultWindowChrome.makeLabel("", size: 10.5, weight: .medium, color: MSnipUITheme.success)
        topStatusLabel.lineBreakMode = .byTruncatingTail
        root.addSubview(topStatusLabel)

        pinBtn = OCRPillButton(title: "", symbol: isPinned ? "pin.fill" : "pin", height: 20)
        pinBtn.setAccessibilityLabel(L("固定窗口"))
        pinBtn.onClick = { [weak self] in self?.togglePin() }
        root.addSubview(pinBtn)

        themeBtn = OCRPillButton(title: "", symbol: ResultWindowChrome.prefersDarkAppearance ? "sun.max" : "moon", height: 20)
        ResultWindowChrome.syncThemeButton(themeBtn, dark: ResultWindowChrome.prefersDarkAppearance)
        themeBtn.setAccessibilityLabel(L("切换深浅外观"))
        themeBtn.onClick = { AppAppearanceCoordinator.shared.toggleDarkLight() }
        root.addSubview(themeBtn)

        historyBtn = OCRPillButton(title: "", symbol: "clock", height: 20)
        historyBtn.toolTip = L("查看本次启动后的最近翻译记录")
        historyBtn.setAccessibilityLabel(L("翻译历史"))
        historyBtn.onClick = { [weak self] in self?.showHistoryMenu() }
        root.addSubview(historyBtn)

        settingsBtn = OCRPillButton(title: "", symbol: "slider.horizontal.3", height: 20)
        settingsBtn.toolTip = L("前往「设置 → 模型与服务」配置翻译引擎")
        settingsBtn.setAccessibilityLabel(L("翻译设置"))
        settingsBtn.onClick = { [weak self] in
            self?.isSuppressingAutoClose = true
            self?.onOpenSettings?()
        }
        root.addSubview(settingsBtn)

        // 语种与引擎单行控制条（紧凑 22pt 高，与 12pt 外框网格齐平）
        sourceLangPill = LightDropdownPill()
        sourceLangPill.fontSize = 11
        sourceLangPill.toolTip = L("选择源语种（默认自动检测；手动指定可避免短词误判）")
        sourceLangPill.setAccessibilityLabel(L("源语种"))
        sourceLangPill.onCustomClick = { [weak self] anchor in
            guard let self else { return }
            LanguagePickerPopover.shared.showSource(
                anchoredTo: anchor, current: self.selectedSourceLang, dark: ResultWindowChrome.prefersDarkAppearance
            ) { [weak self] picked in
                guard let self else { return }
                self.selectedSourceLang = picked
                self.sourceLangPill.customDisplayTitle = picked.shortDisplayName
                TranslationService.shared.updateSettings { $0.sourceLang = picked }
                self.triggerTranslationIfNonEmpty()
            }
        }
        root.addSubview(sourceLangPill)

        swapLangBtn = OCRPillButton(title: "", symbol: "arrow.left.arrow.right", height: 22)
        swapLangBtn.toolTip = L("互换源语种与目标语种")
        swapLangBtn.setAccessibilityLabel(L("互换语种"))
        swapLangBtn.onClick = { [weak self] in self?.swapLanguages() }
        root.addSubview(swapLangBtn)

        targetLangPill = LightDropdownPill()
        targetLangPill.fontSize = 11
        targetLangPill.toolTip = L("选择目标语种或输入自定义风格")
        targetLangPill.setAccessibilityLabel(L("目标语种"))
        targetLangPill.onCustomClick = { [weak self] anchor in
            guard let self else { return }
            LanguagePickerPopover.shared.show(
                anchoredTo: anchor, current: self.selectedTargetLang, dark: ResultWindowChrome.prefersDarkAppearance
            ) { [weak self] picked in
                guard let self else { return }
                self.selectedTargetLang = picked
                self.targetLangPill.customDisplayTitle = picked.shortDisplayName
                TranslationService.shared.updateSettings { $0.targetLang = picked }
                self.triggerTranslationIfNonEmpty()
            }
        }
        root.addSubview(targetLangPill)

        controlDivider = NSView()
        controlDivider.wantsLayer = true
        root.addSubview(controlDivider)

        enginePill = LightDropdownPill()
        enginePill.fontSize = 11
        enginePill.toolTip = L("切换当前翻译引擎")
        enginePill.setAccessibilityLabel(L("翻译引擎"))
        enginePill.onSelect = { [weak self] idx in
            guard let self else { return }
            let list = TranslationService.shared.selectableProfiles
            guard list.indices.contains(idx) else { return }
            let pid = list[idx].id
            self.selectedEngineID = pid
            TranslationService.shared.updateSettings { $0.activeProfileID = pid }
            self.triggerTranslationIfNonEmpty()
        }
        root.addSubview(enginePill)

        // 辅助功能权限轻提醒栏
        axBanner = NSView()
        axBanner.wantsLayer = true
        axBanner.layer?.cornerRadius = 7
        axBanner.layer?.cornerCurve = .continuous
        axBanner.isHidden = true
        axBannerLabel = ResultWindowChrome.makeLabel(L("开启「辅助功能」后支持自动划词取词与一键回填"), size: 10.5, weight: .medium, color: ResultTheme.inkPrimary)
        axBannerLabel.lineBreakMode = .byTruncatingTail
        axBanner.addSubview(axBannerLabel)
        axGrantBtn = OCRPillButton(title: L("前往授权 ›"), height: 20, fontSize: 10.5)
        axGrantBtn.onClick = { [weak self] in
            self?.isSuppressingAutoClose = true
            self?.onOpenAccessibilityGuide?()
        }
        axBanner.addSubview(axGrantBtn)
        root.addSubview(axBanner)

        // 原文卡片（内置 1px 分割线与严格 12pt 左文字基准线，整个正文区点击直达输入框）
        let srcCard = TextCardView(cornerRadius: 9)
        sourceCard = srcCard
        sourceDivider = NSView(); sourceDivider.wantsLayer = true
        sourceCard.addSubview(sourceDivider)
        sourceHeaderLabel = ResultWindowChrome.makeLabel(L("原文"), size: 10.5, weight: .semibold, color: ResultTheme.inkSecondary)
        sourceCard.addSubview(sourceHeaderLabel)
        sourceCountLabel = ResultWindowChrome.makeLabel("", size: 10, weight: .regular, color: ResultTheme.inkMuted)
        sourceCard.addSubview(sourceCountLabel)

        mergeLinesBtn = OCRPillButton(title: L("合并断行"), symbol: "text.alignleft", height: 18, fontSize: 10.5)
        mergeLinesBtn.toolTip = L("智能合并 PDF 与终端复制产生的硬换行")
        mergeLinesBtn.onClick = { [weak self] in self?.toggleMergeLineBreaks() }
        sourceCard.addSubview(mergeLinesBtn)

        splitCodeBtn = OCRPillButton(title: "", symbol: "curlybraces", height: 18)
        splitCodeBtn.toolTip = L("拆分驼峰与下划线标识符（便于查代码词义）")
        splitCodeBtn.setAccessibilityLabel(L("拆分代码标识符"))
        splitCodeBtn.onClick = { [weak self] in self?.applySplitCodeIdentifiers() }
        sourceCard.addSubview(splitCodeBtn)

        clearBtn = OCRPillButton(title: "", symbol: "xmark.circle", height: 18)
        clearBtn.toolTip = L("清空原文")
        clearBtn.setAccessibilityLabel(L("清空原文"))
        clearBtn.onClick = { [weak self] in self?.clearInput() }
        sourceCard.addSubview(clearBtn)

        translateNowBtn = OCRPillButton(title: "", symbol: "arrow.clockwise", height: 18)
        translateNowBtn.toolTip = L("立即翻译 (↩)")
        translateNowBtn.setAccessibilityLabel(L("立即翻译"))
        translateNowBtn.onClick = { [weak self] in self?.triggerTranslation() }
        sourceCard.addSubview(translateNowBtn)

        let (srcScroll, srcTV) = makeTextEditor(textColor: ResultTheme.inkPrimary, editable: true)
        srcTV.delegate = self
        sourceScrollView = srcScroll
        sourceTextView = srcTV
        srcCard.targetTextView = srcTV
        sourceCard.addSubview(srcScroll)

        sourcePlaceholderLabel = PassThroughLabel(labelWithString: L("输入或粘贴文字，按 ↩ 翻译（⇧↩ 换行）"))
        sourcePlaceholderLabel.font = .systemFont(ofSize: 12.5, weight: .regular)
        sourcePlaceholderLabel.textColor = ResultTheme.inkMuted
        sourcePlaceholderLabel.lineBreakMode = .byTruncatingTail
        sourceCard.addSubview(sourcePlaceholderLabel)
        root.addSubview(sourceCard)

        // 译文卡片
        let resCard = TextCardView(cornerRadius: 9)
        resultCard = resCard
        resultDivider = NSView(); resultDivider.wantsLayer = true
        resultCard.addSubview(resultDivider)
        resultHeaderLabel = ResultWindowChrome.makeLabel(L("译文"), size: 10.5, weight: .semibold, color: ResultTheme.accent)
        resultCard.addSubview(resultHeaderLabel)
        resultBadgeLabel = ResultWindowChrome.makeLabel("", size: 10, weight: .medium, color: ResultTheme.inkMuted)
        resultBadgeLabel.lineBreakMode = .byTruncatingTail
        resultCard.addSubview(resultBadgeLabel)

        let (resScroll, resTV) = makeTextEditor(textColor: ResultTheme.inkTrans, editable: true)
        resultScrollView = resScroll
        resultTextView = resTV
        resCard.targetTextView = resTV
        resultCard.addSubview(resScroll)
        root.addSubview(resultCard)

        // 底部动作条
        hintLabel = ResultWindowChrome.makeLabel(L("↩ 翻译 · ⇧↩ 换行"), size: 10.5, weight: .regular, color: ResultTheme.inkMuted)
        hintLabel.lineBreakMode = .byTruncatingTail
        root.addSubview(hintLabel)

        pasteBackBtn = OCRPillButton(title: L("回填 (⌥↩)"), symbol: "return", height: 24, fontSize: 11)
        pasteBackBtn.toolTip = L("将译文直接粘贴回呼出前的应用选区或光标处")
        pasteBackBtn.onClick = { [weak self] in self?.performPasteBack() }
        root.addSubview(pasteBackBtn)

        copyBtn = OCRPillButton(title: L("复制 (⌘↩)"), symbol: "doc.on.doc", primary: true, height: 24, fontSize: 11)
        copyBtn.toolTip = L("复制当前译文到剪贴板 (⌘↩)")
        copyBtn.onClick = { [weak self] in self?.copyTranslation(closeAfterIfUnpinned: false) }
        root.addSubview(copyBtn)
    }

    private func makeTextEditor(textColor: NSColor, editable: Bool) -> (NSScrollView, NSTextView) {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 90))
        scroll.drawsBackground = false; scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true; scroll.scrollerStyle = .overlay; scroll.horizontalScrollElasticity = .none

        let tv = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        tv.minSize = NSSize(width: 0, height: 40)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true; tv.isHorizontallyResizable = false; tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true; tv.drawsBackground = false
        tv.textContainer?.lineFragmentPadding = 5
        tv.isEditable = editable; tv.isSelectable = true; tv.isRichText = false; tv.allowsUndo = editable
        tv.font = .systemFont(ofSize: editorFontSize)
        tv.textColor = textColor
        tv.insertionPointColor = ResultTheme.accent
        // scroll.x(4) + inset.width(3) + lineFragmentPadding(5) = 12pt，与卡片标题「原文 / 译文」严格同轴左对齐
        tv.textContainerInset = NSSize(width: 3, height: 7)
        let para = NSMutableParagraphStyle(); para.lineSpacing = 4.0
        tv.defaultParagraphStyle = para
        tv.typingAttributes = [.font: NSFont.systemFont(ofSize: editorFontSize), .foregroundColor: textColor, .paragraphStyle: para]
        scroll.documentView = tv
        return (scroll, tv)
    }

    func relayoutContent() {
        guard let root = window?.contentView else { return }
        let W = root.bounds.width, H = root.bounds.height
        let pad: CGFloat = 12
        let contentW = W - pad * 2
        let topH: CGFloat = 32, rowH: CGFloat = 22, botH: CGFloat = 34
        ResultWindowChrome.alignTrafficLights(in: window, barHeight: topH, customX: [pad])

        // 1) 轻巧顶栏（isFlipped == false 坐标系：y 从底往上）
        let topBtnY = round(H - topH + (topH - 20) * 0.5)
        var rightX = W - pad
        for btn in [pinBtn!, themeBtn!, historyBtn!, settingsBtn!] {
            let sz = btn.intrinsicContentSize
            rightX -= sz.width
            btn.frame = NSRect(x: rightX, y: topBtnY, width: sz.width, height: sz.height)
            rightX -= 3
        }
        titleLabel.sizeToFit()
        titleLabel.frame.origin = NSPoint(x: pad + 20, y: round(H - topH + (topH - titleLabel.frame.height) * 0.5))
        topStatusLabel.sizeToFit()
        let badgeX = titleLabel.frame.maxX + 8
        let maxBadgeW = max(0, rightX - badgeX - 4)
        topStatusLabel.frame = NSRect(
            x: badgeX,
            y: round(H - topH + (topH - topStatusLabel.frame.height) * 0.5),
            width: min(topStatusLabel.frame.width, maxBadgeW),
            height: topStatusLabel.frame.height
        )

        // 2) 紧凑语种与引擎行（22pt 高，左右与卡片边界齐平）
        let rowY = H - topH - rowH - 1
        let swapW: CGFloat = 22, smallGap: CGFloat = 4, divGap: CGFloat = 6, divW: CGFloat = 1
        let pillsSpan = max(180, contentW - swapW - smallGap * 2 - divGap * 2 - divW)
        let srcW = round(pillsSpan * 0.25)
        let dstW = round(pillsSpan * 0.27)
        let engW = pillsSpan - srcW - dstW
        sourceLangPill.frame = NSRect(x: pad, y: rowY, width: srcW, height: rowH)
        swapLangBtn.frame = NSRect(x: sourceLangPill.frame.maxX + smallGap, y: rowY, width: swapW, height: rowH)
        targetLangPill.frame = NSRect(x: swapLangBtn.frame.maxX + smallGap, y: rowY, width: dstW, height: rowH)
        controlDivider.frame = NSRect(x: targetLangPill.frame.maxX + divGap, y: rowY + 4, width: divW, height: rowH - 8)
        enginePill.frame = NSRect(x: controlDivider.frame.maxX + divGap, y: rowY, width: engW, height: rowH)

        var availTopY = rowY - 7

        // 3) 可选辅助功能提示条
        if needsAccessibilityBanner {
            let bh: CGFloat = 28
            axBanner.isHidden = false
            axBanner.frame = NSRect(x: pad, y: availTopY - bh, width: contentW, height: bh)
            let gsz = axGrantBtn.intrinsicContentSize
            axGrantBtn.frame = NSRect(x: contentW - gsz.width - 5, y: round((bh - gsz.height) * 0.5), width: gsz.width, height: gsz.height)
            ResultWindowChrome.placeCenteredNonFlipped(axBannerLabel, x: 12, width: max(40, axGrantBtn.frame.minX - 18), centerY: bh * 0.5)
            availTopY = axBanner.frame.minY - 7
        } else {
            axBanner.isHidden = true
        }

        // 4) 原文卡片 + 译文卡片（统一 12pt 内文字左基准线与 24pt 纤细卡片头）
        let bodyBottomY = botH
        let totalBodyH = max(140, availTopY - bodyBottomY)
        let cardGap: CGFloat = 7
        let srcH = max(84, round((totalBodyH - cardGap) * 0.42))
        let resH = max(84, totalBodyH - cardGap - srcH)
        let cardHeaderH: CGFloat = 24

        sourceCard.frame = NSRect(x: pad, y: availTopY - srcH, width: contentW, height: srcH)
        let hdrY = srcH - cardHeaderH
        sourceDivider.frame = NSRect(x: 0, y: hdrY, width: contentW, height: 1)
        var sRightX = contentW - 5
        let miniBtnY = round(hdrY + (cardHeaderH - 18) * 0.5)
        for btn in [translateNowBtn!, clearBtn!, splitCodeBtn!, mergeLinesBtn!] {
            let sz = btn.intrinsicContentSize
            sRightX -= sz.width
            btn.frame = NSRect(x: sRightX, y: miniBtnY, width: sz.width, height: sz.height)
            sRightX -= 3
        }
        sourceHeaderLabel.sizeToFit()
        ResultWindowChrome.placeCenteredNonFlipped(sourceHeaderLabel, x: 12, width: sourceHeaderLabel.frame.width + 2, centerY: hdrY + cardHeaderH * 0.5)
        sourceCountLabel.sizeToFit()
        let cntX = sourceHeaderLabel.frame.maxX + 6
        ResultWindowChrome.placeCenteredNonFlipped(sourceCountLabel, x: cntX, width: max(0, min(sourceCountLabel.frame.width + 2, sRightX - cntX - 4)), centerY: hdrY + cardHeaderH * 0.5)

        sourceScrollView.frame = NSRect(x: 4, y: 2, width: contentW - 8, height: max(36, hdrY - 3))
        (sourceCard as? TextCardView)?.bodyMaxY = hdrY
        syncTextViewBounds(sourceTextView, in: sourceScrollView)
        sourcePlaceholderLabel.sizeToFit()
        sourcePlaceholderLabel.frame = NSRect(
            x: 12,
            y: max(6, sourceScrollView.frame.maxY - sourcePlaceholderLabel.frame.height - 7),
            width: max(40, contentW - 24),
            height: sourcePlaceholderLabel.frame.height
        )

        resultCard.frame = NSRect(x: pad, y: bodyBottomY, width: contentW, height: resH)
        let rHdrY = resH - cardHeaderH
        resultDivider.frame = NSRect(x: 0, y: rHdrY, width: contentW, height: 1)
        resultHeaderLabel.sizeToFit()
        ResultWindowChrome.placeCenteredNonFlipped(resultHeaderLabel, x: 12, width: resultHeaderLabel.frame.width + 2, centerY: rHdrY + cardHeaderH * 0.5)
        resultBadgeLabel.sizeToFit()
        let rbX = resultHeaderLabel.frame.maxX + 6
        ResultWindowChrome.placeCenteredNonFlipped(resultBadgeLabel, x: rbX, width: max(0, contentW - rbX - 12), centerY: rHdrY + cardHeaderH * 0.5)
        resultScrollView.frame = NSRect(x: 4, y: 2, width: contentW - 8, height: max(36, rHdrY - 3))
        (resultCard as? TextCardView)?.bodyMaxY = rHdrY
        syncTextViewBounds(resultTextView, in: resultScrollView)

        // 5) 紧凑底栏
        let botBtnY = round((botH - 24) * 0.5)
        let cpSz = copyBtn.intrinsicContentSize
        copyBtn.frame = NSRect(x: W - pad - cpSz.width, y: botBtnY, width: cpSz.width, height: 24)
        var leftEdgeX = copyBtn.frame.minX - 8
        if !pasteBackBtn.isHidden {
            let pbSz = pasteBackBtn.intrinsicContentSize
            pasteBackBtn.frame = NSRect(x: copyBtn.frame.minX - pbSz.width - 5, y: botBtnY, width: pbSz.width, height: 24)
            leftEdgeX = pasteBackBtn.frame.minX - 8
        }
        hintLabel.sizeToFit()
        ResultWindowChrome.placeCenteredNonFlipped(hintLabel, x: pad, width: max(0, leftEdgeX - pad - 2), centerY: botH * 0.5)
    }

    func applyWindowTheme(dark: Bool) {
        guard let win = window, let root = win.contentView else { return }
        ResultWindowChrome.applyAppearance(to: win, dark: dark)
        ResultWindowChrome.syncThemeButton(themeBtn, dark: dark)
        let dividerColor = ResultTheme.cgColor(ResultTheme.borderHairline, dark: dark)
        controlDivider.layer?.backgroundColor = dividerColor
        sourceDivider.layer?.backgroundColor = dividerColor
        resultDivider.layer?.backgroundColor = dividerColor
        axBanner.layer?.backgroundColor = ResultTheme.cgColor(ResultTheme.activeSoftFill, dark: dark)
        ResultWindowChrome.styleCardLayer(sourceCard, dark: dark)
        resultCard.layer?.backgroundColor = ResultTheme.cgColor(ResultTheme.transWellFill, dark: dark)
        resultCard.layer?.borderColor = dividerColor
        ResultWindowChrome.invalidateSubtree(root)
    }

    private func syncTextViewBounds(_ tv: NSTextView, in scroll: NSScrollView) {
        let cs = scroll.contentSize
        tv.minSize = NSSize(width: 0, height: max(40, cs.height))
        var frame = tv.frame
        frame.size.width = cs.width
        if frame.size.height < cs.height { frame.size.height = cs.height }
        tv.frame = frame
    }

    #if DEBUG
    func debugPrepareForAudit() {
        ensureWindowCreated()
        needsAccessibilityBanner = true
        setSourceTextProgrammatically("Click here to configure API providers.")
        resultTextView.string = "点击此处配置翻译接口与大模型服务。"
        resultBadgeLabel.stringValue = "✓ \(L("Apple 离线翻译")) · 42ms"
        pasteBackBtn.isHidden = false
        updateSourceMetaAndPlaceholder()
        relayoutContent()
    }
    #endif
}

/// 完全穿透鼠标事件的占位文本标签（避免空输入框第一行点击被占位文本拦截为窗口拖动）
private final class PassThroughLabel: NSTextField {
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 文本编辑卡片容器：禁止卡片内部误触窗口拖动，点击正文区域任意空白或边距均立即聚焦输入框
private final class TextCardView: NSView {
    weak var targetTextView: NSTextView?
    var bodyMaxY: CGFloat = 0 { didSet { window?.invalidateCursorRects(for: self) } }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(cornerRadius: CGFloat) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1.0
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard bodyMaxY > 0 else { return }
        addCursorRect(NSRect(x: 0, y: 0, width: bounds.width, height: bodyMaxY), cursor: .iBeam)
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if pt.y <= bodyMaxY, let tv = targetTextView {
            window?.makeFirstResponder(tv)
            let end = (tv.string as NSString).length
            tv.setSelectedRange(NSRange(location: end, length: 0))
            return
        }
        super.mouseDown(with: event)
    }
}
