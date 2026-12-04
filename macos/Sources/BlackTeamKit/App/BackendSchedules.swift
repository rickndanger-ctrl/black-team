import Foundation

public struct SchedulesSnapshot: Equatable, Sendable {
    public var schedules: [Schedule]
    public var scheduleStates: [String: String]
    public var inbox: [InboxItem]
    public var schedulerRunning: Bool
    public var serviceRunning: Bool
}

extension Backend {
    private var separateServiceRunning: Bool {
        if let service = locked({ self.service }), service.mode == .background { return true }
        guard let data = FileManager.default.contents(atPath: ServiceConnection.file(in: dataFolder)),
              let connection = try? JSONDecoder().decode(ServiceConnection.self, from: data),
              connection.dataFolder == dataFolder, connection.pid != getpid() else { return false }
        return EngineLock.processExists(connection.pid)
    }

    public func schedulesSnapshot() -> SchedulesSnapshot {
        let hooks = ServiceHooks.local(self)
        let schedules = hooks.schedules.list()
        var states: [String: String] = [:]
        for schedule in schedules {
            if let state = hooks.scheduler?.state(of: schedule.id) { states[schedule.id] = state }
            else if schedule.lastRun?.isOpen == true { states[schedule.id] = schedule.lastRun?.state }
        }
        return SchedulesSnapshot(schedules: schedules, scheduleStates: states, inbox: hooks.inbox.all(),
                                 schedulerRunning: hooks.scheduler != nil, serviceRunning: separateServiceRunning)
    }

    @discardableResult
    public func saveSchedule(id: String? = nil, name: String, message: String, kind: String, when: ScheduleWhen,
                             permission: UnattendedPermission, model: String? = nil, project: String? = nil, enabled: Bool = true) throws -> Schedule {
        let hooks = ServiceHooks.local(self)
        if let id, hooks.schedules.get(id) == nil { throw BlackTeamError("That schedule no longer exists.") }
        if let project, projectFolder(project) == nil { throw BlackTeamError("That project no longer exists.") }
        if let model, savedModels.find(model) == nil { throw BlackTeamError("That model is not in your list.") }
        return try hooks.schedules.save(Schedule(id: id ?? UUID().uuidString.lowercased(), name: name, project: project, kind: kind, message: message, model: model, when: when, permission: permission, enabled: enabled))
    }
    public func deleteSchedule(id: String) throws { try ServiceHooks.local(self).schedules.remove(id) }
    @discardableResult public func setScheduleEnabled(id: String, enabled: Bool) throws -> Schedule { try ServiceHooks.local(self).schedules.setEnabled(id, enabled) }
    public func runScheduleNow(id: String) throws { try ServiceHooks.local(self).runSchedule(id) }
    public func answerInbox(id: String, approve: Bool) throws { try ServiceHooks.local(self).answer(id, approve: approve) }
    public func dismissInboxNote(id: String) throws {
        let inbox = ServiceHooks.local(self).inbox
        guard let item = inbox.get(id), item.kind == "note", item.isWaiting else { throw BlackTeamError("That note is not waiting any more.") }
        guard try inbox.settle(id, as: "answered") else { throw BlackTeamError("That note is not waiting any more.") }
    }
    public func startInAppScheduler() {
        guard !separateServiceRunning, engineLock.otherHolder() == nil else { return }
        ServiceHooks.local(self).startLocalScheduler()
    }
    public func stopInAppScheduler() { ServiceHooks.local(self).stopLocalScheduler() }
}
