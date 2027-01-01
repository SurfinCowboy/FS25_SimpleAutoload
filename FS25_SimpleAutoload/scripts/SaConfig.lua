-- Simple Autoload: every number and list that can be tuned, in one table, and the log function.
--
-- Nothing in this file asks the game anything. Other files read SaConfig.<NAME>.

-- (saReload runs this file again in a running game. "SaConfig or {}" keeps the table that is already there, so
-- other files holding on to it still see the new values written below.)
SaConfig = SaConfig or {}

-- The mod's own name and folder. The game only fills in g_currentModName and g_currentModDirectory while it loads
-- the mod's files, so the first values are kept and a reload does not overwrite them with nil.
SaConfig.MOD_NAME = SaConfig.MOD_NAME or g_currentModName
SaConfig.MOD_DIR = SaConfig.MOD_DIR or g_currentModDirectory
SaConfig.SETTINGS_DIR = SaConfig.SETTINGS_DIR or g_currentModSettingsDirectory

-- The zip's name until 0.9.3.0. The game keeps a mod's savegame entries and its settings folder under the zip's name, so
-- what was saved under the old one is read when there is nothing under the new one yet (SaSave.read, loadSettings).
SaConfig.OLD_MOD_NAME = "FS25_SimpleAutoload"

-- The old name, or nil when it is this mod's own name or the old mod is in the game too (then its things are its own).
function SaConfig.oldName()
    if SaConfig.MOD_NAME == SaConfig.OLD_MOD_NAME
        or (g_modIsLoaded ~= nil and g_modIsLoaded[SaConfig.OLD_MOD_NAME]) then
        return nil
    end
    return SaConfig.OLD_MOD_NAME
end

-- Opens one of the mod's settings files, or the one from the old name's folder while there is none yet. Files are only
-- ever written to the new folder. Returns the XML file or nil.
function SaConfig.loadSettings(xmlName, fileName)
    if SaConfig.SETTINGS_DIR == nil then
        return nil
    end
    local xmlFile = XMLFile.loadIfExists(xmlName, SaConfig.SETTINGS_DIR .. fileName)
    local oldName = SaConfig.oldName()
    if xmlFile == nil and oldName ~= nil then
        local parent = string.match(string.gsub(SaConfig.SETTINGS_DIR, "\\", "/"), "^(.*/)[^/]+/?$")
        if parent ~= nil then
            xmlFile = XMLFile.loadIfExists(xmlName, parent .. oldName .. "/" .. fileName)
            if xmlFile ~= nil then
                SaConfig.log("%s: read from the old settings folder (%s)", fileName, oldName)
            end
        end
    end
    return xmlFile
end

-- Every log line starts with this, so it can be searched for in log.txt.
SaConfig.LOG_PREFIX = "[SimpleAutoload] "

function SaConfig.log(fmt, ...)
    print(SaConfig.LOG_PREFIX .. string.format(fmt, ...))
end

-- Log each time a trailer's pickup key is made, with its F1 text (so the F1 help can be checked from the log).
-- A dev switch: off for the release (step 10).
SaConfig.KEY_LOG = true

-- ---------------------------------------------------------------------------------------------------------
-- The loading area (BUILD_PLAN step 3)

-- UAL import (a dev switch, on for players too: their UAL loading areas carry over, BUILD_PLAN 1). When on, a
-- trailer with no entry of its own in loadAreas.xml but one in UAL's settings file gets that area, and it is copied
-- into loadAreas.xml with source="ual" (so it keeps working if UAL's file goes away).
-- When off, nothing new is copied. Entries already copied stay in loadAreas.xml and are still used: an entry there
-- always wins. To see detection on such a trailer, take its entry out of loadAreas.xml (saDetect shows both anyway).
SaConfig.USE_UAL_IMPORT = true

-- How high a load may reach above the floor of a detected area, in metres (the old mod's LOAD_HEIGHT). An area from
-- UAL's file or from loadAreas.xml brings its own height.
SaConfig.LOAD_HEIGHT = 4.0

-- An area narrower or shorter than this (metres) is no area: a detection that came out that small went wrong.
SaConfig.MIN_AREA_SIZE = 0.4

-- Detection casts rays at the trailer, which only works once the trailer is in physics. A trailer loaded with the
-- savegame is measured on its second update after loading; if that finds no deck it tries again every
-- DETECT_RETRY_MS, DETECT_TRIES times in all, before it says "no loading area".
SaConfig.DETECT_TRIES = 5
SaConfig.DETECT_RETRY_MS = 500
-- A trailer still not loaded, in physics and updated after this long (ms) is measured anyway, so it stops waiting.
SaConfig.DETECT_WAIT_MS = 30000

-- ---------------------------------------------------------------------------------------------------------
-- Loading and stacking (BUILD_PLAN step 4; the old mod's numbers, carried over)

-- How much lower than a thing's resting height the surface under one of its corners (or its middle) may be, in
-- metres. More than that and it would hang over a gap, so it is not put there.
SaConfig.HEIGHT_TOLERANCE = 0.08

-- Round bales stand on end (true) or lie on their side (false) on a trailer nobody has switched (the orientation key
-- comes in step 5). A round bale's axis is its local z; standing it on end turns it a quarter about its own x.
SaConfig.ROUND_BALES_ON_END = true
SaConfig.ROUND_END_TURN = math.pi * 0.5
-- How far a round bale lying on its side may stick out over the load height, as a share of its diameter (0.2: 0.3 m
-- for a 1.5 m bale). Pallets, square bales and bales on end stay under the load height. (Surfin, 2026-11-12.)
-- (Surfin, 2026-12-16: 0.3, i.e. 0.45 m for a 1.5 m bale, so a full Kögel keeps its 4th layer with BALE_GAP 0.05.)
SaConfig.ROUND_OVERHANG = 0.3
-- Extra space, in metres, between round bales lying on their side, along the way they roll (across their axis): added
-- to SaStack.GAP between two rows on the deck, and kept clear between a bale in a groove and each of the two under it
-- (as circles). Their collision is many-sided, so held exactly touching as circles they may overlap and push apart
-- when let go (step 8, 2026-12-15/16). Only lying round bales; their flat ends side by side keep SaStack.GAP.
-- (Surfin, 2026-12-16: "more space first"; 0.05, the object spacing he plays with in UAL; test switch saBaleGap,
-- saReload resets it.)
SaConfig.BALE_GAP = 0.05

-- Pallet shapes (palletShapes.xml): a kind seen for the first time is scanned with rays straight down on a 5 x 5 grid
-- over its box. Its top counts as flat when at least SHAPE_FLAT_SHARE of the hits are within SHAPE_FLAT_BAND of the
-- highest one.
SaConfig.SHAPE_FLAT_SHARE = 0.45
SaConfig.SHAPE_FLAT_BAND = 0.08
-- Kinds known before any scan (file name -> "flat" or "odd"); a scan or saShape is only needed for others. Plain data,
-- carried over from the old mod.
SaConfig.DEFAULT_SHAPES = {
    ["barrelPallet.xml"] = "flat",
    ["Palette_Tischler_Bienenstock.xml"] = "flat",
    ["bathtubPallet.xml"] = "odd",
    ["bucketPallet.xml"] = "flat",
}

-- A thing with more than one physics part (a big bag: the bag and its loose lifting loops, D11) gets nothing stacked
-- on it: its top is made this many metres high in the stack, so no place on it is ever low enough. (Open question for
-- Surfin in BUILD_PLAN step 4: may big bags go two high?)
SaConfig.CLOSED_TOP = 1000

-- How often (ms) a trailer holding things checks them: frees the place of anything taken off it by someone else, and
-- switches off collision with a vehicle hitched on since (the old once-a-second refresh).
SaConfig.REFRESH_MS = 1000

-- One log line for every thing loaded (where it went). A dev switch: off for the release (step 10).
SaConfig.LOAD_LOG = true

-- (step 6) After loading a savegame, how long a held thing may take to turn up (or to be free) before it is left
-- loose instead, in milliseconds.
SaConfig.RESTORE_WAIT_MS = 10000

-- ---------------------------------------------------------------------------------------------------------
-- Drive-by pickup (BUILD_PLAN step 5; the old mod's numbers, carried over)

-- How far out from the loading area the loading boxes reach, in metres (each side box is this wide, the rear box
-- this long, and the front box reaches this far past the nose of the train).
SaConfig.PICKUP_MARGIN = 5
-- How high above the deck a thing may stand and still be picked up, in metres (one stacked on another, or on a dock).
SaConfig.PICKUP_ABOVE = 3.0
-- How far out from the edge of the loading area the boxes start (metres): a thing held at the edge of the deck then
-- does not touch a box.
SaConfig.RING_GAP = 0.25
-- How often the pickup looks and loads one thing (ms).
SaConfig.LOAD_INTERVAL = 200
-- No pickup above this speed (the game's lastSpeedReal), or nil for no limit (Surfin: bales loaded at about 50 mph, B7).
SaConfig.MAX_SPEED = nil
-- One log line for each thing that enters or leaves a box. A dev switch: off for the release (step 10).
SaConfig.RING_LOG = true

-- ---------------------------------------------------------------------------------------------------------
-- Unloading (step 7)

-- How far the unload place is from the trailer: the edge of the place this far outside the trailer's side (or its
-- rear), in metres. The trailer's outline is its size from its XML, so wheels and lowered side panels are cleared.
SaConfig.UNLOAD_GAP = 0.3
-- The check for "anything in the way" uses a box this much smaller than each thing on every side (metres), so a thing
-- merely touching the ground or its neighbour does not count.
SaConfig.UNLOAD_CHECK_INSET = 0.05
-- I without an outline unloads at once, but only while the trailer moves slower than this (km/h), so a stray press on
-- the road does not drop the load.
SaConfig.QUICK_UNLOAD_MAX_KMH = 3
-- While an outline is shown, the trailer's own fold key (X on most) cancels instead of folding. false: X folds as
-- always and only trailers without a fold on X get an X to cancel.
SaConfig.FOLD_KEY_CANCELS = true
-- One log line per thing unloaded or moved down. A dev switch: off for the release (step 10).
SaConfig.UNLOAD_LOG = true

-- ---------------------------------------------------------------------------------------------------------
-- Which trailers are left out as log carriers and train wagons (BUILD_PLAN 3.1 rule 3, 3.3, 5.7 point 4).
-- Logs come in a later update; letting these vehicles in then is one edit here.
--
-- A vehicle is a log carrier when its vehicle type name is in LOG_CARRIER_TYPES, or one of its shop categories is
-- in LOG_CARRIER_CATEGORIES. Both are written as sets: the name is the key and the value is true, so a test is one
-- look-up (SaConfig.LOG_CARRIER_TYPES[name] == true). Category names are compared in lower case, because the game
-- keeps them in upper case (StoreManager makes "MISC" the fallback).

-- (trainTimberTrailer is the type of all five base-game train wagons that carry logs, planks or vehicles. The grain
-- and sugar beet wagons are type trainTrailer, have no tension belts and never get the mod, so they are not listed.)
SaConfig.LOG_CARRIER_TYPES = {
    forwarder = true,
    forwarderTrailer = true,
    craneTrailer = true,
    woodTruck = true,
    trainTimberTrailer = true,
}
SaConfig.LOG_CARRIER_CATEGORIES = {
    woodtransport = true,
    forestryforwarders = true,
}

-- ---------------------------------------------------------------------------------------------------------
-- Tension belts (BUILD_PLAN step 8, SaBelts)

-- false (Surfin, 2026-12-24): the belts close over what the mod holds and the mod goes on holding it, so the load cannot
-- move. true is the older way: the mod lets go, the load settles and the belts hold it. That failed with full loads
-- (lying round bales 2026-12-15, square bales 2026-12-24): a held load weighs nothing on the trailer, so its whole
-- weight lands on the springs at once and the stack shifts. Kept for when a held load gets its weight.
SaConfig.BELTS_TAKE_LOAD = false
-- After a load is held again (savegame, joining) the closed belts are drawn once more, this many ms later.
SaConfig.BELT_REDRAW_MS = 500
-- (only with BELTS_TAKE_LOAD, up to SETTLE_MAX_MS)
-- Fastening a belt lets the held things under it go onto the deck first; the belt closes once they are at rest:
-- moving less than SETTLE_SPEED m/s and turning less than SETTLE_TURN rad/s against the trailer, for SETTLE_QUIET_MS
-- in a row, or after SETTLE_MAX_MS at the most.
SaConfig.SETTLE_SPEED = 0.05
SaConfig.SETTLE_TURN = 0.1
SaConfig.SETTLE_QUIET_MS = 500
SaConfig.SETTLE_MAX_MS = 5000
-- A strapped thing is taken back into its place on the load when no belt holds it any more and it is within this
-- many metres of that place (the old mod's STRAP_TAKE_BACK); farther, it is left loose where it lies.
SaConfig.STRAP_TAKE_BACK = 0.3
-- How far from its place a strapped thing may be and still count as "still" (dev check saBelts check, and the
-- settled line; the step 8 done-when).
SaConfig.STRAP_SLOT_TOLERANCE = 0.15

-- ---------------------------------------------------------------------------------------------------------
-- Supreme Autoload (BUILD_PLAN step 11a)

-- The name its zip has: the game keeps that mod's names under it.
SaConfig.SUPREME_MOD = "FS25_SupremeAutoload"
