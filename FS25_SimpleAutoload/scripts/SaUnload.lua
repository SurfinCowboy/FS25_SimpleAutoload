-- Simple Autoload: unloading to a place beside the trailer (BUILD_PLAN step 7, the "CHOSEN" plan of 2026-12-13).
--
-- What the player does (Surfin's keys, 2026-12-13: the game's own tip keys):
--   U (TOGGLE_TIPSIDE)   first press: an outline of the unload place appears; each further press: the next place
--                        (left side -> right side -> rear -> on the deck -> left side ...). Nothing moves yet.
--   Ctrl+O               while the outline is shown: what goes - one fill type, or everything.
--   I with no outline    (0.9.3.0) unload everything at once at the place last used on this trailer (left the first
--                        time; F1 names it), if the trailer stands still. Something in the way: nothing is unloaded and
--                        the outline is shown there in red, so U can pick another place.
--   I (TOGGLE_TIPSTATE)  unload: each thing goes to the same spot in the outline that it had on the deck (same rows,
--                        same layers, same way round), standing on the ground. If anything is in the way, nothing is
--                        unloaded and the notice says what. Afterwards pickup is off (Surfin: the player decides).
--   X                    cancel: the outline goes, nothing moved. On a trailer that folds with X (Foldable), the fold
--                        key itself cancels while an outline is shown and folds the rest of the time (see the end).
--
-- Why it is small: nothing is moved while the outline is shown. The state is three numbers (shown, place, what), and
-- the outline is drawn each frame from where the trailer is now. Only I touches the load, once.
--
-- How a thing gets to the ground (server): let go the normal way (SaHold.release: unmountKinematic, or the big bag's
-- parts path), then put at its spot the way SaHold.rescueFromLevel already does (out of physics, placed, back in),
-- every part of a big bag at its offset from the bag (SaHold.partPoses). Things that stay on the trailer and stood on
-- something that went come down onto what is left (our first version's settleGroup), held again at the lower level.
--
-- From our first version (by name, much reduced): surfaceHeight, settleGroup, dropBlocker (now blocker),
-- objectName, applyUnloadChoice/cycleUnloadFilter (now the choice), unloadChoiceText, keyInfo (now in SaSpec.updateKeys),
-- foldsWithX, foldKeyCancels, cancelFromFoldKey, foldKeyCancelText, drawUnload (now draw), and the Foldable wraps.
-- Not taken from our first version (the mouse plan, not chosen): setFramePose's mouse use, frameLevel, moveHold, withFrameOnTrailer,
-- frameClearOfTrailer, detachFrame, moveFrame, setGhost, collisionShapes, actionEventMove, applyPendingMove.

SaUnload = SaUnload or {}

-- The places, in the order U goes through them. Their numbers are sent over the network: never renumber.
SaUnload.PLACE_NAMES = { "left", "right", "rear", "deck" }
SaUnload.PLACE_DECK = 4
SaUnload.PLACE_CUSTOM = 5          -- saSetUnloadPose (Courseplay / AutoDrive, step 11)
SaUnload.PLACE_BITS = 3
SaUnload.PLACE_TEXT = { "sa_placeLeft", "sa_placeRight", "sa_placeRear", "sa_placeDeck", "sa_placeCustom" }

-- What counts as "in the way" at the spot a thing would land (CollisionFlag.lua): vehicles (the trailer itself and its
-- train included), loose pallets and bales, buildings, walls and other fixed things, trees.
SaUnload.BLOCK_MASK = CollisionFlag.VEHICLE + CollisionFlag.DYNAMIC_OBJECT + CollisionFlag.STATIC_OBJECT
    + CollisionFlag.BUILDING + CollisionFlag.TREE
-- What the ground under the place may be, besides the terrain: a road, a concrete floor, the deck of another vehicle
-- (unloading onto another flatbed works). Pallets are skipped (a loose one is in the way, not a floor).
SaUnload.FLOOR_MASK = CollisionFlag.VEHICLE + CollisionFlag.STATIC_OBJECT + CollisionFlag.BUILDING + CollisionFlag.ROAD
-- How far above the ground the outline's floor is put, so a thing is let go just above it, not in it (metres).
SaUnload.LIFT = 0.02
-- The rays that find the floor under the place start this far above the trailer's deck (metres; see rayTop).
SaUnload.RAY_ABOVE_DECK = 0.5
-- How long the outline's place in the world is kept before it is worked out again while it is drawn (ms).
SaUnload.DRAW_REFRESH_MS = 100

-- Every trailer that shows an outline now, on this machine (the mod listener draws them: the game raises a vehicle's
-- onDraw only for the selected and the root vehicle, so a trailer behind a tractor would not draw its own).
SaUnload.shown = SaUnload.shown or {}
-- (dev) Where each thing let go by the last unload was meant to go, for saUnloadCheck.
SaUnload.lastDropped = SaUnload.lastDropped or {}

-- ---------------------------------------------------------------------------------------------------------
-- State

function SaUnload.isShown(vehicle)
    local spec = SaSpec.get(vehicle)
    return spec ~= nil and type(spec.unload) == "table"
end

function SaUnload.placeName(index)
    return SaUnload.PLACE_NAMES[index] or "custom"
end

function SaUnload.placeTitle(index)
    return SaSpec.text(SaUnload.PLACE_TEXT[index] or "sa_placeCustom")
end

-- The things that go and the things that stay, by the choice (spec.unloadFilter: a fill type, or false for
-- everything). On the deck it is always everything (decision 3).
function SaUnload.split(vehicle)
    local spec = SaSpec.get(vehicle)
    local filter = spec.unloadFilter or nil
    local deck = type(spec.unload) == "table" and spec.unload.place == SaUnload.PLACE_DECK
    local only = spec.unloadOnly or nil
    local going, staying = {}, {}
    for object, slot in pairs(spec.held) do
        if not object.isDeleted then
            if only ~= nil then
                if object == only then
                    going[#going + 1] = { object = object, slot = slot }
                else
                    staying[#staying + 1] = { object = object, slot = slot }
                end
            elseif deck or filter == nil or SaLoadObject.fillTypeOf(object) == filter then
                going[#going + 1] = { object = object, slot = slot }
            else
                staying[#staying + 1] = { object = object, slot = slot }
            end
        end
    end
    return going, staying
end

-- The fill types on the trailer, in a fixed order.
function SaUnload.fillTypesHeld(vehicle)
    local spec = SaSpec.get(vehicle)
    local present, order = {}, {}
    for object in pairs(spec.held) do
        local fillType = not object.isDeleted and SaLoadObject.fillTypeOf(object) or nil
        if fillType ~= nil and not present[fillType] then
            present[fillType] = true
            order[#order + 1] = fillType
        end
    end
    table.sort(order)
    return order, present
end

-- The choice as words, for F1 and the log: "everything (22)" or "Straw (6), 16 stay". (From our first version:
-- unloadChoiceText.)
function SaUnload.describeChoice(vehicle)
    local spec = SaSpec.get(vehicle)
    local going, staying = SaUnload.split(vehicle)
    local what
    if spec.unloadFilter and not (type(spec.unload) == "table" and spec.unload.place == SaUnload.PLACE_DECK) then
        what = SaLoadObject.fillTypeTitle(spec.unloadFilter)
    else
        what = SaSpec.text("sa_unloadEverything")
    end
    if #staying > 0 then
        return string.format("%s (%d), %d %s", what, #going, #staying, SaSpec.text("sa_unloadStay")), #going, #staying
    end
    return string.format("%s (%d)", what, #going), #going, #staying
end

local function countTypes(list)
    local pallets, bales = 0, 0
    for _, item in ipairs(list) do
        if SaLoadObject.isBale(item.object) then
            bales = bales + 1
        else
            pallets = pallets + 1
        end
    end
    return pallets, bales
end

-- Something changed: tell the other players (stream), and this machine's keys. shownChanged: the X key and the
-- fold key's text depend on whether an outline is shown, so the keys are made again then.
function SaUnload.changed(vehicle, shownChanged)
    local spec = SaSpec.get(vehicle)
    if vehicle.isServer then
        vehicle:raiseDirtyFlags(spec.dirtyFlag)
    end
    SaUnload.noteShown(vehicle)
    if vehicle.isClient then
        if shownChanged then
            vehicle:requestActionEventUpdate()
        else
            SaSpec.updateKeys(vehicle)
        end
        if SaUnload.foldsWithX(vehicle) and Foldable ~= nil and Foldable.updateActionEventFold ~= nil then
            Foldable.updateActionEventFold(vehicle)
        end
    end
end

-- Keep the list of trailers to draw right (any machine).
function SaUnload.noteShown(vehicle)
    if SaUnload.isShown(vehicle) then
        SaUnload.shown[vehicle] = true
    else
        SaUnload.shown[vehicle] = nil
    end
end

-- ---------------------------------------------------------------------------------------------------------
-- Where the place is

-- The place's offset from where the loading area is, in the trailer's own frame: sideways (+ is the trailer's left,
-- as SaRing.layout), forward, and a turn (radians). nil for "on the deck". The side places clear the trailer's own
-- outline (its size from its XML: wheels and lowered side panels wider than the deck), the rear place its rear end,
-- each by UNLOAD_GAP.
function SaUnload.offsetOf(vehicle, index, custom)
    local spec = SaSpec.get(vehicle)
    local area = spec.area
    if not area then
        return nil
    end
    local size = vehicle.size or {}
    local gap = SaConfig.UNLOAD_GAP
    local halfWidth = (size.width or area.width) * 0.5
    local halfLength = (size.length or area.length) * 0.5
    local widthOffset, lengthOffset = size.widthOffset or 0, size.lengthOffset or 0
    local name = SaUnload.PLACE_NAMES[index]
    if name == "left" then
        local edge = math.max(widthOffset + halfWidth, area.x + area.width * 0.5)
        return edge + gap - (area.x - area.width * 0.5), 0, 0
    elseif name == "right" then
        local edge = math.min(widthOffset - halfWidth, area.x - area.width * 0.5)
        return edge - gap - (area.x + area.width * 0.5), 0, 0
    elseif name == "rear" then
        local edge = math.min(lengthOffset - halfLength, area.z - area.length * 0.5)
        return 0, edge - gap - (area.z + area.length * 0.5), 0
    elseif index == SaUnload.PLACE_CUSTOM and type(custom) == "table" then
        return custom.side or 0, custom.forward or 0, custom.turn or 0
    end
    return nil
end

-- Where the rays for the floor start: a little above the trailer's deck (or above the ground, on a slope that rises
-- past the deck). Not higher: a shed roof or a canopy above the place must never be taken for its floor.
function SaUnload.rayTop(vehicle, wx, wz)
    local spec = SaSpec.get(vehicle)
    local _, deckY, _ = localToWorld(vehicle.rootNode, spec.area.x, spec.area.y, spec.area.z)
    return math.max(deckY + SaUnload.RAY_ABOVE_DECK, getTerrainHeightAtWorldPos(g_terrainNode, wx, 0, wz) + SaUnload.RAY_ABOVE_DECK)
end

-- Is this part of the trailer's own train (or held by it)? Those are never "the floor" under the place.
function SaUnload.ownSet(vehicle)
    local spec = SaSpec.get(vehicle)
    local own = {}
    local root = vehicle.getRootVehicle ~= nil and vehicle:getRootVehicle() or vehicle
    for _, member in pairs(root.getChildVehicles ~= nil and root:getChildVehicles() or { root }) do
        own[member] = true
    end
    own[vehicle] = true
    for object in pairs(spec.held) do
        own[object] = true
    end
    return own
end

-- Height of the floor under a point: the terrain, or the top of a road, a building's floor or another vehicle that
-- is not a pallet, if that is higher. The trailer's own train and its load are skipped. topY is where the ray starts,
-- above everything that matters. (From our first version: surfaceHeight, with roads and buildings added and the train skipped.)
function SaUnload.surfaceHeight(own, wx, wz, topY)
    local terrain = getTerrainHeightAtWorldPos(g_terrainNode, wx, 0, wz)
    if topY < terrain then
        return terrain
    end
    local result = { best = nil }
    result.callback = function(self, hitObjectId, hx, hy, hz, distance)
        if hitObjectId ~= nil and hitObjectId ~= 0 and not getHasTrigger(hitObjectId) then
            local object = SaArea.objectOfNode(hitObjectId)
            local skip = object ~= nil and (own[object] or object.spec_pallet ~= nil or SaLoadObject.isBale(object))
            if not skip and (self.best == nil or distance < self.best) then
                self.best = distance
            end
        end
        return true
    end
    raycastAll(wx, topY, wz, 0, -1, 0, topY - terrain + 1, "callback", result, SaUnload.FLOOR_MASK)
    if result.best ~= nil then
        return math.max(terrain, topY - result.best)
    end
    return terrain
end

-- The place in the world: x, y, z and turn (about the up axis) of a flat frame that is the trailer's root node moved
-- to the place, with its floor (the loading area's floor, area.y) on the highest ground under the outline's corners
-- and middle. nil for "on the deck". Returns x, y, z, yaw.
function SaUnload.placePose(vehicle, index, custom)
    local spec = SaSpec.get(vehicle)
    local area = spec.area
    local side, forward, turn = SaUnload.offsetOf(vehicle, index, custom)
    if side == nil or vehicle.rootNode == nil or not entityExists(vehicle.rootNode) then
        return nil
    end
    local root = vehicle.rootNode
    local rx, ry, rz = getWorldTranslation(root)
    local dirX, _, dirZ = localDirectionToWorld(root, 0, 0, 1)
    local yaw = MathUtil.getYRotationFromDirection(dirX, dirZ) + turn
    local node = createTransformGroup("saUnloadPlace")
    link(getRootNode(), node)
    setWorldRotation(node, 0, yaw - turn, 0)
    setWorldTranslation(node, rx, ry, rz)
    local px, _, pz = localToWorld(node, side, 0, forward)
    setWorldTranslation(node, px, ry, pz)
    setWorldRotation(node, 0, yaw, 0)
    local own = SaUnload.ownSet(vehicle)
    local floor = -math.huge
    local halfWidth, halfLength = area.width * 0.5, area.length * 0.5
    for _, p in ipairs({ { 0, 0 }, { -halfWidth, -halfLength }, { halfWidth, -halfLength }, { -halfWidth, halfLength },
        { halfWidth, halfLength } }) do
        local wx, _, wz = localToWorld(node, area.x + p[1], 0, area.z + p[2])
        floor = math.max(floor, SaUnload.surfaceHeight(own, wx, wz, SaUnload.rayTop(vehicle, wx, wz)))
    end
    delete(node)
    return px, floor - area.y + SaUnload.LIFT, pz, yaw
end

-- A node at the place (linked to the world root), or nil. The caller deletes it.
function SaUnload.placeNode(vehicle, index, custom)
    local x, y, z, yaw = SaUnload.placePose(vehicle, index, custom)
    if x == nil then
        return nil
    end
    local node = createTransformGroup("saUnloadPlace")
    link(getRootNode(), node)
    setWorldTranslation(node, x, y, z)
    setWorldRotation(node, 0, yaw, 0)
    return node
end

-- Where a held thing's held part goes in the place's frame: the same spot it has in the trailer's frame now (its
-- level's place on the trailer plus its place on the level; levels are never turned, SaHold.getLevel).
-- drop: how much lower it goes (the unloaded group comes down onto itself, SaUnload.landing), 0 if not given.
-- shift: { dx, dz } along the deck for a bale that rolls (SaUnload.landing), nil if none.
function SaUnload.targetOf(slot, drop, shift)
    local dx, dz = 0, 0
    if shift ~= nil then
        dx, dz = shift[1], shift[2]
    end
    return slot.level.x + slot.x + dx, slot.level.y + slot.y - (drop or 0), slot.level.z + slot.z + dz, slot.rx, slot.ry, slot.rz
end

-- How far each going thing comes down at the place: the going things settle onto each other the way the staying
-- ones settle on the deck (settleGroup with nothing under them). Everything going: nothing moves (rows and layers
-- kept). Only the Straw from a mixed load: a straw bale that stood on a pallet lands on the ground, not in the air.
-- A lying round bale whose partner under it is not going rolls into that partner's spot (settleGroup).
-- Returns { [object] = metres }, and { [object] = { dx, dz } } for the ones that roll.
function SaUnload.landing(going)
    local items, drops = {}, {}
    for _, item in ipairs(going) do
        local slot = item.slot
        drops[item.object] = 0
        if slot.posX ~= nil and slot.width ~= nil then
            local base = slot.base or 0
            items[#items + 1] = { object = item.object, slot = slot, snap = { base = base, top = slot.top or base,
                solidTop = SaStack.slotSolidTop(slot) or slot.top or base } }
        end
    end
    local places = SaUnload.settleGroup(items, {})
    local shifts = {}
    for _, item in ipairs(items) do
        local place = places[item.object]
        if place ~= nil then
            drops[item.object] = math.max(item.snap.base - place.base, 0)
            if math.abs(place.dx) > 0.001 or math.abs(place.dz) > 0.001 then
                shifts[item.object] = { place.dx, place.dz }
            end
        end
    end
    return drops, shifts
end

-- ---------------------------------------------------------------------------------------------------------
-- In the way?

-- A name for what was hit, for the notice and the log. Returns the text, and whether it is a text key (the player's
-- own machine turns it into words). (From our first version: objectName.)
function SaUnload.nameOfHit(vehicle, own, object, node)
    if object ~= nil then
        if object == vehicle or own[object] then
            return "sa_blockerTrain", true
        end
        if object.getFullName ~= nil then
            return object:getFullName(), false
        end
        if SaLoadObject.typeOf(object) ~= nil then
            return SaLoadObject.nameOf(object), false
        end
    end
    return "sa_blockerFixed", true
end

-- Is anything where one of the going things would land? One box per thing at its spot, a little smaller than the
-- thing (UNLOAD_CHECK_INSET on each side, so merely touching the ground or a neighbour does not count), the way the
-- game's pallet spawner checks a spot. The things this trailer holds are not counted (they are on the deck, not
-- there); the trailer itself and its train are. Returns nil, or the name (and whether it is a text key), the node hit
-- and the thing whose spot it is. (From our first version: dropBlocker, with the train counted and fixed things added.)
function SaUnload.blocker(vehicle, placeNode, going, drops, shifts)
    local spec = SaSpec.get(vehicle)
    local held = {}
    for object in pairs(spec.held) do
        held[object] = true
    end
    local own = SaUnload.ownSet(vehicle)
    local probe = {}
    probe.callback = function(_, hitObjectId)
        if hitObjectId == nil or hitObjectId == 0 or hitObjectId == g_terrainNode or getHasTrigger(hitObjectId) then
            return true
        end
        local object = SaArea.objectOfNode(hitObjectId)
        if object ~= nil and held[object] then
            return true
        end
        probe.node, probe.object = hitObjectId, object
        return false
    end
    local inset = SaConfig.UNLOAD_CHECK_INSET
    if drops == nil then
        drops, shifts = SaUnload.landing(going)
    end
    shifts = shifts or {}
    local box = createTransformGroup("saUnloadCheck")
    link(getRootNode(), box)
    for _, item in ipairs(going) do
        -- (the box is in the frame of the object's first part - a pallet's or big bag's root, a bale's node - so
        -- where that part would land is put first: partPoses, the same numbers the drop itself uses)
        local tx, ty, tz, rx, ry, rz = SaUnload.targetOf(item.slot, drops[item.object], shifts[item.object])
        local pose = SaHold.partPoses(item.object, placeNode, tx, ty, tz, rx, ry, rz)[1]
        setWorldTranslation(box, pose[1], pose[2], pose[3])
        setWorldQuaternion(box, pose[4], pose[5], pose[6], pose[7])
        local cx, cy, cz, hx, hy, hz = SaLoadObject.localBox(item.object)
        local x, y, z = localToWorld(box, cx, cy, cz)
        local wrx, wry, wrz = getWorldRotation(box)
        probe.node = nil
        overlapBox(x, y, z, wrx, wry, wrz, math.max(hx - inset, 0.01), math.max(hy - inset, 0.01),
            math.max(hz - inset, 0.01), "callback", probe, SaUnload.BLOCK_MASK, true, true, true, true)
        if probe.node ~= nil then
            delete(box)
            local name, isKey = SaUnload.nameOfHit(vehicle, own, probe.object, probe.node)
            return name, isKey, probe.node, item.object
        end
    end
    delete(box)
    return nil
end

-- Check the place now and remember the answer (the outline is drawn red while something is in the way). Server.
-- Returns the name of what is in the way (and whether it is a text key), or nil.
function SaUnload.check(vehicle)
    local spec = SaSpec.get(vehicle)
    local unload = spec.unload
    if type(unload) ~= "table" or unload.place == SaUnload.PLACE_DECK then
        if type(unload) == "table" then
            unload.blocked = false
        end
        return nil
    end
    local node = SaUnload.placeNode(vehicle, unload.place, unload.custom)
    if node == nil then
        unload.blocked = false
        return nil
    end
    local going = SaUnload.split(vehicle)
    local name, isKey, hitNode, thing = SaUnload.blocker(vehicle, node, going, nil)
    delete(node)
    unload.blocked = name ~= nil
    if name ~= nil then
        local x, _, z = getWorldTranslation(hitNode)
        SaConfig.log("%s: can't unload at %s: %s is in the way (hit %s at x %.1f z %.1f, where %s would go)",
            tostring(vehicle:getName()), SaUnload.placeName(unload.place), isKey and SaSpec.text(name) or name,
            tostring(getName(hitNode)), x, z, SaLoadObject.nameOf(thing))
    end
    return name, isKey
end

-- ---------------------------------------------------------------------------------------------------------
-- The keys' work (server; SaActionEvent runs these). Each returns true, or false, a notice text key and its argument.

-- U: show the outline (the place last used on this trailer, left the first time), or go on to the next place.
function SaUnload.press(vehicle, how)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not vehicle.isServer or not spec.available or not spec.area then
        return false, "sa_noticeNotAvailable"
    end
    SaHold.prune(vehicle)
    local unload = spec.unload
    local shownBefore = type(unload) == "table"
    if not shownBefore then
        -- (step 8: belts off first - the mod holds its strapped load again, things strapped by hand are taken over)
        if SaBelts ~= nil then
            SaBelts.offForUnload(vehicle)
        end
        if SaHold.count(vehicle) == 0 then
            return false, "sa_noticeNothingHeld"
        end
        unload = { place = spec.unloadPlace or 1, custom = false, blocked = false }
        spec.unload = unload
        -- the choice is kept per trailer while the game runs, if that fill type is still on it
        local _, present = SaUnload.fillTypesHeld(vehicle)
        if spec.unloadFilter and not present[spec.unloadFilter] then
            spec.unloadFilter = false
        end
    else
        local nextPlace = unload.place + 1
        if nextPlace > SaUnload.PLACE_DECK then
            nextPlace = 1
        end
        unload.place = nextPlace
        unload.custom = false
    end
    spec.unloadPlace = unload.place
    local text = SaUnload.describeChoice(vehicle)
    if SaConfig.UNLOAD_LOG then
        local going = SaUnload.split(vehicle)
        local pallets, bales = countTypes(going)
        local side, forward = SaUnload.offsetOf(vehicle, unload.place, unload.custom)
        SaConfig.log("%s: unload place %s: %s%s; %s - %d pallet(s), %d bale(s) (%s)", tostring(vehicle:getName()),
            shownBefore and "now" or "shown", SaUnload.placeName(unload.place),
            side ~= nil and string.format(" (%.2f m across, %.2f m along from the deck)", side, forward) or "",
            text, pallets, bales, how or "direct call")
    end
    local name, isKey = SaUnload.check(vehicle)
    SaUnload.changed(vehicle, not shownBefore)
    if name ~= nil then
        return true, "sa_noticeBlocked", name, isKey
    end
    return true
end

-- Courseplay / AutoDrive (step 11) and the dev command: show the outline at a named place.
function SaUnload.setPlace(vehicle, index, how)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not vehicle.isServer then
        return false, "sa_noticeNotAvailable"
    end
    if type(spec.unload) ~= "table" then
        local ok, key, arg, isKey = SaUnload.press(vehicle, how)
        if not ok then
            return ok, key
        end
        if spec.unload.place == index then
            return ok, key, arg, isKey
        end
    end
    spec.unload.place = index
    spec.unload.custom = false
    if index ~= SaUnload.PLACE_CUSTOM then
        spec.unloadPlace = index
    end
    SaConfig.log("%s: unload place now %s; %s (%s)", tostring(vehicle:getName()), SaUnload.placeName(index),
        (SaUnload.describeChoice(vehicle)), how or "direct call")
    local name, isKey = SaUnload.check(vehicle)
    SaUnload.changed(vehicle, false)
    if name ~= nil then
        return true, "sa_noticeBlocked", name, isKey
    end
    return true
end

-- saSetUnloadPose: a free place, as an offset from where the loading area is (side + left, forward, turn in degrees).
function SaUnload.setPose(vehicle, side, forward, turnDegrees, how)
    local ok, key = SaUnload.setPlace(vehicle, SaUnload.PLACE_CUSTOM, how)
    if not ok then
        return ok, key
    end
    local spec = SaSpec.get(vehicle)
    spec.unload.custom = { side = side or 0, forward = forward or 0, turn = math.rad(turnDegrees or 0) }
    local name, isKey = SaUnload.check(vehicle)
    SaUnload.changed(vehicle, false)
    if name ~= nil then
        return true, "sa_noticeBlocked", name, isKey
    end
    return true
end

-- Ctrl+O while the outline is shown: the next fill type on the trailer, then everything. (From our first version:
-- cycleUnloadFilter.)
function SaUnload.cycleChoice(vehicle, how)
    local spec = SaSpec.get(vehicle)
    if type(spec.unload) ~= "table" then
        return false, "sa_noticeChooseFirst"
    end
    local order = SaUnload.fillTypesHeld(vehicle)
    table.insert(order, 1, false)
    local position = 1
    for index, fillType in ipairs(order) do
        if fillType == (spec.unloadFilter or false) then
            position = index
        end
    end
    spec.unloadFilter = order[position % #order + 1] or false
    SaConfig.log("%s: unload choice: %s (%s)", tostring(vehicle:getName()), (SaUnload.describeChoice(vehicle)),
        how or "direct call")
    local name, isKey = SaUnload.check(vehicle)
    SaUnload.changed(vehicle, false)
    if name ~= nil then
        return true, "sa_noticeBlocked", name, isKey
    end
    return true
end

-- X: the outline goes, nothing moved.
function SaUnload.cancel(vehicle, how)
    local spec = SaSpec.get(vehicle)
    if spec == nil or type(spec.unload) ~= "table" then
        return false, "sa_noticeChooseFirst"
    end
    spec.unload = false
    SaConfig.log("%s: unload cancelled (nothing moved) (%s)", tostring(vehicle:getName()), how or "direct call")
    SaUnload.changed(vehicle, true)
    return true
end

-- Let one thing go and put it at its spot. poses: from SaHold.partPoses, worked out before it was let go.
local function dropOne(vehicle, object, poses)
    local ok, why = SaHold.release(vehicle, object)
    if not ok then
        return false, why
    end
    SaHold.placeLoose(object, poses)
    return true
end

-- I: unload. Returns true, or false and a notice.
function SaUnload.commit(vehicle, how)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not vehicle.isServer then
        return false, "sa_noticeNotAvailable"
    end
    local unload = spec.unload
    if type(unload) ~= "table" then
        return false, "sa_noticeChooseFirst"
    end
    SaHold.prune(vehicle)
    local going, staying = SaUnload.split(vehicle)
    if #going == 0 then
        return false, "sa_noticeNothingHeld"
    end
    local name = tostring(vehicle:getName())
    local placeName = SaUnload.placeName(unload.place)
    SaUnload.lastDropped = {}
    local pallets, bales = countTypes(going)
    if unload.place == SaUnload.PLACE_DECK then
        -- on the deck: everything let go where it stands
        local count = 0
        for _, item in ipairs(going) do
            local x, y, z = getWorldTranslation(SaLoadObject.bodyOf(item.object))
            if SaHold.release(vehicle, item.object) then
                count = count + 1
                SaUnload.lastDropped[item.object] = { x = x, y = y, z = z, trailer = vehicle, time = g_time,
                    kind = item.slot.kind or SaLoadObject.nameOf(item.object), maxSpeed = 0, onDeck = true }
            end
        end
        SaUnload.finish(vehicle, count, pallets, bales, #staying, 0, placeName, how)
        return true, "sa_noticeUnloaded", tostring(count), false
    end
    local node = SaUnload.placeNode(vehicle, unload.place, unload.custom)
    if node == nil then
        return false, "sa_noticeNotAvailable"
    end
    local drops, shifts = SaUnload.landing(going)
    local blockName, isKey = nil, false
    do
        local hitNode, thing
        blockName, isKey, hitNode, thing = SaUnload.blocker(vehicle, node, going, drops, shifts)
        if blockName ~= nil then
            delete(node)
            unload.blocked = true
            local x, _, z = getWorldTranslation(hitNode)
            SaConfig.log("%s: can't unload at %s: %s is in the way (hit %s at x %.1f z %.1f, where %s would go) - nothing unloaded",
                name, placeName, isKey and SaSpec.text(blockName) or blockName, tostring(getName(hitNode)), x, z,
                SaLoadObject.nameOf(thing))
            SaUnload.changed(vehicle, false)
            return false, "sa_noticeBlocked", blockName, isKey
        end
    end
    -- every spot is worked out first, then each thing is let go and put there
    local _, floorY = localToWorld(node, 0, spec.area.y, 0)
    floorY = floorY - SaUnload.LIFT
    local plans = {}
    for _, item in ipairs(going) do
        local drop = drops[item.object] or 0
        local tx, ty, tz, rx, ry, rz = SaUnload.targetOf(item.slot, drop, shifts[item.object])
        local poses = SaHold.partPoses(item.object, node, tx, ty, tz, rx, ry, rz)
        local wx, wy, wz = localToWorld(node, tx, ty, tz)
        plans[#plans + 1] = { item = item, poses = poses, x = wx, y = wy, z = wz, drop = drop,
            base = (item.slot.base or 0) - drop }
    end
    delete(node)
    local count = 0
    for _, plan in ipairs(plans) do
        local object, slot = plan.item.object, plan.item.slot
        local kind = slot.kind or SaLoadObject.nameOf(object)
        local ok, why = dropOne(vehicle, object, plan.poses)
        if ok then
            count = count + 1
            local p = plan.poses[1]
            SaUnload.lastDropped[object] = { x = p[1], y = p[2], z = p[3], q = { p[4], p[5], p[6], p[7] },
                floorY = floorY, trailer = vehicle, time = g_time, kind = kind, base = plan.base, maxSpeed = 0 }
            if SaConfig.UNLOAD_LOG then
                SaConfig.log("%s: unloaded %s: layer %d, to x %.2f y %.2f z %.2f (floor %.2f, %.2f m up%s)", name, kind,
                    slot.stackLayer or 1, plan.x, plan.y, plan.z, floorY, plan.base,
                    plan.drop > 0.004 and string.format(", came down %.2f m", plan.drop) or "")
            end
        else
            SaConfig.log("%s: %s NOT unloaded: %s", name, kind, tostring(why))
        end
    end
    local cameDown = SaUnload.settleStaying(vehicle)
    SaUnload.finish(vehicle, count, pallets, bales, #staying, cameDown, placeName, how)
    return true, "sa_noticeUnloaded", tostring(count), false
end

-- The place a quick unload uses (and F1 names): the last one used on this trailer, left the first time.
function SaUnload.quickPlace(spec)
    return spec.unloadPlace or 1
end

-- I with no outline shown: unload everything at once at the place last used. It is U and then I in one go, so both
-- do their own checks (belts off, nothing held, something in the way).
function SaUnload.quick(vehicle, how)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not vehicle.isServer or not spec.available or not spec.area then
        return false, "sa_noticeNotAvailable"
    end
    -- (another player has just shown the outline: then it is a plain I)
    if type(spec.unload) == "table" then
        return SaUnload.commit(vehicle, how)
    end
    -- (before anything is touched, so a refused press does not take the belts off)
    local speed = vehicle.getLastSpeed ~= nil and vehicle:getLastSpeed() or 0
    if speed > SaConfig.QUICK_UNLOAD_MAX_KMH then
        SaConfig.log("%s: quick unload refused: moving at %.1f km/h (%s)", tostring(vehicle:getName()), speed,
            how or "direct call")
        return false, "sa_noticeStopFirst"
    end
    -- (a choice left from an earlier Ctrl+O is not on the screen now, so it must not decide what goes)
    spec.unloadFilter = false
    local ok, key, arg, isKey = SaUnload.press(vehicle, how)
    if not ok then
        return ok, key, arg, isKey
    end
    if spec.unload.blocked then
        return false, key, arg, isKey
    end
    ok, key, arg, isKey = SaUnload.commit(vehicle, how)
    -- (refused for another reason than something in the way: no outline is left behind that the player did not ask for)
    if not ok and type(spec.unload) == "table" and not spec.unload.blocked then
        SaUnload.cancel(vehicle, how)
    end
    return ok, key, arg, isKey
end

-- Whether the always-there I has to stay away: I is the game's tip key, and two vehicles in one train on one key can
-- cost both of them the key (Vehicle:addActionEvent). So while anything in the train can tip with it, our I is only
-- there with an outline shown, or while our trailer is the selected one (then the game gives it the key).
-- Returns the vehicle that wants the key, or nil. (As SaAdjust.keyClash.) [read 2026-12-31]
function SaUnload.quickKeyClash(vehicle)
    local selected = vehicle.getIsSelected ~= nil and vehicle:getIsSelected()
    local root = vehicle:getRootVehicle()
    for _, member in pairs(root.getChildVehicles ~= nil and root:getChildVehicles() or { root }) do
        if (member == vehicle or not selected) and member.getCanToggleDischargeToObject ~= nil
            and member:getCanToggleDischargeToObject() then
            return member
        end
    end
    return nil
end

-- After an unload: the outline goes, pickup off (Surfin: the player switches it back on with B if they want to load
-- again), one summary line.
function SaUnload.finish(vehicle, count, pallets, bales, staying, cameDown, placeName, how)
    local spec = SaSpec.get(vehicle)
    spec.unload = false
    spec.stack = false
    local pickupWas = spec.pickup
    if spec.pickup then
        SaSpec.setPickup(vehicle, false, "unloaded")
    end
    spec.savedPickup = false
    SaConfig.log("%s: unloaded %d item(s) (%d pallet(s), %d bale(s)) at %s; %d stay on the trailer%s; pickup %s (%s)",
        tostring(vehicle:getName()), count, pallets, bales, placeName, SaHold.count(vehicle),
        cameDown > 0 and string.format(", %d of them came down onto what is left", cameDown) or "",
        pickupWas and "switched off" or "was off", how or "direct call")
    SaUnload.changed(vehicle, true)
    -- (dev build: where each one ended up, measured 3 s later, in the log - every check is read from the log)
    if SaDev ~= nil and SaDev.scheduleUnloadCheck ~= nil then
        SaDev.scheduleUnloadCheck(3000)
    end
end

-- ---------------------------------------------------------------------------------------------------------
-- What stays comes down

-- A group of things comes down: each keeps its spot (x, z) and rests on the highest of what is under it, from under
-- (rects already there: what the mod does not hold) and from its own group, lowest first. Never higher than it was.
-- A round bale lying on its side that sat in a groove and now has bales under it on one side only rolls off that
-- side's bale into the spot on the other side (where its missing partner was), as a real one would; seen 2026-12-13:
-- left with one supporter it stayed up on the trailer and fell 1 m when unloaded. It rolls only to a spot inside
-- bounds (the deck's width and length, if given) where nothing reaches above where it was; else it stays.
-- items: { object, slot, snap = { base, top, solidTop } }.
-- Returns { [object] = { base, layer, top, solidTop, dx, dz } } (dx, dz: how far it rolled along the deck, 0 if not).
-- (From our first version: settleGroup; the roll is new.)
local MAX_ROLLS = 3
local function restOn(me, placed, eps)
    local base, layer, over = 0, 1, {}
    for _, rect in ipairs(placed) do
        if me.x0 < rect.x1 - eps and me.x1 > rect.x0 + eps and me.z0 < rect.z1 - eps and me.z1 > rect.z0 + eps then
            local top = SaStack.topFor(rect, me.kind)
            if top > base then
                base = top
            end
            if (rect.layer or 1) + 1 > layer then
                layer = (rect.layer or 1) + 1
            end
            over[#over + 1] = rect
        end
    end
    return base, layer, over
end

-- Which way a lying round bale at this height rolls: the bale under it that it would roll off (its supporters are
-- all lying round bales on one side of its middle along the groove), or nil if it stays.
local function rollsOff(me, groove, height, over, eps)
    local mine = groove.dir == "x" and (me.x0 + me.x1) * 0.5 or (me.z0 + me.z1) * 0.5
    local nearest, side
    for _, rect in ipairs(over) do
        -- (a bale in a groove sits as high as its supporters' tops: the nesting step, SaStack:findGroovePosition)
        if SaStack.topFor(rect, me.kind) >= height - eps then
            if rect.groove == nil then
                return nil
            end
            local middle = groove.dir == "x" and (rect.x0 + rect.x1) * 0.5 or (rect.z0 + rect.z1) * 0.5
            local s = middle > mine + 0.05 and 1 or (middle < mine - 0.05 and -1 or 0)
            if s == 0 or (side ~= nil and s ~= side) then
                return nil
            end
            side = s
            if nearest == nil or math.abs(middle - mine) < math.abs(nearest - mine) then
                nearest = middle
            end
        end
    end
    if nearest == nil then
        return nil
    end
    return mine - nearest
end

function SaUnload.settleGroup(items, under, bounds)
    local eps = SaStack.EPS
    table.sort(items, function(a, b)
        return a.snap.base < b.snap.base
    end)
    local placed = {}
    for _, rect in ipairs(under) do
        placed[#placed + 1] = rect
    end
    local result = {}
    for _, item in ipairs(items) do
        local slot, snap = item.slot, item.snap
        local me = { x0 = slot.posX, x1 = slot.posX + slot.width, z0 = slot.posZ, z1 = slot.posZ + slot.length,
            kind = slot.kind, rough = slot.rough, groove = SaStack.slotGroove(slot) }
        local base, layer, over = restOn(me, placed, eps)
        base = math.min(base, snap.base)
        local dx, dz = 0, 0
        for _ = 1, MAX_ROLLS do
            local step = me.groove ~= nil and rollsOff(me, me.groove, base, over, eps) or nil
            if step == nil then
                break
            end
            local sx, sz = me.groove.dir == "x" and step or 0, me.groove.dir == "z" and step or 0
            local there = { x0 = me.x0 + sx, x1 = me.x1 + sx, z0 = me.z0 + sz, z1 = me.z1 + sz, kind = me.kind,
                rough = me.rough, groove = me.groove }
            local thereBase, thereLayer, thereOver = restOn(there, placed, eps)
            local inside = bounds == nil or (there.x0 >= -eps and there.z0 >= -eps and there.x1 <= bounds.width + eps
                and there.z1 <= bounds.length + eps)
            if not inside or thereBase > snap.base + eps then
                break
            end
            me, base, layer, over = there, thereBase, thereLayer, thereOver
            dx, dz = dx + sx, dz + sz
        end
        me.base, me.layer = base, layer
        me.top = base + (snap.top - snap.base)
        me.solidTop = base + (snap.solidTop - snap.base)
        placed[#placed + 1] = me
        result[item.object] = { base = base, layer = layer, top = me.top, solidTop = me.solidTop, dx = dx, dz = dz }
    end
    return result
end

-- The things still held come down onto what is left under them. Returns how many came down.
function SaUnload.settleStaying(vehicle)
    local spec = SaSpec.get(vehicle)
    local items = {}
    for object, slot in pairs(spec.held) do
        if not object.isDeleted and slot.posX ~= nil then
            local base = slot.base or 0
            items[#items + 1] = { object = object, slot = slot, snap = { base = base, top = slot.top or base,
                solidTop = SaStack.slotSolidTop(slot) or slot.top or base } }
        end
    end
    if #items == 0 then
        return 0
    end
    -- what stands on the deck without being held (strapped, put there by hand) is looked for now: the pickup's last
    -- look (spec.foreign) is gone once pickup is off, and a held thing on such a pallet must not come down into it
    local under = {}
    local foreign = SaPickup.foreignOnDeck(vehicle)
    if #foreign > 0 then
        local look = SaStack.new(spec.area.width, spec.area.length)
        look:setForeign(foreign)
        under = look.rects
        SaConfig.log("%s: %d item(s) on the deck not held by the mod: what stays may rest on them",
            tostring(vehicle:getName()), #foreign)
    end
    spec.stack = false
    local places = SaUnload.settleGroup(items, under, { width = spec.area.width, length = spec.area.length })
    local moved = 0
    for _, item in ipairs(items) do
        local place = places[item.object]
        local rolled = place ~= nil and (math.abs(place.dx) > 0.001 or math.abs(place.dz) > 0.001)
        if place ~= nil and (rolled or place.base < item.snap.base - 0.004) then
            local ok, why = SaHold.move(vehicle, item.object, place)
            if ok then
                moved = moved + 1
                if SaConfig.UNLOAD_LOG then
                    SaConfig.log("%s: %s came down from %.2f m to %.2f m above the floor (layer %d)%s",
                        tostring(vehicle:getName()), tostring(item.slot.kind), item.snap.base, place.base, place.layer,
                        rolled and string.format(", rolled %.2f m off the one bale left under it", math.abs(place.dx + place.dz)) or "")
                end
            else
                SaConfig.log("%s: %s could not come down: %s", tostring(vehicle:getName()), tostring(item.slot.kind),
                    tostring(why))
            end
        end
    end
    spec.stack = false
    return moved
end

-- ---------------------------------------------------------------------------------------------------------
-- The trailer goes away (sold, reset, deleted): nothing was moved, so only the outline is forgotten.

function SaUnload.onTrailerDelete(vehicle)
    local spec = SaSpec.get(vehicle)
    if spec ~= nil then
        spec.unload = false
    end
    SaUnload.shown[vehicle] = nil
end

-- ---------------------------------------------------------------------------------------------------------
-- Network: the place last used (0: none yet), shown, place, custom offset; the choice. Read and written in all four stream functions of SaSpec.

function SaUnload.writeStream(streamId, spec)
    streamWriteUIntN(streamId, spec.unloadPlace or 0, SaUnload.PLACE_BITS)
    local unload = spec.unload
    if streamWriteBool(streamId, type(unload) == "table") then
        streamWriteUIntN(streamId, unload.place, SaUnload.PLACE_BITS)
        streamWriteBool(streamId, unload.blocked == true)
        if streamWriteBool(streamId, type(unload.custom) == "table") then
            streamWriteFloat32(streamId, unload.custom.side)
            streamWriteFloat32(streamId, unload.custom.forward)
            streamWriteFloat32(streamId, unload.custom.turn)
        end
    end
    if streamWriteBool(streamId, spec.unloadFilter ~= false and spec.unloadFilter ~= nil) then
        streamWriteUIntN(streamId, spec.unloadFilter, 16)
    end
end

function SaUnload.readStream(streamId, spec)
    local last = streamReadUIntN(streamId, SaUnload.PLACE_BITS)
    spec.unloadPlace = SaUnload.PLACE_NAMES[last] ~= nil and last or false
    if streamReadBool(streamId) then
        local unload = { place = streamReadUIntN(streamId, SaUnload.PLACE_BITS), custom = false }
        unload.blocked = streamReadBool(streamId)
        if streamReadBool(streamId) then
            unload.custom = { side = streamReadFloat32(streamId), forward = streamReadFloat32(streamId),
                turn = streamReadFloat32(streamId) }
        end
        spec.unload = unload
    else
        spec.unload = false
    end
    if streamReadBool(streamId) then
        spec.unloadFilter = streamReadUIntN(streamId, 16)
    else
        spec.unloadFilter = false
    end
end

-- ---------------------------------------------------------------------------------------------------------
-- Drawing the outline (any machine with a screen; the mod listener calls drawAll every frame)

local function drawRect(node, area, r, g, b)
    local corners = {}
    for i, p in ipairs({ { -1, -1 }, { 1, -1 }, { 1, 1 }, { -1, 1 } }) do
        local x, y, z = localToWorld(node, area.x + p[1] * area.width * 0.5, area.y + 0.05, area.z + p[2] * area.length * 0.5)
        corners[i] = { x, y, z }
    end
    for i = 1, 4 do
        local a, c = corners[i], corners[i % 4 + 1]
        drawDebugLine(a[1], a[2], a[3], r, g, b, c[1], c[2], c[3], r, g, b)
    end
    -- the diagonals, so the place is easy to see on the ground
    drawDebugLine(corners[1][1], corners[1][2], corners[1][3], r, g, b, corners[3][1], corners[3][2], corners[3][3], r, g, b)
    drawDebugLine(corners[2][1], corners[2][2], corners[2][3], r, g, b, corners[4][1], corners[4][2], corners[4][3], r, g, b)
end

function SaUnload.draw(vehicle)
    local spec = SaSpec.get(vehicle)
    local unload = spec ~= nil and spec.unload or false
    if type(unload) ~= "table" or not spec.area or vehicle.rootNode == nil or not entityExists(vehicle.rootNode) then
        return
    end
    local r, g, b = 0, 1, 0
    if unload.blocked then
        r, g, b = 1, 0, 0
    end
    if unload.place == SaUnload.PLACE_DECK then
        drawRect(vehicle.rootNode, spec.area, r, g, b)
        return
    end
    -- (the place in the world is worked out again every DRAW_REFRESH_MS, not every frame: five rays each time)
    local cache = unload.drawCache
    if cache == nil or g_time - cache.time > SaUnload.DRAW_REFRESH_MS or cache.place ~= unload.place then
        local x, y, z, yaw = SaUnload.placePose(vehicle, unload.place, unload.custom)
        cache = { time = g_time, place = unload.place, x = x, y = y, z = z, yaw = yaw }
        unload.drawCache = cache
    end
    if cache.x == nil then
        return
    end
    local node = SaUnload.drawNode
    if node == nil or not entityExists(node) then
        node = createTransformGroup("saUnloadDraw")
        link(getRootNode(), node)
        SaUnload.drawNode = node
    end
    setWorldTranslation(node, cache.x, cache.y, cache.z)
    setWorldRotation(node, 0, cache.yaw, 0)
    drawRect(node, spec.area, r, g, b)
end

function SaUnload.drawAll()
    for vehicle in pairs(SaUnload.shown) do
        if vehicle.isDeleted or not SaUnload.isShown(vehicle) then
            SaUnload.shown[vehicle] = nil
        else
            SaUnload.draw(vehicle)
        end
    end
end

-- ---------------------------------------------------------------------------------------------------------
-- Cancel on X, shared with the trailer's own fold key (from our first version)
--
-- X (IMPLEMENT_EXTRA2) cancels, as on the base game's bale loader. Many trailers fold with X too (Foldable, whose
-- default fold key is IMPLEMENT_EXTRA2; the Kögel lowers its side panels with it). The game lets only one event work
-- per key on a vehicle, so the mod does not register a second one there: it shares the trailer's own fold event. While
-- an outline is shown on that trailer, its X cancels and the F1 help says so; the rest of the time it folds as always.
-- This wraps Foldable.actionEventFold (what the fold key calls) and Foldable.updateActionEventFold (what sets its text).
-- A trailer without a fold on X gets the mod's own X event, only while an outline is shown (SaSpec).
-- The fold key usually needs the engine running (Foldable registers it as a powered event), so on such a trailer X
-- cancels only then.

-- Whether this trailer folds with X: its fold event exists and is on IMPLEMENT_EXTRA2.
function SaUnload.foldsWithX(vehicle)
    local spec = vehicle ~= nil and vehicle.spec_foldable or nil
    return spec ~= nil and spec.foldInputButton == InputAction.IMPLEMENT_EXTRA2 and spec.actionEvents ~= nil
        and spec.actionEvents[spec.foldInputButton] ~= nil
end

-- Whether the trailer's X is to cancel right now.
function SaUnload.foldKeyCancels(vehicle)
    return SaConfig.FOLD_KEY_CANCELS == true and SaSpec.get(vehicle) ~= nil
        and (SaUnload.isShown(vehicle) or SaAdjust.isOn(vehicle)) and SaUnload.foldsWithX(vehicle)
end

function SaUnload.cancelFromFoldKey(vehicle)
    SaConfig.log("cancel key (X, the fold key) on %s", tostring(vehicle:getName()))
    if SaAdjust.isOn(vehicle) then
        SaAdjust.cancel("key")
        return
    end
    SaActionEvent.send(vehicle, SaActionEvent.CANCEL)
end

function SaUnload.foldKeyCancelText(vehicle)
    local spec = vehicle.spec_foldable
    local event = spec.actionEvents[spec.foldInputButton]
    if event ~= nil then
        g_inputBinding:setActionEventText(event.actionEventId,
            SaSpec.text(SaAdjust.isOn(vehicle) and "sa_adjustKeyCancel" or "sa_unloadCancel"))
        g_inputBinding:setActionEventActive(event.actionEventId, true)
    end
end

-- The wraps, put on once (the originals are kept on SaUnload, which a saReload keeps); they look SaUnload up when
-- called, so a saReload picks up changes. Foldable.actionEventFold is handed to the game when a trailer's keys are
-- registered, so this must run before any trailer is loaded (it does: the mod's scripts load before the map).
-- (whether the wraps are on: logged when the map loads and by saStatus - without them a trailer that folds with X
-- has no cancel key)
if Foldable ~= nil and SaUnload.origActionEventFold == nil then
    SaUnload.origActionEventFold = Foldable.actionEventFold
    SaUnload.origUpdateActionEventFold = Foldable.updateActionEventFold
    Foldable.actionEventFold = function(self, ...)
        if SaUnload.foldKeyCancels ~= nil and SaUnload.foldKeyCancels(self) then
            return SaUnload.cancelFromFoldKey(self)
        end
        return SaUnload.origActionEventFold(self, ...)
    end
    Foldable.updateActionEventFold = function(self, ...)
        if SaUnload.foldKeyCancels ~= nil and SaUnload.foldKeyCancels(self) then
            return SaUnload.foldKeyCancelText(self)
        end
        return SaUnload.origUpdateActionEventFold(self, ...)
    end
end
SaUnload.wrapsInstalled = SaUnload.origActionEventFold ~= nil
