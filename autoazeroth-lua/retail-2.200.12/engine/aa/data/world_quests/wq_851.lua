-- aa/data/world_quests/wq_851.lua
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
  mapId = 851,
  q = {
    [46500]={i=141,o={{t=0,id=120022,n=1,s="tdb"}},c={5965,-990,2839,25}},
    [46502]={i=141,o={{t=0,id=120012,n=1,s="tdb"}},c={5915,-1092,2851,25}},
    [46508]={i=141,o={{t=0,id=120003,n=1,s="tdb"}},c={5918,-1085,2852,25}},
  },
}
