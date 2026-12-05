@preconcurrency import AVFoundation
import RunoutDomain
import SwiftUI
import UIKit

struct PairingView: View {
    @Environment(CompanionStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var discovery = BonjourDiscovery()
    @State private var pairingString = ""
    @State private var tailscaleURL = ""
    @State private var localURL = ""
    @State private var token = ""
    @State private var hostName = ""
    @State private var errorMessage: String?
    @State private var probing = false
    @State private var showScanner = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    scannerCard
                    bonjourCard
                    manualCard
                    demoButton
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 28)
            }
            .navigationTitle("Pair Runout Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if store.endpointConfig.hasRemoteURL || store.isDemoMode {
                        Button("Close") { dismiss() }
                    }
                }
            }
            .onAppear {
                discovery.start()
                tailscaleURL = store.endpointConfig.tailscaleURL ?? ""
                localURL = store.endpointConfig.localURL ?? ""
                hostName = store.endpointConfig.hostName
            }
            .onDisappear {
                discovery.stop()
            }
        }
    }

    private var scannerCard: some View {
        GlassCard(cornerRadius: 22, padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "qrcode.viewfinder")
                        .font(.title3)
                        .foregroundStyle(RunoutPalette.cyan)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Scan QR from Mac")
                            .font(.headline.weight(.semibold))
                        Text("Open Runout Bar -> Sources -> iOS Companion on your Mac.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if showScanner {
                    QRScannerRepresentable { scanned in
                        showScanner = false
                        handleScannedOrPasted(scanned)
                    } onError: { msg in
                        showScanner = false
                        errorMessage = msg
                    }
                    .frame(height: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    Button("Close Camera") {
                        showScanner = false
                    }
                    .buttonStyle(.glass)
                } else {
                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            Button {
                                showScanner = true
                            } label: {
                                Label("Scan QR Code", systemImage: "camera.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glassProminent)

                            Button {
                                if let text = UIPasteboard.general.string {
                                    handleScannedOrPasted(text)
                                }
                            } label: {
                                Label("Paste Link", systemImage: "doc.on.clipboard")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glass)
                        }
                    }
                }
            }
        }
    }

    private var bonjourCard: some View {
        GlassCard(cornerRadius: 22, padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "wifi")
                        .foregroundStyle(RunoutPalette.ok)
                    Text("Same Wi-Fi Discovery")
                        .font(.headline.weight(.semibold))
                    Spacer()
                    if discovery.isSearching {
                        ProgressView().controlSize(.mini)
                    }
                }

                if discovery.hosts.isEmpty {
                    Text("No Macs advertising _runoutbar._tcp nearby yet. Enable \"Allow local Wi-Fi\" in Runout Bar.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(discovery.hosts) { mac in
                        Button {
                            hostName = mac.name
                            if let url = mac.urlString {
                                localURL = url
                            }
                        } label: {
                            HStack {
                                Image(systemName: "desktopcomputer")
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mac.name)
                                        .font(.subheadline.weight(.medium))
                                    Text(mac.urlString ?? "Resolving...")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "arrow.down.left.circle")
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var manualCard: some View {
        GlassCard(cornerRadius: 22, padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Manual / Pairing Link")
                    .font(.headline.weight(.semibold))

                TextField("runoutbar://pair?...", text: $pairingString)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .font(.caption.monospaced())

                if !pairingString.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button("Use Pairing Link") {
                        handleScannedOrPasted(pairingString)
                    }
                    .buttonStyle(.glassProminent)
                }

                Divider().opacity(0.35)

                TextField("Tailscale URL (https://mac.tailnet.ts.net:8445)", text: $tailscaleURL)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .font(.caption.monospaced())

                TextField("Local Wi-Fi URL (http://192.168.x.y:47890)", text: $localURL)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .font(.caption.monospaced())

                SecureField("Bearer Token", text: $token)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .font(.caption.monospaced())

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(RunoutPalette.red)
                }

                Button {
                    Task { await connectManually() }
                } label: {
                    if probing {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        Text("Connect & Pair")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.glassProminent)
                .disabled(probing)
            }
        }
    }

    private var demoButton: some View {
        Button {
            store.enableDemoMode()
            dismiss()
        } label: {
            Text("Try Interactive Demo Mode")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
    }

    private func handleScannedOrPasted(_ raw: String) {
        errorMessage = nil
        if let payload = PairingPayload(qrString: raw) {
            Task {
                await store.pair(with: payload)
                dismiss()
            }
        } else {
            errorMessage = "That text was not a valid Runout pairing QR or link."
        }
    }

    private func connectManually() async {
        errorMessage = nil
        let ts = tailscaleURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let lan = localURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let tok = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ts.isEmpty || !lan.isEmpty else {
            errorMessage = "Enter a Tailscale HTTPS URL or a Local Wi-Fi URL."
            return
        }
        guard !tok.isEmpty else {
            errorMessage = "Enter the Bearer token from your Mac."
            return
        }

        probing = true
        defer { probing = false }
        var detectedHost = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        if detectedHost.isEmpty || detectedHost == "Mac" {
            for raw in [lan, ts] where !raw.isEmpty {
                if let url = URL(string: raw), let health = try? await CompanionAPIClient.probeHealth(baseURL: url) {
                    detectedHost = health.hostName
                    break
                }
            }
        }
        let payload = PairingPayload(
            tailscaleURL: ts.isEmpty ? nil : ts,
            localURL: lan.isEmpty ? nil : lan,
            token: tok,
            hostName: detectedHost.isEmpty ? "Mac" : detectedHost
        )
        await store.pair(with: payload)
        dismiss()
    }
}

private struct QRScannerRepresentable: UIViewControllerRepresentable {
    var onScanned: @MainActor (String) -> Void
    var onError: @MainActor (String) -> Void

    func makeUIViewController(context: Context) -> QRScannerViewController {
        let vc = QRScannerViewController()
        vc.onScanned = onScanned
        vc.onError = onError
        return vc
    }

    func updateUIViewController(_ uiViewController: QRScannerViewController, context: Context) {}
}

@MainActor
private final class QRScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onScanned: (@MainActor (String) -> Void)?
    var onError: (@MainActor (String) -> Void)?

    private var captureSession: AVCaptureSession?
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var didEmit = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        startCamera()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let session = captureSession
        DispatchQueue.global(qos: .userInitiated).async {
            session?.stopRunning()
        }
    }

    private func startCamera() {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        if status == .denied || status == .restricted {
            onError?("Camera permission denied. Paste the pairing link below instead.")
            return
        }
        guard let device = AVCaptureDevice.default(for: .video) else {
            onError?("No camera available. Paste the pairing link below instead.")
            return
        }
        do {
            let input = try AVCaptureDeviceInput(device: device)
            let session = AVCaptureSession()
            guard session.canAddInput(input) else {
                onError?("Could not access camera input.")
                return
            }
            session.addInput(input)

            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else {
                onError?("Could not read QR metadata.")
                return
            }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
            output.metadataObjectTypes = [.qr]

            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            layer.frame = view.bounds
            view.layer.addSublayer(layer)
            self.captureSession = session
            self.previewLayer = layer

            DispatchQueue.global(qos: .userInitiated).async {
                session.startRunning()
            }
        } catch {
            onError?("Camera unavailable: \(error.localizedDescription)")
        }
    }

    nonisolated func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = obj.stringValue, !value.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self, !self.didEmit else { return }
            self.didEmit = true
            let session = self.captureSession
            DispatchQueue.global(qos: .userInitiated).async {
                session?.stopRunning()
            }
            self.onScanned?(value)
        }
    }
}
