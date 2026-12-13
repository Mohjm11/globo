//  CoParentingViews.swift
//  Co-Parenting UI: status card + Nudge Friend (Living Room) and the full hub (invite, approve, play, nudge).
//  Target membership: App only.

import SwiftUI

// MARK: - Card on the Living Room

struct CoParentStatusCard: View {
    @Environment(AppState.self) private var app
    @Environment(StoreManager.self) private var store
    @Environment(CoParentingStore.self) private var coStore
    var onOpen: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Co-Parenting", systemImage: "person.2.fill").font(Theme.Typography.bubble)
                Spacer()
                Button("Open", action: onOpen).font(Theme.Typography.button)
            }
            if coStore.isLoadingLink {
                LoadingSkeleton(label: "Loading co-parenting status") {
                    Capsule().frame(width: 184, height: 13)
                }
            } else {
                Text(summary).font(Theme.Typography.caption)
            }

            if coStore.status == .active {
                Menu {
                    ForEach(NudgeKind.allCases, id: \.self) { kind in
                        Button(kind.text) { Task { await coStore.sendNudge(kind) } }
                    }
                } label: {
                    Label("Nudge Friend", systemImage: "bell.badge.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(PillButtonStyle(fill: Theme.Palette.blush))
            }
        }
        .cardStyle()
    }

    private var summary: String {
        guard coStore.isAvailable else { return "Raise a blob with a friend. Cloud service not set up in this build yet." }
        switch coStore.status {
        case nil: return "Upgrade to Pro & invite your best friend for free, or join a friend's blob."
        case .invitePending: return "Invite sent. Waiting for your friend to enter the code."
        case .awaitingApproval: return coStore.role == .host ? "A friend entered your code. Tap Open to accept." : "Waiting for your friend to accept."
        case .active: return "You're co-parenting \(coStore.blob?.name ?? "a blob"). Streak \(coStore.blob?.streak ?? 0)."
        case .graceReadOnly: return "View only for now. Blobo Pro needs renewing."
        case .frozen: return "Frozen until Blobo Pro is renewed."
        default: return "Tap Open to see your shared blob."
        }
    }
}

// MARK: - Hub

struct CoParentingHubView: View {
    @Environment(AppState.self) private var app
    @Environment(StoreManager.self) private var store
    @Environment(CoParentingStore.self) private var coStore
    @Environment(\.dismiss) private var dismiss

    @State private var showPaywall = false
    @State private var code = ""
    @State private var state = SharedStore.load()
    private let time = TimeOfDay()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if !coStore.isAvailable {
                        notConfiguredCard
                    } else if coStore.isLoadingLink {
                        linkSkeleton
                    } else if let link = coStore.link, let status = coStore.status {
                        linkContent(link, status)
                    } else if state.together?.mode == .readOnly, state.together?.linkID == nil {
                        endedCard
                    } else {
                        hostCard
                        joinCard
                    }
                    if coStore.isBusy && !coStore.isLoadingLink { ProgressView() }
                }
                .disabled(coStore.isPerformingAction)
                .padding()
            }
            .background(Theme.Palette.oat)
            .foregroundStyle(Theme.Palette.espresso)
            .navigationTitle("Co-Parenting")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .refreshable { await coStore.refresh(account: app.account); state = SharedStore.load() }
            .task(id: app.account?.signedInAt) {
                state = SharedStore.load()
                await coStore.refresh(account: app.account)
                if !Task.isCancelled { state = SharedStore.load() }
            }
            .sheet(isPresented: $showPaywall) { PaywallView(trigger: .coParenting) }
            .alert("Co-Parenting", isPresented: Binding(get: { coStore.errorMessage != nil },
                                                        set: { if !$0 { coStore.errorMessage = nil } })) {
                Button("OK") {}
            } message: { Text(coStore.errorMessage ?? "") }
        }
    }

    private var linkSkeleton: some View {
        LoadingSkeleton(label: "Loading co-parenting details") {
            VStack(spacing: 16) {
                ForEach(0..<2) { _ in
                    VStack(spacing: 10) {
                        Capsule().frame(width: 164, height: 24)
                        Capsule().frame(width: 216, height: 16)
                        Capsule().frame(width: 146, height: 40)
                    }
                    .frame(maxWidth: .infinity)
                    .cardStyle()
                }
            }
        }
    }

    // MARK: No link yet

    private var notConfiguredCard: some View {
        VStack(spacing: 8) {
            Text("Almost there").font(Theme.Typography.title)
            Text("The cloud service isn't set up in this build yet. Add your Supabase project in BackendConfig.swift to turn Co-Parenting on.")
                .font(Theme.Typography.vocab).multilineTextAlignment(.center)
        }
        .cardStyle()
    }

    private var hostCard: some View {
        VStack(spacing: 10) {
            Text("Adopt a blob with a friend").font(Theme.Typography.title)
            Text("Upgrade to Pro & Invite Your Best Friend for FREE. You subscribe once, your friend plays at no cost.")
                .font(Theme.Typography.vocab).multilineTextAlignment(.center)
            Button(store.isPro ? "Create invite code" : "Upgrade to Pro") {
                if store.isPro {
                    Task {
                        await coStore.createInvite(account: app.account, store: store)
                        await PushRegistrar.requestAndRegister()
                    }
                } else {
                    showPaywall = true
                }
            }
            .buttonStyle(PillButtonStyle(fill: Theme.Palette.honey))
        }
        .cardStyle()
    }

    private var joinCard: some View {
        VStack(spacing: 10) {
            Text("I have an invite code").font(Theme.Typography.title)
            TextField("6-digit code", text: $code)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.center)
                .font(.system(.title2, design: .rounded, weight: .bold))
                .padding(12)
                .background(Theme.Palette.cream, in: Capsule())
                .onChange(of: code) { _, new in code = String(new.filter(\.isNumber).prefix(6)) }
            Button("Join for free") {
                Task {
                    await coStore.join(code: code, account: app.account)
                    await PushRegistrar.requestAndRegister()
                }
            }
            .buttonStyle(PillButtonStyle(fill: Theme.Palette.sage))
            .disabled(code.count != 6 || coStore.isBusy)
            .opacity(code.count == 6 ? 1 : 0.45)
            Text("Joining is always free. Your friend approves you before you can play.")
                .font(Theme.Typography.caption).opacity(0.7).multilineTextAlignment(.center)
        }
        .cardStyle()
    }

    private var endedCard: some View {
        VStack(spacing: 10) {
            Text("This shared blob ended").font(Theme.Typography.title)
            Text("You can keep a free solo copy of it on this phone, or remove it.")
                .font(Theme.Typography.vocab).multilineTextAlignment(.center)
            HStack {
                Button("Keep a copy") { coStore.keepLocalCopy(); state = SharedStore.load() }
                    .buttonStyle(PillButtonStyle(fill: Theme.Palette.sage))
                Button("Remove") { coStore.discardTogether(); state = SharedStore.load() }
                    .buttonStyle(PillButtonStyle(fill: Theme.Palette.cream))
            }
        }
        .cardStyle()
    }

    // MARK: Existing link

    @ViewBuilder
    private func linkContent(_ link: CoParentLink, _ status: LinkStatus) -> some View {
        switch status {
        case .invitePending(let expires):
            VStack(spacing: 12) {
                Text("Your invite code").font(Theme.Typography.title)
                Text(link.invite?.code ?? "------")
                    .font(.system(size: 44, weight: .bold, design: .rounded)).tracking(6)
                Text("Expires in \(Text(expires, style: .timer))").font(Theme.Typography.caption)
                if let code = link.invite?.code {
                    ShareLink(item: "Join my blob! Open Blobo > Co-Parenting > enter code \(code). It's free for you. (Valid 30 minutes)") {
                        Label("Share invite", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PillButtonStyle(fill: Theme.Palette.butter))
                }
                Button("Cancel invite") { Task { await coStore.decline(account: app.account) } }
                    .font(Theme.Typography.button)
            }
            .cardStyle()

        case .awaitingApproval:
            VStack(spacing: 12) {
                if coStore.role == .host {
                    Text("A friend entered your code").font(Theme.Typography.title)
                    Text("Only accept someone you know.").font(Theme.Typography.vocab)
                    HStack {
                        Button("Accept") { Task { await coStore.approve(account: app.account) } }
                            .buttonStyle(PillButtonStyle(fill: Theme.Palette.sage))
                        Button("Decline") { Task { await coStore.decline(account: app.account) } }
                            .buttonStyle(PillButtonStyle(fill: Theme.Palette.cream))
                    }
                } else {
                    Text("Waiting for your friend").font(Theme.Typography.title)
                    Text("They need to accept you before you can play together.").font(Theme.Typography.vocab)
                    Button("Cancel request") { Task { await coStore.leave(account: app.account) } }
                        .font(Theme.Typography.button)
                }
            }
            .multilineTextAlignment(.center)
            .cardStyle()

        case .active, .graceReadOnly, .frozen:
            activeContent(status)

        default:
            EmptyView()
        }
    }

    private func activeContent(_ status: LinkStatus) -> some View {
        let isHost = coStore.role == .host
        let blob = coStore.blob
        let cached = state.together?.linkID == coStore.link?.id ? state.together : nil
        return VStack(spacing: 16) {
            banner(status, isHost: isHost)

            VStack(spacing: 8) {
                ZStack {
                    RoomBackdrop.pastel(time: time, theme: Catalog.effectiveRoom(state, isPro: store.isPro))
                    BlobFigure(mood: state.together.map { MoodResolver.mood(together: $0, at: .now) } ?? .idle,
                               outfit: blob?.outfit ?? cached?.outfit ?? .none,
                               skin: Color(hex: blob?.skinHex ?? cached?.skinHex ?? 0xF7E5A3), lighting: time)
                        .padding(.horizontal, 60).padding(.top, 12)
                }
                .frame(height: 200)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                Text(blob?.name ?? cached?.name ?? "Our blob").font(Theme.Typography.title)
                HStack(spacing: 16) {
                    Label("\(blob?.streak ?? cached?.streak ?? 0)-day streak", systemImage: "flame.fill")
                    if let total = blob?.totalCoins {
                        Label("\(total) coins together", systemImage: "star.circle.fill")
                    } else if let total = cached?.syncedTotalCoins {
                        Label("\(total) coins together at last sync", systemImage: "star.circle.fill")
                    }
                }
                .font(Theme.Typography.caption)
            }
            .cardStyle()

            if status == .active {
                VStack(spacing: 10) {
                    Text("Send a nudge").font(Theme.Typography.bubble)
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        ForEach(NudgeKind.allCases, id: \.self) { kind in
                            Button(kind.text) { Task { await coStore.sendNudge(kind) } }
                                .buttonStyle(PillButtonStyle(fill: Theme.Palette.blush))
                                .font(Theme.Typography.caption)
                        }
                    }
                    Text("Add a Blobo widget and choose “Our blob” to answer words together.")
                        .font(Theme.Typography.fine).opacity(0.7).multilineTextAlignment(.center)
                }
                .cardStyle()

                outfitPicker
            }

            Button(isHost ? "Remove friend" : "Leave this blob", role: .destructive) {
                Task { isHost ? await coStore.removeGuest(account: app.account)
                              : await coStore.leave(account: app.account) }
            }
            .font(Theme.Typography.button)
        }
    }

    private var outfitPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Dress our blob").font(Theme.Typography.bubble)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(BlobOutfit.allCases.filter { outfit in
                        guard let item = Catalog.items.first(where: { $0.outfit == outfit }) else { return false }
                        return ShopEngine.isOwned(item, state: state, isPro: store.isPro)
                    }) { outfit in
                        Button(outfit.displayName) { Task { await coStore.setAppearance(outfit: outfit) } }
                            .buttonStyle(PillButtonStyle(fill: coStore.blob?.outfit == outfit ? Theme.Palette.sage : Theme.Palette.cream))
                            .font(Theme.Typography.caption)
                    }
                }
            }
        }
        .cardStyle()
    }

    @ViewBuilder
    private func banner(_ status: LinkStatus, isHost: Bool) -> some View {
        switch status {
        case .graceReadOnly(let until):
            VStack(spacing: 8) {
                Text(isHost ? "Your Blobo Pro ended" : "Your friend's Blobo Pro ended").font(Theme.Typography.bubble)
                Text("View only until \(until.formatted(date: .abbreviated, time: .omitted)). Then the blob freezes until Pro is renewed.")
                    .font(Theme.Typography.caption).multilineTextAlignment(.center)
                if isHost { Button("Renew Blobo Pro") { showPaywall = true }.buttonStyle(PillButtonStyle(fill: Theme.Palette.honey)) }
            }
            .cardStyle()
        case .frozen:
            VStack(spacing: 8) {
                Text("Frozen").font(Theme.Typography.bubble)
                Text(isHost ? "Renew Blobo Pro and everything resumes automatically." : "It resumes automatically when your friend renews Blobo Pro.")
                    .font(Theme.Typography.caption).multilineTextAlignment(.center)
                if isHost { Button("Renew Blobo Pro") { showPaywall = true }.buttonStyle(PillButtonStyle(fill: Theme.Palette.honey)) }
            }
            .cardStyle()
        default:
            EmptyView()
        }
    }
}
