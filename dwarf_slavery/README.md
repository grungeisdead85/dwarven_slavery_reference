# Dwarven Slavery

**Needs DFHack:** https://store.steampowered.com/app/2346660/

Fortress mode only. Turn the mod on when you make a world. It does nothing in worlds made without it.

Dwarf Fortress already has slavery in it. Human civs keep slaves in world gen and it shows up in
Legends. Dwarven law punishes it with death. But in fort mode you never get to make that choice
yourself. This mod lets you, and your fort has to live with it.

## What it does

- **Enslave captives.** Catch a sapient creature in a cage trap (or chain it up), then enslave it.
  It gets let out, joins your fort as a worker, and Legends records it as a slave of your civ.
- **Your citizens get a say.** Each citizen judges slavery by their own people's law. Dwarves
  and elves hate it, humans and goblins are fine with it. So a human living in your dwarf fort
  won't care, and if you play another race with a mod like All Races Playable, your fort
  follows that race's law. Citizens who object get upset every time someone is enslaved and
  stay uneasy as long as you keep slaves. Kind ones take it harder, cruel ones care less, and
  a freed slave always objects. You can also just set everyone to accept or oppose it.
- **Slaves aren't citizens.** They show up as residents, not citizens, so no offices, no nobles,
  no elections, no military. They still haul, mine and work like anyone else and you assign
  their work in the Labor screen as usual.
- **Treatment matters.** A slave with a bed, food, drink, rest and their wounds seen to is "well
  kept" and resents you much more slowly. Slavery alone will never make a well kept slave
  unhappy. Neglect them and they sour fast.
- **Temperament matters.** Proud, brave, hot tempered slaves are defiant and can break within a
  season. Meek ones can last for years.
- **Escapes and revolts.** Badly stressed slaves may run for the map edge or turn on you. Rebels
  grab any weapon, pick or axe lying nearby, and other unhappy slaves might join in.
- **Burrow.** Pick a burrow and every slave gets kept in it.
- **Freeing.** Free a slave and they become a normal citizen.
- **Difficulty.** Easy, Normal or Hard. Easy means slow unrest and lone, unarmed rebels. Hard
  means faster breaks and bigger uprisings. Unrest can also be turned off completely.

## How to use it

1. Make a **new world** and turn on Dwarven Slavery in the mod list.
2. Catch someone. Cage traps are the easy way.
3. Open the cage or the prisoner and hit **Ctrl+E** to enslave them. A slave's own sheet shows
   where they came from, how they're holding up, and a **Ctrl+F** button to free them.
4. For settings (stance, difficulty, burrow, unrest), open **gui/slavery** from the DFHack
   launcher (the ` key). It also lists every captive and slave you have. Click a captive to go
   to it, double click to enslave it.

The info and buttons on DF's own screens can be moved or turned off with `gui/overlay`.

There's also a console command:

```
slavery                     show status
slavery list                list slaves and captives
slavery enslave [--unit ID] [--force]
slavery free    [--unit ID]
slavery ethic   accept|oppose|default
slavery difficulty easy|normal|hard
slavery unrest  on|off
slavery burrow  <burrow name>|none
enable slavery / disable slavery
```

Without `--unit` it uses whoever you have selected. `--force` lets you enslave someone who isn't
a captive, including your own dwarves.

## Good to know

- Made for DF 53.16 with DFHack 53.16-r3.
- The mod checks slaves once a day, so a slave might sit in an office or squad for a few hours
  before getting pulled out.
- The new thoughts only show up in worlds made with version 0.2.0 or later.
- Enslaving whole conquered sites isn't in yet.

Code written with help from Claude, an AI assistant. The idea, design and in-game testing are by
Dark Prxphet.
