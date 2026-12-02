import AppKit
import Foundation
import MSnipCore

/// 独立纯文本翻译浮窗的视图树构建、自适应排版与深浅外观同步扩展
@MainActor
extension TextTranslateWindowController {
    func buildSubtree(in root: NSView) {
        titleLabel = ResultWindowChrome.makeLabel(L("文本翻译"), size: 13.5, weight: .bold, color: ResultTheme.inkPrimary)
        root.addSubview(titleLabel)

        topStatusLabel = ResultWindowChrome.makeLabel("", size: 11.5, weight: .medium, color: MSnipUITheme.success)
        topStatusLabel.lineBreakMode = .byTruncatingTail
        root.addSubview(topStatusLabel)

        pinBtn = OCRPillButton(title: "", symbol: isPinned ? "pin.fill" : "pin")
        pinBtn.setAccessibilityLabel(L("固定窗口"))
        pinBtn.onClick = { [weak self] in self?.togglePin() }
        root.addSubview(pinBtn)

        themeBtn = ResultWindowChrome.makeThemeButton { [weak self] dark in self?.applyWindowTheme(dark: dark) }
        themeBtn.setAccessibilityLabel(L("切换深浅外观"))
        root.addSubview(themeBtn)

        historyBtn = OCRPillButton(title: "", symbol: "clock")
        historyBtn.toolTip = L("查看本次启动后的最近翻译记录")
        historyBtn.setAccessibilityLabel(L("翻译历史"))
        historyBtn.onClick = { [weak self] in self?.showHistoryMenu() }
        root.addSubview(historyBtn)

        settingsBtn = OCRPillButton(title: "", symbol: "slider.horizontal.3")
        settingsBtn.toolTip = L("前往「设置 → 模型与服务」配置翻译引擎")
        settingsBtn.setAccessibilityLabel(L("翻译设置"))
        settingsBtn.onClick = { [weak self] in
            self?.isSuppressingAutoClose = true
            self?.onOpenSettings?()
        }
        root.addSubview(settingsBtn)

        // 语种与引擎条
        let strip = NSView()
        strip.wantsLayer = true
        strip.layer?.cornerRadius = 9
        strip.layer?.cornerCurve = .continuous
        strip.layer?.borderWidth = 1.0
        root.addSubview(strip)
        controlStrip = strip

        sourceLangPill = LightDropdownPill(symbol: "text.bubble")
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
        strip.addSubview(sourceLangPill)

        swapLangBtn = OCRPillButton(title: "", symbol: "arrow.left.arrow.right")
        swapLangBtn.toolTip = L("互换源语种与目标语种")
        swapLangBtn.setAccessibilityLabel(L("互换语种"))
        swapLangBtn.onClick = { [weak self] in self?.swapLanguages() }
        strip.addSubview(swapLangBtn)

        targetLangPill = LightDropdownPill(symbol: "globe")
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
        strip.addSubview(targetLangPill)

        enginePill = LightDropdownPill(symbol: "cpu")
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
        strip.addSubview(enginePill)

        // 辅助功能权限轻提醒栏
        axBanner = NSView()
        axBanner.wantsLayer = true
        axBanner.layer?.cornerRadius = 8
        axBanner.layer?.cornerCurve = .continuous
        axBanner.isHidden = true
        axBannerLabel = ResultWindowChrome.makeLabel(L("开启「辅助功能」后支持自动划词取词与一键回填"), size: 11.5, weight: .medium, color: ResultTheme.inkPrimary)
        axBannerLabel.lineBreakMode = .byTruncatingTail
        axBanner.addSubview(axBannerLabel)
        axGrantBtn = OCRPillButton(title: L("前往授权 ›"))
        axGrantBtn.onClick = { [weak self] in
            self?.isSuppressingAutoClose = true
            self?.onOpenAccessibilityGuide?()
        }
        axBanner.addSubview(axGrantBtn)
        root.addSubview(axBanner)

        // 原文卡片
        sourceCard = ResultWindowChrome.makeCardContainer(cornerRadius: 10)
        sourceHeaderLabel = ResultWindowChrome.makeLabel(L("原文"), size: 11.5, weight: .semibold, color: ResultTheme.inkSecondary)
        sourceCard.addSubview(sourceHeaderLabel)
        sourceCountLabel = ResultWindowChrome.makeLabel("", size: 11, weight: .regular, color: ResultTheme.inkMuted)
        sourceCard.addSubview(sourceCountLabel)

        mergeLinesBtn = OCRPillButton(title: L("合并断行"), symbol: "text.alignleft")
        mergeLinesBtn.toolTip = L("智能合并 PDF 与终端复制产生的硬换行")
        mergeLinesBtn.onClick = { [weak self] in self?.toggleMergeLineBreaks() }
        sourceCard.addSubview(mergeLinesBtn)

        splitCodeBtn = OCRPillButton(title: "", symbol: "curlybraces")
        splitCodeBtn.toolTip = L("拆分驼峰与下划线标识符（便于查代码词义）")
        splitCodeBtn.setAccessibilityLabel(L("拆分代码标识符"))
        splitCodeBtn.onClick = { [weak self] in self?.applySplitCodeIdentifiers() }
        sourceCard.addSubview(splitCodeBtn)

        clearBtn = OCRPillButton(title: "", symbol: "xmark.circle")
        clearBtn.toolTip = L("清空原文")
        clearBtn.setAccessibilityLabel(L("清空原文"))
        clearBtn.onClick = { [weak self] in self?.clearInput() }
        sourceCard.addSubview(clearBtn)

        translateNowBtn = OCRPillButton(title: "", symbol: "arrow.clockwise")
        translateNowBtn.toolTip = L("立即翻译 (↩)")
        translateNowBtn.setAccessibilityLabel(L("立即翻译"))
        translateNowBtn.onClick = { [weak self] in self?.triggerTranslation() }
        sourceCard.addSubview(translateNowBtn)

        let (srcScroll, srcTV) = makeTextEditor(textColor: ResultTheme.inkPrimary, editable: true)
        srcTV.delegate = self
        sourceScrollView = srcScroll
        sourceTextView = srcTV
        sourceCard.addSubview(srcScroll)

        sourcePlaceholderLabel = ResultWindowChrome.makeLabel(L("输入或粘贴文字，按 ↩ 翻译（⇧↩ 换行）"), size: 12.5, weight: .regular, color: ResultTheme.inkMuted)
        sourcePlaceholderLabel.lineBreakMode = .byTruncatingTail
        sourceCard.addSubview(sourcePlaceholderLabel)
        root.addSubview(sourceCard)

        // 译文卡片
        resultCard = ResultWindowChrome.makeCardContainer(cornerRadius: 10)
        resultHeaderLabel = ResultWindowChrome.makeLabel(L("译文"), size: 11.5, weight: .semibold, color: ResultTheme.accent)
        resultCard.addSubview(resultHeaderLabel)
        resultBadgeLabel = ResultWindowChrome.makeLabel("", size: 11, weight: .medium, color: ResultTheme.inkMuted)
        resultBadgeLabel.lineBreakMode = .byTruncatingTail
        resultCard.addSubview(resultBadgeLabel)

        let (resScroll, resTV) = makeTextEditor(textColor: ResultTheme.inkTrans, editable: true)
        resultScrollView = resScroll
        resultTextView = resTV
        resultCard.addSubview(resScroll)
        root.addSubview(resultCard)

        // 底部动作条
        hintLabel = ResultWindowChrome.makeLabel(L("↩ 翻译 · ⇧↩ 换行"), size: 11, weight: .regular, color: ResultTheme.inkMuted)
        hintLabel.lineBreakMode = .byTruncatingTail
        root.addSubview(hintLabel)

        pasteBackBtn = OCRPillButton(title: L("回填原处 (⌥↩)"), symbol: "return")
        pasteBackBtn.toolTip = L("将译文直接粘贴回呼出前的应用选区或光标处")
        pasteBackBtn.onClick = { [weak self] in self?.performPasteBack() }
        root.addSubview(pasteBackBtn)

        copyBtn = OCRPillButton(title: L("复制译文 (⌘↩)"), symbol: "doc.on.doc", primary: true)
        copyBtn.onClick = { [weak self] in self?.copyTranslation(closeAfterIfUnpinned: false) }
        root.addSubview(copyBtn)
    }

    private func makeTextEditor(textColor: NSColor, editable: Bool) -> (NSScrollView, NSTextView) {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 460, height: 120))
        scroll.drawsBackground = false; scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true; scroll.scrollerStyle = .overlay; scroll.horizontalScrollElasticity = .none

        let tv = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        tv.minSize = NSSize(width: 0, height: 48)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true; tv.isHorizontallyResizable = false; tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true; tv.drawsBackground = false
        tv.isEditable = editable; tv.isSelectable = true; tv.isRichText = false; tv.allowsUndo = editable
        tv.font = .systemFont(ofSize: editorFontSize)
        tv.textColor = textColor
        tv.insertionPointColor = ResultTheme.accent
        tv.textContainerInset = NSSize(width: 10, height: 8)
        let para = NSMutableParagraphStyle(); para.lineSpacing = 4.5
        tv.defaultParagraphStyle = para
        tv.typingAttributes = [.font: NSFont.systemFont(ofSize: editorFontSize), .foregroundColor: textColor, .paragraphStyle: para]
        scroll.documentView = tv
        return (scroll, tv)
    }

    func relayoutContent() {
        guard let root = window?.contentView else { return }
        let W = root.bounds.width, H = root.bounds.height
        let pad: CGFloat = 14
        let topH: CGFloat = 42, stripH: CGFloat = 34, botH: CGFloat = 46
        ResultWindowChrome.alignTrafficLights(in: window, barHeight: topH)

        // 1) 顶栏（isFlipped == false 坐标系：y 从底往上）
        let topBtnY = round(H - topH + (topH - 28) * 0.5)
        var rightX = W - pad
        for btn in [pinBtn!, themeBtn!, historyBtn!, settingsBtn!] {
            let sz = btn.intrinsicContentSize
            rightX -= sz.width
            btn.frame = NSRect(x: rightX, y: topBtnY, width: sz.width, height: sz.height)
            rightX -= 6
        }
        titleLabel.sizeToFit()
        titleLabel.frame.origin = NSPoint(x: 42, y: round(H - topH + (topH - titleLabel.frame.height) * 0.5))
        topStatusLabel.sizeToFit()
        let badgeX = titleLabel.frame.maxX + 10
        let maxBadgeW = max(0, rightX - badgeX - 4)
        topStatusLabel.frame = NSRect(
            x: badgeX,
            y: round(H - topH + (topH - topStatusLabel.frame.height) * 0.5),
            width: min(topStatusLabel.frame.width, maxBadgeW),
            height: topStatusLabel.frame.height
        )

        // 2) 语种与引擎条
        let stripY = H - topH - stripH - 2
        let contentW = W - pad * 2
        controlStrip.frame = NSRect(x: pad, y: stripY, width: contentW, height: stripH)
        let innerW = contentW - 12
        let swapW: CGFloat = 28, gap: CGFloat = 6
        let pillsSpan = max(180, innerW - swapW - gap * 3)
        let srcW = round(pillsSpan * 0.25)
        let dstW = round(pillsSpan * 0.29)
        let engW = pillsSpan - srcW - dstW
        sourceLangPill.frame = NSRect(x: 6, y: 3, width: srcW, height: 28)
        swapLangBtn.frame = NSRect(x: sourceLangPill.frame.maxX + gap, y: 3, width: swapW, height: 28)
        targetLangPill.frame = NSRect(x: swapLangBtn.frame.maxX + gap, y: 3, width: dstW, height: 28)
        enginePill.frame = NSRect(x: targetLangPill.frame.maxX + gap, y: 3, width: engW, height: 28)

        var availTopY = stripY - 8

        // 3) 可选辅助功能提示条
        if needsAccessibilityBanner {
            let bh: CGFloat = 34
            axBanner.isHidden = false
            axBanner.frame = NSRect(x: pad, y: availTopY - bh, width: contentW, height: bh)
            let gsz = axGrantBtn.intrinsicContentSize
            axGrantBtn.frame = NSRect(x: contentW - gsz.width - 5, y: 3, width: gsz.width, height: 28)
            ResultWindowChrome.placeCenteredNonFlipped(axBannerLabel, x: 10, width: max(40, axGrantBtn.frame.minX - 18), centerY: bh * 0.5)
            availTopY = axBanner.frame.minY - 8
        } else {
            axBanner.isHidden = true
        }

        // 4) 原文卡片 + 译文卡片
        let bodyBottomY = botH
        let totalBodyH = max(160, availTopY - bodyBottomY)
        let cardGap: CGFloat = 10
        let srcH = max(96, round((totalBodyH - cardGap) * 0.41))
        let resH = max(96, totalBodyH - cardGap - srcH)

        sourceCard.frame = NSRect(x: pad, y: availTopY - srcH, width: contentW, height: srcH)
        let cardHeaderH: CGFloat = 32
        let hdrY = srcH - cardHeaderH
        var sRightX = contentW - 6
        for btn in [translateNowBtn!, clearBtn!, splitCodeBtn!, mergeLinesBtn!] {
            let sz = btn.intrinsicContentSize
            sRightX -= sz.width
            btn.frame = NSRect(x: sRightX, y: hdrY + 2, width: sz.width, height: 28)
            sRightX -= 5
        }
        sourceHeaderLabel.sizeToFit()
        ResultWindowChrome.placeCenteredNonFlipped(sourceHeaderLabel, x: 12, width: sourceHeaderLabel.frame.width + 2, centerY: hdrY + cardHeaderH * 0.5)
        sourceCountLabel.sizeToFit()
        let cntX = sourceHeaderLabel.frame.maxX + 8
        ResultWindowChrome.placeCenteredNonFlipped(sourceCountLabel, x: cntX, width: max(0, min(sourceCountLabel.frame.width + 2, sRightX - cntX - 4)), centerY: hdrY + cardHeaderH * 0.5)

        sourceScrollView.frame = NSRect(x: 4, y: 4, width: contentW - 8, height: max(44, hdrY - 6))
        sourceTextView.frame.size.width = sourceScrollView.contentSize.width
        sourcePlaceholderLabel.sizeToFit()
        sourcePlaceholderLabel.frame = NSRect(
            x: 18,
            y: max(8, sourceScrollView.frame.maxY - sourcePlaceholderLabel.frame.height - 9),
            width: max(40, contentW - 36),
            height: sourcePlaceholderLabel.frame.height
        )

        resultCard.frame = NSRect(x: pad, y: bodyBottomY, width: contentW, height: resH)
        let rHdrY = resH - cardHeaderH
        resultHeaderLabel.sizeToFit()
        ResultWindowChrome.placeCenteredNonFlipped(resultHeaderLabel, x: 12, width: resultHeaderLabel.frame.width + 2, centerY: rHdrY + cardHeaderH * 0.5)
        resultBadgeLabel.sizeToFit()
        let rbX = resultHeaderLabel.frame.maxX + 8
        ResultWindowChrome.placeCenteredNonFlipped(resultBadgeLabel, x: rbX, width: max(0, contentW - rbX - 12), centerY: rHdrY + cardHeaderH * 0.5)
        resultScrollView.frame = NSRect(x: 4, y: 4, width: contentW - 8, height: max(44, rHdrY - 6))
        resultTextView.frame.size.width = resultScrollView.contentSize.width

        // 5) 底栏
        let botBtnY = round((botH - 28) * 0.5)
        let cpSz = copyBtn.intrinsicContentSize
        copyBtn.frame = NSRect(x: W - pad - cpSz.width, y: botBtnY, width: cpSz.width, height: 28)
        var leftEdgeX = copyBtn.frame.minX - 8
        if !pasteBackBtn.isHidden {
            let pbSz = pasteBackBtn.intrinsicContentSize
            pasteBackBtn.frame = NSRect(x: copyBtn.frame.minX - pbSz.width - 8, y: botBtnY, width: pbSz.width, height: 28)
            leftEdgeX = pasteBackBtn.frame.minX - 8
        }
        hintLabel.sizeToFit()
        ResultWindowChrome.placeCenteredNonFlipped(hintLabel, x: pad + 2, width: max(0, leftEdgeX - pad - 4), centerY: botH * 0.5)
    }

    func applyWindowTheme(dark: Bool) {
        guard let win = window, let root = win.contentView else { return }
        ResultWindowChrome.applyAppearance(to: win, dark: dark)
        ResultWindowChrome.syncThemeButton(themeBtn, dark: dark)
        controlStrip.layer?.backgroundColor = ResultTheme.cgColor(ResultTheme.subtleFill, dark: dark)
        controlStrip.layer?.borderColor = ResultTheme.cgColor(ResultTheme.borderHairline, dark: dark)
        axBanner.layer?.backgroundColor = ResultTheme.cgColor(ResultTheme.activeSoftFill, dark: dark)
        ResultWindowChrome.styleCardLayer(sourceCard, dark: dark)
        resultCard.layer?.backgroundColor = ResultTheme.cgColor(ResultTheme.transWellFill, dark: dark)
        resultCard.layer?.borderColor = ResultTheme.cgColor(ResultTheme.borderHairline, dark: dark)
        ResultWindowChrome.invalidateSubtree(root)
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
