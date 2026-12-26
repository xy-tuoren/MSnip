import Foundation
import MSnipCore

/// 长截图 `⌘C` 事件源防误触与录屏倒计时配置单元测试
func testLongShotCopyAndCountdown() {
    let selfPID: Int64 = 4242

    // 1) 长截图 ⌘C：仅接受物理键盘 (0) 与本进程事件 (selfPID)，拒绝外部进程注入的合成 ⌘C
    check(ScrollInputActivity.shouldAcceptCopyShortcut(sourcePID: 0, selfPID: selfPID),
          "物理键盘 / DriverKit HID (sourcePID == 0) 应触发长截图 ⌘C 完成复制")
    check(ScrollInputActivity.shouldAcceptCopyShortcut(sourcePID: selfPID, selfPID: selfPID),
          "本进程测试事件 (sourcePID == selfPID) 应触发长截图 ⌘C 完成复制")
    check(!ScrollInputActivity.shouldAcceptCopyShortcut(sourcePID: selfPID + 1, selfPID: selfPID),
          "外部进程 (sourcePID > 0 且 != selfPID) 合成 ⌘C 必须忽略")
    check(!ScrollInputActivity.shouldAcceptCopyShortcut(sourcePID: 1, selfPID: selfPID),
          "其他进程 PID 合成 ⌘C 必须忽略")
    check(!ScrollInputActivity.shouldAcceptCopyShortcut(sourcePID: -1, selfPID: selfPID),
          "非法负 PID 不应触发长截图 ⌘C")

    // 2) RecordingOptions 默认倒计时为 3 秒，保证向后兼容
    let defaults = RecordingOptions()
    check(defaults.countdownSeconds == 3, "RecordingOptions 默认倒计时必须保持 3 秒")
    check(RecordingOptions.supportedCountdownSeconds == [0, 3, 5], "支持档位应为 [0, 3, 5]")

    // 3) 旧 JSON 缺字段及异常类型字段解码均安全回退为 3 秒，且不丢失其余偏好
    let legacyJSON = #"{"gifFPS":15,"gifMaxLongSide":1280,"mp4FPS":60,"showsCursor":false,"captureSystemAudio":true}"#
    let legacyDecoded = try? JSONDecoder().decode(RecordingOptions.self, from: Data(legacyJSON.utf8))
    check(legacyDecoded != nil && legacyDecoded!.countdownSeconds == 3
          && legacyDecoded!.gifFPS == 15 && !legacyDecoded!.showsCursor && legacyDecoded!.captureSystemAudio,
          "旧配置缺少 countdownSeconds 字段时应回退 3 秒并保留其他偏好")

    for badValue in [#""zero""#, "null", "true"] {
        let json = #"{"gifFPS":14,"showsCursor":false,"countdownSeconds":\#(badValue)}"#
        let decoded = try? JSONDecoder().decode(RecordingOptions.self, from: Data(json.utf8))
        check(decoded != nil && decoded!.countdownSeconds == 3 && decoded!.gifFPS == 14 && !decoded!.showsCursor,
              "countdownSeconds 字段类型异常 (\(badValue)) 时应回退 3 秒且不丢弃其余配置")
    }

    // 4) 0 / 3 / 5 编解码往返一致
    for sec in RecordingOptions.supportedCountdownSeconds {
        let opts = RecordingOptions(countdownSeconds: sec)
        check(opts.countdownSeconds == sec, "合法档位 \(sec) 应原样保留")
        let encoded = try? JSONEncoder().encode(opts)
        let decoded = encoded.flatMap { try? JSONDecoder().decode(RecordingOptions.self, from: $0) }
        check(decoded == opts && decoded?.countdownSeconds == sec, "倒计时 \(sec) 秒编解码往返应保持一致")
    }

    // 5) 非法数值归一化到最近合法档位
    let cases: [(Int, Int)] = [(-10, 0), (-1, 0), (0, 0), (1, 3), (2, 3), (3, 3), (4, 3), (5, 5), (8, 5), (99, 5)]
    for (raw, expected) in cases {
        check(RecordingOptions.normalizedCountdownSeconds(raw) == expected,
              "倒计时归一化(\(raw)) 期望 \(expected)")
        let json = #"{"countdownSeconds":\#(raw)}"#
        let decoded = try? JSONDecoder().decode(RecordingOptions.self, from: Data(json.utf8))
        check(decoded?.countdownSeconds == expected, "JSON 解码 countdownSeconds=\(raw) 应归一化为 \(expected)")
    }
}
