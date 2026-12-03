# AutoAzeroth

AutoAzeroth is a Lua-extensible automation platform for World of Warcraft. It pairs a combat rotation for your specialization with a script that decides where your character goes and what it does along the way. On a gathering run, for example, the route can trace a loop through herb and ore nodes and include a repair stop in town. The same route can serve several characters, each running its own combat rotation. [Project overview](https://autoazeroth.com/) · [Routes and lists](https://autoazeroth.com/docs/api/routes)

## What you can automate

- **Combat.** Load a rotation for any class and specialization. Rotations handle ability priorities, global cooldown timing, and interrupts while your activity script runs alongside them.
- **Travel.** Set a destination and let the navigation system connect ground paths and flights across continents. Skyriding support handles vigor during flight. You can also record a path in-game with `/aa routes`, save it, and share it with other players.
- **Questing.** Follow a quest guide from pickup to turn-in. Scripts can read the quest log, track objectives, and interact with the NPCs involved at each stage.
- **Gathering and fishing.** Follow a farming route, choose which herbs, mining nodes, or fishing pools to target, and mark places to avoid. Fishing routines handle casting and lures, while vendor and repair stops keep longer runs going. [Feature overview](https://autoazeroth.com/#features) · [Scripting API](https://autoazeroth.com/docs/api)

## Build with Lua

A custom script can start as a single `.lua` file in `aa/scripts/`. Refresh the **Scripts** tab, load the file, and run it alongside your preferred rotation. Edits take effect the next time you load the script, so you can test a change in-game without restarting the client. [Script authoring guide](https://autoazeroth.com/docs/api/scripts)

For a first project, try a route browser that lists your saved gathering loops by zone and waypoint count. To extend it, draw the selected route on screen or add a settings panel where players can choose a loop. Developers building a separate tool can also run the standalone navigation server locally and query its HTTP API for paths, cross-continent routes, and terrain data. [Lua API reference](https://autoazeroth.com/docs/api) · [Navigation server API](https://autoazeroth.com/docs/nav-server/api)

## Getting started

The released client runs on Windows and requires an active World of Warcraft subscription, NilName or Daemonic, and an AutoAzeroth license. After setup, type `/aa` in-game, select a rotation and a script, and press **Start**. Use `/aa pause` to pause the session or `/aa stop` to end it. [Setup guide](https://autoazeroth.com/docs)