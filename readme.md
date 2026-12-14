# Hemlock Forever

Tell Hemlock how many poisons you want to keep on hand. It buys the reagents at the vendor and
crafts them for you.

This is the classic rogue addon **Hemlock**, updated for **WoW Forever**. WoW Forever moved
professions into a single unified window and replaced the old crafting system, so the original
Hemlock no longer works there. This version rebuilds the buying and crafting on top of the new
system.

- **Download:** [Hemlock Forever on CurseForge](https://www.curseforge.com/wow/addons/hemlock-forever)
- **Client:** WoW Forever 1.60.1 (Interface 16001)

Installing from source: copy the `HemlockForever` folder into
`World of Warcraft\_forever_\Interface\AddOns\`, so that
`...\AddOns\HemlockForever\HemlockForever.toc` exists. The Ace libraries are vendored in `Libs\`,
so there is nothing else to fetch.

## How to use it

Set your targets once, then let Hemlock do the shopping.

1. Click the **Hemlock button on your minimap** to open the settings.
2. Visit a **poison vendor**. A column of poison buttons appears next to the vendor window —
   **right-click** one to set how many of that poison you want to keep on hand.
3. Tick **Auto-buy reagents at poison vendors**, and **...and make the poisons** underneath it.

From then on, walking up to a poison vendor is the whole routine. Hemlock works out what you are
short of, buys exactly that, and asks whether to make the poisons.

The manual flow still works: left-click a poison button to buy its reagents, left-click again to
craft. Counts on each button show what you want and what you have — green when stocked, red when
short.

### The minimap button

| Click | What it does |
|---|---|
| Left | The settings window |
| Right | Quick menu: auto-buy and auto-make on or off, run a vendor trip, make poisons, hide the button |
| Shift | Run a vendor trip now, at whatever vendor you are talking to |

The tooltip shows what you are short of without opening anything. Untick **Minimap button** to hide
it and use the addon compartment at the top of the minimap, or `/hemlock ui`.

### Vendor runs

A run buys the shortfall on everything you have set a target for — poisons *and* plain reagents, so
**Flash Powder** gets restocked on the same trip.

**Ask above (gold)** is a spending limit, 10 gold by default. Under it Hemlock just buys; over it
you get the bill and a confirmation first. Set it to 0 and it never asks.

### About the crafting

WoW only lets an addon craft from a button **you** clicked, so Hemlock cannot quietly make poisons
in the background. Once the gold is spent you get a prompt asking whether to make the poisons, then
one prompt per poison — and that click is what does the crafting. The prompts make a sound on
purpose, because one arriving while you are still reading the vendor's wares is easy to miss and
the run waits on it.

Stay still while it casts. Walking cancels a craft, same as any other.

## Commands

| Command | What it does |
|---|---|
| `/hemlock` | List the settings and commands |
| `/hemlock ui` | Open the settings window |
| `/hemlock run` | Buy and make poisons now, at the vendor you are talking to |
| `/hemlock craft` | Make what you are short of from your bags, buying nothing |
| `/hemlock goldcap <gold>` | Set the spending limit before Hemlock asks |
| `/hemlock scan` | Open the Poisons window |
| `/hemlock minimap on` / `off` | Show or hide the minimap button |
| `/hemlock reset` | Clear the exclusion list and show every poison and reagent button again |
| `/hemlock options` | Open the Blizzard options panel |
| `/hemlock vrstatus` | Print what a vendor run can see and what it would decide |
| `/hemdebug <poison name>` | Print exactly what Hemlock sees for one poison |

The last two are for bug reports — paste the output into an issue and it saves a lot of guessing.

## Ranks

Rogues end up carrying old ranks they never use. Hemlock watches the rank you would actually make:
hover any poison and it tells you, for example *"Makes: Instant Poison II"*, and leftover rank I
sits in your bags without counting towards your target. Turn off **Ignore Lower Ranks** in the
settings for the old behaviour, where every rank counts.

## Known limitations

- Built and tested on WoW Forever 1.60.1. A future client build could change things.
- Each poison needs its own click to craft — the game's rule about addons and crafting, not a
  setting.
- Movement cancels a craft, so a vendor run wants you standing still for a few seconds.
- Instant and Crippling Poison have had the most testing. Deadly, Wound and Mind-numbing run the
  same code but become available at higher levels and have seen less use.

## Working on the code

Load order lives in `Hemlock.xml` (the TOC loads the libraries, then the XML loads the addon):
`localization.lua`, `options.lua`, `Hemlock.lua`, `VendorRun.lua`, `Minimap.lua`.

| File | What is in it |
|---|---|
| `Hemlock.lua` | Poison data, the vendor-window buttons, buying, crafting, slash commands |
| `VendorRun.lua` | The vendor run: shortfall, cost, the gold cap, the craft prompts |
| `Minimap.lua` | The minimap button, its tooltip and right-click menu |
| `Options.lua` | The AceConfig options table and the Blizzard options panel |
| `localization.lua` | Strings |
| `media/make-icon.py` | Regenerates `icon.tga` and `icon-minimap.tga` from `logo-source.png` |

**One gotcha worth knowing before you touch anything.** WoW Forever removed a handful of globals
this addon relied on — `GetItemCount`, `GetItemInfo`, `GetMerchantItemInfo`, `GetCoinTextureString`,
`IsUsableSpell`. Hemlock keeps stand-ins for them, but they are declared as *file-locals* at the top
of `Hemlock.lua`, which means **they are not visible in any other file**. `Hemlock.api` is how they
cross file boundaries:

```lua
local api = Hemlock.api
local GetItemCount = api.GetItemCount
```

Any new file needs that header. Leaving it out is what caused the 1.2.1 minimap tooltip bug, and it
was invisible on the author's machine because another installed addon happened to restore
`GetItemCount` as a global — so it is worth checking deliberately rather than by testing.

Bug reports and pull requests are welcome.

## Version history

**1.2.2** — Fixed: hovering the minimap button could throw a Lua error instead of showing the
tooltip, if you had a threshold set on a plain reagent such as Flash Powder. Reported by
**Milestorme**.

**1.2.1** — Fixed: `/hemlock options` threw a Lua error. It asked the game to open its options
category by name, but this client wants the numeric id it assigned. Also tidied away an addon-wide
global named `frame`.

**1.2.0** — Vendor runs, per-poison craft prompts, a minimap button and a settings window of its
own. Plain reagents such as Flash Powder restocked as part of a run; `/hemlock goldcap` spending
limit.

**1.1.0** — Fixed the right-click amount menu, which could overwrite your amounts.

**1.0.0** — First WoW Forever release. Crafting rebuilt for the unified professions window; the
"scan your poisons" step is gone, since recipe data now loads with the Poisons window. Season of
Discovery–only poisons removed.

## Credits

Hemlock was created by **Antiarc** and maintained by **Grome**. WoW Forever port by **Hexx**, based
on Hemlock for SoD. All credit for the original design goes to the original authors.

---

## Earlier history (Hemlock for SoD)

Kept for the record. These releases were for Season of Discovery and Classic Era, not WoW Forever.

**1.1.9-sod** — Fixed a load error in the Blizzard options panel: `InterfaceOptions_AddCategory` was
removed on newer clients, now registers via the Settings API.

**1.1.8-sod** — Fixed a right-click dropdown error: Blizzard removed `GetMouseFocus()` on newer
clients, so LibDropdown now falls back to `GetMouseFoci()`.

**1.1.7-sod** — Fixed a buy-confirmation error on newer clients: Blizzard's reworked StaticPopup
removed the money frame, so the reagent cost is shown as text with coin icons instead. Removed a
deprecated XML backdrop from `HemlockFrame` that spammed an "Unrecognized XML attribute" warning on
merchant open.

**1.1.6-sod** — Fixed Occult Poison tracking: the button counts both Rank I and Rank II and crafts
the highest rank you know.

**1.1.5-sod** — Interface version for Classic Era 1.15.9. Added Season of Discovery poisons:
Sebacious, Numbing, Atrophic, Occult Poison I. Added a safety check so clicking a poison you have
not learned no longer throws an error.

**Classic update** — Migrated to Ace3 / LibDropdown, support for Classic, confirmation dialog,
alternative icons.
