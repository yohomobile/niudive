import SwiftUI

/// The shared pieces of every page: one layout, one row, one way to say what to do.

extension String {
    /// The words in the owner's language, for text that is put together in code.
    var local: String { Bundle.main.localizedString(forKey: self, value: self, table: nil) }
}

/// Words larger than Large Title, for the first page only.
struct FlightBig: ViewModifier {
    var weight = Font.Weight.bold
    @ScaledMetric private var size: CGFloat
    init(_ size: CGFloat, weight: Font.Weight = .bold) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: .largeTitle)
        self.weight = weight
    }
    func body(content: Content) -> some View { content.font(.system(size: min(size, 64), weight: weight)) }
}

/// What a page is for, above its rows or on its own.
struct FlightTitle: View {
    let title: String
    var words = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.local).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            if !words.isEmpty {
                Text(FlightSteps.styled(words.local)).font(.body).foregroundStyle(FlightPalette.detail)
            }
        }
        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .wordsOnPage()
    }
}

extension View {
    /// In a list this sits on the page itself, not in a box.
    func onPage() -> some View {
        listRowBackground(Color.clear).listRowInsets(.init()).listRowSeparator(.hidden)
    }
    /// Words on the page. The list rounds every row, so words keep clear of its corners.
    func wordsOnPage() -> some View {
        listRowBackground(Color.clear).listRowInsets(.init(top: 8, leading: 4, bottom: 12, trailing: 4)).listRowSeparator(.hidden)
    }
}

/// What to do, in order. The names of things on screen are **bold**.
struct FlightSteps: View {
    let steps: [String]
    /// The one being done, when that is known. Those before it are done.
    var now: Int?

    static func plain(_ step: String) -> String { step.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: " ›", with: ",") }
    static func styled(_ step: String) -> AttributedString {
        var words = AttributedString()
        for (index, part) in step.components(separatedBy: "**").enumerated() {
            var piece = AttributedString(part)
            if index % 2 == 1 { piece.inlinePresentationIntent = .stronglyEmphasized }
            words += piece
        }
        return words
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                let current = now == nil || now == index
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(verbatim: "\(index + 1)").font(.body.weight(.bold)).monospacedDigit()
                        .foregroundStyle(now == index ? FlightPalette.blue : FlightPalette.ink)
                        .frame(minWidth: 18, alignment: .leading)
                    Text(Self.styled(step.local)).font(.body)
                        .foregroundStyle(current ? FlightPalette.ink : FlightPalette.detail)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Step \(index + 1). \(Self.plain(step.local))")
            }
        }
        .multilineTextAlignment(.leading)
    }
}

/// A sheet with a title and a way out, laid out like Settings.
struct FlightPage<Content: View, Bottom: View>: View {
    let title: LocalizedStringKey
    var id = "flight.done"
    /// A page that begins with other big words shows its title small.
    var titled = true
    let close: () -> Void
    @ViewBuilder let content: Content
    @ViewBuilder let bottom: Bottom

    var body: some View {
        NavigationStack {
            PageList(title: title, large: titled, bar: bottom) { content }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(role: .close, action: close).accessibilityIdentifier(id)
                    }
                }
        }
        .tint(FlightPalette.blue)
    }
}
extension FlightPage where Bottom == EmptyView {
    init(title: LocalizedStringKey, id: String = "flight.done", titled: Bool = true, close: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.init(title: title, id: id, titled: titled, close: close, content: content) { EmptyView() }
    }
}
private struct PageList<Content: View, Bar: View>: View {
    let title: LocalizedStringKey
    let large: Bool
    let bar: Bar
    @ViewBuilder let content: Content
    var body: some View {
        let list = List { content }.listStyle(.insetGrouped)
            .navigationTitle(title).navigationBarTitleDisplayMode(large ? .large : .inline)
        // An empty bar still counts as a tall one.
        if Bar.self == EmptyView.self { list } else {
            list.safeAreaBar(edge: .bottom) { bar.environment(\.flightFloats, true) }
        }
    }
}
/// A second level inside the sheet.
struct ChoicePage<Content: View, Bottom: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content
    @ViewBuilder let bottom: Bottom
    var body: some View { PageList(title: title, large: false, bar: bottom) { content } }
}
extension ChoicePage where Bottom == EmptyView {
    init(title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.init(title: title, content: content) { EmptyView() }
    }
}

extension View {
    /// Text that scrolls under a button fades out instead of being cut.
    func fadesBelow() -> some View {
        // Only the words fade, never the water behind them.
        mask {
            VStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 22)
            }
        }
    }
}

/// Related rows in one group.
struct FlightSection<Content: View>: View {
    var title: LocalizedStringKey?
    var footer: LocalizedStringKey?
    @ViewBuilder let content: Content

    var body: some View {
        Section { content } header: {
            if let title { Text(title) }
        } footer: {
            if let footer { Text(footer) }
        }
    }
}

struct FlightRow<Trailing: View>: View {
    let title: LocalizedStringKey
    var note: LocalizedStringKey?
    var icon: String?
    /// Black words in a row that is a button, where the button picks something.
    var plain = false
    @ViewBuilder let trailing: Trailing

    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        Group {
            if Trailing.self == EmptyView.self {
                label
            } else if arrowOnly || (note != nil && !size.isAccessibilitySize) {
                // LabeledContent would move the value or the arrow under long words.
                HStack(spacing: 12) {
                    label.frame(maxWidth: .infinity, alignment: .leading)
                    trailing
                }
            } else {
                LabeledContent { trailing } label: { label }
            }
        }
        .contentShape(Rectangle())
    }
    private var arrowOnly: Bool { (trailing as? RowValue).map { $0.value == nil } ?? false }
    @ViewBuilder private var label: some View {
        if let icon { Label { words } icon: { Image(systemName: icon) } } else { words }
    }
    private var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            if plain { Text(title).foregroundStyle(FlightPalette.ink) } else { Text(title) }
            if let note { Text(note).font(.subheadline).foregroundStyle(FlightPalette.detail) }
        }
        .multilineTextAlignment(.leading)
    }
}
extension FlightRow where Trailing == EmptyView {
    init(title: LocalizedStringKey, note: LocalizedStringKey? = nil, icon: String? = nil) {
        self.init(title: title, note: note, icon: icon) { EmptyView() }
    }
}

/// What a row is set to now. A row that leads on draws its own arrow.
struct RowValue: View {
    var value: LocalizedStringKey?
    /// Out to Settings or the web instead of on inside the app.
    var leaves = false
    var body: some View {
        HStack(spacing: 8) {
            if let value { Text(value).foregroundStyle(FlightPalette.detail) }
            if leaves { Image(systemName: "arrow.up.right").imageScale(.small).foregroundStyle(FlightPalette.detail).accessibilityHidden(true) }
        }
    }
}

/// One of several, with a tick beside the chosen one.
struct Pick: View {
    let title: LocalizedStringKey
    var note: LocalizedStringKey?
    var icon: String?
    let chosen: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            FlightRow(title: title, note: note, icon: icon, plain: true) {
                if chosen { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint).accessibilityHidden(true) }
            }
        }
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}
