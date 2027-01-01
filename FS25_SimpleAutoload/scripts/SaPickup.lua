-- Simple Autoload: drive-by pickup (BUILD_PLAN step 5). Server only, except where said.
--
-- While a trailer's pickup is on, every LOAD_INTERVAL ms it looks at what its loading boxes (SaRing) report, keeps
-- the things it may take, and loads one of them with SaHold.loadNext (the step 4 code saLoad proved). When nothing it
-- sees fits any more it switches its pickup off and counts as full (saIsFull).
--
-- Carried over from the old mod (after_bales, 2026-11-12): the pickup part of SA.updateTrailer (update), isPickupHeight,
-- foreignPallets (foreignOnDeck), palletsNear (candidates; reachCircle and inCircle only for the search without boxes),
-- SA.cycleFilter (cycleFilter), SA.toggleBaleOrientation (setOrientation). The choosing part of the old loop is
-- SaHold.loadNext since step 4.
-- Changed: "whose pickup runs" asks whether any player sits in the train (multiplayer), not "the train I drive".

SaPickup = SaPickup or {}

-- Whether any player sits in the train this trailer belongs to. The base game's Enterable:getIsControlled() is true on
-- the server for a vehicle any player is in [read: References\gameSource ... Enterable.lua, the older decompile].
function SaPickup.isManned(vehicle)
    local root = vehicle.getRootVehicle ~= nil and vehicle:getRootVehicle() or vehicle
    local vehicles = root.getChildVehicles ~= nil and root:getChildVehicles() or { root }
    for _, other in pairs(vehicles) do
        if other.getIsControlled ~= nil and other:getIsControlled() then
            return true
        end
    end
    return false
end

-- Whether a thing is at a height the pickup takes it from: from just under the terrain at its own spot (a slope or a
-- dip does not matter, nor does the deck height) up to PICKUP_ABOVE over the deck (one stacked on another, or on a
-- loading dock, still counts). Returns true or false, and its height above the ground and above the deck.
function SaPickup.isPickupHeight(vehicle, area, object)
    local x, y, z = getWorldTranslation(SaLoadObject.nodeOf(object))
    local ground = getTerrainHeightAtWorldPos(g_terrainNode, x, 0, z)
    local _, deckY = localToWorld(vehicle.rootNode, 0, area.y, 0)
    local aboveGround, aboveDeck = y - ground, y - deckY
    return aboveGround >= -0.5 and aboveDeck <= SaConfig.PICKUP_ABOVE, aboveGround, aboveDeck
end

-- The things on this trailer's deck that it does not hold (strapped, put there by hand, loaded by something else),
-- as boxes in the loading area's coordinates for SaStack:setForeign. A thing counts when the middle of its footprint
-- is over the loading area and its bottom is between just under the deck and the top of the load space. Its box is
-- the one round all its corners, so a thing standing at an angle is never given too small a box.
-- Which things to look at comes from one overlapBox over the load space, the way TensionBelts finds what is on its
-- deck (TensionBelts:getObjectToMount): vehicles (pallets) and loose objects (bales). The mod's own boxes are
-- neither, so they are never hit.
function SaPickup.foreignOnDeck(vehicle)
    local spec = SaSpec.get(vehicle)
    local area = spec.area
    local list = {}
    local ox, oz = area.x - area.width * 0.5, area.z - area.length * 0.5
    local loadHeight = area.height or SaConfig.LOAD_HEIGHT
    local boxBottom, boxTop = area.y - 0.3, area.y + loadHeight
    local bx, by, bz = localToWorld(vehicle.rootNode, area.x, (boxBottom + boxTop) * 0.5, area.z)
    local rx, ry, rz = getWorldRotation(vehicle.rootNode)
    local onDeck = {}
    local probe = {}
    probe.callback = function(_, hitObjectId)
        if hitObjectId ~= 0 then
            local object = SaArea.objectOfNode(hitObjectId)
            if object ~= nil then
                onDeck[object] = true
            end
        end
        return true
    end
    overlapBox(bx, by, bz, rx, ry, rz, area.width * 0.5, (boxTop - boxBottom) * 0.5, area.length * 0.5, "callback", probe,
        CollisionFlag.VEHICLE + CollisionFlag.DYNAMIC_OBJECT, true, true, false, true)
    for object in pairs(onDeck) do
        local node = SaLoadObject.nodeOf(object)
        if object ~= vehicle and SaLoadObject.isLoadable(object) and spec.held[object] == nil and not object.isDeleted
            and node ~= nil and entityExists(node) then
            -- the eight corners of its own box, in the trailer's frame, give its footprint and its lowest point (a
            -- bale lies any way round, a pallet may stand at an angle)
            local cx, cy, cz, hx, hy, hz = SaLoadObject.localBox(object)
            local minX, maxX, minY, maxY, minZ, maxZ = math.huge, -math.huge, math.huge, -math.huge, math.huge, -math.huge
            for _, sx in ipairs({ -1, 1 }) do
                for _, sy in ipairs({ -1, 1 }) do
                    for _, sz in ipairs({ -1, 1 }) do
                        local x, y, z = localToLocal(node, vehicle.rootNode, cx + sx * hx, cy + sy * hy, cz + sz * hz)
                        minX, maxX, minY, maxY = math.min(minX, x), math.max(maxX, x), math.min(minY, y), math.max(maxY, y)
                        minZ, maxZ = math.min(minZ, z), math.max(maxZ, z)
                    end
                end
            end
            local base = minY - area.y
            if math.abs((minX + maxX) * 0.5 - area.x) <= area.width * 0.5
                and math.abs((minZ + maxZ) * 0.5 - area.z) <= area.length * 0.5
                and base > -0.3 and base < loadHeight then
                base = math.max(base, 0)
                local height = maxY - minY
                -- a round bale: how it actually lies (its axis, local z, upright = on end), for its kind and its top;
                -- one lying on its side has no flat top
                local onEnd, rough = nil, false
                if SaLoadObject.isBale(object) and object.isRoundbale then
                    local _, axisUp, _ = localDirectionToLocal(node, vehicle.rootNode, 0, 0, 1)
                    onEnd = math.abs(axisUp) >= 0.7
                    rough = not onEnd
                elseif not SaLoadObject.isBale(object) then
                    rough = SaLoadObject.shapeOf(object) == "odd"
                end
                local top = SaLoadObject.isBale(object) and (base + height + 0.01)
                    or (base + SaLoadObject.stackStepFor(object, onEnd))
                list[#list + 1] = { object = object, x = minX - ox, z = minZ - oz, width = maxX - minX, length = maxZ - minZ,
                    base = base, top = top, solidTop = base + height + SaStack.GAP, kind = SaLoadObject.kindOf(object, onEnd),
                    rough = rough }
            end
        end
    end
    return list
end

-- One log line per thing and reason when the boxes list something the pickup does not take (2026-12-11: things in the
-- boxes went missing in the first drive-by test; this says why). kind: a short key, so the same reason is logged once.
SaPickup.notes = SaPickup.notes or setmetatable({}, { __mode = "k" })
function SaPickup.note(vehicle, object, kind, text)
    if not SaConfig.RING_LOG then
        return
    end
    local seen = SaPickup.notes[object]
    if seen == nil then
        seen = {}
        SaPickup.notes[object] = seen
    end
    if seen[kind] then
        return
    end
    seen[kind] = true
    SaConfig.log("%s: in the boxes but not taken: %s: %s", tostring(vehicle:getName()), SaLoadObject.nameOf(object), text)
end

-- The things the pickup may take now, nearest to the loading area first: from the boxes' list, or (when the boxes
-- could not be made) from every pallet and bale within PICKUP_MARGIN of the loading area. Each must be free for this
-- trailer, at pickup height, of the filter's fill type, and not lying on this deck already.
-- onDeck: set of things foreignOnDeck found (they are kept clear of, never taken).
function SaPickup.candidates(vehicle, onDeck)
    local spec = SaSpec.get(vehicle)
    local area = spec.area
    local margin = SaConfig.PICKUP_MARGIN
    local fromBoxes = SaRing.source(vehicle)
    local ring = spec.ring
    local source = fromBoxes
    if source == nil then
        source = SaLoadObject.allLoadables()
    end
    local found = {}
    for _, object in ipairs(source) do
        local free, why = true, nil
        if onDeck[object] then
            free, why = false, "already lying on this deck"
        elseif spec.held[object] ~= nil then
            free, why = false, "held by this trailer"
        else
            free, why = SaLoadObject.isFreeFor(object, vehicle)
            if free and spec.filter and SaLoadObject.fillTypeOf(object) ~= spec.filter then
                free, why = false, "not the filter's fill type"
            end
        end
        if free then
            local x, _, z = worldToLocal(vehicle.rootNode, getWorldTranslation(SaLoadObject.nodeOf(object)))
            local dx, dz = math.abs(x - area.x), math.abs(z - area.z)
            local inReach
            if fromBoxes ~= nil then
                -- the boxes' list is trusted only near the boxes: an entry left behind (a report that never came) must
                -- not load something the trailer drove away from. Within the boxes' outer bounds, give or take the
                -- thing's own half diagonal. (Departure from the old mod, 2026-12-11: outside them it is skipped for
                -- this look but stays listed; it comes off the list when the boxes report it leaving. Dropping it
                -- lost things still touching a box, which the engine does not report again while they stay.)
                local size = SaLoadObject.sizeOf(object)
                local half = math.sqrt((size.width or 0) ^ 2 + (size.length or 0) ^ 2) * 0.5
                local b = ring.bounds
                inReach = b ~= nil and x >= b.minX - half and x <= b.maxX + half and z >= b.minZ - half and z <= b.maxZ + half
                if not inReach then
                    SaPickup.note(vehicle, object, "outside", string.format(
                        "outside the boxes (at x %.2f z %.2f; boxes x %.2f to %.2f, z %.2f to %.2f, give or take %.2f)",
                        x, z, b and b.minX or 0, b and b.maxX or 0, b and b.minZ or 0, b and b.maxZ or 0, half))
                end
            else
                inReach = dx <= area.width * 0.5 + margin and dz <= area.length * 0.5 + margin
            end
            if inReach then
                local high, aboveGround, aboveDeck = SaPickup.isPickupHeight(vehicle, area, object)
                if high then
                    local outX, outZ = math.max(0, dx - area.width * 0.5), math.max(0, dz - area.length * 0.5)
                    found[#found + 1] = { object = object, distance = outX * outX + outZ * outZ, centre = dx * dx + dz * dz }
                else
                    SaPickup.note(vehicle, object, "height", string.format(
                        "not at pickup height (%.2f m above the ground, %.2f m above the deck)", aboveGround, aboveDeck))
                end
            end
        elseif fromBoxes ~= nil then
            SaPickup.note(vehicle, object, "free", tostring(why))
        end
    end
    table.sort(found, function(a, b)
        if a.distance ~= b.distance then
            return a.distance < b.distance
        end
        return a.centre < b.centre
    end)
    local list = {}
    for _, entry in ipairs(found) do
        list[#list + 1] = entry.object
    end
    return list
end

-- Switch the pickup off because nothing it sees fits: the trailer counts as full until something is let go or the
-- pickup is switched on again.
function SaPickup.stopFull(vehicle, reasons)
    local spec = SaSpec.get(vehicle)
    SaConfig.log("%s: nothing within reach fits (%s) - pickup off", tostring(vehicle:getName()), tostring(reasons))
    spec.full = true
    SaSpec.setPickup(vehicle, false, "trailer full")
    -- (a short message on screen, so the pickup does not go off without a word)
    SaNoticeEvent.sendToDriver(vehicle, "sa_noticeFull")
end

-- Every update of a trailer whose pickup is on, or that still has a ring (SaSpec:onUpdate, server).
function SaPickup.update(vehicle, dt)
    local spec = SaSpec.get(vehicle)
    if not spec.pickup or not spec.available or not spec.area then
        SaRing.remove(vehicle)
        return
    end
    -- the boxes go on as soon as pickup does (so a trailer left with pickup on still has them). Between looks only
    -- the ring already there is used; each look checks whether it must be made again (SaRing.ensure).
    local ring = spec.ring
    if not ring then
        ring = SaRing.ensure(vehicle)
    elseif ring.failed then
        ring = nil
    end
    -- Whose pickup runs: a train any player sits in, and a parked trailer whose pickup was left on (on-foot loading:
    -- stand by it and buy pallets). A parked trailer goes to sleep and is not updated; a thing coming into a box
    -- wakes it (SaRing.onTrigger sets ring.wake), and it is kept awake here while it has work: until the next look,
    -- then for as long as each look loads something. Without boxes, only a manned train picks up.
    if SaPickup.isManned(vehicle) then
        vehicle:raiseActive()
    else
        if ring == nil or not ring.wake then
            return
        end
        vehicle:raiseActive()
    end
    spec.timers.pickup = (spec.timers.pickup or 0) + dt
    if spec.timers.pickup < SaConfig.LOAD_INTERVAL then
        return
    end
    spec.timers.pickup = 0
    ring = SaRing.ensure(vehicle)
    -- this look decides whether a parked trailer stays awake: only if it loads something (set again below)
    if ring ~= nil then
        ring.wake = false
        -- nothing in the boxes: nothing to do (no deck search)
        if next(ring.objects) == nil then
            return
        end
    end
    if SaConfig.MAX_SPEED ~= nil and (vehicle.lastSpeedReal or 0) >= SaConfig.MAX_SPEED then
        return
    end
    -- what already stands on the deck without being held by the mod takes up room, and is never taken (a strapped
    -- pallet counts as loose to the game, but it is not to be taken off the belts and loaded again)
    local foreign = SaPickup.foreignOnDeck(vehicle)
    local onDeck = {}
    for _, item in ipairs(foreign) do
        onDeck[item.object] = true
    end
    local candidates = SaPickup.candidates(vehicle, onDeck)
    if #candidates == 0 then
        return
    end
    SaHold.prune(vehicle)
    spec.foreign = foreign
    SaHold.stackOf(vehicle):setForeign(foreign)
    if #foreign ~= (spec.foreignCount or 0) then
        spec.foreignCount = #foreign
        SaConfig.log("%s: %d item(s) on the deck are not held by the mod (strapped or put there): kept clear of",
            tostring(vehicle:getName()), #foreign)
    end
    local ok, object, reasons = SaHold.loadNext(vehicle, candidates)
    if ok then
        -- loaded: off the boxes' list (no LEAVE may come for a held thing), and a parked trailer stays awake for the
        -- next look
        if spec.ring then
            spec.ring.objects[object] = nil
            spec.ring.wake = true
        end
        return
    end
    SaPickup.stopFull(vehicle, reasons)
end

-- ---------------------------------------------------------------------------------------------------------
-- The filter and orientation keys (actions 4 and 5, run on the server by SaActionEvent)

-- The fill types of the free pallets and bales within 25 m of the loading area, in a fixed order.
function SaPickup.nearbyFillTypes(vehicle)
    local spec = SaSpec.get(vehicle)
    local area = spec.area
    local present, order = {}, {}
    for _, object in ipairs(SaLoadObject.allLoadables()) do
        if spec.held[object] == nil and SaLoadObject.isFreeFor(object, vehicle) then
            local x, _, z = worldToLocal(vehicle.rootNode, getWorldTranslation(SaLoadObject.nodeOf(object)))
            if math.abs(x - area.x) <= area.width * 0.5 + 25 and math.abs(z - area.z) <= area.length * 0.5 + 25 then
                local fillType = SaLoadObject.fillTypeOf(object)
                if fillType ~= nil and not present[fillType] then
                    present[fillType] = true
                    order[#order + 1] = fillType
                end
            end
        end
    end
    table.sort(order)
    return order
end

-- Set the pickup filter (a fill type index, or false / nil for any). Server only.
function SaPickup.setFilter(vehicle, fillType, how)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not vehicle.isServer then
        return false
    end
    spec.filter = fillType or false
    -- (the fill type being loaded starts again from the filter)
    spec.fillType = false
    vehicle:raiseDirtyFlags(spec.dirtyFlag)
    SaConfig.log("%s: pickup filter %s (%s)", tostring(vehicle:getName()),
        SaLoadObject.fillTypeTitle(spec.filter or nil), how or "direct call")
    SaSpec.updateKeys(vehicle)
    return true
end

-- Ctrl+O: each press moves on to the next fill type among the free things within 25 m, and after the last one back
-- to "any". Only things with the chosen fill type are taken while a filter is set.
function SaPickup.cycleFilter(vehicle, how)
    local spec = SaSpec.get(vehicle)
    if not spec.area then
        return false, "sa_noticeNotAvailable"
    end
    local order = SaPickup.nearbyFillTypes(vehicle)
    table.insert(order, 1, false)
    local position = 1
    for index, fillType in ipairs(order) do
        if fillType == spec.filter then
            position = index
        end
    end
    SaPickup.setFilter(vehicle, order[position % #order + 1], how)
    return true
end

-- Insert: round bales stand on end or lie on their side on this trailer. Only the next bales change; what is held
-- keeps how it was put on.
function SaPickup.setOrientation(vehicle, onEnd, how)
    local spec = SaSpec.get(vehicle)
    spec.roundOnEnd = onEnd == true
    vehicle:raiseDirtyFlags(spec.dirtyFlag)
    SaConfig.log("%s: round bales now go %s (%s)", tostring(vehicle:getName()),
        spec.roundOnEnd and "on end" or "on their side", how or "direct call")
    SaSpec.updateKeys(vehicle)
    return true
end
