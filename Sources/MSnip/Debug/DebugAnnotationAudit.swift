#if DEBUG
import AppKit
import MSnipCore

extension DebugSettingsPersistenceAudit {
    static func auditPolylineInput() -> [String] {
        guard let image = DebugSettingsSnapshot.sampleImage(width: 480, height: 340), let screen = NSScreen.main
        else { return ["Missing polyline fixture"] }
        let prefs = AnnotationSettings()
        let overlay = OverlayView(snapshot: ScreenSnapshot(screen: screen, displayID: 0, cgImage: image),
                                  regionDetector: RegionDetector(windows: [], chrome: .empty, primaryScreenHeight: screen.frame.height),
                                  annotationSettings: prefs, colorCopyFormat: .hex, showShortcutTips: false,
                                  lastHistorySelection: nil, pinHint: "")
        overlay.selection = CGRect(x: 20, y: 20, width: 410, height: 250)
        var copied = false
        overlay.onFinishCopy = { _, _, _ in copied = true }
        overlay.handleToolbarAction(.selectTool(.arrow))
        overlay.handleToolbarAction(.togglePolyline)
        let a = CGPoint(x: 85, y: 85), b = CGPoint(x: 240, y: 85), c = CGPoint(x: 240, y: 200)
        func click(_ view: NSView, _ pt: CGPoint, _ count: Int = 1, zoom: CGFloat = 1) {
            let location = view.convert(CGPoint(x: pt.x * zoom, y: pt.y * zoom), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 1,
                    windowNumber: 0, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
                if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
            }
        }
        func key(_ view: NSView, _ code: UInt16, command: Bool = false) {
            view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: command ? .command : [],
                timestamp: 1, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: code)!)
        }
        click(overlay, a)
        click(overlay, b)
        key(overlay, 6, command: true)
        guard overlay.polyline.lastVertex == a, overlay.draftAnnotation == nil, overlay.toolbar.canUndo
        else { return ["Undo while drawing must step back one vertex"] }
        key(overlay, 53)
        guard overlay.selection != nil, overlay.doc.isEmpty, !overlay.toolbar.canUndo, !overlay.polyline.isActive
        else { return ["Escape canceled the capture instead of the draft"] }
        click(overlay, a)
        click(overlay, b)
        overlay.processLiveHoverPoint(c)
        guard overlay.doc.isEmpty, overlay.draftAnnotation?.payload == .arrow(from: a, to: c, anchors: [b])
        else { return ["Pointer preview committed a partial polyline"] }
        click(overlay, c)
        click(overlay, c, 2)
        guard !copied, overlay.doc.objects.count == 1, overlay.doc.objects[0].payload == .arrow(from: a, to: c, anchors: [b]),
              overlay.doc.undo(), overlay.doc.isEmpty, overlay.doc.redo() else { return ["Double click must finish exactly one arrow"] }
        let pin = PinAnnotationCanvasView(baseSampler: PixelSampler(cgImage: image), baseSize: NSSize(width: 480, height: 340),
                                          imageScale: 1, settings: prefs)
        pin.zoomProvider = { 0.5 }
        _ = pin.handleEditorToolbarAction(.selectTool(.line), baseImage: image)
        click(pin, a, zoom: 0.5)
        click(pin, b, zoom: 0.5)
        click(pin, c, zoom: 0.5)
        click(pin, c, 2, zoom: 0.5)
        guard pin.doc.objects.count == 1, pin.doc.objects[0].payload == .line(from: a, to: c, anchors: [b])
        else { return ["Scaled editor lost polyline vertices"] }
        let d = CGPoint(x: 85, y: 275), e = CGPoint(x: 355, y: 275)
        click(pin, d, zoom: 0.5)
        click(pin, e, zoom: 0.5)
        click(pin, c, zoom: 0.5)
        key(pin, 51)
        pin.previewPolyline(at: a, shift: false)
        key(pin, 36)
        guard pin.doc.objects.count == 2, pin.doc.objects[1].payload == .line(from: d, to: e)
        else { return ["Return included the unconfirmed cursor position"] }

        // 开启折线后，从空白处直接拖到另一端仍应画普通单段线。
        let from = CGPoint(x: 320, y: 45), to = CGPoint(x: 395, y: 160)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
            let p = type == .leftMouseDown ? from : to
            let event = NSEvent.mouseEvent(with: type, location: overlay.convert(p, to: nil), modifierFlags: [], timestamp: 2,
                windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            if type == .leftMouseDown { overlay.mouseDown(with: event) }
            else if type == .leftMouseDragged { overlay.mouseDragged(with: event) }
            else { overlay.mouseUp(with: event) }
        }
        guard !overlay.polyline.isActive, overlay.doc.objects.count == 2,
              overlay.doc.objects[1].payload == .arrow(from: from, to: to) else { return ["Drag no longer draws a single arrow"] }
        return []
    }

    static func auditAnnotationPreferences() -> [String] {
        let old = #"{"defaultColorIndex":2,"defaultLineWidth":4,"defaultTextCapsule":true,"defaultArrowStyle":2}"#
        guard var cfg = try? JSONDecoder().decode(AppConfig.self, from: Data(old.utf8)),
              cfg.annotations.style.color == RGBAColor.presets[2], cfg.annotations.style.lineWidth == 4,
              cfg.annotations.style.textCapsule, cfg.annotations.style.arrowStyle == .openV,
              let image = DebugSettingsSnapshot.sampleImage(width: 400, height: 320)
        else { return ["Missing legacy annotation preferences"] }
        let invalid = #"{"shapeTool":9,"brushTool":2,"redactionTool":4,"lastTool":99,"pickedColor":"invalid","defaultColorIndex":1}"#
        guard let sanitized = try? JSONDecoder().decode(AppConfig.self, from: Data(invalid.utf8)),
              sanitized.annotations.tools == AnnotationToolChoices(), sanitized.annotations.lastTool == nil,
              sanitized.annotations.style.color == RGBAColor.presets[1] else { return ["Invalid preferences changed unrelated tools"] }
        let prefs = AnnotationSettings(cfg.annotations)
        prefs.onChange = { cfg.annotations = $0 }
        let editor = ImageInlineEditorView(frame: NSRect(x: 0, y: 0, width: 820, height: 560))
        editor.annotationSettings = prefs
        editor.enter(title: "Test", cgImage: image, scaleFactor: 1, mode: .preview(writesToCollage: false, hasRevert: false))
        defer { editor.dismissInline() }
        for action: ToolbarView.Action in [.selectTool(.ellipse), .selectShapeStyle(.filled), .selectTool(.line),
                                          .toggleDashed, .togglePolyline, .selectStroke(1), .selectTool(.gaussianBlur), .selectStroke(12),
                                          .selectTool(.text), .selectStroke(8), .selectColor(RGBAColor(19, 65, 112))] {
            editor.handleToolbarAction(action)
        }
        editor.loadBaseImage(image)
        guard let canvas = editor.annotationCanvas, canvas.activeTool == .text,
              canvas.style.fontSize == 34, canvas.style.mosaicBlockSize == 26, canvas.style.lineWidth == 1,
              canvas.style.color == RGBAColor(19, 65, 112), canvas.style.dashed, canvas.style.polyline, canvas.style.shapeStyle == .filled,
              let data = try? JSONEncoder().encode(cfg),
              let loaded = try? JSONDecoder().decode(AppConfig.self, from: data),
              loaded.annotations == cfg.annotations, loaded.annotations.tools.shape == .ellipse,
              loaded.annotations.tools.brush == .line, loaded.annotations.tools.redaction == .gaussianBlur
        else { return ["Rebuilding or reopening the editor lost annotation preferences"] }
        let saved = cfg.annotations
        canvas.doc.append(Annotation(payload: .rect(CGRect(x: 5, y: 5, width: 90, height: 70)), style: AnnotationStyle()))
        canvas.selectedIndex = 0
        guard cfg.annotations == saved else { return ["Selecting an annotation changed the defaults"] }
        editor.handleToolbarAction(.selectColor(RGBAColor.presets[3]))
        canvas.selectedIndex = nil
        var expected = saved
        expected.style.color = RGBAColor.presets[3]
        guard cfg.annotations == expected, canvas.style == expected.style else { return ["Editing a color overwrote other defaults"] }
        let textOrigin = CGPoint(x: 55, y: 70), leader = CGPoint(x: 19, y: 20)
        let text = Annotation(payload: .text(origin: textOrigin, content: "Old", measuredSize: CGSize(width: 50, height: 30), tail: leader),
                              style: AnnotationStyle(fontSize: 25))
        canvas.doc.append(text)
        editor.handleToolbarAction(.selectTool(.rect))
        canvas.startTextField(at: .zero, existing: 1)
        guard canvas.activeStyleTool == .text, canvas.selectedIndex == 1, canvas.style.fontSize == 25,
              editor.subbarView.activeTool == .text else { return ["Editing text did not restore text controls"] }
        editor.handleToolbarAction(.selectStroke(9))
        canvas.textField?.stringValue = "  New  "
        canvas.commitTextField()
        guard case .text(let p, let value, let measured, let tail) = canvas.doc.objects[1].payload,
              p == textOrigin, tail == leader, value == "New", canvas.doc.objects[1].id == text.id,
              measured == AnnotationRenderer.measureText("New", fontSize: 37, capsule: false),
              canvas.doc.undo(), canvas.doc.objects[1] == text else { return ["Editing text lost its anchor, size or undo"] }
        canvas.startTextField(at: .zero, existing: 1)
        canvas.textField?.stringValue = "  "
        canvas.commitTextField()
        guard canvas.selectedIndex == nil, canvas.doc.objects.count == 1,
              canvas.style == cfg.annotations.style, canvas.doc.undo(), canvas.doc.objects[1] == text
        else { return ["Deleting edited text did not restore defaults and undo"] }
        return []
    }

    static func auditToolbarSymbols() -> [String] {
        for action in [CanvasAction.text, .longShot, .ocr, .translate] {
            let symbol = action.symbol
            guard MSnipUITheme.menuSymbol(symbol)?.isTemplate == true else { return ["Missing menu icon: \(symbol)"] }
        }
        // 从真实工具栏收集符号，连同记住的同组工具、撤销组和录屏准备栏一起检查。
        let bar = ToolbarView()
        bar.canUndo = true
        bar.showsShelfButton = true
        var symbols = Set<String>()
        func collect() {
            bar.rebuildItems()
            for item in bar.items {
                switch item.visual {
                case .icon(let symbol, _, _, _), .groupedTool(let symbol, _, _): symbols.insert(symbol)
                default: break
                }
            }
        }
        collect()
        let tools = bar.items.compactMap { item -> CGFloat? in
            guard case .groupedTool = item.visual else { return nil }
            return item.rect.midX
        }
        guard tools.count == 7, zip(tools, tools.dropFirst()).allSatisfy({ (34...36).contains($1 - $0) }) else {
            return ["Uneven capture tool spacing"]
        }
        for tool in [ToolKind.ellipse, .spotlight, .highlighter, .line, .gaussianBlur] {
            bar.activeTool = tool
            collect()
        }
        bar.isRecordingMode = true
        collect()
        bar.recordingSetup = .init(format: .mp4, microphone: true)
        collect()
        // 通过实际绘制入口检查矢量路径和系统字形，不用字号或画板尺寸代替可见墨迹。
        for scale in 1...3 {
            let pixels = 24 * scale
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32), let data = rep.bitmapData else {
                return ["Missing toolbar test bitmap"]
            }
            rep.size = NSSize(width: 24, height: 24)
            guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return ["Missing toolbar test context"] }
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = context
            let bounds = CGRect(origin: .zero, size: rep.size)
            for symbol in symbols {
                context.cgContext.clear(bounds)
                ToolbarView.drawToolbarIcon(symbol, in: bounds, alpha: 1, tint: .black)
                var minX = pixels, minY = pixels, maxX = -1, maxY = -1
                var coverage = 0
                for y in 0..<pixels {
                    for x in 0..<pixels {
                        let a = Int(data[y * rep.bytesPerRow + x * 4 + 3])
                        coverage += a
                        guard a >= 75 else { continue }
                        minX = min(minX, x); minY = min(minY, y)
                        maxX = max(maxX, x); maxY = max(maxY, y)
                    }
                }
                let side = max(maxX - minX, maxY - minY) + 1
                let ink = coverage / (255 * scale * scale)
                guard (12 * scale...18 * scale).contains(side), (20...105).contains(ink),
                      abs(minX + maxX + 1 - pixels) <= 2 * scale,
                      abs(minY + maxY + 1 - pixels) <= 2 * scale else {
                    return ["Toolbar icon \(symbol) at \(scale)x: \(side)px, coverage \(ink)"]
                }
            }
        }
        return []
    }
}
#endif
