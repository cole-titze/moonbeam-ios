//
//  ColorThemes.swift
//  Moonbeam
//
//  Selectable color themes: an accent color, a light tint over the main
//  screens' background, and for holiday themes an optional particle
//  animation (snow, leaves, hearts, confetti...). The default theme, Moonbeam,
//  is a night sky with twinkling stars; Original keeps the plain blue look.
//  "Auto" picks the holiday theme that matches today's date.
//
//  Stored in UserDefaults to avoid a database schema change.
//

import UIKit

@objc enum ColorTheme: Int, CaseIterable {
    /// Raw value 0 (the unset default), so everyone who never picked a theme,
    /// or picked the old Default, gets Moonbeam.
    case moonbeam = 0
    case ocean = 1
    case forest = 2
    case sunset = 3
    case grape = 4
    case rose = 5
    case midnight = 6
    /// The plain blue look that used to be the default.
    case original = 7

    case autoHolidays = 100

    case newYear = 101
    case valentines = 102
    case stPatricks = 103
    case easter = 104
    case fourthOfJuly = 105
    case halloween = 106
    case thanksgiving = 107
    case christmas = 108
    case winter = 109

    static let colors: [ColorTheme] = [.original, .ocean, .forest, .sunset, .grape, .rose, .midnight]
    static let holidays: [ColorTheme] = [.newYear, .valentines, .stPatricks, .easter, .fourthOfJuly,
                                          .halloween, .thanksgiving, .christmas, .winter]

    /// Alternate app icon for this theme (VoidLink/AppIcons/Moonbeam-<suffix>.icon).
    var appIconSuffix: String? {
        switch self {
        case .moonbeam, .original, .autoHolidays: return nil
        case .ocean: return "Ocean"
        case .forest: return "Forest"
        case .sunset: return "Sunset"
        case .grape: return "Grape"
        case .rose: return "Rose"
        case .midnight: return "Midnight"
        case .newYear: return "NewYear"
        case .valentines: return "Valentines"
        case .stPatricks: return "StPatricks"
        case .easter: return "Easter"
        case .fourthOfJuly: return "FourthOfJuly"
        case .halloween: return "Halloween"
        case .thanksgiving: return "Thanksgiving"
        case .christmas: return "Christmas"
        case .winter: return "Winter"
        }
    }

    var name: String {
        switch self {
        case .moonbeam: return "Moonbeam"
        case .original: return "Original".localized
        case .ocean: return "Ocean".localized
        case .forest: return "Forest".localized
        case .sunset: return "Sunset".localized
        case .grape: return "Grape".localized
        case .rose: return "Rose".localized
        case .midnight: return "Midnight".localized
        case .autoHolidays: return "Auto Holidays".localized
        case .newYear: return "New Year".localized
        case .valentines: return "Valentine's Day".localized
        case .stPatricks: return "St. Patrick's Day".localized
        case .easter: return "Easter".localized
        case .fourthOfJuly: return "Fourth of July".localized
        case .halloween: return "Halloween".localized
        case .thanksgiving: return "Thanksgiving".localized
        case .christmas: return "Christmas".localized
        case .winter: return "Winter".localized
        }
    }
}

/// Particle animation drawn over the main screens.
enum ThemeParticleEffect {
    case snow, confetti, hearts, clovers, eggs, sparks, embers, leaves
    /// Stars that stay in place and fade in and out (drawn with layers, not the emitter).
    case stars
}

struct ThemeStyle {
    let accent: UIColor
    /// Mixed lightly into the main screens' background; nil keeps it unchanged.
    let backgroundTint: UIColor?
    let effect: ThemeParticleEffect?
    /// Colors for the particles.
    let particleColors: [UIColor]
    /// Light-mode overrides; nil uses the values above.
    var lightBackgroundTint: UIColor? = nil
    var lightParticleColors: [UIColor]? = nil
}

private func rgb(_ hex: UInt32) -> UIColor {
    UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

@objcMembers
class ColorThemeManager: NSObject {
    private static let themeKey = "colorTheme"
    private static let animationsKey = "colorThemeAnimations"
    private static let matchAppIconKey = "matchAppIconToTheme"

    /// The original accent (#0A84FF-ish) used by the Original theme.
    static let defaultAccent = UIColor(red: 0.0, green: 0.48, blue: 1.0, alpha: 1.0)

    /// What the user picked (may be .autoHolidays).
    static var selectedTheme: ColorTheme {
        get { ColorTheme(rawValue: UserDefaults.standard.integer(forKey: themeKey)) ?? .moonbeam }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: themeKey)
            themeDidChange()
        }
    }

    static var animationsEnabled: Bool {
        get { UserDefaults.standard.object(forKey: animationsKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: animationsKey)
            themeDidChange()
        }
    }

    /// Whether the home-screen icon follows the theme (on by default).
    static var matchAppIcon: Bool {
        get { UserDefaults.standard.object(forKey: matchAppIconKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: matchAppIconKey)
            applyAppIcon()
        }
    }

    private static var observingActivation = false

    /// Re-checks the icon whenever the app becomes active (switching only works
    /// while active, and Auto Holidays can change the theme between launches).
    static func startObservingAppActivation() {
#if os(iOS)
        guard !observingActivation else { return }
        observingActivation = true
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { _ in applyAppIcon() }
#endif
    }

    /// Switches the home-screen icon to match the active theme. iOS shows its
    /// own "You have changed the icon" alert, so only switch when it differs.
    /// The Dev app keeps its DEV-badged icon.
    static func applyAppIcon() {
#if os(iOS)
        let apply = {
            let app = UIApplication.shared
            guard app.supportsAlternateIcons, app.applicationState == .active,
                  !(Bundle.main.bundleIdentifier ?? "").hasSuffix(".dev") else { return }
            let wanted = matchAppIcon ? activeTheme.appIconSuffix.map { "Moonbeam-" + $0 } : nil
            guard app.alternateIconName != wanted else { return }
            app.setAlternateIconName(wanted) { error in
                if let error { NSLog("App icon change failed: \(error.localizedDescription)") }
            }
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
#endif
    }

    /// The theme in effect now (resolves Auto to today's holiday, or Moonbeam).
    static var activeTheme: ColorTheme {
        let selected = selectedTheme
        guard selected == .autoHolidays else { return selected }
        return holiday(on: Date()) ?? .moonbeam
    }

    static var style: ThemeStyle { style(for: activeTheme) }

    @objc static var accentColor: UIColor { style.accent }

    /// Applies the theme's tint to a background color (unchanged for Original).
    @objc static func tintedBackground(_ base: UIColor, dark: Bool) -> UIColor {
        let style = self.style
        guard let tint = dark ? style.backgroundTint : (style.lightBackgroundTint ?? style.backgroundTint) else { return base }
        return mix(base, tint, ratio: dark ? 0.16 : 0.10)
    }

    /// Re-tints windows and tells the UI to redraw with the new colors.
    static func themeDidChange() {
        let apply = {
            applyWindowTint()
            applyAppIcon()
            NotificationCenter.default.post(name: Notification.Name(ThemeManager.ThemeDidChangeNotification), object: nil)
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    /// Sets every window's tint to the theme accent (system controls follow it).
    static func applyWindowTint() {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        for window in windows { window.tintColor = accentColor }
    }

    static func style(for theme: ColorTheme) -> ThemeStyle {
        switch theme {
        case .moonbeam:
            // Moonlight blue on a deep navy night sky; in light mode a faint
            // lavender sky with soft indigo and gold stars.
            return ThemeStyle(accent: rgb(0x5A78F0), backgroundTint: rgb(0x3A4BA8), effect: .stars,
                              particleColors: [rgb(0xFFFFFF), rgb(0xCFE0FF), rgb(0xFFF1C9)],
                              lightBackgroundTint: rgb(0xB8B0F0),
                              lightParticleColors: [rgb(0x5A60C8), rgb(0x7B6FD6), rgb(0xD4A94A)])
        case .original, .autoHolidays:
            return ThemeStyle(accent: defaultAccent, backgroundTint: nil, effect: nil, particleColors: [])
        case .ocean:
            return ThemeStyle(accent: rgb(0x0FA3B1), backgroundTint: rgb(0x0FA3B1), effect: nil, particleColors: [])
        case .forest:
            return ThemeStyle(accent: rgb(0x2E9E5B), backgroundTint: rgb(0x2E9E5B), effect: nil, particleColors: [])
        case .sunset:
            return ThemeStyle(accent: rgb(0xF2703A), backgroundTint: rgb(0xF2703A), effect: nil, particleColors: [])
        case .grape:
            return ThemeStyle(accent: rgb(0x8E5BE8), backgroundTint: rgb(0x8E5BE8), effect: nil, particleColors: [])
        case .rose:
            return ThemeStyle(accent: rgb(0xE5487F), backgroundTint: rgb(0xE5487F), effect: nil, particleColors: [])
        case .midnight:
            return ThemeStyle(accent: rgb(0x5865F2), backgroundTint: rgb(0x1E2A78), effect: nil, particleColors: [])
        case .newYear:
            return ThemeStyle(accent: rgb(0xD4A017), backgroundTint: rgb(0xD4A017), effect: .confetti,
                              particleColors: [rgb(0xF5C542), rgb(0xFFFFFF), rgb(0xC0C0C0), rgb(0xE5487F), rgb(0x3BA7F5)])
        case .valentines:
            return ThemeStyle(accent: rgb(0xE0245E), backgroundTint: rgb(0xF06292), effect: .hearts,
                              particleColors: [rgb(0xE0245E), rgb(0xF48FB1), rgb(0xFF5C8A)])
        case .stPatricks:
            return ThemeStyle(accent: rgb(0x16A34A), backgroundTint: rgb(0x16A34A), effect: .clovers,
                              particleColors: [rgb(0x16A34A), rgb(0x4ADE80), rgb(0xD4A017)])
        case .easter:
            return ThemeStyle(accent: rgb(0x9B7FE6), backgroundTint: rgb(0xC4B5FD), effect: .eggs,
                              particleColors: [rgb(0xC4B5FD), rgb(0xFBCFE8), rgb(0xA7F3D0), rgb(0xFDE68A), rgb(0xBAE6FD)])
        case .fourthOfJuly:
            return ThemeStyle(accent: rgb(0xD62839), backgroundTint: rgb(0x1D4ED8), effect: .sparks,
                              particleColors: [rgb(0xD62839), rgb(0xFFFFFF), rgb(0x2563EB)])
        case .halloween:
            return ThemeStyle(accent: rgb(0xF97316), backgroundTint: rgb(0x7C3AED), effect: .embers,
                              particleColors: [rgb(0xF97316), rgb(0xFB923C), rgb(0xA855F7)])
        case .thanksgiving:
            return ThemeStyle(accent: rgb(0xC2410C), backgroundTint: rgb(0xB45309), effect: .leaves,
                              particleColors: [rgb(0xC2410C), rgb(0xD97706), rgb(0xB91C1C), rgb(0xCA8A04)])
        case .christmas:
            return ThemeStyle(accent: rgb(0xC62828), backgroundTint: rgb(0x1B5E20), effect: .snow,
                              particleColors: [rgb(0xFFFFFF)])
        case .winter:
            return ThemeStyle(accent: rgb(0x38BDF8), backgroundTint: rgb(0x7DD3FC), effect: .snow,
                              particleColors: [rgb(0xFFFFFF), rgb(0xE0F2FE)])
        }
    }

    // MARK: - Holiday dates

    /// The holiday theme for a date, or nil outside every holiday window.
    static func holiday(on date: Date) -> ColorTheme? {
        let calendar = Calendar(identifier: .gregorian)
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return nil }
        let md = month * 100 + day

        if md >= 1231 || md <= 102 { return .newYear }
        if (207...214).contains(md) { return .valentines }
        if (310...317).contains(md) { return .stPatricks }
        if let easter = easterSunday(year: year, calendar: calendar),
           let start = calendar.date(byAdding: .day, value: -7, to: easter),
           let end = calendar.date(byAdding: .day, value: 1, to: easter),
           date >= start && date < end { return .easter }
        if (701...705).contains(md) { return .fourthOfJuly }
        if (1017...1031).contains(md) { return .halloween }
        if let thanksgiving = thanksgivingDay(year: year, calendar: calendar),
           let start = calendar.date(byAdding: .day, value: -7, to: thanksgiving),
           let end = calendar.date(byAdding: .day, value: 1, to: thanksgiving),
           date >= start && date < end { return .thanksgiving }
        // Christmas runs from Black Friday (the day after Thanksgiving) through Dec 26.
        if let thanksgiving = thanksgivingDay(year: year, calendar: calendar),
           let blackFriday = calendar.date(byAdding: .day, value: 1, to: thanksgiving),
           date >= blackFriday && md <= 1226 { return .christmas }
        if (1227...1230).contains(md) || (103...206).contains(md) { return .winter }
        return nil
    }

    // Anonymous Gregorian algorithm.
    static func easterSunday(year: Int, calendar: Calendar) -> Date? {
        let a = year % 19, b = year / 100, c = year % 100
        let d = b / 4, e = b % 4, f = (b + 8) / 25, g = (b - f + 1) / 3
        let h = (19 * a + b - d - g + 15) % 30
        let i = c / 4, k = c % 4
        let l = (32 + 2 * e + 2 * i - h - k) % 7
        let m = (a + 11 * h + 22 * l) / 451
        let month = (h + l - 7 * m + 114) / 31
        let day = ((h + l - 7 * m + 114) % 31) + 1
        return calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    // US Thanksgiving: fourth Thursday of November.
    static func thanksgivingDay(year: Int, calendar: Calendar) -> Date? {
        calendar.date(from: DateComponents(year: year, month: 11, weekday: 5, weekdayOrdinal: 4))
    }

    private static func mix(_ a: UIColor, _ b: UIColor, ratio: CGFloat) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        a.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        b.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(red: r1 + (r2 - r1) * ratio, green: g1 + (g2 - g1) * ratio,
                       blue: b1 + (b2 - b1) * ratio, alpha: a1)
    }
}

// MARK: - Particle overlay

/// Non-interactive overlay that draws the active theme's particle animation.
/// Stops when off screen, when animations are off, or with Reduce Motion.
@objc class ThemeEffectsView: UIView {
    private let emitter = CAEmitterLayer()
    private let starsLayer = CALayer()
    private var running = false
    private var configuredTheme: ColorTheme?
    /// Colors and size the current stars were laid out for.
    private var starsKey: String?
    private var starColors: [UIColor] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        layer.addSublayer(emitter)
        layer.addSublayer(starsLayer)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(refresh), name: Notification.Name(ThemeManager.ThemeDidChangeNotification), object: nil)
#if os(iOS)
        center.addObserver(self, selector: #selector(refresh), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
#endif
        center.addObserver(self, selector: #selector(refresh), name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { NotificationCenter.default.removeObserver(self) }

    override func layoutSubviews() {
        super.layoutSubviews()
        emitter.frame = bounds
        updateEmitterGeometry()
        layoutStars()
    }

    /// Call when the screen appears/disappears.
    @objc func setActive(_ active: Bool) {
        running = active
        refresh()
    }

    @objc private func refresh() {
        let theme = ColorThemeManager.activeTheme
        let style = ColorThemeManager.style(for: theme)
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        guard running, ColorThemeManager.animationsEnabled, !reduceMotion, let effect = style.effect else {
            emitter.birthRate = 0
            emitter.emitterCells = nil
            configuredTheme = nil
            clearStars()
            return
        }
        if effect == .stars {
            emitter.birthRate = 0
            emitter.emitterCells = nil
            configuredTheme = nil
            let dark = ThemeManager.userInterfaceStyle() != .light
            starColors = dark ? style.particleColors : (style.lightParticleColors ?? style.particleColors)
            // Rebuild on every refresh: also restarts the animations after the app returns.
            starsKey = nil
            layoutStars()
            return
        }
        clearStars()
        if configuredTheme != theme {
            configuredTheme = theme
            emitter.emitterCells = cells(for: effect, colors: style.particleColors)
            currentEffect = effect
            updateEmitterGeometry()
        }
        emitter.birthRate = 1
    }

    private var currentEffect: ThemeParticleEffect?

    private func clearStars() {
        starsLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
        starsKey = nil
        starColors = []
    }

    /// Scatters stars over the view; each fades in and out on its own slow cycle.
    private func layoutStars() {
        guard !starColors.isEmpty, bounds.width > 0, bounds.height > 0 else { return }
        let dark = ThemeManager.userInterfaceStyle() != .light
        let key = "\(dark)-\(Int(bounds.width))x\(Int(bounds.height))"
        guard key != starsKey else { return }
        starsKey = key
        starsLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        starsLayer.frame = bounds
        let count = min(140, max(30, Int(bounds.width * bounds.height / 7000)))
        for index in 0..<count {
            let color = starColors[index % starColors.count]
            let sparkle = index % 9 == 0
            let size: CGFloat = sparkle ? .random(in: 9...13) : .random(in: 2...4.5)
            let star = CALayer()
            star.bounds = CGRect(x: 0, y: 0, width: size, height: size)
            star.position = CGPoint(x: .random(in: 0...bounds.width), y: .random(in: 0...bounds.height))
            star.contents = Self.starImage(color: color, sparkle: sparkle)?.cgImage
            star.opacity = 0
            // Fainter in light mode so the stars don't compete with the content.
            let peak = dark ? Float.random(in: 0.55...0.95) : Float.random(in: 0.3...0.55)
            let twinkle = CAKeyframeAnimation(keyPath: "opacity")
            twinkle.values = [peak * 0.1, peak, peak * 0.1]
            twinkle.keyTimes = [0, 0.5, 1]
            twinkle.duration = .random(in: 2.5...6)
            twinkle.timeOffset = .random(in: 0...twinkle.duration)
            twinkle.repeatCount = .infinity
            twinkle.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            twinkle.isRemovedOnCompletion = false
            star.add(twinkle, forKey: "twinkle")
            starsLayer.addSublayer(star)
        }
        CATransaction.commit()
    }

    private static var starImages: [String: UIImage] = [:]

    /// A soft glowing dot, or (for a few bigger stars) a four-point sparkle.
    private static func starImage(color: UIColor, sparkle: Bool) -> UIImage? {
        let cacheKey = "\(sparkle)-\(color.description)"
        if let cached = starImages[cacheKey] { return cached }
        let size: CGFloat = 28
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
        let image = renderer.image { context in
            if sparkle,
               let symbol = UIImage(systemName: "sparkle", withConfiguration: UIImage.SymbolConfiguration(pointSize: size * 0.8))?
                .withTintColor(color, renderingMode: .alwaysOriginal) {
                symbol.draw(in: CGRect(x: (size - symbol.size.width) / 2, y: (size - symbol.size.height) / 2,
                                       width: symbol.size.width, height: symbol.size.height))
                return
            }
            let colors = [color.cgColor, color.withAlphaComponent(0.6).cgColor, color.withAlphaComponent(0).cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.35, 1]) {
                let center = CGPoint(x: size / 2, y: size / 2)
                context.cgContext.drawRadialGradient(gradient, startCenter: center, startRadius: 0,
                                                     endCenter: center, endRadius: size / 2, options: [])
            }
        }
        starImages[cacheKey] = image
        return image
    }

    private func updateEmitterGeometry() {
        guard let effect = currentEffect else { return }
        switch effect {
        case .embers:
            // Rise from the bottom edge.
            emitter.emitterPosition = CGPoint(x: bounds.midX, y: bounds.maxY + 10)
            emitter.emitterSize = CGSize(width: bounds.width, height: 1)
        default:
            // Fall from above the top edge.
            emitter.emitterPosition = CGPoint(x: bounds.midX, y: -20)
            emitter.emitterSize = CGSize(width: bounds.width * 1.2, height: 1)
        }
        emitter.emitterShape = .line
    }

    private func cells(for effect: ThemeParticleEffect, colors: [UIColor]) -> [CAEmitterCell] {
        let palette = colors.isEmpty ? [UIColor.white] : colors
        return palette.enumerated().map { index, color in
            let cell = CAEmitterCell()
            cell.contents = Self.image(for: effect, color: color, variant: index)?.cgImage
            let perColor = Float(palette.count)
            switch effect {
            case .snow:
                cell.birthRate = 4 / perColor
                cell.lifetime = 30
                cell.velocity = 35; cell.velocityRange = 15
                cell.yAcceleration = 3; cell.xAcceleration = 2
                cell.emissionLongitude = .pi; cell.emissionRange = .pi / 6
                cell.scale = 0.32; cell.scaleRange = 0.18
                cell.spinRange = 0.6
                cell.color = UIColor(white: 1, alpha: 0.8).cgColor; cell.alphaRange = 0.3
            case .confetti:
                cell.birthRate = 10 / perColor
                cell.lifetime = 10
                cell.velocity = 70; cell.velocityRange = 30
                cell.yAcceleration = 20
                cell.emissionLongitude = .pi; cell.emissionRange = .pi / 5
                cell.spin = 2; cell.spinRange = 4
                cell.scale = 0.6; cell.scaleRange = 0.3
            case .hearts, .clovers, .eggs:
                cell.birthRate = 3 / perColor
                cell.lifetime = 14
                cell.velocity = 35; cell.velocityRange = 15
                cell.yAcceleration = 4
                cell.emissionLongitude = .pi; cell.emissionRange = .pi / 8
                cell.spinRange = 0.8
                cell.scale = 0.55; cell.scaleRange = 0.25
                cell.alphaRange = 0.3
            case .leaves:
                cell.birthRate = 3 / perColor
                cell.lifetime = 14
                cell.velocity = 40; cell.velocityRange = 20
                cell.xAcceleration = 8; cell.yAcceleration = 6
                cell.emissionLongitude = .pi; cell.emissionRange = .pi / 6
                cell.spin = 0.8; cell.spinRange = 2
                cell.scale = 0.6; cell.scaleRange = 0.3
            case .sparks:
                // Red, white and blue stars drifting down, twinkling as they spin
                cell.birthRate = 5 / perColor
                cell.lifetime = 16
                cell.velocity = 45; cell.velocityRange = 20
                cell.yAcceleration = 5
                cell.emissionLongitude = .pi; cell.emissionRange = .pi / 6
                cell.spin = 0.6; cell.spinRange = 1.5
                cell.scale = 0.45; cell.scaleRange = 0.25
                cell.alphaRange = 0.4
            case .stars:
                // Drawn by starsLayer, never by the emitter.
                cell.birthRate = 0
            case .embers:
                cell.birthRate = 5 / perColor
                cell.lifetime = 20
                cell.velocity = 70; cell.velocityRange = 30
                cell.xAcceleration = 3; cell.yAcceleration = -3
                cell.emissionLongitude = -.pi / 2; cell.emissionRange = .pi / 6
                cell.scale = 0.4; cell.scaleRange = 0.25
                cell.alphaSpeed = -0.05
            }
            return cell
        }
    }

    // Particle shapes: SF Symbols where they fit, simple shapes otherwise.
    private static func image(for effect: ThemeParticleEffect, color: UIColor, variant: Int) -> UIImage? {
        let size: CGFloat = 28
        let symbol: String?
        switch effect {
        case .snow: symbol = "snowflake"
        case .hearts: symbol = "heart.fill"
        case .clovers: symbol = "suit.club.fill"
        case .leaves: symbol = "leaf.fill"
        case .sparks: symbol = variant % 2 == 0 ? "sparkle" : "star.fill"
        case .confetti, .eggs, .embers, .stars: symbol = nil
        }
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
        return renderer.image { context in
            if let symbol,
               let image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: size * 0.8))?
                .withTintColor(color, renderingMode: .alwaysOriginal) {
                let rect = CGRect(x: (size - image.size.width) / 2, y: (size - image.size.height) / 2,
                                  width: image.size.width, height: image.size.height)
                image.draw(in: rect)
                return
            }
            color.setFill()
            switch effect {
            case .confetti:
                UIBezierPath(roundedRect: CGRect(x: size * 0.3, y: size * 0.15, width: size * 0.4, height: size * 0.7),
                             cornerRadius: 2).fill()
            case .eggs:
                UIBezierPath(ovalIn: CGRect(x: size * 0.22, y: size * 0.1, width: size * 0.56, height: size * 0.8)).fill()
            default: // embers: soft glowing dot
                let colors = [color.cgColor, color.withAlphaComponent(0).cgColor] as CFArray
                if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                    let center = CGPoint(x: size / 2, y: size / 2)
                    context.cgContext.drawRadialGradient(gradient, startCenter: center, startRadius: 0,
                                                         endCenter: center, endRadius: size / 2, options: [])
                }
            }
        }
    }
}
