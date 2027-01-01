-- Simple Autoload: holding a load object on a trailer, and letting it go (BUILD_PLAN 5.3, 5.7 point 2, D11).
--
-- How a thing is held: under a "level" - an empty node (a transform group) linked under the trailer's root node, one
-- for each height the load stands at. A held thing is linked under its level, so it moves with the trailer, and the
-- level is what the mouse plan for step 7 would have moved (not chosen: step 7 unloads to a place, SaUnload).
--
-- Two ways of holding (SaHold.howFor picks one):
--   HOW_KINEMATIC  one physics part (pallets, bales): the game's own mountKinematic, as our first version did [proven].
--   HOW_PARTS      more than one part (a big bag: the bag and its lifting loops, joined by a springy joint). D11
--                  option 1, Surfin 2026-11-29: the first part is held still under the level like a pallet, the other
--                  parts stay loose on the object's own joint, so the loops swing a little. The base game's
--                  mountKinematic must never be used for this: it takes the first part out of physics on its own,
--                  which destroys the inner joint for good (the stretch of our first version). Here the whole object goes
--                  out of physics and back in the vehicle's own way (Vehicle:removeFromPhysics / addToPhysics),
--                  which rebuilds the joint. [read 2026-11-29, Vehicle.lua; to be proven by step 2 check 6]
--
-- Who does what (BUILD_PLAN 5.3): the server holds and lets go (SaHold.hold, SaHold.release) and tells every other
-- player with SaHoldEvent. A player's machine only ever links and unlinks in SaHold.applyOnClient, which is called
-- by SaHoldEvent and by the trailer's join stream, nowhere else (D8: if multiplayer needs rework at step 10a, it is
-- in that one function).
--
-- From our first version (by name): getLevel, rescueFromLevel, deleteLevelNode, setTrainCollision,
-- holdPallet (now SaHold.hold), cleanupSlot, releasePallet (now SaHold.releaseSlot).
-- Step 4 (the second half of this file): loading - where a thing goes (SaStack), holding it there, and keeping the
-- list right (prune, the delete listener, the physics overrides). From our first version: prefersTurn, stackOf, findSlot,
-- mountPallet (now SaHold.load), pruneMounted (now SaHold.prune), countMounted (now SaHold.count); deleteState is
-- SaHold.onTrailerDelete (step 2).
-- Step 6: a held bale is out of the game's own saving while held (SaLoadObject.setHeldSaving in hold and cleanupSlot)
-- and the trailer saves it (SaSave). Step 7: placeLoose (an unloaded thing put at its spot) and move (a thing that
-- stays comes down).

SaHold = SaHold or {}

SaHold.HOW_KINEMATIC = 1
SaHold.HOW_PARTS = 2
SaHold.HOW_NAMES = { [1] = "kinematic", [2] = "parts" }

-- Two levels closer than this (metres, each axis) are the same level.
SaHold.LEVEL_MATCH = 0.004
-- A player's machine gives up on a held object it was told about but never got, after this long (ms).
SaHold.CLIENT_WAIT = 60000

local TYPE_BITS = 3
local HOW_BITS = 3

-- ---------------------------------------------------------------------------------------------------------
-- Which way an object is held

-- Which way to hold an object. A bale is always one node. A pallet with more than one physics part (a big bag) is
-- held "parts". The parts are counted here rather than asking the game's getSupportsMountKinematic: nothing in the
-- base game calls that, and Wheels changes its answer for vehicles with wheels, which says nothing about parts.
function SaHold.howFor(object)
    if not SaLoadObject.isBale(object) and SaLoadObject.partCount(object) > 1 then
        return SaHold.HOW_PARTS
    end
    return SaHold.HOW_KINEMATIC
end

-- The index in object.components of the part that is held still (the pallet's mountable part, usually 1).
function SaHold.heldPartIndex(object)
    local body = SaLoadObject.bodyOf(object)
    for index, component in ipairs(object.components or {}) do
        if component.node == body then
            return index
        end
    end
    return 1
end

-- ---------------------------------------------------------------------------------------------------------
-- Levels (from our first version: getLevel, deleteLevelNode)

-- The level whose node sits at x, y, z in the trailer's root-node frame, made if there is none. In step 4 the caller
-- works this spot out from the loading area (its corner, at the height of the layer); the level's place is sent to
-- other players as it is, so they do not need the loading area to make the same level.
function SaHold.getLevel(vehicle, x, y, z)
    local spec = SaSpec.get(vehicle)
    for _, level in ipairs(spec.levels) do
        if math.abs(level.x - x) < SaHold.LEVEL_MATCH and math.abs(level.y - y) < SaHold.LEVEL_MATCH
            and math.abs(level.z - z) < SaHold.LEVEL_MATCH then
            return level
        end
    end
    local node = createTransformGroup("saLevel")
    link(vehicle.rootNode, node)
    setTranslation(node, x, y, z)
    local level = { node = node, x = x, y = y, z = z, index = #spec.levels + 1 }
    spec.levels[#spec.levels + 1] = level
    return level
end

-- Deletes a level node, but only when nothing is linked under it any more: a node that still has a child (a thing
-- that could not be given back) is left alone, which wastes a node and loses nothing. (From our first version.)
function SaHold.deleteLevelNode(level)
    if level.node ~= nil and entityExists(level.node) then
        if getNumOfChildren(level.node) == 0 then
            delete(level.node)
            return true
        end
        SaConfig.log("a level of the load still has %d thing(s) linked under it: left in place, not deleted",
            getNumOfChildren(level.node))
        return false
    end
    return true
end

-- Every level nothing is linked under any more is deleted (after letting go).
function SaHold.deleteEmptyLevels(vehicle)
    local spec = SaSpec.get(vehicle)
    for index = #spec.levels, 1, -1 do
        local level = spec.levels[index]
        if level.node == nil or not entityExists(level.node) or getNumOfChildren(level.node) == 0 then
            SaHold.deleteLevelNode(level)
            table.remove(spec.levels, index)
        end
    end
    for index, level in ipairs(spec.levels) do
        level.index = index
    end
end

-- ---------------------------------------------------------------------------------------------------------
-- Where each part of an object goes

-- World place and turn (as a quaternion: x, y, z, qx, qy, qz, qw) for every part of an object whose held part is to
-- be at x, y, z, turned rx, ry, rz, in the frame of node. The other parts keep the offset they had from the held part
-- when the object was loaded (component.originalTranslation / originalRotation, both in the object's own frame), so
-- a big bag's loops are put exactly where they belong, whatever way they hung before, and every machine works out
-- the same places from the same numbers. A bale (one node) gets one entry.
function SaHold.partPoses(object, node, x, y, z, rx, ry, rz)
    local target = createTransformGroup("saTarget")
    link(node, target)
    setTranslation(target, x, y, z)
    setRotation(target, rx, ry, rz)
    local poses = {}
    local components = object.components
    if components == nil or #components <= 1 then
        local wx, wy, wz = getWorldTranslation(target)
        local qx, qy, qz, qw = getWorldQuaternion(target)
        poses[1] = { wx, wy, wz, qx, qy, qz, qw }
        delete(target)
        return poses
    end
    -- frame = where the object's own frame must be so that its held part lands on target: target times the inverse of
    -- the held part's original place. (The inverse, read off a helper node at that original place: where the world's
    -- origin lies, and how the world is turned, as seen from that node.)
    local held = components[SaHold.heldPartIndex(object)]
    local original = createTransformGroup("saOriginal")
    link(getRootNode(), original)
    setTranslation(original, held.originalTranslation[1], held.originalTranslation[2], held.originalTranslation[3])
    setRotation(original, held.originalRotation[1], held.originalRotation[2], held.originalRotation[3])
    local frame = createTransformGroup("saFrame")
    link(target, frame)
    setTranslation(frame, worldToLocal(original, 0, 0, 0))
    setRotation(frame, localRotationToLocal(getRootNode(), original, 0, 0, 0))
    for index, component in ipairs(components) do
        local t, r = component.originalTranslation, component.originalRotation
        local wx, wy, wz = localToWorld(frame, t[1], t[2], t[3])
        local qx, qy, qz, qw = mathEulerToQuaternion(localRotationToWorld(frame, r[1], r[2], r[3]))
        poses[index] = { wx, wy, wz, qx, qy, qz, qw }
    end
    delete(original)
    delete(target)
    return poses
end

-- ---------------------------------------------------------------------------------------------------------
-- Collision with the hitched train (from our first version: setTrainCollision)

-- Mountable:mountKinematic only switches off collision with the trailer's own part. The tractor (and anything else
-- hitched on) would still push against the held thing, so the same is done for every dynamic part of the whole
-- hitched train - against every part of the held thing (a big bag's loops too). Each pair switched off is kept in
-- slot.ignored, so switching back puts exactly those back.
function SaHold.setTrainCollision(trailer, object, slot, enabled)
    slot.ignored = slot.ignored or {}
    if enabled then
        for _, pair in ipairs(slot.ignored) do
            if entityExists(pair[1]) and entityExists(pair[2]) then
                setPairCollision(pair[1], pair[2], true)
            end
        end
        slot.ignored = {}
        return
    end
    local done = {}
    for _, pair in ipairs(slot.ignored) do
        done[tostring(pair[1]) .. ":" .. tostring(pair[2])] = true
    end
    local root = trailer.getRootVehicle ~= nil and trailer:getRootVehicle() or trailer
    local children = root.getChildVehicles ~= nil and root:getChildVehicles() or { root }
    for _, part in ipairs(SaLoadObject.componentsOf(object)) do
        local partNode = part.node
        if partNode ~= nil and entityExists(partNode) then
            for _, vehicle in pairs(children) do
                for _, component in pairs(vehicle.components or {}) do
                    local node = component.node
                    local key = tostring(node) .. ":" .. tostring(partNode)
                    if node ~= nil and entityExists(node) and not done[key]
                        and getRigidBodyType(node) == RigidBodyType.DYNAMIC then
                        setPairCollision(node, partNode, false)
                        slot.ignored[#slot.ignored + 1] = { node, partNode }
                        done[key] = true
                    end
                end
            end
        end
    end
end

-- ---------------------------------------------------------------------------------------------------------
-- Holding several parts (D11 option 1)

-- Every part of a vehicle out of physics, linked back to the world root where it is now, and dynamic again. The
-- caller sets the mount type and puts it back in physics (Vehicle:addToPhysics, which rebuilds the inner joint).
local function partsToWorld(object)
    object:removeFromPhysics()
    for index, component in ipairs(object.components) do
        local node = component.node
        local x, y, z = getWorldTranslation(node)
        local qx, qy, qz, qw = getWorldQuaternion(node)
        link(getRootNode(), node)
        -- (Vehicle's own function, not the one Mountable puts in front of it: on a player's machine that one does
        -- nothing while the thing still counts as mounted)
        Vehicle.setWorldPositionQuaternion(object, x, y, z, qx, qy, qz, qw, index, true)
        if object.isServer then
            setRigidBodyType(node, RigidBodyType.DYNAMIC)
            component.isKinematic = false
            component.isDynamic = true
        end
    end
end

-- Server: hold a multi-part object with its held part at x, y, z, turned rx, ry, rz, in node's frame.
function SaHold.holdParts(vehicle, object, node, x, y, z, rx, ry, rz)
    object:unmountDynamic(true)
    local poses = SaHold.partPoses(object, node, x, y, z, rx, ry, rz)
    local heldIndex = SaHold.heldPartIndex(object)
    object:removeFromPhysics()
    for index, component in ipairs(object.components) do
        if index == heldIndex then
            setRigidBodyType(component.node, RigidBodyType.KINEMATIC)
            component.isKinematic = true
            component.isDynamic = false
            link(node, component.node)
        end
        local p = poses[index]
        Vehicle.setWorldPositionQuaternion(object, p[1], p[2], p[3], p[4], p[5], p[6], p[7], index, true)
    end
    -- (as Mountable:mountKinematic leaves a held pallet: the node it hangs on, and "mounted, kinematic, on this
    -- trailer". The mount type is set before going back into physics because Mountable:addToPhysics reads it.)
    object.spec_mountable.mountJointNode = node
    object:setDynamicMountType(MountableObject.MOUNT_TYPE_KINEMATIC, vehicle)
    object:addToPhysics()
end

-- Server: let a multi-part object go where it is, all parts loose and the inner joint rebuilt.
function SaHold.releaseParts(object)
    local mountObject = object:getDynamicMountObject()
    if mountObject ~= nil and mountObject.onUnmountObject ~= nil then
        mountObject:onUnmountObject(object)
    end
    object.spec_mountable.mountJointNode = nil
    partsToWorld(object)
    object:setDynamicMountType(MountableObject.MOUNT_TYPE_NONE)
    object:addToPhysics()
end

-- ---------------------------------------------------------------------------------------------------------
-- Holding and letting go (server)

-- What every held entry and every SaHoldEvent carries (BUILD_PLAN 5.7 point 3): the type and the way it is held,
-- the level's place on the trailer, and the held part's place and turn in the level's frame.
local function entryOf(object, slot, hold)
    return {
        objectId = NetworkUtil.getObjectId(object) or 0,
        hold = hold,
        type = slot.type,
        how = slot.how,
        levelX = slot.level.x, levelY = slot.level.y, levelZ = slot.level.z,
        x = slot.x, y = slot.y, z = slot.z, rx = slot.rx, ry = slot.ry, rz = slot.rz,
    }
end

-- Hold object on vehicle: its level at levelX, levelY, levelZ in the trailer's frame, the object at x, y, z turned
-- rx, ry, rz in the level's frame. Server only. Returns true, or false and why (for the log).
function SaHold.hold(vehicle, object, levelX, levelY, levelZ, x, y, z, rx, ry, rz)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not vehicle.isServer then
        return false, "only the server holds things"
    end
    local objectType = SaLoadObject.typeOf(object)
    if objectType == nil or object.isDeleted then
        return false, "not a pallet or a bale"
    end
    if spec.held[object] ~= nil then
        return false, "already held by this trailer"
    end
    local mountType = object.dynamicMountType
    if mountType == MountableObject.MOUNT_TYPE_KINEMATIC or mountType == MountableObject.MOUNT_TYPE_DEFAULT then
        return false, string.format("already held by something else (mount type %s)", tostring(mountType))
    end
    if object.getAttacherVehicle ~= nil and object:getAttacherVehicle() ~= nil then
        return false, "hooked on to a vehicle"
    end
    -- (step 8: a thing a belt ties is untied first, the game's way: held and tied at once is a frozen body)
    if SaBelts ~= nil then
        SaBelts.freeFromBelts(vehicle, object)
    end
    local how = SaHold.howFor(object)
    -- (the game's mountKinematic on a multi-part object is what wrecks a big bag: never, whatever howFor says)
    if how ~= SaHold.HOW_PARTS and SaLoadObject.partCount(object) > 1 then
        return false, string.format("%d physics parts, and howFor did not say \"parts\"", SaLoadObject.partCount(object))
    end
    local level = SaHold.getLevel(vehicle, levelX, levelY, levelZ)
    local slot = { trailer = vehicle, type = objectType, how = how, level = level,
        x = x, y = y, z = z, rx = rx, ry = ry, rz = rz, ignored = {} }
    if how == SaHold.HOW_PARTS then
        SaHold.holdParts(vehicle, object, level.node, x, y, z, rx, ry, rz)
    else
        object:mountKinematic(vehicle, level.node, x, y, z, rx, ry, rz)
    end
    SaHold.setTrainCollision(vehicle, object, slot, false)
    spec.held[object] = slot
    -- (step 6: a held bale is saved by the trailer, not by the game's item list - only while the trailer can write it,
    -- so a bale is never out of both; cleanupSlot puts it back)
    if SaSave ~= nil and SaSave.pathsRegistered() then
        SaLoadObject.setHeldSaving(object, true)
    end
    -- (step 4: a held thing that is emptied, sold or deleted frees its place at once)
    SaHold.watchDelete(vehicle, object, true)
    SaHoldEvent.sendToClients(vehicle, entryOf(object, slot, true))
    -- (step 7: U and I come with the first thing held)
    if vehicle.isClient then
        SaSpec.checkLoadKeys(vehicle)
    end
    return true
end

-- What is left to undo once a thing has stopped being held, by us or by someone else (from our first version: cleanupSlot).
-- (Step 4 added the delete listener; step 6 setHeldSaving. Step 7 needs no ghost: nothing moves while it is shown.)
function SaHold.cleanupSlot(object, slot)
    SaHold.watchDelete(slot.trailer, object, false)
    SaLoadObject.setHeldSaving(object, false)
    if not object.isDeleted then
        SaHold.setTrainCollision(slot.trailer, object, slot, true)
    end
end

-- Let a held thing go back to being loose, where it is (from our first version: releasePallet).
function SaHold.releaseSlot(object, slot)
    SaHold.cleanupSlot(object, slot)
    if not object.isDeleted and object.dynamicMountType == MountableObject.MOUNT_TYPE_KINEMATIC then
        if slot.how == SaHold.HOW_PARTS then
            SaHold.releaseParts(object)
        else
            object:unmountKinematic()
        end
    end
end

-- Let one held thing go and tell everyone. Server only. Returns true, or false and why.
function SaHold.release(vehicle, object)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not vehicle.isServer then
        return false, "only the server lets things go"
    end
    local slot = spec.held[object]
    if slot == nil then
        return false, "not held by this trailer"
    end
    SaHold.releaseSlot(object, slot)
    -- (anything of it still linked under the level - its mount type changed by someone else, say - goes back into the
    -- world now, before the level can be deleted with it; does nothing when nothing is linked)
    SaHold.rescueFromLevel(object, slot.level)
    spec.held[object] = nil
    -- (step 4: the stack is made again from what is still held, next time it is needed)
    spec.stack = false
    -- (step 5: with room again, the trailer is no longer full)
    spec.full = false
    if not object.isDeleted then
        SaHoldEvent.sendToClients(vehicle, entryOf(object, slot, false))
    end
    SaHold.deleteEmptyLevels(vehicle)
    if vehicle.isClient then
        SaSpec.checkLoadKeys(vehicle)
    end
    return true
end

-- (step 7) A thing that is loose now (just let go) put at a new place: out of physics, every part to its pose (from
-- SaHold.partPoses, so a big bag's loops go with the bag), back in. The same moves rescueFromLevel and partsToWorld
-- make. Server only.
function SaHold.placeLoose(object, poses)
    if object.isDeleted then
        return
    end
    if SaLoadObject.isBale(object) then
        local p = poses[1]
        removeFromPhysics(object.nodeId)
        object:setWorldPositionQuaternion(p[1], p[2], p[3], p[4], p[5], p[6], p[7], true)
        addToPhysics(object.nodeId)
        -- (still: it keeps no speed from the trailer, as the baler leaves a bale)
        setLinearVelocity(object.nodeId, 0, 0, 0)
        setAngularVelocity(object.nodeId, 0, 0, 0)
        return
    end
    object:removeFromPhysics()
    for index in ipairs(object.components) do
        local p = poses[index]
        if p ~= nil then
            Vehicle.setWorldPositionQuaternion(object, p[1], p[2], p[3], p[4], p[5], p[6], p[7], index, true)
        end
    end
    object:addToPhysics()
    for _, component in ipairs(object.components) do
        setLinearVelocity(component.node, 0, 0, 0)
        setAngularVelocity(component.node, 0, 0, 0)
    end
end

-- (step 7) Hold a held thing lower down on the trailer: the same spot along and across (or facts.dx, facts.dz further
-- along the deck: a bale that rolled), on the level at facts.base, with its stack facts changed to facts (base, top,
-- solidTop, layer). Let go and held again: the path every hold uses.
-- Returns true, or false and why.
function SaHold.move(vehicle, object, facts)
    local spec = SaSpec.get(vehicle)
    local slot = spec ~= nil and spec.held[object] or nil
    if slot == nil then
        return false, "not held by this trailer"
    end
    local levelX, levelY, levelZ = SaArea.levelPlace(vehicle, facts.base)
    if levelX == nil then
        return false, "no loading area"
    end
    local kept = {}
    for _, field in ipairs(SaHold.SLOT_FACTS) do
        kept[field] = slot[field]
    end
    kept.base, kept.top, kept.solidTop, kept.stackLayer = facts.base, facts.top, facts.solidTop, facts.layer
    -- dx, dz: a bale that rolls along the deck (SaUnload.settleGroup); levels are not turned, so the deck's x and z
    -- are the level's
    local dx, dz = facts.dx or 0, facts.dz or 0
    if dx ~= 0 or dz ~= 0 then
        kept.posX, kept.posZ = (kept.posX or 0) + dx, (kept.posZ or 0) + dz
    end
    local x, y, z, rx, ry, rz = slot.x + dx, slot.y, slot.z + dz, slot.rx, slot.ry, slot.rz
    local ok, why = SaHold.release(vehicle, object)
    if not ok then
        return false, why
    end
    ok, why = SaHold.hold(vehicle, object, levelX, levelY, levelZ, x, y, z, rx, ry, rz)
    if not ok then
        return false, "let go, but not held again: " .. tostring(why)
    end
    SaHold.setSlotFacts(spec.held[object], kept)
    spec.stack = false
    return true
end

-- Let go of everything a trailer holds. Server only. Returns how many were let go.
function SaHold.releaseAll(vehicle)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not vehicle.isServer or type(spec.held) ~= "table" then
        return 0
    end
    local count = 0
    for object in pairs(spec.held) do
        if SaHold.release(vehicle, object) then
            count = count + 1
        end
    end
    return count
end

-- Before a level node is deleted, anything still linked under it is put back in the world where it stands:
-- deleting the node would delete the thing with it. A thing can be linked there and not held by us when the
-- belts took it over, for one. (From our first version: rescueFromLevel, now for every part.)
function SaHold.rescueFromLevel(object, level)
    if object.isDeleted or level == nil or level.node == nil or not entityExists(level.node) then
        return
    end
    local linked = false
    for _, part in ipairs(SaLoadObject.componentsOf(object)) do
        if part.node ~= nil and entityExists(part.node) and getParent(part.node) == level.node then
            linked = true
        end
    end
    if not linked then
        return
    end
    local name = SaLoadObject.nameOf(object)
    -- a bale still held: let go the game's way (MountableObject:unmountKinematic puts it back in the world as it was)
    if SaLoadObject.isBale(object) then
        if object.dynamicMountType == MountableObject.MOUNT_TYPE_KINEMATIC then
            object:unmountKinematic()
        else
            local x, y, z = getWorldTranslation(object.nodeId)
            local qx, qy, qz, qw = getWorldQuaternion(object.nodeId)
            removeFromPhysics(object.nodeId)
            link(getRootNode(), object.nodeId)
            object:setWorldPositionQuaternion(x, y, z, qx, qy, qz, qw, true)
            addToPhysics(object.nodeId)
        end
        SaConfig.log("%s was still linked to the load: put back in the world where it stands", name)
        return
    end
    -- a pallet (any number of parts): all of it out of physics, back to the world root, dynamic, back in. (Only the
    -- server changes the mount type: on a player's machine setDynamicMountType would send it to the server.)
    if object.isServer and object.dynamicMountType == MountableObject.MOUNT_TYPE_KINEMATIC then
        object.spec_mountable.mountJointNode = nil
        partsToWorld(object)
        object:setDynamicMountType(MountableObject.MOUNT_TYPE_NONE)
    else
        partsToWorld(object)
    end
    object:addToPhysics()
    SaConfig.log("%s was still linked to the load: put back in the world where it stands", name)
end

-- The trailer is being deleted (sold, reset, or the game is closing): let go of everything, rescue anything still
-- linked under a level, delete the levels. Runs on every machine. (Old: SA.removeTrailer, step 2 part.)
function SaHold.onTrailerDelete(vehicle)
    local spec = SaSpec.get(vehicle)
    if spec == nil or type(spec.held) ~= "table" then -- (no table: deleted before onLoad, see SaSpec:onDelete)
        return
    end
    if vehicle.isServer then
        SaHold.releaseAll(vehicle)
    end
    for object, slot in pairs(spec.held) do
        SaHold.rescueFromLevel(object, slot.level)
    end
    spec.held = {}
    for _, level in ipairs(spec.levels) do
        SaHold.deleteLevelNode(level)
    end
    spec.levels = {}
    spec.clientPending = {}
end

-- ---------------------------------------------------------------------------------------------------------
-- A player's machine (BUILD_PLAN 5.3, D8). Written now, tested at step 10a.

-- An object is ready on a player's machine when it exists there and has finished loading.
local function readyOnClient(object)
    if object == nil or object.isDeleted then
        return false
    end
    if object.getIsSynchronized ~= nil and not object:getIsSynchronized() then
        return false
    end
    return SaLoadObject.nodeOf(object) ~= nil
end

-- The only place a player's machine links or unlinks a held object. entry: see entryOf. On the server (a host
-- player included) it does nothing: the server did the work itself in SaHold.hold / SaHold.release.
-- An object this machine does not have yet (still loading, or a player joining) waits in spec.clientPending and is
-- tried again from onUpdate (SaHold.updateClient).
function SaHold.applyOnClient(vehicle, entry)
    local spec = SaSpec.get(vehicle)
    if spec == nil or vehicle.isServer then
        return
    end
    -- (a newer message about the same object replaces one still waiting)
    for index = #spec.clientPending, 1, -1 do
        if spec.clientPending[index].objectId == entry.objectId then
            table.remove(spec.clientPending, index)
        end
    end
    local object = NetworkUtil.getObject(entry.objectId)
    if not readyOnClient(object) or vehicle.rootNode == nil then
        if entry.hold then
            entry.waitedSince = entry.waitedSince or g_time
            spec.clientPending[#spec.clientPending + 1] = entry
            vehicle:raiseActive()
        end
        return
    end
    if entry.hold then
        local level = SaHold.getLevel(vehicle, entry.levelX, entry.levelY, entry.levelZ)
        if entry.type == SaLoadObject.TYPE_BALE then
            -- (a bale's mount type is not sent by the game, and a bale moves itself to the server's position every
            -- frame unless it counts as mounted here: MountableObject:mountKinematic links it and makes it count)
            object:mountKinematic(vehicle, level.node, entry.x, entry.y, entry.z, entry.rx, entry.ry, entry.rz)
        else
            -- a pallet, any number of parts: linked by hand. The game's mountKinematic places a pallet through
            -- setWorldPositionQuaternion, which does nothing on a player's machine once the mount type the server
            -- sent has arrived (BUILD_PLAN 5.3, "expected hazard"). Every part is linked, so a big bag's loops ride
            -- along here at rest (they swing only on the server).
            local poses = SaHold.partPoses(object, level.node, entry.x, entry.y, entry.z, entry.rx, entry.ry, entry.rz)
            for index, component in ipairs(object.components) do
                local p = poses[index]
                removeFromPhysics(component.node)
                link(level.node, component.node)
                setWorldTranslation(component.node, p[1], p[2], p[3])
                setWorldQuaternion(component.node, p[4], p[5], p[6], p[7])
                addToPhysics(component.node)
            end
        end
        spec.held[object] = { trailer = vehicle, type = entry.type, how = entry.how, level = level,
            x = entry.x, y = entry.y, z = entry.z, rx = entry.rx, ry = entry.ry, rz = entry.rz, ignored = {} }
        if SaBelts ~= nil then
            SaBelts.forgetOnClient(vehicle, object)
        end
    else
        if entry.type == SaLoadObject.TYPE_BALE then
            if object.dynamicMountType == MountableObject.MOUNT_TYPE_KINEMATIC then
                object:unmountKinematic()
            end
        else
            for index, component in ipairs(object.components) do
                local node = component.node
                if getParent(node) ~= getRootNode() then
                    local x, y, z = getWorldTranslation(node)
                    local qx, qy, qz, qw = getWorldQuaternion(node)
                    removeFromPhysics(node)
                    link(getRootNode(), node)
                    Vehicle.setWorldPositionQuaternion(object, x, y, z, qx, qy, qz, qw, index, true)
                    addToPhysics(node)
                end
            end
        end
        spec.held[object] = nil
        SaHold.deleteEmptyLevels(vehicle)
    end
    -- (step 7: U and I come and go with the load)
    SaSpec.checkLoadKeys(vehicle)
end

-- A player's machine, every frame the trailer is active: try the held objects still waiting.
function SaHold.updateClient(vehicle)
    local spec = SaSpec.get(vehicle)
    if spec == nil or vehicle.isServer or #spec.clientPending == 0 then
        return
    end
    local waiting = spec.clientPending
    spec.clientPending = {}
    for _, entry in ipairs(waiting) do
        if g_time - (entry.waitedSince or g_time) > SaHold.CLIENT_WAIT then
            SaConfig.log("%s: a held object (network id %d) never arrived on this machine; given up",
                tostring(vehicle:getName()), entry.objectId)
        else
            SaHold.applyOnClient(vehicle, entry)
        end
    end
    -- (all there now: belts that closed before the load was in place are drawn again)
    if #spec.clientPending == 0 and SaBelts ~= nil then
        SaBelts.queueRedraw(vehicle)
    end
end

-- ---------------------------------------------------------------------------------------------------------
-- Writing and reading one entry: the same for SaHoldEvent and the join stream, so both say the same thing

function SaHold.writeEntry(streamId, entry)
    NetworkUtil.writeNodeObjectId(streamId, entry.objectId)
    if streamWriteBool(streamId, entry.hold) then
        streamWriteUIntN(streamId, entry.type, TYPE_BITS)
        streamWriteUIntN(streamId, entry.how, HOW_BITS)
        streamWriteFloat32(streamId, entry.levelX)
        streamWriteFloat32(streamId, entry.levelY)
        streamWriteFloat32(streamId, entry.levelZ)
        streamWriteFloat32(streamId, entry.x)
        streamWriteFloat32(streamId, entry.y)
        streamWriteFloat32(streamId, entry.z)
        streamWriteFloat32(streamId, entry.rx)
        streamWriteFloat32(streamId, entry.ry)
        streamWriteFloat32(streamId, entry.rz)
    else
        streamWriteUIntN(streamId, entry.type, TYPE_BITS)
    end
end

function SaHold.readEntry(streamId)
    local entry = { objectId = NetworkUtil.readNodeObjectId(streamId) }
    entry.hold = streamReadBool(streamId)
    entry.type = streamReadUIntN(streamId, TYPE_BITS)
    if entry.hold then
        entry.how = streamReadUIntN(streamId, HOW_BITS)
        entry.levelX = streamReadFloat32(streamId)
        entry.levelY = streamReadFloat32(streamId)
        entry.levelZ = streamReadFloat32(streamId)
        entry.x = streamReadFloat32(streamId)
        entry.y = streamReadFloat32(streamId)
        entry.z = streamReadFloat32(streamId)
        entry.rx = streamReadFloat32(streamId)
        entry.ry = streamReadFloat32(streamId)
        entry.rz = streamReadFloat32(streamId)
    end
    return entry
end

-- The trailer's join stream (SaSpec:onWriteStream / onReadStream): the full held list for a player who joins.
function SaHold.writeHeldStream(vehicle, streamId)
    local spec = SaSpec.get(vehicle)
    local entries = {}
    for object, slot in pairs(spec.held) do
        if not object.isDeleted then
            entries[#entries + 1] = entryOf(object, slot, true)
        end
    end
    streamWriteUInt16(streamId, #entries)
    for _, entry in ipairs(entries) do
        SaHold.writeEntry(streamId, entry)
    end
end

-- (The objects may not exist on this machine yet while the trailer is read, so every entry waits in
-- clientPending and is applied from onUpdate.)
function SaHold.readHeldStream(vehicle, streamId)
    local spec = SaSpec.get(vehicle)
    local count = streamReadUInt16(streamId)
    for _ = 1, count do
        local entry = SaHold.readEntry(streamId)
        entry.waitedSince = g_time
        spec.clientPending[#spec.clientPending + 1] = entry
    end
    if count > 0 then
        vehicle:raiseActive()
    end
end

-- =========================================================================================================
-- Step 4: loading. Server only, except the four read-only answers (count, list, hasBales, isEmpty).
-- =========================================================================================================

-- ---------------------------------------------------------------------------------------------------------
-- A held thing that is deleted (emptied, sold, or a bale wrapped into something else) frees its place at once.
-- New, from the base game's AutoLoader [read 2026-12-07]: Object:addDeleteListener(listenerObject, callback), and
-- Object:delete calls callback(listenerObject, deletedObject) for each. For a pallet and for a bale that call comes
-- last, after its nodes are gone and isDeleted is true, so the place is only freed here; nothing of the object is
-- touched.

-- (One function that survives saReload, so removeDeleteListener finds the same one that was added; it looks the real
-- work up when it is called.)
SaHold.deleteListener = SaHold.deleteListener or function(vehicle, object)
    SaHold.onHeldDeleted(vehicle, object)
end

function SaHold.watchDelete(vehicle, object, on)
    if vehicle == nil or object == nil or not vehicle.isServer or object.addDeleteListener == nil then
        return
    end
    if on then
        object:addDeleteListener(vehicle, SaHold.deleteListener)
    else
        object:removeDeleteListener(vehicle, SaHold.deleteListener)
    end
end

function SaHold.onHeldDeleted(vehicle, object)
    local spec = SaSpec.get(vehicle)
    if spec == nil or type(spec.held) ~= "table" or spec.held[object] == nil then
        return
    end
    local slot = spec.held[object]
    spec.held[object] = nil
    spec.stack = false
    -- (its pairs no longer exist; the level it stood on is removed when nothing else is under it)
    slot.ignored = {}
    if not vehicle.isDeleted then
        SaHold.deleteEmptyLevels(vehicle)
        if SaBelts ~= nil then
            SaBelts.queueRedraw(vehicle)
        end
    end
    SaConfig.log("%s: %s was deleted while held (emptied, sold or removed): its place is free (%d still held)",
        tostring(vehicle:getName()), tostring(slot.kind or SaLoadObject.TYPE_NAMES[slot.type] or "a thing"),
        SaHold.count(vehicle))
end

-- ---------------------------------------------------------------------------------------------------------
-- Answers (any machine)

function SaHold.count(vehicle)
    local spec = SaSpec.get(vehicle)
    local count = 0
    for object in pairs(spec ~= nil and type(spec.held) == "table" and spec.held or {}) do
        if not object.isDeleted then
            count = count + 1
        end
    end
    return count
end

function SaHold.list(vehicle)
    local spec = SaSpec.get(vehicle)
    local list = {}
    for object in pairs(spec ~= nil and type(spec.held) == "table" and spec.held or {}) do
        if not object.isDeleted then
            list[#list + 1] = object
        end
    end
    return list
end

function SaHold.hasBales(vehicle)
    for _, object in ipairs(SaHold.list(vehicle)) do
        if SaLoadObject.isBale(object) then
            return true
        end
    end
    return false
end

-- ---------------------------------------------------------------------------------------------------------
-- Before loading

-- Whether the trailer stands upright enough to load: its main part's up axis more than half up. (New, the test in the
-- base game's AutoLoader:getIsAutoLoadingAllowed [read 2026-12-07], so nothing is loaded onto a trailer on its side.)
function SaHold.isUpright(vehicle)
    local node = vehicle.components ~= nil and vehicle.components[1] ~= nil and vehicle.components[1].node or vehicle.rootNode
    if node == nil or not entityExists(node) then
        return false
    end
    local _, y1, _ = getWorldTranslation(node)
    local _, y2, _ = localToWorld(node, 0, 1, 0)
    return y2 - y1 >= 0.5
end

-- How round bales go on this trailer: on end (true) or on their side (false). Set per trailer by the orientation
-- key (step 5); starts as SaConfig.ROUND_BALES_ON_END. (From our first version: roundOnEndFor.)
function SaHold.roundOnEndFor(vehicle)
    local spec = SaSpec.get(vehicle)
    if spec == nil then
        return SaConfig.ROUND_BALES_ON_END == true
    end
    return spec.roundOnEnd == true
end

-- Whether a thing fits more of itself on the deck turned a quarter turn: how many fit in rows across and along the
-- deck each way round. A tie keeps it the way it lies (no turn). (From our first version.)
function SaHold.prefersTurn(area, size)
    local function capacity(across, along)
        if across <= 0 or along <= 0 then
            return 0
        end
        return math.floor(area.width / across) * math.floor(area.length / along)
    end
    return capacity(size.length, size.width) > capacity(size.width, size.length)
end

-- The trailer's load as a SaStack, made from the held things' places the first time it is needed (and again after
-- anything was let go or the area's size changed). A thing held without a place in the stack (saHoldTest) is left
-- out; it is counted in spec.stack.unplaced so saLoad can say so. (From our first version: stackOf.)
function SaHold.stackOf(vehicle)
    local spec = SaSpec.get(vehicle)
    local area = spec.area
    local stack = spec.stack
    if not stack or stack.width ~= area.width or stack.length ~= area.length then
        stack = SaStack.new(area.width, area.length)
        stack.unplaced = 0
        for object, slot in pairs(spec.held) do
            if slot.posX ~= nil then
                stack:add(slot.posX, slot.posZ, slot.width, slot.length, slot.base or 0, slot.top or 0,
                    slot.kind, slot.rough, slot.stackLayer, SaStack.slotSolidTop(slot), SaStack.slotGroove(slot))
            elseif not object.isDeleted then
                stack.unplaced = stack.unplaced + 1
            end
        end
        -- (step 5: what the pickup last saw on the deck without holding it keeps its room in the new stack)
        if type(spec.foreign) == "table" and #spec.foreign > 0 then
            stack:setForeign(spec.foreign)
        end
        spec.stack = stack
    end
    return stack
end

-- Where a thing goes: the lowest spot where it fits on what is already loaded (see SaStack). Both ways round are
-- tried (the one that fits more of them on the deck first, see prefersTurn) and the lower spot wins, the nearer to
-- the start of the deck among equals. Returns posX, posZ (its corner in the loading area's coordinates), its base
-- height above the deck, its stack step, whether it is turned a quarter turn, how high it reaches, its layer, and
-- whether it is odd-shaped; or nil when there is no room.
-- keepOffDeck: an odd-shaped pallet must not go on the deck (flat ones are about that should go under it).
-- maxHeight: leave nil for the area's load height (a larger one only asks whether the load height is what stops it).
-- (From our first version: findSlot.)
function SaHold.findSlot(vehicle, object, keepOffDeck, maxHeight, onEnd)
    local spec = SaSpec.get(vehicle)
    local area = spec.area
    local size = SaLoadObject.sizeOf(object, onEnd)
    local step = SaLoadObject.stackStepFor(object, onEnd)
    local stack = SaHold.stackOf(vehicle)
    local height = size.height or 0
    local kind = SaLoadObject.kindOf(object, onEnd)
    local rough = SaLoadObject.shapeOf(object, onEnd) == "odd"
    local first = SaHold.prefersTurn(area, size)
    -- a round bale lying on its side goes in a groove between two below it, never straight on top
    local lying = SaLoadObject.isBale(object) and object.isRoundbale and not SaLoadObject.standsOnEnd(object, onEnd)
    local best
    local function consider(x, z, base, layer, turned)
        -- the lower layer wins, then the lower base, then the nearer to the start of the deck (the better way round
        -- was tried first)
        if x ~= nil and (best == nil or layer < best.layer or (layer == best.layer and (base < best.base - 0.01
            or (math.abs(base - best.base) <= 0.01 and z < best.z - 0.01)))) then
            best = { x = x, z = z, base = base, layer = layer, turned = turned }
        end
    end
    -- lying round bales all lie the same way, their axis across the trailer (always turned: round faces to the sides),
    -- in rows one after another along the deck, each layer in the grooves between the rows below, so from the side the
    -- load is a pyramid (Surfin's picture, 2026-11-11). The same way for every size, so the grooves line up.
    local ways = lying and { true } or { first, not first }
    local limit = maxHeight or area.height or SaConfig.LOAD_HEIGHT
    if lying and maxHeight == nil then
        -- a round bale lying in a groove may stick out over the load height by up to ROUND_OVERHANG of its diameter
        limit = limit + SaConfig.ROUND_OVERHANG * height
    end
    for _, turned in ipairs(ways) do
        local width, length = turned and size.length or size.width, turned and size.width or size.length
        local x, z, base, layer = stack:findRowPosition(width, length, height, limit, SaConfig.HEIGHT_TOLERANCE,
            kind, rough, keepOffDeck, lying)
        consider(x, z, base, layer, turned)
        if lying then
            -- (its neighbours sit across its axis: along x when its axis runs along the trailer, along z when turned)
            x, z, base, layer = stack:findGroovePosition(width, length, height, limit, kind, turned and "z" or "x", height)
            consider(x, z, base, layer, turned)
        end
    end
    if best == nil then
        return nil
    end
    return best.x, best.z, best.base, step, best.turned, best.base + height, best.layer, rough
end

-- ---------------------------------------------------------------------------------------------------------
-- Loading one thing

-- Load one thing onto the trailer: find its place, hold it there, note its place in the stack. Server only.
-- Returns true, or false and why (for the log). keepOffDeck as in findSlot. (From our first version: mountPallet.)
function SaHold.load(vehicle, object, keepOffDeck)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not vehicle.isServer then
        return false, "only the server loads"
    end
    if not spec.available or not spec.area then
        return false, "no loading area on this trailer"
    end
    if not SaHold.isUpright(vehicle) then
        return false, "the trailer is not upright"
    end
    local free, why = SaLoadObject.isFreeFor(object, vehicle)
    if not free then
        return false, why
    end
    local onEnd = SaHold.roundOnEndFor(vehicle)
    SaHold.prune(vehicle)
    local posX, posZ, base, step, turned, _, stackLayer, rough = SaHold.findSlot(vehicle, object, keepOffDeck, nil, onEnd)
    if posX == nil then
        -- would it fit with no height limit? Then the load height is what stops it, so say so
        if SaHold.findSlot(vehicle, object, keepOffDeck, 1000, onEnd) ~= nil then
            return false, string.format("the load height is reached (%.2f m above the floor; Ctrl+B raises it)",
                spec.area.height or 0)
        end
        return false, keepOffDeck and "no room on top of the flat ones for this odd-shaped one" or "no room for this one"
    end
    local size = SaLoadObject.sizeOf(object, onEnd)
    -- The size offsets place the thing's box against its node: the box's middle is widthOffset and lengthOffset away
    -- sideways, and its bottom is heightOffset above the node (a bale: no offsets, and its node is its middle, so
    -- heightOffset is minus half its height). So the node goes at the level's height, less the bottom offset.
    -- Turned a quarter turn about the up axis, the box's width lies along the deck and its length across it, and the
    -- offset vector turns with it: (widthOffset, lengthOffset) becomes (lengthOffset, -widthOffset). (From our first version.)
    -- A big bag (D11): the size box is in its root frame, and its root is its held part (the bag, component 1, in
    -- data/objects/bigBag/bigBag.xml), so the same numbers place it.
    local widthOffset, lengthOffset = size.widthOffset or 0, size.lengthOffset or 0
    local width, length = size.width, size.length
    local x, z
    if turned then
        width, length = size.length, size.width
        x = posX + width * 0.5 - lengthOffset
        z = posZ + length * 0.5 + widthOffset
    else
        x = posX + width * 0.5 - widthOffset
        z = posZ + length * 0.5 - lengthOffset
    end
    local y = -(size.heightOffset or 0)
    local roll = SaLoadObject.standsOnEnd(object, onEnd) and SaConfig.ROUND_END_TURN or 0
    local yaw = turned and (math.pi * 0.5) or 0
    local levelX, levelY, levelZ = SaArea.levelPlace(vehicle, base)
    local ok, holdWhy = SaHold.hold(vehicle, object, levelX, levelY, levelZ, x, y, z, roll, yaw, 0)
    if not ok then
        return false, holdWhy
    end
    -- the stacking facts go on the slot hold made (what stackOf makes the stack again from)
    local slot = spec.held[object]
    local height = size.height or 0
    local top, solidTop = base + step, base + height + SaStack.GAP
    local closed = SaLoadObject.partCount(object) > 1
    if closed then
        -- nothing goes on a thing with loose parts (SaConfig.CLOSED_TOP)
        top, solidTop = base + SaConfig.CLOSED_TOP, base + SaConfig.CLOSED_TOP
    end
    SaHold.setSlotFacts(slot, { posX = posX, posZ = posZ, width = width, length = length, base = base, top = top,
        solidTop = solidTop, height = height, kind = SaLoadObject.kindOf(object, onEnd), rough = rough,
        stackLayer = stackLayer })
    SaHold.stackOf(vehicle):add(posX, posZ, width, length, base, top, slot.kind, rough, stackLayer, solidTop,
        SaStack.slotGroove(slot))
    if SaConfig.LOAD_LOG then
        SaConfig.log("%s: loaded %s%s%s: layer %d, %.2f m above the floor, x %.2f z %.2f (%.2f x %.2f m)%s, how %s (%d on the trailer)",
            tostring(vehicle:getName()), slot.kind, rough and " (odd-shaped)" or "", closed and " (nothing on top)" or "",
            stackLayer, base, posX, posZ, width, length, turned and ", turned" or "", SaHold.HOW_NAMES[slot.how] or "?",
            SaHold.count(vehicle))
    end
    return true
end

-- A held thing's place in the stack, put on its slot: by load, and by SaSave when a load is held again after loading
-- the savegame (step 6). The same eleven fields both ways, so stackOf makes the same stack from either.
SaHold.SLOT_FACTS = { "posX", "posZ", "width", "length", "base", "top", "solidTop", "height", "kind", "rough", "stackLayer" }

function SaHold.setSlotFacts(slot, facts)
    for _, field in ipairs(SaHold.SLOT_FACTS) do
        slot[field] = facts[field]
    end
    slot.rough = slot.rough == true
end

-- Load the next thing from candidates (a list of pallets and bales near the trailer, already free for it): the
-- choice a person loading by hand would make. Things are looked at as groups (one kind each) and loading sticks to a
-- group: the kind being loaded goes first for as long as any of it fits. When it has to choose a new one it takes the
-- biggest group (the stack of 12, not the single pallet that happens to be first), the first-listed among equals.
-- Within a kind the same goes for the fill type, so the same contents end up together. Flat things go first and
-- odd-shaped ones last, so they end up on top: in a first pass an odd-shaped one only goes on top of something while
-- flat ones are about; if nothing at all could be loaded that way, a second pass lets it on the deck too.
-- Returns true and the thing loaded, or false, nil and the reasons (one per kind tried).
-- (From our first version: the choosing part of the old pickup loop in SA.updateTrailer. It is here, not in SaPickup (step 5),
-- because saLoad needs it now; step 5's pickup calls it with the things in its trigger boxes.)
function SaHold.loadNext(vehicle, candidates)
    local spec = SaSpec.get(vehicle)
    local onEnd = SaHold.roundOnEndFor(vehicle)
    local groups, order = {}, {}
    for _, object in ipairs(candidates) do
        local key = SaLoadObject.kindOf(object, onEnd)
        local group = groups[key]
        if group == nil then
            group = { key = key, rank = #order + 1, count = 0, objects = {}, byFill = {} }
            groups[key] = group
            order[#order + 1] = group
        end
        local fillType = SaLoadObject.fillTypeOf(object) or 0
        group.count = group.count + 1
        group.objects[#group.objects + 1] = object
        group.byFill[fillType] = (group.byFill[fillType] or 0) + 1
        group.rough = SaLoadObject.shapeOf(object, onEnd) == "odd"
    end
    local flatAbout = false
    for _, group in ipairs(order) do
        if not group.rough then
            flatAbout = true
        end
    end
    local current = spec.kind or nil
    table.sort(order, function(a, b)
        if a.rough ~= b.rough then
            return not a.rough
        end
        local aCurrent, bCurrent = a.key == current, b.key == current
        if aCurrent ~= bCurrent then
            return aCurrent
        end
        if a.count ~= b.count then
            return a.count > b.count
        end
        return a.rank < b.rank
    end)
    -- the thing to take from a group: of the fill type being loaded if it is there, otherwise of the fill type that
    -- has the most things in the group; the first-listed of those
    local function objectFrom(group)
        local wanted = spec.fillType or 0
        if (group.byFill[wanted] or 0) == 0 then
            local bestCount = 0
            for fillType, count in pairs(group.byFill) do
                if count > bestCount or (count == bestCount and fillType < wanted) then
                    wanted, bestCount = fillType, count
                end
            end
        end
        for _, object in ipairs(group.objects) do
            if (SaLoadObject.fillTypeOf(object) or 0) == wanted then
                return object
            end
        end
        return group.objects[1]
    end
    local reasons = {}
    for pass = 1, 2 do
        reasons = {}
        for _, group in ipairs(order) do
            local object = objectFrom(group)
            local ok, reason = SaHold.load(vehicle, object, pass == 1 and flatAbout)
            if ok then
                spec.fillType = SaLoadObject.fillTypeOf(object) or false
                if spec.kind ~= group.key then
                    SaConfig.log("%s: now loading %s", tostring(vehicle:getName()), group.key)
                    spec.kind = group.key
                end
                return true, object
            end
            reasons[#reasons + 1] = group.key .. ": " .. tostring(reason)
        end
        if not flatAbout then
            break
        end
    end
    return false, nil, table.concat(reasons, "; ")
end

-- ---------------------------------------------------------------------------------------------------------
-- Keeping the held list right

-- A held thing that was deleted, or taken off by someone else (its mount type is no longer "kinematic": a front
-- loader grabbed it, the belts took it), is let go and its place freed. Server only. Returns how many.
-- (From our first version: pruneMounted. Each one goes through SaHold.release, so every player is told and its level is
-- removed when nothing else stands on it.)
function SaHold.prune(vehicle, quiet)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not vehicle.isServer or type(spec.held) ~= "table" then
        return 0
    end
    local gone = {}
    for object in pairs(spec.held) do
        if object.isDeleted or object.dynamicMountType ~= MountableObject.MOUNT_TYPE_KINEMATIC then
            gone[#gone + 1] = object
        end
    end
    for _, object in ipairs(gone) do
        local slot = spec.held[object]
        if not quiet then
            SaConfig.log("%s: place freed: %s on layer %d is %s (mount type %s)", tostring(vehicle:getName()),
                tostring(slot.kind or SaLoadObject.nameOf(object)), slot.stackLayer or 0,
                object.isDeleted and "deleted" or "no longer held by this mod", tostring(object.dynamicMountType))
        end
        SaHold.release(vehicle, object)
    end
    if #gone > 0 then
        spec.stack = false
    end
    return #gone
end

-- Every REFRESH_MS while the trailer holds things and is awake (SaSpec:onUpdate, server): prune, and switch off
-- collision between every held thing and any vehicle hitched on since it was held. (The old once-a-second refresh,
-- BUILD_PLAN 6a "SaHold.refreshCollisions".)
function SaHold.refresh(vehicle, dt)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not vehicle.isServer or type(spec.held) ~= "table" or next(spec.held) == nil then
        return
    end
    spec.timers.refresh = (spec.timers.refresh or 0) + dt
    if spec.timers.refresh < SaConfig.REFRESH_MS then
        return
    end
    spec.timers.refresh = 0
    SaHold.prune(vehicle)
    for object, slot in pairs(spec.held) do
        if not object.isDeleted then
            SaHold.setTrainCollision(vehicle, object, slot, false)
        end
    end
end

-- The game takes the trailer out of physics, or puts it back (SaSpec's overrides of removeFromPhysics and
-- addToPhysics): everything held goes with it, as the base game's AutoLoader does [read 2026-12-07]. A big bag's
-- object:addToPhysics rebuilds its inner joint (Vehicle:addToPhysics). Collision pairs are made again after it is
-- back (assumed lost while out of physics; setting one twice does no harm). Server only.
function SaHold.onTrailerRemoveFromPhysics(vehicle)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not vehicle.isServer or type(spec.held) ~= "table" then
        return
    end
    for object in pairs(spec.held) do
        if not object.isDeleted and object.removeFromPhysics ~= nil then
            object:removeFromPhysics()
        end
    end
end

function SaHold.onTrailerAddToPhysics(vehicle)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not vehicle.isServer or type(spec.held) ~= "table" then
        return
    end
    for object, slot in pairs(spec.held) do
        if not object.isDeleted and object.addToPhysics ~= nil then
            object:addToPhysics()
            slot.ignored = {}
            SaHold.setTrainCollision(vehicle, object, slot, false)
        end
    end
end
