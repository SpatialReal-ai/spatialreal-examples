import SpatialRealSDK
import SwiftUI

struct ContentView: View {
    @StateObject private var model = ChatModel()

    var body: some View {
        VStack(spacing: 12) {
            AvatarContainer(view: model.container)
                .aspectRatio(4 / 5, contentMode: .fit)
                .frame(maxHeight: 320)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12))

            HStack {
                Button("Start") { Task { await model.start() } }
                    .disabled(model.state != .idle)
                Button("End") { Task { await model.end() } }
                    .disabled(model.state != .live)
                Spacer()
                Text(model.state?.rawValue ?? "loading")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.bordered)

            // What a visitor could do in your app, told to the agent
            HStack {
                Button("Open pricing page") {
                    Task { await model.tell("The visitor opened the pricing page.") }
                }
                Button("Fail a payment") {
                    Task { await model.tell("The visitor's payment failed: the card was declined.", respond: true) }
                }
                Spacer()
            }
            .buttonStyle(.bordered)
            .disabled(model.state != .live)

            if let message = model.message {
                Text(message).foregroundStyle(.red)
            }

            // The agent's cards, then the captions, in one ScrollView: a countdown card stays at its top
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: 12) {
                        if let cards = model.cards {
                            ContentCardsView(model: cards)
                        }
                        Captions(lines: model.lines)
                    }
                }
                .coordinateSpace(name: ContentCardsView.scrollSpace)
                // Follow the newest caption, but never scroll a card away
                .onChange(of: model.lines.last?.text) { _ in
                    guard model.cards?.cards.isEmpty ?? true, let last = model.lines.last else { return }
                    withAnimation { scroll.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
        .padding()
        .background(Color(.systemGroupedBackground))   // so the cards stand out
        // Create the session once the view is on screen
        .task { await model.create() }
        .onDisappear { Task { await model.release() } }
    }
}

/// What both sides said
struct Captions: View {
    let lines: [ChatModel.Line]

    var body: some View {
        VStack(spacing: 6) {
            ForEach(lines) { line in
                Text(line.text)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(line.role == .user ? Color.blue.opacity(0.15) : Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .frame(maxWidth: .infinity, alignment: line.role == .user ? .trailing : .leading)
            }
        }
    }
}

/// Shows the UIView the SDK draws into
struct AvatarContainer: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}
