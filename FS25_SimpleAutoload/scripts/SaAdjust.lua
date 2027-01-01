-- Simple Autoload: adjusting a trailer's loading area from the cab (Ctrl+B, BUILD_PLAN step 9).
--
-- A new, simpler editor, not our first version's: it never touches the camera or the mouse, and it uses only keys of its
-- own while it is open. The player picks a part of the area and makes it bigger or smaller; the numbers are shown
-- large at the bottom of the screen, next to what the mod measured on the trailer, so nothing has to be judged by eye.
--
--   Ctrl+B            open; again: save
--   U / Insert        next / previous part
--   Ctrl and + / -    the part bigger / smaller (hold to keep going)
--   Ctrl+O twice      back to the automatic size
--   X                 cancel (on a trailer that folds with X, its fold key does it, as for an unload)
--
-- Who does what: the area being changed is a draft on the player's own machine (SaAdjust.current); the server hears of
-- it only when it is saved, all six numbers at once, and checks them. So leaving the cab, quitting or losing the
-- connection half way changes nothing.
--
-- An area belongs to a kind of trailer (SaArea.kindKey), so saving changes every trailer of that kind. One that has a
-- load keeps the area the load stands on, and takes the new one when it is empty (spec.areaStale). A load is never
-- moved or let go because an area changed.

SaAdjust = SaAdjust or {}

SaAdjust.PART_WIDTH = 1
SaAdjust.PART_FRONT = 2
SaAdjust.PART_REAR = 3
SaAdjust.PART_LEFT = 4
SaAdjust.PART_RIGHT = 5
SaAdjust.PART_HEIGHT = 6
SaAdjust.PART_FLOOR = 7
SaAdjust.PART_COUNT = 7
-- (for the log)
SaAdjust.PART_NAMES = { "width", "front end", "back end", "left side", "right side", "load height", "floor height" }
-- The text for each part's line on the screen, and which number of the area it shows.
SaAdjust.PART_TEXTS = { "sa_adjustWidth", "sa_adjustFront", "sa_adjustRear", "sa_adjustLeft", "sa_adjustRight",
    "sa_adjustHeight", "sa_adjustFloor" }
SaAdjust.PART_FIELDS = { "width", "length", "length", "width", "width", "height", "y" }

-- Holding a key: the first step at once, the next after REPEAT_WAIT_MS, then one every REPEAT_MS.
SaAdjust.REPEAT_WAIT_MS = 400
SaAdjust.REPEAT_MS = 60
-- How long Ctrl+O waits for its second press (ms).
SaAdjust.RESET_WAIT_MS = 4000

SaAdjust.FIELDS = { "x", "y", "z", "width", "length", "height" }

-- SaAdjust.current: the area being adjusted on this machine, or nil: { vehicle, area (the draft), start, limits,
-- measured, part, ... }. (Never set here, so a saReload keeps it.)

function SaAdjust.isOn(vehicle)
    return SaAdjust.current ~= nil and SaAdjust.current.vehicle == vehicle
end

-- ---------------------------------------------------------------------------------------------------------
-- The numbers (no game calls in this part)

-- How far one press moves a part, in metres. heldMs: how long the key has been held (0 on the first press).
function SaAdjust.step(heldMs)
    if heldMs > 1500 then
        return 0.10
    end
    return 0.05
end

-- The smallest and largest value for each number, from the trailer's own size. An area that is already outside them
-- (from UAL's file, say) stays allowed as it is.
function SaAdjust.limits(vehicle, area)
    local size = vehicle.size or {}
    local width = math.max(size.width or 3, 3) + 2
    local length = math.max(size.length or 6, 6) + 4
    local limits = { width = { SaConfig.MIN_AREA_SIZE, width }, length = { SaConfig.MIN_AREA_SIZE, length },
        height = { 0.2, 8 }, y = { -1, 6 }, x = { -width, width }, z = { -length, length } }
    if area then
        for field, limit in pairs(limits) do
            limit[1], limit[2] = math.min(limit[1], area[field]), math.max(limit[2], area[field])
        end
    end
    return limits
end

-- Make a part of the area bigger by amount (metres; negative: smaller), inside the limits. An end or a side moves on
-- its own: the size changes by the whole amount and the middle by half of it, so the other end stays where it is.
-- (+z is the front of the trailer, +x its left.) Returns true when something changed.
function SaAdjust.change(area, part, amount, limits)
    local field = SaAdjust.PART_FIELDS[part]
    local limit = limits[field]
    amount = math.max(limit[1], math.min(limit[2], area[field] + amount)) - area[field]
    if math.abs(amount) < 0.0001 then
        return false
    end
    area[field] = area[field] + amount
    if part == SaAdjust.PART_FRONT then
        area.z = area.z + amount * 0.5
    elseif part == SaAdjust.PART_REAR then
        area.z = area.z - amount * 0.5
    elseif part == SaAdjust.PART_LEFT then
        area.x = area.x + amount * 0.5
    elseif part == SaAdjust.PART_RIGHT then
        area.x = area.x - amount * 0.5
    end
    return true
end

-- How far a part is past (+) or short of (-) the same part of another area, or nil when there is nothing to compare.
function SaAdjust.difference(area, other, part)
    if not other then
        return nil
    end
    if part == SaAdjust.PART_FRONT then
        return (area.z + area.length * 0.5) - (other.z + other.length * 0.5)
    elseif part == SaAdjust.PART_REAR then
        return (other.z - other.length * 0.5) - (area.z - area.length * 0.5)
    elseif part == SaAdjust.PART_LEFT then
        return (area.x + area.width * 0.5) - (other.x + other.width * 0.5)
    elseif part == SaAdjust.PART_RIGHT then
        return (other.x - other.width * 0.5) - (area.x - area.width * 0.5)
    end
    local field = SaAdjust.PART_FIELDS[part]
    return area[field] - other[field]
end

-- The two lines on the screen: the part with its size, and how it compares with the trailer as measured (or, for the
-- load height and on a trailer that could not be measured, with what it was).
function SaAdjust.lines(current)
    local part, area = current.part, current.area
    local first = string.format(SaSpec.text(SaAdjust.PART_TEXTS[part]), area[SaAdjust.PART_FIELDS[part]])
    local measured = part ~= SaAdjust.PART_HEIGHT and current.measured or false
    local difference = SaAdjust.difference(area, measured or current.start, part)
    local key
    if math.abs(difference) < 0.005 then
        key = measured and "sa_adjustSame" or "sa_adjustUnchanged"
    elseif not measured then
        key = difference > 0 and "sa_adjustMore" or "sa_adjustLess"
    elseif part == SaAdjust.PART_FLOOR then
        key = difference > 0 and "sa_adjustAbove" or "sa_adjustBelow"
    elseif part == SaAdjust.PART_WIDTH then
        key = difference > 0 and "sa_adjustWider" or "sa_adjustNarrower"
    else
        key = difference > 0 and "sa_adjustPast" or "sa_adjustShort"
    end
    return first, string.format(SaSpec.text(key), math.abs(difference))
end

-- ---------------------------------------------------------------------------------------------------------
-- On the player's machine: open, change, save, cancel

-- Why the area can not be changed now, or nil. The same question on both sides: the player's machine asks it when the
-- editor opens, the server when it is saved (it knows more, such as a load still waiting from the savegame).
function SaAdjust.busy(vehicle)
    if SaOwner.hasOwnLoad(vehicle) then
        return "holds a load"
    elseif SaUnload.isShown(vehicle) then
        return "unload outline shown"
    elseif SaBelts ~= nil and SaBelts.anyFastened(vehicle) then
        return "belts on"
    end
    return nil
end

-- Ctrl+B is also the base game's "turn on all implements", which every vehicle in the train with an on/off switch of
-- its own has (TurnOnVehicle:onRegisterActionEvents). Two vehicles on one key can cost both of them the key
-- (Vehicle:addActionEvent), so the editor's key is not made at all while there is one: the game's key comes first.
-- Returns that vehicle, or nil. [read 2026-12-24]
function SaAdjust.keyClash(vehicle)
    local root = vehicle:getRootVehicle()
    for _, member in pairs(root.getChildVehicles ~= nil and root:getChildVehicles() or { root }) do
        if member.getCanToggleTurnedOn ~= nil and member:getCanToggleTurnedOn() then
            return member
        end
    end
    return nil
end

-- The keys, and the fold key's text, change when the editor opens or closes.
local function refreshKeys(vehicle)
    if vehicle.isDeleted then
        return
    end
    vehicle:requestActionEventUpdate()
    if SaUnload.foldsWithX(vehicle) and Foldable ~= nil and Foldable.updateActionEventFold ~= nil then
        Foldable.updateActionEventFold(vehicle)
    end
end

function SaAdjust.begin(vehicle)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not spec.available or not spec.area then
        SaNoticeEvent.show("sa_noticeNotAvailable")
        return false
    end
    local why = SaAdjust.busy(vehicle)
    if why ~= nil then
        SaConfig.log("%s: adjusting refused: %s", tostring(vehicle:getName()), why)
        SaNoticeEvent.show("sa_noticeAdjustEmpty")
        return false
    end
    if SaAdjust.current ~= nil then
        SaAdjust.close()
    end
    -- (measured once, here: the draft is compared with it. nil on a trailer without belts)
    local measured, problem = nil, nil
    SaSpec.guard(vehicle, "measuring the deck", function()
        measured, problem = SaArea.detect(vehicle)
    end)
    SaAdjust.current = { vehicle = vehicle, area = SaArea.copy(spec.area), start = SaArea.copy(spec.area),
        limits = SaAdjust.limits(vehicle, spec.area), measured = measured or false, part = SaAdjust.PART_WIDTH,
        frame = 0, pressedFrame = -10, heldMs = 0, waitMs = 0, moved = false, resetMs = 0 }
    spec.adjust = true
    SaConfig.log("%s: adjusting: area %s", tostring(vehicle:getName()), SaArea.describe(spec.area))
    SaConfig.log("%s: adjusting: measured %s", tostring(vehicle:getName()),
        measured ~= nil and SaArea.describe(measured) or "nothing (" .. tostring(problem) .. ")")
    -- (the pickup would load onto the deck being changed)
    if spec.pickup then
        SaActionEvent.send(vehicle, SaActionEvent.PICKUP, 0)
    end
    refreshKeys(vehicle)
    return true
end

-- Close the editor. The trailer's area is only ever changed by the server (SaAdjust.save), so there is nothing to undo.
function SaAdjust.close()
    local current = SaAdjust.current
    SaAdjust.current = nil
    if current == nil then
        return
    end
    local spec = SaSpec.get(current.vehicle)
    if spec ~= nil then
        spec.adjust = false
    end
    refreshKeys(current.vehicle)
end

function SaAdjust.cancel(why)
    local current = SaAdjust.current
    if current == nil then
        return
    end
    SaConfig.log("adjusting cancelled (%s): the area stays %s", why, SaArea.describe(current.start))
    SaAdjust.close()
    SaNoticeEvent.show("sa_noticeAdjustCancelled")
end

function SaAdjust.pressSave()
    local current = SaAdjust.current
    if SaArea.same(current.area, current.start) then
        SaAdjust.cancel("nothing changed")
        return
    end
    local area = current.area
    SaConfig.log("adjusting: save asked for: %s", SaArea.describe(area))
    SaAdjust.close()
    SaActionEvent.send(current.vehicle, SaActionEvent.ADJUST_SAVE, area.x, area.y, area.z, area.width, area.length,
        area.height)
end

-- The first press only asks: it throws away what a player may have set up.
function SaAdjust.pressReset()
    local current = SaAdjust.current
    if current.resetMs <= 0 then
        current.resetMs = SaAdjust.RESET_WAIT_MS
        SaNoticeEvent.show("sa_noticeAdjustResetAsk")
        return
    end
    SaAdjust.close()
    SaActionEvent.send(current.vehicle, SaActionEvent.ADJUST_RESET)
end

function SaAdjust.pressPart(direction)
    local current = SaAdjust.current
    current.part = (current.part - 1 + direction) % SaAdjust.PART_COUNT + 1
    local first, second = SaAdjust.lines(current)
    SaConfig.log("adjusting: part %s: %s, %s", SaAdjust.PART_NAMES[current.part], first, second)
end

-- The game calls this every frame while the key is down. A frame without a call means it was let go in between, so
-- there is no "key up" to miss and nothing can keep moving on its own.
function SaAdjust.pressChange(direction)
    local current = SaAdjust.current
    local fresh = current.frame - current.pressedFrame > 1 or current.direction ~= direction
    current.pressedFrame = current.frame
    current.direction = direction
    if fresh then
        current.heldMs = 0
        current.waitMs = SaAdjust.REPEAT_WAIT_MS
    elseif current.waitMs > 0 then
        return
    else
        current.waitMs = SaAdjust.REPEAT_MS
    end
    if SaAdjust.change(current.area, current.part, direction * SaAdjust.step(current.heldMs), current.limits) then
        current.moved = true
    end
end

-- Every frame (SimpleAutoload:update). Leaving the train, or anything that makes the trailer unfit, cancels.
function SaAdjust.update(dt)
    local current = SaAdjust.current
    if current == nil then
        return
    end
    local vehicle = current.vehicle
    if vehicle.isDeleted then
        SaAdjust.cancel("the trailer is gone")
        return
    end
    local spec, driven = SaSpec.get(vehicle), SaSpec.drivenVehicle()
    if not spec.available or not spec.area then
        SaAdjust.cancel("autoload is not available on the trailer any more")
        return
    elseif driven == nil or driven:getRootVehicle() ~= vehicle:getRootVehicle() then
        SaAdjust.cancel("left the vehicle, or unhitched")
        return
    end
    local why = SaAdjust.busy(vehicle)
    if why == nil and SaAdjust.keyClash(vehicle) ~= nil then
        why = "an implement with an on/off switch was hitched, so Ctrl+B can not save"
    end
    if why ~= nil then
        SaAdjust.cancel(why)
        return
    end
    if current.pressedFrame == current.frame then
        current.heldMs = current.heldMs + dt
        current.waitMs = current.waitMs - dt
    elseif current.moved then
        -- (one line when the key is let go, not one per step)
        current.moved = false
        local first, second = SaAdjust.lines(current)
        SaConfig.log("adjusting: %s: %s, %s", SaAdjust.PART_NAMES[current.part], first, second)
    end
    current.frame = current.frame + 1
    current.resetMs = math.max(current.resetMs - dt, 0)
end

-- ---------------------------------------------------------------------------------------------------------
-- Keys (SaSpec:onRegisterActionEvents calls registerKeys instead of making the usual keys while the editor is open)

local function handler(work)
    return function(self)
        -- (the keys are made again a moment after the editor closes, so a press can still arrive)
        if SaAdjust.isOn(self) then
            work()
        end
    end
end

function SaAdjust.actionEventBegin(self)
    if not SaAdjust.isOn(self) then
        SaAdjust.begin(self)
    end
end

SaAdjust.actionEventSave = handler(function() SaAdjust.pressSave() end)
SaAdjust.actionEventNext = handler(function() SaAdjust.pressPart(1) end)
SaAdjust.actionEventPrevious = handler(function() SaAdjust.pressPart(-1) end)
SaAdjust.actionEventMore = handler(function() SaAdjust.pressChange(1) end)
SaAdjust.actionEventLess = handler(function() SaAdjust.pressChange(-1) end)
SaAdjust.actionEventReset = handler(function() SaAdjust.pressReset() end)
SaAdjust.actionEventCancel = handler(function() SaAdjust.cancel("key") end)

function SaAdjust.registerKeys(vehicle)
    local spec = SaSpec.get(vehicle)
    -- action, function, text, called every frame while held, name for the log
    local keys = {
        { InputAction.SA_ADJUST_MORE, SaAdjust.actionEventMore, "sa_adjustKeyMore", true, "bigger" },
        { InputAction.SA_ADJUST_LESS, SaAdjust.actionEventLess, "sa_adjustKeyLess", true, "smaller" },
        { InputAction.TOGGLE_TIPSIDE, SaAdjust.actionEventNext, "sa_adjustKeyNext", false, "next part" },
        { InputAction.SA_BALE_ORIENTATION, SaAdjust.actionEventPrevious, "sa_adjustKeyPrevious", false, "previous part" },
        { InputAction.SA_ADJUST_AREA, SaAdjust.actionEventSave, "sa_adjustKeySave", false, "save" },
        { InputAction.SA_FILTER_FILL_TYPE, SaAdjust.actionEventReset, "sa_adjustKeyReset", false, "automatic size" },
    }
    if not SaUnload.foldsWithX(vehicle) then
        keys[#keys + 1] = { InputAction.IMPLEMENT_EXTRA2, SaAdjust.actionEventCancel, "sa_adjustKeyCancel", false, "cancel" }
    end
    -- (U is ours while the editor is open, curtains open or not)
    SaSpec.takeTipSideKey(vehicle)
    local missing = {}
    for _, key in ipairs(keys) do
        if key[1] ~= nil then
            local _, id = vehicle:addActionEvent(spec.actionEvents, key[1], vehicle, key[2], false, true, key[4], true, nil)
            if spec.actionEvents[key[1]] ~= nil then
                g_inputBinding:setActionEventText(id, SaSpec.text(key[3]))
                g_inputBinding:setActionEventTextPriority(id, GS_PRIO_HIGH)
            end
        end
        if key[1] == nil or spec.actionEvents[key[1]] == nil then
            missing[#missing + 1] = key[5]
        end
    end
    SaConfig.log("%s: adjust keys: %s", tostring(vehicle:getName()),
        #missing == 0 and "all added" or "NOT added (taken by another key): " .. table.concat(missing, ", "))
end

-- ---------------------------------------------------------------------------------------------------------
-- The server: check, save, and hand the area to every trailer of the kind

-- The six numbers as an area, or nil when they can not be right (a player's machine sent them).
function SaAdjust.areaFrom(vehicle, numbers)
    local limits = SaAdjust.limits(vehicle, SaSpec.get(vehicle).area)
    local area = { source = SaArea.SOURCE_ADJUSTED }
    for i, field in ipairs(SaAdjust.FIELDS) do
        local value = numbers[i]
        -- (a value that is not equal to itself is "not a number"; the small margin is for rounding on the way here)
        if type(value) ~= "number" or value ~= value or value < limits[field][1] - 0.001
            or value > limits[field][2] + 0.001 then
            return nil, field
        end
        -- (to the millimetre, as loadAreas.xml has it)
        area[field] = math.floor(value * 1000 + 0.5) / 1000
    end
    return area
end

-- Check the trailer's area again with what loadAreas.xml has now. Only for a trailer with nothing on it.
function SaAdjust.takeArea(vehicle)
    local spec = SaSpec.get(vehicle)
    spec.areaStale = false
    spec.stack = false
    spec.foreign = false
    spec.foreignCount = 0
    SaHold.deleteEmptyLevels(vehicle)
    SaSpec.evaluate(vehicle)
end

-- Every trailer of a kind takes the area loadAreas.xml has now; one with a load does so once it is empty.
function SaAdjust.useForKind(kind)
    local changed, waiting = 0, 0
    for _, vehicle in pairs(g_currentMission.vehicleSystem.vehicles) do
        local spec = SaSpec.get(vehicle)
        if spec ~= nil and spec.trailerKind == kind and not vehicle.isDeleted then
            if SaAdjust.busy(vehicle) == nil then
                SaAdjust.takeArea(vehicle)
                changed = changed + 1
            else
                spec.areaStale = true
                waiting = waiting + 1
            end
        end
    end
    SaConfig.log("loading area for kind %s: %d trailer(s) changed, %d with a load change when empty", kind, changed,
        waiting)
end

-- From SaSpec.update, for a trailer that kept its area because of its load.
function SaAdjust.updateStale(vehicle)
    if SaAdjust.busy(vehicle) == nil then
        SaConfig.log("%s: empty now, so it takes the new loading area", tostring(vehicle:getName()))
        SaAdjust.takeArea(vehicle)
    end
end

-- Returns true or false, and the text key to show.
function SaAdjust.save(vehicle, numbers, how)
    local spec = SaSpec.get(vehicle)
    local why = SaAdjust.busy(vehicle)
    if why ~= nil then
        SaConfig.log("%s: new loading area refused: %s (%s)", tostring(vehicle:getName()), why, how)
        return false, "sa_noticeAdjustEmpty"
    end
    local area, field = SaAdjust.areaFrom(vehicle, numbers)
    if area == nil then
        SaConfig.log("%s: new loading area refused: %s is out of range (%s)", tostring(vehicle:getName()), field, how)
        return false, "sa_noticeAdjustBad"
    end
    if spec.pickup then
        SaSpec.setPickup(vehicle, false, "loading area changed")
    end
    SaArea.ensureEntries()
    SaArea.entries[spec.trailerKind] = { enabled = true, source = "adjusted", area = area }
    local saved = SaArea.saveEntries()
    SaConfig.log("%s: loading area was %s, now %s (%s, %s)", tostring(vehicle:getName()), SaArea.describe(spec.area),
        SaArea.describe(area), saved and "saved in loadAreas.xml" or "NOT saved in loadAreas.xml", how)
    SaAdjust.useForKind(spec.trailerKind)
    return true, saved and "sa_noticeAdjustSaved" or "sa_noticeAdjustNotSaved"
end

-- Back to the automatic size: the kind's entry goes, and the area comes from UAL's settings or the belts again. Refused
-- when neither has one, or the trailer would lose its autoload.
function SaAdjust.reset(vehicle, how)
    local spec = SaSpec.get(vehicle)
    local why = SaAdjust.busy(vehicle)
    if why ~= nil then
        SaConfig.log("%s: automatic size refused: %s (%s)", tostring(vehicle:getName()), why, how)
        return false, "sa_noticeAdjustEmpty"
    end
    local found = SaConfig.USE_UAL_IMPORT and SaArea.ualAreaFor(vehicle) ~= nil
    if not found then
        local belts = vehicle.spec_tensionBelts
        found = belts ~= nil and belts.hasTensionBelts == true and not SaArea.carriesBulk(vehicle)
            and SaArea.detect(vehicle) ~= nil
    end
    if not found then
        SaConfig.log("%s: no automatic size (no UAL area and no deck measured): kept %s (%s)",
            tostring(vehicle:getName()), SaArea.describe(spec.area), how)
        return false, "sa_noticeAdjustNoAuto"
    end
    if spec.pickup then
        SaSpec.setPickup(vehicle, false, "loading area changed")
    end
    SaConfig.log("%s: back to the automatic size; it was %s (%s)", tostring(vehicle:getName()),
        SaArea.describe(spec.area), how)
    SaArea.ensureEntries()
    SaArea.entries[spec.trailerKind] = nil
    local saved = SaArea.saveEntries()
    SaAdjust.useForKind(spec.trailerKind)
    return true, saved and "sa_noticeAdjustReset" or "sa_noticeAdjustNotSaved"
end

-- ---------------------------------------------------------------------------------------------------------
-- Drawing (SimpleAutoload:draw): the box on the trailer, and the numbers on the screen

-- The faces of the box a part moves: which axis is fixed, and at which end (0 or 1).
SaAdjust.PART_FACES = { { { 1, 0 }, { 1, 1 } }, { { 3, 1 } }, { { 3, 0 } }, { { 1, 1 } }, { { 1, 0 } }, { { 2, 1 } },
    { { 2, 0 } } }
-- The part's faces are filled with lines this far apart (metres): one thin line is hard to see.
SaAdjust.HATCH = 0.25

local function drawLine(node, a, b, r, g, bl)
    local ax, ay, az = localToWorld(node, a[1], a[2], a[3])
    local bx, by, bz = localToWorld(node, b[1], b[2], b[3])
    drawDebugLine(ax, ay, az, r, g, bl, bx, by, bz, r, g, bl)
end

local function drawBox(node, area, part)
    local low = { area.x - area.width * 0.5, area.y + 0.02, area.z - area.length * 0.5 }
    local high = { area.x + area.width * 0.5, area.y + area.height, area.z + area.length * 0.5 }
    -- the twelve edges, in white: along each axis, one at each corner of the other two
    for axis = 1, 3 do
        local second, third = axis % 3 + 1, (axis + 1) % 3 + 1
        for corner = 0, 3 do
            local a, b = {}, {}
            a[axis], b[axis] = low[axis], high[axis]
            a[second] = corner % 2 == 0 and low[second] or high[second]
            a[third] = corner < 2 and low[third] or high[third]
            b[second], b[third] = a[second], a[third]
            drawLine(node, a, b, 1, 1, 1)
        end
    end
    -- the part being changed, in yellow
    for _, face in ipairs(SaAdjust.PART_FACES[part]) do
        local axis = face[1]
        local second, third = axis % 3 + 1, (axis + 1) % 3 + 1
        for _, pair in ipairs({ { second, third }, { third, second } }) do
            local across, along = pair[1], pair[2]
            local count = math.max(1, math.floor((high[across] - low[across]) / SaAdjust.HATCH + 0.5))
            for i = 0, count do
                local a, b = {}, {}
                a[axis] = face[2] == 0 and low[axis] or high[axis]
                a[across] = low[across] + (high[across] - low[across]) * i / count
                a[along] = low[along]
                b[axis], b[across], b[along] = a[axis], a[across], high[along]
                drawLine(node, a, b, 1, 0.8, 0)
            end
        end
    end
end

-- A dark panel at the bottom middle of the screen, always in the same place.
local function drawPanel(current)
    local first, second = SaAdjust.lines(current)
    local area = current.area
    local third = string.format(SaSpec.text("sa_adjustWhole"), area.width, area.length, area.height, area.y)
    drawFilledRect(0.27, 0.135, 0.46, 0.165, 0, 0, 0, 0.75)
    setTextAlignment(RenderText.ALIGN_CENTER)
    setTextBold(true)
    setTextColor(1, 0.8, 0, 1)
    renderText(0.5, 0.242, 0.042, first)
    setTextColor(1, 1, 1, 1)
    renderText(0.5, 0.198, 0.028, second)
    setTextBold(false)
    renderText(0.5, 0.155, 0.022, third)
    setTextAlignment(RenderText.ALIGN_LEFT)
end

function SaAdjust.draw()
    local current = SaAdjust.current
    if current == nil or current.vehicle.isDeleted or g_gui:getIsGuiVisible() then
        return
    end
    drawBox(current.vehicle.rootNode, current.area, current.part)
    drawPanel(current)
end

-- Run one of the two above from the mod listener: an error would come back every frame, so it closes the editor and is
-- logged once.
function SaAdjust.run(what, fn, ...)
    local current = SaAdjust.current
    if current == nil then
        return
    end
    if not SaSpec.guard(current.vehicle, what, fn, ...) then
        SaAdjust.current = nil
        local spec = SaSpec.get(current.vehicle)
        if spec ~= nil then
            spec.adjust = false
        end
        SaSpec.guard(current.vehicle, "making the keys again", refreshKeys, current.vehicle)
    end
end
