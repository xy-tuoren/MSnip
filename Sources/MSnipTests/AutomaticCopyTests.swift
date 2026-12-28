import Foundation
import MSnipCore

func testSelectionRetries() {
    typealias Read = SelectionReading
    let word = Read.text("麦截")
    check(SelectionBubbleInspection.delaysMS == [40, 120, 245], "三次只读检查都从松手时算起")
    func steps(_ reads: [Read], terminal: Bool, before: Read = .empty, clicks: Int = 1,
               menu: Bool = false) -> [SelectionBubbleStep] {
        var inspection = SelectionBubbleInspection(before: before, clickCount: clicks, canReadTerminalCopy: terminal)
        var result = [SelectionBubbleStep]()
        for (delay, read) in zip(SelectionBubbleInspection.delaysMS, reads) {
            let step = inspection.step(read, differentElement: false, final: delay == SelectionBubbleInspection.delaysMS.last,
                                       menuCopyAllowed: menu)
            result.append(step)
            if step != .retry { break }
        }
        return result
    }
    for missing in [Read.empty, .unavailable] {
        for clicks in 1...3 {
            let reads = [missing, .unavailable, missing]
            check(steps(reads, terminal: false, clicks: clicks) == [.retry, .retry, .stop],
                  "未开启增强划词的应用，拖选、双击或三击都不能替用户复制")
            check(steps(reads, terminal: true, clicks: clicks) == [.retry, .retry, .readTerminalCopy],
                  "终端无原生选区时只可接收本次自动复制")
        }
        check(steps([missing, word], terminal: true) == [.retry, .show]
              && steps([missing, .empty, word], terminal: false) == [.retry, .retry, .show]
              && steps([missing, .unavailable, word], terminal: true) == [.retry, .retry, .show],
              "第三次检查仍应接收迟到的选区，终端也优先使用原生选区")
        check(steps([missing, .blocked, word], terminal: true) == [.retry, .stop]
              && steps([word, missing, missing], terminal: true, before: word) == [.retry, .retry, .stop],
              "受保护或旧选区消失不能认领自动复制")
    }
    let missing = [Read.unavailable, .unavailable, .unavailable]
    for clicks in 1...3 {
        check(steps(missing, terminal: false, clicks: clicks, menu: true) == [.retry, .retry, .copyFromMenu],
              "明确允许的应用也要等最后一次确认后才可尝试菜单")
        check(steps([.unavailable, .unavailable, word], terminal: false, clicks: clicks, menu: true)
                == [.retry, .retry, .show], "晚到的原生选区优先，不点菜单")
        check(steps(missing, terminal: false, before: word, clicks: clicks, menu: true).last == .stop,
              "旧选区消失不复制")
    }
    for i in missing.indices {
        var reads = missing
        reads[i] = .empty
        check(steps(reads, terminal: false, menu: true).last == .stop, "明确空选区不能触发拷贝")
        reads[i] = .blocked
        check(steps(reads, terminal: false, menu: true).last == .stop, "保护优先于用户开启的增强划词")
    }
    check(steps(missing, terminal: false, before: .blocked, menu: true) == [.stop]
          && steps([word, .unavailable, .unavailable], terminal: false, before: word, menu: true).last == .stop,
          "按下时已受保护或读到的旧选区随后消失都不能复制")
}

func testAutomaticCopyPolicy() {
    /// 9 秒按下、10 秒松手的一次操作，`drag` 为空表示没有拖动。
    func after(drag: TimeInterval? = 9.9, clicks: Int = 1, _ more: (inout AutomaticCopyPolicy) -> Void = { _ in }) -> AutomaticCopyPolicy {
        var policy = AutomaticCopyPolicy()
        policy.mouseDown(clickCount: clicks)
        if let drag { policy.mouseDragged(at: drag) }
        policy.mouseUp(at: 10)
        more(&policy)
        return policy
    }
    for delay in [0, 0.008, 0.249, 0.25, 0.4, 0.8, 0.99] {
        check(after().isAutomaticCopy(at: 10 + delay), "拖拽松手 \(delay) 秒后，划词工具发来的 ⌘C 应丢弃")
    }
    check(!after().isAutomaticCopy(at: 11) && !after().isAutomaticCopy(at: 60), "松手 1 秒后恢复接受其他应用发来的复制")
    check(!AutomaticCopyPolicy().isAutomaticCopy(at: 5), "没有操作过鼠标时不拦截")
    check(!after(drag: nil).isAutomaticCopy(at: 10.3), "普通单击不会触发划词")
    check(after(drag: nil, clicks: 2).isAutomaticCopy(at: 10.3), "快速点两下也会触发划词")
    check(after { $0.mouseDown(clickCount: 1); $0.mouseUp(at: 10.25) }.isAutomaticCopy(at: 10.35), "拖完马上点工具栏，迟到的 ⌘C 仍应丢弃")
    check(!after { $0.mouseDown(clickCount: 1); $0.mouseUp(at: 10.9) }.isAutomaticCopy(at: 11.1), "之后的单击不能延长上一次拖拽的保护时间")
    check(after { $0.mouseDown(clickCount: 1); $0.mouseDragged(at: 12) }.isAutomaticCopy(at: 12.01), "拖拽途中也应丢弃")

    func command(_ time: TimeInterval, keyboard: Bool = false) -> (inout AutomaticCopyPolicy) -> Void {
        { $0.modifiersChanged(command: true, isKeyboardCommandKey: keyboard, at: time) }
    }
    check(!after(command(10.4)).isAutomaticCopy(at: 10.5), "远程控制或改键工具里有人按住 ⌘ 再按 C，应立即生效")
    check(!after { command(10.4)(&$0); command(10.49)(&$0) }.isAutomaticCopy(at: 10.5), "按住 ⌘ 时再按其他修饰键，仍从 ⌘ 按下时算起")
    check(after(command(10.495)).isAutomaticCopy(at: 10.5), "工具连同 ⌘ 一起合成时仍应丢弃")
    check(after(command(9.2)).isAutomaticCopy(at: 10.5), "松手前遗留的 ⌘ 状态不能证明是用户在复制")
    check(after { command(10.4)(&$0); $0.modifiersChanged(command: false, isKeyboardCommandKey: false, at: 10.45) }
        .isAutomaticCopy(at: 10.5), "⌘ 已松开后应恢复拦截")
    check(!after(command(9.2, keyboard: true)).isAutomaticCopy(at: 10.01), "键盘上的 ⌘ 正按着时，改键工具转发的 C 应立即生效")
    check(after { command(9.2, keyboard: true)(&$0); $0.releaseKeyboardCommand() }.isAutomaticCopy(at: 10.01), "键盘上的 ⌘ 松开后应恢复拦截")
}
