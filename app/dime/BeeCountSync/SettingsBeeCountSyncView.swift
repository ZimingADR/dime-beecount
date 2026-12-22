//
//  SettingsBeeCountSyncView.swift
//  dime
//
//  Settings page for configuring optional self-hosted sync & attachment preferences.
//  Follows Dime's native Settings visual style and neutral naming.
//

import SwiftUI

struct SettingsBeeCountSyncView: View {
    @ObservedObject private var sync = BeeCountSyncCoordinator.shared
    @AppStorage(DataController.iCloudSyncEnabledKey, store: UserDefaults(suiteName: "group.com.rafaelsoh.dime"))
    private var iCloudSyncEnabled: Bool = true

    @State private var serverURLInput = ""
    @State private var emailInput = ""
    @State private var passwordInput = ""
    @State private var isAuthenticating = false
    @State private var authMessage: String?

    @State private var twoFACode = ""
    @State private var twoFAMethod = "totp"
    @State private var showReplaceConfirm = false
    @State private var cacheClearedMessage: String?

    var body: some View {
        VStack(spacing: 0) {
                // Enable toggle
                VStack(spacing: 0) {
                    Toggle(isOn: Binding(
                        get: { sync.isEnabled },
                        set: { newValue in
                            sync.isEnabled = newValue
                            if newValue {
                                iCloudSyncEnabled = false
                            }
                        }
                    )) {
                        Text(bcString("sync.enable"))
                            .font(.app(.body))
                            .foregroundColor(Color.PrimaryText)
                    }
                    .tint(.green)
                    .frame(minHeight: .settingsRowHeight)
                }
                .settingsSectionRows()

                SettingsSectionFooter(verbatim: bcString("sync.enable.footer"))

                // Server & account
                SettingsSectionHeader(LocalizedStringKey(bcString("sync.section.server")))
                    .padding(.top, .settingsHeaderSpacing)

                VStack(spacing: 0) {
                    if sync.isLoggedIn {
                        HStack(spacing: 12) {
                            Image(systemName: "person.crop.circle.fill.badge.checkmark")
                                .foregroundColor(Color.IncomeGreen)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(bcFormat("sync.signedInAs", sync.userEmail ?? ""))
                                    .font(.app(.body, weight: .medium))
                                    .foregroundColor(Color.PrimaryText)
                                Text(sync.baseURL)
                                    .font(.app(.caption))
                                    .foregroundColor(Color.SubtitleText)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                Task { await sync.signOut() }
                            } label: {
                                Text(bcString("sync.signOut"))
                                    .font(.app(.subheadline, weight: .semibold))
                                    .foregroundColor(Color.AlertRed)
                            }
                        }
                        .padding(.vertical, 12)
                    } else {
                        TextField(bcString("sync.server.placeholder"), text: $serverURLInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .font(.app(.body))
                            .foregroundColor(Color.PrimaryText)
                            .frame(minHeight: .settingsRowHeight)

                        TextField(bcString("sync.email"), text: $emailInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.emailAddress)
                            .font(.app(.body))
                            .foregroundColor(Color.PrimaryText)
                            .frame(minHeight: .settingsRowHeight)

                        SecureField(bcString("sync.password"), text: $passwordInput)
                            .font(.app(.body))
                            .foregroundColor(Color.PrimaryText)
                            .frame(minHeight: .settingsRowHeight)

                        Button {
                            performSignIn()
                        } label: {
                            HStack {
                                if isAuthenticating {
                                    ProgressView().scaleEffect(0.85)
                                }
                                Text(bcString("sync.signIn"))
                                    .font(.app(.body, weight: .semibold))
                                    .foregroundColor(Color.PrimaryText)
                            }
                            .frame(maxWidth: .infinity, minHeight: .settingsRowHeight)
                        }
                        .disabled(isAuthenticating || serverURLInput.isEmpty || emailInput.isEmpty || passwordInput.isEmpty)
                    }
                }
                .settingsSectionRows()

                if let authMessage, !authMessage.isEmpty {
                    SettingsSectionFooter(verbatim: authMessage)
                }

                // Ledger & account mapping
                if sync.isLoggedIn {
                    SettingsSectionHeader(LocalizedStringKey(bcString("sync.section.ledger")))
                        .padding(.top, .settingsHeaderSpacing)

                    VStack(spacing: 0) {
                        HStack {
                            Text(bcString("sync.ledger"))
                                .font(.app(.body))
                                .foregroundColor(Color.PrimaryText)
                            Spacer()
                            Picker("", selection: Binding(
                                get: { sync.selectedLedgerId ?? "" },
                                set: { newId in
                                    sync.selectedLedgerId = newId.isEmpty ? nil : newId
                                    sync.selectedLedgerName = sync.ledgers.first(where: { $0.ledger_id == newId })?.displayName
                                }
                            )) {
                                if sync.ledgers.isEmpty {
                                    Text(bcString("sync.ledger.none")).tag("")
                                }
                                ForEach(sync.ledgers) { ledger in
                                    Text(ledger.displayName).tag(ledger.ledger_id)
                                }
                            }
                            .labelsHidden()
                        }
                        .frame(minHeight: .settingsRowHeight)

                        Button {
                            Task { await sync.refreshLedgers() }
                        } label: {
                            HStack {
                                Text(bcString("sync.ledger.refresh"))
                                    .font(.app(.body))
                                    .foregroundColor(Color.PrimaryText)
                                Spacer()
                                Image(systemName: "arrow.clockwise")
                                    .foregroundColor(Color.SubtitleText)
                            }
                            .frame(minHeight: .settingsRowHeight)
                        }

                        Button {
                            Task { await sync.performInitialSync(mode: .mergeWithBackup) }
                        } label: {
                            HStack {
                                Text(bcString("sync.initial.merge"))
                                    .font(.app(.body))
                                    .foregroundColor(Color.PrimaryText)
                                Spacer()
                                Image(systemName: "arrow.triangle.merge")
                                    .foregroundColor(Color.SubtitleText)
                            }
                            .frame(minHeight: .settingsRowHeight)
                        }
                        .disabled(sync.selectedLedgerId == nil)

                        Button {
                            showReplaceConfirm = true
                        } label: {
                            HStack {
                                Text(bcString("sync.initial.cloudOnly"))
                                    .font(.app(.body))
                                    .foregroundColor(Color.AlertRed)
                                Spacer()
                                Image(systemName: "icloud.and.arrow.down")
                                    .foregroundColor(Color.AlertRed)
                            }
                            .frame(minHeight: .settingsRowHeight)
                        }
                        .disabled(sync.selectedLedgerId == nil)
                    }
                    .settingsSectionRows()

                    SettingsSectionFooter(verbatim: bcString("sync.initial.footer"))
                }

                // Sync status & actions
                SettingsSectionHeader(LocalizedStringKey(bcString("sync.section.status")))
                    .padding(.top, .settingsHeaderSpacing)

                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        Image(systemName: statusIconName)
                            .font(.app(.body, weight: .semibold))
                            .foregroundColor(statusIconColor)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(sync.status.displayText)
                                .font(.app(.body, weight: .medium))
                                .foregroundColor(Color.PrimaryText)

                            if let err = sync.lastError, case .error = sync.status {
                                Text(err)
                                    .font(.app(.caption))
                                    .foregroundColor(Color.AlertRed)
                            }

                            if let last = sync.lastSyncedAt {
                                Text(bcFormat("sync.lastSynced", last.formatted(.relative(presentation: .named))))
                                    .font(.app(.footnote))
                                    .foregroundColor(Color.SubtitleText)
                            }

                            Text("\(bcFormat("sync.pending.items", sync.pendingOutboxCount)) · \(bcFormat("sync.pending.attachments", sync.pendingAttachmentCount))")
                                .font(.app(.caption))
                                .foregroundColor(Color.SubtitleText)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 12)

                    Button {
                        Task { await sync.syncNow() }
                    } label: {
                        HStack {
                            Text(bcString("sync.now"))
                                .font(.app(.body, weight: .medium))
                                .foregroundColor(Color.PrimaryText)
                            Spacer()
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .foregroundColor(Color.SubtitleText)
                        }
                        .frame(minHeight: .settingsRowHeight)
                    }
                    .disabled(!sync.isEnabled || !sync.isLoggedIn || sync.selectedLedgerId == nil)

                    Button {
                        Task { await sync.syncNow(forcePullRestore: true) }
                    } label: {
                        HStack {
                            Text(bcString("sync.fullResync"))
                                .font(.app(.body))
                                .foregroundColor(Color.PrimaryText)
                            Spacer()
                            Image(systemName: "arrow.down.circle")
                                .foregroundColor(Color.SubtitleText)
                        }
                        .frame(minHeight: .settingsRowHeight)
                    }
                    .disabled(!sync.isEnabled || !sync.isLoggedIn || sync.selectedLedgerId == nil)
                }
                .settingsSectionRows()

                // Attachment preferences
                SettingsSectionHeader(LocalizedStringKey(bcString("sync.section.attachments")))
                    .padding(.top, .settingsHeaderSpacing)

                VStack(spacing: 0) {
                    Toggle(isOn: $sync.wifiOnlyAttachments) {
                        Text(bcString("sync.wifiOnly"))
                            .font(.app(.body))
                            .foregroundColor(Color.PrimaryText)
                    }
                    .tint(.green)
                    .frame(minHeight: .settingsRowHeight)

                    Toggle(isOn: $sync.autoAttachScannedReceipts) {
                        Text(bcString("sync.autoAttachReceipts"))
                            .font(.app(.body))
                            .foregroundColor(Color.PrimaryText)
                    }
                    .tint(.green)
                    .frame(minHeight: .settingsRowHeight)

                    HStack {
                        Text(bcString("sync.cache.usage"))
                            .font(.app(.body))
                            .foregroundColor(Color.PrimaryText)
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: sync.localCacheBytes, countStyle: .file))
                            .font(.app(.body))
                            .foregroundColor(Color.SubtitleText)
                    }
                    .frame(minHeight: .settingsRowHeight)

                    Button {
                        let freed = sync.clearSyncedOriginalCache()
                        cacheClearedMessage = bcFormat("sync.cache.cleared", ByteCountFormatter.string(fromByteCount: freed, countStyle: .file))
                    } label: {
                        HStack {
                            Text(bcString("sync.cache.clear"))
                                .font(.app(.body))
                                .foregroundColor(Color.PrimaryText)
                            Spacer()
                            Image(systemName: "trash")
                                .foregroundColor(Color.SubtitleText)
                        }
                        .frame(minHeight: .settingsRowHeight)
                    }
                }
                .settingsSectionRows()

                if let cacheClearedMessage {
                    SettingsSectionFooter(verbatim: cacheClearedMessage)
                }
        }
        .padding(.bottom, 24)
        .modifier(SettingsSubviewModifier(title: LocalizedStringKey(bcString("sync.title"))))
        .onAppear {
            if serverURLInput.isEmpty {
                serverURLInput = sync.baseURL
            }
            if emailInput.isEmpty {
                emailInput = sync.userEmail ?? ""
            }
            sync.refreshCounts()
        }
        .alert(bcString("sync.confirm.cloudReplace.title"), isPresented: $showReplaceConfirm) {
            Button(bcString("sync.confirm.cancel"), role: .cancel) {}
            Button(bcString("sync.confirm.replace"), role: .destructive) {
                Task { await sync.performInitialSync(mode: .replaceLocalWithCloud) }
            }
        } message: {
            Text(bcString("sync.confirm.cloudReplace.message"))
        }
        .sheet(isPresented: $sync.requires2FA) {
            NavigationView {
                Form {
                    Section {
                        Picker("", selection: $twoFAMethod) {
                            Text(bcString("sync.2fa.method.totp")).tag("totp")
                            Text(bcString("sync.2fa.method.recovery")).tag("recovery_code")
                        }
                        .pickerStyle(.segmented)

                        TextField(bcString("sync.2fa.message"), text: $twoFACode)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    Section {
                        Button(bcString("sync.2fa.verify")) {
                            performVerify2FA()
                        }
                        .disabled(twoFACode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isAuthenticating)
                    }
                }
                .navigationTitle(bcString("sync.2fa.title"))
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(bcString("sync.confirm.cancel")) {
                            sync.requires2FA = false
                        }
                    }
                }
            }
        }
    }

    private var statusIconName: String {
        switch sync.status {
        case .off: return "icloud.slash.fill"
        case .idle: return "server.rack"
        case .syncing, .uploadingAttachments: return "arrow.triangle.2.circlepath.circle.fill"
        case .upToDate: return "checkmark.circle.fill"
        case .error: return "exclamationmark.triangle.fill"
        }
    }

    private var statusIconColor: Color {
        switch sync.status {
        case .upToDate: return Color.IncomeGreen
        case .error: return Color.AlertRed
        case .off, .idle, .syncing, .uploadingAttachments: return Color.SubtitleText
        }
    }

    private func performSignIn() {
        isAuthenticating = true
        authMessage = nil
        Task {
            defer { isAuthenticating = false }
            do {
                try await sync.signIn(serverURL: serverURLInput, email: emailInput, password: passwordInput)
                passwordInput = ""
            } catch BeeCountAPIError.twoFactorRequired {
                authMessage = nil
            } catch {
                authMessage = error.localizedDescription
            }
        }
    }

    private func performVerify2FA() {
        isAuthenticating = true
        Task {
            defer { isAuthenticating = false }
            do {
                try await sync.verify2FA(method: twoFAMethod, code: twoFACode)
                twoFACode = ""
                passwordInput = ""
            } catch {
                authMessage = error.localizedDescription
            }
        }
    }
}
