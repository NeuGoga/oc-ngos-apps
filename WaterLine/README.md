# WaterLine

**Beta:** tested in a simulator, not yet in the game.

NgOS app for GTNH 2.9 (OpenComputers) for the whole purified water line. Each grade is one file in `grades/`.
Included now: **grade 3** (Flocculation), which gets exactly the right amount of Polyaluminium Chloride (PAC)
every cycle. The other grades are listed on the overview with their stock. To add one, see `grades/README.md`.

## Blocks for grade 3

| Block | Where it goes |
|---|---|
| Adapter | touching the **controller** of the Flocculation unit |
| Super Tank with **PAC** | touching the transposer |
| **Transposer** | between the PAC tank and an input hatch of the unit |
| Input hatch for PAC | its **front** touches the transposer; nothing else may fill it |
| Second input hatch | grade 2 water |
| Output hatch | room for 900,000 L of Flocculation Waste Liquid (ZPM or better) plus one for the water |
| Adapter | touching an ME Controller, ME Interface or Dual Interface, as a **full block**, not the flat one on a cable (only needed for stock numbers and the stop amount) |

Join both adapters and the transposer to the computer with OC cable. The unit must be linked to the
Water Purification Plant with a Data Stick, and the plant must be switched on.

## Install

Open the NgOS **Store** and install **WaterLine**. (By hand: copy `app.lua`, `engine.lua` and `grades/3.lua` to `/apps/WaterLine/`.)

1. Open **WaterLine** on the desktop. Anything missing is listed on the screen.
2. Click **Flocculation**, then **Setup**: check that PAC TANK and INPUT HATCH are on the right sides.
3. Press **Test: pump 1,000 L**. The next cycle counts this in.
4. Set how much water to keep (0 = never stop) and how much grade 2 water to leave for other machines.
5. Back to the overview, then **Start**.

## Good to know

- A cycle is only allowed when there is PAC for all of it (900,000 L, or 800,000 L with water boost).
- The plant starts the next cycle the moment one ends, so you get about one cycle more than the amount you set.
- Pause lets the running cycle finish. Minimizing the app is fine, it keeps working.
- After a computer restart open the app once. Until then the unit may run without PAC at a 10 % chance.
- Settings are in `/etc/waterline/settings.cfg`.
