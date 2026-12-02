import CoreGraphics
import Foundation
import MSnipCore

func testTranslationConfigAndModels() {
    // 1) 自动中英双向语种识别
    let enPair = TranslationTargetLang.resolve(target: .autoZhEn, sampleText: "Click here to configure API providers.")
    check(enPair.sourceApple == "en" && enPair.concreteTarget == .zhHans, "英文原文在自动互译模式下应译为简体中文")

    let zhPair = TranslationTargetLang.resolve(target: .autoZhEn, sampleText: "点击此处配置大模型与云端翻译接口")
    check(zhPair.sourceApple == "zh-Hans" && zhPair.concreteTarget == .en, "中文原文在自动互译模式下应自动互译为英文")

    let jaPair = TranslationTargetLang.resolve(target: .autoZhEn, sampleText: "スクリーンショットのテキストを翻訳します")
    check(jaPair.sourceApple == "ja" && jaPair.concreteTarget == .zhHans, "日文假名原文应识别为 ja 并译为简体中文")

    check(
        TranslationTargetLang.normalizedForLanguageDetection("g `CollageQuickLook`") == "g Collage Quick Look",
        "驼峰代码标识符与反引号应拆分为自然英文单词供语种识别"
    )
    check(
        TranslationTargetLang.normalizedForLanguageDetection("HTTPRequest_handler") == "HTTP Request handler",
        "连续大写缩写与下划线应正确拆分"
    )
    check(
        TranslationTargetLang.isASCIIOnlyLatinText("g `CollageQuickLook`")
            && !TranslationTargetLang.isASCIIOnlyLatinText("Bonjour, ça va ?")
            && !TranslationTargetLang.isASCIIOnlyLatinText("中文测试"),
        "纯 ASCII 拉丁文本判定应区分含重音欧语与中文"
    )

    // 2) OpenAI 兼容端点智能补全
    check(
        TranslationSettingsConfig.resolveChatCompletionsURL("https://api.deepseek.com")?.absoluteString
            == "https://api.deepseek.com/v1/chat/completions",
        "裸域名应自动补全 /v1/chat/completions"
    )
    check(
        TranslationSettingsConfig.resolveChatCompletionsURL("https://open.bigmodel.cn/api/paas/v4/")?.absoluteString
            == "https://open.bigmodel.cn/api/paas/v4/chat/completions",
        "带 /v4/ 的智谱地址应直接补全 /chat/completions"
    )

    // 3) 自定义 JSON 点分路径提取
    let mockJSON: [String: Any] = ["data": ["translations": [["text": "你好世界"]]]]
    check(
        TranslationSettingsConfig.extractJSONPath(mockJSON, path: "data.translations.0.text") == "你好世界",
        "点分 JSON 路径应支持嵌套字典与数组下标提取"
    )

    // 4) 0600 仅本人可读写权限持久化校验
    let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("msnip_trans_test_\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: tmpURL) }

    var cfg = TranslationSettingsConfig()
    check(cfg.profiles.count == 1 && cfg.resolvedActiveProfile?.kind == .appleNative, "开箱默认只应保留免费的 macOS 原生离线翻译")
    cfg.targetLang = .en
    cfg.save(to: tmpURL)

    let loaded = TranslationSettingsConfig.load(from: tmpURL)
    check(loaded.targetLang == .en && loaded.profiles.count == cfg.profiles.count, "翻译配置文件读写往返应完整一致")
    let perms = (try? FileManager.default.attributesOfItem(atPath: tmpURL.path)[.posixPermissions] as? NSNumber)?.int16Value ?? 0
    check(perms == 0o600, "翻译密钥配置文件权限必须严格为 0600，实际: \(String(perms, radix: 8))")

    // 5) 钥匙串加密隔离存储：开启后本地 JSON 自动脱敏清空 API Key，加载时透明回填，关闭时无损迁回
    let vault = MemoryCredentialStore()
    var secureCfg = TranslationSettingsConfig(profiles: [
        TranslationProviderProfile.makePreset(.appleNative),
        TranslationProviderProfile.makePreset(.openAICompatible, llmPreset: .zhipuFree)
    ])
    secureCfg.preferKeychainStorage = true
    secureCfg.profiles[1].apiKey = "sk-secret-zhipu-999"
    secureCfg.save(to: tmpURL, secretStore: vault)

    let rawDiskText = (try? String(contentsOf: tmpURL, encoding: .utf8)) ?? ""
    check(!rawDiskText.contains("sk-secret-zhipu-999"), "开启钥匙串存储后磁盘 JSON 中绝不应残留明文 API Key")

    let hydrated = TranslationSettingsConfig.load(from: tmpURL, secretStore: vault)
    check(hydrated.preferKeychainStorage && hydrated.profiles[1].apiKey == "sk-secret-zhipu-999", "加载配置时应从凭据仓透明回填 API Key")

    var migratedBack = hydrated
    migratedBack.preferKeychainStorage = false
    migratedBack.save(to: tmpURL, secretStore: vault)
    let acct = "translation.profile.\(migratedBack.profiles[1].id.uuidString)"
    check(vault.readSecret(account: acct) == nil, "关闭钥匙串存储后应清理凭据仓中的旧密钥条目")
    let reloadedPlain = TranslationSettingsConfig.load(from: tmpURL, secretStore: vault)
    check(reloadedPlain.profiles[1].apiKey == "sk-secret-zhipu-999", "关闭钥匙串存储后应无损恢复为 0600 本地配置存储")

    // 6) LaTeX 配置钥匙串脱敏及旧版缺省字段向后兼容
    let latexURL = FileManager.default.temporaryDirectory.appendingPathComponent("msnip_latex_test_\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: latexURL) }
    var latexCfg = LatexRecognitionConfig()
    latexCfg.simpleTexToken = "uat-token-888"
    latexCfg.save(to: latexURL, secretStore: vault, useKeychain: true)
    let latexRaw = (try? String(contentsOf: latexURL, encoding: .utf8)) ?? ""
    let latexLoaded = LatexRecognitionConfig.load(from: latexURL, secretStore: vault)
    check(!latexRaw.contains("uat-token-888") && latexLoaded.simpleTexToken == "uat-token-888", "LaTeX Token 开启钥匙串后应落盘脱敏并加载回填")

    // 用普通文件充当父目录，制造确定性的原子写入失败。迁出时所有域仍能从旧仓中读取。
    let invalidURL = tmpURL.appendingPathComponent("invalid.json")
    secureCfg.save(to: tmpURL, secretStore: vault)
    var ocrConfig = OCRRecognitionConfig()
    ocrConfig.baiduSecretKey = "fixture-ocr"
    vault.writeSecret(ocrConfig.baiduSecretKey, account: "ocr.baidu.secret")
    check(!migratedBack.save(to: invalidURL, secretStore: vault) && vault.readSecret(account: acct) == secureCfg.profiles[1].apiKey,
          "翻译设置写入失败时必须保留原凭据")
    check(!ocrConfig.save(to: invalidURL, secretStore: vault, useKeychain: false) && vault.readSecret(account: "ocr.baidu.secret") == ocrConfig.baiduSecretKey,
          "识字设置写入失败时必须保留原凭据")
    check(!latexCfg.save(to: invalidURL, secretStore: vault, useKeychain: false) && vault.readSecret(account: "latex.simpletex.token") == latexCfg.simpleTexToken,
          "公式设置写入失败时必须保留原凭据")

    // 7) Google 翻译级百种语种目录、搜索匹配与自由自定义目标语言测试
    check(TranslationLanguageCatalog.allEntries.count >= 110, "内置世界语种目录应不少于 110 种，实际: \(TranslationLanguageCatalog.allEntries.count)")
    let esHits = TranslationLanguageCatalog.allEntries.filter { $0.matches("西班牙") }
    check(esHits.contains(where: { $0.code == "es" }), "中文关键字搜索应命中 es 西班牙语")
    check(TranslationTargetLang.language("es").baiduCode == "spa" && TranslationTargetLang.language("vi").baiduCode == "vie", "百度不规则语种代码映射应准确")

    let customStyle = TranslationTargetLang.custom("地道粤语口语")
    check(customStyle.isCustom && customStyle.promptLanguageName == "地道粤语口语" && customStyle.baiduCode == "yue", "自定义目标应保留原始大模型提示词并智能推断云 API 回退语种码")
    let customCfg = TranslationSettingsConfig(targetLang: customStyle)
    customCfg.save(to: tmpURL)
    let reloadedCustom = TranslationSettingsConfig.load(from: tmpURL)
    check(reloadedCustom.targetLang == customStyle && reloadedCustom.targetLang.displayName == "自定义：地道粤语口语", "自定义目标语言 JSON 读写往返应完全一致")

    // 8) 兼容协议 URL 自动补全、Anthropic /v1 去重、局域网免 Key、思考标签剥离与 /models 解析
    check(
        LLMProtocolHelpers.resolveOpenAIModelsURL("https://api.deepseek.com/v1/chat/completions")?.absoluteString
            == "https://api.deepseek.com/v1/models",
        "完整 chat/completions 地址应自动推导对应的 /v1/models 地址"
    )
    check(
        LLMProtocolHelpers.resolveAnthropicMessagesURL("https://proxy.example.com/v1")?.absoluteString
            == "https://proxy.example.com/v1/messages",
        "Anthropic 兼容地址以 /v1 结尾时绝不应重复拼接 /v1/v1/messages"
    )
    check(
        LLMProtocolHelpers.isLocalOrPrivateEndpoint("http://192.168.1.88:8000/v1")
            && LLMProtocolHelpers.isLocalOrPrivateEndpoint("http://10.0.0.12:11434/v1")
            && LLMProtocolHelpers.isLocalOrPrivateEndpoint("http://macstudio.local:8080/v1")
            && !LLMProtocolHelpers.isLocalOrPrivateEndpoint("https://api.deepseek.com/v1"),
        "局域网私有 IP 与 .local 地址应判定为本地免 Key 兼容端点，公网域名仍需 API Key"
    )
    check(
        LLMProtocolHelpers.stripThinkingTags("<think>step 1\nstep 2</think>\n你好世界") == "你好世界",
        "应自动剥离思考类模型内联输出的 <think>...</think> 标签"
    )
    check(
        LLMProtocolHelpers.stripThinkingTags("<think>正在推理尚未闭合") == "",
        "流式传输未闭合 <think> 前缀时应暂不暴露推理草稿"
    )
    let openAIModelsJSON = Data("{\"data\":[{\"id\":\"deepseek-reasoner\"},{\"id\":\"deepseek-chat\"}]}".utf8)
    let parsedOpenAI = LLMProtocolHelpers.parseModelIDs(from: openAIModelsJSON, kind: .openAICompatible)
    check(parsedOpenAI == ["deepseek-chat", "deepseek-reasoner"], "OpenAI /v1/models JSON 应解析并排序模型列表")
    let geminiModelsJSON = Data("{\"models\":[{\"name\":\"models/gemini-2.0-flash\"}]}".utf8)
    let parsedGemini = LLMProtocolHelpers.parseModelIDs(from: geminiModelsJSON, kind: .geminiNative)
    check(parsedGemini == ["gemini-2.0-flash"], "Gemini 模型列表应自动去除 models/ 前缀")
    check(
        LLMQuickPreset.deepseek.providerKind == .openAICompatible
            && LLMQuickPreset.claude.providerKind == .anthropicCompatible
            && LLMQuickPreset.gemini.providerKind == .geminiNative
            && LLMQuickPreset.allCases.count >= 20,
        "统一 LLM 官网预设应覆盖 20+ 主流国内外厂商并准确映射到 OpenAI / Anthropic / Gemini 协议"
    )
    check(
        LLMQuickPreset.match(endpoint: "https://api.hunyuan.cloud.tencent.com/v1") == .hunyuan
            && LLMQuickPreset.match(endpoint: "https://api.groq.com/openai/v1") == .groq
            && LLMQuickPreset.match(endpoint: "https://qianfan.baidubce.com/v2") == .qianfan
            && LLMQuickPreset.match(endpoint: "http://127.0.0.1:1234/v1") == .lmStudioLocal,
        "根据官网端点地址应准确反查对应的官方预设与密钥控制台链接"
    )

    // 长截图原生广色域 ICC 透传验证（Display P3 帧经拼接导出后仍保持 Display P3，不强制降级为 sRGB）
    if let p3 = CGColorSpace(name: CGColorSpace.displayP3),
       let ctx = CGContext(data: nil, width: 64, height: 96, bitsPerComponent: 8, bytesPerRow: 0, space: p3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
        ctx.setFillColor(CGColor(colorSpace: p3, components: [0.95, 0.2, 0.1, 1.0])!)
        ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 96))
        if let f1 = ctx.makeImage() {
            let p3Stitcher = ScrollStitcher()
            _ = p3Stitcher.ingest(frame: f1)
            let finalP3 = p3Stitcher.renderFinalImage()
            check(
                finalP3?.colorSpace?.name == CGColorSpace.displayP3,
                "长截图拼接导出应保留源帧 Display P3 原生 ICC 色彩空间而非强制降级 sRGB"
            )
        }
    }

    // 三协议 SSE 增量块解析、非流式思考块过滤、批量编号行解包与剪贴板文本便签卡渲染回归单测
    check(
        LLMProtocolHelpers.parseOpenAISSEChunk("{\"choices\":[{\"delta\":{\"content\":\"你好\"}}]}") == "你好"
            && LLMProtocolHelpers.parseAnthropicSSEChunk("{\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"世界\"}}") == "世界"
            && LLMProtocolHelpers.parseGeminiSSEChunk("{\"candidates\":[{\"content\":{\"parts\":[{\"thought\":true,\"text\":\"reasoning\"},{\"text\":\"MSnip\"}]}}]}") == "MSnip",
        "OpenAI / Anthropic / Gemini 三协议 SSE 增量文本解析应准确提取并过滤思考块"
    )
    let anthropicThinkingJSON = Data("""
    {"content":[{"type":"thinking","thinking":"internal chain of thought"},{"type":"text","text":"截图翻译已准备就绪。"}]}
    """.utf8)
    check(
        LLMProtocolHelpers.extractAnthropicResponseText(from: anthropicThinkingJSON) == "截图翻译已准备就绪。",
        "Anthropic 非流式响应含前置 thinking 块时应跳过推理块并提取正文 text"
    )
    let geminiThinkingJSON = Data("""
    {"candidates":[{"content":{"parts":[{"thought":true,"text":"plan"},{"text":"截图翻译已就绪。"}]}}]}
    """.utf8)
    check(
        LLMProtocolHelpers.extractGeminiResponseText(from: geminiThinkingJSON) == "截图翻译已就绪。",
        "Gemini 非流式响应含 thought:true 分片时应跳过思考块并提取正文"
    )
    let openAIPartsJSON = Data("""
    {"choices":[{"message":{"content":[{"type":"reasoning","text":"think"},{"type":"text","text":"测试通过"}]}}]}
    """.utf8)
    check(
        LLMProtocolHelpers.extractOpenAIResponseText(from: openAIPartsJSON) == "测试通过",
        "OpenAI 非流式响应兼容分段内容数组并跳过 reasoning 块"
    )
    check(
        LLMProtocolHelpers.resolveGeminiGenerateURL(endpoint: "https://proxy.example.com", model: "gemini-2.5-flash", stream: false)?.absoluteString
            == "https://proxy.example.com/v1beta/models/gemini-2.5-flash:generateContent"
            && LLMProtocolHelpers.resolveGeminiGenerateURL(endpoint: "https://proxy.example.com/v1beta", model: "models/gemini-2.5-pro", stream: true)?.absoluteString
                == "https://proxy.example.com/v1beta/models/gemini-2.5-pro:streamGenerateContent?alt=sse"
            && LLMProtocolHelpers.resolveGeminiModelsURL(endpoint: "https://proxy.example.com")?.absoluteString
                == "https://proxy.example.com/v1beta/models",
        "Gemini 裸域名中转站应自动补全 /v1beta 且不重复拼接已有版本段与 models/ 前缀"
    )
    check(
        LLMProtocolHelpers.modelRequiresDefaultTemperature("gpt-5-mini")
            && LLMProtocolHelpers.modelRequiresDefaultTemperature("openai/o4-mini")
            && LLMProtocolHelpers.modelRequiresDefaultTemperature("kimi-k2.5")
            && !LLMProtocolHelpers.modelRequiresDefaultTemperature("gpt-4o-mini")
            && !LLMProtocolHelpers.modelRequiresDefaultTemperature("deepseek-chat"),
        "固定温度推理模型应自动省略 temperature 参数，常规模型保持低温度精确翻译"
    )
    check(
        LLMProtocolHelpers.stripThinkingTags("先分析句子结构\n</think>\n截图翻译已就绪。") == "截图翻译已就绪。"
            && LLMProtocolHelpers.stripThinkingTags("<thought>plan</thought>你好") == "你好"
            && LLMProtocolHelpers.extractErrorMessage(from: Data("{\"error\":{\"message\":\"quota exceeded\"}}".utf8)) == "quota exceeded",
        "应兼容省略起始标签的孤立 </think>、<thought> 及 JSON 包装错误信息提取"
    )
    // OpenAI Responses API (/v1/responses) 端点补全、SSE 增量与非流式推理块跳过回归单测
    check(
        LLMProtocolHelpers.resolveOpenAIResponsesURL("https://proxy.example.com")?.absoluteString == "https://proxy.example.com/v1/responses"
            && LLMProtocolHelpers.resolveOpenAIResponsesURL("https://proxy.example.com/v1/chat/completions")?.absoluteString == "https://proxy.example.com/v1/responses"
            && LLMProtocolHelpers.resolveOpenAIModelsURL("https://proxy.example.com/v1/responses")?.absoluteString == "https://proxy.example.com/v1/models",
        "OpenAI Responses 协议应智能补全 /v1/responses、互转 /chat/completions 并反推 /v1/models"
    )
    let respPayload = Data("""
    {"output":[{"type":"reasoning","summary":[{"text":"think"}]},{"type":"message","role":"assistant","content":[{"type":"output_text","text":"截图翻译完成"}]}]}
    """.utf8)
    check(
        LLMProtocolHelpers.extractOpenAIResponsesText(from: respPayload) == "截图翻译完成"
            && LLMProtocolHelpers.parseOpenAIResponsesSSEChunk("{\"type\":\"response.output_text.delta\",\"delta\":\"你好\"}") == "你好"
            && LLMProtocolHelpers.parseOpenAIResponsesSSEChunk("{\"type\":\"response.reasoning_summary_text.delta\",\"delta\":\"plan\"}") == nil,
        "OpenAI Responses 非流式与 SSE 应跳过 reasoning 项并准确提取 output_text"
    )
    let unpacked = LLMProtocolHelpers.unpackNumberedLines("⟦2⟧ 第二行\n⟦1⟧ 第一行", original: ["Line 1", "Line 2"])
    check(unpacked == ["第一行", "第二行"], "批量多行译文解包应按 ⟦N⟧ 编号严格还原顺序")

    check(
        TextPinCardRenderer.looksLikeCode("{\"status\": 200, \"ok\": true}")
            && !TextPinCardRenderer.looksLikeCode("这是一段普通的中文备忘便签"),
        "文本便签渲染器应准确区分代码片段与普通文本"
    )
    let noteImg = TextPinCardRenderer.render(text: "Hello MSnip\n第二行便签内容", scale: 2.0)
    check(noteImg != nil && (noteImg?.width ?? 0) >= 480 && (noteImg?.height ?? 0) >= 120, "剪贴板纯文本应生成清晰 Retina 便签贴图")

    // 9) 手动源语种解析、语种互换、文本预处理管线（合并断行 / 代码拆词 / 隐私过滤 / 历史环）与配置向后兼容
    let explicitJa = TranslationTargetLang.resolve(source: .ja, target: .autoZhEn, sampleText: "漢字")
    check(explicitJa.sourceApple == "ja" && explicitJa.concreteTarget == .zhHans, "手动指定日语源语种时纯汉字也应按日语译为简体中文")
    let explicitZh = TranslationTargetLang.resolve(source: .zhHans, target: .autoZhEn, sampleText: "API")
    check(explicitZh.sourceApple == "zh-Hans" && explicitZh.concreteTarget == .en, "手动指定中文源语种在自动互译下应译为英文")
    check(TranslationSourceLang.zhHans.deeplSourceCode == "ZH" && TranslationSourceLang.auto.deeplSourceCode == nil && TranslationSourceLang.ja.baiduCode == "jp",
          "源语种应正确映射到 DeepL / 百度等云服务源语种码")

    let swappedAuto = TranslationLanguageSwap.swap(source: .auto, target: .autoZhEn, sampleText: "Hello world")
    check(swappedAuto?.source == .zhHans && swappedAuto?.target == .en, "英文原文自动互译时一键互换应切为 中文 → 英文")
    let swappedExplicit = TranslationLanguageSwap.swap(source: .ja, target: .en, sampleText: "")
    check(swappedExplicit?.source == .en && swappedExplicit?.target == .ja, "显式语种互换应精确对调")
    check(TranslationLanguageSwap.swap(source: .auto, target: .custom("粤语口语"), sampleText: "hello") == nil, "自定义风格目标不支持直接互换")

    let unwrapped = TextTranslationPipeline.mergeLineBreaks("This is a broken\nline from a PDF.\n\nSecond para-\ngraph here.")
    check(unwrapped == "This is a broken line from a PDF.\n\nSecond paragraph here.", "合并断行应拼接硬换行与连字符断词，同时保留空行分段")
    check(TextTranslationPipeline.splitCodeIdentifiers("fetchUserProfile_v2\nHTTPRequest-handler") == "fetch User Profile v2\nHTTP Request handler",
          "代码拆词应逐行拆分驼峰、连续大写、下划线与连字符并保留换行")
    check(TextTranslationPipeline.isSensitiveBundleID("com.1password.1password")
          && TextTranslationPipeline.isSensitiveBundleID("com.apple.Passwords")
          && !TextTranslationPipeline.isSensitiveBundleID("com.apple.Safari"),
          "隐私应用名单应识别密码管理器并放行普通浏览器")

    var histRing = TextTranslationHistoryRing(maxCount: 2)
    histRing.record(TextTranslationHistoryItem(sourceText: "one", translatedText: "一", sourceLang: .en, targetLang: .zhHans, providerName: "Apple"))
    histRing.record(TextTranslationHistoryItem(sourceText: "two", translatedText: "二", sourceLang: .en, targetLang: .zhHans, providerName: "Apple"))
    histRing.record(TextTranslationHistoryItem(sourceText: "one", translatedText: "一", sourceLang: .en, targetLang: .zhHans, providerName: "Apple"))
    check(histRing.items.count == 2 && histRing.items[0].sourceText == "one", "翻译历史环应去重上浮并严守上限")
    histRing.record(TextTranslationHistoryItem(sourceText: "three", translatedText: "三", sourceLang: .en, targetLang: .zhHans, providerName: "Apple"))
    check(histRing.items.count == 2 && histRing.items[0].sourceText == "three" && histRing.items[1].sourceText == "one", "翻译历史环超出容量时应淘汰最早条目")

    // 旧版配置文件不含 sourceLang / autoMergeLineBreaks 时宽松解码不丢配置
    let legacyJSON = Data("{\"targetLang\":\"ja\",\"autoCopyTranslation\":false,\"preferKeychainStorage\":false,\"profiles\":[]}".utf8)
    if let decodedLegacy = try? JSONDecoder().decode(TranslationSettingsConfig.self, from: legacyJSON) {
        check(!decodedLegacy.autoMergeLineBreaks && decodedLegacy.targetLang == .ja,
              "旧版翻译配置缺少 sourceLang / autoMergeLineBreaks 字段时应平稳回落默认值")
    } else {
        check(false, "旧版翻译配置 JSON 应可向后兼容解码")
    }
    // 源语种只在翻译窗口里生效：旧配置里留下的全局 sourceLang 不再读取，也不会写回
    let pollutedJSON = Data("{\"sourceLang\":\"ja\",\"targetLang\":\"ja\",\"profiles\":[]}".utf8)
    if let polluted = try? JSONDecoder().decode(TranslationSettingsConfig.self, from: pollutedJSON),
       let reencoded = try? JSONEncoder().encode(polluted), let text = String(data: reencoded, encoding: .utf8) {
        check(!text.contains("sourceLang") && polluted.targetLang == .ja, "全局配置不再保存源语种，截图翻译固定自动检测")
    } else {
        check(false, "含旧 sourceLang 字段的配置应可解码")
    }
    let newFieldsCfg = TranslationSettingsConfig(targetLang: .en, autoMergeLineBreaks: true)
    newFieldsCfg.save(to: tmpURL)
    let reloadedNewFields = TranslationSettingsConfig.load(from: tmpURL)
    check(reloadedNewFields.targetLang == .en && reloadedNewFields.autoMergeLineBreaks, "合并断行配置应完整往返持久化")

    // 拉取到的模型列表随配置保存：接口地址不变时可直接下拉选择，改了接口地址就不再给出旧列表；旧配置缺字段时为空
    var cachedProf = TranslationProviderProfile(name: "DeepSeek", kind: .openAICompatible, endpoint: "https://api.deepseek.com ")
    cachedProf.rememberFetchedModels(["deepseek-chat", "deepseek-reasoner"])
    check(cachedProf.cachedModelChoices == ["deepseek-chat", "deepseek-reasoner"], "拉取后可直接下拉选择缓存的模型")
    if let data = try? JSONEncoder().encode(cachedProf), let back = try? JSONDecoder().decode(TranslationProviderProfile.self, from: data) {
        check(back.cachedModelChoices == cachedProf.cachedModelChoices, "模型列表缓存应随配置持久化")
    } else { check(false, "带模型缓存的服务配置应可编解码") }
    cachedProf.endpoint = "https://api.openai.com"
    check(cachedProf.cachedModelChoices.isEmpty, "接口地址改了就不再给出旧的模型列表")
    let legacyProf = try? JSONDecoder().decode(TranslationProviderProfile.self, from: Data("{\"kind\":\"openai_compatible\",\"name\":\"X\"}".utf8))
    check(legacyProf?.fetchedModels.isEmpty == true && legacyProf?.cachedModelChoices.isEmpty == true, "旧配置缺模型缓存字段时为空")

    // 10) 第二期核心单测：任务模式提示词、系统词典查词判定与解析、按内容弹性高度规划、多引擎并行配置持久化
    check(!TranslationTaskMode.translate.requiresLLM && TranslationTaskMode.polish.requiresLLM
          && TranslationTaskMode.grammar.requiresLLM && TranslationTaskMode.explain.requiresLLM,
          "润色 / 纠错 / 解释模式应标记为需要大模型服务，翻译模式支持全部引擎")
    let polishPrompt = TranslationTaskMode.polish.llmPrompts(text: "We need fix bug fast.", source: .en, target: .en, customSystemPrompt: "")
    check(polishPrompt.system.contains("editor") && polishPrompt.user.contains("Polish"), "润色模式应生成独立的编辑润色提示词")
    let explainPrompt = TranslationTaskMode.explain.llmPrompts(text: "idempotent", source: .auto, target: .zhHans, customSystemPrompt: "")
    check(explainPrompt.user.contains("Explain") && explainPrompt.user.contains("Simplified Chinese"), "解释模式应指定目标语种并清晰要求解释")

    check(TextTranslationPipeline.isLikelyDictionaryQuery("serendipity")
          && TextTranslationPipeline.isLikelyDictionaryQuery("machine learning")
          && !TextTranslationPipeline.isLikelyDictionaryQuery("https://example.com")
          && !TextTranslationPipeline.isLikelyDictionaryQuery("a\nb")
          && !TextTranslationPipeline.isLikelyDictionaryQuery("let x = foo(1);"),
          "系统词典查词判定应仅匹配 1–3 词自然短语并排除 URL、多行和代码语句")

    let parsedPipe = TextTranslationPipeline.parseSystemDictionaryEntry("serendipity | ˌserənˈdipədē | noun happy chance.", fallbackQuery: "serendipity")
    check(parsedPipe?.headword == "serendipity" && parsedPipe?.phonetic == "/ˌserənˈdipədē/" && parsedPipe?.definition == "noun happy chance.",
          "应准确提取 Apple 词典竖线分隔的词头、音标与释义")
    let parsedSlash = TextTranslationPipeline.parseSystemDictionaryEntry("apple /ˈæpl/ n. 苹果", fallbackQuery: "apple")
    check(parsedSlash?.headword == "apple" && parsedSlash?.phonetic == "/ˈæpl/" && parsedSlash?.definition == "n. 苹果",
          "应准确提取斜杠格式的音标与释义")

    let compactPlan = TextTranslateAutoHeightPlan.compute(
        chromeHeight: 96, sourceContentHeight: 24, dictionaryContentHeight: nil, resultContentHeights: [28]
    )
    let dictPlan = TextTranslateAutoHeightPlan.compute(
        chromeHeight: 96, sourceContentHeight: 24, dictionaryContentHeight: 54, resultContentHeights: [28]
    )
    let paraPlan = TextTranslateAutoHeightPlan.compute(
        chromeHeight: 96, sourceContentHeight: 130, dictionaryContentHeight: nil, resultContentHeights: [190]
    )
    let parallelPlan = TextTranslateAutoHeightPlan.compute(
        chromeHeight: 96, sourceContentHeight: 60, dictionaryContentHeight: nil, resultContentHeights: [90, 110]
    )
    check(compactPlan.windowHeight >= 240 && compactPlan.windowHeight < 270 && compactPlan.sourceCardHeight == 72,
          "短词无词典时原文与译文卡都只占一行高，窗口收到约 255pt")
    check(dictPlan.windowHeight > compactPlan.windowHeight && dictPlan.dictionaryCardHeight >= 66, "命中系统词典时窗口应自动顺滑增高并留足词典卡片高度")
    let shortParallel = TextTranslateAutoHeightPlan.compute(
        chromeHeight: 96, sourceContentHeight: 24, dictionaryContentHeight: 54, resultContentHeights: [24, 24, 24]
    )
    check(shortParallel.perResultCardHeights.allSatisfy { $0 <= 70 }
          && shortParallel.resultsAreaHeight >= shortParallel.perResultCardHeights.reduce(0, +) + 14,
          "三引擎都只有几个字时每张卡只占一行高，三张卡与词典一屏放下，不用滚动")
    check(paraPlan.windowHeight > compactPlan.windowHeight && paraPlan.windowHeight <= 580, "长段落应自动撑开窗口高度且不超过上限")
    check(parallelPlan.perResultCardHeights.count == 2 && parallelPlan.windowHeight > compactPlan.windowHeight, "多引擎并行时应为每张卡片分配清晰高度并撑开结果区")

    let pA = TranslationProviderProfile.makePreset(.appleNative)
    let pB = TranslationProviderProfile.makePreset(.openAICompatible, llmPreset: .deepseek)
    let pC = TranslationProviderProfile.makePreset(.tencent)
    let pD = TranslationProviderProfile.makePreset(.youdao)
    let parallelCfg = TranslationSettingsConfig(compareProfileIDs: [pA.id, pB.id, pA.id], profiles: [pA, pB])
    parallelCfg.save(to: tmpURL)
    let reloadedPar = TranslationSettingsConfig.load(from: tmpURL)
    check(reloadedPar.resolvedCompareProfiles.map(\.id) == [pA.id, pB.id], "多引擎并行配置应自动去重并完整往返持久化")

    // 多引擎对照勾选状态机：单引擎默认回显已选 1/3、不可取消至 0、2→3 递增、满 3 拦截、退回 1 自动清空 compareIDs
    let avail = [pA.id, pB.id, pC.id, pD.id]
    check(
        CompareEngineSelection.effectiveSelected(compareIDs: [], activeSingleID: pB.id, availableIDs: avail) == [pB.id],
        "单引擎态打开对照清单时应默认勾选当前生效引擎（1/3）"
    )
    let stayOne = CompareEngineSelection.toggle(profileID: pB.id, compareIDs: [], activeSingleID: pB.id, availableIDs: avail)
    check(stayOne.activeSingleID == pB.id && stayOne.compareIDs.isEmpty, "仅剩 1 个已选引擎时点击自身不得取消到 0 个")
    let enterTwo = CompareEngineSelection.toggle(profileID: pA.id, compareIDs: [], activeSingleID: pB.id, availableIDs: avail)
    check(enterTwo.compareIDs == [pB.id, pA.id], "单引擎态再勾选第 2 个引擎应进入 2 引擎并行对照")
    let enterThree = CompareEngineSelection.toggle(profileID: pC.id, compareIDs: enterTwo.compareIDs, activeSingleID: enterTwo.activeSingleID, availableIDs: avail)
    check(enterThree.compareIDs == [pB.id, pA.id, pC.id], "继续勾选第 3 个引擎应进入 3 引擎并行对照")
    let cappedFourth = CompareEngineSelection.toggle(profileID: pD.id, compareIDs: enterThree.compareIDs, activeSingleID: enterThree.activeSingleID, availableIDs: avail)
    check(cappedFourth.compareIDs == [pB.id, pA.id, pC.id], "已满 3 个时再点第 4 个不得静默顶掉已有选择")
    let backToSingle = CompareEngineSelection.toggle(profileID: pB.id, compareIDs: enterTwo.compareIDs, activeSingleID: enterTwo.activeSingleID, availableIDs: avail)
    check(backToSingle.activeSingleID == pA.id && backToSingle.compareIDs.isEmpty, "从 2 引擎取消勾选剩余 1 个时应自动归一为单引擎态并切换主引擎")
}
