import AppIntents
import SwiftUI

struct CallSight {
    let stage: CallStage?
    let since: Date?
    let word: String
    init(_ state: DiveCallAttributes.ContentState, gone: Bool) {
        since = state.connectedAt
        stage = gone || state.connectedAt == nil ? nil : state.stage
        word = gone ? String(localized: "Ended") : state.connectedAt == nil ? String(localized: "Connecting") : state.stage?.kind.word ?? String(localized: "Live")
    }
}

/// The colors of the app, with one meaning each: blue is at work, gold waits for
/// the owner, green is done, red stops. Black glass needs lighter ones than paper.
enum CallColor {
    /// The logo's own blue, as in the app.
    static let blue = shade(0x0678D8)
    static let ink = shade(0x111114), gold = shade(0xFFC014), stop = shade(0xD70015)
    static func work(_ dark: Bool) -> Color { dark ? shade(0x2FC1FF) : blue }
    static func good(_ dark: Bool) -> Color { shade(dark ? 0x3DDC76 : 0x1B7F3F) }
    static func bad(_ dark: Bool) -> Color { shade(dark ? 0xFF6961 : 0xD70015) }
    private static func shade(_ hex: UInt32) -> Color {
        Color(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// The symbol of the stage, or the logo while there is none. The ring fills in
/// the time a step usually takes.
struct CallMark: View {
    let call: CallSight
    /// In the island, which is black.
    var dark = false
    private var asks: Bool { call.stage?.kind == .asking }
    var body: some View {
        GeometryReader { space in
            let size = min(space.size.width, space.size.height)
            ZStack {
                if let stage = call.stage {
                    // Gold on white is too faint for a symbol, so it is the ground.
                    if asks { Circle().fill(CallColor.gold) }
                    Circle().stroke(lineWidth: size * 0.09).opacity(stage.from == nil ? 0 : 0.25)
                    if let from = stage.from, let until = stage.until {
                        ProgressView(timerInterval: from...until, countsDown: false) {} currentValueLabel: {}
                            .progressViewStyle(.circular)
                    }
                    Image(systemName: stage.kind.symbol)
                        .font(.system(size: size * (stage.from == nil && !asks ? 0.62 : 0.42), weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                } else {
                    Image(.niuMark).resizable().scaledToFit()
                }
            }
            .frame(width: space.size.width, height: space.size.height)
        }
        .foregroundStyle(tone).tint(tone)
        .accessibilityLabel(call.word)
    }
    private var tone: Color {
        switch call.stage?.kind {
        case .asking: CallColor.ink
        case .done: CallColor.good(dark)
        case .stopped: CallColor.bad(dark)
        default: CallColor.work(dark)
        }
    }
}

struct CallTitle: View {
    let call: CallSight
    /// One line in the island, which is at most 160 points tall.
    var flat = false
    var body: some View {
        let row = flat ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 1))
        row {
            Text(call.word).font(.headline).layoutPriority(1)
            more.font(.subheadline).monospacedDigit().opacity(0.65)
        }
        .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
    }
    private var more: Text {
        guard let stage = call.stage else { return call.since.map { Text($0, style: .timer) } ?? Text("NiuDive") }
        let step = stage.step > 0 ? String(localized: "Step \(stage.step)") : ""
        if let began = stage.began { return Text(step.isEmpty ? "" : step + " · ") + Text(began, style: .timer) }
        guard stage.kind.ended, let took = stage.took else { return Text("NiuDive") }
        let steps = stage.step > 0 ? String(localized: "\(stage.step) steps") + " · " : ""
        return Text(steps + Duration.seconds(took).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated, fractionalPart: .hide)))
    }
}

/// What its owner asked for and what it does about it. Hidden while locked.
struct CallWords: View {
    let call: CallSight
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let stage = call.stage {
                if !stage.request.isEmpty { Text("“\(stage.request)”").font(.subheadline.weight(.semibold)).lineLimit(1) }
                if !stage.detail.isEmpty { Text(stage.detail).font(.subheadline).opacity(0.75).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
                else if stage.request.isEmpty { Text("Say what to do.").font(.subheadline).opacity(0.75) }
            }
        }
        .privacySensitive().frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CallStop: View {
    var size: CGFloat = 44
    var body: some View {
        Button(intent: DiveControlIntent(.stop)) {
            Image(systemName: "stop.fill").font(.system(size: 17, weight: .bold)).foregroundStyle(.white)
                .frame(width: size, height: size).background(CallColor.stop, in: Circle())
        }
        .buttonStyle(.plain).accessibilityLabel("Stop call")
    }
}

struct CallCard: View {
    let call: CallSight
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                CallMark(call: call).frame(width: 40, height: 40)
                CallTitle(call: call)
                CallStop()
            }
            if call.stage != nil { CallWords(call: call) }
        }
        .padding(16).foregroundStyle(CallColor.ink).environment(\.colorScheme, .light)
        // Drawn here, because iOS mixes a tint with the wallpaper.
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(.white)
    }
}
