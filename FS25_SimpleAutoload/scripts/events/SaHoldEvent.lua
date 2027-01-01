-- Simple Autoload: "this object is now held here" / "let go", sent by the server to every player (BUILD_PLAN 5.3).
--
-- Carries the trailer and one held entry (SaHold.writeEntry: the object, hold or let go, its type and way of being
-- held, the level's place on the trailer, the object's place and turn on the level). A player's machine hands the
-- entry to SaHold.applyOnClient, the only place it links or unlinks a held object.
-- (Pattern: the base game's TensionBeltsEvent. Only the server sends it; in single player there is nobody to send to.)

SaHoldEvent = SaHoldEvent or {}
SaHoldEvent.mt = SaHoldEvent.mt or Class(SaHoldEvent, Event)

-- (the game only takes a new event class while it starts, before a map is loaded; saReload skips this)
if g_currentMission == nil then
    InitEventClass(SaHoldEvent, "SaHoldEvent")
end

function SaHoldEvent.emptyNew()
    return Event.new(SaHoldEvent.mt)
end

function SaHoldEvent.new(vehicle, entry)
    local self = SaHoldEvent.emptyNew()
    self.vehicle = vehicle
    self.entry = entry
    return self
end

function SaHoldEvent:writeStream(streamId, connection)
    NetworkUtil.writeNodeObject(streamId, self.vehicle)
    SaHold.writeEntry(streamId, self.entry)
end

function SaHoldEvent:readStream(streamId, connection)
    self.vehicle = NetworkUtil.readNodeObject(streamId)
    self.entry = SaHold.readEntry(streamId)
    self:run(connection)
end

function SaHoldEvent:run(connection)
    -- (this event only goes from the server to players; one coming from a player is ignored)
    if not connection:getIsServer() then
        return
    end
    -- (a trailer this machine does not have yet: its join stream will carry the held list instead)
    if self.vehicle ~= nil and SaSpec.get(self.vehicle) ~= nil then
        SaHold.applyOnClient(self.vehicle, self.entry)
    end
end

-- Server: tell every player. Nothing is sent in single player (no players are connected).
function SaHoldEvent.sendToClients(vehicle, entry)
    if g_server ~= nil then
        g_server:broadcastEvent(SaHoldEvent.new(vehicle, entry), nil, nil, vehicle)
    end
end
