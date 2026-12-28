import SwiftUI

/// In the Updater: sign in once, and XLauncher renews itself when 2 days are left. The day counter stays above it,
/// for when this fails and the PC has to renew.
struct AutoRenewalCard: View {
    let signing: SigningInfo?
    @State private var signsIn = false
    @State private var signsOut = false
    private var renewal: Renewal { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Automatic renewal", systemImage: "arrow.triangle.2.circlepath").font(.headline)
            if let appleID = renewal.appleID {
                LabeledContent("Signed in as", value: appleID)
                if let signing {
                    LabeledContent("Last renewal", value: signing.signed.formatted(date: .abbreviated, time: .shortened))
                    LabeledContent("Next", value: "From \((signing.expires - 2 * 86400).formatted(date: .abbreviated, time: .shortened))")
                }
                if let step = renewal.step {
                    ProgressView { Text(step) }
                } else if let error = renewal.lastError, signing.map({ $0.signed < renewal.lastTry ?? .distantFuture }) ?? true { // not one from before the last renewal, which ends XLauncher
                    Label(error, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.orange)
                }
                HStack {
                    Button("Renew now", systemImage: "arrow.clockwise") { Task { await renewal.renew() } }.buttonStyle(.glassProminent)
                    Button("Sign out", role: .destructive) { signsOut = true }.buttonStyle(.glass)
                }
                .disabled(renewal.step != nil)
                Text("Renewing closes XLauncher at the end; open it again. Your apps and data stay. Needs the loopback VPN, as JIT does.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("Sign in with the Apple account that signs XLauncher, and it renews itself every week, without the PC.")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("Sign in", systemImage: "person.crop.circle") { signsIn = true }.buttonStyle(.glassProminent)
            }
            DisclosureGroup("Advanced") { AdvancedRenewalSettings() }.font(.subheadline)
        }
        .card()
        .sheet(isPresented: $signsIn) { SignInView() }
        .confirmationDialog("Sign out?", isPresented: $signsOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { renewal.signOut() }
        } message: { Text("XLauncher forgets your password and stops renewing itself. Renew from the PC again.") }
    }
}

/// Everything Apple or the helper server changed on others in late 2026, so it can be changed without a new build.
private struct AdvancedRenewalSettings: View {
    @AppStorage(Anisette.serverKey) private var server = ""
    @AppStorage(ClientIdentity.clientInfoKey) private var clientInfo = ""
    @AppStorage(ClientIdentity.userAgentKey) private var userAgent = ""
    @AppStorage(ClientIdentity.contentTypeKey) private var contentType = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            field("Helper server (anisette)", Anisette.servers[0], $server)
            field("X-MMe-Client-Info", ClientIdentity.standard.clientInfo, $clientInfo)
            field("User-Agent", ClientIdentity.standard.userAgent, $userAgent)
            field("Content-Type", ClientIdentity.standard.contentType, $contentType)
            Text("Empty uses the default shown, and several others when it is down. Your own helper server means Apple sends a new code. You can run your own: search for anisette-v3-server.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.top, 8)
    }

    private func field(_ title: String, _ standard: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            TextField(standard, text: text).textInputAutocapitalization(.never).autocorrectionDisabled().font(.footnote.monospaced())
        }
    }
}

/// Waits for the code Apple sent while sign-in runs.
@MainActor @Observable final class CodePrompt {
    private(set) var waiting = false
    private(set) var bySMS = false
    private var continuation: CheckedContinuation<AppleAuth.SecondFactor?, Never>?

    func ask(bySMS: Bool) async -> AppleAuth.SecondFactor? {
        await withCheckedContinuation { continuation in
            self.continuation?.resume(returning: nil)
            self.continuation = continuation
            self.bySMS = bySMS
            waiting = true
        }
    }

    func answer(_ answer: AppleAuth.SecondFactor?) {
        waiting = false
        continuation?.resume(returning: answer)
        continuation = nil
    }
}

struct SignInView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var appleID = ""
    @State private var password = ""
    @State private var code = ""
    @State private var working = false
    @State private var error: String?
    @State private var prompt = CodePrompt()

    var body: some View {
        NavigationStack {
            Form {
                if prompt.waiting {
                    Section {
                        TextField("6-digit code", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode)
                        Button("Continue") { prompt.answer(.code(code)); code = "" }.disabled(code.count < 6)
                        if !prompt.bySMS { Button("Send the code by SMS instead") { prompt.answer(.sms) } }
                    } footer: {
                        Text(prompt.bySMS ? "Apple sent a code to your phone number." : "Apple sent a code to your other devices. None came? Settings > your name > Sign-In & Security > Two-Factor Authentication > Get Verification Code.")
                    }
                    .clearRows()
                } else {
                    Section {
                        TextField("Apple Account", text: $appleID).textContentType(.username).keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        SecureField("Password", text: $password).textContentType(.password)
                    } footer: {
                        Text("The account that signs XLauncher on the PC. It stays on this iPhone, in the Keychain, so XLauncher can renew itself while you are not looking. A helper server makes the device data Apple asks for: it sees that data, not your password.")
                    }
                    .clearRows()
                    if let error { Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }.clearRows() }
                }
            }
            .onBackdrop()
            .disabled(working && !prompt.waiting)
            .navigationTitle("Automatic renewal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { prompt.answer(nil); dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if working { ProgressView() } else { Button("Sign in", action: signIn).disabled(appleID.isEmpty || password.isEmpty) }
                }
            }
        }
    }

    private func signIn() {
        working = true
        error = nil
        let prompt = prompt
        Task {
            do {
                try await Renewal.shared.signIn(appleID.trimmingCharacters(in: .whitespaces), password: password) { await prompt.ask(bySMS: $0) }
                dismiss()
            } catch { self.error = error.localizedDescription }
            prompt.answer(nil)
            working = false
        }
    }
}
