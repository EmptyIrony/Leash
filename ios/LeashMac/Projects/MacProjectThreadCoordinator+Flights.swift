import AppKit
import QuartzCore
import SwiftUI

extension MacProjectThreadCoordinator {
    // MARK: Live triggers

    func handleLiveBoardTasks(projectId: String, taskIds: [String], project: Project) {
        currentProject = project
        guard projectId == context.projectId, context.canPlay else { return }

        let idSet = Set(taskIds)
        let orderedTasks: [ProjectTask] = (
            project.tasks(.waitingOnYou)
            + project.tasks(.working)
            + project.tasks(.readyForReview)
        ).filter { idSet.contains($0.id) && stagedTasks[$0.id] == nil }

        guard !orderedTasks.isEmpty else { return }

        if context.reduceMotion {
            runReduceMotionOutgoing(orderedTasks)
            return
        }

        for task in orderedTasks {
            stagedTasks[task.id] = TaskEntrance(gapOpen: false, landed: false, reduceMotion: false, agent: task.agent)
        }
        let items: [(id: String, agent: String)] = orderedTasks.map { (id: $0.id, agent: $0.agent) }
        if let existing = pendingOutgoing {
            let merged = existing.items + items.filter { item in !existing.items.contains { $0.id == item.id } }
            pendingOutgoing = PendingOutgoing(items: merged, portrait: context.isPortrait, createdAt: existing.createdAt)
        } else {
            pendingOutgoing = PendingOutgoing(items: items, portrait: context.isPortrait, createdAt: testClock?() ?? CACurrentMediaTime())
        }

        let batchIds = items.map(\.id)
        schedule(after: anchorWaitSeconds) { [weak self] in
            self?.tryLaunchPendingOutgoing(force: true)
        }
        schedule(after: hardTimeoutSeconds) { [weak self] in
            self?.enforceOutgoingTimeout(taskIds: batchIds)
        }
        tryLaunchPendingOutgoing(force: false)
    }

    func handleLiveReturn(sessionId: String, messageId: UUID, events: [ProjectEvent]) {
        guard let expectedSid = context.coordinatorSessionId,
              sessionId == expectedSid,
              context.canPlay,
              stagedCards[messageId] == nil else { return }

        var seen = Set<String>()
        var visibleItems: [(taskId: String, event: ProjectEvent, task: ProjectTask?, origin: CGPoint)] = []
        for event in events where seen.insert(event.taskId).inserted {
            guard let geo = rowGeometries[event.taskId] else { continue }
            let iconCenter = CGPoint(x: geo.slotFrame.minX + geo.iconOffset.x, y: geo.slotFrame.minY + geo.iconOffset.y)
            guard isPointVisibleInPane(iconCenter) else { continue }
            let origin = MacProjectThreadSpec.iconEdge(fromCenter: iconCenter, portrait: context.isPortrait)
            let task = currentProject?.tasks.first { $0.id == event.taskId }
            visibleItems.append((event.taskId, event, task, origin))
        }
        guard !visibleItems.isEmpty else { return }

        if context.reduceMotion {
            runReduceMotionReturn(messageId: messageId, items: visibleItems)
            return
        }

        stagedCards[messageId] = CardEntrance(landed: false, portrait: context.isPortrait, reduceMotion: false)
        pendingReturn = PendingReturn(messageId: messageId, items: visibleItems, portrait: context.isPortrait, createdAt: testClock?() ?? CACurrentMediaTime())

        schedule(after: anchorWaitSeconds) { [weak self] in
            self?.tryLaunchPendingReturn(force: true)
        }
        schedule(after: hardTimeoutSeconds) { [weak self] in
            self?.enforceReturnTimeout(messageId: messageId)
        }
        tryLaunchPendingReturn(force: false)
    }

    // MARK: Launch helpers

    func tryLaunchPendingOutgoing(force: Bool = false) {
        guard let batch = pendingOutgoing else { return }
        guard context.canPlay else {
            revealTasksImmediately(batch.items.map(\.id))
            pendingOutgoing = nil
            return
        }
        let allReady = batch.items.allSatisfy {
            guard let geo = rowGeometries[$0.id] else { return false }
            return geo.naturalHeight > 1
        }
        guard allReady || force else { return }
        pendingOutgoing = nil

        guard let origin = resolveOutgoingOrigin(portrait: batch.portrait) else {
            revealTasksImmediately(batch.items.map(\.id))
            return
        }

        var measured: [(order: Int, id: String, agent: String, geo: RowGeometry)] = []
        var missingIds: [String] = []
        for (idx, item) in batch.items.enumerated() {
            if let geo = rowGeometries[item.id] {
                measured.append((idx, item.id, item.agent, geo))
            } else {
                missingIds.append(item.id)
            }
        }
        revealTasksImmediately(missingIds)

        let sorted = measured.sorted { a, b in
            if abs(a.geo.slotFrame.minY - b.geo.slotFrame.minY) > 1 {
                return a.geo.slotFrame.minY < b.geo.slotFrame.minY
            }
            return a.order < b.order
        }
        var stackedHeight: CGFloat = 0
        var launchable: [(id: String, agent: String, target: CGPoint)] = []
        var offscreenIds: [String] = []
        for entry in sorted {
            let finalMinY = entry.geo.slotFrame.minY + stackedHeight
            if stagedTasks[entry.id]?.gapOpen == false {
                stackedHeight += entry.geo.naturalHeight
            }
            let iconCenter = CGPoint(x: entry.geo.slotFrame.minX + entry.geo.iconOffset.x, y: finalMinY + entry.geo.iconOffset.y)
            if isPointVisibleInPane(iconCenter) {
                let target = MacProjectThreadSpec.iconEdge(fromCenter: iconCenter, portrait: batch.portrait)
                launchable.append((entry.id, entry.agent, target))
            } else {
                offscreenIds.append(entry.id)
            }
        }
        revealTasksImmediately(offscreenIds)
        guard !launchable.isEmpty else { return }

        let count = launchable.count
        let elapsed = max(0, (testClock?() ?? CACurrentMediaTime()) - batch.createdAt)
        let remainingBudget = max(0.05, hardTimeoutSeconds - elapsed - 0.04)
        var flights: [MacProjectThreadFlight] = []
        flights.reserveCapacity(count)
        for (i, item) in launchable.enumerated() {
            flights.append(MacProjectThreadFlight.outgoing(from: origin, to: item.target, portrait: batch.portrait, index: i, count: count))
        }
        let maxLand = flights.map(\.landingTime).max() ?? MacProjectThreadSpec.Outgoing.baseDuration
        let stagger: Double = count > 1
            ? min(MacProjectThreadSpec.Outgoing.stagger, max(0.03, (remainingBudget - maxLand) / Double(count - 1)))
            : 0

        let firstHit = min(remainingBudget, flights[0].landingTime)
        let gapDelay = max(0, firstHit - MacProjectThreadSpec.Entrance.gapEarly)
        let launchIds = launchable.map(\.id)
        schedule(after: gapDelay) { [weak self] in
            guard let self else { return }
            withAnimation(.smooth(duration: MacProjectThreadSpec.Entrance.gapRoomDuration)) {
                for id in launchIds where self.stagedTasks[id] != nil {
                    self.stagedTasks[id]?.gapOpen = true
                }
            }
        }

        for (i, item) in launchable.enumerated() {
            let flight = flights[i]
            let delay = Double(i) * stagger
            let color = MacProjectThreadSpec.outgoingColor(agent: item.agent)
            _ = hostView?.launch(flight: flight, color: color, delay: delay)
            onFlightLaunched?(flight, color, delay)

            let hit = min(remainingBudget, delay + flight.landingTime)
            schedule(after: hit) { [weak self] in
                guard let self, var entry = self.stagedTasks[item.id] else { return }
                entry.gapOpen = true
                entry.landed = true
                self.stagedTasks[item.id] = entry
            }
            schedule(after: hit + 0.65) { [weak self] in
                self?.stagedTasks.removeValue(forKey: item.id)
            }
        }
    }

    func tryLaunchPendingReturn(force: Bool = false) {
        guard let pending = pendingReturn else { return }
        guard context.canPlay else {
            stagedCards.removeValue(forKey: pending.messageId)
            pendingReturn = nil
            return
        }
        let target: CGPoint? = hostView.flatMap { host in
            transcriptProbe.cardLandingPoint(for: pending.messageId, in: host, portrait: pending.portrait, sideMargin: context.sideMargin)
        }
        guard let target else {
            if force {
                stagedCards.removeValue(forKey: pending.messageId)
                pendingReturn = nil
            }
            return
        }
        pendingReturn = nil

        let count = pending.items.count
        let elapsed = max(0, (testClock?() ?? CACurrentMediaTime()) - pending.createdAt)
        let remainingBudget = max(0.05, hardTimeoutSeconds - elapsed - 0.04)
        var flights: [MacProjectThreadFlight] = []
        flights.reserveCapacity(count)
        for (i, item) in pending.items.enumerated() {
            flights.append(MacProjectThreadFlight.returning(from: item.origin, to: target, portrait: pending.portrait, index: i, count: count))
        }
        let maxLand = flights.map(\.landingTime).max() ?? MacProjectThreadSpec.Returning.baseDuration
        let stagger: Double = count > 1
            ? min(MacProjectThreadSpec.Returning.stagger, max(0.03, (remainingBudget - maxLand) / Double(count - 1)))
            : 0

        for (i, item) in pending.items.enumerated() {
            let flight = flights[i]
            let delay = Double(i) * stagger
            let color = MacProjectThreadSpec.returnColor(event: item.event, task: item.task)
            _ = hostView?.launch(flight: flight, color: color, delay: delay)
            onFlightLaunched?(flight, color, delay)

            let tugAt = delay + flight.landingTime * MacProjectThreadSpec.Returning.hold
            let tugId = UUID()
            let agent = item.task?.agent ?? "claude"
            schedule(after: tugAt) { [weak self] in
                self?.departingTasks[item.taskId] = TaskDeparture(id: tugId, agent: agent, reduceMotion: false)
            }
            schedule(after: tugAt + MacProjectThreadSpec.Returning.tugDuration + 0.06) { [weak self] in
                if self?.departingTasks[item.taskId]?.id == tugId {
                    self?.departingTasks.removeValue(forKey: item.taskId)
                }
            }
        }

        let openAt = min(remainingBudget, flights[0].landingTime)
        schedule(after: openAt) { [weak self] in
            guard let self, var entry = self.stagedCards[pending.messageId] else { return }
            entry.landed = true
            self.stagedCards[pending.messageId] = entry
        }
        schedule(after: openAt + 0.65) { [weak self] in
            self?.stagedCards.removeValue(forKey: pending.messageId)
        }
    }

    func resolveOutgoingOrigin(portrait: Bool) -> CGPoint? {
        if let sid = context.coordinatorSessionId,
           let rect = capsuleFrames[sid],
           rect.width > 1, rect.height > 1 {
            let pt = MacProjectThreadSpec.capsuleOrigin(from: rect, portrait: portrait)
            if context.stageSize == .zero || CGRect(origin: .zero, size: context.stageSize).insetBy(dx: -8, dy: -8).contains(pt) {
                return pt
            }
        }
        if let host = hostView {
            return transcriptProbe.thinkingOrigin(in: host, portrait: portrait, sideMargin: context.sideMargin, liveRowIDs: context.liveRowIDs)
        }
        return nil
    }

    func isPointVisibleInPane(_ point: CGPoint) -> Bool {
        guard paneViewport.width > 1, paneViewport.height > 1 else { return true }
        return paneViewport.insetBy(dx: -8, dy: -8).contains(point)
    }

    // MARK: Reduce Motion (no flight, ~0.22 s fades at both ends)

    private func runReduceMotionOutgoing(_ tasks: [ProjectTask]) {
        guard let first = tasks.first else { return }
        let pulse = CapsuleTintPulse(id: UUID(), agent: first.agent)
        capsuleTint = pulse
        for t in tasks {
            stagedTasks[t.id] = TaskEntrance(gapOpen: true, landed: false, reduceMotion: true, agent: t.agent)
        }
        let ids = tasks.map(\.id)
        schedule(after: 0.02) { [weak self] in
            guard let self else { return }
            for id in ids where self.stagedTasks[id] != nil {
                self.stagedTasks[id]?.landed = true
            }
        }
        schedule(after: 0.65) { [weak self] in
            guard let self else { return }
            if self.capsuleTint?.id == pulse.id { self.capsuleTint = nil }
            for id in ids { self.stagedTasks.removeValue(forKey: id) }
        }
    }

    private func runReduceMotionReturn(messageId: UUID, items: [(taskId: String, event: ProjectEvent, task: ProjectTask?, origin: CGPoint)]) {
        let pulseId = UUID()
        for item in items {
            departingTasks[item.taskId] = TaskDeparture(id: pulseId, agent: item.task?.agent ?? "claude", reduceMotion: true)
        }
        stagedCards[messageId] = CardEntrance(landed: false, portrait: context.isPortrait, reduceMotion: true)
        schedule(after: 0.02) { [weak self] in
            self?.stagedCards[messageId]?.landed = true
        }
        schedule(after: 0.65) { [weak self] in
            guard let self else { return }
            self.stagedCards.removeValue(forKey: messageId)
            for item in items where self.departingTasks[item.taskId]?.id == pulseId {
                self.departingTasks.removeValue(forKey: item.taskId)
            }
        }
    }

    private func revealTasksImmediately(_ ids: [String]) {
        for id in ids {
            stagedTasks.removeValue(forKey: id)
        }
    }

    private func enforceOutgoingTimeout(taskIds: [String]) {
        for id in taskIds where stagedTasks[id]?.landed == false {
            stagedTasks.removeValue(forKey: id)
        }
    }

    private func enforceReturnTimeout(messageId: UUID) {
        if stagedCards[messageId]?.landed == false {
            stagedCards.removeValue(forKey: messageId)
        }
    }

    func schedule(after seconds: Double, _ action: @escaping @MainActor () -> Void) {
        let clamped = max(0, seconds)
        if let testScheduler {
            testScheduler(clamped, action)
            return
        }
        let task = Task { @MainActor [weak self] in
            if clamped > 0 {
                try? await Task.sleep(for: .seconds(clamped))
            }
            guard !Task.isCancelled, self != nil else { return }
            action()
        }
        scheduledTasks.append(task)
    }
}
