-- Simple Autoload: a message for the one player whose key press the server refused (BUILD_PLAN 5.3).
-- Carries a text key from language\l10n_en.xml; the player's own machine turns it into words. (Step 7: an optional
-- argument for a %s in the text - a name, a count, or itself a text key, argIsKey - and notices that are not refusals:
-- "Unloaded 6 - pickup is off".)

SaNoticeEvent = SaNoticeEvent or {}
SaNoticeEvent.mt = SaNoticeEvent.mt or Class(SaNoticeEvent, Event)

if g_currentMission == nil then
    InitEventClass(SaNoticeEvent, "SaNoticeEvent")
end

function SaNoticeEvent.emptyNew()
    return Event.new(SaNoticeEvent.mt)
end

function SaNoticeEvent.new(textKey, arg, argIsKey)
    local self = SaNoticeEvent.emptyNew()
    self.textKey = textKey
    self.arg = arg
    self.argIsKey = argIsKey == true
    return self
end

function SaNoticeEvent:writeStream(streamId, connection)
    streamWriteString(streamId, self.textKey)
    if streamWriteBool(streamId, self.arg ~= nil) then
        streamWriteString(streamId, tostring(self.arg))
        streamWriteBool(streamId, self.argIsKey)
    end
end

function SaNoticeEvent:readStream(streamId, connection)
    self.textKey = streamReadString(streamId)
    if streamReadBool(streamId) then
        self.arg = streamReadString(streamId)
        self.argIsKey = streamReadBool(streamId)
    end
    self:run(connection)
end

function SaNoticeEvent:run(connection)
    SaNoticeEvent.show(self.textKey, self.arg, self.argIsKey)
end

-- The words for a notice (also for the log and saStatus).
function SaNoticeEvent.words(textKey, arg, argIsKey)
    local text = SaSpec.text(textKey)
    if arg ~= nil then
        local value = argIsKey and SaSpec.text(arg) or tostring(arg)
        local ok, formatted = pcall(string.format, text, value)
        text = ok and formatted or (text .. " " .. value)
    end
    return text
end

function SaNoticeEvent.show(textKey, arg, argIsKey)
    local text = SaNoticeEvent.words(textKey, arg, argIsKey)
    SaConfig.log("notice: %s (\"%s\")", textKey, text)
    if g_currentMission ~= nil and g_currentMission.showBlinkingWarning ~= nil then
        g_currentMission:showBlinkingWarning(text, 2500)
    end
end

-- To the player on connection, or shown here when that player is on this machine (connection nil).
function SaNoticeEvent.send(connection, textKey, arg, argIsKey)
    if connection == nil then
        SaNoticeEvent.show(textKey, arg, argIsKey)
    else
        connection:sendEvent(SaNoticeEvent.new(textKey, arg, argIsKey))
    end
end

-- Server: something happened on its own (the trailer is full): to the player driving the train. The game keeps that
-- player's connection on the vehicle entered, and a trailer asks what it is hitched to (Attachable:getOwnerConnection).
-- [read 2026-12-24] Nobody driving: shown here when this machine has a player, only logged on a dedicated server.
function SaNoticeEvent.sendToDriver(vehicle, textKey, arg, argIsKey)
    local connection = vehicle.getOwnerConnection ~= nil and vehicle:getOwnerConnection() or nil
    if connection ~= nil and connection:getIsLocal() then
        connection = nil
    end
    SaNoticeEvent.send(connection, textKey, arg, argIsKey)
end
