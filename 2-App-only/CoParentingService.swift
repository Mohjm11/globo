//  CoParentingService.swift
//  Cloud layer for Co-Parenting on Supabase (see backend/). The pure rules live in CoParenting.swift and
//  mirror what the database enforces. This file: DTOs, the service, and the observable store the UI uses.
//  Target membership: App only.

import Foundation
import Observation
import WidgetKit

// MARK: - Errors (server messages -> friendly text)

enum CoParentingError: Error, LocalizedError, Equatable {
    case notConfigured, notSignedIn, rateLimited, invalidCode, expired, alreadyClaimed
    case isHost, alreadyInLink, hostProLapsed, hostNotPro, slotInUse, cooldown
    case notActive, nudgeCooldown, notFound, other(String)

    init(_ error: Error) {
        if let b = error as? BackendError {
            switch b {
            case .notConfigured: self = .notConfigured
            case .notSignedIn, .reauthenticate, .refreshRejected: self = .notSignedIn
            case .appleReauthorization, .accountMismatch: self = .other(b.localizedDescription)
            case .network(let m): self = .other(m)
            case .server(let m): self = Self.from(message: m)
            }
        } else if let c = error as? CoParentingError {
            self = c
        } else {
            self = .other("The cloud request couldn’t be completed. Try again.")
        }
    }

    static func from(message m: String) -> CoParentingError {
        let table: [(String, CoParentingError)] = [
            ("rate_limited", .rateLimited), ("invalid_code", .invalidCode), ("expired", .expired),
            ("already_claimed", .alreadyClaimed), ("is_host", .isHost), ("already_in_link", .alreadyInLink),
            ("host_pro_lapsed", .hostProLapsed), ("host_not_pro", .hostNotPro), ("slot_in_use", .slotInUse),
            ("invalid_activity", .other("Some shared gameplay totals could not be verified.")),
            ("purchase_already_linked", .other("This Apple purchase is linked to a different Blobo account.")),
            ("nudge_cooldown", .nudgeCooldown), ("cooldown", .cooldown), ("not_active", .notActive),
            ("nudge_recorded_push_pending", .other("Your nudge was recorded. Tap the same nudge again to retry the notification.")),
            ("not_found", .notFound), ("not_signed_in", .notSignedIn),
        ]
        return table.first { m == $0.0 || m == "ERROR: \($0.0)" }?.1 ?? .other(m)
    }

    var errorDescription: String? {
        switch self {
        case .notConfigured: "The cloud service isn't set up in this build yet."
        case .notSignedIn: "Please sign in first."
        case .rateLimited: "Too many tries. Please wait 10 minutes and try again."
        case .invalidCode: "That code doesn't match an invite."
        case .expired: "That invite code has expired. Ask your friend for a new one."
        case .alreadyClaimed: "That invite has already been used."
        case .isHost: "You can't join your own invite."
        case .alreadyInLink: "You're already co-parenting a blob. Leave it first to join another."
        case .hostProLapsed: "Your friend's Blobo Pro isn't active right now."
        case .hostNotPro: "Blobo Pro is needed to host a shared blob."
        case .slotInUse: "You already have an invite or a friend linked."
        case .cooldown: "You can invite a new friend 7 days after the last one left."
        case .notActive: "The shared blob isn't active right now."
        case .nudgeCooldown: "You nudged recently. Try again in a few hours."
        case .notFound: "We couldn't find that. Pull to refresh."
        case .other(let m): m
        }
    }
}

// MARK: - DTOs

struct BlobRow: Decodable {
    let name: String
    let outfit: String
    let skinHex: Int64
    let language: String?
    let appearanceUpdatedAt: Date
    let deviceCoins: Int?
    let deviceAnswers: Int?
    let coinsByUser: [String: Int]
    let answeredByUser: [String: Int]
    let streak: Int
    let lastActiveDay: Date?
    let lastAnsweredAt: Date?
    let lastNudgeAt: Date?
    let lastNudgeBy: UUID?
    let lastNudgeKind: String?
}

struct LinkRow: Decodable {
    let id: UUID
    let blobId: UUID
    let hostId: UUID
    let guestId: UUID?
    let createdAt: Date
    let inviteCode: String?
    let inviteExpiresAt: Date?
    let guestRequestedAt: Date?
    let guestApprovedAt: Date?
    let hostProValidUntil: Date?
    let hostProLifetime: Bool
    let hostProRefreshedAt: Date
    let proRevokedAt: Date?
    let revokedAt: Date?
    let guestLeftAt: Date?
    let hostDeletedAt: Date?
    let serverStatus: String?
    let nextTransitionAt: Date?
    let frozenSince: Date?
    let sharedBlobs: BlobRow?

    func domain() -> (CoParentLink, SharedBlobRecord?) {
        var link = CoParentLink(blobID: blobId, hostUserID: hostId.uuidString.lowercased(),
                                createdAt: createdAt, hostProRefreshedAt: hostProRefreshedAt)
        link.id = id
        link.guestUserID = guestId?.uuidString.lowercased()
        if let code = inviteCode, let expires = inviteExpiresAt {
            link.invite = CoParentInvite(code: code, createdAt: createdAt, expiresAt: expires)
        }
        link.guestRequestedAt = guestRequestedAt
        link.guestApprovedAt = guestApprovedAt
        link.hostProValidUntil = hostProValidUntil
        link.hostProLifetime = hostProLifetime
        link.proRevokedAt = proRevokedAt
        link.revokedAt = revokedAt
        link.guestLeftAt = guestLeftAt
        link.hostDeletedAt = hostDeletedAt
        link.serverStatus = serverStatus
        link.nextTransitionAt = nextTransitionAt
        link.frozenSince = frozenSince
        return (link, sharedBlobs.map { $0.domain(blobID: blobId) })
    }
}

private struct GuestLinkRow: Decodable {
    let id: UUID
    let status: String
    let nextTransitionAt: Date?
    let validUntil: Date?
    let lifetime: Bool?
    let frozenSince: Date?
    let blobId: UUID?
    let sharedBlobs: BlobRow?

    func domain() -> (CoParentLink, SharedBlobRecord?) {
        // Only the fields needed for status and guest actions are available to guests.
        let since = frozenSince ?? .now
        var link = CoParentLink(blobID: blobId ?? id, hostUserID: "",
                                createdAt: since, hostProRefreshedAt: since)
        link.id = id
        link.guestUserID = "" // Membership was established by the authenticated RPC.
        link.guestApprovedAt = status == "awaiting_approval" ? nil : since
        link.hostProValidUntil = validUntil
        link.hostProLifetime = lifetime ?? false
        link.proRevokedAt = frozenSince
        link.serverStatus = status
        link.nextTransitionAt = nextTransitionAt
        link.frozenSince = frozenSince
        return (link, blobId.flatMap { sharedBlobs?.domain(blobID: $0) })
    }
}

private struct RedeemResult: Decodable {
    let error: String?
}

extension BlobRow {
    func domain(blobID: UUID) -> SharedBlobRecord {
        var r = SharedBlobRecord(blobID: blobID, name: name,
                                 outfit: BlobOutfit(rawValue: outfit) ?? .none,
                                 skinHex: UInt32(truncatingIfNeeded: skinHex),
                                 appearanceUpdatedAt: appearanceUpdatedAt)
        r.language = language.flatMap(AppLanguage.init(rawValue:)) ?? .french
        r.deviceCoins = deviceCoins
        r.deviceAnswers = deviceAnswers
        r.coinsByUser = coinsByUser
        r.answeredByUser = answeredByUser
        r.streak = streak
        r.lastActiveDay = lastActiveDay
        r.lastAnsweredAt = lastAnsweredAt
        r.lastNudgeAt = lastNudgeAt
        r.lastNudgeBy = lastNudgeBy?.uuidString.lowercased()
        r.lastNudgeKind = lastNudgeKind.flatMap(NudgeKind.init(rawValue:))
        return r
    }
}

// MARK: - Service

protocol CoParentingService {
    func currentLink() async throws -> (CoParentLink, SharedBlobRecord?)?
    func createInvite(blob: SharedBlobRecord) async throws -> CoParentLink
    func redeem(code: String) async throws
    func approveGuest(linkID: UUID) async throws
    func declineGuest(linkID: UUID) async throws
    func removeGuest(linkID: UUID) async throws
    func leave(linkID: UUID) async throws
    func merge(linkID: UUID, record: SharedBlobRecord, userID: String) async throws -> SharedBlobRecord
    func sendNudge(linkID: UUID, kind: NudgeKind, requestID: UUID) async throws
}

struct SupabaseCoParentingService: CoParentingService {
    private var api: SupabaseClient { SupabaseClient.shared }
    private func id(_ u: UUID) -> String { u.uuidString.lowercased() }

    func currentLink() async throws -> (CoParentLink, SharedBlobRecord?)? {
        let host: LinkRow? = try await api.rpc("current_host_link")
        if let host { return host.domain() }
        let guest: GuestLinkRow? = try await api.rpc("current_guest_link")
        return guest?.domain()
    }

    func createInvite(blob: SharedBlobRecord) async throws -> CoParentLink {
        let row: LinkRow = try await api.rpc("create_invite", [
            "p_name": blob.name,
            "p_outfit": blob.outfit.rawValue,
            "p_skin_hex": Int(blob.skinHex),
            "p_language": blob.language.rawValue,
        ])
        return row.domain().0
    }

    func redeem(code: String) async throws {
        let result: RedeemResult = try await api.rpc("redeem_invite", ["p_code": code])
        if let error = result.error { throw CoParentingError.from(message: error) }
    }

    func approveGuest(linkID: UUID) async throws { try await api.rpcVoid("approve_guest", ["p_link": id(linkID)]) }
    func declineGuest(linkID: UUID) async throws { try await api.rpcVoid("decline_guest", ["p_link": id(linkID)]) }
    func removeGuest(linkID: UUID) async throws { try await api.rpcVoid("remove_guest", ["p_link": id(linkID)]) }
    func leave(linkID: UUID) async throws { try await api.rpcVoid("leave_link", ["p_link": id(linkID)]) }

    func merge(linkID: UUID, record: SharedBlobRecord, userID: String) async throws -> SharedBlobRecord {
        var payload: [String: Any] = [:]
        if let answers = record.answeredByUser[userID] {
            payload["answers"] = answers
            payload["coins"] = record.coinsByUser[userID] ?? 0
        }
        if record.appearanceUpdatedAt > .distantPast.addingTimeInterval(1) {
            payload["outfit"] = record.outfit.rawValue
        }
        let row: BlobRow = try await api.rpc("merge_link_activity", [
            "p_link": id(linkID), "p_device": id(DeviceInstallation.id), "p_payload": payload,
        ])
        return row.domain(blobID: record.blobID)
    }

    func sendNudge(linkID: UUID, kind: NudgeKind, requestID: UUID) async throws {
        try await api.invoke("nudge", ["link_id": id(linkID), "kind": kind.rawValue, "request_id": id(requestID)])
    }
}

// MARK: - Observable store used by the UI

@MainActor
@Observable
final class CoParentingStore {
    enum Role { case host, guest }

    private(set) var link: CoParentLink?
    private(set) var blob: SharedBlobRecord?
    private(set) var role: Role?
    private(set) var isPerformingAction = false
    private var isRefreshing = false
    private var hasLoadedLink = false
    var isBusy: Bool { isPerformingAction || isRefreshing }
    var isLoadingLink: Bool { isRefreshing && !hasLoadedLink }
    var errorMessage: String?
    /// Set when a partner's nudge arrives; the UI shows it once.
    var incomingNudge: NudgeKind?

    @ObservationIgnored private let service: CoParentingService
    @ObservationIgnored private var myID = ""
    @ObservationIgnored private var identityGeneration = UUID()
    @ObservationIgnored private var refreshRequest = UUID()
    @ObservationIgnored private var pendingNudge: (link: UUID, kind: NudgeKind, request: UUID, sentAt: Date)?

    func resetIdentity(_ account: AuthAccount?) {
        identityGeneration = UUID()
        myID = account?.cloudID == nil ? "" : (account?.userID.lowercased() ?? "")
        link = nil
        widgetAccessUntil = nil
        blob = nil
        role = nil
        isPerformingAction = false
        isRefreshing = false
        hasLoadedLink = false
        errorMessage = nil
        incomingNudge = nil
        pendingNudge = nil
        SharedStore.mutate { state in
            if let snapshot = state.together, snapshot.mode != .detachedSolo,
               myID.isEmpty || snapshot.cloudOwnerID != myID {
                if let linkID = snapshot.linkID, let ownerID = snapshot.cloudOwnerID,
                   let answers = snapshot.linkAnswers, answers > 0 {
                    state.pendingLinkActivity = PendingLinkActivity(linkID: linkID, ownerID: ownerID,
                                                                   coins: snapshot.linkCoins ?? 0, answers: answers,
                                                                   answeredSlotID: snapshot.answeredSlotID)
                }
                state.together = nil
            }
        }
        WidgetRefresh.request()
    }

    private func isCurrent(_ generation: UUID) -> Bool {
        generation == identityGeneration && !Task.isCancelled
    }

    init(service: CoParentingService = SupabaseCoParentingService()) {
        self.service = service
    }

    var isAvailable: Bool { BackendConfig.isConfigured }
    var status: LinkStatus? { link.map { CoParenting.serverStatus(of: $0) } }

    var nextBoundary: Date? {
        [link?.nextTransitionAt, widgetAccessUntil].compactMap { $0 }.min()
    }

    private var widgetAccessUntil: Date?

    // MARK: Refresh + sync

    func refresh(account: AuthAccount?) async {
        guard isAvailable, let id = account?.cloudID, id.uuidString.lowercased() == myID else { return }
        let generation = identityGeneration
        let request = UUID()
        refreshRequest = request
        isRefreshing = true
        defer { if generation == identityGeneration && refreshRequest == request { isRefreshing = false } }
        await SupabaseClient.$expectedUserID.withValue(id) {
            do {
                let current = try await service.currentLink()
                guard refreshRequest == request, isCurrent(generation) else { return }
                link = current?.0
                blob = current?.1
                role = link.map { $0.hostUserID == myID ? .host : .guest }
                hasLoadedLink = true
                if let link, let blob, status == .active {
                    let local = Self.localRecord(base: blob, linkID: link.id, myID: myID, state: SharedStore.load())
                    let merged = try await service.merge(linkID: link.id, record: local, userID: myID)
                    guard refreshRequest == request, isCurrent(generation), self.link?.id == link.id else { return }
                    self.blob = merged
                }
                if refreshRequest == request, isCurrent(generation) { applyTogether() }
            } catch {
                if refreshRequest == request, isCurrent(generation) { errorMessage = CoParentingError(error).errorDescription }
            }
        }
    }

    nonisolated static func localRecord(base: SharedBlobRecord, linkID: UUID, myID: String, state: SharedState) -> SharedBlobRecord {
        var r = base
        r.coinsByUser.removeAll()
        r.answeredByUser.removeAll()
        if let t = state.together, t.linkID == linkID, t.cloudOwnerID == myID, t.answerGeneration != nil {
            r.coinsByUser[myID] = t.linkCoins
            r.answeredByUser[myID] = t.linkAnswers
            r.streak = max(r.streak, t.streak)
            r.lastActiveDay = t.lastActiveDay ?? r.lastActiveDay
            r.lastAnsweredAt = t.lastAnsweredAt ?? r.lastAnsweredAt
        } else if let pending = state.pendingLinkActivity, pending.linkID == linkID, pending.ownerID == myID {
            r.coinsByUser[myID] = pending.coins
            r.answeredByUser[myID] = pending.answers
        }
        r.appearanceUpdatedAt = .distantPast
        return r
    }

    /// Mirrors the cloud state into the App Group so the widget can show/play the shared blob.
    private func applyTogether() {
        widgetAccessUntil = nil
        let verifiedAt = Date.now
        guard let link else {
            SharedStore.mutate { s in
                guard var t = s.together, t.mode != .detachedSolo else { return }
                t.linkID = nil
                t.mode = .readOnly
                t.note = "This shared blob ended. Open Blobo to keep a copy."
                s.together = t
            }
            WidgetRefresh.request()
            return
        }
        let status = CoParenting.serverStatus(of: link)
        let isHost = role == .host
        let mode: TogetherMode
        var note: String?
        switch status {
        case .active:
            mode = .active
            let leaseEnd = verifiedAt.addingTimeInterval(24 * 60 * 60)
            widgetAccessUntil = min(leaseEnd, link.nextTransitionAt ?? leaseEnd)
        case .graceReadOnly(let until):
            mode = .readOnly
            note = isHost ? "Renew Blobo Pro to keep co-parenting."
                          : "Your friend's Blobo Pro ended. View only until \(until.formatted(date: .abbreviated, time: .omitted))."
        case .frozen:
            mode = .frozen
            note = isHost ? "Frozen. Renew Blobo Pro to unfreeze." : "Frozen until your friend renews Blobo Pro."
        default:
            // A previous membership may have ended on another device.
            SharedStore.mutate { state in
                if state.together?.linkID != link.id { state.together = nil }
            }
            WidgetRefresh.request()
            return
        }

        SharedStore.mutate { s in
            if s.together?.linkID != link.id { s.together = nil }
            guard blob != nil || s.together != nil else { return }
            var t = s.together ?? TogetherState()
            if t.answerGeneration == nil {
                t.answerGeneration = UUID()
                t.linkCoins = nil
                t.linkAnswers = nil
            }
            t.linkID = link.id
            t.accessUntil = widgetAccessUntil
            t.accessVerifiedAt = mode == .active ? verifiedAt : nil
            t.cloudOwnerID = myID
            if let blob {
                t.syncedTotalCoins = blob.totalCoins
                t.linkCoins = max(t.linkCoins ?? 0, blob.deviceCoins ?? 0)
                t.linkAnswers = max(t.linkAnswers ?? 0, blob.deviceAnswers ?? 0)
                if mode == .active, let pending = s.pendingLinkActivity,
                   pending.linkID == link.id, pending.ownerID == myID {
                    t.answeredSlotID = [t.answeredSlotID, pending.answeredSlotID].compactMap { $0 }.max()
                    s.pendingLinkActivity = nil
                }
                t.language = blob.language
                t.name = blob.name
                t.outfit = blob.outfit
                t.skinHex = blob.skinHex
                t.streak = blob.streak
                t.lastActiveDay = blob.lastActiveDay ?? t.lastActiveDay
                t.lastAnsweredAt = [t.lastAnsweredAt, blob.lastAnsweredAt].compactMap { $0 }.max()
                if let kind = blob.lastNudgeKind, let at = blob.lastNudgeAt, blob.lastNudgeBy != myID,
                   at > (t.partnerNudgeAt ?? .distantPast) {
                    t.partnerNudgeKind = kind.rawValue
                    t.partnerNudgeAt = at
                    incomingNudge = kind
                }
            }
            t.mode = mode
            t.note = note
            s.together = t
        }
        WidgetRefresh.request()
    }

    // MARK: Actions

    private func run(_ work: (UUID) async throws -> Void) async {
        guard !isPerformingAction, let id = UUID(uuidString: myID) else { return }
        let generation = identityGeneration
        isPerformingAction = true
        defer { if generation == identityGeneration { isPerformingAction = false } }
        await SupabaseClient.$expectedUserID.withValue(id) {
            do { try await work(generation) } catch {
                if isCurrent(generation) { errorMessage = CoParentingError(error).errorDescription }
            }
        }
    }

    func createInvite(account: AuthAccount?, store: StoreManager) async {
        guard let account, account.userID.lowercased() == myID else { errorMessage = CoParentingError.notSignedIn.errorDescription; return }
        let s = SharedStore.load()
        guard let language = s.language else { return }
        var base = SharedBlobRecord(blobID: UUID(), name: s.blobName, outfit: s.outfit, skinHex: s.skinHex,
                                    appearanceUpdatedAt: .now)
        base.language = language
        await run { generation in
            do {
                _ = try await service.createInvite(blob: base)
            } catch where CoParentingError(error) == .hostNotPro {
                try await store.reconcilePurchases(userID: account.userID)
                guard isCurrent(generation) else { return }
                _ = try await service.createInvite(blob: base)
            }
            if isCurrent(generation) { await refresh(account: account) }
        }
    }

    func join(code: String, account: AuthAccount?) async {
        await run { generation in
            try await service.redeem(code: code)
            if isCurrent(generation) { await refresh(account: account) }
        }
    }

    func approve(account: AuthAccount?) async {
        guard let link else { return }
        await run { generation in
            try await service.approveGuest(linkID: link.id)
            if isCurrent(generation) { await refresh(account: account) }
        }
    }

    func decline(account: AuthAccount?) async {
        guard let link else { return }
        await run { generation in
            try await service.declineGuest(linkID: link.id)
            if isCurrent(generation) { await refresh(account: account) }
        }
    }

    func removeGuest(account: AuthAccount?) async {
        guard let link else { return }
        await run { generation in
            try await service.removeGuest(linkID: link.id)
            if isCurrent(generation) { await refresh(account: account) }
        }
    }

    func leave(account: AuthAccount?) async {
        guard let link else { return }
        await run { generation in
            try await service.leave(linkID: link.id)
            if isCurrent(generation) { await refresh(account: account) }
        }
    }

    func sendNudge(_ kind: NudgeKind) async {
        guard let link else { return }
        await run { generation in
            let request: UUID
            if let pendingNudge, pendingNudge.link == link.id, pendingNudge.kind == kind,
               Date.now.timeIntervalSince(pendingNudge.sentAt) < 4 * 3600 {
                request = pendingNudge.request
            } else {
                request = UUID()
                pendingNudge = (link.id, kind, request, .now)
            }
            do {
                try await service.sendNudge(linkID: link.id, kind: kind, requestID: request)
                if isCurrent(generation) { pendingNudge = nil }
            } catch where CoParentingError(error) == .nudgeCooldown {
                if isCurrent(generation) { pendingNudge = nil }
                throw error
            }
        }
    }

    /// Dress the shared blob (either parent). Uses the newest-write-wins appearance rule.
    func setAppearance(outfit: BlobOutfit) async {
        guard let link, var record = blob else { return }
        record.outfit = outfit
        record.appearanceUpdatedAt = .now
        record.coinsByUser.removeAll()
        record.answeredByUser.removeAll()
        await run { generation in
            let merged = try await service.merge(linkID: link.id, record: record, userID: myID)
            guard isCurrent(generation), self.link?.id == link.id else { return }
            blob = merged
            applyTogether()
        }
    }

    /// After a link ends: keep playing the shared blob locally (a free, solo copy).
    func keepLocalCopy() {
        SharedStore.mutate { s in
            guard var t = s.together else { return }
            t.linkID = nil
            t.cloudOwnerID = nil
            t.linkCoins = nil
            t.linkAnswers = nil
            t.syncedTotalCoins = nil
            t.mode = .detachedSolo
            t.note = nil
            t.accessUntil = nil
            t.accessVerifiedAt = nil
            t.answerGeneration = UUID()
            s.keptCopy = t
            s.together = nil
        }
        WidgetRefresh.request()
    }

    func discardTogether() {
        SharedStore.mutate { $0.together = nil }
        WidgetRefresh.request()
    }
}
