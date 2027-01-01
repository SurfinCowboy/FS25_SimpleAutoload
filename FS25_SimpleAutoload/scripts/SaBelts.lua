-- Simple Autoload: tension belts and the fill bar (BUILD_PLAN step 8).
--
-- How the base game's belts hold a thing [read 2026-12-14, TensionBelts.lua]: fastening a belt finds what lies under
-- it (getObjectToMount: one overlapBox) and, on the server, ties each thing to the trailer with a joint whose turns
-- and shifts are all on a spring (1000, damping 10), at the place the thing is at that moment (lockTensionBeltObject).
-- A thing this mod holds is held still (kinematic, SaHold), and must never be tied to the trailer as well: a sprung
-- joint to a body that cannot move is the "frozen body" our first version warned about.
--
-- What this file does since 0.9.2.0 (Surfin, 2026-12-24; SaConfig.BELTS_TAKE_LOAD = false):
--   fastening   the belt closes at once over what the mod holds, and the mod goes on holding it (never tied:
--               SaBelts.overLock). What the mod does not hold (loaded by hand) is tied the game's way. Every machine
--               does the same, so all screens agree with the server.
--   unfastening the belts go; the load was held all along.
--   redraw      belts closed before the load was back in place (savegame, joining) are drawn again (queueRedraw).
-- U, the fill bar and strapped entries from older savegames work as below.
--
-- With BELTS_TAKE_LOAD = true (Surfin, 2026-12-14: "Belts should hold it. ... unload the items onto the deck, and then
-- once they settle turn on the belts"; failed with full loads, kept for when a held load gets its weight):
--   fastening   the held things under the belt are let go where they stand and remembered with their places; the
--               belt waits until they have come to rest (SaBelts.update), then closes the game's way. So each joint is
--               made where its thing rests, not where the mod held it.
--   unfastening each remembered thing no belt holds any more is held again in its own place (SaBelts.reconcile).
--   U           the belts come off first (SaBelts.offForUnload), so the load is held again; things strapped by hand
--               are taken over where they lie (SaBelts.takeOverDeck).
--   fill bar    held things, and remembered things still settling, are added the way the belts add theirs; never a
--               thing the belts hold (the base game counts those), so nothing is counted twice.
--   saving      SaSave writes the remembered things; SaBelts.restoreStrapped remembers them again after loading.
--
-- Every belt function does nothing on a trailer without belts (one that qualified through its loadAreas.xml entry):
-- SaBelts.has is false there. The fill bar still counts what such a trailer holds.
--
-- From our first version (by name): hookBelts (now the overwritten functions in SaSpec), hookFillBar,
-- rememberStrapped (remember), SA.hasStrapped (hasStrapped), SA.beforeBeltsFastened (overSetActive),
-- SA.takeBackStrapped (reconcile), SA.unloadStrapped (offForUnload), SA.takeOverDeck (takeOverDeck),
-- SA.beltsHoldLoad (holdsLoad), beltsFastened (anyFastened), SA.addFillLevels (addFillLevels).

SaBelts = SaBelts or {}

-- Which overwritten function has been called at least once (logged once each, so the log shows they are in place).
SaBelts.overrideSeen = SaBelts.overrideSeen or {}

-- ---------------------------------------------------------------------------------------------------------
-- Questions

-- The trailer has real belts in the configuration it was bought with.
function SaBelts.has(vehicle)
    local belts = vehicle ~= nil and vehicle.spec_tensionBelts or nil
    return belts ~= nil and belts.hasTensionBelts == true and belts.tensionBelts ~= nil and belts.sortedBelts ~= nil
end

-- What the belts hold now: { [object] = physics node }. Empty on a trailer without belts. (On a player's machine the
-- game keeps this list too, without joints.)
function SaBelts.heldByBelts(vehicle)
    local list = {}
    if not SaBelts.has(vehicle) then
        return list
    end
    for objectId, data in pairs(vehicle.spec_tensionBelts.objectsToJoint or {}) do
        if data.object ~= nil and not data.object.isDeleted then
            list[data.object] = objectId
        end
    end
    return list
end

-- The belts hold something, or a fastening is waiting for its load to settle. (Old: SA.beltsHoldLoad.)
function SaBelts.holdsLoad(vehicle)
    if not SaBelts.has(vehicle) then
        return false
    end
    local spec = SaSpec.get(vehicle)
    if spec ~= nil and spec.beltWait then
        return true
    end
    -- (asked every frame for the keys: no new table)
    for _, data in pairs(vehicle.spec_tensionBelts.objectsToJoint or {}) do
        if data.object ~= nil and not data.object.isDeleted then
            return true
        end
    end
    return false
end

-- Any belt fastened, about to be fastened from the savegame, or waiting for its load to settle. (Old: beltsFastened.)
function SaBelts.anyFastened(vehicle)
    if not SaBelts.has(vehicle) then
        return false
    end
    local spec = SaSpec.get(vehicle)
    if spec ~= nil and spec.beltWait then
        return true
    end
    local belts = vehicle.spec_tensionBelts
    if belts.beltsToLoad ~= nil and next(belts.beltsToLoad) ~= nil then
        return true
    end
    for _, belt in pairs(belts.sortedBelts) do
        if belt.mesh ~= nil then
            return true
        end
    end
    return false
end

-- How many belts are closed (have a mesh), and how many there are.
function SaBelts.countFastened(vehicle)
    if not SaBelts.has(vehicle) then
        return 0, 0
    end
    local closed = 0
    for _, belt in pairs(vehicle.spec_tensionBelts.sortedBelts) do
        if belt.mesh ~= nil then
            closed = closed + 1
        end
    end
    return closed, #vehicle.spec_tensionBelts.sortedBelts
end

-- The mod let go of things to the belts that it can take back. (Old: SA.hasStrapped.)
function SaBelts.hasStrapped(vehicle)
    local spec = SaSpec.get(vehicle)
    if spec == nil or type(spec.strapped) ~= "table" then
        return false
    end
    for object in pairs(spec.strapped) do
        if not object.isDeleted then
            return true
        end
    end
    return false
end

-- ---------------------------------------------------------------------------------------------------------
-- Remembering what was given to the belts

-- Where a thing's held part is now, in the trailer's frame.
function SaBelts.placeOf(vehicle, object)
    local node = SaLoadObject.bodyOf(object)
    if node == nil or not entityExists(node) or vehicle.rootNode == nil then
        return nil
    end
    return localToLocal(node, vehicle.rootNode, 0, 0, 0)
end

-- How far a remembered thing is from the place it was held at (metres), or nil when that cannot be measured.
function SaBelts.distanceFromPlace(vehicle, object, entry)
    if object.isDeleted then
        return nil
    end
    local x, y, z = SaBelts.placeOf(vehicle, object)
    if x == nil then
        return nil
    end
    return MathUtil.vector3Length(x - entry.lx, y - entry.ly, z - entry.lz)
end

-- A held thing about to be let go to the belts: its slot and where it is held (the place it is taken back to).
-- (Old: rememberStrapped.)
function SaBelts.remember(vehicle, object, slot)
    local spec = SaSpec.get(vehicle)
    local x, y, z = SaBelts.placeOf(vehicle, object)
    if spec == nil or x == nil then
        return false
    end
    spec.strapped[object] = { slot = slot, lx = x, ly = y, lz = z, settled = false }
    return true
end

-- ---------------------------------------------------------------------------------------------------------
-- Fastening and unfastening (the overwritten setTensionBeltsActive, SaSpec)

-- The belts' own list of what a belt finds, copied at once: the game empties that table on every call
-- (getObjectToMount: table.clear(spec.objectsInTensionBeltRange)).
local function findUnder(vehicle, belt)
    local found = {}
    for _, data in pairs(vehicle:getObjectToMount(belt)) do
        if data.object ~= nil then
            found[#found + 1] = data.object
        end
    end
    return found
end

-- The game set tensionMountObject on everything the belt found, held things too (which the belt did not tie). Taken
-- off them again: the hand tool refuses to pick up a thing that has it (HandToolHands), and it is not tied.
local function clearMarks(vehicle)
    local spec = SaSpec.get(vehicle)
    for object in pairs(spec ~= nil and type(spec.held) == "table" and spec.held or {}) do
        if object.tensionMountObject == vehicle then
            object.tensionMountObject = nil
        end
    end
end

-- One line when the last belt has closed, and one when the last has opened (a press of the key works them one by one).
local function logState(vehicle, before)
    local closed, all = SaBelts.countFastened(vehicle)
    if closed == before or (closed ~= all and closed ~= 0) or not SaSpec.get(vehicle).available then
        return
    end
    local tied = 0
    for _ in pairs(SaBelts.heldByBelts(vehicle)) do
        tied = tied + 1
    end
    SaConfig.log("%s: belts %s (%d of %d): the mod holds %d item(s), the belts hold %d", tostring(vehicle:getName()),
        closed == 0 and "off" or "on", closed, all, SaHold.count(vehicle), tied)
end

function SaBelts.overSetActive(vehicle, superFunc, isActive, beltId, noEventSend, playSound)
    if not SaBelts.overrideSeen.fasten then
        SaBelts.overrideSeen.fasten = true
        SaConfig.log("belt override in use: fasten")
    end
    local spec = SaSpec.get(vehicle)
    if spec == nil or not vehicle.isServer or not SaBelts.has(vehicle) or type(spec.held) ~= "table" then
        local result = superFunc(vehicle, isActive, beltId, noEventSend, playSound)
        clearMarks(vehicle)
        return result
    end
    local name = tostring(vehicle:getName())
    if not SaConfig.BELTS_TAKE_LOAD and not spec.beltWait then
        -- the belts close over the load, or open, and the mod goes on holding it (overLock keeps the belts from tying
        -- what it holds); what an older savegame gave to the belts is taken back once no belt holds it
        local before = SaBelts.countFastened(vehicle)
        if isActive and spec.pickup then
            SaSpec.setPickup(vehicle, false, "belts fastened")
        end
        local result = superFunc(vehicle, isActive, beltId, noEventSend, playSound)
        clearMarks(vehicle)
        SaBelts.reconcile(vehicle, isActive and "belt fastened" or "belt unfastened")
        logState(vehicle, before)
        return result
    end
    if not isActive then
        local wait = spec.beltWait
        if wait then
            -- unfastening while the load settles: that belt (or all) no longer waits
            for index = #wait.belts, 1, -1 do
                if beltId == nil or wait.belts[index].id == beltId then
                    table.remove(wait.belts, index)
                end
            end
            if #wait.belts == 0 then
                spec.beltWait = false
                SaConfig.log("%s: belts unfastened while the load was settling: not fastened", name)
            end
        end
        local result = superFunc(vehicle, isActive, beltId, noEventSend, playSound)
        if not (wait and wait.finishing) then
            SaBelts.reconcile(vehicle, "belt unfastened")
        end
        return result
    end
    local belts = vehicle.spec_tensionBelts
    local belt = beltId ~= nil and belts.sortedBelts[beltId] or nil
    -- the held things under this belt are let go where they stand, to settle before it closes
    local letGo = {}
    for _, object in ipairs(findUnder(vehicle, belt)) do
        if spec.held[object] ~= nil then
            letGo[#letGo + 1] = object
        end
    end
    local wait = spec.beltWait
    if #letGo == 0 and not wait then
        local result = superFunc(vehicle, isActive, beltId, noEventSend, playSound)
        clearMarks(vehicle)
        SaBelts.reconcile(vehicle, "belt fastened")
        return result
    end
    if wait and wait.finishing then
        -- (the wait is fastening its belts now: straight through)
        local result = superFunc(vehicle, isActive, beltId, noEventSend, playSound)
        clearMarks(vehicle)
        return result
    end
    if not wait then
        wait = { belts = {}, objects = {}, time = 0, quiet = 0, finishing = false }
        spec.beltWait = wait
        if spec.pickup then
            SaSpec.setPickup(vehicle, false, "belts fastened")
        end
    end
    -- (no belt has a mesh while the load settles, so the game's toggle sends "fasten" again if pressed: a belt already
    -- waiting is not queued twice)
    local queued = false
    for _, entry in ipairs(wait.belts) do
        if entry.id == nil or entry.id == beltId then
            queued = true
            break
        end
    end
    if not queued then
        wait.belts[#wait.belts + 1] = { id = beltId, noEventSend = noEventSend, playSound = playSound }
    end
    local released = 0
    for _, object in ipairs(letGo) do
        local slot = spec.held[object]
        if SaBelts.remember(vehicle, object, slot) and SaHold.release(vehicle, object) then
            wait.objects[object] = true
            released = released + 1
        end
    end
    if released > 0 then
        wait.quiet = 0
    end
    SaConfig.log("%s: belt %s: %d item(s) let go onto the deck to settle before it closes (%d waiting in all, %d belt(s))",
        name, tostring(beltId or "all"), released, SaBelts.countWaiting(wait), #wait.belts)
    vehicle:raiseActive()
    return nil
end

function SaBelts.countWaiting(wait)
    local count = 0
    for object in pairs(wait.objects) do
        if not object.isDeleted then
            count = count + 1
        end
    end
    return count
end

-- Server, every update while a fastening waits (SaSpec:onUpdate): has everything let go come to rest on the deck?
-- At rest = moving less than SETTLE_SPEED m/s and turning less than SETTLE_TURN rad/s against the trailer, for
-- SETTLE_QUIET_MS; or SETTLE_MAX_MS has passed. Then the belts close.
function SaBelts.update(vehicle, dt)
    local spec = SaSpec.get(vehicle)
    local wait = spec ~= nil and spec.beltWait or false
    if not wait or not vehicle.isServer then
        return
    end
    wait.time = wait.time + (dt or 0)
    local trailerBody = vehicle.components ~= nil and vehicle.components[1] ~= nil and vehicle.components[1].node
        or vehicle.rootNode
    local tvx, tvy, tvz = getLinearVelocity(trailerBody)
    local still = true
    for object in pairs(wait.objects) do
        local body = not object.isDeleted and SaLoadObject.bodyOf(object) or nil
        if body ~= nil and entityExists(body) then
            local vx, vy, vz = getLinearVelocity(body)
            local ax, ay, az = getAngularVelocity(body)
            if MathUtil.vector3Length(vx - tvx, vy - tvy, vz - tvz) > SaConfig.SETTLE_SPEED
                or MathUtil.vector3Length(ax, ay, az) > SaConfig.SETTLE_TURN then
                still = false
            end
        end
    end
    -- (guard, 2026-12-15: a full Kögel of lying round bales in 4 layers, all let go at once, spread and dropped 4 bales
    -- off the trailer within the 5 s. As soon as one thing is farther than STRAP_TAKE_BACK from its place the load is
    -- not settling but falling apart: everything is taken back while it still can be, and no belt closes.)
    local worst, worstObject = 0, nil
    for object in pairs(wait.objects) do
        local entry = spec.strapped[object]
        local distance = entry ~= nil and SaBelts.distanceFromPlace(vehicle, object, entry) or nil
        if distance ~= nil and distance > worst then
            worst, worstObject = distance, object
        end
    end
    if worst > SaConfig.STRAP_TAKE_BACK then
        SaBelts.abortWait(vehicle, worst, worstObject)
        return
    end
    wait.quiet = still and wait.quiet + (dt or 0) or 0
    if wait.quiet < SaConfig.SETTLE_QUIET_MS and wait.time < SaConfig.SETTLE_MAX_MS then
        vehicle:raiseActive()
        return
    end
    SaBelts.finishWait(vehicle, wait.quiet >= SaConfig.SETTLE_QUIET_MS)
end

-- The load moved too far while settling: every thing still on the trailer is held again in its place (no distance
-- limit: they are let go only moments ago), the waiting belts are not closed, and the player is told.
function SaBelts.abortWait(vehicle, worst, worstObject)
    local spec = SaSpec.get(vehicle)
    local wait = spec.beltWait
    local count = SaBelts.countWaiting(wait)
    spec.beltWait = false
    SaConfig.log("%s: the load moved while settling (%s %.2f m from its place after %.1f s, more than %.2f m): "
        .. "belts NOT fastened, %d item(s) taken back", tostring(vehicle:getName()),
        worstObject ~= nil and SaLoadObject.nameOf(worstObject) or "?", worst, wait.time / 1000,
        SaConfig.STRAP_TAKE_BACK, count)
    SaBelts.reconcile(vehicle, "load moved while settling", math.huge)
    -- (each player's machine closed its own belts when the key was pressed: they are told to open them again)
    if TensionBeltsEvent ~= nil then
        for _, entry in ipairs(wait.belts) do
            TensionBeltsEvent.sendEvent(vehicle, false, entry.id, false)
        end
    end
    spec.beltLast = { aborted = true, worst = worst }
    if SaNoticeEvent ~= nil then
        SaNoticeEvent.sendToDriver(vehicle, "sa_noticeBeltsMoved")
    end
end

-- The load has settled (or the time is up): each one's distance from its place is noted, then the waiting belts
-- close the game's way.
function SaBelts.finishWait(vehicle, settled)
    local spec = SaSpec.get(vehicle)
    local wait = spec.beltWait
    local name = tostring(vehicle:getName())
    local farthest, count, within = 0, 0, 0
    for object in pairs(wait.objects) do
        local entry = spec.strapped[object]
        local distance = entry ~= nil and SaBelts.distanceFromPlace(vehicle, object, entry) or nil
        if distance ~= nil then
            entry.settled = distance
            entry.sx, entry.sy, entry.sz = SaBelts.placeOf(vehicle, object)
            farthest = math.max(farthest, distance)
            count = count + 1
            if distance <= SaConfig.STRAP_SLOT_TOLERANCE then
                within = within + 1
            end
        end
    end
    SaConfig.log("%s: %s after %.1f s: %d item(s), farthest %.3f m from its place, %d within %.2f m; belts fastened now",
        name, settled and "settled" or "NOT settled (time up)", wait.time / 1000, count, farthest, within,
        SaConfig.STRAP_SLOT_TOLERANCE)
    wait.finishing = true
    for _, entry in ipairs(wait.belts) do
        vehicle:setTensionBeltsActive(true, entry.id, entry.noEventSend, entry.playSound)
    end
    spec.beltWait = false
    local _, left = SaBelts.reconcile(vehicle, "belts fastened after settling")
    spec.beltLast = { aborted = false, worst = farthest, left = left, count = count }
    local closed, all = SaBelts.countFastened(vehicle)
    local holding, ours = 0, 0
    for object in pairs(SaBelts.heldByBelts(vehicle)) do
        holding = holding + 1
        if spec.held[object] ~= nil then
            ours = ours + 1
        end
    end
    SaConfig.log("%s: %d of %d belt(s) closed, holding %d item(s) (%d of them still held by the mod)", name, closed, all,
        holding, ours)
end

-- The one rule (after every fasten, unfasten, wait and restore): a remembered thing is either held by a belt, still
-- settling in the wait, or taken back into its place on the load (if it is loose and within STRAP_TAKE_BACK of it),
-- or forgotten and left loose where it lies. Things are taken back lowest first. (Old: SA.takeBackStrapped.)
-- Returns how many were taken back and how many left.
function SaBelts.reconcile(vehicle, why, reach)
    reach = reach or SaConfig.STRAP_TAKE_BACK
    local spec = SaSpec.get(vehicle)
    if spec == nil or not vehicle.isServer or type(spec.strapped) ~= "table" or next(spec.strapped) == nil then
        return 0, 0
    end
    local inBelts = SaBelts.heldByBelts(vehicle)
    local waiting = spec.beltWait and spec.beltWait.objects or {}
    local list = {}
    for object, entry in pairs(spec.strapped) do
        if object.isDeleted then
            spec.strapped[object] = nil
        elseif inBelts[object] == nil and not waiting[object] then
            list[#list + 1] = { object = object, entry = entry }
        end
    end
    table.sort(list, function(a, b)
        return (a.entry.slot.base or 0) < (b.entry.slot.base or 0)
    end)
    local taken, left, farthestTaken, farthestLeft = 0, 0, 0, 0
    for _, item in ipairs(list) do
        local object, entry = item.object, item.entry
        spec.strapped[object] = nil
        local distance = SaBelts.distanceFromPlace(vehicle, object, entry) or math.huge
        local mountType = object.dynamicMountType
        local loose = mountType == nil or mountType == MountableObject.MOUNT_TYPE_NONE
        local ok = false
        if loose and distance <= reach and spec.available and spec.held[object] == nil then
            local slot = entry.slot
            local held, holdWhy = SaHold.hold(vehicle, object, slot.level.x, slot.level.y, slot.level.z,
                slot.x, slot.y, slot.z, slot.rx, slot.ry, slot.rz)
            if held then
                SaHold.setSlotFacts(spec.held[object], slot)
                ok = true
            else
                SaConfig.log("%s: %s not taken back: %s", tostring(vehicle:getName()), SaLoadObject.nameOf(object),
                    tostring(holdWhy))
            end
        end
        if ok then
            taken = taken + 1
            farthestTaken = math.max(farthestTaken, distance)
            if SaDev ~= nil and SaDev.watch ~= nil then
                SaDev.watch(vehicle, object)
            end
        else
            left = left + 1
            if distance < math.huge then
                farthestLeft = math.max(farthestLeft, distance)
            end
        end
    end
    if taken + left > 0 then
        spec.stack = false
        SaConfig.log("%s: strapped load taken back (%s): %d (farthest moved %.2f m), left loose: %d (farthest %.2f m; "
            .. "more than %.2f m, or not loose)", tostring(vehicle:getName()), why or "?", taken, farthestTaken, left,
            farthestLeft, SaConfig.STRAP_TAKE_BACK)
    end
    return taken, left
end

-- ---------------------------------------------------------------------------------------------------------
-- Drawing the closed belts again

-- A belt is drawn over what lies under it at the moment it closes. After loading a savegame, and for a player who
-- joins, the game closes the belts in the first frames, when the load may not be back in its place yet; a held thing
-- that is sold or emptied leaves a gap under them. Then the closed belts are drawn once more, a moment later (the
-- game's own refreshTensionBelts: nothing is tied or let go; on the server it tells the players too).
function SaBelts.queueRedraw(vehicle)
    local spec = SaSpec.get(vehicle)
    if spec ~= nil and SaBelts.has(vehicle) and SaBelts.anyFastened(vehicle) then
        spec.beltRedraw = SaConfig.BELT_REDRAW_MS
        vehicle:raiseActive()
    end
end

-- Every update while a redraw waits (SaSpec.update, every machine).
function SaBelts.updateRedraw(vehicle, dt)
    local spec = SaSpec.get(vehicle)
    local belts = vehicle.spec_tensionBelts
    vehicle:raiseActive()
    if belts.beltsToLoad ~= nil or spec.pendingHeld or #(spec.clientPending or {}) > 0 then
        return
    end
    spec.beltRedraw = spec.beltRedraw - (dt or 0)
    if spec.beltRedraw > 0 then
        return
    end
    spec.beltRedraw = false
    if SaBelts.countFastened(vehicle) > 0 then
        vehicle:refreshTensionBelts()
        SaConfig.log("%s: %d closed belt(s) drawn again over the load", tostring(vehicle:getName()),
            (SaBelts.countFastened(vehicle)))
    end
end

-- A player's machine, when it learns that the mod holds a thing (SaHold.applyOnClient): a belt that closed before that
-- has it on its list, and the fill bar would count it twice.
function SaBelts.forgetOnClient(vehicle, object)
    if vehicle.isServer or not SaBelts.has(vehicle) then
        return
    end
    local list = vehicle.spec_tensionBelts.objectsToJoint or {}
    for objectId, data in pairs(list) do
        if data.object == object then
            list[objectId] = nil
        end
    end
end

-- The base game's lock, called for each thing a belt ties (the overwritten lockTensionBeltObject, SaSpec). A thing
-- the mod holds is never tied: the belt lies over it and the mod goes on holding it. (With BELTS_TAKE_LOAD it should
-- not be under a closing belt at all, so that is worth a line.) A lock with no object (a log part) goes through.
function SaBelts.overLock(vehicle, superFunc, objectId, objectsToJointTable, isDynamic, jointNode, object)
    if not SaBelts.overrideSeen.lock then
        SaBelts.overrideSeen.lock = true
        SaConfig.log("belt override in use: lock")
    end
    local spec = SaSpec.get(vehicle)
    if object ~= nil and spec ~= nil and type(spec.held) == "table" and spec.held[object] ~= nil then
        if SaConfig.BELTS_TAKE_LOAD then
            SaConfig.log("%s: a belt found %s while the mod holds it: not tied (it stays held)",
                tostring(vehicle:getName()), SaLoadObject.nameOf(object))
        end
        return
    end
    return superFunc(vehicle, objectId, objectsToJointTable, isDynamic, jointNode, object)
end

-- Before the mod holds a thing: if a belt of this trailer or of another (tensionMountObject is only a hint: the game
-- sets it on everything a belt found and does not always clear it) ties it, it is untied the game's way. Only for a
-- thing really in that trailer's list: freeTensionBeltObject fails for one that is not. Server only.
function SaBelts.freeFromBelts(vehicle, object)
    if object == nil or not vehicle.isServer then
        return false
    end
    local candidates = { vehicle }
    if object.tensionMountObject ~= nil and object.tensionMountObject ~= vehicle then
        candidates[2] = object.tensionMountObject
    end
    for _, trailer in ipairs(candidates) do
        if SaBelts.has(trailer) and trailer.freeTensionBeltObject ~= nil then
            local belts = trailer.spec_tensionBelts
            for objectId, data in pairs(belts.objectsToJoint) do
                if data.object == object then
                    trailer:freeTensionBeltObject(objectId, belts.objectsToJoint, belts.isDynamic, object)
                    object.tensionMountObject = nil
                    -- (after loading a savegame every held bale is: the game closes the belts first. One line there)
                    local own = SaSpec.get(vehicle)
                    if own == nil or not own.pendingHeld then
                        SaConfig.log("%s: %s was tied by a belt of %s: untied before holding it",
                            tostring(vehicle:getName()), SaLoadObject.nameOf(object), tostring(trailer:getName()))
                    end
                    return true
                end
            end
        end
    end
    return false
end

-- ---------------------------------------------------------------------------------------------------------
-- Unloading a strapped load

-- U with the belts fastened (SaUnload.press, when the outline is first shown): a settling wait ends, all belts come off
-- (each remembered thing is taken back through reconcile), then what the belts held that the mod did not remember is
-- taken over where it lies. Returns how many were taken over. Server only. (Old: SA.unloadStrapped.)
function SaBelts.offForUnload(vehicle)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not vehicle.isServer or not SaBelts.has(vehicle) or not SaBelts.anyFastened(vehicle) then
        return 0
    end
    local name = tostring(vehicle:getName())
    if spec.beltWait then
        spec.beltWait = false
        SaConfig.log("%s: unloading while the load was settling: the belts do not close", name)
    end
    local foreign = {}
    for object in pairs(SaBelts.heldByBelts(vehicle)) do
        if spec.strapped[object] == nil then
            foreign[#foreign + 1] = object
        end
    end
    vehicle:setAllTensionBeltsActive(false)
    SaBelts.reconcile(vehicle, "belts off for the unload")
    local over = 0
    if #foreign > 0 then
        over = SaBelts.takeOverDeck(vehicle, foreign)
    end
    SaConfig.log("%s: belts off for the unload; %d held now, %d strapped by hand taken over where they lie", name,
        SaHold.count(vehicle), over)
    return over
end

-- Things on the deck the mod does not hold (strapped by hand), held where they lie, lowest first: each on a level at
-- the height of its base, at its own spot and turn. Never one whose footprint overlaps a held thing or one already
-- taken over at about the same height (our first version took those too, and the third strapping wiggled: held off its
-- place and pressed into a neighbour). Returns how many were taken. Server only. (Old: SA.takeOverDeck.)
SaBelts.SAME_HEIGHT = 0.1
SaBelts.OVERLAP_EPS = 0.02

local function overlaps(a, b)
    return a.x < b.x + b.width - SaBelts.OVERLAP_EPS and a.x + a.width > b.x + SaBelts.OVERLAP_EPS
        and a.z < b.z + b.length - SaBelts.OVERLAP_EPS and a.z + a.length > b.z + SaBelts.OVERLAP_EPS
end

function SaBelts.takeOverDeck(vehicle, objects)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not vehicle.isServer or not spec.available or not spec.area then
        return 0
    end
    local wanted = {}
    for _, object in ipairs(objects or {}) do
        wanted[object] = true
    end
    local list = {}
    for _, item in ipairs(SaPickup.foreignOnDeck(vehicle)) do
        if wanted[item.object] then
            list[#list + 1] = item
        end
    end
    table.sort(list, function(a, b)
        return a.base < b.base
    end)
    -- what is in place already: the held things, as boxes
    local placed = {}
    for _, slot in pairs(spec.held) do
        if slot.posX ~= nil then
            placed[#placed + 1] = { x = slot.posX, z = slot.posZ, width = slot.width or 0, length = slot.length or 0,
                base = slot.base or 0, stackLayer = slot.stackLayer or 1 }
        end
    end
    local name = tostring(vehicle:getName())
    local taken, skipped = 0, 0
    for _, item in ipairs(list) do
        local object = item.object
        local mountType = object.dynamicMountType
        local base = math.floor(item.base * 100 + 0.5) / 100
        local blocked = false
        local layer = 1
        for _, other in ipairs(placed) do
            if overlaps(item, other) then
                if math.abs(other.base - base) < SaBelts.SAME_HEIGHT then
                    blocked = true
                elseif other.base + SaBelts.SAME_HEIGHT < base then
                    layer = math.max(layer, other.stackLayer + 1)
                end
            end
        end
        if blocked or not (mountType == nil or mountType == MountableObject.MOUNT_TYPE_NONE) then
            skipped = skipped + 1
            SaConfig.log("%s: %s on the deck not taken over: %s", name, SaLoadObject.nameOf(object),
                blocked and "it overlaps another at the same height" or ("mount type " .. tostring(mountType)))
        else
            local levelX, levelY, levelZ = SaArea.levelPlace(vehicle, base)
            local body = SaLoadObject.bodyOf(object)
            local px, py, pz = localToLocal(body, vehicle.rootNode, 0, 0, 0)
            local rx, ry, rz = localRotationToLocal(body, vehicle.rootNode, 0, 0, 0)
            local ok, why = SaHold.hold(vehicle, object, levelX, levelY, levelZ, px - levelX, py - levelY, pz - levelZ,
                rx, ry, rz)
            if ok then
                SaHold.setSlotFacts(spec.held[object], { posX = item.x, posZ = item.z, width = item.width,
                    length = item.length, base = base, top = item.top, solidTop = item.solidTop,
                    height = item.top - base, kind = item.kind, rough = item.rough, stackLayer = layer })
                placed[#placed + 1] = { x = item.x, z = item.z, width = item.width, length = item.length, base = base,
                    stackLayer = layer }
                taken = taken + 1
                if SaDev ~= nil and SaDev.watch ~= nil then
                    SaDev.watch(vehicle, object)
                end
            else
                skipped = skipped + 1
                SaConfig.log("%s: %s on the deck not taken over: %s", name, SaLoadObject.nameOf(object), tostring(why))
            end
        end
    end
    spec.stack = false
    SaConfig.log("%s: %d item(s) strapped by hand taken over where they lie, %d left", name, taken, skipped)
    return taken
end

-- ---------------------------------------------------------------------------------------------------------
-- The fill bar (the overwritten getFillLevelInformation, SaSpec)

-- One thing on the bar, the way TensionBelts:getFillLevelInformation adds a strapped one.
local function addOne(object, display)
    if object.getFillLevelInformation ~= nil then
        object:getFillLevelInformation(display)
    elseif object.getFillLevel ~= nil and object.getFillType ~= nil then
        local fillLevel = object:getFillLevel()
        local capacity = object.getCapacity ~= nil and object:getCapacity() or fillLevel
        display:addFillLevel(object:getFillType(), fillLevel, capacity)
    end
end

-- Every frame the HUD asks the vehicle in use, and it asks its implements. What the mod holds, and what it let go and
-- is still settling, is added; never a thing the belts hold (the game adds those itself). Also on a trailer without
-- belts. Returns how many it added. (Old: SA.addFillLevels.)
function SaBelts.addFillLevels(vehicle, display)
    if not SaBelts.overrideSeen.fill then
        SaBelts.overrideSeen.fill = true
        SaConfig.log("belt override in use: fill bar")
    end
    local spec = SaSpec.get(vehicle)
    if spec == nil or display == nil or type(spec.held) ~= "table" then
        return 0
    end
    local belted = SaBelts.heldByBelts(vehicle)
    local added = 0
    for object in pairs(spec.held) do
        if not object.isDeleted and belted[object] == nil then
            addOne(object, display)
            added = added + 1
        end
    end
    for object in pairs(type(spec.strapped) == "table" and spec.strapped or {}) do
        if not object.isDeleted and belted[object] == nil and spec.held[object] == nil then
            addOne(object, display)
            added = added + 1
        end
    end
    return added
end

-- ---------------------------------------------------------------------------------------------------------
-- After loading a savegame (SaSave.read put the entries in spec.pendingStrapped)

-- Server, from SaSpec:onUpdate while entries wait: once the trailer is placed and the game has fastened its saved belts
-- (beltsToLoad, one per frame from its first update), each strapped thing is found again by its unique id and
-- remembered (not held: the belts hold it). Then reconcile: what no belt holds is taken back.
function SaBelts.restoreStrapped(vehicle, dt)
    local spec = SaSpec.get(vehicle)
    local list = spec ~= nil and spec.pendingStrapped or false
    if not list or not vehicle.isServer then
        return
    end
    local belts = vehicle.spec_tensionBelts
    local beltsLoading = belts ~= nil and belts.beltsToLoad ~= nil
    if spec.areaPending or not SaSpec.canDetect(vehicle) or beltsLoading or spec.pendingHeld then
        vehicle:raiseActive()
        return
    end
    spec.timers.strapped = (spec.timers.strapped or 0) + (dt or 0)
    local giveUp = spec.timers.strapped >= SaConfig.RESTORE_WAIT_MS
    local left = {}
    for _, entry in ipairs(list) do
        local object = SaBelts.findByUniqueId(entry)
        if object ~= nil then
            spec.strapped[object] = { slot = entry.slot, lx = entry.placeX, ly = entry.placeY, lz = entry.placeZ,
                settled = false }
            spec.restoredStrapped = (spec.restoredStrapped or 0) + 1
        elseif not giveUp then
            left[#left + 1] = entry
        else
            SaConfig.log("%s: a strapped %s from the savegame was not found after %d s: forgotten", tostring(vehicle:getName()),
                tostring(entry.kind or entry.type), SaConfig.RESTORE_WAIT_MS / 1000)
        end
    end
    if #left > 0 then
        spec.pendingStrapped = left
        vehicle:raiseActive()
        return
    end
    SaConfig.log("%s: strapped load from the savegame: %d of %d found again; belts %d of %d closed",
        tostring(vehicle:getName()), spec.restoredStrapped or 0, spec.strappedSaved or 0, SaBelts.countFastened(vehicle))
    spec.pendingStrapped = false
    spec.restoredStrapped = 0
    spec.timers.strapped = 0
    SaBelts.reconcile(vehicle, "after loading the savegame")
end

-- A pallet by its unique id (vehicle system), a bale by its (item system).
function SaBelts.findByUniqueId(entry)
    local mission = g_currentMission
    if mission == nil or entry.uniqueId == nil then
        return nil
    end
    local object
    if entry.typeNumber == SaLoadObject.TYPE_BALE then
        object = mission.itemSystem ~= nil and mission.itemSystem:getItemByUniqueId(entry.uniqueId) or nil
    else
        object = mission.vehicleSystem ~= nil and mission.vehicleSystem:getVehicleByUniqueId(entry.uniqueId) or nil
    end
    if object ~= nil and not object.isDeleted then
        return object
    end
    return nil
end

-- The trailer is deleted: nothing waits any more (the belts let go of their things themselves, TensionBelts:onPreDelete).
function SaBelts.onTrailerDelete(vehicle)
    local spec = SaSpec.get(vehicle)
    if spec ~= nil then
        spec.beltWait = false
        spec.beltRedraw = false
        spec.pendingStrapped = false
    end
end
