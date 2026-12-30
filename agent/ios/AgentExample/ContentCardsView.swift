import Combine
import SafariServices
import SpatialRealSDK
import SwiftUI

// Reference screen for the content window: copy this file into your app and restyle it.
//
//     let session = try await sr.createSession(ChatSessionOptions(agentId: id, credential: token, container: view, content: true))
//     let cards = ContentCardsModel(session: session)   // before start(): it registers the listener
//     try await session.start()
//     // in your SwiftUI view, beside or below the avatar:
//     ScrollView { ContentCardsView(model: cards) }.coordinateSpace(name: ContentCardsView.scrollSpace)
//
// What a screen like this has to do, whatever it looks like:
//  - print the destination host beside every link, and open links inside the app (leaving the app may drop the call);
//  - draw every text as plain text, never as Markdown;
//  - show a map's picture whole: the map provider's logo and copyright line are in it, right at the bottom edge;
//  - keep a countdown in view while the card below it scrolls: a running one stays up beside any other card;
//  - ignore taps on all cards for 400 ms after a new card took the place of another or joined it, or after a card left
//    while another stays: the visitor was aiming at what was there before;
//  - follow each block's `state`: it is the truth, also after an action whose answer never came;
//  - call `noteContentActivity` while the visitor types and when they open a link;
//  - never log card texts, URLs or form values.

// MARK: - Model

@MainActor final class ContentCardsModel: ObservableObject {
    @Published private(set) var cards: [ContentCard] = []
    /// What the visitor typed, by field id. Field ids are unique in a session and stay the same when a card is updated.
    @Published private(set) var drafts: [String: String] = [:]
    @Published private(set) var fieldErrors: [String: String] = [:]
    /// A line under a block, by block id: the last action did not get through.
    @Published private(set) var notices: [String: String] = [:]
    /// Blocks whose action waits for the server's answer.
    @Published private(set) var waiting: Set<String> = []
    /// A new card has just taken the place of another one, or a card moved because one came or left: a tap now was meant
    /// for what was there before, so no card reacts.
    @Published private(set) var isSettling = false
    @Published var page: WebPage?

    private static let settlingTime: TimeInterval = 0.4
    /// When a card last left the screen, in system uptime.
    private var lastRemoval = -TimeInterval.infinity
    private var settling: Task<Void, Never>?

    struct WebPage: Identifiable {
        let id = UUID()
        let url: URL
    }

    private let send: @MainActor (ContentAction) async throws -> ContentActionResult
    private let noteActivity: (ContentCard) -> Void

    init(session: ChatSession) {
        send = { [weak session] action in try await session?.sendContentAction(action) ?? .unknown }
        noteActivity = { [weak session] card in session?.noteContentActivity(card) }
        session.onContent { [weak self] event in self?.apply(event) }
        cards = session.contentCards
    }

    /// For previews: fixed cards, no session.
    init(cards: [ContentCard], send: @escaping @MainActor (ContentAction) async throws -> ContentActionResult = { _ in .accepted }) {
        self.send = send
        noteActivity = { _ in }
        self.cards = cards
    }

    private func apply(_ event: ContentEvent) {
        switch event {
        case .show(let card, let replaces):
            if let i = cards.firstIndex(where: { $0.id == card.id }) {
                cards[i] = card
                if let replaces { remove(replaces) }
                return
            }
            // not for the first card on an empty screen; cleared and shown again at once is a replacement too
            if !cards.isEmpty || ProcessInfo.processInfo.systemUptime - lastRemoval < Self.settlingTime { settle() }
            if let replaces, let i = cards.firstIndex(where: { $0.id == replaces }) {
                forget(cards[i])
                cards[i] = card
            } else {
                cards.append(card)
            }
        case .closed(let id, _):
            remove(id)
        @unknown default: break
        }
    }

    private func remove(_ id: String) {
        guard let i = cards.firstIndex(where: { $0.id == id }) else { return }
        forget(cards.remove(at: i))
        lastRemoval = ProcessInfo.processInfo.systemUptime
        if !cards.isEmpty { settle() } // the ones that stay may have moved
    }

    private func settle() {
        isSettling = true
        settling?.cancel()
        settling = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.settlingTime * 1_000_000_000))
            if !Task.isCancelled { self?.isSettling = false }
        }
    }

    /// Names, emails and phone numbers do not outlive their card.
    private func forget(_ card: ContentCard) {
        for case .form(let form) in card.blocks {
            for field in form.fields {
                drafts[field.id] = nil
                fieldErrors[field.id] = nil
            }
        }
    }

    // What the visitor does

    func type(_ text: String, in field: ContentForm.Field, of card: ContentCard) {
        guard text != drafts[field.id, default: ""] else { return }
        // maxLength counts Unicode code points
        drafts[field.id] = String(String.UnicodeScalarView(text.unicodeScalars.prefix(field.maxLength)))
        fieldErrors[field.id] = nil
        noteActivity(card)
    }

    func choose(_ option: ContentChoices.Option, in block: ContentChoices, of card: ContentCard) {
        guard !isSettling else { return }
        perform(.choose(card: card, blockId: block.id, optionId: option.id), block: block.id)
    }

    func pick(_ row: ContentList.Row, in block: ContentList, of card: ContentCard) {
        guard !isSettling else { return }
        perform(.pick(card: card, blockId: block.id, rowId: row.id), block: block.id)
    }

    func submit(_ form: ContentForm, of card: ContentCard) {
        guard !isSettling else { return }
        var values: [String: String] = [:]
        var missing: [String: String] = [:]
        for field in form.fields {
            let value = drafts[field.id, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { values[field.id] = value } else if field.isRequired { missing[field.id] = Self.message(.required) }
        }
        fieldErrors = missing
        guard missing.isEmpty else { return }
        perform(.submit(card: card, blockId: form.id, values: values), block: form.id)
    }

    func close(_ card: ContentCard) {
        guard !isSettling else { return }
        Task { _ = try? await send(.close(card: card)) } // the card leaves through `closed`
    }

    func open(_ url: URL, from card: ContentCard) {
        guard !isSettling else { return }
        noteActivity(card)
        page = WebPage(url: url)
    }

    private func perform(_ action: ContentAction, block: String) {
        guard !waiting.contains(block) else { return }
        waiting.insert(block)
        notices[block] = nil
        Task {
            defer { waiting.remove(block) }
            guard let result = try? await send(action) else {
                notices[block] = "Not sent. Please try again."
                return
            }
            switch result {
            case .accepted: break
            case .unknown: notices[block] = "No answer yet. You can try again."
            case .rejected(let rejection):
                switch rejection.reason {
                case .closed, .notOpen: break // the card's own state already says so
                case .invalid where !rejection.fieldErrors.isEmpty: fieldErrors = rejection.fieldErrors.mapValues(Self.message)
                case .rate: notices[block] = "One moment, then try again."
                case .tooLarge: notices[block] = "That is too long to send."
                case .invalid, .other: notices[block] = "That did not work. Please try again."
                @unknown default: notices[block] = "That did not work. Please try again."
                }
            @unknown default: break
            }
        }
    }

    private static func message(_ error: ContentRejection.FieldError) -> String {
        switch error {
        case .required: return "Please fill this in."
        case .email: return "This does not look like an email address."
        case .tel: return "This does not look like a phone number."
        case .tooLong: return "This is too long."
        case .other: return "Please check this."
        @unknown default: return "Please check this."
        }
    }
}

// MARK: - Cards

struct ContentCardsView: View {
    @ObservedObject var model: ContentCardsModel
    @SwiftUI.Environment(\.accessibilityReduceMotion) private var reduceMotion
    @SwiftUI.Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    /// Name the enclosing ScrollView's coordinate space with this.
    static let scrollSpace = "ContentCards.scroll"

    /// A card with nothing but one countdown. It comes first and stays at the top of the enclosing ScrollView
    /// while the other card scrolls under it: on a small phone the time left would otherwise scroll away.
    /// Not with VoiceOver: a touch on the countdown would find the covered button under it.
    private var clock: ContentCard? { model.cards.first(where: \.isClock) }

    var body: some View {
        let clock = clock
        let others = model.cards.filter { $0.id != clock?.id }
        VStack(spacing: 12) {
            if let clock { ContentCardView(card: clock, model: model).hidden() } // its place; the one to see is the overlay
            ForEach(others) { view(for: $0) }
        }
        .frame(maxWidth: .infinity)
        .overlay {
            GeometryReader { area in
                let above = others.isEmpty || voiceOver ? 0 : max(0, -area.frame(in: .named(Self.scrollSpace)).minY)
                VStack(spacing: 0) {
                    if let clock {
                        Color.clear.frame(maxHeight: above).layoutPriority(1) // gives way at the end of the cards
                        view(for: clock)
                            .id(clock.id)
                            .fixedSize(horizontal: false, vertical: true)
                            // an edge, for when another card is under it
                            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color(.separator), lineWidth: 0.5) }
                            .compositingGroup() // one shadow for the card, none behind its texts
                            .shadow(color: .black.opacity(others.isEmpty ? 0 : 0.12), radius: 6, y: 3)
                            .layoutPriority(2)
                            .accessibilitySortPriority(1) // read before the other card
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        // Takes the touches while the cards settle, so a press that starts now does nothing when it ends later either.
        // Nothing looks disabled, and scrolling still works.
        .overlay {
            if model.isSettling {
                Color.clear.contentShape(Rectangle()).onTapGesture {}.accessibilityHidden(true).transition(.identity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.cards.map(\.id))
        .onChange(of: model.cards.map(\.id)) { [old = model.cards.map(\.id)] ids in
            // say that a card arrived, without moving the VoiceOver focus
            guard let id = ids.first(where: { !old.contains($0) }), let card = model.cards.first(where: { $0.id == id }) else { return }
            UIAccessibility.post(notification: .announcement, argument: card.title.map { "New card: \($0)" } ?? "New card")
        }
        .sheet(item: $model.page) { SafariView(url: $0.url).ignoresSafeArea() }
    }

    private func view(for card: ContentCard) -> some View {
        ContentCardView(card: card, model: model)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
    }
}

private extension ContentCard {
    var isClock: Bool {
        guard blocks.count == 1, case .countdown = blocks[0] else { return false }
        return true
    }
}

private struct ContentCardView: View {
    let card: ContentCard
    @ObservedObject var model: ContentCardsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                if let title = card.title {
                    Text(verbatim: title).font(.headline).accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 0)
                Button { model.close(card) } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close card")
                .padding(.vertical, -12)
                .padding(.trailing, -12)
            }
            ForEach(Array(card.blocks.enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        // links inside a text: open them in the app
        .environment(\.openURL, OpenURLAction { url in
            model.open(url, from: card)
            return .handled
        })
    }

    @ViewBuilder private func view(for block: ContentBlock) -> some View {
        switch block {
        case .text(let b): TextBlock(block: b)
        case .image(let b): ImageBlock(block: b)
        case .link(let b): LinkButton(label: b.label, destination: b.destination) { model.open(b.destination.url, from: card) }
        case .list(let b): ListBlock(block: b, card: card, model: model)
        case .steps(let b): StepsBlock(block: b)
        case .choices(let b): ChoicesBlock(block: b, card: card, model: model)
        case .countdown(let b): CountdownBlock(block: b)
        case .form(let b): FormBlock(block: b, card: card, model: model)
        case .map(let b): MapBlock(block: b, card: card, model: model)
        case .unknown: EmptyView()
        @unknown default: EmptyView()
        }
    }
}

// MARK: - Blocks

private struct TextBlock: View {
    let block: ContentText

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let heading = block.heading { Text(verbatim: heading).font(.subheadline.weight(.semibold)) }
            ForEach(Array(block.body.enumerated()), id: \.offset) { _, paragraph in
                switch paragraph {
                case .paragraph(let spans): Text(Self.text(spans))
                case .bullets(let items):
                    ForEach(Array(items.enumerated()), id: \.offset) { _, spans in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(verbatim: "•").foregroundStyle(.secondary).accessibilityHidden(true)
                            Text(Self.text(spans))
                        }
                    }
                @unknown default: EmptyView()
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private static func text(_ spans: [ContentSpan]) -> AttributedString {
        spans.reduce(into: AttributedString()) { out, span in
            var run = AttributedString(span.text) // plain text: no Markdown
            if span.bold { run.inlinePresentationIntent = .stronglyEmphasized }
            run.link = span.link?.url
            out += run
            if let host = span.link?.host { out += AttributedString(" (\(host))") }
        }
    }
}

private struct ImageBlock: View {
    let block: ContentImage

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picture(url: block.url, ratio: ratio)
                .accessibilityElement()
                .accessibilityLabel(Text(verbatim: block.alt))
                .accessibilityAddTraits(.isImage)
            if let caption = block.caption { Text(verbatim: caption).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    private var ratio: CGFloat {
        guard let w = block.width, let h = block.height else { return 4 / 3 }
        return min(max(CGFloat(w) / CGFloat(h), 0.75), 3)
    }
}

/// A remote picture in a box of fixed proportions, so nothing jumps when it loads.
private struct Picture: View {
    let url: URL
    let ratio: CGFloat
    /// Off for maps: a round corner would cut off the copyright line at the bottom edge.
    var roundsBottom = true

    var body: some View {
        Color(.tertiarySystemFill)
            .aspectRatio(ratio, contentMode: .fit)
            .overlay {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFit()
                    } else if phase.error != nil {
                        Image(systemName: "photo").foregroundStyle(.secondary)
                    }
                }
            }
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 10, bottomLeadingRadius: roundsBottom ? 10 : 0,
                                              bottomTrailingRadius: roundsBottom ? 10 : 0, topTrailingRadius: 10, style: .continuous))
    }
}

private struct LinkButton: View {
    let label: String
    let destination: ContentDestination
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: label).font(.body.weight(.medium)).multilineTextAlignment(.leading)
                    Text(verbatim: destination.host).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isLink)
    }
}

private struct ListBlock: View {
    let block: ContentList
    let card: ContentCard
    @ObservedObject var model: ContentCardsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(block.rows) { row in
                if row.id != block.rows.first?.id { Divider() }
                HStack(spacing: 12) {
                    if let thumbnail = row.thumbnail {
                        Picture(url: thumbnail, ratio: 1).frame(width: 44, height: 44).accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: row.title)
                        if let subtitle = row.subtitle { Text(verbatim: subtitle).font(.footnote).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 0)
                    if let value = row.value { Text(verbatim: value).monospacedDigit().foregroundStyle(.secondary) }
                    if let button = row.button { action(button, row) }
                }
                .padding(.vertical, 8)
                .frame(minHeight: 44)
            }
            Notice(text: model.notices[block.id])
        }
    }

    @ViewBuilder private func action(_ button: ContentList.Button, _ row: ContentList.Row) -> some View {
        switch button.action {
        case .open(let destination):
            VStack(spacing: 0) {
                Button { model.open(destination.url, from: card) } label: { Text(verbatim: button.label).frame(minHeight: 32) }
                    .buttonStyle(.bordered)
                    .accessibilityHint(Text(verbatim: destination.host))
                Text(verbatim: destination.host).font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true)
            }
        case .pick:
            let picked = block.pickedRowId == row.id
            Button { model.pick(row, in: block, of: card) } label: {
                Label { Text(verbatim: button.label) } icon: { if picked { Image(systemName: "checkmark") } }.frame(minHeight: 32)
            }
            .buttonStyle(.bordered)
            .disabled(block.state != .open || model.waiting.contains(block.id))
            .accessibilityLabel(Text(verbatim: "\(button.label), \(row.title)"))
            .accessibilityAddTraits(picked ? .isSelected : [])
        @unknown default: EmptyView()
        }
    }
}

private struct StepsBlock: View {
    let block: ContentSteps

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(block.steps.enumerated()), id: \.element.id) { i, step in
                let current = block.current == i
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(verbatim: "\(i + 1)")
                        .font(.footnote.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(current ? Color.white : .secondary)
                        .frame(minWidth: 24, minHeight: 24)
                        .background(current ? Color.accentColor : Color(.tertiarySystemFill), in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: step.title).fontWeight(current ? .semibold : .regular)
                        if let detail = step.detail { Text(verbatim: detail).font(.footnote).foregroundStyle(.secondary) }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(current ? .isSelected : [])
            }
        }
    }
}

private struct ChoicesBlock: View {
    let block: ContentChoices
    let card: ContentCard
    @ObservedObject var model: ContentCardsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let prompt = block.prompt { Text(verbatim: prompt).font(.body.weight(.medium)) }
            ForEach(block.options) { option in
                if block.state == .open {
                    Button { model.choose(option, in: block, of: card) } label: { row(option) }
                        .buttonStyle(.plain)
                        .disabled(model.waiting.contains(block.id))
                } else {
                    // no longer a button, and not dimmed: the visitor reads the result
                    row(option)
                        .opacity(block.state == .expired ? 0.5 : 1)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(verbatim: option.label))
                        .accessibilityValue(mark(option)?.spoken ?? "")
                }
            }
            if let score = block.score { Text("\(score.right) of \(score.of) correct").font(.footnote).foregroundStyle(.secondary) }
            if block.state == .expired { Text("No longer open").font(.footnote).foregroundStyle(.secondary) }
            Notice(text: model.notices[block.id])
        }
    }

    private func row(_ option: ContentChoices.Option) -> some View {
        HStack {
            Text(verbatim: option.label).multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            if let mark = mark(option) { Image(systemName: mark.icon).foregroundStyle(mark.color) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            if let mark = mark(option) {
                RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(mark.color, lineWidth: 1.5)
            }
        }
        .contentShape(Rectangle())
    }

    /// Never by colour alone.
    private func mark(_ option: ContentChoices.Option) -> (icon: String, color: Color, spoken: String)? {
        guard block.state == .answered else { return nil }
        let selected = block.selectedOptionId == option.id
        if let correct = block.correctOptionId {
            if correct == option.id { return ("checkmark.circle.fill", .green, selected ? "Your answer, correct" : "Correct answer") }
            return selected ? ("xmark.circle.fill", .red, "Your answer, wrong") : nil
        }
        return selected ? ("checkmark", .accentColor, "Your answer") : nil
    }
}

private struct CountdownBlock: View {
    let block: ContentCountdown

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            if let label = block.label { Text(verbatim: label) }
            Spacer(minLength: 8)
            switch block.state {
            case .running:
                TimelineView(.periodic(from: block.endsAt, by: 1)) { time in
                    // at zero wait for the server: it says when the countdown has ended
                    let left = max(0, Int(block.endsAt.timeIntervalSince(time.date).rounded(.up)))
                    Text(verbatim: String(format: "%d:%02d", left / 60, left % 60)).font(.title2.weight(.semibold)).monospacedDigit()
                }
            case .ended: Text("Time is up").foregroundStyle(.secondary)
            case .cancelled: Text("Cancelled").foregroundStyle(.secondary)
            @unknown default: EmptyView()
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct FormBlock: View {
    let block: ContentForm
    let card: ContentCard
    @ObservedObject var model: ContentCardsModel
    @FocusState private var focus: String?

    var body: some View {
        switch block.state {
        case .submitted: Label("Sent", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .expired: Text("This form is closed").foregroundStyle(.secondary)
        case .open: form
        @unknown default: EmptyView()
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(block.fields) { field in
                let error = model.fieldErrors[field.id]
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: field.isRequired ? field.label : "\(field.label) (optional)").font(.footnote).foregroundStyle(.secondary)
                    input(field)
                        .focused($focus, equals: field.id)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(minHeight: 44)
                        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay { if error != nil { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.red) } }
                        .accessibilityLabel(Text(verbatim: field.label))
                        .accessibilityHint(error ?? "")
                    if let error { Text(verbatim: error).font(.footnote).foregroundStyle(.red).accessibilityHidden(true) }
                }
            }
            Button {
                focus = nil
                model.submit(block, of: card)
            } label: {
                Group { if model.waiting.contains(block.id) { ProgressView() } else { Text(verbatim: block.submitLabel) } }
                    .frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.waiting.contains(block.id))
            Notice(text: model.notices[block.id])
        }
    }

    @ViewBuilder private func input(_ field: ContentForm.Field) -> some View {
        let text = Binding(get: { model.drafts[field.id, default: ""] }, set: { model.type($0, in: field, of: card) })
        switch field.kind {
        case .textarea: TextField("", text: text, axis: .vertical).lineLimit(3...6)
        case .email:
            TextField("", text: text).keyboardType(.emailAddress).textContentType(.emailAddress)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
        case .tel: TextField("", text: text).keyboardType(.phonePad).textContentType(.telephoneNumber)
        case .text: TextField("", text: text).textContentType(field.purpose == .name ? .name : nil)
        @unknown default: TextField("", text: text)
        }
    }
}

private struct MapBlock: View {
    let block: ContentMap
    let card: ContentCard
    @ObservedObject var model: ContentCardsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let image = block.image { Picture(url: image, ratio: 2, roundsBottom: false).accessibilityHidden(true) }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: block.place).font(.body.weight(.medium))
                Text(verbatim: block.address).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
            }
            LinkButton(label: "Directions", destination: block.directions) { model.open(block.directions.url, from: card) }
        }
    }
}

private struct Notice: View {
    let text: String?
    var body: some View {
        if let text { Text(verbatim: text).font(.footnote).foregroundStyle(.secondary) }
    }
}

private struct SafariView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
