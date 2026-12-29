# BeeManager

App for GTNH OpenComputers (NgOS or plain OpenOS). Keeps resources in your ME network at the
amounts you want by moving bees in and out of Industrial Apiaries.

## Why a robot is needed

GregTech never lets pipes, conveyors or transposers take bees out of an Industrial Apiary.
Only a robot with OpenComputers' **Beekeeper Upgrade** can. It stands in the middle, or walks along many apiaries (below).

```
 seen from above           seen from the side

        [apiary]                 [charger]
 [apiary][ROBOT][apiary]          [ROBOT]
        [apiary]               [ME Interface]
```

Standing still, one robot serves up to 4 apiaries, fewer is fine.

## Many apiaries: let the robot walk

Put the apiaries in two rows with a free lane one block wide between them. The robot walks along the
lane and reaches one apiary on its left and one on its right with every step.

```
 seen from above

            [apiary][apiary][apiary][apiary]
 [charger][ROBOT] ----->  free lane
            [apiary][apiary][apiary][apiary]

 below the robot: chest     above the robot: trash can
```

The first apiaries stand one step ahead of the robot or right beside it, both work. Apiaries above and
below the lane are found as well.

- The robot looks into the lane. It never turns, and it returns to chest and charger after every job.
- Up to two steps in a row may have no apiary, the robot walks on. After three it turns back. At most 60 steps and 120 apiaries.
- Saves adapters: put them **into the rows**, apiary - adapter - apiary. One adapter touches the apiary before and behind it:

```
            [apiary][adapter][apiary]  [apiary][adapter][apiary]
 [charger][ROBOT] ----->  free lane
            [apiary][adapter][apiary]  [apiary][adapter][apiary]
```

  The cable goes along the outer side of the adapters.
- Keep the lane empty, and put no chest or ME Interface directly above or below it: the robot knows its home by them.
- Every apiary still needs an adapter, and every adapter side with a machine counts as a component. Look at
  the limit of your CPU; a server with Component Buses allows more.
- If both ends of the lane look the same the app cannot tell where the robot looks. Then press
  Setup > Robot looks until it shows the right direction (F3 shows where you look). A wrong direction mixes
  up the apiaries, so check it first.
- The robot does one job at a time. Many apiaries are fine for bees that work long, not for constant swaps.
- The whole lane must stay chunk-loaded.

## Where the bees are kept: chest or ME

The robot looks for a chest below, above or in front of it when it starts.

- **Chest found:** all bees are kept there. Put the chest where the picture shows the ME Interface.
  You need no Database Upgrade and no ME Interface at the robot. Any chest with 9 slots or more works,
  also Forestry's Apiarist's Chest. The amounts of your resources are still read from ME, so an adapter
  must touch one ME Interface, Dual Interface (full block) or ME Controller anywhere in that network.
- **No chest:** the bees are kept in ME, as described under Parts.

Every apiary needs the Automation Upgrade. Without it princess and drones leave together
with the combs and do not come back to the robot. With several robots, give each one its own chest with
its own bees, or none of them a chest. After placing or removing the chest press
Setup > Reload files and hardware. New bees in the chest show up in the app within a minute.

## Parts

**Robot** (tier 2 case or better): Beekeeper Upgrade, Inventory Controller Upgrade, Inventory Upgrade,
Wireless Network Card, Graphics Card, screen, keyboard, CPU, memory, EEPROM (Lua BIOS), hard disk with OpenOS.
An APU is CPU and Graphics Card in one and leaves a card slot free for an Internet Card (easy updates).

**Around it**
- A **chest** under the robot, or an **ME Interface** (full block) there. Leave the slots of the interface
  empty, use it for nothing else.
- **Charger** touching the robot, with power and a redstone signal (a lever).
- An **adapter** touching each apiary.
- An **adapter** touching an ME Interface; without a chest it also needs a **Database Upgrade** inside. One adapter can touch
  both the interface and an apiary.
- Each apiary: **Automation Upgrade**, plus the speed and production upgrades you want.
  Its output must go to your comb processing or ME. Turn its auto-output on.

**Main computer**: Wireless Network Card, and a cable connection to those adapters (or a P2P tunnel, below).

## Extra drones

Every cycle makes more drones than it needs. Put a **Trash Can** (Extra Utilities, the one for items)
above or in front of the robot; move the charger to a free side. Then

- while an apiary works, the robot now and then empties its drone slot into the trash and leaves one drone
- the chest keeps 64 drones of each species (Setup > Drones to keep), the rest is trash. The robot checks
  the chest every minute, so drones you put in or that were there before are thrown away too

Only drones are ever thrown away. Without a trash can they collect in the chest, and once an apiary holds
64 of them new ones leave with the combs. Filter them out there or the comb line can clog.
If the pipe behind the apiary takes no bees, they fill its 9 output slots and it stops. The robot turns around once and takes them out
when it sees that (trash can or chest); the log says "bees blocked the output".

Bees need no scanning, the robot goes by their name: 1 princess + at least 1 drone in the chest or ME.
Put only **pure** bees there. An unscanned hybrid looks the same as a pure bee; scanned hybrids are refused.

## Special combs

Many bees make their best comb only while they are **jubilant**: the apiary has **exactly** the temperature and
humidity of the species. Tolerance genes let a bee work elsewhere, but do not make it jubilant there.

- The robot puts cards for exactly that climate in before the bee and takes them out with it.
- **Special combs** on the main page lists all of these bees with climate and cards, your own first. The same list
  is in [JUBILANCE.md](JUBILANCE.md).
- Put into the chest: 1 each of Plains, Winter, Jungle, Desert, Ocean and HELL Emulation, and some Heaters, Coolers,
  Humidifiers and Dryers (up to 8 of each). For several apiaries accordingly more.
- **One free upgrade slot** is enough for Normal/Normal, Cold/Normal, Warm/Damp, Hot/Arid and Hellish/Arid. The other
  climates need **two**, Icy/Arid (Naquadah) needs **three**.
- If cards or slots are missing, the bee stays in the chest and the main page says what is missing (Setup > No special comb: "work anyway" lets her run without it).
  When the cards arrive in the chest, the bee is taken out once and gets them.
- Some bees, such as Drake or Infinity, make it only in the **Mega Apiary**.
- Setup > Special combs switches this off.

## Mated queens

A queen in the chest is used when there is no princess with a drone. The robot reads her mate from the item: she is
used only when both are pure and of the same species. Setup > Use mated queens allows every queen.

## Upgrade cards

Keep **one upgrade slot of every apiary free** and put spare Industrial Apiary upgrades into the bee chest
(a normal chest; an Apiarist's Chest takes only bees). The robot puts in what a bee needs and takes it back
together with the bee. It never touches the cards you put in yourself, except
after **Hard restart**.

| Problem | Upgrades it uses |
|---|---|
| temperature | Heater, Cooler: one more at a time until the bee works, up to 16 |
| humidity | Humidifier, Dryer: the same |
| temperature and humidity together | Plains, Jungle, Desert, Ocean, Winter, HELL Emulation |
| no sky above | Open Sky |
| night / day, rain | Light / Night, Seal |

- The app knows the default climate, active hours and flower of all 454 bees (click a resource to see them) and
  tries the cards that fit them first. A bee you bred for other traits still works, it only takes longer to find.
- With one free slot a night bee cannot get a Night Upgrade and a Heater together, so it is tried again later.
- **No card replaces flowers.** The right ones must stand near the apiary; the app shows which. A Pollen Scrubber only
  stops pollination.
- GregTech does not tell a computer what is wrong. When a queen does not start, the robot tries the cards in the
  chest one after the other. That can take a few minutes, once: what helped is remembered for that bee.
- What a bee cannot live without comes first. Light, Night and Seal only go in when a slot is left; without them
  the bee waits for day or dry weather.
- A card counts only from the next queen on. A queen that stops in the middle of her life has to wait.
- One free slot takes one kind of card. A bee that needs two kinds, for example open sky and heat, needs two free slots.
- Setup > Upgrade cards switches all of this off.

## Without cables

Wireless cards carry only messages, not components, so adapters cannot use them. But AE2's
**OpenComputers P2P tunnel** carries them over your ME network: one tunnel end at the computer's
OC cable, the other at the adapters' OC cable, linked with a Memory Card. If the two ME networks are
joined by a wireless link (Quantum Ring), there is no cable between the places at all.

## Install

**Main computer:** install BeeManager from the NgOS App Store (needs an Internet Card).

**Robot:** with an Internet Card in it, type

```
wget -f https://raw.githubusercontent.com/NeuGoga/oc-ngos-apps/main/BeeManager/robot.lua /home/bees.lua
```

Without one, copy `/apps/BeeManager/robot.lua` from the main computer with a floppy disk.
Then start it with `/home/bees.lua`. Add that line to the end of `/home/.shrc` and it starts by
itself after a reboot.

**Update:** update the app in the store, open it and press **Update robot** when it offers that. The robot takes the new program
over the radio and starts again; the old one stays on it as `bees.lua.old`. A robot program older than version 5 needs the
`wget` line once more by hand (stop it with Ctrl+Alt+C, afterwards `reboot`). A robot takes programs only from the first
computer that spoke to it; after changing that computer's network card delete `/etc/bees.owner` on the robot and restart it.

Start the robot first, then open **BeeManager**. Problems with the setup are listed on its screen.

## Use

A bee that has a special comb is only loaded when that comb can be made: right cards in the chest, enough free upgrade slots.
Otherwise she stays in the chest, the screen says what is missing, and the apiary takes the next bee. Bees without a special
comb always work. Setup > No special comb switches this off.

- **+ Add**: search the bee, search the resource, type the amount. Bees you own come first (green).
  Fluids are in the same list, marked "fluid, in litres". The ME network does not list a fluid of which it
  holds nothing: type its name then (Krypton), it is found as soon as there is some.
- Click a row to change the amount, add another bee for it, or delete it.
- **Make now** (click a row): this resource goes first. If no apiary is free, the one with the least urgent work gives way
  after its cycle. It ends when the wanted amount is there; if it was there already, it runs until **Stop making it now**.
  The last one pressed goes first.
- **Hard restart**: for when the robot or its cards are in a muddle after a restart. The robot looks at every apiary again,
  brings all bees and all climate, light, night, seal and open sky cards to the chest (also those you put in yourself),
  forgets what it had noted and loads anew. Each apiary finishes its cycle first. Lists and settings stay.
- **Setup**: percent for restarting, taking turns, warnings, which ME Interface and Database to use.

Everything is saved in `/etc/bees/`; you can edit those files by hand too, then press
Setup > Reload files and hardware.

## How it works

- Emptiest resource first. One apiary per resource, one apiary per bee.
- To take a bee out, the app switches the apiary off and waits for the running cycle to end. During a
  cycle the bees are in no slot at all; with the apiary off they stay in their slots afterwards. So a
  swap takes up to one cycle.
- If the apiary stops right after mating, it runs one more cycle, so you get princess and drone back.
- The species is checked twice: by the computer in the database, and by the robot with the bees in its
  hands. Different bees and scanned hybrids are refused. The apiary is emptied before new bees go in.
- Any bee found inside an apiary at the start that is not needed goes to the chest or ME.
- A bee that cannot work in your biome is taken out and tried again after 10 minutes.
- It keeps running when minimized, and after closing with X. **Pause** stops the apiaries.
- After a reboot of the main computer, open the app once. If the computer is off, apiaries keep working.

## More than one robot

Add to `/etc/bees/settings.cfg` the coordinates of each robot (F3) and its own ME Interface:

```lua
["robots"] = {
  ["a1b2"] = { x = 100, y = 64, z = 200, me = "77aa" },   -- first letters of the addresses
  ["c3d4"] = { x = 110, y = 64, z = 200, me = "88bb" },
},
```

Status: runs in the game with 2 apiaries. Upgrade cards, special combs and mated queens are tested against a simulator only.
