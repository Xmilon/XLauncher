import SwiftUI

struct PhoneControlView: View {
    private let control = PhoneControl.shared
    @State private var copied = false

    var body: some View {
        List {
            Group {
                Section {
                    Toggle(isOn: Binding(get: { control.isOn || control.step != nil }, set: { on in if on { Task { await control.turnOn() } } else { control.turnOff() } })) {
                        Label(control.step ?? (control.isOn ? "On" : "Off"), systemImage: "hand.tap.fill")
                    }
                    .disabled(control.step != nil)
                    if let problem = control.problem { Text(problem).foregroundStyle(.red) }
                } footer: {
                    Text("An agent on this iPhone, such as Claude Code in a Linux app, can then see the screen, tap and type in every app, without a computer. Needs JIT set up, the loopback VPN on, and Wi-Fi. It works until you turn it off or close XLauncher.")
                }
                Section {
                    Button(copied ? "Copied" : "Copy the setup command", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        UIPasteboard.general.string = control.setupCommand
                        copied = true
                    }
                    .disabled(control.token.isEmpty)
                    Button("Lock out old agents", systemImage: "key.slash", role: .destructive) { try? control.newToken(); copied = false }.disabled(control.token.isEmpty)
                } header: { Text("Claude Code") } footer: {
                    Text("Run the command once in the Linux terminal, then start claude there. It contains a key to your whole iPhone: don't share it. Turn this on once to create the key.")
                }
                if !control.actions.isEmpty {
                    Section("What it did") {
                        ForEach(control.actions) { action in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(action.text)
                                Text(action.date.formatted(date: .omitted, time: .standard)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .clearRows()
        }
        .onBackdrop()
        .navigationTitle("Phone control")
    }
}
