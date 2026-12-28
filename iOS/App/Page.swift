import SwiftUI

/// The shared pieces of every page: one layout, one row, one way to say what to do.

extension String {
    /// The words in the owner's language, for text that is put together in code.
    var local: String { Bundle.main.localizedString(forKey: self, value: self, table: nil) }
}

/// The type of big words. Only Latin letters are set tight.
struct FlightBig: ViewModifier {
    var weight = Font.Weight.heavy
    @ScaledMetric private var size: CGFloat
    private static let latin = Locale.current.language.script == .latin
    init(_ size: CGFloat, weight: Font.Weight = .heavy) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: .largeTitle)
        self.weight = weight
    }
    func body(content: Content) -> some View {
        let size = min(size, 64)
        content.font(.system(size: size, weight: weight)).tracking(Self.latin ? size * -0.03 : 0)
            .lineHeight(Self.latin ? .multiple(factor: 1.14) : .normal)
    }
}

/// The big words a page starts with.
struct FlightTitle: View {
    let title: String
    var words = ""
    var size: CGFloat = 34
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.local).modifier(FlightBig(size)).accessibilityAddTraits(.isHeader)
            if !words.isEmpty {
                Text(FlightSteps.styled(words.local)).font(.body).foregroundStyle(FlightPalette.detail).lineSpacing(2)
            }
        }
        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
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
                    Text(Self.styled(step.local)).font(.body).lineSpacing(2)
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

/// A sheet with a title and a way out.
struct FlightPage<Content: View, Bottom: View>: View {
    let title: LocalizedStringKey
    var id = "flight.done"
    /// A page that begins with other big words shows its title only in the bar.
    var titled = true
    let close: () -> Void
    @ViewBuilder let content: Content
    @ViewBuilder let bottom: Bottom

    var body: some View {
        NavigationStack {
            PageScroll(title: title, titled: titled) { content }
                .modifier(PageBottom(bar: bottom))
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done", systemImage: "xmark", action: close).accessibilityIdentifier(id)
                    }
                }
        }
        .foregroundStyle(FlightPalette.ink).tint(FlightPalette.ink)
        .multilineTextAlignment(.leading)
        .presentationDragIndicator(.visible).presentationBackground(FlightPalette.ground)
    }
}
/// An empty inset still counts as a tall one, and the page then
/// scrolls away past its own end. So a page without buttons gets no inset.
private struct PageBottom<Bar: View>: ViewModifier {
    let bar: Bar
    func body(content: Content) -> some View {
        if Bar.self == EmptyView.self { content } else { content.safeAreaInset(edge: .bottom) { bar } }
    }
}
extension FlightPage where Bottom == EmptyView {
    init(title: LocalizedStringKey, id: String = "flight.done", titled: Bool = true, close: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.init(title: title, id: id, titled: titled, close: close, content: content) { EmptyView() }
    }
}
private struct PageScroll<Content: View>: View {
    let title: LocalizedStringKey
    let titled: Bool
    @ViewBuilder let content: Content
    @State private var scrolled = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                if titled { Text(title).modifier(FlightBig(34)).accessibilityAddTraits(.isHeader).fixedSize(horizontal: false, vertical: true).padding(.bottom, -14) }
                content
            }
            .frame(maxWidth: 560, alignment: .leading).frame(maxWidth: .infinity)
            .padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 32)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 44 } action: { _, now in scrolled = now }
        .background { FlightPalette.ground.ignoresSafeArea() }
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        // The big title moves up into the bar once it has scrolled away.
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(title).font(.headline).lineLimit(1).opacity(scrolled ? 1 : 0).animation(.easeInOut(duration: 0.2), value: scrolled)
                    .accessibilityHidden(true)
            }
        }
    }
}
/// A second level inside the sheet.
struct ChoicePage<Content: View, Bottom: View>: View {
    let title: LocalizedStringKey
    var titled = true
    @ViewBuilder let content: Content
    @ViewBuilder let bottom: Bottom
    var body: some View { PageScroll(title: title, titled: titled) { content }.modifier(PageBottom(bar: bottom)) }
}
extension ChoicePage where Bottom == EmptyView {
    init(title: LocalizedStringKey, titled: Bool = true, @ViewBuilder content: () -> Content) {
        self.init(title: title, titled: titled, content: content) { EmptyView() }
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

/// Related rows. A heading and room set them apart, not boxes or lines.
struct FlightSection<Content: View>: View {
    var title: LocalizedStringKey?
    var footer: LocalizedStringKey?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title).font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 0) { content }
            if let footer {
                Text(footer).font(.footnote).foregroundStyle(FlightPalette.detail).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct FlightRow<Trailing: View>: View {
    let title: LocalizedStringKey
    var note: LocalizedStringKey?
    var icon: String?
    @ViewBuilder let trailing: Trailing
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        // Large text needs the width, so the status moves under the title.
        let layout = type.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        HStack(spacing: 12) {
            if let icon {
                RowIcon(name: icon)
            }
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body)
                    if let note { Text(note).font(.subheadline).foregroundStyle(FlightPalette.detail) }
                }
                .fixedSize(horizontal: false, vertical: true).frame(minWidth: 110, maxWidth: .infinity, alignment: .leading)
                trailing.layoutPriority(1)
            }
        }
        .padding(.vertical, 9).frame(minHeight: 54).contentShape(Rectangle())
    }
}
extension FlightRow where Trailing == EmptyView {
    init(title: LocalizedStringKey, note: LocalizedStringKey? = nil, icon: String? = nil) {
        self.init(title: title, note: note, icon: icon) { EmptyView() }
    }
}

/// Thin black lines, all one weight.
struct RowIcon: View {
    let name: String
    var body: some View {
        Group {
            // Apple's own is solid.
            if name == "sparkle" { Sparkle().stroke(style: .init(lineWidth: 1.6, lineJoin: .round)).frame(width: 20, height: 20) }
            else { Image(systemName: name).symbolRenderingMode(.monochrome).font(.system(size: 19, weight: .regular)) }
        }
        .frame(width: 24).accessibilityHidden(true)
    }
    private struct Sparkle: Shape {
        func path(in rect: CGRect) -> Path {
            let points = [CGPoint(x: rect.midX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.midY),
                          CGPoint(x: rect.midX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.midY)]
            let middle = CGPoint(x: rect.midX, y: rect.midY)
            return Path { path in
                path.move(to: points[3])
                for (index, point) in points.enumerated() {
                    let last = points[(index + 3) % 4]
                    let pull = { (end: CGPoint) in CGPoint(x: middle.x + (end.x - middle.x) * 0.2, y: middle.y + (end.y - middle.y) * 0.2) }
                    path.addCurve(to: point, control1: pull(last), control2: pull(point))
                }
                path.closeSubpath()
            }
        }
    }
}

/// Narrows a long list down.
struct FindField: View {
    let prompt: LocalizedStringKey
    @Binding var text: String
    let id: String
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(FlightPalette.detail).accessibilityHidden(true)
            TextField(prompt, text: $text).autocorrectionDisabled().submitLabel(.search).accessibilityIdentifier(id)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(FlightPalette.detail.opacity(0.6)) }
                    .buttonStyle(.plain).frame(minWidth: 32, minHeight: 44).accessibilityLabel("Clear")
            }
        }
        .padding(.leading, 16).padding(.trailing, 10).flightField()
    }
}

/// Where a row leads, and what it is set to now.
struct RowArrow: View {
    var value: LocalizedStringKey?
    /// Out to Settings or the web instead of on inside the app.
    var leaves = false
    /// Still waiting for its owner.
    var due = false
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        HStack(spacing: 8) {
            if let value { Text(value).foregroundStyle(FlightPalette.detail).lineLimit(1) }
            if due { Circle().fill(FlightPalette.gold).frame(width: 9, height: 9).accessibilityHidden(true) }
            // With large text it would sit on a line of its own.
            if !type.isAccessibilitySize {
                Image(systemName: leaves ? "arrow.up.right" : "chevron.forward").font(.footnote.weight(.semibold))
                    .foregroundStyle(FlightPalette.detail.opacity(0.55)).accessibilityHidden(true)
            }
        }
    }
}

struct RowButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.5 : 1)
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
            FlightRow(title: title, note: note, icon: icon) {
                if chosen { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(FlightPalette.blue).accessibilityHidden(true) }
            }
        }
        .buttonStyle(RowButton()).accessibilityAddTraits(chosen ? .isSelected : [])
    }
}
