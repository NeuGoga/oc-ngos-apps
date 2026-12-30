# WaterLine

**Beta:** tested in a simulator, not yet in the game.

NgOS app for GTNH 2.9 (OpenComputers) for the whole purified water line. Each grade is one file in `grades/`.
Included now: **grade 3** (Flocculation), which gets exactly the right amount of Polyaluminium Chloride (PAC)
every cycle, and **grade 4** (pH Adjustment), which is brought to pH 7.00 every cycle. The other grades are listed on the overview with their stock. To add one, see `grades/README.md`.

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

## Blocks for grade 4

| Block | Where it goes |
|---|---|
| Adapter | touching the **controller** of the pH Adjustment unit |
| **Transposer 1** | on top of the input bus of the **left** tower |
| Chest with **Sodium Hydroxide Dust** | touching transposer 1. Full dust, small and tiny piles do not count |
| **Transposer 2** | on top of the input hatch of the **right** tower |
| Tank with **Hydrochloric Acid** | touching transposer 2. Not the diluted one |
| Input hatch and output hatch | behind the controller, for grade 3 water in and grade 4 water out |

An ME Interface or Dual Interface that keeps the dust or the acid in stock can take the place of the chest or the tank.
Take away anything else that fills the bus or the hatch. No pH sensor hatch is needed.

Each cycle starts at a random pH from 4.50 to 9.50 and only succeeds between 6.95 and 7.05. One dust adds 0.01,
10 L of acid take 0.01 away. The app reads the pH, adds what is missing, checks it, and looks again shortly before the end.
A cycle is only allowed with 250 dust and 2,500 L acid in stock, the most it can need. On average it uses
about 60 dust and 600 L acid.

The app finds out by itself which transposer belongs to which job, by what is in the tanks and chests around it.

## Install

Open the NgOS **Store** and install **WaterLine**. (By hand: copy `app.lua`, `engine.lua` and `grades/` to `/apps/WaterLine/`.)

1. Open **WaterLine** on the desktop. Anything missing is listed on the screen.
2. Click a grade, then **Setup**: check that the marked sides are right (PAC TANK, DUST CHEST, INPUT BUS ...).
3. Press the **Test** button. The next cycle counts this in.
4. Set how much water to keep (0 = never stop) and how much water of the grade before to leave for other machines.
5. Back to the overview, then **Start**.

## Good to know

- Grade 3: a cycle is only allowed when there is PAC for all of it (900,000 L, or 800,000 L with water boost).
- The plant starts the next cycle the moment one ends, so you get about one cycle more than the amount you set.
- Pause lets the running cycle finish. Minimizing the app or closing it with X is fine, it keeps working.
- After a computer restart open the app once. Until then the units may run without chemicals, and the water of those cycles is mostly lost.
- Settings are in `/etc/waterline/settings.cfg`.
