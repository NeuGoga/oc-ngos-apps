# GeneLab

Gives bees the genes of your Genetic Template, by itself. You choose bees in the app (or switch Auto on),
a robot does the rest: imprinting, breeding, sorting, climate. At the end you have a pure princess of that
bee with all template genes, plus 16 finished drones (you can change the number).

For GTNH 2.9 with OpenComputers, NgOS or plain OpenOS.

## How it works

The Genetic Imprinter kills 20 % of pristine princesses and 40 % of the others, but never a drone. So the
robot imprints only drones and breeds the princess with them. About half of her wrong genes are gone with
every generation, after about 6 generations she has them all.

The robot reads the genes from the item itself. Nothing has to be analyzed, no honey is needed.

## What to build

One robot that stands still. These blocks must touch it, on any side (front, back, left, right, top, bottom):

| Block | Notes |
|---|---|
| Chest | all bees and supplies; bigger is better, 54 slots or more |
| Genetic Imprinter | with your Genetic Template inside, and power |
| Industrial Apiary | see below |
| Trash can | for extra drones and combs |
| Acclimatiser | optional, for bees that cannot live in your biome |
| OC Charger | with a lever on it, or another redstone signal |

If you leave out the Acclimatiser the robot tells you which queen does not work and you help her.

**Industrial Apiary**
- no Automation Upgrade, the bees must come out
- auto output off, and its front must not look at the robot
- good cards to leave in: Speed, Seal (rain), Open Sky, Pollen Scrubber (no pollen in the chest)
- one free upgrade slot, if the robot should help with Light, Night, Seal and Open Sky Upgrades from the chest
- the flowers the template asks for must stand near it
- only this one apiary may touch the robot

**Robot parts:** Beekeeper Upgrade, Inventory Controller Upgrade, Inventory Upgrade, Wireless Network Card,
Screen (Tier 1), Keyboard, Graphics Card, CPU, memory (two Tier 3.5 are safe), EEPROM (Lua BIOS), hard disk
with OpenOS. It cannot be the BeeManager robot, it needs its own chest and its own place.

**Main computer:** a Wireless Network Card. If the robot is far away, use a Relay with a wireless card on
the robot's end of your cable or P2P.

## The template

Take genes with a Genetic Sampler and Blank Gene Samples, then put the samples and a Genetic Template
together into a crafting table. The page **Template** in the app shows which genes are in it.

| Gene | Good value | From |
|---|---|---|
| Speed | Blinding | Stardust bee (GregTech) |
| Lifespan | Shortest | Cultivated bee |
| Fertility | Maximum (4) | Wintry bee |
| Temperature, humidity tolerance | Both 5, Both 2 or more | any bee after the Acclimatiser |
| Night, rain, caves | True | Rocky bee (Extra Bees) |
| Flowers | one you can place | Forest bee: Vanilla |

**Do not put a Species sample in**, else every bee becomes that species. The robot refuses such a template.

## What goes into the chest

- the bees: each needs 1 pure drone and a princess. Without its own princess it needs 4 drones, then a spare
  Forest, Meadows or other common princess is turned into that bee
- Genetic Labware: one per imprinted drone, about 20 to 30 per bee
- with an Acclimatiser: 128 Blaze Rods, 64 Ice or 256 Snowballs, 64 Water Cans, 128 Sand. Snowballs work, but five
  times less often than Ice, and each queen needs 100 to 400 of them. Snow blocks do not work

- optional: one Light, Night, Seal and Open Sky Upgrade. When a queen does not start, the robot reads in her genes
  what she cannot stand and tries the card for it. It never takes out cards you put in yourself

Finished bees are put at the end of the chest, everything else at the start.

## Install

Main computer: install **GeneLab** from the NgOS app store. Without NgOS copy `app.lua` to it and run it.

Robot: with an Internet Card in it, type this (the same line updates it later):

```
wget -f https://raw.githubusercontent.com/NeuGoga/oc-ngos-apps/main/GeneLab/robot.lua /home/genelab.lua
```

Without an Internet Card copy `robot.lua` to `/home/genelab.lua` by hand or with a floppy. Then start it.

**Update:** update the app in the store, open it, press **Robot**, then **Update robot**. The robot takes the new program over the
radio after its current step; the old one stays on it as `genelab.lua.old`. A robot program older than version 4 needs the
`wget` line once more by hand. A robot takes programs only from the first computer that spoke to it; after changing that
computer's network card delete `/etc/genelab.owner` on the robot and restart it.


Add the line `/home/genelab.lua` to the end of `/home/.shrc`, then it starts by itself after a reboot. The key **Q** stops it after the current step.

## Use

1. Start the robot, then open **GeneLab** on the main computer.
2. **Bees**: click a bee to put it into the queue, click again to take it out.
3. **Auto** does every bee in the chest, one after the other.

The robot works without the app and goes on where it was after a power cut. Yellow and red lines on the
first page say what is missing.

**Robot** shows what the robot sees on each of its six sides, what is in the chest, its last steps and the last
error. **Look around** searches the machines again. With **Pause** and **One step** it does one thing at a time.

**Genes** lists every bee in the chest; click one to see all its genes next to those of the template. Nothing has to
be analyzed.

**Setup:** number of finished drones, which princesses may be used, imprinting princesses (faster, but they can
die; never the last one), what happens to old drones and combs.

## If something is wrong

Open **Robot** first. A machine that is missing in the list does not touch the robot.

- **nothing to do**: it waits for you. Press **Bees** and click one, or switch **Auto** on.

- **the server hides item data**: `allowItemStackNBTTags` must be `true` in `config/OpenComputers.cfg` on the
  server. It is by default in GTNH 2.9.3.
- **the queen does not work**: the app names what her genes do not cover and the flower she needs. **No upgrade
  replaces flowers**, the right ones must stand near the apiary. It is a conclusion from her genes, because the apiary
  tells no computer the reason. Hover over its error sign to see the real one.
- **the chest is almost full**: the robot already threw away its own spare drones, take something out.

Status: beta. Tested against a simulator only, not in the game yet. Try it with bees you can replace.
