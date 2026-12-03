-- aa/data/world_quests/wq_1707.lua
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
  mapId = 1707,
  q = {
    [60358]={i=271,o={{t=1,id=179321,n=3,s="tdb"}},c={-1613,-5658,6853,25}},
    [60372]={i=271,o={{t=1,id=179320,n=3,s="tdb"}},c={-1613,-5658,6853,25}},
    [60377]={i=271,o={{t=1,id=179317,n=3,s="tdb"}},c={-1613,-5658,6853,25}},
    [60380]={i=271,o={{t=1,id=179318,n=3,s="tdb"}},c={-1613,-5658,6853,25}},
    [60415]={i=271,o={{t=1,id=179327,n=3,s="tdb"}},c={-1613,-5658,6853,25}},
    [60454]={i=271,o={{t=0,id=176536,n=3,s="tdb"}},c={-1550,-5890,6819,25}},
    [60458]={i=271,o={{t=1,id=184561,n=150,s="tdb"}},c={-1550,-5890,6819,25}},
  },
}
