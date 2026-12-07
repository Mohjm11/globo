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
            case .notSignedIn: self = .notSignedIn
            case .network(let m): self = .other(m)
            case .server(let m): self = Self.from(message: m)
            }
        } else if let c = error as? CoParentingError {
            self = c
        } else {
            self = .other(error.localizedDescription)
        }
    }

    static func from(message m: String) -> CoParentingError {
        let table: [(String, CoParentingError)] = [
            ("rate_limited", .rateLimited), ("invalid_code", .invalidCode), ("expired", .expired),
            ("already_claimed", .alreadyClaimed), ("is_host", .isHost), ("already_in_link", .alreadyInLink),
            ("host_pro_lapsed", .hostProLapsed), ("host_not_pro", .hostNotPro), ("slot_in_use", .slotInUse),
            ("cooldown", .cooldown), ("not_active", .notActive), ("nudge_cooldown", .nudgeCooldown),
            ("not_found", .notFound), ("not_signed_in", .notSignedIn),
        ]
        return table.first { m.contains($0.0) }?.1 ?? .other(m)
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
        return (link, sharedBlobs.map { $0.domain(blobID: blobId) })
    }
}

private struct GuestLinkRow: Decodable {
    let id: UUID
    let status: String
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
    func sendNudge(linkID: UUID, kind: NudgeKind) async throws
}

struct SupabaseCoParentingService: CoParentingService {
    private var api: SupabaseClient { SupabaseClient.shared }
    private func id(_ u: UUID) -> String { u.uuidString.lowercased() }

    func currentLink() async throws -> (CoParentLink, SharedBlobRecord?)? {
        let rows: [LinkRow] = try await api.get(
            "/rest/v1/co_parent_links?select=*,shared_blobs(*)&order=created_at.desc&limit=5")
        for row in rows {
            let (link, blob) = row.domain()
            switch CoParenting.status(of: link) {
            case .ended, .inviteExpired: continue
            default: return (link, blob)
            }
        }
        let guest: GuestLinkRow? = try await api.rpc("current_guest_link")
        guard let guest else { return nil }
        let (link, blob) = guest.domain()
        if case .ended = CoParenting.status(of: link) { return nil }
        return (link, blob)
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
        var payload: [String: Any] = [
            "coins_by_user": [userID: record.coinsByUser[userID] ?? 0],
            "answered_by_user": [userID: record.answeredByUser[userID] ?? 0],
            "streak": record.streak,
        ]
        if let d = record.lastActiveDay { payload["last_active_day"] = SupabaseDates.dayString(d) }
        if let d = record.lastAnsweredAt { payload["last_answered_at"] = SupabaseDates.string(d) }
        if record.appearanceUpdatedAt > .distantPast.addingTimeInterval(1) {   // only when changing the look
            payload["appearance_updated_at"] = SupabaseDates.string(record.appearanceUpdatedAt)
            payload["name"] = record.name
            payload["outfit"] = record.outfit.rawValue
            payload["skin_hex"] = Int(record.skinHex)
            payload["language"] = record.language.rawValue
        }
        let row: BlobRow = try await api.rpc("merge_shared_blob", ["p_link": id(linkID), "p_payload": payload])
        return row.domain(blobID: record.blobID)
    }

    func sendNudge(linkID: UUID, kind: NudgeKind) async throws {
        try await api.invoke("nudge", ["link_id": id(linkID), "kind": kind.rawValue])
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
    private(set) var isBusy = false
    var errorMessage: String?
    /// Set when a partner's nudge arrives; the UI shows it once.
    var incomingNudge: NudgeKind?

    @ObservationIgnored private let service: CoParentingService
    @ObservationIgnored private var myID = ""

    init(service: CoParentingService = SupabaseCoParentingService()) {
        self.service = service
    }

    var isAvailable: Bool { BackendConfig.isConfigured }
    var status: LinkStatus? { link.map { CoParenting.status(of: $0) } }

    // MARK: Refresh + sync

    func refresh(account: AuthAccount?) async {
        guard isAvailable, let account, UUID(uuidString: account.userID) != nil else { return }
        myID = account.userID.lowercased()
        isBusy = true
        defer { isBusy = false }
        do {
            if let (l, b) = try await service.currentLink() { link = l; blob = b } else { link = nil; blob = nil }
            role = link.map { $0.hostUserID == myID ? .host : .guest }
            await syncIfActive()
            applyTogether()
        } catch {
            errorMessage = CoParentingError(error).errorDescription
        }
    }

    private func syncIfActive() async {
        guard let link, let blob, status == .active else { return }
        let local = Self.localRecord(base: blob, myID: myID, state: SharedStore.load())
        do { self.blob = try await service.merge(linkID: link.id, record: local, userID: myID) }
        catch { errorMessage = CoParentingError(error).errorDescription }
    }

    static func localRecord(base: SharedBlobRecord, myID: String, state: SharedState) -> SharedBlobRecord {
        var r = base
        r.coinsByUser[myID] = state.lifetimeCoins
        r.answeredByUser[myID] = state.totalAnswered
        if let t = state.together {
            r.streak = max(r.streak, t.streak)
            r.lastActiveDay = t.lastActiveDay ?? r.lastActiveDay
            r.lastAnsweredAt = t.lastAnsweredAt ?? r.lastAnsweredAt
        }
        r.appearanceUpdatedAt = .distantPast   // routine syncs never overwrite the look
        return r
    }

    /// Mirrors the cloud state into the App Group so the widget can show/play the shared blob.
    private func applyTogether() {
        guard let link else {
            SharedStore.mutate { s in
                guard var t = s.together, t.mode != .detachedSolo else { return }
                t.linkID = nil
                t.mode = .readOnly
                t.note = "This shared blob ended. Open Blobo to keep a copy."
                s.together = t
            }
            WidgetCenter.shared.reloadAllTimelines()
            return
        }
        let status = CoParenting.status(of: link)
        let isHost = role == .host
        let mode: TogetherMode
        var note: String?
        switch status {
        case .active:
            mode = .active
        case .graceReadOnly(let until):
            mode = .readOnly
            note = isHost ? "Renew Blobo Pro to keep co-parenting."
                          : "Your friend's Blobo Pro ended. View only until \(until.formatted(date: .abbreviated, time: .omitted))."
        case .frozen:
            mode = .frozen
            note = isHost ? "Frozen. Renew Blobo Pro to unfreeze." : "Frozen until your friend renews Blobo Pro."
        default:
            return   // invite pending / awaiting approval: nothing to play yet
        }

        SharedStore.mutate { s in
            guard blob != nil || s.together?.linkID == link.id else { return }
            var t = s.together?.linkID == link.id ? (s.together ?? TogetherState()) : TogetherState()
            t.linkID = link.id
            if let blob {
                t.language = blob.language
                t.name = blob.name
                t.outfit = blob.outfit
                t.skinHex = blob.skinHex
                t.streak = max(blob.streak, t.streak)
                t.lastActiveDay = blob.lastActiveDay ?? t.lastActiveDay
                t.lastAnsweredAt = [t.lastAnsweredAt, blob.lastAnsweredAt].compactMap { $0 }.max()
                if let kind = blob.lastNudgeKind, let at = blob.lastNudgeAt, blob.lastNudgeBy != myID,
                   at > (t.partnerNudgeAt ?? .distantPast) {
                    t.partnerNudgeKind = kind.rawValue
                    t.partnerNudgeAt = at
                    DispatchQueue.main.async { self.incomingNudge = kind }
                }
            }
            t.mode = mode
            t.note = note
            s.together = t
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: Actions

    private func run(_ work: () async throws -> Void) async {
        isBusy = true
        defer { isBusy = false }
        do { try await work() } catch { errorMessage = CoParentingError(error).errorDescription }
    }

    func createInvite(account: AuthAccount?, store: StoreManager) async {
        guard let account else { errorMessage = CoParentingError.notSignedIn.errorDescription; return }
        let s = SharedStore.load()
        guard let language = s.language else { return }
        var base = SharedBlobRecord(blobID: UUID(), name: s.blobName, outfit: s.outfit, skinHex: s.skinHex,
                                    appearanceUpdatedAt: .now)
        base.language = language
        await run {
            do {
                _ = try await service.createInvite(blob: base)
            } catch where CoParentingError(error) == .hostNotPro {
                try await store.reconcilePurchases(userID: account.userID)
                _ = try await service.createInvite(blob: base)
            }
            await refresh(account: account)
        }
    }

    func join(code: String, account: AuthAccount?) async {
        await run {
            try await service.redeem(code: code)
            await refresh(account: account)
        }
    }

    func approve(account: AuthAccount?) async {
        guard let link else { return }
        await run { try await service.approveGuest(linkID: link.id); await refresh(account: account) }
    }

    func decline(account: AuthAccount?) async {
        guard let link else { return }
        await run { try await service.declineGuest(linkID: link.id); await refresh(account: account) }
    }

    func removeGuest(account: AuthAccount?) async {
        guard let link else { return }
        await run { try await service.removeGuest(linkID: link.id); await refresh(account: account) }
    }

    func leave(account: AuthAccount?) async {
        guard let link else { return }
        await run { try await service.leave(linkID: link.id); await refresh(account: account) }
    }

    func sendNudge(_ kind: NudgeKind) async {
        guard let link else { return }
        await run { try await service.sendNudge(linkID: link.id, kind: kind) }
    }

    /// Dress the shared blob (either parent). Uses the newest-write-wins appearance rule.
    func setAppearance(outfit: BlobOutfit) async {
        guard let link, var record = blob else { return }
        record.outfit = outfit
        record.appearanceUpdatedAt = .now
        await run {
            blob = try await service.merge(linkID: link.id, record: record, userID: myID)
            applyTogether()
        }
    }

    /// After a link ends: keep playing the shared blob locally (a free, solo copy).
    func keepLocalCopy() {
        SharedStore.mutate { s in
            guard var t = s.together else { return }
            t.linkID = nil
            t.mode = .detachedSolo
            t.note = nil
            s.together = t
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    func discardTogether() {
        SharedStore.mutate { $0.together = nil }
        WidgetCenter.shared.reloadAllTimelines()
    }
}
