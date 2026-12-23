import SwiftUI
import UniformTypeIdentifiers

struct CertificateView: View {
    let launcher: Launcher
    @Environment(\.dismiss) private var dismiss
    @State private var file: URL?
    @State private var choosing = false
    @State private var password = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button(file?.lastPathComponent ?? "Choose certificate file", systemImage: "doc.badge.plus") { choosing = true }
                    SecureField("Password", text: $password)
                } footer: {
                    Text("A .p12 file with the certificate that signed XLauncher. It contains your private key: delete the file after importing it, and never share it.")
                }
            }
            .navigationTitle("Certificate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") { if let file, launcher.importCertificate(file, password: password) { dismiss() } }.disabled(file == nil)
                }
            }
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.pkcs12]) { if case .success(let url) = $0 { file = url } }
        }
    }
}

struct JITView: View {
    @State private var status: String?
    @State private var result: Result<Void, Error>?
    @State private var hasVPNApp = false
    @State private var isPaired = JIT.isPaired
    @State private var choosingPairing = false
    @State private var pairingProblem: String?

    var body: some View {
        List {
            Group {
                Section {
                    step("Clash Mi installed", done: hasVPNApp) { Link("Get it", destination: JIT.clashMi) }
                    if hasVPNApp {
                        Link("Add the loopback profile to Clash Mi", destination: JIT.clashMiProfile)
                        Link("Open Clash Mi and connect", destination: JIT.clashMiConnect)
                    }
                } header: { Text("1. Loopback VPN") } footer: {
                    Text("Lets this iPhone talk to its own debug service. Select loopback.yaml in Clash Mi and turn it on before opening an app with JIT.")
                }
                if #available(iOS 27, *) {
                    Section {
                        DisclosureGroup("How to set it up") { Text(JIT.automationSteps) }
                        Link("Open Shortcuts", destination: URL(string: "shortcuts://")!)
                    } header: { Text("Away from Wi-Fi, without seeing it") } footer: {
                        Text("iOS blocks JIT and iOS cards on mobile data. XLauncher sends itself a hidden notification, and these two automations then turn Mobile Data off for a few seconds and on again. Nothing shows on the screen.")
                    }
                }
                Section {
                    Link(destination: JIT.shortcut) { Label("Add XLauncher JIT shortcut", systemImage: "square.2.layers.3d") }
                    DisclosureGroup("What's inside") {
                        Text("1. Set Mobile Data to what XLauncher asks: off or on")
                        Text("2. Nothing, so it hands nothing back")
                    }
                } header: { Text("Away from Wi-Fi") } footer: {
                    Text(JIT.shortcutSafety + "\n\nOr make it yourself in Shortcuts: name it XLauncher JIT, add Set Mobile Data set to Shortcut Input, then Nothing.")
                }
                Section {
                    step("Paired", done: isPaired) { Link("Get idevice_pair", destination: JIT.pairingTool) }
                    Button(isPaired ? "Replace pairing file" : "Import pairing file", systemImage: "doc.badge.plus") { choosingPairing = true }
                    if let pairingProblem { Text(pairingProblem).foregroundStyle(.red) }
                } header: { Text("2. Pairing") } footer: {
                    Text("On a computer with this iPhone connected, open idevice_pair, choose Remote pairing, save the file, send it to this iPhone and import it here. Never share it. Do this again if an iOS update breaks JIT.")
                }
                .fileImporter(isPresented: $choosingPairing, allowedContentTypes: [.data]) { result in
                    do {
                        try JIT.importPairing(result.get())
                        pairingProblem = nil
                    } catch { pairingProblem = error.localizedDescription }
                    isPaired = JIT.isPaired
                }
                Section {
                    Button(status ?? "Test JIT", systemImage: "bolt.fill") { test() }.disabled(status != nil)
                    switch result {
                    case .success: Label("JIT is ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .failure(let error): Label(error.localizedDescription, systemImage: "xmark.circle.fill").foregroundStyle(.red)
                    case nil: EmptyView()
                    }
                } header: { Text("3. Test") } footer: {
                    Text("The first time after a restart this loads Apple's developer image, which can take a minute.")
                }
            }
            .clearRows()
        }
        .onBackdrop()
        .navigationTitle("JIT")
        .onAppear { isPaired = JIT.isPaired; hasVPNApp = UIApplication.shared.canOpenURL(JIT.clashMiConnect) }
    }

    private func step(_ name: String, done: Bool, @ViewBuilder otherwise: () -> some View) -> some View {
        HStack {
            Label(name, systemImage: done ? "checkmark.circle.fill" : "circle").foregroundStyle(done ? Color.green : Color.primary)
            Spacer()
            if !done { otherwise() }
        }
    }

    private func test() {
        result = nil
        status = "Testing"
        Task {
            defer { status = nil }
            do {
                try await JIT.prepare { text in Task { @MainActor in if status != nil { status = text } } }
                result = .success(())
            } catch { result = .failure(error) }
        }
    }
}
