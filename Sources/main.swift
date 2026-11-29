import AppKit
import Darwin
import IOKit
import ServiceManagement

// MARK: - 小工具

private func fourcc(_ s: String) -> UInt32 {
    var v: UInt32 = 0
    for (i, c) in s.utf8.prefix(4).enumerated() {
        v |= UInt32(c) << UInt32(8 * (3 - i))
    }
    return v
}

private func str4(_ v: UInt32) -> String {
    let chars = [UInt8((v >> 24) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]
    return String(bytes: chars, encoding: .ascii) ?? "????"
}

private func validTemp(_ v: Double?) -> Double? {
    guard let v, v >= 0, v <= 125 else { return nil }
    return v
}

private func humanRate(_ bytesPerSec: Double) -> String {
    if bytesPerSec < 1024 { return String(format: "%.0f B/s", bytesPerSec) }
    if bytesPerSec < 1024 * 1024 { return String(format: "%.1f KB/s", bytesPerSec / 1024) }
    if bytesPerSec < 1024 * 1024 * 1024 { return String(format: "%.1f MB/s", bytesPerSec / 1_048_576) }
    return String(format: "%.2f GB/s", bytesPerSec / 1_073_741_824)
}

private func shortRate(_ bytesPerSec: Double) -> String {
    if bytesPerSec < 1024 { return String(format: "%.0fB/s", bytesPerSec) }
    if bytesPerSec < 1_048_576 { return String(format: "%.0fK/s", bytesPerSec / 1024) }
    return String(format: "%.1fM/s", bytesPerSec / 1_048_576)
}

private func humanBytes(_ b: UInt64) -> String {
    if b < 1024 { return "\(b) B" }
    if b < 1_048_576 { return String(format: "%.1f KB", Double(b) / 1024) }
    if b < 1_073_741_824 { return String(format: "%.1f MB", Double(b) / 1_048_576) }
    return String(format: "%.1f GB", Double(b) / 1_073_741_824)
}

// MARK: - SMC（温度 / 风扇，无需 root）

struct ThermalInfo {
    var cpuPackage: Double?
    var cpuCoreMax: Double?
    var gpu: Double?
    var memory: Double?
    var fanRPM: Double?
    var isAppleSilicon: Bool = false
}

/// 运行时检测是否 Apple Silicon（hw.optional.arm64 在 Rosetta 下也返回 1，即按硬件判断）。
private func isAppleSiliconHardware() -> Bool {
    var value: Int32 = 0
    var size = MemoryLayout<Int32>.size
    let status = sysctlbyname("hw.optional.arm64", &value, &size, nil, 0)
    return status == 0 && value == 1
}

private final class SMCReader {
    private var connection: io_connect_t = 0
    private let input = UnsafeMutableRawPointer.allocate(byteCount: 80, alignment: 8)
    private let output = UnsafeMutableRawPointer.allocate(byteCount: 80, alignment: 8)
    private var available: Set<String> = []
    private let appleSilicon = isAppleSiliconHardware()

    // Intel 平台：传统 SMC 键（sp78/fpe2）
    private static let intelCPU = ["TC0P", "TC0E", "TC0F", "TC1C", "TC2C", "TC3C", "TC4C", "TC0C", "TC0D"]
    private static let intelMem = ["TM0P"]
    private static let intelFan = ["F0Ac", "F1Ac"]

    // Apple Silicon：M1–M6 各代 CPU 核心传感器键（flt，取有效者最大值）
    private static let armCPU = [
        // M1
        "Tp09", "Tp0T", "Tp01", "Tp05", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0X", "Tp0b",
        // M2
        "Tp1h", "Tp1t", "Tp1p", "Tp1l", "Tp0f", "Tp0j",
        // M3（Tf0x/Tf4x 为性能核，Te0x 为能效核）
        "Te05", "Te0L", "Te0P", "Te0S", "Tf04", "Tf09", "Tf0A", "Tf0B", "Tf0D", "Tf0E",
        "Tf44", "Tf49", "Tf4A", "Tf4B", "Tf4D", "Tf4E",
        // M4
        "Te09", "Te0H", "Tp0V", "Tp0Y", "Tp0e",
        // M5
        "Tp00", "Tp04", "Tp08", "Tp0C", "Tp0G", "Tp0K", "Tp0O", "Tp0R", "Tp0U",
        "Tp0a", "Tp0d", "Tp0g", "Tp0m", "Tp0p", "Tp0u", "Tp0y",
        // M6
        "Tp07", "Tp0I", "Tp0E", "Te07", "Te08", "Te0c", "Te0h", "Te0i",
    ]
    // Apple Silicon GPU 传感器键（M3 的 GPU 用 Tf1x/Tf2x）
    private static let armGPU = [
        "Tg05", "Tg0D", "Tg0L", "Tg0T", "Tg0f", "Tg0j", "Tg0G", "Tg0H", "Tg1U", "Tg1k",
        "Tg0K", "Tg0L", "Tg0d", "Tg0e", "Tg0k", "Tg0U", "Tg0X", "Tg0g", "Tg1Y", "Tg1c",
        "Tg1g", "Tg1e", "Tg0c", "Tg0b", "Tg1d", "Tg07", "Tg1f", "Tg09", "Tg0a", "Tg1h",
        "Tf14", "Tf18", "Tf19", "Tf1A", "Tf24", "Tf28", "Tf29", "Tf2A",
    ]
    private static let armMem = ["Tm02", "Tm06", "Tm08", "Tm09", "Tm0p", "Tm1p", "Tm2p"]
    private static let armFan = ["F0Ac", "F1Ac"]

    init() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }
        let kr = IOServiceOpen(service, mach_task_self_, 1, &connection)
        guard kr == kIOReturnSuccess else { return }

        // 只在启动时探测一次，之后只读这台机器实际存在的键。
        let candidates = appleSilicon
            ? Self.armCPU + Self.armGPU + Self.armMem + Self.armFan
            : Self.intelCPU + Self.intelMem + Self.intelFan
        for key in candidates where number(for: key) != nil {
            available.insert(key)
        }
    }

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    private func call() -> Bool {
        var size = 80
        return IOConnectCallStructMethod(connection, 2, input, 80, output, &size) == kIOReturnSuccess
    }

    private func raw(_ key: String) -> (type: UInt32, bytes: [UInt8])? {
        guard connection != 0 else { return nil }
        input.initializeMemory(as: UInt8.self, repeating: 0, count: 80)
        output.initializeMemory(as: UInt8.self, repeating: 0, count: 80)
        input.storeBytes(of: fourcc(key), as: UInt32.self)
        input.storeBytes(of: UInt8(9), toByteOffset: 42, as: UInt8.self)   // kSMCReadKeyInfo
        guard call() else { return nil }
        let size = Int(output.load(fromByteOffset: 28, as: UInt32.self))
        let type = output.load(fromByteOffset: 32, as: UInt32.self)
        guard output.load(fromByteOffset: 40, as: UInt8.self) == 0, size > 0, size <= 32 else { return nil }

        input.initializeMemory(as: UInt8.self, repeating: 0, count: 80)
        input.storeBytes(of: fourcc(key), as: UInt32.self)
        input.storeBytes(of: UInt32(size), toByteOffset: 28, as: UInt32.self)
        input.storeBytes(of: UInt8(5), toByteOffset: 42, as: UInt8.self)   // kSMCReadBytes
        guard call(), output.load(fromByteOffset: 40, as: UInt8.self) == 0 else { return nil }
        let bytes = (0..<size).map { output.load(fromByteOffset: 48 + $0, as: UInt8.self) }
        return (type, bytes)
    }

    private func number(for key: String) -> Double? {
        guard let r = raw(key), r.bytes.count >= 2 else { return nil }
        switch str4(r.type).trimmingCharacters(in: .whitespaces) {
        case "sp78":
            let u = (UInt16(r.bytes[0]) << 8) | UInt16(r.bytes[1])
            return Double(Int16(bitPattern: u)) / 256.0
        case "fpe2":
            let u = (UInt16(r.bytes[0]) << 8) | UInt16(r.bytes[1])
            return Double(u) / 4.0
        case "flt":
            guard r.bytes.count >= 4 else { return nil }
            let u = UInt32(r.bytes[0]) | (UInt32(r.bytes[1]) << 8) |
                    (UInt32(r.bytes[2]) << 16) | (UInt32(r.bytes[3]) << 24)
            var f: Float = 0
            withUnsafePointer(to: u) { f = UnsafeRawPointer($0).load(as: Float.self) }
            return Double(f)
        default:
            return nil
        }
    }

    func snapshot() -> ThermalInfo {
        func value(_ key: String) -> Double? { available.contains(key) ? number(for: key) : nil }
        func maxTemp(_ keys: [String]) -> Double? { keys.compactMap { validTemp(value($0)) }.max() }
        var t = ThermalInfo()
        t.isAppleSilicon = appleSilicon
        if appleSilicon {
            // M 芯片：用所有可用 CPU 核心传感器的最大值作为 CPU 温度。
            // 优先展示核心最大值，cpuPackage 留空，避免菜单里重复显示"封装/核心"。
            let cpuMax = maxTemp(Self.armCPU)
            t.cpuCoreMax = cpuMax
            t.gpu = maxTemp(Self.armGPU)
            t.memory = maxTemp(Self.armMem)
        } else {
            t.cpuPackage = validTemp(value("TC0P"))
            t.cpuCoreMax = maxTemp(Self.intelCPU)
            t.memory = validTemp(value("TM0P"))
        }
        t.fanRPM = (appleSilicon ? Self.armFan : Self.intelFan)
            .compactMap { value($0) }.first { $0 > 0 }
        return t
    }
}

// MARK: - 系统指标采集

struct Sample {
    var cpuUsage: Double = 0
    var cpuUser: Double = 0
    var cpuSystem: Double = 0
    var memoryUsed: UInt64 = 0
    var memoryTotal: UInt64 = 0
    var diskUsed: UInt64 = 0
    var diskTotal: UInt64 = 0
    var netInRate: Double = 0
    var netOutRate: Double = 0
    var netInTotal: UInt64 = 0
    var netOutTotal: UInt64 = 0
    var thermal = ThermalInfo()
}

private final class MetricsCollector {
    private let smc = SMCReader()
    private var lastTicks: (u: UInt64, s: UInt64, i: UInt64, n: UInt64)?
    private var lastNet: (i: UInt64, o: UInt64)?
    private var lastTime = Date()
    private var totalIn: UInt64 = 0
    private var totalOut: UInt64 = 0
    private let pageSize = UInt64(getpagesize())

    private func delta(_ now: UInt64, _ last: UInt64) -> UInt64 {
        now >= last ? now - last : (UInt64.max - last) + now + 1
    }

    private func cpuTicks() -> (u: UInt64, s: UInt64, i: UInt64, n: UInt64)? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { q in
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, q, &count)
            }
        }
        guard kr == kIOReturnSuccess else { return nil }
        let t = info.cpu_ticks
        return (UInt64(t.0), UInt64(t.1), UInt64(t.2), UInt64(t.3))
    }

    private func memoryStats() -> (used: UInt64, total: UInt64) {
        var size: size_t = MemoryLayout<UInt64>.size
        var total: UInt64 = 0
        sysctlbyname("hw.memsize", &total, &size, nil, 0)

        var vm = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &vm) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { q in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, q, &count)
            }
        }
        guard kr == kIOReturnSuccess else { return (0, total) }
        let usedPages = UInt64(vm.active_count) + UInt64(vm.wire_count) + UInt64(vm.compressor_page_count)
        return (min(usedPages * pageSize, total), total)
    }

    private func diskStats() -> (used: UInt64, total: UInt64) {
        var fs = statfs()
        guard statfs("/", &fs) == 0 else { return (0, 0) }
        let block = UInt64(fs.f_bsize)
        let total = UInt64(fs.f_blocks) * block
        let available = UInt64(fs.f_bavail) * block
        return (total > available ? total - available : 0, total)
    }

    private func networkBytes() -> (i: UInt64, o: UInt64) {
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0, let head = addrs else { return (0, 0) }
        defer { freeifaddrs(addrs) }

        var ib: UInt64 = 0
        var ob: UInt64 = 0
        var p: UnsafeMutablePointer<ifaddrs>? = head
        while let cur = p {
            let name = String(cString: cur.pointee.ifa_name)
            if name != "lo0", let data = cur.pointee.ifa_data {
                var ifd = if_data()
                memcpy(&ifd, data, MemoryLayout<if_data>.size)
                ib &+= UInt64(ifd.ifi_ibytes)
                ob &+= UInt64(ifd.ifi_obytes)
            }
            p = cur.pointee.ifa_next
        }
        return (ib, ob)
    }

    func sample() -> Sample {
        var s = Sample()
        let now = Date()
        let dt = max(now.timeIntervalSince(lastTime), 0.001)
        lastTime = now

        if let t = cpuTicks() {
            if let last = lastTicks {
                let du = delta(t.u, last.u), ds = delta(t.s, last.s)
                let di = delta(t.i, last.i), dn = delta(t.n, last.n)
                let total = du + ds + di + dn
                if total > 0 {
                    s.cpuUser = Double(du + dn) / Double(total)
                    s.cpuSystem = Double(ds) / Double(total)
                    s.cpuUsage = min(1, s.cpuUser + s.cpuSystem)
                }
            }
            lastTicks = t
        }

        let mem = memoryStats()
        s.memoryUsed = mem.used
        s.memoryTotal = mem.total

        let disk = diskStats()
        s.diskUsed = disk.used
        s.diskTotal = disk.total

        let net = networkBytes()
        if let last = lastNet {
            let di = delta(net.i, last.i)
            let dob = delta(net.o, last.o)
            // 超过 100 GB/s 视为异常（接口重置），忽略本次读数。
            s.netInRate = di > UInt64(100 * 1_048_576 * dt) ? 0 : Double(di) / dt
            s.netOutRate = dob > UInt64(100 * 1_048_576 * dt) ? 0 : Double(dob) / dt
            totalIn &+= di
            totalOut &+= dob
        }
        lastNet = net
        s.netInTotal = totalIn
        s.netOutTotal = totalOut
        s.thermal = smc.snapshot()
        return s
    }
}

// MARK: - 菜单栏应用

private let monoFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
private let smallFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)

private func attributed(_ text: String, _ color: NSColor, _ font: NSFont = monoFont) -> NSAttributedString {
    NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
}

// 温度配色：绿色 / 黄色（琥珀）压暗一档，避免浅色菜单栏上过于刺眼
private let tempCoolColor = NSColor(srgbRed: 0.12, green: 0.46, blue: 0.18, alpha: 1)
private let tempWarmColor = NSColor(srgbRed: 0.66, green: 0.40, blue: 0.02, alpha: 1)

private func temperatureColor(_ t: Double) -> NSColor {
    if t > 85 { return .systemRed }
    if t > 60 { return tempWarmColor }
    return tempCoolColor
}

// MARK: - 下拉面板样式

private let menuTitleFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
private let menuLabelFont = NSFont.systemFont(ofSize: 11, weight: .regular)
private let menuValueFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
private let menuDetailFont = NSFont.systemFont(ofSize: 10, weight: .regular)

/// 用固定制表位让每一行的「标签 / 条或主值 / 数值 / 说明」严格对齐。
private func menuParagraph(tabStops: [NSTextTab]? = nil) -> NSMutableParagraphStyle {
    let style = NSMutableParagraphStyle()
    style.tabStops = tabStops ?? [
        NSTextTab(textAlignment: .left, location: 46, options: [:]),
        NSTextTab(textAlignment: .left, location: 142, options: [:]),
        NSTextTab(textAlignment: .left, location: 192, options: [:]),
    ]
    style.minimumLineHeight = 24
    style.maximumLineHeight = 24
    return style
}

/// macOS 系统设置风格的圆角容量条：浅灰轨道 + 强调色填充，绘制成图片再挂到文本附件上。
private func menuBar(_ fraction: Double) -> NSAttributedString {
    let width: CGFloat = 88
    let height: CGFloat = 7
    let image = NSImage(size: NSSize(width: width, height: height))
    image.lockFocus()
    let track = NSRect(origin: .zero, size: NSSize(width: width, height: height))
    NSColor.quaternaryLabelColor.setFill()
    NSBezierPath(roundedRect: track, xRadius: height / 2, yRadius: height / 2).fill()
    let fillWidth = width * CGFloat(max(0, min(1, fraction)))
    if fillWidth >= 1 {
        let fill = NSRect(origin: .zero, size: NSSize(width: fillWidth, height: height))
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: fill, xRadius: min(height / 2, fillWidth / 2),
                     yRadius: min(height / 2, fillWidth / 2)).fill()
    }
    image.unlockFocus()

    let attachment = NSTextAttachment()
    attachment.image = image
    attachment.bounds = NSRect(x: 0, y: -1, width: width, height: height)
    return NSAttributedString(attachment: attachment)
}

/// 组装一行指标：标签 → 主视觉(条/温度/速率) → 数值 → 说明。
private func metricRow(label: String, main: NSAttributedString,
                       value: String, valueColor: NSColor = .labelColor,
                       detail: String, valueFont: NSFont = menuValueFont,
                       detailFont: NSFont = menuDetailFont,
                       tabStops: [NSTextTab]? = nil) -> NSAttributedString {
    let result = NSMutableAttributedString()
    result.append(attributed(label, .textColor, menuLabelFont))
    result.append(NSAttributedString(string: "\t"))
    result.append(main)
    result.append(NSAttributedString(string: "\t"))
    result.append(attributed(value, valueColor, valueFont))
    result.append(NSAttributedString(string: "\t"))
    result.append(attributed(detail, .secondaryLabelColor, detailFont))
    result.addAttribute(.paragraphStyle, value: menuParagraph(tabStops: tabStops),
                        range: NSRange(location: 0, length: result.length))
    return result
}

/// macOS 控制中心风格的胶囊开关：左侧标签 + 右侧 toggle，点击整行切换。
/// 继承 NSButton（NSControl）：NSMenu 的 tracking loop 会把点击正确派发给控件
/// 且保持菜单打开；纯 NSView 的 mouseDown 会被菜单吞掉，表现为"双击才触发 + 闪动"。
private final class ToggleSwitchView: NSButton {
    private let label: String
    private(set) var isOn: Bool
    var onChange: ((Bool) -> Void)?

    private let trackWidth: CGFloat = 38
    private let trackHeight: CGFloat = 22

    init(label: String, isOn: Bool) {
        self.label = label
        self.isOn = isOn
        super.init(frame: NSRect(x: 0, y: 0, width: 430, height: 30))
        bezelStyle = .rounded
        isBordered = false
        title = ""
        focusRingType = .none
        target = self
        action = #selector(toggle)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setOn(_ on: Bool) {
        guard isOn != on else { return }
        isOn = on
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        // NSMenuItem.view 的内容区没有普通菜单项的左缩进（约 8pt），
        // 手动右移让开关标签与「刷新频率 / 开机启动」等普通项左对齐。
        (label as NSString).draw(
            at: NSPoint(x: 14, y: (bounds.height - 15) / 2),
            withAttributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.textColor])

        let trackX = bounds.width - trackWidth - 8
        let trackY = (bounds.height - trackHeight) / 2
        let trackRect = NSRect(x: trackX, y: trackY, width: trackWidth, height: trackHeight)
        (isOn ? NSColor.controlAccentColor : NSColor.tertiaryLabelColor).setFill()
        NSBezierPath(roundedRect: trackRect, xRadius: trackHeight / 2, yRadius: trackHeight / 2).fill()

        let knobDiameter = trackHeight - 4
        let knobX = isOn ? trackRect.maxX - knobDiameter - 2 : trackRect.minX + 2
        let knobRect = NSRect(x: knobX, y: trackRect.minY + 2,
                              width: knobDiameter, height: knobDiameter)
        NSColor.white.setFill()
        NSBezierPath(ovalIn: knobRect).fill()
    }

    @objc func toggle() {
        isOn.toggle()
        needsDisplay = true
        onChange?(isOn)
    }
}

/// 自定义菜单栏视图：把两行文字在菜单栏高度内精确垂直居中。
private final class StatusView: NSView {
    var text: NSAttributedString = NSAttributedString(string: "") {
        didSet { needsDisplay = true }
    }
    var onPress: (() -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        let size = text.size()
        // 微调垂直位置，让上下留白均衡（NSView 坐标向上为正，减小 y 即下移）。
        let y = floor((bounds.height - size.height) / 2) - 1.5
        text.draw(at: NSPoint(x: 0, y: y))
    }

    override func mouseDown(with event: NSEvent) {
        onPress?()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var statusView: StatusView!
    private var menu: NSMenu!
    private var timer: Timer?
    private var items: [String: NSMenuItem] = [:]
    private var refreshItems: [Int: NSMenuItem] = [:]
    private var launchItem: NSMenuItem!
    private var toggleViews: [String: ToggleSwitchView] = [:]
    private let collector = MetricsCollector()
    private var refreshInterval: TimeInterval {
        let saved = UserDefaults.standard.double(forKey: "refresh")
        return saved > 0 ? saved : 2
    }
    private func displayFlag(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }
    private func setDisplayFlag(_ key: String, _ value: Bool) {
        UserDefaults.standard.set(value, forKey: key)
    }
    private var showTemp: Bool { get { displayFlag("showTemp") } set { setDisplayFlag("showTemp", newValue) } }
    private var showCPU: Bool  { get { displayFlag("showCPU") }  set { setDisplayFlag("showCPU", newValue) } }
    private var showMem: Bool  { get { displayFlag("showMem") }  set { setDisplayFlag("showMem", newValue) } }
    private var showNet: Bool  { get { displayFlag("showNet") }  set { setDisplayFlag("showNet", newValue) } }
    private var colorTemp: Bool { get { displayFlag("colorTemp") } set { setDisplayFlag("colorTemp", newValue) } }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: 132)
        statusView = StatusView(frame: NSRect(x: 0, y: 0, width: 132, height: 22))
        statusItem.view = statusView
        menu = NSMenu()
        buildMenu()
        // 不设 statusItem.menu：否则系统会在点击时自动弹菜单（跟随图标左边缘），
        // 与固定锚点弹出冲突。完全由 StatusView.onPress → popUpMenuAtFixedAnchor 控制。
        statusView.onPress = { [weak self] in
            guard let self else { return }
            self.popUpMenuAtFixedAnchor()
        }
        scheduleTimer()
        refresh()
    }

    /// 从固定锚点弹出下拉菜单：菜单栏右对齐，状态项右边缘始终固定；
    /// 用右边缘减去全宽(132pt)得到固定的左边缘，作为菜单弹出点。
    /// 这样开关切换导致图标变窄时，菜单仍在同一位置弹出，不会右移。
    private func popUpMenuAtFixedAnchor() {
        guard let window = statusView.window else {
            statusItem.popUpMenu(menu)
            return
        }
        // 用自定义视图的屏幕坐标：状态项右边缘固定，减去全宽 132pt 得固定左边缘。
        let screenRect = window.convertToScreen(statusView.frame)
        let anchorX = screenRect.maxX - 132
        menu.popUp(positioning: nil, at: NSPoint(x: anchorX, y: screenRect.minY), in: nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
    }

    // MARK: 菜单构建

    private func addInfoRow(_ key: String) {
        // 不用 isEnabled = false：系统会强行把禁用项文字变灰。
        // 无 action 的启用项既能保持系统原生文字清晰度，点击也不会触发任何操作。
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        menu.addItem(item)
        items[key] = item
    }

    private func addAction(_ title: String, action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        item.attributedTitle = attributed(title, .labelColor, NSFont.systemFont(ofSize: 12))
        menu.addItem(item)
        return item
    }

    private func addToggle(_ key: String, label: String, initial: Bool, onToggle: @escaping (Bool) -> Void) {
        let view = ToggleSwitchView(label: label, isOn: initial)
        view.onChange = onToggle
        toggleViews[key] = view
        // 开关自身是 NSButton，点击由它的 target/action 处理，菜单项不要再挂 action，
        // 否则一次点击会被触发两次（视觉上等价于"没反应"）。
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        item.view = view
        menu.addItem(item)
    }

    private func buildMenu() {
        let titleItem = NSMenuItem(title: "MiniStats", action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        titleItem.attributedTitle = attributed("MiniStats", .labelColor, menuTitleFont)
        menu.addItem(titleItem)
        menu.addItem(NSMenuItem.separator())

        // 指标区：中文标签，整齐对齐
        for key in ["temp", "cpu", "memory", "disk", "network"] {
            addInfoRow(key)
        }
        menu.addItem(NSMenuItem.separator())

        let refreshMenu = NSMenu()
        for seconds in [1, 2, 5] {
            let item = NSMenuItem(title: "\(seconds) 秒", action: #selector(setRefresh(_:)), keyEquivalent: "")
            item.target = self
            item.tag = seconds
            item.attributedTitle = attributed("\(seconds) 秒", .labelColor, NSFont.systemFont(ofSize: 12))
            refreshMenu.addItem(item)
            refreshItems[seconds] = item
        }
        let refreshItem = NSMenuItem(title: "刷新频率", action: nil, keyEquivalent: "")
        refreshItem.attributedTitle = attributed("刷新频率", .labelColor, NSFont.systemFont(ofSize: 12))
        menu.setSubmenu(refreshMenu, for: refreshItem)
        menu.addItem(refreshItem)

        // 控制中心风格的开关：温度 / CPU / 内存 / 网络
        addToggle("temp", label: "温度", initial: showTemp) { [weak self] on in
            self?.showTemp = on; self?.refresh()
        }
        addToggle("cpu", label: "CPU", initial: showCPU) { [weak self] on in
            self?.showCPU = on; self?.refresh()
        }
        addToggle("memory", label: "内存", initial: showMem) { [weak self] on in
            self?.showMem = on; self?.refresh()
        }
        addToggle("net", label: "网络", initial: showNet) { [weak self] on in
            self?.showNet = on; self?.refresh()
        }
        addToggle("colorTemp", label: "温度颜色", initial: colorTemp) { [weak self] on in
            self?.colorTemp = on; self?.refresh()
        }

        menu.addItem(NSMenuItem.separator())
        launchItem = addAction("开机启动", action: #selector(toggleLaunch))
        _ = addAction("退出", action: #selector(quitApp), key: "q")

        // 底部关于信息：版本号从 Info.plist 读取，避免在代码里硬编码。
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let about = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        about.attributedTitle = attributed(
            "MiniStats \(version)   ·   by Joly",
            .secondaryLabelColor,
            NSFont.systemFont(ofSize: 10)
        )
        menu.addItem(NSMenuItem.separator())
        menu.addItem(about)
    }

    /// 状态栏字体：9.5pt regular。保持细字重（低调不显粗），字号比 9pt 略大，
    /// 让笔画占更多像素、抗锯齿后更实更清晰，比加粗字重更贴合细小低调的观感。
    private func statusFont(_ size: CGFloat = 9.5) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: .regular)
    }

    /// 状态栏等宽温度字体：避免 70℃/71℃ 宽度不同导致读数左右跳动。
    private func statusTempFont(_ base: NSFont) -> NSFont {
        let d = base.fontDescriptor.addingAttributes([.featureSettings: [[
            NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
            NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector
        ]]])
        return NSFont(descriptor: d, size: base.pointSize) ?? base
    }

    /// 状态栏列布局：每列宽度用该列最大参考文本测量并固定，不随实时数值跳动。
    /// 网络列带上 /s 后更长，按参考宽度分配，右侧只留极小边距避免占菜单栏空间。
    private func statusLayout() -> (tabs: [CGFloat], widths: [CGFloat], total: CGFloat) {
        let f = statusFont()
        let tf = statusTempFont(f)
        var refs: [(String, String, NSFont)] = []
        // 三列都按两位数上限预留（温度 99℃、CPU/内存 99%）：实际数值就是两位数，
        // 列宽贴合内容，相邻列间隙才是纯 spacing、视觉上绝对均匀。
        // 若按三位数 100% 预留，两位数数值右侧会多留约 4.5pt，导致间隙忽大忽小。
        if showTemp { refs.append(("99℃", "温度", tf)) }
        if showCPU { refs.append(("99%", "CPU", f)) }
        if showMem { refs.append(("99%", "内存", f)) }
        // 网络参考按最大可能宽度预留（到 888.8M/s），确保 10.0M/s 等下载速率的 /s 不被裁掉。
        if showNet { refs.append(("↑888.8M/s", "↓888.8M/s", f)) }
        if refs.isEmpty { refs.append(("--", "", f)) }

        var tabs: [CGFloat] = []
        var widths: [CGFloat] = []
        var x: CGFloat = 0
        // 列间距：9pt 让温度与 CPU 等相邻列之间有清晰呼吸感，不再挤在一起。
        let spacing: CGFloat = 9
        for (top, bottom, font) in refs {
            let tw = (top as NSString).size(withAttributes: [.font: font]).width
            let bw = (bottom as NSString).size(withAttributes: [.font: f]).width
            let w = max(tw, bw)
            tabs.append(x)
            widths.append(w)
            x += w + spacing
        }
        // 最后一列不加列间距，留 4pt 右边缘：既紧凑不占其他软件位置，又给字形渲染留余量。
        let total = max(x - spacing + 4, 16)
        return (tabs, widths, total)
    }

    /// 两行菜单栏：上排数值、下排标签，等宽列对齐，字体比单行更小。
    private func statusTitle(_ s: Sample) -> NSAttributedString {
        let valueFont = statusFont()
        let labelFont = valueFont
        let tempFont = statusTempFont(valueFont)
        let temp = s.thermal.cpuPackage ?? s.thermal.cpuCoreMax
        let plain = NSColor.labelColor
        // 温度颜色开关关闭时，数值用与普通列一致的黑色
        let tempColor = colorTemp ? (temp.map(temperatureColor) ?? plain) : plain
        let memFrac = s.memoryTotal > 0 ? Double(s.memoryUsed) / Double(s.memoryTotal) : 0
        var columns: [(String, String, NSColor)] = []
        if showTemp {
            columns.append((temp.map { String(format: "%.0f℃", $0) } ?? "--℃", "温度", tempColor))
        }
        if showCPU {
            columns.append((String(format: "%.0f%%", s.cpuUsage * 100), "CPU", plain))
        }
        if showMem {
            columns.append((String(format: "%.0f%%", memFrac * 100), "内存", plain))
        }
        if showNet {
            columns.append(("↑" + shortRate(s.netOutRate), "↓" + shortRate(s.netInRate), plain))
        }

        // 用固定制表位而不是空格填充：两行字号不同，空格宽度不同，会导致越往右越错位。
        let top = NSMutableAttributedString()
        let bottom = NSMutableAttributedString()
        for (index, (value, label, color)) in columns.enumerated() {
            var topValue = value
            var bottomLabel = label
            if label == "温度" {
                // 不压缩字形：按固定参考宽度把下排“温度”右移固定量，与上排中心对齐。
                // 用固定值而非实时温度宽度，避免温度变化时补空格数跟着跳。
                let labelWidth = (label as NSString).size(withAttributes: [.font: labelFont]).width
                let referenceWidth = ("88℃" as NSString).size(withAttributes: [.font: tempFont]).width
                let spaceWidth = (" " as NSString).size(withAttributes: [.font: valueFont]).width
                if spaceWidth > 0 && referenceWidth > labelWidth {
                    let pad = Int((((referenceWidth - labelWidth) / 2) / spaceWidth).rounded())
                    if pad > 0 { bottomLabel = String(repeating: " ", count: pad) + label }
                }
            }
            top.append(attributed(topValue, color, label == "温度" ? tempFont : valueFont))
            bottom.append(attributed(bottomLabel, color, labelFont))
            if index < columns.count - 1 {
                top.append(NSAttributedString(string: "\t"))
                bottom.append(NSAttributedString(string: "\t"))
            }
        }
        top.append(NSAttributedString(string: "\n", attributes: [.font: valueFont]))
        top.append(bottom)

        let layout = statusLayout()
        let style = NSMutableParagraphStyle()
        style.tabStops = layout.tabs.map { loc in
            NSTextTab(textAlignment: .left, location: loc, options: [:])
        }
        // 两行用同样的行高，既紧凑又保证上下两排字号一致。
        style.minimumLineHeight = 10
        style.maximumLineHeight = 10
        style.lineSpacing = 0
        top.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: top.length))
        return top
    }

    // MARK: 刷新

    private func scheduleTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: refreshInterval, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        if let timer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    @objc private func refresh() {
        let s = collector.sample()

        statusView.text = statusTitle(s)
        // 宽度由列布局按参考文本算出：关列后变窄、带上 /s 的网络列放得下、右侧无多余留白。
        // 菜单位置由 popUpMenuAtFixedAnchor 用固定锚点弹出，不受图标宽度变化影响。
        let width = statusLayout().total
        statusItem.length = width
        statusView.frame.size.width = width
        statusItem.button?.toolTip = tooltip(for: s)

        // 下拉面板：中文标签 + 统一低调配色 + 严格列对齐
        let t = s.thermal
        let memFrac = s.memoryTotal > 0 ? Double(s.memoryUsed) / Double(s.memoryTotal) : 0
        let diskFrac = s.diskTotal > 0 ? Double(s.diskUsed) / Double(s.diskTotal) : 0

        // 温度：菜单里用统一主文字色（不变色），说明里按平台给出封装/核心/GPU/风扇
        let tempValue = t.cpuPackage ?? t.cpuCoreMax
        let tempMain = attributed(tempValue.map { String(format: "%.0f℃", $0) } ?? "--℃",
                                  .labelColor, menuValueFont)
        var tempDetail = ""
        if let pkg = t.cpuPackage { tempDetail = "封装 " + String(format: "%.0f°", pkg) }
        if let core = t.cpuCoreMax {
            if !tempDetail.isEmpty { tempDetail += "   " }
            tempDetail += "核心 " + String(format: "%.0f°", core)
        }
        if let gpu = t.gpu {
            if !tempDetail.isEmpty { tempDetail += "   " }
            tempDetail += "GPU " + String(format: "%.0f°", gpu)
        }
        if let fan = t.fanRPM {
            if !tempDetail.isEmpty { tempDetail += "   " }
            tempDetail += "风扇 \(Int(fan)) RPM"
        }
        items["temp"]?.attributedTitle = metricRow(label: "温度", main: tempMain,
                                                   value: "", detail: tempDetail)

        items["cpu"]?.attributedTitle = metricRow(
            label: "CPU", main: menuBar(s.cpuUsage),
            value: String(format: "%.0f%%", s.cpuUsage * 100),
            detail: String(format: "系统 %.0f%%   用户 %.0f%%", s.cpuSystem * 100, s.cpuUser * 100))

        items["memory"]?.attributedTitle = metricRow(
            label: "内存", main: menuBar(memFrac),
            value: String(format: "%.0f%%", memFrac * 100),
            detail: s.memoryTotal > 0
                ? String(format: "%@ / %@", humanBytes(s.memoryUsed), humanBytes(s.memoryTotal)) : "--")

        items["disk"]?.attributedTitle = metricRow(
            label: "硬盘", main: menuBar(diskFrac),
            value: String(format: "%.0f%%", diskFrac * 100),
            detail: s.diskTotal > 0
                ? String(format: "%@ / %@", humanBytes(s.diskUsed), humanBytes(s.diskTotal)) : "--")

        // 网络行整体用细小字体：上下行靠近成一组，本次统计拉到右侧并留出间隔，保持一行。
        let downMain = NSMutableAttributedString()
        downMain.append(attributed("↓ ", .secondaryLabelColor, menuDetailFont))
        downMain.append(attributed(humanRate(s.netInRate), .labelColor, menuDetailFont))
        // 本次统计用 192 制表位，与硬盘等行的详情列（133.7 GB 那列）齐平
        let netTabs = [
            NSTextTab(textAlignment: .left, location: 46, options: [:]),
            NSTextTab(textAlignment: .left, location: 112, options: [:]),
            NSTextTab(textAlignment: .left, location: 192, options: [:]),
        ]
        items["network"]?.attributedTitle = metricRow(
            label: "网络", main: downMain,
            value: "↑ " + humanRate(s.netOutRate),
            detail: String(format: "本次 ↓ %@   ↑ %@", humanBytes(s.netInTotal), humanBytes(s.netOutTotal)),
            valueFont: menuDetailFont, detailFont: menuDetailFont, tabStops: netTabs)

        let current = Int(refreshInterval)
        for (seconds, item) in refreshItems { item.state = seconds == current ? .on : .off }
        launchItem.state = launchStatus() ? .on : .off

        // 同步开关视图状态，避免点击后视觉与实际状态不一致
        toggleViews["temp"]?.setOn(showTemp)
        toggleViews["cpu"]?.setOn(showCPU)
        toggleViews["memory"]?.setOn(showMem)
        toggleViews["net"]?.setOn(showNet)
        toggleViews["colorTemp"]?.setOn(colorTemp)
    }

    private func tooltip(for s: Sample) -> String {
        let tv = s.thermal.cpuPackage ?? s.thermal.cpuCoreMax
        let temp = tv.map { String(format: "%.0f°C", $0) } ?? "--"
        return String(format: "MiniStats · CPU %.0f%% · 内存 %.0f%% · 温度 %@", s.cpuUsage * 100,
                      s.memoryTotal > 0 ? Double(s.memoryUsed) / Double(s.memoryTotal) * 100 : 0, temp)
    }

    // MARK: 操作

    @objc private func setRefresh(_ sender: NSMenuItem) {
        UserDefaults.standard.set(Double(sender.tag), forKey: "refresh")
        scheduleTimer()
        refresh()
    }

    private func launchStatus() -> Bool {
        if #available(macOS 13.0, *) {
            return SMAppService.mainApp.status == .enabled
        }
        return false
    }

    @objc private func toggleLaunch() {
        guard #available(macOS 13.0, *) else { return }
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法设置开机启动"
            alert.informativeText = "\(error.localizedDescription)\n\n系统会要求你在「系统设置 → 通用 → 登录项与扩展」中确认。"
            alert.alertStyle = .warning
            alert.runModal()
        }
        refresh()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

// 直接以顶层代码启动，避免依赖 @main 生成的入口。
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
