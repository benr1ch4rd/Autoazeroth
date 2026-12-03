-- aa/data/world_quests/wq_115.lua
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
  mapId = 115,
  q = {
    [13443]={i=0,o={{t=2,id=194036,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={3936,-583,240,25}},
    [13451]={i=0,o={{t=2,id=194037,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={3773,1469,93,25}},
    [13487]={i=0,o={{t=0,id=32803,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={3937,-595,241,25}},
    [13495]={i=0,o={{t=0,id=32811,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={3762,1481,93,25}},
  },
}
