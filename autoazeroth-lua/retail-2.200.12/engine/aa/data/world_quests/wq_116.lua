-- aa/data/world_quests/wq_116.lua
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
  mapId = 116,
  q = {
    [13445]={i=0,o={{t=2,id=194040,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={3395,-2905,202,25}},
    [13453]={i=0,o={{t=2,id=194039,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={2579,-4325,0,25}},
    [13454]={i=0,o={{t=2,id=194042,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={3366,-2114,125,25}},
    [13489]={i=0,o={{t=0,id=32805,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={3401,-2890,201,25}},
    [13496]={i=0,o={{t=0,id=32812,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={2587,-4337,0,25}},
    [13497]={i=0,o={{t=0,id=32813,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={3376,-2125,125,25}},
  },
}
