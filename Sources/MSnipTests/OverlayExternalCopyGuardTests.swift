import Foundation
import MSnipCore

func testOverlayExternalCopyGuard() {
    let selfPID: Int64 = 1000
    let externalPID: Int64 = 2000

    // 1) 未发生左键交互时，外部宏 ⌘C 正常放行
    do {
        let g = OverlayExternalCopyGuard(initialPhysicalCommandDown: false)
        check(!g.shouldBlockExternalCopy(sourcePID: externalPID, selfPID: selfPID, now: 10.0),
              "未发生左键交互时不应拦截外部宏 ⌘C")
    }

    // 2) 左键按下期间及松手 0.75s 窗口内（含纯单击无拖拽）均拦截外部 ⌘C，到达 0.75s 恢复放行
    do {
        var g = OverlayExternalCopyGuard(initialPhysicalCommandDown: false)
        g.noteLeftMouseDown(sourcePID: 0, commandFlagPresent: false)
        check(g.shouldBlockExternalCopy(sourcePID: externalPID, selfPID: selfPID, now: 10.0),
              "左键按下期间应拦截外部 ⌘C")
        g.noteLeftMouseUp(at: 10.1, sourcePID: 0, commandFlagPresent: false)
        check(g.shouldBlockExternalCopy(sourcePID: externalPID, selfPID: selfPID, now: 10.108),
              "纯单击松手 8ms 后的外部 ⌘C 应被拦截")
        check(g.shouldBlockExternalCopy(sourcePID: externalPID, selfPID: selfPID, now: 10.35),
              "超过旧 0.25s 仍在 0.75s 窗口内的外部 ⌘C 应被拦截")
        check(g.shouldBlockExternalCopy(sourcePID: externalPID, selfPID: selfPID, now: 10.849),
              "0.749s 时外部 ⌘C 仍应被拦截")
        check(!g.shouldBlockExternalCopy(sourcePID: externalPID, selfPID: selfPID, now: 10.85),
              "到达 0.75s 时外部宏 ⌘C 应恢复放行")
        check(!g.shouldBlockExternalCopy(sourcePID: 0, selfPID: selfPID, now: 10.105),
              "真实物理键盘（pid == 0）应 0 延迟直通")
        check(!g.shouldBlockExternalCopy(sourcePID: selfPID, selfPID: selfPID, now: 10.105),
              "本进程（pid == selfPID）应直接放行")
    }

    // 3) 仅真实硬件（pid == 0）的 flagsChanged 可更新 physicalCommandDown，外部进程合成的 flagsChanged 绝不生效
    do {
        var g = OverlayExternalCopyGuard(initialPhysicalCommandDown: false)
        g.noteLeftMouseDown(sourcePID: 0, commandFlagPresent: false)
        g.noteLeftMouseDragged(sourcePID: 0, commandFlagPresent: false)
        g.noteLeftMouseUp(at: 20.0, sourcePID: 0, commandFlagPresent: false)

        g.noteFlagsChanged(sourcePID: externalPID, commandFlagPresent: true)
        check(!g.physicalCommandDown && g.shouldBlockExternalCopy(sourcePID: externalPID, selfPID: selfPID, now: 20.05),
              "外部进程合成的 flagsChanged 不能将 physicalCommandDown 置为 true")

        g.noteFlagsChanged(sourcePID: 0, commandFlagPresent: true)
        check(g.physicalCommandDown && !g.shouldBlockExternalCopy(sourcePID: externalPID, selfPID: selfPID, now: 20.06),
              "物理按住 ⌘ 时，改键器转发的外部 ⌘C 应立即放行")

        g.noteFlagsChanged(sourcePID: externalPID, commandFlagPresent: false)
        check(g.physicalCommandDown, "外部进程合成的 flagsChanged 不应清掉真实物理 ⌘ 状态")

        g.noteFlagsChanged(sourcePID: 0, commandFlagPresent: false)
        check(!g.physicalCommandDown && g.shouldBlockExternalCopy(sourcePID: externalPID, selfPID: selfPID, now: 20.07),
              "松开物理 ⌘ 后应恢复拦截外部 ⌘C")
    }

    // 4) 含 ⌘ 快捷键启动截屏初始化为 true：松开 ⌘ 未收到 flagsChanged 时由硬件左键事件单向对账清零；全程按住 ⌘ 时保持 true
    do {
        var releasedBeforeWindow = OverlayExternalCopyGuard(initialPhysicalCommandDown: true)
        releasedBeforeWindow.noteLeftMouseDown(sourcePID: 0, commandFlagPresent: false)
        releasedBeforeWindow.noteLeftMouseUp(at: 30.0, sourcePID: 0, commandFlagPresent: false)
        check(!releasedBeforeWindow.physicalCommandDown
              && releasedBeforeWindow.shouldBlockExternalCopy(sourcePID: externalPID, selfPID: selfPID, now: 30.05),
              "初始化为 true 后错过松手 flagsChanged，硬件左键不含 ⌘ 时应对账清零并拦截外部 ⌘C")

        var heldDuringClick = OverlayExternalCopyGuard(initialPhysicalCommandDown: true)
        heldDuringClick.noteLeftMouseDown(sourcePID: 0, commandFlagPresent: true)
        heldDuringClick.noteLeftMouseUp(at: 31.0, sourcePID: 0, commandFlagPresent: true)
        check(heldDuringClick.physicalCommandDown
              && !heldDuringClick.shouldBlockExternalCopy(sourcePID: externalPID, selfPID: selfPID, now: 31.05),
              "全程物理按住 ⌘ 点击时应保留 physicalCommandDown 并放行改键器 ⌘C")

        // 外部合成鼠标事件不含 ⌘ 时不应误清用户真实按住的物理 ⌘
        heldDuringClick.noteLeftMouseDown(sourcePID: externalPID, commandFlagPresent: false)
        heldDuringClick.noteLeftMouseUp(at: 31.1, sourcePID: externalPID, commandFlagPresent: false)
        check(heldDuringClick.physicalCommandDown, "外部进程合成鼠标事件不应误清真实物理 ⌘ 状态")

        heldDuringClick.resetLeftMouseTracking()
        check(!heldDuringClick.isLeftMouseDown && heldDuringClick.lastLeftMouseUpAt == nil,
              "resetLeftMouseTracking 应清空左键状态")
    }
}
