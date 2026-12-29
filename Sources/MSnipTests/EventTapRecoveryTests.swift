import Foundation
import MSnipCore

func testEventTapRecoveryAndExecutableIdentity() {
    // 1) 权限失效时（例如外部热覆盖导致 TCC PostEvent 拒绝）首次超时必须立刻熔断降级，绝不重开
    var revoked = EventTapRecoveryPolicy(windowSeconds: 15.0, maxTimeoutsInWindow: 2)
    check(
        revoked.decide(isUserInputDisable: false, hasPermission: false, now: 100.0) == .disableAndFallback,
        "丧失权限后首次 tapDisabledByTimeout 必须立即熔断降级"
    )
    check(
        revoked.decide(isUserInputDisable: true, hasPermission: false, now: 101.0) == .disableAndFallback,
        "丧失权限后 tapDisabledByUserInput 也必须立即熔断降级"
    )

    // 2) 权限正常时：偶发单次超时（如系统休眠唤醒）允许自愈，但 15 秒内连续两次超时必须熔断
    var policy = EventTapRecoveryPolicy(windowSeconds: 15.0, maxTimeoutsInWindow: 2)
    check(
        policy.decide(isUserInputDisable: false, hasPermission: true, now: 100.0) == .reenable,
        "权限正常时的首次偶发超时应允许自愈重开"
    )
    check(
        policy.decide(isUserInputDisable: false, hasPermission: true, now: 105.0) == .disableAndFallback,
        "5 秒后再次超时应触发窗口内连续超时熔断，防止全局输入死锁循环"
    )

    // 3) 两次偶发超时超过时间窗口应各自允许恢复，reset 后历史计数清零
    var spaced = EventTapRecoveryPolicy(windowSeconds: 15.0, maxTimeoutsInWindow: 2)
    check(spaced.decide(isUserInputDisable: false, hasPermission: true, now: 10.0) == .reenable, "第 1 次孤立超时应恢复")
    check(spaced.decide(isUserInputDisable: false, hasPermission: true, now: 30.0) == .reenable, "超过 15 秒窗口的孤立超时应恢复")
    spaced.reset()
    check(spaced.decide(isUserInputDisable: false, hasPermission: true, now: 31.0) == .reenable, "reset 后应清空之前的超时记录")
    check(spaced.decide(isUserInputDisable: false, hasPermission: true, now: 20.0) == .reenable, "时钟回退时应安全清理旧记录不误熔断")

    // 4) 仅监听双击修饰键（如 ⌘⌘）时无需主动拦截，应使用只读 .listenOnly
    check(
        !EventTapRecoveryPolicy.hotKeyTapRequiresActiveInterception(hasPrioritySingles: false, hasDoubleCombos: false),
        "仅双击修饰键不消费按键，不应启用阻塞式 .defaultTap"
    )
    check(
        EventTapRecoveryPolicy.hotKeyTapRequiresActiveInterception(hasPrioritySingles: true, hasDoubleCombos: false),
        "强制优先接管单次热键需要消费按键，应启用 .defaultTap"
    )
    check(
        EventTapRecoveryPolicy.hotKeyTapRequiresActiveInterception(hasPrioritySingles: false, hasDoubleCombos: true),
        "双击组合键需要消费第二击，应启用 .defaultTap"
    )

    // 5) 磁盘可执行文件 inode 替换检测（模拟 brew upgrade / 原子替换覆盖）
    let fm = FileManager.default
    let tmpDir = fm.temporaryDirectory.appendingPathComponent("msnip-exec-id-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: tmpDir) }
    try? fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    let binA = tmpDir.appendingPathComponent("MSnip")
    let binB = tmpDir.appendingPathComponent("MSnip.new")
    try? Data("v1".utf8).write(to: binA)
    let idA = ExecutableFileIdentity.current(atPath: binA.path)
    check(idA != nil, "已存在的文件应成功读取 device/inode")
    check(idA?.hasChanged(atPath: binA.path) == false, "未替换时文件标识应保持不变")

    try? Data("v2".utf8).write(to: binB)
    _ = try? fm.replaceItemAt(binA, withItemAt: binB)
    check(idA?.hasChanged(atPath: binA.path) == true, "原子替换覆盖后应检测到磁盘 inode 变更")

    try? fm.removeItem(at: binA)
    check(idA?.hasChanged(atPath: binA.path) == true, "原路径文件被移除后应判定为已变更")
}
