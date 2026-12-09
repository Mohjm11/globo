//  PaywallView.swift
//  Blobo Pro paywall: "Invite Your Best Friend for FREE" hook, plan cards,
//  Restore Purchases, and auto-renewal disclosure.
//  Target membership: App only.

import SwiftUI
import StoreKit

enum PaywallTrigger {
    case general, coParenting, moreLanguages, widgetFrequency
}

struct RestorePurchasesButton: View {
    @Environment(StoreManager.self) private var store
    @Environment(AppState.self) private var app
    @Binding var message: String?
    @State private var working = false
    @State private var showSignIn = false
    @State private var resumeRestore = false

    var body: some View {
        Button {
            if app.purchaseAccount != nil || app.allowsDeviceOnlyPro {
                restore()
            } else {
                showSignIn = true
            }
        } label: {
            HStack {
                Text("Restore Purchases")
                if working { ProgressView() }
            }
        }
        .disabled(store.storeActionInProgress || working)
        .sheet(isPresented: $showSignIn, onDismiss: {
            if resumeRestore {
                resumeRestore = false
                restore()
            }
        }) {
            SignInSheet(forPurchase: true) { resumeRestore = true }
        }
    }

    private func restore() {
        guard !working else { return }
        working = true
        Task {
            defer { working = false }
            message = await store.restore().message
        }
    }
}

struct PaywallView: View {
    var trigger: PaywallTrigger = .general

    @Environment(StoreManager.self) private var store
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var selected: ProProduct = .annual
    @State private var busy = false
    @State private var message: String?
    @State private var legal: PolicyKind?
    @State private var manageSubscriptions = false
    @State private var showSignIn = false

    private let time = TimeOfDay()
    private var showFriendPass: Bool { app.socialFeaturesEnabled }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            LightingBackdrop(time: time)
            ScrollView {
                VStack(spacing: 18) {
                    RestorePurchasesButton(message: $message)
                        .buttonStyle(PillButtonStyle(fill: Theme.Palette.cream))
                    hero
                    if store.isPro { proActiveCard } else {
                        perks
                        plans
                        fineprint
                        legalLinks
                        if app.purchaseAccount != nil || app.allowsDeviceOnlyPro {
                            cta
                        } else {
                            Button("Sign in for Blobo Pro") { showSignIn = true }
                                .buttonStyle(PillButtonStyle(fill: Theme.Palette.honey))
                        }
                    }
                    if store.isPro { legalLinks }
                }
                .padding(.horizontal, 20)
                .padding(.top, 56)
                .padding(.bottom, 32)
            }
            Button { dismiss() } label: {
                Image(systemName: "xmark.circle.fill").font(.title).symbolRenderingMode(.hierarchical)
            }
            .padding(16)
            .accessibilityLabel("Close")
        }
        .foregroundStyle(Theme.Palette.espresso)
        .sheet(item: $legal) { PolicyView(kind: $0) }
        .sheet(isPresented: $showSignIn) { SignInSheet(forPurchase: true) }
        .manageSubscriptionsSheet(isPresented: $manageSubscriptions)
        .onChange(of: manageSubscriptions) { _, showing in
            if !showing { Task { await store.refreshEntitlements() } }
        }
        .alert("Blobo Pro", isPresented: Binding(get: { message != nil },
                                                set: { if !$0 { message = nil } })) {
            Button("OK") {}
        } message: { Text(message ?? "") }
    }

    // MARK: Hero

    private var hero: some View {
        VStack(spacing: 12) {
            HStack(spacing: -10) {
                BlobFigure(mood: .happy, outfit: app.profile?.outfit ?? .frenchBeret,
                           skin: app.profile?.skin ?? Theme.Palette.butter, lighting: time)
                if showFriendPass {
                    BlobFigure(mood: .happy, outfit: .hachimaki, skin: Theme.Palette.sky, lighting: time)
                }
            }
            .frame(height: 130)
            .overlay(alignment: .top) {
                if showFriendPass {
                    HeartMark().frame(width: 28, height: 26).offset(y: -4)
                }
            }

            Text(headline).font(Theme.Typography.display)
                .multilineTextAlignment(.center)
            Text(subhead).font(Theme.Typography.vocab)
                .multilineTextAlignment(.center).opacity(0.8)
        }
    }

    private var headline: String {
        if store.isPro { return "You're on Blobo Pro" }
        if showFriendPass { return "Upgrade to Pro & Invite Your Best Friend for FREE" }
        return "Unlock Blobo Pro"
    }

    private var subhead: String {
        if store.isPro { return "Thanks for supporting a tiny indie app." }
        switch trigger {
        case .moreLanguages: return "Raise a blob in every language, side by side."
        case .widgetFrequency: return "Choose exactly how often your blob asks."
        case .coParenting where showFriendPass:
            return "Co-parent a blob together. You subscribe once, your friend plays free."
        default:
            return showFriendPass ? "One Pro plan, two blob parents. Your friend never pays."
                                  : "Everything your blob can do, unlocked."
        }
    }

    // MARK: Perks

    private var perks: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showFriendPass {
                perk("person.2.fill", "Co-Parenting + 1 Free Friend Pass", highlight: true)
            }
            perk("globe", "Unlimited languages and multi-blob home screen widgets")
            perk("speaker.wave.2.fill", "Hear native pronunciation on tap")
            perk("sparkles", "VIP outfits and dreamy rooms: Parisian Rooftop Café, Tokyo Rainy Lo-Fi Window, Kyoto Zen Garden")
            perk("star.circle.fill", "2× coin multiplier")
            perk("snowflake", "Unlimited streak freezes and blob revives")
            perk("clock.fill", "Choose how often your blob asks")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
        .onChange(of: store.products.map(\.id), initial: true) { _, ids in
            if !ids.contains(selected.rawValue),
               let first = ids.first.flatMap(ProProduct.init(rawValue:)) {
                selected = first
            }
        }
    }

    private func perk(_ symbol: String, _ text: String, highlight: Bool = false) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .frame(width: 30, height: 30)
                .background(highlight ? Theme.Palette.honey : Theme.Palette.sage.opacity(0.6), in: Circle())
            Text(text).font(highlight ? Theme.Typography.bubble : Theme.Typography.vocab)
        }
    }

    // MARK: Plans

    @ViewBuilder
    private var plans: some View {
        switch store.loadState {
        case .idle, .loading:
            planSkeleton
        case .failed(let reason):
            VStack(spacing: 8) {
                Text("Couldn't load plans").font(Theme.Typography.bubble)
                Text(reason).font(Theme.Typography.caption).opacity(0.7)
                Button("Try again") { Task { await store.loadProducts() } }
                    .buttonStyle(PillButtonStyle())
            }
            .cardStyle()
        case .loaded:
            VStack(spacing: 10) {
                ForEach(ProProduct.allCases, id: \.self) { kind in
                    if let p = store.product(kind) { planCard(kind, p) }
                }
            }
        }
    }

    private var planSkeleton: some View {
        LoadingSkeleton(label: "Loading subscription plans") {
            VStack(spacing: 10) {
                ForEach(ProProduct.allCases, id: \.self) { kind in
                    HStack(alignment: .top, spacing: 12) {
                        Circle().frame(width: 20, height: 20)
                        VStack(alignment: .leading, spacing: 6) {
                            Capsule().frame(width: kind == .annual ? 170 : 104, height: 17)
                            Capsule().frame(width: 88, height: 14)
                            if kind == .annual && showFriendPass {
                                Capsule().frame(width: 142, height: 12)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(14)
                    .background(Theme.Palette.cream.opacity(0.7),
                                in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
            }
        }
    }

    private func planCard(_ kind: ProProduct, _ product: Product) -> some View {
        let isSelected = selected == kind
        let trial = store.trialLength(product)
        return Button {
            selected = kind
            Haptics.squish()
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.title3)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(product.displayName).font(Theme.Typography.bubble)
                        if kind == .annual {
                            badge("Best Value", fill: Theme.Palette.honey)
                            if let pct = store.annualSavingsPercent {
                                badge("Save \(pct)%", fill: Theme.Palette.sage)
                            }
                        }
                    }
                    Text(store.priceLine(kind)).font(Theme.Typography.vocab)
                    if let trial {
                        Text("\(trial) free trial").font(Theme.Typography.caption)
                    }
                    if kind == .annual && showFriendPass {
                        Label("Includes 1 Free Friend Pass", systemImage: "person.2.fill")
                            .font(Theme.Typography.caption)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(Theme.Palette.cream.opacity(isSelected ? 1 : 0.7),
                        in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Theme.Palette.espresso.opacity(isSelected ? 0.85 : 0.1),
                              lineWidth: isSelected ? 2 : 1))
        }
        .buttonStyle(.plain)
        .disabled(store.storeActionInProgress)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .animation(Theme.Motion.pop, value: isSelected)
    }

    private func badge(_ text: String, fill: Color) -> some View {
        Text(text).font(Theme.Typography.fine.weight(.bold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(fill, in: Capsule())
    }

    // MARK: CTA

    private var ctaTitle: String {
        guard let p = store.product(selected) else { return "Continue" }
        if let trial = store.trialLength(p) { return "Start \(trial) free trial" }
        return p.subscription != nil ? "Subscribe" : "Unlock forever"
    }

    private var ctaSubline: String? {
        guard let p = store.product(selected) else { return nil }
        guard let period = store.periodLabel(p) else { return "\(p.displayPrice) one time. No renewals." }
        let intro = (store.trialLength(p) != nil) ? "Then " : ""
        return "\(intro)\(p.displayPrice) per \(period). Cancel anytime."
    }

    private var cta: some View {
        VStack(spacing: 6) {
            Button {
                guard !busy, let p = store.product(selected) else { return }
                busy = true
                Task {
                    let outcome = await store.purchase(p)
                    busy = false
                    switch outcome {
                    case .success: Haptics.success(); dismiss()
                    case .pending: message = "Your purchase is waiting for approval. We'll unlock Pro as soon as it's approved."
                    case .failed(let m): Haptics.wrong(); message = m
                    case .cancelled: break
                    }
                }
            } label: {
                Group {
                    if busy { ProgressView() } else { Text(ctaTitle) }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(PillButtonStyle(fill: Theme.Palette.honey))
            .disabled(busy || store.storeActionInProgress || store.loadStateIsUnavailable || store.product(selected) == nil)

            if let ctaSubline {
                Text(ctaSubline).font(Theme.Typography.caption).opacity(0.75)
            }
        }
    }

    private var proActiveCard: some View {
        VStack(spacing: 12) {
            if let end = store.expirationDate {
                let date = end.formatted(date: .abbreviated, time: .omitted)
                let label = switch store.willAutoRenew {
                case true?: "Scheduled to renew on \(date)"
                case false?: "Expires on \(date)"
                case nil: "Current period ends on \(date)"
                }
                Text(label)
                    .font(Theme.Typography.caption)
            } else {
                Text("Lifetime access").font(Theme.Typography.caption)
            }
            Button("Manage subscription") { manageSubscriptions = true }
                .buttonStyle(PillButtonStyle())
        }
        .frame(maxWidth: .infinity)
        .cardStyle()
    }

    // MARK: Auto-renewal disclosure

    private var fineprint: some View {
        Text(disclosure)
            .font(Theme.Typography.fine)
            .multilineTextAlignment(.leading)
            .opacity(0.75)
    }

    private var legalLinks: some View {
        ViewThatFits {
            HStack(spacing: 16) { legalButtons }
            VStack(spacing: 0) { legalButtons }
        }
    }

    @ViewBuilder
    private var legalButtons: some View {
        Button { legal = .terms } label: {
            Text("Terms of Use").frame(minHeight: 44)
        }
        Button { legal = .privacy } label: {
            Text("Privacy Policy").frame(minHeight: 44)
        }
    }

    private var disclosure: String {
        guard let p = store.product(selected) else {
            return "Monthly plans last one month and annual plans last one year. Subscriptions renew automatically until canceled. Manage or cancel in Settings > your name > Subscriptions."
        }
        if selected == .lifetime {
            return "Blobo Pro Lifetime is a one-time purchase of \(p.displayPrice), charged to your Apple ID at confirmation. It does not renew."
        }
        guard let period = store.periodLabel(p) else { return "See the App Store purchase sheet for billing terms." }
        let trial = store.trialLength(p)
        let opening = trial.map {
            "Your \($0) free trial starts today. When it ends you'll be charged \(p.displayPrice) per \(period)."
        } ?? "You'll be charged \(p.displayPrice) per \(period)."
        return opening
            + " Payment is charged to your Apple ID account at confirmation of purchase (or when the trial ends)."
            + " The subscription renews automatically at the applicable price unless you cancel at least 24 hours before the end of the current period."
            + " Your account is charged for renewal within 24 hours before the period ends."
            + " Manage or cancel anytime in Settings > your name > Subscriptions."
            + " Any unused part of a free trial is forfeited when you buy a subscription."
            + " Widget refresh timing is controlled by iOS and may vary."
    }
}

private struct HeartMark: View {
    var body: some View {
        Image(systemName: "heart.fill")
            .resizable().scaledToFit()
            .foregroundStyle(Theme.Palette.blush)
            .shadow(color: Theme.Palette.espresso.opacity(0.15), radius: 2, y: 1)
    }
}
