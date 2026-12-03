-- aa/data/world_quests/wq_65.lua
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
  mapId = 65,
  q = {
    [11780]={i=0,o={{t=2,id=187968,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={953,777,104,25}},
    [11856]={i=0,o={{t=0,id=25940,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={948,780,104,25}},
    [28915]={i=0,o={{t=2,id=207987,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={1393,981,152,25}},
    [28928]={i=0,o={{t=0,id=51588,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={1385,994,154,25}},
  },
}
