-- Simple Autoload: a player's key press, sent to the server (BUILD_PLAN 5.3).
--
-- Every key press goes through SaActionEvent.send, in single player too: when this machine is the server the action
-- runs at once, otherwise it is sent. There is no separate single-player path.
-- Carries: the trailer, an action number, and up to six numbers (three before 0.9.0.0; a loading area has six). (Pattern: the base game's TensionBeltsEvent.)

SaActionEvent = SaActionEvent or {}
SaActionEvent.mt = SaActionEvent.mt or Class(SaActionEvent, Event)

-- (the game only takes a new event class while it starts, before a map is loaded; saReload skips this)
if g_currentMission == nil then
    InitEventClass(SaActionEvent, "SaActionEvent")
end

-- The action numbers (BUILD_PLAN 5.3). PICKUP since step 1; FILTER and ORIENTATION since step 5; UNLOAD and CANCEL
-- since step 7. UNLOAD's first number: 1 = U (show the outline, or the next place), 2 = I (unload), 3 = the place
-- whose number is the second number (SaUnload.PLACE_NAMES), 4 = I with no outline shown (0.9.3.0: unload at once at the
-- place last used). (saSetUnloadPose is for Courseplay and AutoDrive, which
-- run on the server: it calls SaUnload.setPose directly and needs no action here.)
SaActionEvent.UNLOAD_SHOW = 1
SaActionEvent.UNLOAD_GO = 2
SaActionEvent.UNLOAD_PLACE = 3
SaActionEvent.UNLOAD_QUICK = 4
SaActionEvent.PICKUP = 1
SaActionEvent.UNLOAD = 2
SaActionEvent.CANCEL = 3
SaActionEvent.FILTER = 4
SaActionEvent.ORIENTATION = 5
SaActionEvent.MOVE_FRAME = 6
SaActionEvent.ADJUST_SAVE = 7      -- the adjusted loading area: x, y, z, width, length, height (SaAdjust)
SaActionEvent.ADJUST_RESET = 8     -- back to the automatic size
SaActionEvent.SET_ENABLED = 10
SaActionEvent.SWITCH = 11          -- hand the trailer to the other autoload mod (SaOwner)
SaActionEvent.ACTION_BITS = 4      -- room for actions 0 to 15
SaActionEvent.MAX_NUMBERS = 6
SaActionEvent.COUNT_BITS = 3       -- room for 0 to 7 numbers

function SaActionEvent.emptyNew()
    return Event.new(SaActionEvent.mt)
end

function SaActionEvent.new(vehicle, action, numbers)
    local self = SaActionEvent.emptyNew()
    self.vehicle = vehicle
    self.action = action
    self.numbers = numbers
    return self
end

function SaActionEvent:writeStream(streamId, connection)
    NetworkUtil.writeNodeObject(streamId, self.vehicle)
    streamWriteUIntN(streamId, self.action, SaActionEvent.ACTION_BITS)
    local count = math.min(#self.numbers, SaActionEvent.MAX_NUMBERS)
    streamWriteUIntN(streamId, count, SaActionEvent.COUNT_BITS)
    for i = 1, count do
        streamWriteFloat32(streamId, self.numbers[i])
    end
end

function SaActionEvent:readStream(streamId, connection)
    self.vehicle = NetworkUtil.readNodeObject(streamId)
    self.action = streamReadUIntN(streamId, SaActionEvent.ACTION_BITS)
    local count = streamReadUIntN(streamId, SaActionEvent.COUNT_BITS)
    self.numbers = {}
    for i = 1, count do
        self.numbers[i] = streamReadFloat32(streamId)
    end
    self:run(connection)
end

function SaActionEvent:run(connection)
    -- (this event only goes from a player to the server; a copy coming from the server is ignored)
    if connection:getIsServer() then
        return
    end
    SaActionEvent.runOnServer(self.vehicle, self.action, self.numbers, connection)
end

-- Press a key: run it here when this machine is the server, otherwise send it there.
function SaActionEvent.send(vehicle, action, ...)
    local numbers = {}
    for _, value in ipairs({ ... }) do
        numbers[#numbers + 1] = value
    end
    if g_server ~= nil then
        SaActionEvent.runOnServer(vehicle, action, numbers, nil)
    elseif g_client ~= nil then
        g_client:getServerConnection():sendEvent(SaActionEvent.new(vehicle, action, numbers))
    else
        SaConfig.log("action %d not sent: no server and no client", action)
    end
end

-- On the server: check the action, then do it. connection is nil when the player is on this machine.
function SaActionEvent.runOnServer(vehicle, action, numbers, connection)
    local spec = SaSpec.get(vehicle)
    if spec == nil or vehicle.isDeleted or not vehicle:getIsSynchronized() then
        SaConfig.log("action %d refused: the trailer is gone, not ready, or has no Simple Autoload state", action)
        return
    end
    -- (D6: any player whose farm may use the trailer. getFarmId gives the local player's farm when connection is
    -- nil, and the sending player's farm otherwise.)
    local farmId = g_currentMission:getFarmId(connection)
    if not g_currentMission.accessHandler:canFarmAccess(farmId, vehicle) then
        SaNoticeEvent.send(connection, "sa_noticeNoAccess")
        return
    end
    -- (the switch key works on a trailer that UAL has too, so before the check below)
    if action == SaActionEvent.SWITCH then
        local noticeKey = "sa_noticeSwitchNotAllowed"
        if SaOwner.maySwitch(connection) then
            local _
            _, noticeKey = SaOwner.switch(vehicle, connection == nil and "this machine" or "a player")
        end
        SaNoticeEvent.send(connection, noticeKey)
        return
    end
    if not spec.available then
        SaNoticeEvent.send(connection, "sa_noticeNotAvailable")
        return
    end
    local how = connection == nil and "SaActionEvent, this machine" or "SaActionEvent, from a player"
    local ok, noticeKey, arg, argIsKey = true, nil, nil, false
    if action == SaActionEvent.PICKUP then
        ok, noticeKey = SaSpec.setPickup(vehicle, (numbers[1] or 0) > 0.5, how)
    elseif action == SaActionEvent.FILTER then
        -- (step 7: while an unload outline is shown, Ctrl+O picks what is unloaded, not what is picked up)
        if SaUnload.isShown(vehicle) then
            ok, noticeKey, arg, argIsKey = SaUnload.cycleChoice(vehicle, how)
        else
            ok, noticeKey = SaPickup.cycleFilter(vehicle, how)
        end
    elseif action == SaActionEvent.ORIENTATION then
        ok, noticeKey = SaPickup.setOrientation(vehicle, (numbers[1] or 0) > 0.5, how)
    elseif action == SaActionEvent.UNLOAD then
        local what = math.floor((numbers[1] or 1) + 0.5)
        if what == SaActionEvent.UNLOAD_GO then
            ok, noticeKey, arg, argIsKey = SaUnload.commit(vehicle, how)
        elseif what == SaActionEvent.UNLOAD_QUICK then
            ok, noticeKey, arg, argIsKey = SaUnload.quick(vehicle, how)
        elseif what == SaActionEvent.UNLOAD_PLACE then
            ok, noticeKey, arg, argIsKey = SaUnload.setPlace(vehicle, math.floor((numbers[2] or 1) + 0.5), how)
        else
            ok, noticeKey, arg, argIsKey = SaUnload.press(vehicle, how)
        end
    elseif action == SaActionEvent.CANCEL then
        ok, noticeKey = SaUnload.cancel(vehicle, how)
    elseif action == SaActionEvent.ADJUST_SAVE then
        ok, noticeKey = SaAdjust.save(vehicle, numbers, how)
    elseif action == SaActionEvent.ADJUST_RESET then
        ok, noticeKey = SaAdjust.reset(vehicle, how)
    else
        SaConfig.log("action %d is not handled yet (%s)", action, how)
        return
    end
    -- (a refusal always says why; from step 7 a done action may say something too: "can't unload there", "unloaded 6")
    if noticeKey ~= nil then
        SaNoticeEvent.send(connection, noticeKey, arg, argIsKey)
    end
end
