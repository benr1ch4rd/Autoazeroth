-- aa/data/world_quests/wq_109.lua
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
  mapId = 109,
  q = {
    [11759]={i=0,o={{t=2,id=187942,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={3120,3750,142,25}},
    [11799]={i=0,o={{t=2,id=187949,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={2919,3683,144,25}},
    [11830]={i=0,o={{t=0,id=25913,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={3128,3743,142,25}},
    [11835]={i=0,o={{t=0,id=25918,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={2917,3693,144,25}},
  },
}
