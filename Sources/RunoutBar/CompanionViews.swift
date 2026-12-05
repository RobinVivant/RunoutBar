import AppKit
import CoreImage.CIFilterBuiltins
import RunoutCore
import SwiftUI
import UniformTypeIdentifiers

struct CompanionCard: View {
    @Environment(AppModel.self) private var model

    @State private var showAPNsEditor = false
    @State private var teamID = ""
    @State private var keyID = ""
    @State private var bundleID = "com.robinvivant.runout-bar"
    @State private var pickedKeyURL: URL?
    @State private var apnsError: String?
    @State private var showPorts = false
    @State private var localPortText = ""
    @State private var httpsPortText = ""
    @State private var pushFeedback: [String: String] = [:]

    var body: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 9) {
                header
                Toggle(isOn: Binding(
                    get: { model.companionSettings.enabled },
                    set: { enabled in Task { await model.setCompanionEnabled(enabled) } }
                )) {
                    Text("Enable iOS Companion API")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                if let error = model.companionError {
                    Text(error)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.red)
                }

                if model.companionSettings.enabled {
                    networkSection
                    pairingSection
                    apnsSection
                    if !model.companionDevices.isEmpty {
                        devicesSection
                    }
                }
            }
        }
        .onAppear {
            if let existing = model.apnsConfig {
                teamID = existing.teamID
                keyID = existing.keyID
                bundleID = existing.bundleID
            }
            localPortText = String(model.companionSettings.port)
            httpsPortText = String(model.companionSettings.tailscaleHTTPSPort)
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "iphone.gen3.radiowaves.left.and.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("iOS Companion")
                .font(.system(size: 12, weight: .semibold))
            Spacer()
            if model.companionError != nil {
                Pill(text: "Error", color: Palette.red)
            } else if model.companionRunning {
                Pill(text: "Serving", color: Palette.ok)
            } else if model.companionSettings.enabled {
                Pill(text: "Starting", color: Palette.amber)
            } else {
                Pill(text: "Off", color: .secondary)
            }
        }
    }

    private var networkSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if !model.tailscaleStatus.installed {
                    Text("Tailscale CLI not found")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                } else if !model.tailscaleStatus.online {
                    Text("Tailscale offline")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.amber)
                } else if model.tailscaleStatus.serveConfigured, let url = model.tailscaleStatus.serveURL {
                    Text(url)
                        .font(.system(size: 10.5).monospaced())
                        .foregroundStyle(Palette.ok)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text(model.tailscaleStatus.dnsName ?? "Tailscale online (Serve off)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                if model.tailscaleStatus.serveConfigured {
                    Pill(text: "Auto-served", color: Palette.ok)
                } else if model.tailscaleStatus.installed {
                    Button {
                        Task { await model.configureTailscaleServe() }
                    } label: {
                        if model.tailscaleConfiguring {
                            ProgressView().controlSize(.mini)
                        } else {
                            Text("Configure Serve")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(model.tailscaleConfiguring || model.demo)
                }
                Button {
                    Task { await model.refreshCompanionNetworkStatus() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Refresh Tailscale & Wi-Fi status")
            }

            if let setupURLString = model.tailscaleServeSetupURL, let setupURL = URL(string: setupURLString) {
                HStack(spacing: 6) {
                    Button {
                        NSWorkspace.shared.open(setupURL)
                    } label: {
                        Label("Open Tailscale Admin to Enable Serve", systemImage: "arrow.up.right.square")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)

                    Button("Retry") {
                        Task { await model.configureTailscaleServe() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }

            Toggle(isOn: Binding(
                get: { model.companionSettings.allowLocalNetwork },
                set: { allow in Task { await model.setCompanionAllowLocalNetwork(allow) } }
            )) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Allow local Wi-Fi (Bonjour)")
                        .font(.system(size: 11, weight: .medium))
                    if model.companionSettings.allowLocalNetwork, let localURL = model.companionLocalURL {
                        Text(localURL)
                            .font(.system(size: 10).monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            DisclosureGroup(isExpanded: $showPorts) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Local port").font(.system(size: 9.5)).foregroundStyle(.secondary)
                        TextField("47890", text: $localPortText)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 10.5).monospaced())
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tailscale HTTPS").font(.system(size: 9.5)).foregroundStyle(.secondary)
                        TextField("8445", text: $httpsPortText)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 10.5).monospaced())
                    }
                    Button("Apply") {
                        let lp = UInt16(localPortText) ?? model.companionSettings.port
                        let hp = UInt16(httpsPortText) ?? model.companionSettings.tailscaleHTTPSPort
                        Task { await model.setCompanionPorts(local: lp, tailscaleHTTPS: hp) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .padding(.top, 12)
                }
                .padding(.top, 4)
            } label: {
                Text("Ports: :\(model.companionPort ?? model.companionSettings.port) · Tailscale :\(model.companionSettings.tailscaleHTTPSPort)")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var pairingSection: some View {
        Divider().opacity(0.4)
        if let link = model.pairingPayload?.deepLinkURL {
            HStack(alignment: .top, spacing: 10) {
                if let qr = QRCodeRenderer.makeImage(from: link.absoluteString) {
                    Image(nsImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 96, height: 96)
                        .padding(5)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text("Scan in Runout iOS")
                        .font(.system(size: 11, weight: .semibold))
                    Text("Contains endpoint URLs and Bearer token.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        Button("Copy Link") {
                            model.copy(link.absoluteString)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)

                        Button("Rotate Token") {
                            Task { await model.regenerateCompanionToken() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(model.demo)
                    }
                }
            }
        } else {
            HStack(spacing: 6) {
                Image(systemName: "qrcode")
                    .foregroundStyle(.secondary)
                Text("Configure Tailscale Serve or enable Local Wi-Fi to generate the pairing QR.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var apnsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().opacity(0.4)
            HStack(spacing: 6) {
                Image(systemName: "bell.badge")
                    .font(.system(size: 11))
                    .foregroundStyle(model.apnsConfig?.isValid == true ? Palette.ok : .secondary)
                if let apns = model.apnsConfig, apns.isValid {
                    Text("APNs Push Key · \(apns.keyID)")
                        .font(.system(size: 11, weight: .medium))
                } else {
                    Text("APNs Push Key not set")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(showAPNsEditor ? "Hide" : (model.apnsConfig == nil ? "Configure" : "Edit")) {
                    showAPNsEditor.toggle()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            if showAPNsEditor {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        TextField("Team ID", text: $teamID)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 10.5).monospaced())
                        TextField("Key ID", text: $keyID)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 10.5).monospaced())
                    }
                    TextField("Bundle ID", text: $bundleID)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 10.5).monospaced())
                    HStack(spacing: 6) {
                        Button(pickedKeyURL?.lastPathComponent ?? "Choose .p8 File...") {
                            pickAPNsFile()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)

                        Button("Save Key") {
                            saveAPNs()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                        .disabled(pickedKeyURL == nil || keyID.trimmingCharacters(in: .whitespaces).isEmpty || model.demo)

                        if model.apnsConfig != nil {
                            Button("Clear", role: .destructive) {
                                model.clearAPNsConfig()
                                showAPNsEditor = false
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                    if let apnsError {
                        Text(apnsError)
                            .font(.system(size: 10))
                            .foregroundStyle(Palette.red)
                    }
                }
                .padding(7)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    private var devicesSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Divider().opacity(0.4)
            Text("Paired Devices")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
            ForEach(model.companionDevices) { device in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Image(systemName: "iphone")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Text(device.name)
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                        Text(device.apnsEnvironment.rawValue)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if device.apnsToken != nil {
                            Button("Test") {
                                Task {
                                    let res = await model.sendTestPushToDevice(device.id)
                                    pushFeedback[device.id] = res.message
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .disabled(model.apnsConfig?.isValid != true || model.demo)
                        } else {
                            Text("No token")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                        }
                        Button {
                            model.removeCompanionDevice(device.id)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 10))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                    if let fb = pushFeedback[device.id] {
                        Text(fb)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func pickAPNsFile() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let p8 = UTType(filenameExtension: "p8") {
            panel.allowedContentTypes = [p8, .text, .data]
        }
        if panel.runModal() == .OK, let url = panel.url {
            pickedKeyURL = url
            // Apple downloads AuthKey_<KEYID>.p8 by default; auto-fill Key ID when present.
            let base = url.deletingPathExtension().lastPathComponent
            if keyID.trimmingCharacters(in: .whitespaces).isEmpty, base.hasPrefix("AuthKey_") {
                keyID = String(base.dropFirst("AuthKey_".count))
            }
        }
    }

    private func saveAPNs() {
        guard let url = pickedKeyURL else { return }
        apnsError = nil
        do {
            try model.importAPNsKey(from: url, teamID: teamID, keyID: keyID, bundleID: bundleID)
            showAPNsEditor = false
        } catch {
            apnsError = error.localizedDescription
        }
    }
}

struct SubscriptionCard: View {
    @Environment(AppModel.self) private var model
    var accountID: String

    @State private var editing = false
    @State private var planName = ""
    @State private var status: SubscriptionRecord.Status = .active
    @State private var cycle: SubscriptionRecord.BillingCycle = .monthly
    @State private var date = Date().addingTimeInterval(30 * 86_400)
    @State private var priceText = ""

    var body: some View {
        let existing = model.subscriptions[accountID]
        Card(padding: 9) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: "calendar.badge.clock")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text("Subscription dates")
                        .font(.system(size: 11.5, weight: .semibold))
                    Spacer()
                    if !editing {
                        Button(existing == nil ? "Add" : "Edit") {
                            load(existing)
                            editing = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }

                if editing {
                    TextField("Plan (e.g. Claude Max 20x)", text: $planName)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11))
                    HStack(spacing: 6) {
                        Picker("", selection: $status) {
                            ForEach(SubscriptionRecord.Status.allCases, id: \.self) { s in
                                Text(s.title).tag(s)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.mini)

                        Picker("", selection: $cycle) {
                            ForEach(SubscriptionRecord.BillingCycle.allCases, id: \.self) { c in
                                Text(c.title).tag(c)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.mini)

                        TextField("$/mo", text: $priceText)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 10.5).monospaced())
                            .frame(width: 64)
                    }
                    DatePicker(
                        status == .active ? "Renews" : "Ends",
                        selection: $date,
                        displayedComponents: [.date]
                    )
                    .font(.system(size: 10.5))
                    .controlSize(.small)

                    HStack(spacing: 6) {
                        Button("Save") {
                            save()
                            editing = false
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                        .disabled(model.demo)

                        if existing != nil {
                            Button("Remove", role: .destructive) {
                                model.deleteSubscription(accountID: accountID)
                                editing = false
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .disabled(model.demo)
                        }

                        Button("Cancel") {
                            editing = false
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    }
                } else if let existing {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(existing.planName?.isEmpty == false ? existing.planName! : existing.status.title)
                                .font(.system(size: 11, weight: .medium))
                            Spacer()
                            if let price = existing.formattedPrice {
                                Text("\(price)/\(existing.billingCycle == .yearly ? "yr" : "mo")")
                                    .font(.system(size: 10.5).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if let effective = existing.effectiveDate {
                            let verb = existing.status == .active ? "Renews" : "Ends"
                            let days = existing.daysRemaining(at: model.now) ?? 0
                            HStack {
                                Text("\(verb) \(Format.day(effective))")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(days <= 3 ? Palette.amber : .secondary)
                                Spacer()
                                Text(days >= 0 ? "in \(Int(ceil(days)))d" : "past")
                                    .font(.system(size: 10).monospacedDigit())
                                    .foregroundStyle(days <= 1 ? Palette.red : .secondary)
                            }
                        }
                    }
                } else {
                    Text("Track renewal or cancellation dates for reminders on Mac & iPhone.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func load(_ existing: SubscriptionRecord?) {
        if let existing {
            planName = existing.planName ?? ""
            status = existing.status
            cycle = existing.billingCycle
            date = existing.effectiveDate ?? Date().addingTimeInterval(30 * 86_400)
            if let minor = existing.priceMinor {
                let major = minor / pow(10, Double(existing.exponent))
                priceText = String(format: "%.2f", major)
            } else {
                priceText = ""
            }
        } else {
            planName = ""
            status = .active
            cycle = .monthly
            date = Date().addingTimeInterval(30 * 86_400)
            priceText = ""
        }
    }

    private func save() {
        let trimmedPlan = planName.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedPrice = Double(priceText.replacingOccurrences(of: "$", with: "").trimmingCharacters(in: .whitespaces))
        let record = SubscriptionRecord(
            id: accountID,
            planName: trimmedPlan.isEmpty ? nil : trimmedPlan,
            status: status,
            billingCycle: cycle,
            renewsAt: status == .active ? date : nil,
            endsAt: status == .active ? nil : date,
            priceMinor: parsedPrice.map { $0 * 100 },
            currency: "USD",
            exponent: 2
        )
        model.upsertSubscription(record)
    }
}

private enum QRCodeRenderer {
    static func makeImage(from string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 6, y: 6))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
