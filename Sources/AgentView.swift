import SwiftUI

/// Settings of Agent and what waits for an answer. Shown in its own window (Agent.show).
struct AgentView: View {
    @Bindable private var agent = Agent.shared
    @AppStorage("theme") private var theme = ThemeColor.standard

    var body: some View {
        NavigationStack(path: $agent.path) {
            List {
                Group {
                    if agent.isOn { waiting }
                    pairing
                }
                .clearRows()
            }
            .onBackdrop()
            .navigationTitle("Agent")
            .toolbar { ToolbarItem(placement: .primaryAction) { Button("Close", systemImage: "xmark") { agent.hide() } } }
            .navigationDestination(for: String.self) { id in
                if let request = agent.requests.first(where: { $0.id == id }) { AgentRequestView(request: request).id(id) } else { ContentUnavailableView("Answered", systemImage: "checkmark.circle") }
            }
        }
        .tint(theme.color)
        .alert(agent.problem ?? "", isPresented: Binding(get: { agent.problem != nil }, set: { if !$0 { agent.problem = nil } })) {}
    }

    private var waiting: some View {
        Section("Waiting for you") {
            if agent.requests.isEmpty { Text("Nothing right now.").foregroundStyle(.secondary) }
            ForEach(agent.requests) { request in
                NavigationLink(value: request.id) {
                    HStack(spacing: 12) {
                        AgentIcon(size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(request.questions?.first?.question ?? request.title).lineLimit(2)
                            Text([request.agent, request.place].compactMap(\.self).joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private var pairing: some View {
        Section {
            if let code = agent.code {
                LabeledContent("Pairing code") { Text(code).font(.body.monospaced().bold()).textSelection(.enabled) }
                Button("Turn off", role: .destructive) { agent.turnOff() }
            } else {
                Button("Turn on") { Task { await agent.turnOn() } }
            }
        } footer: {
            Text(agent.isOn ? "Run tools/agent pair on your PC and check that it shows the same code. Turning Agent off makes the PC's pairing useless."
                 : "Agents on your PC, such as Claude Code, can ask you things here and get your answer. Only the PC you pair can send, only this iPhone can answer, and a permission needs Face ID.")
        }
    }
}

/// The picture the PC sent when it paired.
struct AgentIcon: View {
    let size: CGFloat

    var body: some View {
        Group {
            if let icon = Agent.icon { Image(uiImage: icon).resizable() } else {
                Image(systemName: "sparkles").font(.system(size: size * 0.45, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: size, height: size).background(.orange.gradient)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: size / 4))
        .accessibilityHidden(true)
    }
}

private struct AgentRequestView: View {
    let request: Agent.Request
    @State private var chosen: [Int: Set<Int>] = [:]
    @State private var typed: [Int: String] = [:]
    @State private var message = ""
    @State private var sending = false

    private var questions: [Agent.Request.Question] { request.questions ?? [] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    AgentIcon(size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(request.agent).font(.headline)
                        if let place = request.place { Text(place).font(.subheadline).foregroundStyle(.secondary) }
                    }
                }
                if request.kind != .questions { Text(request.title).font(.title2.bold()) }
                if let text = request.text { Text(LocalizedStringKey(text)).textSelection(.enabled) }
                if let detail = request.detail {
                    Text(detail).font(.footnote.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14).background(.black.opacity(0.35), in: .rect(cornerRadius: 16))
                }
                ForEach(request.images ?? [], id: \.self) { name in
                    if let image = UIImage(contentsOfFile: Agent.shared.file(name, of: request).path) {
                        Image(uiImage: image).resizable().scaledToFit().clipShape(.rect(cornerRadius: 16)).frame(maxWidth: .infinity, maxHeight: 320).accessibilityLabel("Picture from \(request.agent)")
                    }
                }
                ForEach(questions.indices, id: \.self) { question($0) }
                if request.kind == .permission { TextField("Say why, if you deny", text: $message, axis: .vertical).padding(14).background(.ultraThinMaterial, in: .rect(cornerRadius: 16)) }
            }
            .padding()
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Backdrop())
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { buttons.controlSize(.large).padding().disabled(sending) }
    }

    @ViewBuilder private var buttons: some View {
        switch request.kind {
        case .permission:
            HStack {
                Button(role: .destructive) { send { await Agent.shared.deny(request, message: message) } } label: { Text("Deny").frame(maxWidth: .infinity) }.buttonStyle(.glass)
                Button { send { await Agent.shared.allow(request) } } label: { Label("Allow", systemImage: "faceid").frame(maxWidth: .infinity) }.buttonStyle(.glassProminent)
            }
        case .questions:
            Button { send { await Agent.shared.answer(request, with: answers) } } label: { Text("Send").frame(maxWidth: .infinity) }
                .buttonStyle(.glassProminent).disabled(answers.count < questions.count)
        case .notice:
            Button { Agent.shared.dismiss(request) } label: { Text("Done").frame(maxWidth: .infinity) }.buttonStyle(.glassProminent)
        }
    }

    private func send(_ work: @escaping () async -> Void) {
        sending = true
        Task { await work(); sending = false }
    }

    /// As Claude Code wants them: the labels, several joined with a comma, or the typed text.
    private var answers: [String: String] {
        var all: [String: String] = [:]
        for (i, question) in questions.enumerated() {
            let own = (typed[i] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = (chosen[i] ?? []).sorted().map { question.options[$0].label } + (own.isEmpty ? [] : [own])
            if !parts.isEmpty { all[question.question] = parts.joined(separator: ", ") }
        }
        return all
    }

    private func question(_ i: Int) -> some View {
        let question = questions[i], many = question.multiSelect == true
        return VStack(alignment: .leading, spacing: 12) {
            Text(question.question).font(.title3.bold())
            if many { Text("Choose all that fit.").font(.footnote).foregroundStyle(.secondary) }
            ForEach(question.options.indices, id: \.self) { n in
                let option = question.options[n], on = chosen[i]?.contains(n) == true
                Button {
                    if many { chosen[i, default: []].formSymmetricDifference([n]) } else { chosen[i] = [n]; typed[i] = "" }
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: on ? (many ? "checkmark.square.fill" : "checkmark.circle.fill") : (many ? "square" : "circle")).foregroundStyle(.tint).font(.title3)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(option.label).font(.body.weight(.medium))
                            if let text = option.description, !text.isEmpty { Text(text).font(.subheadline).foregroundStyle(.secondary) }
                            if let preview = option.preview, !preview.isEmpty { ScrollView(.horizontal) { Text(preview).font(.caption2.monospaced()).fixedSize() } }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            TextField(question.options.isEmpty ? "Your answer" : "Something else", text: Binding(get: { typed[i] ?? "" }, set: { typed[i] = $0; if !many, !$0.isEmpty { chosen[i] = [] } }), axis: .vertical)
                .padding(12).background(.black.opacity(0.2), in: .rect(cornerRadius: 12))
        }
        .card()
    }
}
