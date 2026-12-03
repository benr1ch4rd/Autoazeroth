-- aa/data/world_quests/wq_63.lua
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
  mapId = 63,
  q = {
    [11734]={i=0,o={{t=2,id=187916,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={3078,-3304,151,25}},
    [11765]={i=0,o={{t=2,id=187948,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={2110,-1275,98,25}},
    [11805]={i=0,o={{t=0,id=25883,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={3064,-3313,150,25}},
    [11841]={i=0,o={{t=0,id=25884,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={2130,-1261,97,25}},
  },
}
