# BeeManager

App for GTNH OpenComputers (NgOS or plain OpenOS). Keeps resources in your ME network at the
amounts you want by moving bees in and out of Industrial Apiaries.

## Why a robot is needed

GregTech never lets pipes, conveyors or transposers take bees out of an Industrial Apiary.
Only a robot with OpenComputers' **Beekeeper Upgrade** can. It never moves: it stands in the middle.

```
 seen from above           seen from the side

        [apiary]                 [charger]
 [apiary][ROBOT][apiary]          [ROBOT]
        [apiary]               [ME Interface]
```

One robot serves up to 4 apiaries, fewer is fine.

## Where the bees are kept: chest or ME

The robot looks for a chest below, above or in front of it when it starts.

- **Chest found:** all bees are kept there. Put the chest where the picture shows the ME Interface.
  You need no Database Upgrade and no ME Interface at the robot. Any chest with 9 slots or more works,
  also Forestry's Apiarist's Chest. The amounts of your resources are still read from ME, so an adapter
  must touch one ME Interface, Dual Interface (full block) or ME Controller anywhere in that network.
- **No chest:** the bees are kept in ME, as described under Parts.

With a chest every apiary needs the Automation Upgrade. Without it princess and drones leave together
with the combs and do not come back to the chest. With several robots, give each one its own chest with
its own bees, or none of them a chest. After placing or removing the chest press
Setup > Reload files and hardware. New bees in the chest show up in the app within a minute.

## Parts

**Robot** (tier 2 case or better): Beekeeper Upgrade, Inventory Controller Upgrade, Inventory Upgrade,
Wireless Network Card, screen, keyboard, CPU, memory, EEPROM (Lua BIOS), hard disk with OpenOS.

**Around it**
- A **chest** under the robot, or an **ME Interface** (full block) there. Leave the slots of the interface
  empty, use it for nothing else.
- **Charger** on top of the robot, with power and a redstone signal (a lever).
- An **adapter** touching each apiary.
- An **adapter** touching an ME Interface; without a chest it also needs a **Database Upgrade** inside. One adapter can touch
  both the interface and an apiary.
- Each apiary: **Automation Upgrade**, plus the speed and production upgrades you want.
  Its output must go to your comb processing or ME. Turn its auto-output on.

**Main computer**: Wireless Network Card, and a cable connection to those adapters (or a P2P tunnel, below).

Bees must be **scanned** and **pure** (both species genes the same): 1 princess + at least 1 drone in the chest or ME.

## Without cables

Wireless cards carry only messages, not components, so adapters cannot use them. But AE2's
**OpenComputers P2P tunnel** carries them over your ME network: one tunnel end at the computer's
OC cable, the other at the adapters' OC cable, linked with a Memory Card. If the two ME networks are
joined by a wireless link (Quantum Ring), there is no cable between the places at all.

## Install

**Main computer:** install BeeManager from the NgOS App Store (needs an Internet Card).

**Robot:** with an Internet Card in it, type

```
wget https://raw.githubusercontent.com/NeuGoga/oc-ngos-apps/main/BeeManager/robot.lua /home/bees.lua
```

Without one, copy `/apps/BeeManager/robot.lua` from the main computer with a floppy disk.
Then start it with `/home/bees.lua`. Add that line to the end of `/home/.shrc` and it starts by
itself after a reboot.

Start the robot first, then open **BeeManager**. Problems with the setup are listed on its screen.

## Use

- **+ Add**: search the bee, search the resource, type the amount. Bees you own come first (green).
- Click a row to change the amount, add another bee for it, or delete it.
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
  hands. Unscanned, hybrid or different bees are refused. The apiary is emptied before new bees go in.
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

Status: tested against a simulator only, not yet in the game. Try one cheap bee first.
