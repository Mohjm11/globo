//  CoParenting.swift
//  1 Pro Host + 1 free Guest. Pure, testable rules (no network): invite codes, host approval,
//  Pro-lapse grace/freeze/retention, cooldowns, and conflict-free merging of the shared blob.
//  Network sync (CloudKit) is layered on top of this later (see SCHEMA.md / TODO.txt).
//  Target membership: App (the widget only needs LinkStatus permissions later).

import Foundation

// MARK: - Policy knobs (business/legal decisions live here, in one place)

enum CoParentPolicy {
    static let inviteLifetime: TimeInterval = 30 * 60          // code valid 30 minutes
    static let graceDays = 7                                   // guest read-only after host Pro ends
    static let frozenRetentionDays = 180                       // then the link may be ended + data deleted
    static let guestCooldownDays = 7                           // after a guest leaves/is removed
    static let nudgeCooldown: TimeInterval = 4 * 3600          // 1 nudge per 4 hours
    static let day: TimeInterval = 86_400
}

// MARK: - Models (stored as FACTS; status is always computed, never stored)

struct CoParentInvite: Codable, Equatable {
    var code: String               // 6 digits
    var createdAt: Date
    var expiresAt: Date
}

struct CoParentLink: Codable, Identifiable, Equatable {
    var id = UUID()
    var blobID: UUID
    var hostUserID: String
    var guestUserID: String?
    var createdAt: Date

    var invite: CoParentInvite?            // cleared once redeemed
    var guestRequestedAt: Date?            // guest entered a valid code
    var guestApprovedAt: Date?             // host tapped "Accept"

    // Published by the HOST's device (guest devices can't query the host's StoreKit).
    var hostProValidUntil: Date?
    var hostProLifetime = false
    var hostProRefreshedAt: Date
    var proRevokedAt: Date?                // refund / App Store revocation → immediate freeze

    var revokedAt: Date?                   // host removed guest
    var guestLeftAt: Date?
    var serverStatus: String?
    var hostDeletedAt: Date?
}

enum LinkEndReason: Equatable {
    case hostRemovedGuest, guestLeft, hostDeletedAccount, frozenRetentionExpired
}

enum LinkStatus: Equatable {
    case invitePending(expires: Date)
    case inviteExpired
    case awaitingApproval
    case active
    case graceReadOnly(until: Date)
    case frozen(since: Date)
    case ended(LinkEndReason)

    /// Does this link still occupy the host's single guest slot?
    var holdsGuestSlot: Bool {
        switch self {
        case .invitePending, .awaitingApproval, .active, .graceReadOnly, .frozen: true
        case .inviteExpired, .ended: false
        }
    }
}

struct GuestPermissions: Equatable {
    var canView: Bool
    var canAnswer: Bool
    var canNudge: Bool
    /// Widget shows live questions only while active.
    var widgetShowsQuestions: Bool { canAnswer }
}

struct HostContext {
    var isPro: Bool
    var tier: AccessTier
    var proExpiresAt: Date?
    var lifetime: Bool
}

// MARK: - Rules

enum CoParenting {

    enum CreateLinkError: Error, Equatable {
        case hostNotEligible          // under-age tier
        case hostNotPro
        case guestSlotInUse
        case cooldown(until: Date)
    }

    enum RedeemError: Error, Equatable {
        case invalidCode, expired, alreadyClaimed, guestIsHost, guestNotEligible, hostProLapsed, alreadyInLink
    }

    // MARK: Invites

    static func makeInviteCode<G: RandomNumberGenerator>(using g: inout G) -> String {
        String(format: "%06d", Int.random(in: 0...999_999, using: &g))
    }

    static func makeInviteCode() -> String {
        var g = SystemRandomNumberGenerator()
        return makeInviteCode(using: &g)
    }

    static func createLink(hostUserID: String, blobID: UUID, host: HostContext,
                           existing: [CoParentLink], now: Date = .now) -> Result<CoParentLink, CreateLinkError> {
        guard host.tier == .full else { return .failure(.hostNotEligible) }
        guard host.isPro else { return .failure(.hostNotPro) }

        let mine = existing.filter { $0.hostUserID == hostUserID }
        if existing.contains(where: {
            ($0.hostUserID == hostUserID || $0.guestUserID == hostUserID) && status(of: $0, now: now).holdsGuestSlot
        }) {
            return .failure(.guestSlotInUse)
        }
        let cooldown = TimeInterval(CoParentPolicy.guestCooldownDays) * CoParentPolicy.day
        if let last = mine.filter({ $0.guestApprovedAt != nil }).compactMap({ $0.revokedAt ?? $0.guestLeftAt }).max(), now < last + cooldown {
            return .failure(.cooldown(until: last + cooldown))
        }

        return .success(CoParentLink(
            blobID: blobID, hostUserID: hostUserID, createdAt: now,
            invite: CoParentInvite(code: makeInviteCode(), createdAt: now,
                                   expiresAt: now.addingTimeInterval(CoParentPolicy.inviteLifetime)),
            hostProValidUntil: host.proExpiresAt, hostProLifetime: host.lifetime,
            hostProRefreshedAt: now))
    }

    /// Guest enters the code. Does NOT grant access: the host must approve (anti-stranger safeguard).
    static func redeem(_ link: inout CoParentLink, code: String, guestUserID: String,
                       guestTier: AccessTier, existing: [CoParentLink] = [], now: Date = .now) -> Result<Void, RedeemError> {
        guard guestUserID != link.hostUserID else { return .failure(.guestIsHost) }
        guard guestTier == .full else { return .failure(.guestNotEligible) }
        guard link.guestUserID == nil else { return .failure(.alreadyClaimed) }
        guard !existing.contains(where: {
            ($0.hostUserID == guestUserID || $0.guestUserID == guestUserID) && status(of: $0, now: now).holdsGuestSlot
        }) else { return .failure(.alreadyInLink) }
        guard let invite = link.invite, invite.code == code else { return .failure(.invalidCode) }
        guard now < invite.expiresAt else { return .failure(.expired) }
        guard hostProIsValid(link, now: now) else { return .failure(.hostProLapsed) }

        link.guestUserID = guestUserID
        link.guestRequestedAt = now
        link.invite = nil            // single use
        return .success(())
    }

    static func approveGuest(_ link: inout CoParentLink, now: Date = .now) {
        guard link.guestUserID != nil, link.guestApprovedAt == nil else { return }
        link.guestApprovedAt = now
    }

    /// Host declines: slot is freed immediately (no cooldown, nobody was ever active).
    static func declineGuest(_ link: inout CoParentLink) {
        guard link.guestApprovedAt == nil else { return }
        link.guestUserID = nil
        link.guestRequestedAt = nil
        link.invite = nil
    }

    // MARK: Host entitlement (called by the host's device after StoreManager.refreshEntitlements)

    static func refreshHostEntitlement(_ link: inout CoParentLink, isPro: Bool,
                                       expiresAt: Date?, lifetime: Bool, now: Date = .now) {
        link.hostProRefreshedAt = now
        link.hostProLifetime = lifetime
        link.hostProValidUntil = expiresAt
        if isPro { link.proRevokedAt = nil }   // re-subscribed after a refund → resumes
    }

    static func markHostProRevoked(_ link: inout CoParentLink, now: Date = .now) {
        link.proRevokedAt = now
    }

    // MARK: Status (computed from facts)

    static func hostProIsValid(_ link: CoParentLink, now: Date) -> Bool {
        if link.proRevokedAt != nil { return false }
        if link.hostProLifetime { return true }
        return now <= (link.hostProValidUntil ?? .distantPast)
    }

    static func serverStatus(of link: CoParentLink) -> LinkStatus {
        switch link.serverStatus {
        case "active": return .active
        case "invite_pending": return link.invite.map { .invitePending(expires: $0.expiresAt) } ?? .inviteExpired
        case "awaiting_approval": return .awaitingApproval
        case "grace": return .graceReadOnly(until: (link.hostProValidUntil ?? .distantPast).addingTimeInterval(7 * CoParentPolicy.day))
        case "frozen":
            let since = link.proRevokedAt ?? link.hostProValidUntil?.addingTimeInterval(7 * CoParentPolicy.day)
                ?? link.hostProRefreshedAt
            return .frozen(since: since)
        case "ended": return .ended(.frozenRetentionExpired)
        case "invite_expired": return .inviteExpired
        default: return status(of: link)
        }
    }

    static func status(of link: CoParentLink, now: Date = .now) -> LinkStatus {
        if link.hostDeletedAt != nil { return .ended(.hostDeletedAccount) }
        if link.revokedAt != nil { return .ended(.hostRemovedGuest) }
        if link.guestLeftAt != nil { return .ended(.guestLeft) }

        guard link.guestUserID != nil else {
            if let inv = link.invite, now < inv.expiresAt { return .invitePending(expires: inv.expiresAt) }
            return .inviteExpired
        }
        guard link.guestApprovedAt != nil else {
            if let requested = link.guestRequestedAt, now >= requested.addingTimeInterval(7 * CoParentPolicy.day) {
                return .inviteExpired
            }
            return .awaitingApproval
        }

        if let revoked = link.proRevokedAt { return frozenOrEnded(since: revoked, now: now) }
        if link.hostProLifetime { return .active }
        guard let validUntil = link.hostProValidUntil else {
            return frozenOrEnded(since: link.hostProRefreshedAt, now: now)
        }
        if now < validUntil { return .active }
        let graceEnd = validUntil.addingTimeInterval(TimeInterval(CoParentPolicy.graceDays) * CoParentPolicy.day)
        if now < graceEnd { return .graceReadOnly(until: graceEnd) }
        return frozenOrEnded(since: graceEnd, now: now)
    }

    private static func frozenOrEnded(since: Date, now: Date) -> LinkStatus {
        let retention = TimeInterval(CoParentPolicy.frozenRetentionDays) * CoParentPolicy.day
        return now >= since + retention ? .ended(.frozenRetentionExpired) : .frozen(since: since)
    }

    static func guestPermissions(for status: LinkStatus) -> GuestPermissions {
        switch status {
        case .active: GuestPermissions(canView: true, canAnswer: true, canNudge: true)
        case .graceReadOnly, .frozen: GuestPermissions(canView: true, canAnswer: false, canNudge: false)
        default: GuestPermissions(canView: false, canAnswer: false, canNudge: false)
        }
    }
}

// MARK: - Nudges (preset only: no free text, no chat)

enum NudgeKind: String, Codable, CaseIterable {
    case missesYou, cheer, wakeUp, proud

    var text: String {
        switch self {
        case .missesYou: "Your blob misses you!"
        case .cheer: "You've got this!"
        case .wakeUp: "Wake up, blob is sleepy…"
        case .proud: "So proud of our blob!"
        }
    }
}

extension CoParenting {
    static func canNudge(lastNudgeAt: Date?, now: Date = .now) -> Bool {
        guard let last = lastNudgeAt else { return true }
        return now.timeIntervalSince(last) >= CoParentPolicy.nudgeCooldown
    }
}

// MARK: - Shared blob state (both parents see the same blob)

/// Merge is commutative + idempotent: per-user counters only grow, so two phones can write
/// offline and converge without losing either parent's coins.
struct SharedBlobRecord: Codable, Equatable {
    var blobID: UUID
    var name: String
    var outfit: BlobOutfit
    var skinHex: UInt32
    var appearanceUpdatedAt: Date
    var language: AppLanguage = .french

    var deviceCoins: Int?
    var deviceAnswers: Int?
    var coinsByUser: [String: Int] = [:]
    var answeredByUser: [String: Int] = [:]
    var streak = 0
    var lastActiveDay: Date?
    var lastAnsweredAt: Date?

    var lastNudgeAt: Date?
    var lastNudgeBy: String?
    var lastNudgeKind: NudgeKind?

    var totalCoins: Int { coinsByUser.values.reduce(0, +) }

    func merged(with other: SharedBlobRecord) -> SharedBlobRecord {
        guard other.blobID == blobID else { return self }
        var out = appearanceUpdatedAt >= other.appearanceUpdatedAt ? self : other   // appearance: last write wins

        out.coinsByUser = Self.maxMerge(coinsByUser, other.coinsByUser)
        out.answeredByUser = Self.maxMerge(answeredByUser, other.answeredByUser)
        out.lastAnsweredAt = [lastAnsweredAt, other.lastAnsweredAt].compactMap { $0 }.max()

        // streak travels with the more recent active day (ties: the larger streak)
        let a = (lastActiveDay ?? .distantPast, streak), b = (other.lastActiveDay ?? .distantPast, other.streak)
        let winner = a >= b ? self : other
        out.streak = winner.streak
        out.lastActiveDay = winner.lastActiveDay

        let nudgeWinner = (lastNudgeAt ?? .distantPast) >= (other.lastNudgeAt ?? .distantPast) ? self : other
        out.lastNudgeAt = nudgeWinner.lastNudgeAt
        out.lastNudgeBy = nudgeWinner.lastNudgeBy
        out.lastNudgeKind = nudgeWinner.lastNudgeKind
        return out
    }

    private static func maxMerge(_ x: [String: Int], _ y: [String: Int]) -> [String: Int] {
        x.merging(y) { max($0, $1) }
    }
}
