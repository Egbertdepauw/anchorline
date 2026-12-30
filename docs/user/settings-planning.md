# Planning

Where: **Settings** tab, **Planning** sub-tab.

![The Planning settings with bailout breathing rates, ascent rates and the bailout kit](images/settings-planning-1.png)

## What it's for

The numbers and equipment the bailout calculations on the [Plan](/manual/plan) tab and in dive details start from. They are your own inputs; the app uses them as given.

## On this screen

- **Bailout breathing rate (SAC)**: your gas use in litres per minute, set with the minus and plus buttons.
  - **Bottom phase**: used until the first gas switch or half pressure.
  - **Deco phase**: used from the first deco stop to the surface.
- **Ascent rate**: in metres per minute.
  - **To the first stop**: the speed of the ascent up to the first stop.
  - **Between stops**: the speed from one stop to the next.
- **Your bailout kit**: what you carry, so bailout volumes are worked out with it.
  - **Diluent is bailout-capable**: tells the app your diluent cylinder can be breathed as bailout (GUE / D7 style). When off, the app assumes a 2-3 L diluent and plans a bottom-mix stage.
  - **6.8 L / 300 bar stage** and **12 L / 300 bar stage**: switch on each stage you have, to use it in bailout volumes.
  - **Max fill for aluminium cylinders**: the highest pressure the AL40, AL50 and AL80 suggestions fill to, from 207 to 232 bar. It starts at 207 bar, what most AL80s are stamped for. Above 207 bar a suggestion carries a note saying so.
  - **Bailout reserve per cylinder**: pressure you keep in every bailout cylinder and do not plan to breathe, from 0 to 100 bar. It starts at 0, no reserve. With a reserve, the gas counted for a cylinder you carry is its fill minus the reserve, and a suggested fill is the gas needed plus the reserve, so it needs a bigger cylinder if that fill is above the cylinder's rating.
- **Open-circuit gas**:
  - **Max ppO₂ for deco gas**: the highest PPO₂ an open-circuit deco gas may have where you switch to it, from 1.0 to 1.6 bar. It starts at 1.6 bar, as in MultiDeco. The OC plan on the [Plan](/manual/plan) tab and every bailout ascent switch to a gas at its usual depth or at the deepest 3 m stop within this limit, whichever is shallower: at 1.4 bar, EAN50 at 18 m and oxygen at 3 m.
  - **Max ppO₂ for the bottom bailout gas**: the highest PPO₂ the gas you bail out on at the bottom may have at your maximum depth, from 1.0 to 1.6 bar. It starts empty, which means the app's own limits: 1.6 bar, or 1.5 bar deeper than 65 m, and 1.4 bar for your bailout cylinders when **Diluent is bailout-capable** is on. Fill in a value and every bailout uses it instead, at every depth and with that switch on or off: for your bailout cylinders, the diluent, the gas the ascent starts on and the warnings. At 60 m a 21/35 cylinder is 1.47 bar: with 1.6 filled in the bailout starts on it, with 1.3 it does not. A richer gas you carry that is over your value where the ascent starts is not used until it is within it. A deco gas you switch to further up keeps its own limit above. Clear the field to go back to the app's limits.

## Good to know

- The kit switches start off.
