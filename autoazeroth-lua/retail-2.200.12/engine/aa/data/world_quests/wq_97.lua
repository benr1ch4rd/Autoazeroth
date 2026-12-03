-- aa/data/world_quests/wq_97.lua
-- GENERATED from client build 68887 + TrinityCore TDB + Wowhead.
-- do not hand-edit -- regenerate with: python tools/wq_pack.py
--
-- Schema:  q[questId] = { i = questInfoId,
--                         o = { { t=type, id=objectId, n=amount,
--                                 s=source, c={x,y,z,radius} }, ... },
--                         c = { x, y, z, radius } }   -- quest-level fallback
--
-- Objective types: 0 Monster  1 Item  2 GameObject  3 TalkTo  19 AreaTriggerEnter
-- Sources: wh = Wowhead, tdb = TrinityCore
--
-- NO NAMES BY DESIGN. Names carry non-ASCII and check_ascii.py is a deploy
-- gate; the IDs are what the engine matches on. Do not add a name field.
--
-- This module returns a data table directly. It does not need an engine
-- handle or any other vararg.
return {
  build = 68887,
  mapId = 97,
  q = {
    [11735]={i=0,o={{t=2,id=187917,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-4224,-12318,2,25}},
    [11806]={i=0,o={{t=0,id=25888,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-4219,-12311,2,25}},
    [11886]={i=0,o={{t=1,id=35277,n=1,s="tdb"}},c={-3795,-11524,-135,25}},
    [82080]={i=0,o={{t=0,id=222680,n=20,s="tdb"}},c={-3790,-11499,-135,25}},
    [82087]={i=0,o={{t=0,id=222680,n=5,s="tdb"}},c={-3790,-11499,-135,25}},
  },
}
