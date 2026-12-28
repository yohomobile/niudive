import SwiftUI

/// White paper, black words and the colors of the logo. Each color has one
/// meaning: blue can be tapped or is listening, gold waits for the owner,
/// green is done, red stops or deletes.
enum FlightPalette {
    static let ground = shade(0xFFFFFF)
    /// Where something can be typed, and the quieter buttons.
    static let soft = shade(0xF1F1F4)
    /// Tracks of progress marks. Nothing else has lines.
    static let line = shade(0xE5E8EE)
    static let ink = shade(0x111114)
    static let detail = shade(0x67676D)
    static let blue = shade(0x0A6CD6)
    static let gold = shade(0xFFC014)
    static let good = shade(0x1B7F3F)
    static let stop = shade(0xD70015)

    static func shade(_ hex: UInt32) -> Color {
        Color(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// One curve for everything that travels: the water, the logo and the words.
enum FlightMotion {
    static func travel(_ seconds: Double) -> Animation { .timingCurve(0.32, 0.72, 0, 1, duration: seconds) }
}

// MARK: - Water

/// The water at the bottom says how things stand.
enum FlightTone: Equatable {
    /// Ready, listening or at work.
    case blue
    /// The owner's turn.
    case gold
    /// Done.
    case green

    /// Words on a white button over this water.
    var word: Color {
        switch self {
        case .blue: FlightPalette.shade(0x08519F)
        case .gold: FlightPalette.ink
        case .green: FlightPalette.shade(0x12602E)
        }
    }
    /// Words right on the water.
    var note: Color { self == .gold ? FlightPalette.ink : .white }
    var glow: Color {
        switch self {
        case .blue: FlightPalette.shade(0x2FC1FF)
        case .gold: FlightPalette.gold
        case .green: FlightPalette.shade(0x27A957)
        }
    }
    fileprivate var far: Color { FlightPalette.shade(self == .blue ? 0xCDEFFF : self == .gold ? 0xFFF2C7 : 0xD5F5DF) }
    fileprivate var middle: Color { FlightPalette.shade(self == .blue ? 0x7AD4FF : self == .gold ? 0xFFDF80 : 0x93DFAC).opacity(0.85) }
    fileprivate var near: LinearGradient {
        let colors: [UInt32] = switch self {
        case .blue: [0x1FA9F2, 0x0A73D4, 0x08519F]
        case .gold: [0xFFD24D, 0xFFC014, 0xF2A900]
        case .green: [0x27A957, 0x1B7F3F, 0x12602E]
        }
        return LinearGradient(
            stops: zip(colors, [0, 0.3, 1]).map { .init(color: FlightPalette.shade($0), location: $1) }, startPoint: .top, endPoint: .bottom)
    }
}

/// How high the water stands above the safe area, and its color.
struct FlightLevel: Equatable {
    var tone: FlightTone
    var height: CGFloat
}
struct FlightLevelKey: PreferenceKey {
    static let defaultValue: FlightLevel? = nil
    static func reduce(value: inout FlightLevel?, nextValue: () -> FlightLevel?) { value = nextValue() ?? value }
}
extension EnvironmentValues {
    /// Set for whatever sits on the water. Its buttons are white.
    @Entry var flightTone: FlightTone? = nil
}

private struct WaterLine: Shape {
    let center: CGFloat
    let swing: CGFloat
    var shift: CGFloat
    static let period: CGFloat = 390
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let step = Self.period / 24
        var x = rect.minX
        func height(_ x: CGFloat) -> CGFloat { rect.minY + center - swing * sin((x - shift) / Self.period * 2 * .pi) }
        p.move(to: CGPoint(x: x, y: height(x)))
        while x < rect.maxX {
            x += step
            p.addLine(to: CGPoint(x: x, y: height(x)))
        }
        p.addLine(to: CGPoint(x: rect.maxX + step, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}
private struct WaterBody: View {
    let tone: FlightTone
    let time: Double
    var body: some View {
        ZStack {
            WaterLine(center: 20, swing: 13, shift: drift(15)).fill(tone.far)
            WaterLine(center: 34, swing: 11, shift: 120 - drift(12)).fill(tone.middle)
            WaterLine(center: 50, swing: 9, shift: 250 + drift(18)).fill(tone.near)
        }
    }
    private func drift(_ seconds: Double) -> CGFloat {
        CGFloat((time / seconds).truncatingRemainder(dividingBy: 1)) * WaterLine.period
    }
}
/// One color of water. It comes up from below the screen.
private struct Tide: View {
    let tone: FlightTone
    let time: Double
    let reduced: Bool
    @State private var risen = false
    var body: some View {
        GeometryReader { space in
            WaterBody(tone: tone, time: time)
                .offset(y: risen || reduced ? 0 : space.size.height + 40).opacity(risen || !reduced ? 1 : 0)
        }
        .onAppear { withAnimation(reduced ? .easeInOut(duration: 0.25) : FlightMotion.travel(0.95)) { risen = true } }
    }
}
/// Stays in place while pages change over it. A new color rises over the old.
struct FlightWater: View {
    /// How far it stands above the controls.
    static let rise: CGFloat = 92
    let level: FlightLevel?
    var paused = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var tides = [Layer]()
    @State private var height: CGFloat = 0
    private struct Layer: Identifiable {
        let id = UUID()
        let tone: FlightTone
    }
    var body: some View {
        GeometryReader { space in
            TimelineView(.animation(minimumInterval: 1 / 30, paused: reduced || paused)) { clock in
                let time = reduced ? 0 : clock.date.timeIntervalSinceReferenceDate
                ZStack {
                    ForEach(tides) { Tide(tone: $0.tone, time: time, reduced: reduced) }
                }
                .frame(height: height + space.safeAreaInsets.bottom + 40)
                .offset(y: level == nil ? height + 80 : 40)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .ignoresSafeArea()
            }
        }
        .ignoresSafeArea(.keyboard)
        .allowsHitTesting(false).accessibilityHidden(true)
        .animation(reduced ? nil : FlightMotion.travel(0.95), value: level == nil)
        .onChange(of: level, initial: true) { old, new in
            guard let new else { return }
            // The first water rises as a whole, later ones move from where it stands.
            withAnimation(reduced || tides.isEmpty ? nil : FlightMotion.travel(0.95)) { height = new.height }
            if tides.last?.tone != new.tone { tides.append(Layer(tone: new.tone)) }
        }
        .task(id: tides.count) {
            guard tides.count > 1, (try? await Task.sleep(for: .seconds(1.1))) != nil, let last = tides.last else { return }
            tides = [last]
        }
    }
}

private struct OnWater: ViewModifier {
    let tone: FlightTone?
    @State private var height: CGFloat = 0
    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .environment(\.flightTone, tone)
            .preference(key: FlightLevelKey.self, value: height > 0 ? tone.map { FlightLevel(tone: $0, height: height + FlightWater.rise) } : nil)
    }
}
extension View {
    /// Puts the controls at the bottom of a page on water. Without a tone they stay on white.
    func onWater(_ tone: FlightTone?) -> some View { modifier(OnWater(tone: tone)) }
}

// MARK: - Logo

/// The logo, with a soft light around its gold dot while something goes on.
/// Nothing is ever drawn over it.
struct FlightLogo: View {
    var level: Double = 0
    var live = false
    var glow: FlightTone?
    var paused = false
    @State private var driver = VoiceLight()
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var scene

    var body: some View {
        let still = reduced || paused || scene != .active || glow == nil
        TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { clock in
            let time: Double = clock.date.timeIntervalSinceReferenceDate
            let sample = driver.sample(time: time, level: level, live: live, paused: still, reduced: reduced)
            let power: Double = reduced && live ? level : Double(sample.amplitude)
            GeometryReader { geo in
                let side: CGFloat = min(geo.size.width, geo.size.height)
                ZStack {
                    if let glow { halo(glow, side, power: power, time: still ? nil : time).transition(.opacity) }
                    Image(.niuMark).resizable().scaledToFit()
                }
                .frame(width: side, height: side)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("Microphone level")
        .accessibilityValue("\(Int(level * 100)) percent").accessibilityHidden(!live)
    }
    /// The light sits behind the gold dot, a quarter in from the top left. No time means no ripple.
    private func halo(_ tone: FlightTone, _ side: CGFloat, power: Double, time: Double?) -> some View {
        let grown: Double = 1 + 0.16 * power
        return ZStack {
            light(tone, side).opacity(0.75).scaleEffect(grown)
            if let time { ripple(tone, side, time) }
        }
        .position(x: side * 0.25, y: side * 0.25)
    }
    private func light(_ tone: FlightTone, _ side: CGFloat) -> some View {
        let radius = side * 0.733
        return Circle().fill(
            RadialGradient(
                stops: [
                    .init(color: tone.glow.opacity(0), location: 0.3), .init(color: tone.glow.opacity(0.36), location: 0.72),
                    .init(color: tone.glow.opacity(0), location: 1),
                ], center: .center, startRadius: 0, endRadius: radius)
        ).frame(width: radius * 2, height: radius * 2)
    }
    private func ripple(_ tone: FlightTone, _ side: CGFloat, _ time: Double) -> some View {
        let t: Double = (time / 2.8).truncatingRemainder(dividingBy: 1)
        let out: Double = 1 - (1 - t) * (1 - t)
        let size: Double = 0.55 + 0.8 * out
        let shown: Double = out < 0.35 ? out / 0.35 : (1 - out) / 0.65
        return light(tone, side).scaleEffect(size).opacity(shown)
    }
}

// MARK: - Buttons

/// The big button. On water it is white glass, on a page it is blue.
struct FlightButton: ButtonStyle {
    enum Tone {
        case primary, quiet, stop
        /// Blue on water as well: saying yes to a step.
        case allow
    }
    var tone = Tone.primary
    init(_ tone: Tone = .primary) { self.tone = tone }
    @Environment(\.isEnabled) private var enabled
    @Environment(\.flightTone) private var water
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var word: Color {
        switch tone {
        case .allow: .white
        case .stop: water == nil ? .white : FlightPalette.stop
        case .primary: water?.word ?? .white
        case .quiet: FlightPalette.ink
        }
    }
    private var fill: Color {
        if tone == .allow { return FlightPalette.blue }
        if water != nil { return .white }
        return tone == .quiet ? FlightPalette.soft : tone == .stop ? FlightPalette.stop : FlightPalette.blue
    }
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline.weight(.bold)).multilineTextAlignment(.center)
            .padding(.horizontal, 20).padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(word)
            .modifier(ButtonGround(fill: fill, glass: water != nil))
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reduced ? 0.98 : 1)
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.8 : 1)
            .animation(reduced ? nil : .smooth(duration: 0.17), value: configuration.isPressed)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}
/// Glass only for what floats over the water. On a page buttons are plain.
private struct ButtonGround: ViewModifier {
    let fill: Color
    let glass: Bool
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 25, style: .continuous)
        if glass { content.glassEffect(.regular.tint(fill).interactive(), in: shape) } else { content.background(fill, in: shape) }
    }
}

/// The smaller choice beside a main button.
struct FlightTextButton: ButtonStyle {
    var color: Color?
    @Environment(\.flightTone) private var water
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.body.weight(.semibold)).foregroundStyle(color ?? water?.note ?? FlightPalette.blue)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 6).frame(minHeight: 44).contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}

/// One of the tools in the corner. They share a capsule of glass.
struct FlightToolButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 19, weight: .regular)).foregroundStyle(FlightPalette.ink)
            .frame(width: 46, height: 44).contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}

/// A round control beside the main button, on the water.
struct FlightRoundButton: ButtonStyle {
    @Environment(\.flightTone) private var water
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 19, weight: .medium)).foregroundStyle(water?.note ?? FlightPalette.ink)
            .frame(width: 50, height: 50).contentShape(Circle())
            .glassEffect(.clear.interactive(), in: Circle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

extension View {
    /// Gray means something can be typed here.
    func flightField(height: CGFloat = 50) -> some View {
        frame(minHeight: height).background(FlightPalette.soft, in: RoundedRectangle(cornerRadius: height / 2, style: .continuous))
    }
}
