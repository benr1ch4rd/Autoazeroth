-- aa/data/world_quests/wq_105.lua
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
  mapId = 105,
  q = {
    [11736]={i=0,o={{t=2,id=187919,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={2020,6580,134,25}},
    [11767]={i=0,o={{t=2,id=187955,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={2274,6133,137,25}},
    [11807]={i=0,o={{t=0,id=25889,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={2025,6591,135,25}},
    [11843]={i=0,o={{t=0,id=25926,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={2287,6138,136,25}},
  },
}
