//  CoreLogicTests.swift
//  Add to a Unit Test target; change `BlobApp` below to your app module name.

import XCTest
@testable import BlobApp

final class LocalPurchaseAccessTests: XCTestCase {
    func testAccountCoverageRequiresTheSameLineageAndEnvironment() {
        let accountA = UUID()
        let accountB = UUID()
        let appleExpiry = Date(timeIntervalSince1970: 1_900_000_000)
        let coverage = LocalPurchaseAccess.Coverage(environment: "Sandbox", originalTransactionId: "42",
                                                    validUntil: nil)
        let owner = LocalPurchaseAccess(accountID: accountA, coverage: [coverage])
        XCTAssertEqual(owner.validUntil(environment: "Sandbox", originalID: 42, token: accountA,
                                        storeExpiry: appleExpiry), appleExpiry)
        XCTAssertNotNil(owner.validUntil(environment: "Sandbox", originalID: 42, token: nil, storeExpiry: nil))
        XCTAssertNil(owner.validUntil(environment: "Sandbox", originalID: 42, token: accountB, storeExpiry: nil))
        XCTAssertNil(owner.validUntil(environment: "Production", originalID: 42, token: nil, storeExpiry: nil))
        XCTAssertNil(owner.validUntil(environment: "Sandbox", originalID: 43, token: nil, storeExpiry: nil))
        let otherAccount = LocalPurchaseAccess(accountID: accountB)
        XCTAssertNil(otherAccount.validUntil(environment: "Sandbox", originalID: 42, token: nil, storeExpiry: nil))
        let signedOut = LocalPurchaseAccess()
        XCTAssertNil(signedOut.validUntil(environment: "Sandbox", originalID: 42, token: nil, storeExpiry: nil))
    }

    func testStoreKitAndServerCoverageBothLimitAccess() {
        let appleExpiry = Date(timeIntervalSince1970: 1_900_000_000)
        let serverExpiry = Date(timeIntervalSince1970: 1_893_456_000)
        let coverage = LocalPurchaseAccess.Coverage(environment: "Sandbox", originalTransactionId: "42",
                                                    validUntil: serverExpiry)
        let owner = LocalPurchaseAccess(accountID: UUID(), coverage: [coverage])
        XCTAssertEqual(owner.validUntil(environment: "Sandbox", originalID: 42, token: nil,
                                        storeExpiry: appleExpiry), serverExpiry)
        let deviceOnly = LocalPurchaseAccess(allowsDeviceOnlyPurchases: true)
        XCTAssertNotNil(deviceOnly.validUntil(environment: "Sandbox", originalID: 42, token: nil, storeExpiry: nil))
        XCTAssertNil(deviceOnly.validUntil(environment: "Sandbox", originalID: 42, token: UUID(), storeExpiry: nil))
    }
}

final class CoParentingTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let day: TimeInterval = 86_400

    private func host(pro: Bool = true, expires: Date? = nil, lifetime: Bool = false,
                      tier: AccessTier = .full) -> HostContext {
        HostContext(isPro: pro, tier: tier, proExpiresAt: expires, lifetime: lifetime)
    }

    private func activeLink(validUntil: Date) throws -> CoParentLink {
        var link = try CoParenting.createLink(hostUserID: "host", blobID: UUID(),
                                              host: host(expires: validUntil), existing: [], now: t0).get()
        let code = link.invite!.code
        XCTAssertNoThrow(try CoParenting.redeem(&link, code: code, guestUserID: "guest",
                                                guestTier: .full, now: t0 + 60).get())
        CoParenting.approveGuest(&link, now: t0 + 120)
        return link
    }

    func testHostMustBeProAndEligible() {
        XCTAssertEqual(CoParenting.createLink(hostUserID: "h", blobID: UUID(), host: host(pro: false),
                                              existing: [], now: t0).err, .hostNotPro)
        XCTAssertEqual(CoParenting.createLink(hostUserID: "h", blobID: UUID(), host: host(tier: .restricted),
                                              existing: [], now: t0).err, .hostNotEligible)
    }

    func testOnlyOneGuestSlot() throws {
        let link = try activeLink(validUntil: t0 + 30 * day)
        let second = CoParenting.createLink(hostUserID: "host", blobID: UUID(), host: host(),
                                            existing: [link], now: t0 + day)
        XCTAssertEqual(second.err, .guestSlotInUse)
    }

    func testRedeemGuards() throws {
        var link = try CoParenting.createLink(hostUserID: "host", blobID: UUID(),
                                              host: host(expires: t0 + 30 * day), existing: [], now: t0).get()
        let code = link.invite!.code
        XCTAssertEqual(CoParenting.redeem(&link, code: code, guestUserID: "host", guestTier: .full, now: t0).err, .guestIsHost)
        XCTAssertEqual(CoParenting.redeem(&link, code: code, guestUserID: "kid", guestTier: .restricted, now: t0).err, .guestNotEligible)
        XCTAssertEqual(CoParenting.redeem(&link, code: "nope", guestUserID: "g", guestTier: .full, now: t0).err, .invalidCode)
        XCTAssertEqual(CoParenting.redeem(&link, code: code, guestUserID: "g", guestTier: .full,
                                          now: t0 + CoParentPolicy.inviteLifetime + 1).err, .expired)
    }

    func testGuestNeedsHostApproval() throws {
        var link = try CoParenting.createLink(hostUserID: "host", blobID: UUID(),
                                              host: host(expires: t0 + 30 * day), existing: [], now: t0).get()
        _ = try CoParenting.redeem(&link, code: link.invite!.code, guestUserID: "g", guestTier: .full, now: t0).get()
        XCTAssertEqual(CoParenting.status(of: link, now: t0), .awaitingApproval)
        CoParenting.approveGuest(&link, now: t0)
        XCTAssertEqual(CoParenting.status(of: link, now: t0), .active)
    }

    func testProLapseTimeline() throws {
        let end = t0 + 30 * day
        var link = try activeLink(validUntil: end)
        XCTAssertEqual(CoParenting.status(of: link, now: end - 1), .active)

        let graceEnd = end + 7 * day
        XCTAssertEqual(CoParenting.status(of: link, now: end + day), .graceReadOnly(until: graceEnd))
        XCTAssertFalse(CoParenting.guestPermissions(for: CoParenting.status(of: link, now: end + day)).canAnswer)

        XCTAssertEqual(CoParenting.status(of: link, now: graceEnd + 1), .frozen(since: graceEnd))

        // Host renews → everything resumes automatically
        CoParenting.refreshHostEntitlement(&link, isPro: true, expiresAt: end + 60 * day, lifetime: false, now: end + 10 * day)
        XCTAssertEqual(CoParenting.status(of: link, now: end + 10 * day), .active)
    }

    func testRefundFreezesImmediatelyAndRetentionEnds() throws {
        var link = try activeLink(validUntil: t0 + 365 * day)
        CoParenting.markHostProRevoked(&link, now: t0 + 10 * day)
        XCTAssertEqual(CoParenting.status(of: link, now: t0 + 10 * day + 1), .frozen(since: t0 + 10 * day))
        XCTAssertEqual(CoParenting.status(of: link, now: t0 + 10 * day + 181 * day), .ended(.frozenRetentionExpired))
    }

    func testLifetimeNeverLapses() throws {
        var link = try activeLink(validUntil: t0 + day)
        CoParenting.refreshHostEntitlement(&link, isPro: true, expiresAt: nil, lifetime: true, now: t0)
        XCTAssertEqual(CoParenting.status(of: link, now: t0 + 5000 * day), .active)
    }

    func testCooldownAfterGuestLeaves() throws {
        var link = try activeLink(validUntil: t0 + 365 * day)
        link.guestLeftAt = t0 + 5 * day
        let early = CoParenting.createLink(hostUserID: "host", blobID: UUID(), host: host(),
                                           existing: [link], now: t0 + 6 * day)
        XCTAssertEqual(early.err, .cooldown(until: t0 + 12 * day))
        XCTAssertNotNil(try? CoParenting.createLink(hostUserID: "host", blobID: UUID(), host: host(),
                                                    existing: [link], now: t0 + 13 * day).get())
    }

    func testCloudActivityUsesOnlyCountersForTheCurrentLinkAndAccount() {
        let linkID = UUID()
        let base = SharedBlobRecord(blobID: UUID(), name: "Mochi", outfit: .none, skinHex: 0,
                                    appearanceUpdatedAt: t0)
        var state = SharedState()
        state.lifetimeCoins = 9_999
        state.totalAnswered = 2_000
        state.together = TogetherState(linkID: linkID, answerGeneration: UUID(), cloudOwnerID: "guest", linkCoins: 10, linkAnswers: 3)

        let shared = CoParentingStore.localRecord(base: base, linkID: linkID, myID: "guest", state: state)
        XCTAssertEqual(shared.coinsByUser["guest"], 10)
        XCTAssertEqual(shared.answeredByUser["guest"], 3)

        let anotherLink = CoParentingStore.localRecord(base: base, linkID: UUID(), myID: "guest", state: state)
        let anotherUser = CoParentingStore.localRecord(base: base, linkID: linkID, myID: "host", state: state)
        XCTAssertTrue(anotherLink.coinsByUser.isEmpty)
        XCTAssertTrue(anotherUser.answeredByUser.isEmpty)
    }

    func testSharedBlobMergeKeepsBothParentsCoins() {
        let id = UUID()
        var a = SharedBlobRecord(blobID: id, name: "Mochi", outfit: .none, skinHex: 0xF7E5A3, appearanceUpdatedAt: t0)
        var b = a
        a.coinsByUser = ["host": 50]
        b.coinsByUser = ["guest": 30, "host": 40]
        let m = a.merged(with: b)
        XCTAssertEqual(m.totalCoins, 80)
        XCTAssertEqual(a.merged(with: b), b.merged(with: a))   // commutative
    }
}

final class SM2Tests: XCTestCase {
    func testCorrectAnswersGrowIntervals() {
        let now = Date()
        var c = CardState.new(id: "x", now: now)
        SM2.review(&c, correct: true, now: now); XCTAssertEqual(c.intervalDays, 1)
        SM2.review(&c, correct: true, now: now); XCTAssertEqual(c.intervalDays, 6)
        SM2.review(&c, correct: true, now: now); XCTAssertGreaterThan(c.intervalDays, 6)
    }

    func testWrongAnswerResetsAndComesBackToday() {
        let now = Date()
        var c = CardState.new(id: "x", now: now)
        SM2.review(&c, correct: true, now: now)
        SM2.review(&c, correct: false, now: now)
        XCTAssertEqual(c.repetitions, 0)
        XCTAssertEqual(c.lapses, 1)
        XCTAssertEqual(c.due.timeIntervalSince(now), SM2.relearnDelay, accuracy: 1)
        XCTAssertGreaterThanOrEqual(c.ease, 1.3)
    }
}

final class AgePolicyTests: XCTestCase {
    func testMinimumAgeByRegion() {
        XCTAssertEqual(AgePolicy.minimumAge(region: "US"), 13)
        XCTAssertEqual(AgePolicy.minimumAge(region: "DE"), 16)
        XCTAssertEqual(AgePolicy.minimumAge(region: "GB"), 16)
    }

    func testUsesYoungestPossibleBirthday() {
        // "now" = 15 Jun 2026. Born June 2013 → could be 12 (birthday 30 Jun) → restricted in the US.
        let now = DateComponents(calendar: .current, year: 2026, month: 6, day: 15).date!
        XCTAssertEqual(AgePolicy.tier(birthMonth: 6, birthYear: 2013, region: "US", now: now), .restricted)
        XCTAssertEqual(AgePolicy.tier(birthMonth: 5, birthYear: 2013, region: "US", now: now), .full)
    }
}

private extension Result {
    var err: Failure? { if case .failure(let e) = self { return e }; return nil }
}

// MARK: - Shop, shared state, revive, names, age (storefront)

final class ShopAndStateTests: XCTestCase {
    private func item(_ id: String) -> ShopItem { Catalog.items.first { $0.id == id }! }

    func testBuyWithCoinsAndEquip() {
        var s = SharedState()
        s.coins = 130
        XCTAssertEqual(ShopEngine.buy(item("outfit.tokyoHoodie"), state: &s, isPro: false).err, nil)
        XCTAssertEqual(s.coins, 10)
        XCTAssertTrue(ShopEngine.equip(item("outfit.tokyoHoodie"), state: &s, isPro: false))
        XCTAssertEqual(s.outfit, .tokyoHoodie)
    }

    func testNotEnoughCoinsAndProGate() {
        var s = SharedState()
        s.coins = 10
        XCTAssertEqual(ShopEngine.buy(item("outfit.luchadorMask"), state: &s, isPro: false).err, .notEnoughCoins)
        XCTAssertEqual(ShopEngine.buy(item("room.kyotoGarden"), state: &s, isPro: false).err, .needsPro)
        XCTAssertFalse(ShopEngine.equip(item("room.kyotoGarden"), state: &s, isPro: false))
        XCTAssertTrue(ShopEngine.equip(item("room.kyotoGarden"), state: &s, isPro: true))
    }

    func testVIPFallsBackWhenProLapses() {
        var s = SharedState()
        s.outfit = .starCrown
        s.roomTheme = .cottagecore
        XCTAssertEqual(Catalog.effectiveOutfit(s, isPro: false), .none)
        XCTAssertEqual(Catalog.effectiveRoom(s, isPro: false), .cozy)
        XCTAssertEqual(Catalog.effectiveOutfit(s, isPro: true), .starCrown)
    }

    func testOldSavedStateStillDecodes() throws {
        // An older save with only a couple of fields must not wipe progress.
        let json = #"{"coins": 42, "streak": 3, "blobName": "Pip"}"#.data(using: .utf8)!
        let s = try JSONDecoder().decode(SharedState.self, from: json)
        XCTAssertEqual(s.coins, 42)
        XCTAssertEqual(s.streak, 3)
        XCTAssertEqual(s.blobName, "Pip")
        XCTAssertEqual(s.roomTheme, .cozy)
        XCTAssertTrue(s.unlockedItems.isEmpty)
    }

    func testProForgivesOneMissedDay() {
        let cal = Calendar.current
        let day1 = Date(timeIntervalSince1970: 1_800_000_000)
        var pro = SharedState(); pro.recordActivity(at: day1, isPro: true)
        pro.recordActivity(at: cal.date(byAdding: .day, value: 2, to: day1)!, isPro: true)
        XCTAssertEqual(pro.streak, 2)
        var free = SharedState(); free.recordActivity(at: day1, isPro: false)
        free.recordActivity(at: cal.date(byAdding: .day, value: 2, to: day1)!, isPro: false)
        XCTAssertEqual(free.streak, 1)
    }

    func testReviveRules() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var s = SharedState()
        s.createdAt = now.addingTimeInterval(-10 * 3600)
        XCTAssertTrue(ReviveEngine.canRevive(s, isPro: false, now: now))
        s.lastReviveAt = now.addingTimeInterval(-2 * 86_400)
        XCTAssertFalse(ReviveEngine.canRevive(s, isPro: false, now: now))
        XCTAssertTrue(ReviveEngine.canRevive(s, isPro: true, now: now))
        s.createdAt = now   // fresh blob doesn't need reviving
        XCTAssertFalse(ReviveEngine.canRevive(s, isPro: true, now: now))
    }

    func testBlobNameCleaning() {
        XCTAssertEqual(BlobNameValidator.clean("  Mo@@chi!! "), "Mochi")
        XCTAssertEqual(BlobNameValidator.clean("http://evil.com"), "httpevilcom")
        XCTAssertEqual(BlobNameValidator.clean("!!!"), "Mochi")
        XCTAssertLessThanOrEqual(BlobNameValidator.clean(String(repeating: "a", count: 40)).count, 16)
    }

    func testStorefrontCanRaiseMinimumAge() {
        XCTAssertEqual(AgePolicy.minimumAge(region: "US", storefrontAlpha3: "DEU"), 16)
        XCTAssertEqual(AgePolicy.minimumAge(region: "US", storefrontAlpha3: "USA"), 13)
        XCTAssertEqual(AgePolicy.minimumAge(region: "FR", storefrontAlpha3: "USA"), 16)
    }
}

// MARK: - Passport, Speed Feed, second-blob slots, streak rules

final class PassportAndSlotTests: XCTestCase {
    func testThemesCoverEveryWordAndNightIsExclusive() {
        for language in AppLanguage.allCases {
            let entries = VocabLibrary.shared.entries(for: language)
            XCTAssertGreaterThanOrEqual(entries.count, 28, "\(language) vocab missing from the test bundle?")
            let night = entries.filter { $0.contexts == ["night"] }
            XCTAssertTrue(night.allSatisfy { PassportTheme.theme(for: $0) == .nighttime })
        }
    }

    func testCollectedOnlyAfterACorrectAnswer() {
        var s = SharedState()
        var card = CardState.new(id: "fr_cafe")
        s.cards["fr_cafe"] = card
        XCTAssertFalse(Passport.isCollected("fr_cafe", state: s))
        SM2.review(&card, correct: true)
        s.cards["fr_cafe"] = card
        XCTAssertTrue(Passport.isCollected("fr_cafe", state: s))
        XCTAssertEqual(Passport.progress(language: .french, state: s).collected, 1)
    }

    func testOldCardsWithoutCorrectCountStillLoad() throws {
        let json = #"{"id":"fr_cafe","repetitions":2,"due":"2026-01-01T00:00:00Z"}"#.data(using: .utf8)!
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let card = try dec.decode(CardState.self, from: json)
        XCTAssertTrue(card.isCollected)   // repetitions > 0 counts
    }

    func testSpeedFeedRewardCapsAndDailyLimit() {
        XCTAssertEqual(SpeedFeedEngine.reward(score: 7, isPro: false, playsToday: 0), 7)
        XCTAssertEqual(SpeedFeedEngine.reward(score: 40, isPro: false, playsToday: 0), SpeedFeedEngine.maxCoinsPerRun)
        XCTAssertEqual(SpeedFeedEngine.reward(score: 10, isPro: true, playsToday: 2), 20)
        XCTAssertEqual(SpeedFeedEngine.reward(score: 10, isPro: false, playsToday: 3), 0)
        XCTAssertEqual(SpeedFeedEngine.reward(score: -4, isPro: false, playsToday: 0), 0)
    }

    func testSlotStateAccessors() {
        var s = SharedState()
        XCTAssertNil(s.slotState(.mine))
        s.setSlot(.second, TogetherState(linkID: nil, language: .german, name: "Pip", mode: .detachedSolo))
        XCTAssertEqual(s.slotState(.second)?.language, .german)
        XCTAssertNil(s.slotState(.together))
        XCTAssertTrue(s.second?.isPlayable ?? false)
    }

    func testFrozenTogetherBlobDoesNotDecay() {
        var t = TogetherState()
        t.lastAnsweredAt = Date().addingTimeInterval(-30 * 3600)
        t.mode = .active
        XCTAssertEqual(MoodResolver.mood(together: t, at: .now), .sad)
        t.mode = .frozen
        XCTAssertEqual(MoodResolver.mood(together: t, at: .now), .idle)
    }

    func testEarnKeepsLifetimeCounterWhenSpending() {
        var s = SharedState()
        s.earn(50)
        s.coins -= 30          // spending in the shop
        XCTAssertEqual(s.lifetimeCoins, 50)   // grow-only counter for Co-Parenting
        XCTAssertEqual(s.coins, 20)
    }

    func testSharedBlobMergeCarriesLanguageAndKeepsHighestCounters() {
        let id = UUID()
        var a = SharedBlobRecord(blobID: id, name: "A", outfit: .none, skinHex: 1, appearanceUpdatedAt: Date(timeIntervalSince1970: 10))
        a.language = .japanese
        var b = SharedBlobRecord(blobID: id, name: "B", outfit: .sombrero, skinHex: 2, appearanceUpdatedAt: Date(timeIntervalSince1970: 20))
        b.language = .german
        a.coinsByUser = ["u1": 5]; b.coinsByUser = ["u1": 9, "u2": 1]
        let m = a.merged(with: b)
        XCTAssertEqual(m.name, "B")
        XCTAssertEqual(m.language, .german)
        XCTAssertEqual(m.coinsByUser["u1"], 9)
        XCTAssertEqual(m.totalCoins, 10)
    }

    func testBackendErrorMapping() {
        XCTAssertEqual(CoParentingError(BackendError.server("rate_limited")), .rateLimited)
        XCTAssertEqual(CoParentingError(BackendError.server("ERROR: slot_in_use")), .slotInUse)
        XCTAssertEqual(CoParentingError(BackendError.notConfigured), .notConfigured)
    }
}

final class WidgetReadinessTests: XCTestCase {
    func testSavedBlobHintExplainsHowToKeepACopy() {
        let hint = BlobChoice.keptCopy.setupHint
        XCTAssertTrue(hint.contains("Keep a copy"))
        XCTAssertFalse(hint.contains("Pro"))
        XCTAssertNotEqual(hint, BlobChoice.second.setupHint)
    }

    func testBoundariesIncludeEachTransitionOnce() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 5, hour: 8)))
        let state = SharedState()
        let dates = SlotScheduler.boundaries(after: start, within: 24 * 3600, state: state,
                                             isPro: false, calendar: calendar)
        XCTAssertEqual(dates, [5, 11, 16, 24].map { start.addingTimeInterval(Double($0) * 3600) })
        XCTAssertTrue(SlotScheduler.boundaries(after: start, within: 0, state: state,
                                               isPro: false, calendar: calendar).isEmpty)
    }

    func testMultiDayBoundariesAcrossDaylightSavingChanges() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        for (month, day) in [(3, 7), (10, 31)] {
            let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: month, day: day)))
            let end = try XCTUnwrap(calendar.date(byAdding: .day, value: 3, to: start))
            let dates = SlotScheduler.boundaries(after: start, within: end.timeIntervalSince(start),
                                                 state: SharedState(), isPro: false, calendar: calendar)
            XCTAssertEqual(dates.map { calendar.component(.hour, from: $0) },
                           [8, 13, 19, 0, 8, 13, 19, 0, 8, 13, 19, 0])
            XCTAssertEqual(dates.last, end)
            XCTAssertEqual(dates, Set(dates).sorted())
        }
    }

    func testMidnightClockJumpDoesNotExtendFinalWidgetSlot() throws {
        let transitions = [("America/Santiago", 9, 6), ("Africa/Cairo", 4, 24),
                           ("America/Havana", 3, 8), ("Asia/Beirut", 3, 29)]
        var state = SharedState()
        state.activeEndHour = 24
        for (zone, month, day) in transitions {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
            let noon = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12)))
            let midnight = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: month, day: day + 1)))
            for pro in [false, true] {
                let slots = SlotScheduler.slots(on: noon, state: state, isPro: pro, calendar: calendar)
                XCTAssertEqual(slots.last?.end, midnight, zone)
                let boundaries = SlotScheduler.boundaries(after: midnight.addingTimeInterval(-1800),
                                                          within: 7200, state: state, isPro: pro, calendar: calendar)
                XCTAssertEqual(boundaries, [midnight], zone)
            }
        }
    }

    func testSlotHoursFollowLocalClockAcrossDST() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        for (month, day) in [(3, 8), (11, 1)] {
            let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12)))
            let slots = SlotScheduler.slots(on: date, state: SharedState(), isPro: false, calendar: calendar)
            XCTAssertEqual(slots.map { calendar.component(.hour, from: $0.start) }, [8, 13, 19])
        }

        var state = SharedState()
        state.activeStartHour = 1
        state.activeEndHour = 4
        state.askIntervalMinutes = 60
        let spring = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8)))
        let slots = SlotScheduler.slots(on: spring, state: state, isPro: true, calendar: calendar)
        XCTAssertEqual(slots.map { calendar.component(.hour, from: $0.start) }, [1, 3])
        XCTAssertTrue(slots.allSatisfy { $0.start < $0.end })
    }

    func testCorruptProgressDoesNotDecodeAsAnEmptyWallet() {
        XCTAssertThrowsError(try JSONDecoder().decode(SharedState.self, from: Data(#"{"coins":"corrupt"}"#.utf8)))
    }

    func testSharedAccessClosesAtExpiry() {
        let expiry = Date(timeIntervalSinceReferenceDate: 7_000)
        let verifiedAt = expiry.addingTimeInterval(-60)
        let state = TogetherState(linkID: UUID(), accessUntil: expiry, accessVerifiedAt: verifiedAt)
        XCTAssertFalse(state.isPlayable(at: verifiedAt.addingTimeInterval(-1)))
        XCTAssertFalse(TogetherState(linkID: UUID(), accessUntil: expiry).isPlayable(at: verifiedAt))
        XCTAssertTrue(state.isPlayable(at: expiry.addingTimeInterval(-1)))
        XCTAssertFalse(state.isPlayable(at: expiry))
    }
}

final class LaunchHardeningTests: XCTestCase {
    func testAppleRelayAccountPreservesFirstSignInName() throws {
        let id = UUID().uuidString.lowercased()
        let first = AuthAccount(provider: .apple, userID: id, signedInAt: .now,
                                providerUserID: "apple-subject", displayName: "  Sam  ")
            .preservingDisplayName(from: nil)

        for name: String? in [nil, "", " \n\t "] {
            let returning = AuthAccount(provider: .apple, userID: id, signedInAt: .now,
                                        providerUserID: "apple-subject", displayName: name)
            XCTAssertEqual(returning.preservingDisplayName(from: first).displayName, "Sam")
        }

        let oldAccount = """
        {"provider":"apple","userID":"\(id)","signedInAt":0,
         "providerUserID":"apple-subject","email":"alias@privaterelay.appleid.com"}
        """
        let returning = try JSONDecoder().decode(AuthAccount.self, from: Data(oldAccount.utf8))
        XCTAssertEqual(returning.userID, id)
        XCTAssertEqual(returning.preservingDisplayName(from: first).displayName, "Sam")
        XCTAssertNil(AuthAccount(provider: .apple, userID: UUID().uuidString, signedInAt: .now)
            .preservingDisplayName(from: first).displayName)
    }

    func testSharedStateDecodingBoundsAndLegacyFallback() throws {
        XCTAssertNil(SharedStore.decode(Data("{".utf8)))
        XCTAssertNil(SharedStore.decode(Data(repeating: 32, count: SharedStore.maximumStateBytes + 1)))
        let oldState = try XCTUnwrap(SharedStore.decode(Data(#"{"coins":35,"language":"french"}"#.utf8)))
        XCTAssertEqual(oldState.coins, 35)
        XCTAssertEqual(oldState.language, .french)
        XCTAssertNil(oldState.together)
    }

    func testCorruptedScheduleAndExtremeReviewCountersAreBounded() {
        var state = SharedState()
        state.activeStartHour = Int.min
        state.activeEndHour = Int.max
        state.askIntervalMinutes = Int.min
        XCTAssertLessThanOrEqual(SlotScheduler.slots(on: .now, state: state, isPro: true).count, 96)

        var card = CardState.new(id: "sample")
        card.repetitions = Int.max
        card.intervalDays = Int.max
        card.correctCount = Int.max
        SM2.review(&card, correct: true)
        XCTAssertEqual(card.correctCount, Int.max)
        XCTAssertEqual(card.repetitions, Int.max)
        XCTAssertLessThan(card.intervalDays, Int.max)
    }

    func testOfflineAnswerReplayDoesNotGrantCoinsTwice() throws {
        let day = Calendar.current.startOfDay(for: .now)
        let now = try XCTUnwrap(Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: day))
        var state = SharedState()
        state.language = .french
        state.createdAt = day
        let slot = try XCTUnwrap(SlotScheduler.current(at: now, state: state, isPro: false))
        let question = try XCTUnwrap(QuestionEngine.question(slot: slot, language: .french, state: state))
        let generation = AnswerEngine.generation(for: .mine, state: state)
        func answer(_ state: inout SharedState) {
            AnswerEngine.submit(questionID: question.id, slotID: slot.id, windowID: slot.answerWindowID,
                                generation: generation, choice: question.correctIndex, slot: .mine,
                                isPro: false, now: now, state: &state)
        }

        answer(&state)
        var reopened = try JSONDecoder().decode(SharedState.self, from: JSONEncoder().encode(state))
        answer(&reopened)
        XCTAssertEqual(reopened.totalAnswered, 1)
        XCTAssertEqual(reopened.coins, AnswerEngine.baseCoins)
        XCTAssertEqual(reopened.cards[question.cardID]?.repetitions, 1)
    }

    func testOfflineShopRetryDoesNotSpendCoinsTwice() throws {
        let item = try XCTUnwrap(Catalog.items.first { $0.id == "outfit.tokyoHoodie" })
        var state = SharedState()
        state.coins = item.price * 2
        try ShopEngine.buy(item, state: &state, isPro: false).get()
        let stored = try JSONEncoder().encode(state)
        var reopened = try JSONDecoder().decode(SharedState.self, from: stored)
        XCTAssertEqual(ShopEngine.buy(item, state: &reopened, isPro: false).err, .alreadyOwned)
        XCTAssertEqual(reopened.coins, item.price)
    }

    func testPendingOfflineActivityOnlyReplaysForItsOwnerAndLink() {
        let linkID = UUID()
        let ownerID = UUID().uuidString.lowercased()
        var state = SharedState()
        state.pendingLinkActivity = PendingLinkActivity(linkID: linkID, ownerID: ownerID,
                                                       coins: 10, answers: 2, answeredSlotID: "20261207-0480")
        let record = SharedBlobRecord(blobID: UUID(), name: "Mochi", outfit: .none, skinHex: 1,
                                      appearanceUpdatedAt: .now)
        let restored = CoParentingStore.localRecord(base: record, linkID: linkID, myID: ownerID, state: state)
        XCTAssertEqual(restored.coinsByUser[ownerID], 10)
        XCTAssertEqual(restored.answeredByUser[ownerID], 2)
        XCTAssertTrue(CoParentingStore.localRecord(base: record, linkID: UUID(), myID: ownerID, state: state)
            .answeredByUser.isEmpty)
        XCTAssertTrue(CoParentingStore.localRecord(base: record, linkID: linkID, myID: "different", state: state)
            .answeredByUser.isEmpty)
    }

    func testBackendResponsesExposeOnlyRecognizedCodes() {
        let privateError = Data(#"{"message":"insert failed at public.apple_tokens","details":"db internals"}"#.utf8)
        XCTAssertEqual(SupabaseClient.errorMessage(privateError, status: 500),
                       "The cloud request couldn't be completed. Try again.")
        let knownError = Data(#"{"error":"nudge_cooldown"}"#.utf8)
        XCTAssertEqual(SupabaseClient.errorMessage(knownError, status: 429), "nudge_cooldown")
        let prefixedError = Data(#"{"message":"ERROR: slot_in_use"}"#.utf8)
        XCTAssertEqual(SupabaseClient.errorMessage(prefixedError, status: 400), "slot_in_use")
    }
}

final class SpeedFeedRoundTests: XCTestCase {
    private func question(_ slot: String) -> Question {
        Question(slotID: slot, cardID: "fr_cafe", prompt: "le café", reading: nil,
                 choices: ["coffee", "tea", "water"], correctIndex: 0, isNew: false)
    }

    func testOnlyCurrentQuestionCanBeAnsweredOnce() {
        let start = ContinuousClock.now
        var round = SpeedFeedRound(start: start)
        let first = question("one")
        let second = question("two")
        round.question = first
        XCTAssertFalse(round.accept(-1, for: first, at: start))
        XCTAssertTrue(round.accept(0, for: first, at: start))
        XCTAssertFalse(round.accept(0, for: first, at: start))
        round.question = second
        XCTAssertFalse(round.accept(1, for: first, at: start))
        XCTAssertTrue(round.accept(1, for: second, at: start))
    }

    func testDeadlineRejectsAnswersEvenBeforeNextTimerTick() {
        let start = ContinuousClock.now
        let end = start.advanced(by: .seconds(60))
        var round = SpeedFeedRound(start: start)
        let q = question("one")
        round.question = q
        XCTAssertEqual(round.remaining(at: start.advanced(by: .seconds(42))), 18)
        XCTAssertTrue(round.accept(0, for: q, at: end.advanced(by: .milliseconds(-1))))
        round.question = question("two")
        XCTAssertFalse(round.accept(0, for: question("two"), at: end))
        XCTAssertFalse(round.accept(0, for: question("two"), at: end.advanced(by: .seconds(1))))
        XCTAssertEqual(round.remaining(at: end.advanced(by: .seconds(1))), 0)
    }
}

final class LocalProgressTests: XCTestCase {
    func testClockRollbackCannotAdvanceStreak() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let today = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
        for pro in [false, true] {
            var state = SharedState()
            for offset in [0, -1, 0, -2, 0] {
                state.recordActivity(at: today.addingTimeInterval(Double(offset) * 86400),
                                     isPro: pro, calendar: calendar)
                XCTAssertEqual(state.lastActiveDay, today)
                XCTAssertEqual(state.streak, 1)
            }
            state.recordActivity(at: today.addingTimeInterval(86400), isPro: pro, calendar: calendar)
            XCTAssertEqual(state.streak, 2)
        }
    }

    func testNextStartUsesSuppliedTimeZone() throws {
        for zone in ["Asia/Tokyo", "America/New_York"] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
            let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 5, hour: 18)))
            let next = SlotScheduler.nextStart(after: date, state: SharedState(), isPro: false, calendar: calendar)
            XCTAssertEqual(next, date.addingTimeInterval(3600))
        }
    }

    func testSecondLanguageAlwaysDiffersFromPrimary() {
        var state = SharedState()
        for primary in AppLanguage.allCases {
            state.language = primary
            for preferred in AppLanguage.allCases {
                let selected = state.secondBlobLanguage(preferred: preferred)
                XCTAssertNotEqual(selected, primary)
                if preferred != primary { XCTAssertEqual(selected, preferred) }
            }
        }
    }

    func testSharedCoinTotalSurvivesReloadWithoutChangingDeviceCounters() throws {
        let id = UUID()
        var state = SharedState()
        state.together = TogetherState(linkID: id, answerGeneration: UUID(), cloudOwnerID: "guest",
                                       linkCoins: 10, linkAnswers: 2, syncedTotalCoins: 45, mode: .readOnly)
        let saved = try JSONDecoder().decode(SharedState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(saved.together?.syncedTotalCoins, 45)
        let base = SharedBlobRecord(blobID: UUID(), name: "Pip", outfit: .none, skinHex: 0, appearanceUpdatedAt: .now)
        let record = CoParentingStore.localRecord(base: base, linkID: id, myID: "guest", state: saved)
        XCTAssertEqual(record.coinsByUser, ["guest": 10])
    }
}

final class DailyRewardTests: XCTestCase {
    private func calendar(_ zone: String) throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
        return calendar
    }

    func testTravelAndRelaunchPreserveBothRewardCaps() throws {
        let tokyo = try calendar("Asia/Tokyo")
        let utc = try calendar("UTC")
        let now = try XCTUnwrap(tokyo.date(from: DateComponents(year: 2026, month: 5, day: 5, hour: 18)))
        var state = SharedState()
        let day = state.beginRewardDay(at: now, previous: nil, calendar: tokyo)
        state.practiceCoinsDay = day
        state.speedFeedDay = day
        state = try JSONDecoder().decode(SharedState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(state.beginRewardDay(at: now, previous: state.practiceCoinsDay, calendar: utc), day)
        XCTAssertEqual(state.beginRewardDay(at: now, previous: state.speedFeedDay, calendar: utc), day)
        XCTAssertEqual(state.rewardDay(at: now, previous: state.speedFeedDay, calendar: utc), day)
        let midnight = now.addingTimeInterval(6 * 3600)
        XCTAssertEqual(state.beginRewardDay(at: midnight, previous: day, calendar: utc), midnight)
    }

    func testLegacyDayDoesNotResetOnTimeZoneChange() throws {
        let tokyo = try calendar("Asia/Tokyo")
        let utc = try calendar("UTC")
        let now = try XCTUnwrap(tokyo.date(from: DateComponents(year: 2026, month: 5, day: 5, hour: 18)))
        let previous = tokyo.startOfDay(for: now)
        var state = try XCTUnwrap(SharedStore.decode(Data(#"{"practiceCoinsToday":30}"#.utf8)))
        XCTAssertEqual(state.beginRewardDay(at: now, previous: previous, calendar: utc), previous)
        XCTAssertGreaterThan(state.beginRewardDay(at: now.addingTimeInterval(86400), previous: previous,
                                                 calendar: utc), previous)
    }

    func testOriginalRewardZoneFollowsBothDaylightSavingChanges() throws {
        let ny = try calendar("America/New_York")
        let utc = try calendar("UTC")
        for (month, day, hours) in [(3, 8, 23), (11, 1, 25)] {
            var state = SharedState()
            let start = try XCTUnwrap(ny.date(from: DateComponents(year: 2026, month: month, day: day)))
            let first = state.beginRewardDay(at: start, previous: nil, calendar: ny)
            let next = start.addingTimeInterval(Double(hours) * 3600)
            XCTAssertEqual(state.beginRewardDay(at: next.addingTimeInterval(-1), previous: first, calendar: utc), first)
            XCTAssertEqual(state.beginRewardDay(at: next, previous: first, calendar: utc), next)
        }
    }
}

final class CottagecoreTests: XCTestCase {
    func testInvalidCanvasSkipsDrawing() {
        for width: CGFloat in [0, -1, .infinity, .nan] {
            XCTAssertNil(RoomBackdrop.ginghamStep(size: CGSize(width: width, height: 350), floorTop: 280))
        }
        XCTAssertNil(RoomBackdrop.ginghamStep(size: CGSize(width: 320, height: 0), floorTop: 280))
        XCTAssertNil(RoomBackdrop.ginghamStep(size: CGSize(width: 320, height: 350), floorTop: .infinity))
    }

    func testGinghamSpacingIsBoundedAndPreservesNormalLayout() throws {
        let normal = CGSize(width: 350, height: 600)
        XCTAssertEqual(RoomBackdrop.ginghamStep(size: normal, floorTop: 480), 25)
        let narrow = CGSize(width: 0.001, height: 1200)
        let step = try XCTUnwrap(RoomBackdrop.ginghamStep(size: narrow, floorTop: 960))
        XCTAssertGreaterThanOrEqual(step, 960 / 256.0)
    }
}

final class CalendarIsolationTests: XCTestCase {
    func testCalendarChangesPreserveLocalWindowsAndAnswerIdentity() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 6, hour: 9)))
        for pro in [false, true] {
            let slots = SlotScheduler.slots(on: now, state: SharedState(), isPro: pro, calendar: calendar)
            let first = try XCTUnwrap(slots.first)
            XCTAssertEqual(calendar.component(.hour, from: first.start), pro ? 7 : 8)
            for id in [Calendar.Identifier.buddhist, .hebrew, .japanese, .persian, .islamicUmmAlQura] {
                var changed = Calendar(identifier: id)
                changed.timeZone = calendar.timeZone
                let other = SlotScheduler.slots(on: now, state: SharedState(), isPro: pro, calendar: changed)
                XCTAssertEqual(other, slots)
                XCTAssertTrue(other[0].alreadyAnswered(first.id, feedback: nil, calendar: changed))
                XCTAssertFalse(other[1].alreadyAnswered(first.id, feedback: nil, calendar: changed))
            }
        }
    }

    func testLegacyAnswersBlockReplaysWithoutBlockingFutureDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 6, hour: 9)))
        let slots = SlotScheduler.slots(on: now, state: SharedState(), isPro: false, calendar: calendar)
        for previous in ["25690506-0480", "20260506-0480", "00080506-0480"] {
            let feedback = Feedback(slotID: previous, cardID: "fr_cafe", wasCorrect: true,
                                    answeredAt: now, coinsEarned: 5, prompt: "café", meaning: "coffee")
            for saved in [feedback, nil] {
                XCTAssertTrue(slots[0].alreadyAnswered(previous, feedback: saved, calendar: calendar))
                XCTAssertFalse(slots[1].alreadyAnswered(previous, feedback: saved, calendar: calendar))
            }
        }
        XCTAssertFalse(slots[0].alreadyAnswered("25690505-1140", feedback: nil, calendar: calendar))
    }

    func testDemoAndOnboardingUseGregorianBirthdays() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-05-06T09:00:00Z"))
        for id in [Calendar.Identifier.japanese, .persian, .islamicUmmAlQura] {
            let calendar = Calendar(identifier: id)
            XCTAssertEqual(AgePolicy.tier(birthMonth: 1, birthYear: 1990, region: "US", now: now,
                                          calendar: calendar), .full)
            XCTAssertEqual(AgePolicy.tier(birthMonth: 1, birthYear: 2026,
                                          region: "US", now: now, calendar: calendar), .restricted)
        }
    }
}

final class TravelAndPassportTests: XCTestCase {
    private func calendar(_ zone: String) throws -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
        return cal
    }

    func testTravelPreservesStreakThroughRelaunchAndDaylightSaving() throws {
        let home = try calendar("America/New_York")
        let start = try XCTUnwrap(home.date(from: DateComponents(year: 2026, month: 3, day: 8)))
        var state = SharedState()
        state.recordActivity(at: start, isPro: false, calendar: home)
        state = try JSONDecoder().decode(SharedState.self, from: JSONEncoder().encode(state))
        for zone in ["Europe/Paris", "Pacific/Kiritimati", "Pacific/Honolulu"] {
            let away = try calendar(zone)
            var copy = state
            copy.recordActivity(at: start.addingTimeInterval(23 * 3600 - 1), isPro: false, calendar: away)
            XCTAssertEqual(copy.streak, 1)
            copy.recordActivity(at: start.addingTimeInterval(23 * 3600), isPro: false, calendar: away)
            XCTAssertEqual(copy.streak, 2)
            copy.recordActivity(at: start.addingTimeInterval(24 * 3600), isPro: false, calendar: home)
            XCTAssertEqual(copy.streak, 2)
        }
    }

    func testOlderStreakSurvivesEastwardTravel() throws {
        let paris = try calendar("Europe/Paris")
        let midnight = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-05-06T00:00:00Z"))
        var state = SharedState()
        state.lastActiveDay = midnight
        state.streak = 7
        state.recordActivity(at: midnight.addingTimeInterval(23 * 3600), isPro: false, calendar: paris)
        XCTAssertEqual(state.lastActiveDay, midnight)
        state.recordActivity(at: midnight.addingTimeInterval(33 * 3600), isPro: false, calendar: paris)
        XCTAssertEqual(state.streak, 8)
    }

    func testEverySecondaryLanguageIsSelectableForStudy() {
        for primary in AppLanguage.allCases {
            for other in AppLanguage.allCases where other != primary {
                var state = SharedState()
                state.language = primary
                state.second = TogetherState(language: other)
                XCTAssertEqual(Passport.selection(other, in: state), other)
                state.second = nil
                XCTAssertEqual(Passport.selection(other, in: state), primary)
            }
        }
    }

    func testKeptCopyLanguageAndStickersRemainAvailable() throws {
        var state = SharedState()
        state.language = .french
        state.keptCopy = TogetherState(language: .german, mode: .detachedSolo)
        state.together = TogetherState(language: .german)
        XCTAssertEqual(Passport.languages(in: state), [.french, .german])
        state.together = nil
        let entry = try XCTUnwrap(VocabLibrary.shared.entries(for: .german).first)
        var card = CardState.new(id: entry.id)
        SM2.review(&card, correct: true)
        state.cards[entry.id] = card
        let saved = try JSONDecoder().decode(SharedState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(Passport.selection(.german, in: saved), .german)
        XCTAssertEqual(Passport.progress(language: .german, state: saved).collected, 1)
    }

    func testLegacyStickerSurvivesMissAndReload() throws {
        for repetitions in [0, 3] {
            let json = Data(#"{"id":"fr_cafe","repetitions":\#(repetitions)}"#.utf8)
            var card = try JSONDecoder().decode(CardState.self, from: json)
            SM2.review(&card, correct: false)
            let saved = try JSONDecoder().decode(CardState.self, from: JSONEncoder().encode(card))
            XCTAssertEqual(saved.isCollected, repetitions > 0)
            XCTAssertEqual(saved.repetitions, 0)
        }
    }

    func testPickerAndAgeUseTheSameGregorianMonthAndYear() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-05-06T09:00:00Z"))
        for id in [Calendar.Identifier.japanese, .hebrew, .coptic, .islamicUmmAlQura, .buddhist] {
            var device = Calendar(identifier: id)
            device.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
            let picker = AgePolicy.birthCalendar(from: device)
            XCTAssertEqual(picker.component(.year, from: now), 2026)
            XCTAssertEqual(picker.monthSymbols.count, 12)
            XCTAssertEqual(picker.timeZone, device.timeZone)
            XCTAssertEqual(AgePolicy.age(birthMonth: 4, birthYear: 1990, now: now, calendar: device), 36)
            XCTAssertEqual(AgePolicy.age(birthMonth: 13, birthYear: 1990, now: now, calendar: device), 0)
            XCTAssertEqual(AgePolicy.tier(birthMonth: 5, birthYear: 2013, region: "US", now: now,
                                          calendar: device), .restricted)
        }
    }
}

final class PracticeRoundTests: XCTestCase {
    private func question(_ slot: String) -> Question {
        Question(slotID: slot, cardID: "fr_cafe", prompt: "le café", reading: nil,
                 choices: ["coffee", "tea", "water"], correctIndex: 0, isNew: false)
    }

    func testDelayedAnswerCannotClaimNextRoundEvenForSameCard() {
        let first = question("practice-1")
        let second = question("practice-2")
        var round = PracticeRound(question: first)
        XCTAssertTrue(round.accept(0, for: first))
        XCTAssertFalse(round.accept(0, for: first))
        round = PracticeRound(question: second)
        XCTAssertFalse(round.accept(0, for: first))
        XCTAssertNil(round.picked)
        XCTAssertTrue(round.accept(1, for: second))
        XCTAssertFalse(round.accept(0, for: second))
        XCTAssertEqual(round.picked, 1)
    }

    func testInvalidChoicesDoNotConsumePracticeAnswer() {
        let q = question("practice-1")
        var round = PracticeRound(question: nil)
        XCTAssertFalse(round.accept(0, for: q))
        round = PracticeRound(question: q)
        XCTAssertFalse(round.accept(-1, for: q))
        XCTAssertFalse(round.accept(q.choices.count, for: q))
        XCTAssertTrue(round.accept(0, for: q))
    }
}
