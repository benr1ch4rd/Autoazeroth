-- aa/data/world_quests/wq_114.lua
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
  mapId = 114,
  q = {
    [13440]={i=0,o={{t=2,id=194032,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={4122,5388,28,25}},
    [13441]={i=0,o={{t=2,id=194033,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={4445,5628,57,25}},
    [13485]={i=0,o={{t=0,id=32801,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={4131,5395,26,25}},
    [13493]={i=0,o={{t=0,id=32809,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={4455,5624,57,25}},
    [46061]={i=0,o={{t=0,id=118593,n=1,s="tdb"}},c={4387,6090,1,27}},
  },
}
