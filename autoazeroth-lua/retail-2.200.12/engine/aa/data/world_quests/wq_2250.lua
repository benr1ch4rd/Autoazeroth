-- aa/data/world_quests/wq_2250.lua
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
  mapId = 2250,
  q = {
    [83723]={i=0,o={{t=0,id=227420,n=3,s="tdb"},{t=0,id=229616,n=1,s="tdb"},{t=0,id=229639,n=1,s="tdb"},{t=0,id=229641,n=1,s="tdb"},{t=0,id=229646,n=4,s="tdb"}},c={-516,-232,50,25}},
  },
}
