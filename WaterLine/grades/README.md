# Adding a grade

Put `<grade>.lua` in this folder. The core finds it at the next start; `engine.lua` and `app.lua` stay as they are.
The file returns a table. `K` is the core's tool box, `u` the unit (`u.cfg`, `u.dev`, `u.last`), `c` the running cycle.

| Field | Needed | Meaning |
|---|---|---|
| `unit` | yes | part of the GregTech name, small letters only, e.g. `"flocculat"`, `"phadjust"` |
| `supplied(K, u)` | yes | may the next cycle start? `true`, or `false, reason[, isProblem]`; also called during a cycle |
| `run(K, u, c)` | yes | the work of one cycle, in a coroutine: use `K.wait(s)`, leave when `c.over()`; set `c.short` / `c.stuck` |
| `settings` | | list of `{ key, name, default, explain, unit, zero, choices }` |
| `devices` | | list of `{ key, name, ctype, match, items }`; the address is then in `u.dev[key]`. `match(K, addr)` tells whether a block is the right one when several grades have the same kind; `items = true`: Setup shows inventories around it instead of tanks |
| `sides` | | list of `{ key, device, name }`; the side number is in `u.cfg[key]`, -1 = not chosen |
| `setup(K, u)` | | find sides, report with `K.missing(u, text)` |
| `sensor(s, low, value)` | | read one extra line of scanner text into `s`; chance is read by the core. Match both forms: the sentence and the key (GTNH 2.9.3), see `K.sensor` |
| `bars(K, u, c)` | | list of `{ name, part 0..1, text, color }` for the cycle on screen |
| `stocks(K, u)` | | list of `{ name, litres, goal, isLow }` |
| `result(K, u, c)` | | short text for the list of last cycles |
| `test(K, u)`, `testName` | | button in Setup, returns `ok, text` |
| `help` | | lines of text; a line that starts with two capitals is a heading |

The core does: on/off, water to keep, leaving input water, plant and ME checks, broken cycles, saving, all pages.

Tools: `K.call(addr, method, ...)`, `K.wait`, `K.show(u, state, note)`, `K.say(u, text)`, `K.sensor(u)`, `K.tanks(addr)`,
`K.items(addr)`, `K.inventory(addr, side)`, `K.fluids(addr, side)`, `K.itemInME(name, damage)`,
`K.refresh()`, `K.inME(word)`, `K.isFluid(f, word)`, `K.number`, `K.missing`, `K.E` (the engine).

Read a value, then ask `c.over()` before trusting it: the next cycle can begin in the same tick.
All grades share one computer, and nearly every `K.call` costs 1 of its 20 ticks per second. Ask machines rarely,
calculate with `c.now()` and `c.total` instead, and never wait without `K.wait` or `coroutine.yield`.
