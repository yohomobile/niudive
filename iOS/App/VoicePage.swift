import SwiftUI

/// Who reads replies aloud, for English and for Chinese.
struct VoicePage: View {
    /// Not during a call.
    let available: Bool
    @State private var preview = VoicePreview()
    @State private var removing = false
    @Environment(\.scenePhase) private var scene
    private var voice: BetterVoice { BetterVoice.shared }

    var body: some View {
        ChoicePage(title: "Voice") {
            switch voice.state {
            case .loading:
                FlightSection(footer: "The iPhone voice reads until it’s done.") {
                    FlightRow(title: "Downloading", icon: "arrow.down.circle") { Text("\(voice.percent)%").monospacedDigit().foregroundStyle(FlightPalette.detail) }
                        .accessibilityIdentifier("voice.loading")
                }
            case .failed:
                FlightSection(footer: "The iPhone voice reads meanwhile.") {
                    Button { voice.get() } label: { FlightRow(title: "Couldn’t download. Try again", icon: "arrow.clockwise") }
                        .accessibilityIdentifier("voice.retry")
                }
            case .none, .ready: EmptyView()
            }
            FlightSection(title: "English replies") {
                row("en.iphone", title: "iPhone voice", nil, voice.english == .iphone, "en", Self.english) { voice.choose(EnglishVoice.iphone) }
                row("en.dive", title: "Dive voice", original, voice.english == .dive, "en", Self.english,
                    sound: { await voice.sample(Self.english, .dive) }, here: voice.installed.contains(.dive)) { voice.choose(EnglishVoice.dive) }
            }
            FlightSection(title: "Chinese replies", footer: "The male and female voices are in beta. If one takes the app down, the iPhone voice reads again.\n\nThe iPhone voice is the best one you have. You can get better ones for free in the iPhone’s own settings, under Accessibility.") {
                row("zh.iphone", title: "iPhone voice", nil, voice.chinese == .iphone, "zh", Self.chinese) { voice.choose(ChineseVoice.iphone) }
                row("zh.male", title: "Male voice · Beta", size(voice.missing(.iphone, .male)), voice.chinese == .male, "zh", Self.chinese,
                    sound: { await voice.sample(Self.chinese, .male) }, here: hasChinese) { voice.choose(ChineseVoice.male) }
                row("zh.female", title: "Female voice · Beta", size(voice.missing(.iphone, .female)), voice.chinese == .female, "zh", Self.chinese,
                    sound: { await voice.sample(Self.chinese, .female) }, here: hasChinese) { voice.choose(ChineseVoice.female) }
            }
            if voice.stored {
                FlightSection {
                    Button(role: .destructive) { removing = true } label: { FlightRow(title: "Remove downloaded voices", note: "Frees the storage", icon: "trash") }
                        .disabled(!available).accessibilityIdentifier("voice.remove")
                        .confirmationDialog("Remove the downloaded voices?", isPresented: $removing, titleVisibility: .visible) {
                            Button("Remove", role: .destructive) { preview.stop(); voice.remove() }
                        } message: { Text("The iPhone voice reads replies again.") }
                }
            }
        }
        .onDisappear { preview.stop() }
        .onChange(of: scene) { _, now in if now != .active { preview.stop() } }
        .onChange(of: available) { _, may in if !may { preview.stop() } }
    }

    private static let english = "Done. What should I do next?", chinese = "Safari 已经打开了，接下来要做什么？"
    private var hasChinese: Bool { voice.missing(.iphone, .male) == 0 }
    private var original: LocalizedStringKey {
        let note: LocalizedStringKey = "Also French, Spanish and Hindi"
        return size(voice.missing(.dive, .iphone)) ?? note
    }
    private func size(_ megabytes: Int) -> LocalizedStringKey? {
        let note: LocalizedStringKey = "\(megabytes) MB download"
        return megabytes > 0 ? note : nil
    }

    private func row(_ id: String, title: LocalizedStringKey, _ note: LocalizedStringKey?, _ chosen: Bool, _ language: String, _ words: String,
                     sound: (() async -> [Float]?)? = nil, here: Bool = true, choose: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Pick(title: title, note: note, chosen: chosen, action: choose).buttonStyle(.borderless).disabled(!available).accessibilityIdentifier("voice." + id)
            Button { if preview.playing == id { preview.stop() } else { preview.play(id, words, language: language, sound: sound) } } label: {
                Image(systemName: preview.playing == id ? "stop.circle" : "play.circle").font(.title2)
                    .foregroundStyle(.tint).frame(width: 44, height: 44)
            }
            .buttonStyle(.borderless).disabled(!available || !here).opacity(here ? 1 : 0.3)
            .accessibilityLabel(preview.playing == id ? Text("Stop") : Text("Listen to \(Text(title))")).accessibilityIdentifier("voice.play." + id)
        }
    }
}
