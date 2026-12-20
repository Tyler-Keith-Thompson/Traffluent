# Planted bugs for Destinations; run with `just mutate Destinations`. See scripts/mutate.py.
#
# Each mutant is Mutant(name, file, old, new), where `old` occurs once in Sources/Destinations/<file>
# (or `nth=` picks one), and mode="stmt" replaces whole statements rather than an expression.
# Every mutant must be caught; one that survives needs a test, or a note here saying why it is
# equivalent to the original.
#
# Known equivalent mutants (left out, as they would survive by design):
# - Dropping `print(line(for: record))` from ConsoleDestination.receive: what it writes to standard
#   output is the observable effect, and tests don't capture the process's output.
# - The default clock (ContinuousClock) swapped for SuspendingClock in `batch(clock:)`: the two
#   differ only while the device sleeps, which no test can arrange.
# - Delivering to no destination at all: the same observable bug as nodelivery below, which
#   drops every destination's receive.
# - The read-back after the delivery loop ends (`_ = await redeliverWhileCaughtUp()` and its
#   cancellation check): every drop is counted in the same lock as its yield, so the loop's last
#   pass has already read every dropped batch back; it is there in case that ever changes.
# - The cancellation check before each read-back: without it a cancelled delivery reads one more
#   batch and hands it to a destination whose receive returns at once, and the check after the
#   receive still leaves it unacknowledged. Only the extra read and receive differ, and a test
#   can't cancel exactly between two read-backs.
# - Dropping enriched(by:)'s warning for an enricher that adds records: tests don't pin logs.
# - A store returning records at positions nobody asked for: ReadBack looks each batch's records
#   up by position, so the extra ones are never sent.
# - Delivery's execute(priority:) and run(priority:) forwarding no priority: the task's priority
#   is not observable to a destination.
# - saturatingAdd's Int.min branch: a delivery's reports never hold a negative count.
# - Finishing a destination when the delivery is cancelled (dropping `!Task.isCancelled` from the
#   guard before `destination.finish()`) or fails (the deferred `buffer.close()` made
#   `buffer.finish()`): a destination's task reaches that guard only from its idle wait, which
#   the cancellation (the group's, on a failure) ends at once, so it finishes the destination only
#   if the delivery's loop marks the sequence ended first. That race nearly always goes the other
#   way, and no test can make it go this one; FinishTests' cancellation and failure tests pin the
#   behaviour itself.

# TrackersTests and PersistenceTests reach BatchConsent, which takes a tracker's consent and a store.
TESTS = ["DestinationsTests", "TrackersTests", "PersistenceTests"]

C = "ConsoleDestination.swift"
D = "Deliver.swift"
BC = "BatchConsent.swift"
U = "DestinationBuffer.swift"
B = "Batch.swift"
M = "InMemoryDestination.swift"
V = "Delivery.swift"
R = "BufferDropReport.swift"
Z = "Int+SaturatingAdd.swift"

MUTANTS = [
    # A batch handed over after cancellation (TRAF-71).
    Mutant("batchaftercancelmarked", "Deliver.swift", "if Task.isCancelled { break }", "", mode="stmt"),

    Mutant("linewithoutname", C, '"\\(record.name) \\(record.event)"', '"\\(record.event)"'),
    Mutant("linewithoutspace", C, '"\\(record.name) \\(record.event)"', '"\\(record.name)\\(record.event)"'),
    # The default the overload without a limit passes; the first 100 is its doc comment's, and a
    # comment in the body names 100 again.
    Mutant("defaultbufferlimit", D, "100", "99", nth=1),
    Mutant("bufferlimitzeroallowed", D, "batchBufferLimit >= 1", "batchBufferLimit >= 0"),
    Mutant("bufferonemore", U, ".bufferingNewest(limit)", ".bufferingNewest(limit + 1)"),
    Mutant("firstdestinationonly", D, "for buffer in buffers { buffer.yield(outgoing) }", "buffers.first?.yield(outgoing)", mode="stmt"),
    Mutant("nodelivery", U, "await destination.receive(permitted)", "", mode="stmt"),
    Mutant("buffersneverfinish", D, "for buffer in buffers { buffer.finish() }", "", mode="stmt"),
    # A full buffer's drop: reported with its destination, records and timestamps (TRAF-66).
    Mutant("dropnotreported", U, "reporter.report(report)", "", mode="stmt"),
    # The delivery's buffer-drop reports (TRAF-115): each buffer reports to a queue no one reads,
    # the queue never ends once the delivery is gone, or its unread reports never merge.
    Mutant("reportsnotshared", U, "self.reporter = reporter", "self.reporter = BufferDropReporter()", mode="stmt"),
    Mutant("bufferdropsneverend", V, "reports.finish()", "", mode="stmt"),
    Mutant("bufferdropsunmerged", V, ".init(adding: BufferDropReport.add(_:to:))", ".unbounded"),
    # Delivery forwarding to its work.
    Mutant("runnotforwarded", V, "work.run(priority: priority)", "", mode="stmt"),
    Mutant("cancelnotforwarded", V, "work.cancel()", "", mode="stmt"),
    # Merging a destination's unread reports: into another destination's, never, or with a count
    # or a bound of the times lost, or the counts wrapping past Int.max.
    Mutant("mergesacrossdestinations", R, "$0.destinationIndex == report.destinationIndex", "true"),
    Mutant("mergeappends", R, "waiting[index] = waiting[index].merged(with: report)", "waiting.append(report)", mode="stmt"),
    Mutant("mergedcountkept", R, "recordCount.saturatingAdd(report.recordCount)", "recordCount"),
    Mutant("mergedstoredkept", R, "storedRecordCount.saturatingAdd(report.storedRecordCount)", "storedRecordCount"),
    Mutant("mergedcountwraps", R, "recordCount.saturatingAdd(report.recordCount)", "recordCount &+ report.recordCount"),
    Mutant("mergedstoredwraps", R, "storedRecordCount.saturatingAdd(report.storedRecordCount)", "storedRecordCount &+ report.storedRecordCount"),
    Mutant("mergedlowerkept", R, "min(timestamps.lowerBound, report.timestamps.lowerBound)", "timestamps.lowerBound"),
    Mutant("mergedupperkept", R, "max(timestamps.upperBound, report.timestamps.upperBound)", "timestamps.upperBound"),
    Mutant("saturatesbelowmax", Z, "return Int.max", "return Int.max - 1", mode="stmt"),
    Mutant("dropindexfixed", U, "self.index = index", "self.index = 0", mode="stmt"),
    # The first is the stored records' count; the second is the report's.
    Mutant("droprecordcountone", U, "dropped.batch.count", "1", nth=1),
    Mutant("dropearliestislatest", D, "earliest...latest", "latest...latest"),
    # The first leaves one copy of the original, in its unmutated branch.
    Mutant("droplatestisearliest", D, "earliest...latest", "earliest...earliest"),
    Mutant("dropstorednotcounted", U, "dropped.batch.count { $0.deliveryTag != nil }", "0"),
    # A dropped batch's stored records: never acknowledged unless read back and received.
    Mutant("dropcountsasreceived", U, "state.dropped.append(dropped)", "dropped.acknowledgement.received()", mode="stmt"),
    Mutant("readbacknotnarrowed", D, "state.stores[index].positions.removeAll { !keptInStore.contains($0) }", "", mode="stmt"),
    Mutant("emptyreadbacksent", U, "!read.records.isEmpty", "true"),
    Mutant("readbackcontextlost", U, "record.context = stored.context", "", mode="stmt"),
    Mutant("readbackotherstore", U, "$0.acknowledger === store.acknowledger ? ($0.position, record) : nil", "($0.position, record)"),
    Mutant("droppeduncapped", U, "state.dropped.count > droppedLimit", "false"),
    Mutant("droppedcaplater", U, "state.dropped.count > droppedLimit", "state.dropped.count > droppedLimit + 1"),
    Mutant("droppedcapone", U, "limit <= Int.max / 10 ? limit * 10 : Int.max", "limit"),
    # The doc comment spells the default strategy out first, so the code's copy is the second.
    Mutant("defaulttimeonotherclock", B, ".time(interval: .seconds(30), clock: clock)", ".time(interval: .seconds(30), clock: ContinuousClock())", nth=1),
    Mutant("defaultcount", B, ".count(20)", ".count(19)", nth=1),
    # After the doc comment's, defaulttimeonotherclock leaves two copies; the second is the original's.
    Mutant("defaultinterval", B, ".seconds(30)", ".seconds(31)", nth=2),
    # The destination modifiers.
    Mutant("acceptseverything", "Accepting.swift", "accepted.contains(record.consentCategory) ? record : nil", "record"),
    Mutant("acceptsothers", "Accepting.swift", "accepted.contains(record.consentCategory) ? record : nil", "accepted.contains(record.consentCategory) ? nil : record"),
    Mutant("emptytransformedsent", "TransformingDestination.swift", "guard !transformed.isEmpty else { return }", "", mode="stmt"),
    Mutant("untransformedsent", "TransformingDestination.swift", "await base.receive(transformed)", "await base.receive(batch)", mode="stmt"),
    Mutant("callsitekept", "DroppingCallSite.swift", "record.sourceLocation = nil", "", mode="stmt"),
    Mutant("notredacted", "RedactingSensitiveValues.swift", "record.revealsSensitiveValues = false", "", mode="stmt"),
    Mutant("notenriched", "Enriched.swift", "_ = enricher(&record)", "", mode="stmt"),
    Mutant("enrichedtwice", "Enriched.swift", "_ = enricher(&record)", "_ = enricher(&record); _ = enricher(&record)", mode="stmt"),
    # InMemoryDestination: what it keeps and announces.
    Mutant("notkept", M, "log.kept.withLock { $0.append(batch) }", "", mode="stmt"),
    Mutant("notannounced", M, "log.deliveries.enqueue(batch)", "", mode="stmt"),
    Mutant("recordsfirstbatch", M, "log.kept.withLock { Array($0.records) }", "log.kept.withLock { $0.batches.first ?? [] }"),
    Mutant("eventsfirstbatch", M, "log.kept.withLock { $0.records.compactMap { $0.event as? E } }", "log.kept.withLock { ($0.batches.first ?? []).compactMap { $0.event as? E } }"),
    # InMemoryDestination's capacity.
    Mutant("capacityzeroallowed", M, "capacity >= 1", "capacity >= 0"),
    Mutant("defaultcapacity", M, "1_000", "999"),
    Mutant("evictsonelate", M, "records.count > capacity", "records.count > capacity + 1"),
    Mutant("evictsonetoomany", M, "records.count - capacity", "records.count - capacity + 1"),
    Mutant("recordsnotevicted", M, "records.removeFirst(excess)", "", mode="stmt"),
    Mutant("partialbatchdroppedwhole", M, "batchSizes[0] -= excess", "_ = batchSizes.removeFirst()", mode="stmt"),
    Mutant("emptybatchkept", M, "guard !batch.isEmpty else { return }", "", mode="stmt"),
    Mutant("deliveriesbufferonemore", M, ".newest($0)", ".newest($0 + 1)"),
    Mutant("unboundedbounded", M, "Log(capacity: nil)", "Log(capacity: InMemoryDestination.defaultCapacity)"),
    Mutant("unboundeddeliveriesbounded", M, ".unbounded", ".newest(InMemoryDestination.defaultCapacity)"),
    # The deliveries left open once every copy of the destination is gone.
    Mutant("deliveriesneverend", M, "deliveries.finish()", "", mode="stmt"),
    # Destination.finish() (TRAF-184): called once per destination, after its last batch, only
    # when the sequence ends uncancelled, and passed on by every modifier.
    Mutant("finishnevercalled", U, "await destination.finish()", "", mode="stmt"),
    Mutant("finishedeachbatch", U, "delivery.acknowledgement?.received()", "delivery.acknowledgement?.received(); await destination.finish()", mode="stmt"),
    Mutant("finishedbeforewaitingbatches", U, "await destination.receive(permitted)", "if state.withLock({ $0.sequenceEnded }) { await destination.finish() }; await destination.receive(permitted)", mode="stmt"),
    Mutant("finishnotforwarded", "TransformingDestination.swift", "await base.finish()", "", mode="stmt"),
    # Records denied since their consent let them through (TRAF-194): handed over all the same,
    # read back all the same, reported once per destination, judged by another consent, or their
    # permit left on the records a destination keeps.
    Mutant("withdrawnhandedover", D, "!revoked.contains($0.offset)", "true"),
    Mutant("withdrawnreadback", U, "!revoked.contains(stored.offset)", "true"),
    Mutant("emptybatchhandedover", U, "!permitted.isEmpty", "true"),
    Mutant("withdrawnreportedtwice", BC, "reported.insert($0.offset).inserted", "reported.insert($0.offset).inserted || true"),
    Mutant("consentsmerged", BC, "$0.gate === permit.gate", "true"),
    Mutant("permitkept", D, "record.deliveryPermit = nil", "", mode="stmt"),
]
