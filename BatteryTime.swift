import AppKit
import Foundation
import IOKit
import IOKit.ps

// MARK: - 数据模型

struct BatteryInfo {
    var level: Int = 0
    var voltageMV: Int = 0
    var amperageMA: Int64 = 0      // + 充电，- 放电
    var external = false
    var charging = false
    var cycles: Int = 0
    var temperatureC: Double = 0
    var rawCurrent: Int = 0
    var rawMax: Int = 0
    var design: Int = 0

    var watts: Double {
        abs(Double(amperageMA)) * Double(voltageMV) / 1_000_000.0
    }
}

struct SystemEstimate {
    var minutes: Int? = nil
    var charging = false
    var charged = false
    var onAC = false
}

// MARK: - 读取

func runCommand(_ path: String, _ args: [String]) -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = Pipe()
    do { try p.run() } catch { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(data: data, encoding: .utf8) ?? ""
}


func readBatteryInfo() -> BatteryInfo? {
    // 直接读 IOKit，避免每秒 fork 一次 ioreg
    let service = IOServiceGetMatchingService(kIOMainPortDefault,
                                              IOServiceMatching("AppleSmartBattery"))
    guard service != 0 else { return nil }
    defer { IOObjectRelease(service) }

    var propsRef: Unmanaged<CFMutableDictionary>?
    guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
          let props = propsRef?.takeRetainedValue() as? [String: Any] else { return nil }

    func num(_ key: String) -> Int64 { (props[key] as? NSNumber)?.int64Value ?? 0 }

    var b = BatteryInfo()
    b.level = Int(num("CurrentCapacity"))
    b.voltageMV = Int(num("Voltage"))
    b.amperageMA = Int64(bitPattern: (props["Amperage"] as? NSNumber)?.uint64Value ?? 0)
    b.external = (props["ExternalConnected"] as? Bool) ?? false
    b.charging = (props["IsCharging"] as? Bool) ?? false
    b.cycles = Int(num("CycleCount"))
    b.temperatureC = Double(num("Temperature")) / 100.0
    b.rawCurrent = Int(num("AppleRawCurrentCapacity"))
    b.rawMax = Int(num("AppleRawMaxCapacity"))
    b.design = Int(num("DesignCapacity"))
    return b
}

func readSystemEstimate() -> SystemEstimate {
    // 用公开的 IOPowerSources，避免 fork pmset
    var s = SystemEstimate()
    guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef],
          let first = list.first,
          let d = IOPSGetPowerSourceDescription(blob, first)?.takeUnretainedValue() as? [String: Any]
    else { return s }

    s.charging = (d[kIOPSIsChargingKey] as? Bool) ?? false
    s.charged = (d[kIOPSIsChargedKey] as? Bool) ?? false
    s.onAC = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue

    let toEmpty = d[kIOPSTimeToEmptyKey] as? Int ?? 0
    let toFull = d[kIOPSTimeToFullChargeKey] as? Int ?? 0
    if s.charging, toFull > 0 {
        s.minutes = toFull
    } else if !s.charging, toEmpty > 0 {
        s.minutes = toEmpty
    }
    return s
}

/// 系统还没算出剩余时间时的本地兜底：剩余 mAh ÷ 当前电流。
/// 注意：Apple Silicon 上 Amperage 的正负号不总是可靠（放电时也可能给正数），
/// 所以只看绝对值，方向用 IsCharging / ExternalConnected 判断。
func fallbackMinutes(_ info: BatteryInfo?) -> Int? {
    guard let b = info, !b.charging, b.rawCurrent > 0 else { return nil }
    let mA = abs(b.amperageMA)
    guard mA > 50 else { return nil }
    let minutes = Int(Double(b.rawCurrent) / Double(mA) * 60)
    guard minutes > 0, minutes < 72 * 60 else { return nil }
    return minutes
}

func formatMinutes(_ m: Int) -> String {
    let h = m / 60, mm = m % 60
    if h == 0 { return "\(mm)m" }
    return String(format: "%d:%02d", h, mm)
}

// MARK: - 电池形状图标

/// 在原点 (0,0)、尺寸 39×18 的坐标系内绘制电池图标（可被外部缩放）
func drawBatteryIcon(text: String, level: Double, charging: Bool) {
    let color = NSColor.labelColor
    let textColor = color

    let body = NSRect(x: 1.0, y: 2.0, width: 34.0, height: 14.0)
    let bodyPath = NSBezierPath(roundedRect: body, xRadius: 4.0, yRadius: 4.0)
    bodyPath.lineWidth = 1.3
    (charging ? NSColor.systemGreen : color).withAlphaComponent(0.95).setStroke()
    bodyPath.stroke()

    // 正极触点
    let nub = NSRect(x: body.maxX + 0.8, y: body.midY - 3.0, width: 2.6, height: 6.0)
    (charging ? NSColor.systemGreen : color).withAlphaComponent(0.95).setFill()
    NSBezierPath(roundedRect: nub, xRadius: 1.0, yRadius: 1.0).fill()

    // 电量填充：充电时绿色实心，直观区分
    let inset: CGFloat = 2.0
    let maxFill = body.width - inset * 2
    let fillW = max(0, min(maxFill, maxFill * CGFloat(level)))
    if fillW > 0.5 {
        let fr = NSRect(x: body.minX + inset, y: body.minY + inset,
                        width: fillW, height: body.height - inset * 2)
        if charging {
            NSColor.systemGreen.withAlphaComponent(0.85).setFill()
        } else {
            color.withAlphaComponent(0.25).setFill()
        }
        NSBezierPath(roundedRect: fr, xRadius: 2.0, yRadius: 2.0).fill()
    }

    // 图标内的文字
    let font = NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .semibold)
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
    let s = NSAttributedString(string: text, attributes: attrs)
    let ts = s.size()
    s.draw(at: NSPoint(x: body.midX - ts.width / 2, y: body.midY - ts.height / 2))
}

/// 用「菜单栏按钮自身的真实外观」绘制，而不是 `NSApp.effectiveAppearance`。
///
/// 菜单栏的明暗由壁纸和系统外观共同决定，可能和 App 自身外观不一致
/// （典型：深色模式下用亮壁纸，菜单栏是浅色，但 App 仍是 darkAqua）。
/// 用错来源就会把白色图标画在浅色菜单栏上、或黑色图标画在深色菜单栏上，
/// 表现为「不会跟随背景自动切换黑白」。
func batteryIcon(text: String, level: Double, charging: Bool, appearance: NSAppearance) -> NSImage {
    let image = NSImage(size: NSSize(width: 39, height: 18), flipped: false) { _ in
        appearance.performAsCurrentDrawingAppearance {
            drawBatteryIcon(text: text, level: level, charging: charging)
        }
        return true
    }
    image.isTemplate = false
    return image
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var timer: Timer?
    private var info: BatteryInfo?
    private var estimate = SystemEstimate()

    private let menu = NSMenu()
    private let levelItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let remainItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let powerItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let tempItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let cycleItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let autoItem = NSMenuItem(title: "开机自启", action: nil, keyEquivalent: "")
    private let positionMenu = NSMenu()
    private let positionItem = NSMenuItem(title: "菜单栏位置", action: nil, keyEquivalent: "")
    private let systemBatteryItem = NSMenuItem(title: "系统电池图标…", action: nil, keyEquivalent: "")
    private let lowPowerItem = NSMenuItem(title: "低电量模式", action: nil, keyEquivalent: "")
    private var powerSource: CFRunLoopSource?

    /// 菜单栏按钮的真实外观：图标颜色以它为准，而不是 App 自身外观。
    /// 菜单栏明暗由壁纸+系统外观共同决定，可能和 App 外观不一致。
    /// 由 1 秒定时器每轮重新读取（不依赖 KVO，避免设置 image 反过来触发观察造成死循环）。
    private var buttonAppearance: NSAppearance {
        statusItem?.button?.effectiveAppearance ?? NSApp.effectiveAppearance
    }

    private var launchAgentPath: String {
        (("~/Library/LaunchAgents/com.local.batterytime.plist") as NSString).expandingTildeInPath
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // 单实例：开机自启 + 手动打开同时发生时，只保留一个菜单栏图标
        let id = Bundle.main.bundleIdentifier ?? "com.local.batterytime"
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        if !others.isEmpty { exit(0) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // 记住用户 ⌘-拖动后的位置（系统存在 com.apple.controlcenter 的 Preferred Position 里）
        statusItem.autosaveName = "BatteryTime"
        statusItem.button?.imagePosition = .imageOnly

        buildMenu()
        statusItem.menu = menu

        update()
        refreshAutoItem()
        startTimer()

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(wakeUp),
            name: NSWorkspace.didWakeNotification, object: nil)

        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(themeChanged),
            name: NSNotification.Name("AppleInterfaceThemeChangedNotification"), object: nil)

        NotificationCenter.default.addObserver(
            self, selector: #selector(powerStateChanged),
            name: Notification.Name.NSProcessInfoPowerStateDidChange, object: nil)

        // 插拔电源/开始充电时立即刷新，不等下一轮定时器
        if let src = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let delegate = Unmanaged<AppDelegate>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { delegate.update() }
        }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue() {
            powerSource = src
            CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .defaultMode)
        }
    }

    private func startTimer() {
        timer?.invalidate()
        // 直接读 IOKit 很便宜，固定 1 秒刷新
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.update()
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    private func buildMenu() {
        menu.autoenablesItems = false
        for item in [levelItem, remainItem, powerItem, tempItem, cycleItem] {
            item.isEnabled = false
            menu.addItem(item)
        }
        menu.addItem(NSMenuItem.separator())

        lowPowerItem.target = self
        lowPowerItem.action = #selector(toggleLowPower)
        menu.addItem(lowPowerItem)

        systemBatteryItem.target = self
        systemBatteryItem.action = #selector(toggleSystemBattery)
        menu.addItem(systemBatteryItem)

        // 系统不允许 App 直接设置位置，但会读取这个偏好；用预设值绕开 ⌘-拖动
        for (title, value) in [("靠右（靠近系统图标）", 150), ("居中", 350), ("靠左", 650)] {
            let mi = NSMenuItem(title: title, action: #selector(setPosition(_:)), keyEquivalent: "")
            mi.target = self
            mi.tag = value
            positionMenu.addItem(mi)
        }
        positionItem.submenu = positionMenu
        menu.addItem(positionItem)

        autoItem.target = self
        autoItem.action = #selector(toggleAutoStart)
        menu.addItem(autoItem)

        menu.addItem(NSMenuItem.separator())
        let refresh = NSMenuItem(title: "立即刷新", action: #selector(refreshNow), keyEquivalent: "r")
        refresh.target = self
        menu.addItem(refresh)

        let quit = NSMenuItem(title: "退出 BatteryTime", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        refreshPositionChecks()
    }

    private func update() {
        info = readBatteryInfo()
        estimate = readSystemEstimate()

        if ProcessInfo.processInfo.environment["BT_DEBUG"] != nil {
            let line = "\(Date()) level=\(info?.level ?? -1) charging=\(info?.charging ?? false) est=\(estimate.minutes.map(String.init) ?? "nil") app=\(NSApp.effectiveAppearance.name.rawValue) btn=\(buttonAppearance.name.rawValue)\n"
            if let fh = FileHandle(forWritingAtPath: "/tmp/batterytime.log") {
                fh.seekToEndOfFile(); fh.write(line.data(using: .utf8)!); fh.closeFile()
            } else {
                try? line.write(toFile: "/tmp/batterytime.log", atomically: true, encoding: .utf8)
            }
        }

        let level = Double(info?.level ?? 0)
        let charging = info?.charging ?? estimate.charging
        // 插上电源就变绿、显示百分比：不等 macOS 真正开始充电
        // （IsCharging 在「AC attached; not charging」时会一直是 false）
        let plugged = (info?.external ?? false) || charging || estimate.onAC
        let sysMin = estimate.minutes
        let localMin = fallbackMinutes(info)
        let text: String
        if estimate.charged {
            text = "100%"
        } else if plugged {
            text = "\(Int(level))%"
        } else if let m = sysMin ?? localMin {
            // 拔掉电源后显示剩余时间
            text = formatMinutes(m)
        } else {
            text = "\(Int(level))%"
        }

        statusItem.button?.image = batteryIcon(text: text, level: level / 100.0,
                                              charging: plugged, appearance: buttonAppearance)

        var tip = "电量 \(Int(level))%"
        if charging { tip += " · 充电中" } else if plugged { tip += " · 已接电源" } else { tip += " · 使用电池" }
        if let m = sysMin {
            tip += (charging ? " · 充满还需 " : " · 剩余 ") + formatMinutes(m)
        } else if let m = localMin {
            tip += " · 剩余 ≈" + formatMinutes(m)
        }
        if let w = info?.watts { tip += String(format: " · %.1f W", w) }
        statusItem.button?.toolTip = tip

        levelItem.title = "电量 \(Int(level))%"
            + (charging ? " · 充电中" : (plugged ? " · 已接电源" : " · 放电中"))
        if let m = sysMin {
            remainItem.title = (charging ? "充满还需 " : "剩余 ") + formatMinutes(m)
        } else if let m = localMin {
            remainItem.title = "剩余 ≈\(formatMinutes(m))（本地估算）"
        } else {
            remainItem.title = "剩余时间估算中…"
        }
        if let w = info?.watts {
            powerItem.title = String(format: "%@ %.1f W", charging ? "充电功率" : ((info?.external ?? false) ? "外接供电" : "放电功率"), w)
        } else {
            powerItem.title = "功率 —"
        }
        tempItem.title = String(format: "电池温度 %.1f °C", info?.temperatureC ?? 0)
        cycleItem.title = "循环次数 \(info?.cycles ?? 0)"
        if supportsNativeToggle {
            systemBatteryItem.title = systemBatteryVisible() ? "隐藏系统电池图标…" : "显示系统电池图标…"
        } else {
            systemBatteryItem.title = "系统电池图标设置…"
        }
        lowPowerItem.state = ProcessInfo.processInfo.isLowPowerModeEnabled ? .on : .off
    }

    // MARK: 系统电池图标

    /// macOS 26 起 Apple 把系统电池图标的开关收进了 ControlCenter 私有接口，
    /// 第三方写入会被覆盖（SIP 保护），只能跳转系统设置让用户自己切换。
    private var supportsNativeToggle: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 26
    }

    private func systemBatteryVisible() -> Bool {
        let value = CFPreferencesCopyValue(
            "NSStatusItem VisibleCC Battery" as CFString,
            "com.apple.controlcenter" as CFString,
            kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return (value as? Bool) ?? true
    }

    @objc private func toggleSystemBattery() {
        guard supportsNativeToggle else {
            openControlCenterSettings()
            showSystemBatteryHint()
            return
        }

        let target = !systemBatteryVisible()
        let value = target ? "true" : "false"
        _ = runCommand("/usr/bin/defaults", ["write", "com.apple.controlcenter",
                                             "NSStatusItem VisibleCC Battery", "-bool", value])
        _ = runCommand("/usr/bin/defaults", ["-currentHost", "write", "com.apple.controlcenter",
                                             "NSStatusItem VisibleCC Battery", "-bool", value])
        _ = runCommand("/usr/bin/killall", ["ControlCenter"])
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.update()
        }
    }

    private func openControlCenterSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    private func showSystemBatteryHint() {
        let key = "systemBatteryHintShown"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)

        let alert = NSAlert()
        alert.messageText = "系统电池图标需要在设置里切换"
        alert.informativeText = "macOS 26 起，系统电池图标的显示开关由系统控制，第三方 App 无权直接修改。已为你打开「控制中心」设置，在「电池」一栏切换是否在菜单栏显示即可。"
        alert.addButton(withTitle: "好")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    // MARK: 低电量模式

    /// `pmset` 需要 root，首次使用时安装一条只允许切换 lowpowermode 的 sudoers 规则，
    /// 之后静默切换，不再弹密码框。
    private var lowPowerSudoersPath: String { "/etc/sudoers.d/batterytime" }

    @objc private func toggleLowPower() {
        let target = !ProcessInfo.processInfo.isLowPowerModeEnabled

        if FileManager.default.fileExists(atPath: lowPowerSudoersPath) {
            applyLowPower(target)
            return
        }

        let alert = NSAlert()
        alert.messageText = "切换低电量模式需要管理员权限"
        alert.informativeText = "首次使用会安装一条仅允许切换低电量模式的授权规则（sudoers），需要输入一次管理员密码，之后切换不再询问。"
        alert.addButton(withTitle: "继续")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        // 授权对话框会阻塞，放到后台线程等用户输入
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let ok = self.installLowPowerSudoers()
            DispatchQueue.main.async {
                if ok {
                    self.applyLowPower(target)
                } else {
                    let fail = NSAlert()
                    fail.messageText = "授权失败"
                    fail.informativeText = "没有安装成功，低电量模式未改变。"
                    fail.addButton(withTitle: "好")
                    fail.runModal()
                }
            }
        }
    }

    private func applyLowPower(_ on: Bool) {
        _ = runCommand("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "lowpowermode", on ? "1" : "0"])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.update()
        }
    }

    private func installLowPowerSudoers() -> Bool {
        let script = """
        #!/bin/sh
        set -e
        TMP=$(mktemp /tmp/batterytime.XXXXXX)
        printf '%%admin ALL=(root) NOPASSWD: /usr/bin/pmset -a lowpowermode 0, /usr/bin/pmset -a lowpowermode 1\\n' > "$TMP"
        /usr/sbin/visudo -cf "$TMP" >/dev/null
        install -m 0440 -o root -g wheel "$TMP" /etc/sudoers.d/batterytime
        rm -f "$TMP"
        """
        let path = NSTemporaryDirectory() + "batterytime-sudoers.sh"
        try? script.write(toFile: path, atomically: true, encoding: .utf8)
        _ = runCommand("/usr/bin/osascript",
                       ["-e", "do shell script \"/bin/sh \(path)\" with administrator privileges"])
        return FileManager.default.fileExists(atPath: lowPowerSudoersPath)
    }

    // MARK: 菜单动作

    // MARK: 菜单栏位置

    @objc private func setPosition(_ sender: NSMenuItem) {
        UserDefaults.standard.set(sender.tag, forKey: "statusItemPosition")
        _ = runCommand("/usr/bin/defaults", ["write", "com.local.batterytime",
                                             "NSStatusItem Preferred Position BatteryTime",
                                             "-int", "\(sender.tag)"])
        recreateStatusItem()
        refreshPositionChecks()
    }

    private func refreshPositionChecks() {
        let saved = UserDefaults.standard.integer(forKey: "statusItemPosition")
        for mi in positionMenu.items { mi.state = (mi.tag == saved) ? .on : .off }
    }

    /// 系统只在创建 status item 时读取位置偏好，所以要重建一次
    private func recreateStatusItem() {
        NSStatusBar.system.removeStatusItem(statusItem)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "BatteryTime"
        statusItem.button?.imagePosition = .imageOnly
        statusItem.menu = menu
        update()
    }

    @objc private func refreshNow() { update() }
    @objc private func wakeUp() { update() }
    @objc private func themeChanged() { update() }
    @objc private func powerStateChanged() { update() }
    @objc private func quitApp() { NSApp.terminate(nil) }

    // MARK: 开机自启

    private func refreshAutoItem() {
        autoItem.state = FileManager.default.fileExists(atPath: launchAgentPath) ? .on : .off
    }

    @objc private func toggleAutoStart() {
        let fm = FileManager.default
        if fm.fileExists(atPath: launchAgentPath) {
            try? fm.removeItem(atPath: launchAgentPath)
            _ = runCommand("/bin/launchctl", ["bootout", "gui/\(getuid())", launchAgentPath])
        } else {
            try? fm.createDirectory(atPath: (launchAgentPath as NSString).deletingLastPathComponent,
                                    withIntermediateDirectories: true)
            let exe = Bundle.main.executablePath ?? "/Applications/BatteryTime.app/Contents/MacOS/BatteryTime"
            let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
              <key>Label</key><string>com.local.batterytime</string>
              <key>ProgramArguments</key><array><string>\(exe)</string></array>
              <key>RunAtLoad</key><true/>
            </dict>
            </plist>
            """
            try? plist.write(toFile: launchAgentPath, atomically: true, encoding: .utf8)
            // 不要立刻 bootstrap：那会在 App 已运行时再起一个实例，出现两个图标。
            // 写进 LaunchAgents 后，下次登录由 launchd 启动即可。
        }
        refreshAutoItem()
    }
}

// MARK: - 入口

if CommandLine.arguments.contains("--once") {
    if let b = readBatteryInfo() {
        let s = readSystemEstimate()
        print(String(format: "level=%d voltage=%dmV current=%dmA power=%.2fW charging=%@ external=%@ cycles=%d temp=%.1fC estimate=%@ fallback=%@",
                     b.level, b.voltageMV, Int(b.amperageMA), b.watts,
                     b.charging ? "yes" : "no", b.external ? "yes" : "no",
                     b.cycles, b.temperatureC,
                     s.minutes.map { formatMinutes($0) } ?? "nil",
                     fallbackMinutes(b).map { formatMinutes($0) } ?? "nil"))
    } else {
        print("no battery info")
    }
    exit(0)
}
if CommandLine.arguments.contains("--icon") {
    // 生成放大预览图：左放电、右充电；加 --light / --dark / --vibrant-dark 指定外观
    _ = NSApplication.shared
    let drawAppearance: NSAppearance
    if CommandLine.arguments.contains("--light") {
        drawAppearance = NSAppearance(named: .aqua)!
    } else if CommandLine.arguments.contains("--dark") {
        drawAppearance = NSAppearance(named: .darkAqua)!
    } else if CommandLine.arguments.contains("--vibrant-dark") {
        drawAppearance = NSAppearance(named: .vibrantDark)!
    } else {
        drawAppearance = NSApp.effectiveAppearance
    }
    let args = CommandLine.arguments
    let idx = args.firstIndex(of: "--icon") ?? 0
    let path = (idx + 1 < args.count && !args[idx + 1].hasPrefix("--")) ? args[idx + 1] : "icon.png"
    let scale: CGFloat = 6
    let dark = drawAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                               pixelsWide: Int(78 * scale), pixelsHigh: Int(18 * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: scale, y: scale)
    NSColor(calibratedWhite: dark ? 0.12 : 0.95, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: 78, height: 18).fill()
    drawAppearance.performAsCurrentDrawingAppearance {
        drawBatteryIcon(text: "8:14", level: 0.93, charging: false)
        ctx.translateBy(x: 39, y: 0)
        drawBatteryIcon(text: "0:44", level: 0.62, charging: true)
    }
    NSGraphicsContext.restoreGraphicsState()
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    print("wrote \(path) dark=\(dark) appearance=\(drawAppearance.name.rawValue)")
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
