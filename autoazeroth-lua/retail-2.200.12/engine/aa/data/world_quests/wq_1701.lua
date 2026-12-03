-- aa/data/world_quests/wq_1701.lua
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
  mapId = 1701,
  q = {
    [60414]={i=271,o={{t=1,id=179327,n=3,s="tdb"}},c={-6854,1209,5671,25}},
    [60452]={i=271,o={{t=0,id=176536,n=3,s="tdb"}},c={-6903,1107,5691,25}},
    [60457]={i=271,o={{t=1,id=184561,n=150,s="tdb"}},c={-6903,1107,5691,25}},
  },
}
