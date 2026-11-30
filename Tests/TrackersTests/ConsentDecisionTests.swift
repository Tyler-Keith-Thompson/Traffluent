import Events
import Testing
import Trackers

@Suite("Consent: following decisions", .timeLimit(.minutes(1)))
struct ConsentDecisionTests {
    @Test("A new reader of a category first receives the status it has now")
    func startsWithCurrentStatus() async {
        let consent = Consent([.analytics: .granted])
        let tracker = Tracker(consent: consent)
        let sut = consent.statuses(of: .analytics)
        let expected: [ConsentStatus] = [.granted]

        await tracker.finish()
        var actual: [ConsentStatus] = []
        for await status in sut {
            actual.append(status)
        }

        #expect(actual == expected)
    }

    @Test("A category not given a status starts its reader at undecided")
    func startsUndecided() async {
        let consent = Consent([.analytics: .granted])
        let tracker = Tracker(consent: consent)
        let sut = consent.statuses(of: .advertising)
        let expected: [ConsentStatus] = [.undecided]

        await tracker.finish()
        var actual: [ConsentStatus] = []
        for await status in sut {
            actual.append(status)
        }

        #expect(actual == expected)
    }

    @Test("A grant then a denial reach a reader, in order, after the status it started with")
    func grantThenDeny() async {
        let consent = Consent()
        let tracker = Tracker(consent: consent)
        let sut = consent.statuses(of: .analytics)
        let expected: [ConsentStatus] = [.undecided, .granted, .denied]

        consent.grant(.analytics)
        consent.deny(.analytics)
        await tracker.finish()
        var actual: [ConsentStatus] = []
        for await status in sut {
            actual.append(status)
        }

        #expect(actual == expected)
    }

    @Test("Deciding another category yields nothing to a category's reader")
    func otherCategoryYieldsNothing() async {
        let consent = Consent()
        let tracker = Tracker(consent: consent)
        let sut = consent.statuses(of: .analytics)
        let expected: [ConsentStatus] = [.undecided, .denied]

        consent.grant(.advertising)
        consent.deny(.functional, .advertising)
        consent.deny(.analytics)
        await tracker.finish()
        var actual: [ConsentStatus] = []
        for await status in sut {
            actual.append(status)
        }

        #expect(actual == expected)
    }

    @Test("A decision that leaves the status as it was yields nothing: only changes do")
    func repeatedDecisionYieldsNothing() async {
        let consent = Consent([.analytics: .denied])
        let tracker = Tracker(consent: consent)
        let sut = consent.statuses(of: .analytics)
        let expected: [ConsentStatus] = [.denied, .granted]

        consent.deny(.analytics)
        consent.grant(.analytics)
        consent.grant(.analytics)
        await tracker.finish()
        var actual: [ConsentStatus] = []
        for await status in sut {
            actual.append(status)
        }

        #expect(actual == expected)
    }

    @Test("A decision naming no category yields nothing")
    func emptyDecisionYieldsNothing() async {
        let consent = Consent()
        let tracker = Tracker(consent: consent)
        let sut = consent.decisions()
        let expected: [ConsentDecision] = []

        consent.grant()
        consent.deny()
        await tracker.finish()
        var actual: [ConsentDecision] = []
        for await decision in sut {
            actual.append(decision)
        }

        #expect(actual == expected)
    }

    @Test("Each call makes a stream of its own, so two readers at once each read every status")
    func independentReaders() async {
        let consent = Consent()
        let tracker = Tracker(consent: consent)
        let first = consent.statuses(of: .analytics)
        let second = consent.statuses(of: .analytics)
        let expected: [[ConsentStatus]] = [[.undecided, .granted, .denied], [.undecided, .granted, .denied]]

        consent.grant(.analytics)
        consent.deny(.analytics)
        await tracker.finish()
        async let firstStatuses = first.reduce(into: [ConsentStatus]()) { $0.append($1) }
        async let secondStatuses = second.reduce(into: [ConsentStatus]()) { $0.append($1) }
        let actual = await [firstStatuses, secondStatuses]

        #expect(actual == expected)
    }

    @Test("A reader started after a decision starts at that decision's status")
    func laterReaderStartsAtLaterStatus() async {
        let consent = Consent()
        let tracker = Tracker(consent: consent)
        consent.grant(.analytics)
        let sut = consent.statuses(of: .analytics)
        let expected: [ConsentStatus] = [.granted, .denied]

        consent.deny(.analytics)
        await tracker.finish()
        var actual: [ConsentStatus] = []
        for await status in sut {
            actual.append(status)
        }

        #expect(actual == expected)
    }

    @Test("A reader of every category starts with each decided category by name, undecided ones left out")
    func decisionsStartWithDecided() async {
        let consent = Consent([.personalization: .denied, .analytics: .granted, .functional: .undecided])
        let tracker = Tracker(consent: consent)
        let sut = consent.decisions()
        let expected = [
            ConsentDecision(category: .analytics, status: .granted),
            ConsentDecision(category: .personalization, status: .denied),
        ]

        await tracker.finish()
        var actual: [ConsentDecision] = []
        for await decision in sut {
            actual.append(decision)
        }

        #expect(actual == expected)
    }

    @Test("A decision of several categories yields one decision for each it changes, by name")
    func decisionsOfSeveralCategories() async {
        let consent = Consent([.analytics: .granted])
        let tracker = Tracker(consent: consent)
        let sut = consent.decisions()
        let expected = [
            ConsentDecision(category: .analytics, status: .granted),
            ConsentDecision(category: .advertising, status: .granted),
            ConsentDecision(category: .functional, status: .granted),
            ConsentDecision(category: .analytics, status: .denied),
        ]

        consent.grant(.functional, .analytics, .advertising)
        consent.deny(.analytics)
        await tracker.finish()
        var actual: [ConsentDecision] = []
        for await decision in sut {
            actual.append(decision)
        }

        #expect(actual == expected)
    }

    @Test("A reader's stream stays open while any tracker given the consent runs, and ends when the last finishes")
    func endsWithLastTracker() async {
        let consent = Consent()
        let first = Tracker(consent: consent)
        let second = Tracker(consent: consent)
        let sut = consent.statuses(of: .analytics)
        let expected: [ConsentStatus] = [.undecided, .granted]

        await first.finish()
        consent.grant(.analytics)
        await second.finish()
        consent.deny(.analytics)
        var actual: [ConsentStatus] = []
        for await status in sut {
            actual.append(status)
        }

        #expect(actual == expected)
    }

    @Test("A stream made once every tracker has finished yields the status now, then ends")
    func streamAfterTrackersFinished() async {
        let consent = Consent([.analytics: .granted])
        let tracker = Tracker(consent: consent)
        await tracker.finish()
        let expected: [ConsentStatus] = [.denied]

        consent.deny(.analytics)
        var actual: [ConsentStatus] = []
        for await status in consent.statuses(of: .analytics) {
            actual.append(status)
        }

        #expect(actual == expected)
        #expect(consent.decisionStreamCount == 0)
    }

    @Test("A tracker given the consent after the others finished keeps new streams open until it finishes")
    func trackerJoiningAfterFinish() async {
        let consent = Consent()
        let first = Tracker(consent: consent)
        await first.finish()
        let second = Tracker(consent: consent)
        let sut = consent.statuses(of: .analytics)
        let expected: [ConsentStatus] = [.undecided, .granted]

        consent.grant(.analytics)
        await second.finish()
        var actual: [ConsentStatus] = []
        for await status in sut {
            actual.append(status)
        }

        #expect(actual == expected)
    }

    @Test("With no tracker given it, a reader's stream ends once the consent is gone")
    func endsWithConsent() async {
        func statuses() -> AsyncStream<ConsentStatus> {
            let consent = Consent()
            let statuses = consent.statuses(of: .analytics)
            consent.grant(.analytics)
            return statuses
        }
        let sut = statuses()
        let expected: [ConsentStatus] = [.undecided, .granted]

        var actual: [ConsentStatus] = []
        for await status in sut {
            actual.append(status)
        }

        #expect(actual == expected)
    }

    @Test("A cancelled reader's stream is let go by the consent")
    func cancelledReaderForgotten() async {
        let consent = Consent()
        let tracker = Tracker(consent: consent)
        let statuses = consent.statuses(of: .analytics)
        let decisions = consent.decisions()
        let openBefore = consent.decisionStreamCount
        let reader = Task {
            for await _ in statuses {}
            for await _ in decisions {}
        }

        reader.cancel()
        await reader.value
        let actual = consent.decisionStreamCount
        await tracker.finish()

        #expect(openBefore == 2)
        #expect(actual == 0)
    }

    @Test("A stream its reader lets go of is let go by the consent")
    func releasedStreamForgotten() async {
        let consent = Consent()
        let tracker = Tracker(consent: consent)
        let kept = consent.statuses(of: .analytics)

        do {
            _ = consent.statuses(of: .analytics)
            _ = consent.decisions()
        }
        let actual = consent.decisionStreamCount
        await tracker.finish()
        for await _ in kept {}

        #expect(actual == 1)
    }

    @Test("Every stream is let go once the last tracker finishes")
    func finishedStreamsForgotten() async {
        let consent = Consent()
        let tracker = Tracker(consent: consent)
        let statuses = consent.statuses(of: .analytics)
        let decisions = consent.decisions()

        await tracker.finish()
        let actual = consent.decisionStreamCount
        for await _ in statuses {}
        for await _ in decisions {}

        #expect(actual == 0)
    }
}
