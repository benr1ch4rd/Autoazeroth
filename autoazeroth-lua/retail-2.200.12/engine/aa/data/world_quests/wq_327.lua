-- aa/data/world_quests/wq_327.lua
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
  mapId = 327,
  q = {
    [45651]={i=137,o={{t=0,id=15339,n=1,s="tdb"}},c={-8423,1501,0,25}},
    [45654]={i=137,o={{t=0,id=15727,n=1,s="tdb"}},c={-8192,2046,0,25}},
    [45736]={i=137,o={{t=0,id=15339,n=1,s="tdb"}},c={-8423,1501,0,25}},
    [45737]={i=137,o={{t=0,id=15727,n=1,s="tdb"}},c={-8192,2046,0,25}},
  },
}
