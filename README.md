# Simple Autoload for Farming Simulator 25

By Surfin Cowboy Modding.

**This is a beta.** It works, but it has not been tried with every trailer, pallet and map. Back up your savegame first. The latest version has not been tested on servers; earlier versions have.

## [⬇ Download here (FS25_SCG_SimpleAutoload.zip)](https://github.com/SurfinCowboy/FS25_SimpleAutoload/releases/latest/download/FS25_SCG_SimpleAutoload.zip)

**Use only that link.** The green "Code" button and the "Source code" files on the release page do not work as a mod.

## What it does

Turn the pickup on, drive past pallets and bales, and they load onto your trailer in neat rows. Then press one key to unload the whole load beside the trailer, behind it, or right on the deck.

- Loads pallets, big bags and bales while you drive past them. Pickup switches itself off when nothing more fits.
- Stacks the load in rows and layers. Pallets and bales of different sizes can share a trailer.
- Holds the load in place while you drive, with or without the tension belts on.
- Unloads everything with one key, and remembers the side you used last on each trailer. The F1 menu shows which side it will be.
- Unloads nothing if something is in the way, and tells you what it is.
- Saves the load with your savegame.
- Made for multiplayer too, also on a dedicated server. Every player needs the mod.

**Which trailers:** trailers with tension belts, from the base game and from mods. Trailers that also carry loose goods such as grain, log trailers, and trailers with their own loader are left out on purpose.

## Before you remove this mod

**Unload every trailer and save first.** Items on a trailer are saved only by this mod, so without it, they are gone. If that happens, don't save: quit, turn the mod back on and load again, and they will be back.

## Keys

You can change them in the game's controls menu. B, U, I and X are the game's own keys for implements and tipping, so changing those changes them for the game too.

- **B**: pickup on or off
- **I**: unload at the side used last (stop the trailer first)
- **U**: show the unload place as an outline, press again for the next place: left, right, behind, on the deck. Then I unloads there
- **X**: cancel the outline
- **Left Ctrl + O**: choose what to pick up. While the outline is shown: choose what to unload
- **Insert**: lay round bales on their side or stand them on end
- **Left Ctrl + B**: adjust the loading area of this kind of trailer
- **Left Ctrl + U**: switch this trailer between Simple Autoload and Universal Autoload

## Adjusting the loading area

Empty the trailer, then press Left Ctrl + B. U and Insert choose the part to change. Left Ctrl with + or - makes it bigger or smaller. Left Ctrl + B saves, X cancels, and Left Ctrl + O pressed twice goes back to the automatic size. It is saved for every trailer of that kind.

## How to install

1. Back up your savegame.
2. Download `FS25_SCG_SimpleAutoload.zip` with the link at the top.
3. Put the zip in your mods folder. Do not unzip it. The folder is normally `Documents\My Games\FarmingSimulator2025\mods`.
4. If you have the older `FS25_SimpleAutoload.zip`, delete it. Old and new must not be switched on together.
5. Start the game and tick Simple Autoload in the mod list **before** you load your savegame.

**To update:** replace the old zip with the new one, with the game closed.

**Coming from the test version `FS25_SimpleAutoload.zip`:** unload your trailers and save first, to be safe. Your loading areas are carried over.

## With Universal Autoload and Supreme Autoload

You can use both mods. Universal Autoload keeps its trailers until you press Left Ctrl + U on an empty trailer. That switches Universal Autoload off on that one trailer, and pressing it again gives the trailer back. Loading areas you set up in Universal Autoload are used here too.

Universal Autoload is made by loki_79. Simple Autoload is a separate mod with its own code, and is not made or supported by loki_79.

Trailers that use Simple Autoload also show up in Supreme Autoload.

## Known issues

- The load does not weigh anything on the trailer yet.
- Krone Profi Liner: close the rear doors before you unload to the side. Open doors are in the way.
- Two autoload trailers behind one tractor: select the trailer you want first, then use its keys.
- If a trailer that tips is hitched too, I stays its tip key. Select the autoload trailer first, or press U and then I.
- Left Ctrl + B is also the game's key for turning on all implements. While you have one hitched that can be turned on, the key stays with the game.
- Pickup can take loose pallets or bales off another trailer parked right beside yours.
- If you chose one product to pick up and there is none nearby, no message tells you so.
- English only for now.

## Found a problem?

Open the [Issues page](https://github.com/SurfinCowboy/FS25_SimpleAutoload/issues), click "New issue", and write:

1. What you did, and with which trailer and load.
2. What happened, and what you expected.
3. The mod version, and whether you were in single player or multiplayer.

Please add your `log.txt` from `Documents\My Games\FarmingSimulator2025`. Copy it **before you start the game again**, because the game replaces it every time it starts. The log can show your Windows user name and your list of mods, so look through it first if that matters to you.

## Made with AI

Surfin came up with this mod, decided how it should work and tested it in the game. The code was written with Claude, an AI made by Anthropic.

## Licence

All rights reserved. You may play the mod, put the unchanged zip on your server and show it in videos and streams. Please don't upload it anywhere else, change and re-release it, or sell it: share a link to this page instead. The details are in [LICENSE](LICENSE).

Simple Autoload is a fan-made mod. It is not made or supported by GIANTS Software.

What changed in each version: [CHANGELOG.md](CHANGELOG.md)
