import Cocoa
import Foundation

// ============================================================
//  OpenRW Widget — баланс OpenRouter на рабочем столе macOS
//  Карточка рисуется целиком сама (тень, скругления, градиент),
//  окно прозрачное и живёт на уровне чуть ниже обычных окон:
//  видно на рабочем столе, но клики/перетаскивание работают.
// ============================================================

// MARK: - Конфигурация

struct AppConfig {
    var apiKey = ""
    var refreshSeconds = 60.0
    var hideFromScreenCapture = false
    var alwaysOnTop = false
}

extension AppConfig: Decodable {
    enum CodingKeys: String, CodingKey {
        case apiKey, refreshSeconds, hideFromScreenCapture, alwaysOnTop
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        apiKey = try c.decodeIfPresent(String.self, forKey: .apiKey) ?? ""
        refreshSeconds = try c.decodeIfPresent(Double.self, forKey: .refreshSeconds) ?? 60
        hideFromScreenCapture = try c.decodeIfPresent(Bool.self, forKey: .hideFromScreenCapture) ?? false
        alwaysOnTop = try c.decodeIfPresent(Bool.self, forKey: .alwaysOnTop) ?? false
    }
}

final class ConfigStore {
    static let shared = ConfigStore()
    private(set) var config = AppConfig()

    var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenRWWidget", isDirectory: true)
    }
    var configURL: URL { directory.appendingPathComponent("config.json") }

    func ensureFiles() {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: configURL.path) {
            let template = """
            {
              "apiKey": "",
              "refreshSeconds": 60,
              "hideFromScreenCapture": false,
              "alwaysOnTop": false
            }

            """
            try? template.write(to: configURL, atomically: true, encoding: .utf8)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
        }
    }

    func update(_ mutate: (inout [String: Any]) -> Void) {
        ensureFiles()
        var dict: [String: Any] = [:]
        if let data = try? Data(contentsOf: configURL),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            dict = object
        }
        mutate(&dict)
        if let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: configURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
        }
    }

    @discardableResult
    func reload() -> AppConfig {
        ensureFiles()
        var cfg = AppConfig()
        if let data = try? Data(contentsOf: configURL),
           let decoded = try? JSONDecoder().decode(AppConfig.self, from: data) {
            cfg = decoded
        }
        cfg.apiKey = cfg.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if cfg.apiKey.isEmpty,
           let env = ProcessInfo.processInfo.environment["OPENROUTER_API_KEY"],
           !env.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            cfg.apiKey = env.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if cfg.refreshSeconds < 15 { cfg.refreshSeconds = 15 }
        if cfg.refreshSeconds > 3600 { cfg.refreshSeconds = 3600 }
        config = cfg
        return cfg
    }
}

// MARK: - API

struct Snapshot {
    var balance: Double?
    var totalCredits: Double?
    var totalUsage: Double?
    var usageToday: Double?
    var usageWeek: Double?
    var usageMonth: Double?
    var keyLabel: String?
    var fetchedAt = Date()
}

struct ORAPIError: LocalizedError {
    let status: Int
    let detail: String?

    var errorDescription: String? {
        switch status {
        case 401: return "ключ отклонён (401)"
        case 403: return "нет доступа (403)"
        case 404: return "эндпоинт не найден (404)"
        case 429: return "слишком часто (429)"
        case -1:  return detail ?? "нет сети"
        default:  return "ошибка HTTP \(status)"
        }
    }
}

private struct CreditsEnvelope: Decodable {
    struct Payload: Decodable {
        let total_credits: Double
        let total_usage: Double
    }
    let data: Payload
}

private struct KeyEnvelope: Decodable {
    struct Payload: Decodable {
        let label: String?
        let usage: Double?
        let usage_daily: Double?
        let usage_weekly: Double?
        let usage_monthly: Double?
        let limit: Double?
        let limit_remaining: Double?
    }
    let data: Payload
}

enum ORAPI {
    static func snapshot(apiKey: String) async throws -> Snapshot {
        async let creditsTask = fetch(CreditsEnvelope.self, path: "api/v1/credits", apiKey: apiKey)
        async let keyTask = fetch(KeyEnvelope.self, path: "api/v1/key", apiKey: apiKey)

        var snap = Snapshot()

        do {
            let credits = try await creditsTask
            snap.totalCredits = credits.data.total_credits
            snap.totalUsage = credits.data.total_usage
            snap.balance = credits.data.total_credits - credits.data.total_usage
        } catch {
            // у ключа может не быть доступа к /credits — тогда обойдёмся данными ключа
        }

        let key = try await keyTask
        snap.keyLabel = key.data.label
        snap.usageToday = key.data.usage_daily
        snap.usageWeek = key.data.usage_weekly
        snap.usageMonth = key.data.usage_monthly

        if snap.balance == nil, let remaining = key.data.limit_remaining {
            snap.balance = remaining
        }
        return snap
    }

    private static func fetch<T: Decodable>(_ type: T.Type, path: String, apiKey: String) async throws -> T {
        guard let url = URL(string: "https://openrouter.ai/" + path) else {
            throw ORAPIError(status: -1, detail: "неверный URL")
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("OpenRW Widget", forHTTPHeaderField: "X-Title")
        request.setValue("openrw-widget/1.0 (macOS)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw ORAPIError(status: -1, detail: "пустой ответ")
            }
            guard (200..<300).contains(http.statusCode) else {
                let body = String(data: data, encoding: .utf8)?.prefix(120) ?? ""
                throw ORAPIError(status: http.statusCode, detail: String(body))
            }
            return try JSONDecoder().decode(T.self, from: data)
        } catch let error as ORAPIError {
            throw error
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost: throw ORAPIError(status: -1, detail: "нет сети")
            case .timedOut: throw ORAPIError(status: -1, detail: "таймаут")
            default: throw ORAPIError(status: -1, detail: "сеть: \(error.code.rawValue)")
            }
        }
    }
}

// MARK: - Тема и форматирование

enum Theme {
    static let green = NSColor(srgbRed: 0.24, green: 0.85, blue: 0.60, alpha: 1)
    static let amber = NSColor(srgbRed: 1.00, green: 0.72, blue: 0.30, alpha: 1)
    static let red   = NSColor(srgbRed: 1.00, green: 0.38, blue: 0.35, alpha: 1)
    static let grey  = NSColor(srgbRed: 0.52, green: 0.60, blue: 0.68, alpha: 1)

    static func accent(for balance: Double?) -> NSColor {
        guard let value = balance else { return grey }
        if value < 1 { return red }
        if value < 5 { return amber }
        return green
    }
}

enum Fmt {
    static let money: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.locale = Locale(identifier: "en_US")
        f.currencyCode = "USD"
        f.currencySymbol = "$"
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
        return f
    }()

    static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    static func usd(_ value: Double) -> String {
        money.string(from: NSNumber(value: value)) ?? String(format: "$%.2f", value)
    }
}

// MARK: - Вспомогательные виды

/// Пропускает мышь сквозь себя — перетаскивать можно с любого места карточки.
final class PassthroughLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class PassthroughImage: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class Dot: NSView {
    override var isFlipped: Bool { true }
    var color: NSColor = Theme.green { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)).fill()
    }
}

final class ProgressBar: NSView {
    override var isFlipped: Bool { true }
    var fraction: Double = 0 { didSet { needsDisplay = true } }
    var color: NSColor = Theme.green { didSet { needsDisplay = true } }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let h = bounds.height
        let radius = h / 2

        NSColor.white.withAlphaComponent(0.09).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()

        let clamped = max(0, min(1, fraction))
        let width = clamped * bounds.width
        guard width > h * 0.6 else { return }

        let fillRect = NSRect(x: 0, y: 0, width: width, height: h)
        let fill = NSBezierPath(roundedRect: fillRect, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        fill.addClip()
        let gradient = NSGradient(colors: [
            color.withAlphaComponent(0.55),
            color
        ])
        gradient?.draw(in: fillRect, angle: 0)
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Точка статуса. При наведении превращается в кнопку «обновить»,
/// во время загрузки пульсирует.
final class StatusButton: NSView {
    override var isFlipped: Bool { true }

    var dotColor: NSColor = Theme.green { didSet { needsDisplay = true } }
    var isLoading = false { didSet { needsDisplay = true; updatePulse() } }
    var isHovered = false { didSet { needsDisplay = true } }
    var onTap: (() -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        if isHovered || isLoading {
            let circle = bounds.insetBy(dx: 1, dy: 1)
            NSColor.white.withAlphaComponent(isHovered ? 0.13 : 0.05).setFill()
            NSBezierPath(ovalIn: circle).fill()
            drawGlyph(in: circle)
            return
        }

        let d: CGFloat = 7
        let rect = NSRect(
            x: (bounds.width - d) / 2,
            y: (bounds.height - d) / 2,
            width: d,
            height: d
        )
        dotColor.setFill()
        NSBezierPath(ovalIn: rect).fill()
    }

    private func drawGlyph(in rect: NSRect) {
        let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor.white.withAlphaComponent(0.9)]))
        guard let symbol = NSImage(systemSymbolName: "arrow.trianglehead.2.clockwise.rotate.90",
                                   accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return }
        let size = symbol.size
        let target = NSRect(
            x: rect.midX - size.width / 2,
            y: rect.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
        symbol.draw(in: target)
    }

    private func updatePulse() {
        guard let layer else { return }
        layer.removeAnimation(forKey: "pulse")
        guard isLoading else {
            layer.opacity = 1
            return
        }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 1.0
        animation.toValue = 0.25
        animation.duration = 0.75
        animation.autoreverses = true
        animation.repeatCount = .infinity
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(animation, forKey: "pulse")
    }

    override func mouseDown(with event: NSEvent) {
        onTap?()
    }
}

// MARK: - Карточка

final class WidgetView: NSView {
    override var isFlipped: Bool { true }

    static let cardSize = NSSize(width: 330, height: 186)
    static let shadowInset: CGFloat = 22
    static let windowSize = NSSize(
        width: cardSize.width + shadowInset * 2,
        height: cardSize.height + shadowInset * 2
    )

    var onRefresh: (() -> Void)?
    var onContextMenu: ((NSEvent) -> Void)?
    var balanceText: String { balance.stringValue }

    private let avatar = PassthroughImage()
    private let title = PassthroughLabel(labelWithString: "OPENROUTER")
    private let balance = PassthroughLabel(labelWithString: "—")
    private let today = PassthroughLabel(labelWithString: "")
    private let month = PassthroughLabel(labelWithString: "")
    private let percent = PassthroughLabel(labelWithString: "")
    private let updated = PassthroughLabel(labelWithString: "")
    private let progress = ProgressBar()
    private let status = StatusButton()

    private var cardRect: NSRect = .zero
    private var hovered = false
    private var accent = Theme.green
    private var tracking: NSTrackingArea?
    private let glowLayer = CAGradientLayer()
    private var animatesUpdates = true

    // перетаскивание
    private var dragMouseAnchor: NSPoint?
    private var dragWindowAnchor: NSPoint?
    private var isDragging = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setup()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Настройка

    private func setup() {
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.42
        layer?.shadowRadius = 22
        layer?.shadowOffset = CGSize(width: 0, height: 10)

        glowLayer.type = .radial
        glowLayer.startPoint = CGPoint(x: 1.02, y: 0.98)
        glowLayer.endPoint = CGPoint(x: 0.34, y: 0.28)
        glowLayer.cornerRadius = 26
        glowLayer.masksToBounds = true
        layer?.addSublayer(glowLayer)

        avatar.imageScaling = .scaleProportionallyUpOrDown
        avatar.wantsLayer = true
        avatar.layer?.cornerRadius = 5
        avatar.layer?.masksToBounds = true
        if let icon = Self.AppIcon() { avatar.image = icon }

        title.attributedStringValue = NSAttributedString(
            string: "OPENROUTER",
            attributes: [
                .font: NSFont.systemFont(ofSize: 9.5, weight: .semibold),
                .foregroundColor: NSColor.white.withAlphaComponent(0.48),
                .kern: 1.7
            ]
        )

        balance.font = Self.numberFont(46)
        balance.textColor = .white
        balance.lineBreakMode = .byClipping

        for label in [today, month] {
            label.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
            label.textColor = NSColor.white.withAlphaComponent(0.72)
            label.lineBreakMode = .byTruncatingTail
        }
        month.alignment = .right

        for label in [percent, updated] {
            label.font = NSFont.systemFont(ofSize: 10, weight: .regular)
            label.textColor = NSColor.white.withAlphaComponent(0.42)
            label.lineBreakMode = .byTruncatingTail
        }
        updated.alignment = .right

        status.onTap = { [weak self] in self?.onRefresh?() }

        [avatar, title, balance, today, month, percent, updated, progress, status].forEach(addSubview)
    }

    static func numberFont(_ size: CGFloat) -> NSFont {
        let base = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
        let descriptor = base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
        return NSFont(descriptor: descriptor, size: size) ?? base
    }

    static func AppIcon() -> NSImage? {
        if let path = Bundle.main.path(forResource: "AppIcon", ofType: "icns"),
           let image = NSImage(contentsOfFile: path) {
            return image
        }
        return NSImage(named: "AppIcon")
    }

    // MARK: Раскладка

    override func layout() {
        super.layout()
        cardRect = bounds.insetBy(dx: Self.shadowInset, dy: Self.shadowInset)

        let x = cardRect.minX
        let y = cardRect.minY
        let w = cardRect.width

        avatar.frame = NSRect(x: x + 22, y: y + 18, width: 18, height: 18)
        title.frame = NSRect(x: x + 48, y: y + 20, width: 180, height: 13)
        status.frame = NSRect(x: x + w - 46, y: y + 14, width: 24, height: 24)

        balance.frame = NSRect(x: x + 21, y: y + 41, width: w - 42, height: 58)
        progress.frame = NSRect(x: x + 22, y: y + 106, width: w - 44, height: 6)

        today.frame = NSRect(x: x + 22, y: y + 120, width: 170, height: 15)
        month.frame = NSRect(x: x + w - 192, y: y + 120, width: 170, height: 15)

        percent.frame = NSRect(x: x + 22, y: y + 150, width: 210, height: 12)
        updated.frame = NSRect(x: x + w - 232, y: y + 150, width: 210, height: 12)

        layer?.shadowPath = CGPath(
            roundedRect: cardRect,
            cornerWidth: 26,
            cornerHeight: 26,
            transform: nil
        )
        glowLayer.frame = cardRect
        updateGlow()
    }

    private func updateGlow() {
        glowLayer.colors = [
            accent.withAlphaComponent(hovered ? 0.22 : 0.13).cgColor,
            accent.withAlphaComponent(0.0).cgColor
        ]
        glowLayer.locations = [0, 1]
    }

    // MARK: Рисование карточки

    override func draw(_ dirtyRect: NSRect) {
        let radius: CGFloat = 26
        let card = NSBezierPath(roundedRect: cardRect, xRadius: radius, yRadius: radius)

        NSGraphicsContext.saveGraphicsState()
        card.addClip()

        // основа
        let base = NSGradient(colors: [
            NSColor(srgbRed: 0.125, green: 0.157, blue: 0.196, alpha: 0.985),
            NSColor(srgbRed: 0.043, green: 0.059, blue: 0.075, alpha: 0.99)
        ])
        base?.draw(in: cardRect, angle: -90)

        // верхний блик
        let glare = NSGradient(
            colors: [
                NSColor.white.withAlphaComponent(0.075),
                NSColor.white.withAlphaComponent(0.012),
                NSColor.white.withAlphaComponent(0.0)
            ],
            atLocations: [0.0, 0.42, 0.85],
            colorSpace: .sRGB
        )
        glare?.draw(in: cardRect, angle: -90)

        NSGraphicsContext.restoreGraphicsState()

        // рамка
        let borderAlpha: CGFloat = hovered ? 0.22 : 0.10
        NSColor.white.withAlphaComponent(borderAlpha).setStroke()
        let border = NSBezierPath(roundedRect: cardRect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        border.lineWidth = 1
        border.stroke()
    }

    // MARK: Состояния

    func showLoading() {
        status.isLoading = true
        updated.stringValue = "обновление…"
    }

    func setAnimationsEnabled(_ enabled: Bool) {
        animatesUpdates = enabled
    }

    /// Только для превью/отладки: включает состояние наведения.
    func previewHover(_ on: Bool) {
        setHovered(on)
    }

    func showNeedsKey() {
        status.isLoading = false
        status.dotColor = Theme.amber
        balance.font = NSFont.systemFont(ofSize: 24, weight: .semibold)
        balance.stringValue = "нужен ключ"
        today.stringValue = ""
        month.stringValue = ""
        percent.stringValue = ""
        progress.fraction = 0
        updated.stringValue = "правый клик → config.json"
    }

    func apply(_ snapshot: Snapshot) {
        status.isLoading = false
        let color = Theme.accent(for: snapshot.balance)
        accent = color
        status.dotColor = color
        updateGlow()
        balance.textColor = .white
        balance.font = Self.numberFont(46)

        if let value = snapshot.balance {
            balance.stringValue = Fmt.usd(value)
        } else {
            balance.stringValue = "—"
        }

        today.stringValue = snapshot.usageToday.map { "сегодня \(Fmt.usd($0))" } ?? ""
        month.stringValue = snapshot.usageMonth.map { "за месяц \(Fmt.usd($0))" } ?? ""

        if let balanceValue = snapshot.balance, let credits = snapshot.totalCredits, credits > 0 {
            let fraction = max(0, min(1, balanceValue / credits))
            progress.fraction = fraction
            progress.color = color
            percent.stringValue = "осталось \(Int((fraction * 100).rounded()))% из \(Fmt.usd(credits))"
        } else {
            progress.fraction = 0
            percent.stringValue = ""
        }

        updated.stringValue = "обновлено \(Fmt.clock.string(from: snapshot.fetchedAt))"
        needsDisplay = true
        updateGlow()

        // мягкое появление цифры
        guard animatesUpdates else {
            balance.alphaValue = 1
            return
        }
        balance.alphaValue = 0.25
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.32
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            balance.animator().alphaValue = 1
        }

        var tip: [String] = []
        if let c = snapshot.totalCredits { tip.append("Пополнено: \(Fmt.usd(c))") }
        if let u = snapshot.totalUsage { tip.append("Потрачено: \(Fmt.usd(u))") }
        if let w = snapshot.usageWeek { tip.append("за неделю: \(Fmt.usd(w))") }
        if let label = snapshot.keyLabel, !label.isEmpty { tip.append("ключ: \(label)") }
        toolTip = tip.isEmpty ? nil : tip.joined(separator: "\n")
    }

    func apply(error: Error) {
        status.isLoading = false
        status.dotColor = Theme.red
        accent = Theme.red
        progress.color = Theme.red
        updateGlow()
        balance.font = Self.numberFont(46)
        balance.textColor = NSColor.white.withAlphaComponent(0.35)
        today.stringValue = error.localizedDescription
        month.stringValue = ""
        percent.stringValue = ""
        updated.stringValue = "нет данных · \(Fmt.clock.string(from: Date()))"
        needsDisplay = true
    }

    // MARK: Наведение

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: cardRect,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        setHovered(true)
    }

    override func mouseExited(with event: NSEvent) {
        setHovered(false)
    }

    private func setHovered(_ value: Bool) {
        guard hovered != value else { return }
        hovered = value
        status.isHovered = value
        needsDisplay = true
        updateGlow()

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.allowsImplicitAnimation = true
            layer?.shadowOpacity = value ? 0.6 : 0.42
            layer?.shadowRadius = value ? 30 : 22
        }
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        addCursorRect(cardRect, cursor: .pointingHand)
    }

    // MARK: Мышь

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard cardRect.contains(point) else { return nil }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        dragMouseAnchor = NSEvent.mouseLocation
        dragWindowAnchor = window?.frame.origin
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let mouseAnchor = dragMouseAnchor,
              let windowAnchor = dragWindowAnchor,
              let window else { return }
        let current = NSEvent.mouseLocation
        let dx = current.x - mouseAnchor.x
        let dy = current.y - mouseAnchor.y
        if !isDragging, hypot(dx, dy) < 3 { return }
        isDragging = true
        window.setFrameOrigin(NSPoint(x: windowAnchor.x + dx, y: windowAnchor.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            dragMouseAnchor = nil
            dragWindowAnchor = nil
            isDragging = false
        }
        guard !isDragging, event.clickCount == 1 else { return }
        onRefresh?()
    }

    override func rightMouseDown(with event: NSEvent) {
        onContextMenu?(event)
    }
}

// MARK: - Автозапуск

enum LoginItem {
    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/com.openrw.widget.plist")
    }

    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    static func enable() {
        let fm = FileManager.default
        try? fm.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let executable = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let plist: [String: Any] = [
            "Label": "com.openrw.widget",
            "ProgramArguments": [executable],
            "RunAtLoad": true,
            "KeepAlive": false,
            "ProcessType": "Interactive",
            "LimitLoadToSessionType": "Aqua"
        ]
        if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
            try? data.write(to: plistURL, options: .atomic)
        }
    }

    static func disable() {
        try? FileManager.default.removeItem(at: plistURL)
        runLaunchctl(["bootout", "gui/\(getuid())/com.openrw.widget"])
    }

    private static func runLaunchctl(_ args: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = args
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }
}

// MARK: - Приложение

final class WidgetWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: WidgetWindow!
    private var view: WidgetView!
    private var timer: Timer?
    private var retryTimer: Timer?
    private var isRefreshing = false

    private var windowSize: NSSize { WidgetView.windowSize }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        // единственный экземпляр
        if let bundleID = Bundle.main.bundleIdentifier {
            let myPID = ProcessInfo.processInfo.processIdentifier
            let earlier = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .contains { $0.processIdentifier != myPID && $0.processIdentifier < myPID }
            if earlier {
                NSApp.terminate(nil)
                return
            }
        }

        ConfigStore.shared.ensureFiles()

        let origin = savedOrigin() ?? defaultOrigin()
        window = WidgetWindow(
            contentRect: NSRect(origin: origin, size: windowSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false                       // тень рисует сама карточка
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        window.delegate = self

        view = WidgetView(frame: NSRect(origin: .zero, size: windowSize))
        view.autoresizingMask = [.width, .height]
        view.onRefresh = { [weak self] in self?.refresh(manual: true) }
        view.onContextMenu = { [weak self] event in self?.showMenu(event) }
        window.contentView = view

        ConfigStore.shared.reload()
        applyWindowLevel()
        window.orderFrontRegardless()
        view.updateTrackingAreas()

        startTimer()
        refresh()

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(systemDidWake),
            name: NSWorkspace.didWakeNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Обычный уровень минус один: окно всегда под окнами приложений,
    /// но выше рабочего стола и полностью интерактивно.
    private func applyWindowLevel() {
        let cfg = ConfigStore.shared.reload()
        if cfg.alwaysOnTop {
            window.level = .floating
        } else {
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.normalWindow)) - 1)
        }
        window.sharingType = cfg.hideFromScreenCapture ? .none : .readOnly
    }

    // MARK: Позиция

    private func defaultOrigin() -> NSPoint {
        guard let screen = NSScreen.main else { return NSPoint(x: 80, y: 80) }
        let vf = screen.visibleFrame
        return NSPoint(
            x: vf.maxX - windowSize.width + WidgetView.shadowInset - 12,
            y: vf.maxY - windowSize.height + WidgetView.shadowInset - 12
        )
    }

    private func savedOrigin() -> NSPoint? {
        guard let dict = UserDefaults.standard.dictionary(forKey: "windowOrigin"),
              let x = dict["x"] as? Double, let y = dict["y"] as? Double else { return nil }
        let point = NSPoint(x: x, y: y)
        let visible = NSScreen.screens.contains {
            $0.visibleFrame.intersects(NSRect(origin: point, size: windowSize))
        }
        return visible ? point : nil
    }

    func windowDidMove(_ notification: Notification) {
        let origin = window.frame.origin
        UserDefaults.standard.set(["x": origin.x, "y": origin.y], forKey: "windowOrigin")
    }

    @objc private func screensChanged() {
        guard let screen = NSScreen.main else { return }
        var frame = window.frame
        let vf = screen.visibleFrame
        frame.origin.x = min(max(frame.origin.x, vf.minX + 8), vf.maxX - frame.width - 8)
        frame.origin.y = min(max(frame.origin.y, vf.minY + 8), vf.maxY - frame.height - 8)
        window.setFrame(frame, display: true)
    }

    @objc private func systemDidWake() {
        refresh()
    }

    // MARK: Обновление

    private func startTimer() {
        timer?.invalidate()
        let cfg = ConfigStore.shared.reload()
        timer = Timer.scheduledTimer(withTimeInterval: cfg.refreshSeconds, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        if let timer { RunLoop.main.add(timer, forMode: .common) }
    }

    func refresh(manual: Bool = false) {
        guard !isRefreshing else { return }
        let cfg = ConfigStore.shared.reload()

        guard !cfg.apiKey.isEmpty else {
            view.showNeedsKey()
            return
        }

        isRefreshing = true
        retryTimer?.invalidate()
        if manual { view.showLoading() }
        let apiKey = cfg.apiKey

        Task {
            do {
                let snapshot = try await ORAPI.snapshot(apiKey: apiKey)
                await MainActor.run {
                    self.view.apply(snapshot)
                    self.isRefreshing = false
                }
            } catch {
                await MainActor.run {
                    self.view.apply(error: error)
                    self.isRefreshing = false
                    self.scheduleRetry()
                }
            }
        }
    }

    private func scheduleRetry() {
        retryTimer?.invalidate()
        retryTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: false) { [weak self] _ in
            self?.refresh()
        }
    }

    // MARK: Меню

    private func showMenu(_ event: NSEvent) {
        let menu = NSMenu()

        let refreshItem = NSMenuItem(title: "Обновить", action: #selector(menuRefresh), keyEquivalent: "")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let copyItem = NSMenuItem(title: "Скопировать баланс", action: #selector(menuCopyBalance), keyEquivalent: "")
        copyItem.target = self
        menu.addItem(copyItem)

        menu.addItem(.separator())

        let onTopItem = NSMenuItem(title: "Поверх всех окон", action: #selector(menuToggleOnTop), keyEquivalent: "")
        onTopItem.target = self
        onTopItem.state = ConfigStore.shared.config.alwaysOnTop ? .on : .off
        menu.addItem(onTopItem)

        let privacyItem = NSMenuItem(title: "Скрывать при записи экрана", action: #selector(menuTogglePrivacy), keyEquivalent: "")
        privacyItem.target = self
        privacyItem.state = ConfigStore.shared.config.hideFromScreenCapture ? .on : .off
        menu.addItem(privacyItem)

        let loginItem = NSMenuItem(title: "Запускать при входе", action: #selector(menuToggleLogin), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = LoginItem.isEnabled ? .on : .off
        menu.addItem(loginItem)

        let resetItem = NSMenuItem(title: "Вернуть на место", action: #selector(menuResetPosition), keyEquivalent: "")
        resetItem.target = self
        menu.addItem(resetItem)

        let configItem = NSMenuItem(title: "Открыть config.json", action: #selector(menuOpenConfig), keyEquivalent: "")
        configItem.target = self
        menu.addItem(configItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Завершить", action: #selector(menuQuit), keyEquivalent: "")
        quitItem.target = self
        menu.addItem(quitItem)

        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    @objc private func menuRefresh() { refresh(manual: true) }

    @objc private func menuCopyBalance() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(view.balanceText, forType: .string)
    }

    @objc private func menuOpenConfig() {
        ConfigStore.shared.ensureFiles()
        NSWorkspace.shared.open(ConfigStore.shared.configURL)
    }

    @objc private func menuToggleLogin() {
        if LoginItem.isEnabled { LoginItem.disable() } else { LoginItem.enable() }
    }

    @objc private func menuToggleOnTop() {
        let value = !ConfigStore.shared.reload().alwaysOnTop
        ConfigStore.shared.update { $0["alwaysOnTop"] = value }
        applyWindowLevel()
    }

    @objc private func menuTogglePrivacy() {
        let value = !ConfigStore.shared.reload().hideFromScreenCapture
        ConfigStore.shared.update { $0["hideFromScreenCapture"] = value }
        applyWindowLevel()
    }

    @objc private func menuResetPosition() {
        window.setFrameOrigin(defaultOrigin())
        windowDidMove(Notification(name: NSWindow.didMoveNotification, object: window))
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }
}

// MARK: - CLI

if CommandLine.arguments.contains("--dump") {
    let cfg = ConfigStore.shared.reload()
    let semaphore = DispatchSemaphore(value: 0)
    var code: Int32 = 1
    Task {
        do {
            let s = try await ORAPI.snapshot(apiKey: cfg.apiKey)
            let bal = s.balance.map { String(format: "%.2f", $0) } ?? "nil"
            let today = s.usageToday.map { String(format: "%.2f", $0) } ?? "nil"
            let week = s.usageWeek.map { String(format: "%.2f", $0) } ?? "nil"
            let credits = s.totalCredits.map { String(format: "%.2f", $0) } ?? "nil"
            let used = s.totalUsage.map { String(format: "%.2f", $0) } ?? "nil"
            print("balance=\(bal) today=\(today) week=\(week) credits=\(credits) used=\(used)")
            code = 0
        } catch {
            print("error: \(error.localizedDescription)")
        }
        semaphore.signal()
    }
    semaphore.wait()
    exit(code)
}

if let renderIndex = CommandLine.arguments.firstIndex(of: "--render"),
   renderIndex + 1 < CommandLine.arguments.count {
    let outputPath = CommandLine.arguments[renderIndex + 1]
    let scale: CGFloat = 2
    let size = WidgetView.windowSize

    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(size.width * scale),
        pixelsHigh: Int(size.height * scale),
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!

    NSGraphicsContext.saveGraphicsState()
    if let context = NSGraphicsContext(bitmapImageRep: rep) {
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: scale, y: scale)

        let backdrop = NSRect(origin: .zero, size: size)
        let wallpaper = NSGradient(colors: [
            NSColor(srgbRed: 0.10, green: 0.13, blue: 0.20, alpha: 1),
            NSColor(srgbRed: 0.05, green: 0.07, blue: 0.11, alpha: 1)
        ])
        NSBezierPath(rect: backdrop).addClip()
        wallpaper?.draw(in: backdrop, angle: -70)

        let view = WidgetView(frame: backdrop)
        view.appearance = NSAppearance(named: .darkAqua)
        view.layoutSubtreeIfNeeded()

        var sample = Snapshot()
        sample.balance = 18.40
        sample.totalCredits = 70
        sample.totalUsage = 51.60
        sample.usageToday = 0.63
        sample.usageMonth = 4.23
        sample.usageWeek = 2.76
        sample.keyLabel = "sk-or-v1-…c99a0"
        view.setAnimationsEnabled(false)
        view.apply(sample)
        if CommandLine.arguments.contains("--hover") {
            view.previewHover(true)
        }

        view.bitmapImageRepForCachingDisplay(in: backdrop).map { cacheRep in
            view.cacheDisplay(in: backdrop, to: cacheRep)
            context.cgContext.draw(cacheRep.cgImage!, in: backdrop)
        }
    }
    NSGraphicsContext.restoreGraphicsState()

    if let data = rep.representation(using: .png, properties: [:]) {
        try? data.write(to: URL(fileURLWithPath: outputPath))
        print("saved \(outputPath)")
        exit(0)
    }
    print("render failed")
    exit(1)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
